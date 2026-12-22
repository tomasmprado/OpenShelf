import AppKit
import SwiftUI

/// Settings → Assistants: the local MCP server that lets AI assistants
/// read and update your library.
struct AssistantsSettings: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject private var server = MCPServer.shared
    @State private var showToken = false
    @State private var copied: String?

    private var config: String {
        """
        {
          "mcpServers": {
            "openshelf": {
              "url": "\(MCPServer.endpoint)",
              "headers": { "Authorization": "Bearer \(MCPServer.token)" }
            }
          }
        }
        """
    }

    var body: some View {
        Form {
            Section {
                Toggle("Let AI assistants use OpenShelf", isOn: $prefs.mcpServer)
                if prefs.mcpServer {
                    LabeledContent("Status") {
                        if let error = server.lastError {
                            Text(error).foregroundStyle(.red)
                        } else {
                            Text(server.isRunning ? "Running" : "Starting…")
                                .foregroundStyle(server.isRunning ? .green : .secondary)
                        }
                    }
                }
            } header: {
                Text("MCP Server")
            } footer: {
                Text("Claude, Hermes, Cursor and other apps that speak the Model Context Protocol can list your shelves, search, update progress, rate and mark books as read. Only apps on this Mac with the token below can connect, and only while OpenShelf is open.")
                    .appFont(size: 11)
                    .foregroundStyle(.secondary)
            }

            if prefs.mcpServer {
                Section {
                    Toggle("Let them read my notes, quotes and reviews", isOn: $prefs.mcpNotes)
                } footer: {
                    Text("An assistant that runs in the cloud sends what it reads there. Reconnect the assistant after changing this.")
                        .appFont(size: 11)
                        .foregroundStyle(.secondary)
                }

                Section {
                    LabeledContent("Address") {
                        Text(MCPServer.endpoint).textSelection(.enabled).monospaced()
                    }
                    LabeledContent("Token") {
                        HStack {
                            Text(showToken ? MCPServer.token : String(repeating: "•", count: 16))
                                .textSelection(.enabled).monospaced().lineLimit(1)
                            Button(showToken ? "Hide" : "Show") { showToken.toggle() }
                        }
                    }
                    HStack {
                        Button(copied == "config" ? "Copied" : "Copy Configuration") { copy(config, as: "config") }
                        Button(copied == "token" ? "Copied" : "Copy Token") { copy(MCPServer.token, as: "token") }
                        Spacer()
                        Button("New Token") { server.resetToken(); copied = nil }
                    }
                } header: {
                    Text("Connect an assistant")
                } footer: {
                    Text("Paste the configuration into your assistant’s MCP settings. A new token disconnects every assistant using the old one.")
                        .appFont(size: 11)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func copy(_ text: String, as label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = label
    }
}
