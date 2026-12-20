import Foundation
import Testing
@testable import GoodreadsGUI

@Suite("MCP server")
struct MCPTests {
    @Test func parsesARequestOnlyOnceTheBodyIsComplete() {
        var buffer = Data("POST /mcp HTTP/1.1\r\nContent-Length: 4\r\nAuthorization: Bearer x\r\n\r\nab".utf8)
        #expect(HTTPRequest.take(from: &buffer) == nil)
        buffer.append(Data("cdGET".utf8))
        let request = HTTPRequest.take(from: &buffer)
        #expect(request?.method == "POST")
        #expect(request?.path == "/mcp")
        #expect(request?.headers["authorization"] == "Bearer x")
        #expect(request?.body == Data("abcd".utf8))
        #expect(buffer == Data("GET".utf8))
    }

    @MainActor @Test func initializeNegotiatesTheVersion() async throws {
        let body = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#.utf8)
        let reply = try #require(await MCPTools.handle(body))
        let json = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        let result = try #require(json["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-03-26")
        #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "OpenShelf")
    }

    @MainActor @Test func notificationsGetNoReply() async {
        let body = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        #expect(await MCPTools.handle(body) == nil)
    }

    @MainActor @Test func listsEveryToolWithASchema() async throws {
        let body = Data(#"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#.utf8)
        let reply = try #require(await MCPTools.handle(body))
        let json = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        let tools = try #require((json["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })
        #expect(names.isSuperset(of: ["list_shelf", "currently_reading", "update_progress", "mark_read", "remove_from_shelf", "add_book"]))
        let remove = tools.first { $0["name"] as? String == "remove_from_shelf" }
        #expect((remove?["annotations"] as? [String: Any])?["destructiveHint"] as? Bool == true)
        #expect(tools.allSatisfy { ($0["inputSchema"] as? [String: Any])?["type"] as? String == "object" })
    }

    @MainActor @Test func unknownToolIsAnError() async throws {
        let body = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"nope"}}"#.utf8)
        let reply = try #require(await MCPTools.handle(body))
        let json = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        #expect(json["error"] != nil)
    }

    @MainActor @Test func shelfAliases() throws {
        #expect(try MCPTools.findShelf("want to read").name == "to-read")
        #expect(try MCPTools.findShelf("Read").name == "read")
        #expect(throws: (any Error).self) { try MCPTools.findShelf("no-such-shelf-xyz") }
    }

    @MainActor @Test func picksTheRealBookOverAStudyGuide() {
        func book(_ id: String, _ title: String, _ author: String) -> Book {
            Book(id: id, title: title, author: author, coverURL: nil, rating: nil, goodreadsID: id)
        }
        let results = [book("1", "Novel Ideas Classic: Fahrenheit 451 Ray Bradbury", "Mark Angney"),
                       book("2", "Fahrenheit 451", "Ray Bradbury"),
                       book("3", "Fahrenheit 451: The Authorized Adaptation", "Tim Hamilton")]
        #expect(MCPTools.bestMatch(results, title: "Fahrenheit 451", author: "Ray Bradbury")?.id == "2")
        #expect(MCPTools.bestMatch(results, title: "fahrenheit 451", author: nil)?.id == "2")
        #expect(MCPTools.bestMatch([book("4", "Ensaio sobre a Cegueira", "José Saramago")],
                                   title: "ensaio sobre a cegueira", author: "Jose Saramago")?.id == "4")
    }
}
