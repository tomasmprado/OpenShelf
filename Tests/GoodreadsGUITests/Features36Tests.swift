import AppKit
import WebKit
import XCTest
@testable import GoodreadsGUI

final class RereadTests: XCTestCase {

    func testSplitsGoodreadsDates() {
        XCTAssertEqual(ReadDates.split("Jan 5, 2020 Nov 02, 2026"), ["Nov 02, 2026", "Jan 5, 2020"], "newest first")
        XCTAssertEqual(ReadDates.split("Oct 03, 2015 not set"), ["Oct 03, 2015"], "a read without a date isn't counted")
        XCTAssertEqual(ReadDates.split("May 25, 2024 May 25, 2024"), ["May 25, 2024"], "Goodreads can list a day twice")
        XCTAssertEqual(ReadDates.split("Mar 2019"), ["Mar 2019"])
        XCTAssertEqual(ReadDates.split("not set not set"), [])
    }

    func testRowsKeepEveryDate() throws {
        let raw = #"{"ok":true,"rows":[{"bookId":"1","title":"A","author":"B","dateRead":"Nov 02, 2026 Jan 5, 2020"},{"bookId":"2","title":"C","author":"D","dateRead":"Nov 02, 2026 not set"},{"bookId":"3","title":"E","author":"F","dateRead":"not set not set"}]}"#
        let entries = ShelfLibrary.entries(from: try XCTUnwrap(ShelfLibrary.decodeEnvelope(raw).rows))
        XCTAssertEqual(entries.map(\.dateRead), ["Nov 02, 2026", "Nov 02, 2026", nil])
        XCTAssertEqual(entries.map(\.readDates), [["Nov 02, 2026", "Jan 5, 2020"], nil, nil])
        XCTAssertEqual(entries[0].withTitle("New").readDates?.count, 2, "a cleaned-up title keeps the dates")
    }

    func testEveryReadCountsInItsYear() {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        var twice = makeEntry(id: "1", title: "Twice", dateRead: "Nov 02, 2026")
        twice.readDates = ["Nov 02, 2026", "Jan 5, 2024"]
        // As caches from before 3.6 have it.
        let old = makeEntry(id: "2", title: "Old", dateRead: "Mar 1, 2026 Mar 1, 2024")
        let once = makeEntry(id: "3", title: "Once", dateRead: "Feb 1, 2025")
        let stats = ReadingStats.compute(from: [twice, old, once], extras: ["1": BookExtras(pages: 100, genres: [])],
                                         now: now, calendar: calendar)
        XCTAssertEqual(stats.totalRead, 3, "still three books")
        XCTAssertEqual(stats.byYear.map(\.count), [2, 1, 2])
        XCTAssertEqual(stats.pagesByYear.map(\.count), [100, 0, 100])
        XCTAssertEqual(stats.reread.map(\.title), ["Old", "Twice"])
        XCTAssertEqual(YearWrap.compute(read: [twice, old, once], extras: [:], year: 2024, calendar: calendar).books.map(\.id), ["1", "2"])
        XCTAssertEqual(ShelfFilters.years(in: [twice, once], calendar: calendar), [2026, 2025, 2024])
    }

    func testEarlierReadsAreAddedBack() {
        let entry = makeEntry(id: "1", dateRead: "Nov 02, 2026"), other = makeEntry(id: "2", dateRead: "Nov 02, 2026")
        let result = EarlierReads.apply(["1": ["Jan 5, 2020", "Nov 02, 2026"]], to: [entry, other])
        XCTAssertEqual(result[0].readDates, ["Nov 02, 2026", "Jan 5, 2020"])
        XCTAssertEqual(result[1], other)
    }
}

/// `WebScripts.parseRows` on a shelf page's own markup, in a real web view.
final class ShelfPageScriptTests: XCTestCase {
    @MainActor
    func testReadsDatesAndReviews() async throws {
        func row(_ id: Int, dates: String, review: String) -> String {
            """
            <tr id="review_\(id)" class="bookalike review">
            <td class="field title"><label>title</label><div class="value"><a href="/book/show/\(id)-x">Book \(id)</a></div></td>
            <td class="field author"><label>author</label><div class="value"><a>Saramago, José</a></div></td>
            <td class="field review" style="display: none"><label>review</label><div class="value">\(review)<div class="clear"></div></div></td>
            <td class="field date_read"><label>date read</label><div class="value">\(dates)</div></td></tr>
            """
        }
        func date(_ text: String) -> String {
            "<div class=\"date_row\"><div class=\"editable_date date_read_x\"><span class=\"date_read_value\">\(text)</span></div></div>"
        }
        let html = "<html><body><table>"
            + row(1, dates: date("Nov 02, 2026") + date("Jan 05, 2020"), review: """
                <span id="freeTextContainerreview11">Um livro que</span>
                <span id="freeTextreview11" style="display:none">Um livro que<br /><br />muda tudo &amp; mais.</span>
                <a href="#">...more</a>
                """)
            + row(2, dates: date("Oct 03, 2015") + "<div class=\"date_row\"><span class=\"greyText\">not set</span></div>",
                  review: "<span id=\"freeTextContainerreview12\">Curta.</span>")
            + row(3, dates: "<span class=\"greyText\">not set</span>", review: "<span class=\"greyText\">None</span>")
            + "</table></body></html>"
        let script = WebScripts.dom + """
        const doc = new DOMParser().parseFromString(html, 'text/html');
        return JSON.stringify({ ok: true, rows: parseRows(doc) });
        """
        let page = WKWebView(frame: .zero)
        let raw = try await page.callAsyncJavaScript(script, arguments: ["html": html], in: nil, contentWorld: .page)
        let rows = try XCTUnwrap(ShelfLibrary.decodeEnvelope(try XCTUnwrap(raw as? String)).rows)
        XCTAssertEqual(rows.map(\.review), ["Um livro que\n\nmuda tudo & mais.", "Curta.", ""])
        XCTAssertEqual(ShelfLibrary.entries(from: rows).map(\.readDateTexts),
                       [["Nov 02, 2026", "Jan 05, 2020"], ["Oct 03, 2015"], []])
        XCTAssertEqual(rows.first?.author, "José Saramago")
    }
}

final class OfferTests: XCTestCase {
    private func price(_ amount: Double, _ currency: String = "EUR", daysAgo: Double? = 1) -> PriceWatch.Price {
        PriceWatch.Price(amount: amount, formatted: "\(amount)", currency: currency, url: URL(string: "https://x.example")!,
                         checked: daysAgo.map { Date(timeIntervalSinceNow: -$0 * 86400) })
    }

    func testCheapestFreshPriceWins() {
        let offers = PriceWatch.offers(["1": price(9), "wook:1": price(4.5), "2": price(3), "wook:2": price(12),
                                        "3": price(1, daysAgo: 30), "4": price(1, daysAgo: nil), "wook:5": price(7)])
        XCTAssertEqual(offers["1"]?.store, "Wook")
        XCTAssertEqual(offers["2"]?.store, "Apple Books")
        XCTAssertNil(offers["3"], "too old to trust")
        XCTAssertNil(offers["4"], "from before prices had a date")
        XCTAssertEqual(offers["5"]?.price.amount, 7)
    }

    func testSortsAndFilters() {
        let entries = ["1", "2", "3", "4"].map { makeEntry(id: $0) }
        let offers = PriceWatch.offers(["2": price(8), "4": price(2)])
        XCTAssertEqual(ShelfSortOrder.price.sorted(entries, prices: offers).map(\.id), ["4", "2", "1", "3"])
        var filters = ShelfFilters()
        filters.smart = .cheap
        XCTAssertEqual(entries.filter { filters.matches($0, extras: [:], prices: offers) }.map(\.id), ["4"])
    }

    func testAStudyGuideIsNotTheBook() {
        func book(_ id: String, _ title: String, _ author: String) -> Book {
            Book(id: id, title: title, author: author, coverURL: nil, rating: nil)
        }
        let guide = book("0", "Aparição: Análise de livro", "Resumos Rápidos")
        XCTAssertNil(PriceWatch.match([guide], title: "Aparição", author: "Vergílio Ferreira"))
        XCTAssertEqual(PriceWatch.match([guide, book("1", "Aparição", "Vergílio Ferreira")], title: "Aparição", author: "Vergílio Ferreira")?.id, "1")
        XCTAssertEqual(PriceWatch.match([book("2", "Good Omens", "Neil Gaiman & Terry Pratchett")], title: "Good Omens", author: "Terry Pratchett")?.id, "2")
    }

    func testOldSavedPricesStillRead() throws {
        let old = #"{"amount":5,"formatted":"5 €","currency":"EUR","url":"https://x.example"}"#
        XCTAssertNil(try JSONDecoder().decode(PriceWatch.Price.self, from: Data(old.utf8)).checked)
    }
}

final class BiblioLEDTests: XCTestCase {
    func testSearchesTheRegionByTitleAndAuthor() {
        XCTAssertEqual(BiblioLED.url(title: "Os Maias", author: "Eça de Queirós", region: "aml")?.absoluteString,
                       "https://aml.biblioled.gov.pt/resources?q=Os%20Maias&author=E%C3%A7a%20de%20Queir%C3%B3s")
        XCTAssertEqual(BiblioLED.url(title: "T", author: "", region: "")?.path, "/find_library")
        XCTAssertEqual(BiblioLED.url(title: "T", author: "", region: "evil.example/")?.host, "www.biblioled.gov.pt")
        XCTAssertTrue(StoreLinks.links(title: "T", author: "A", region: "PT", biblioLED: "ave").contains { $0.url.host == "ave.biblioled.gov.pt" })
        XCTAssertFalse(StoreLinks.links(title: "T", author: "A", region: "US", biblioLED: "ave").contains { $0.name == "BiblioLED" })
    }
}

final class LoanTests: XCTestCase {
    func testDueLoansComeFirst() {
        func loan(_ id: String, daysAgo: Double, due: Double?) -> Loan {
            Loan(bookID: id, title: id, author: "", coverURLString: nil, person: "Ana",
                 since: Date(timeIntervalSinceNow: -daysAgo * 86400), remind: due.map { Date(timeIntervalSinceNow: $0 * 86400) })
        }
        let loans = [loan("new", daysAgo: 1, due: nil), loan("old", daysAgo: 90, due: 5), loan("due", daysAgo: 40, due: -1)]
        XCTAssertEqual(Loans.sorted(Dictionary(uniqueKeysWithValues: loans.map { ($0.bookID, $0) })).map(\.bookID), ["due", "old", "new"])
    }
}

final class MarkdownExportTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func item(_ id: String, _ title: String, quotes: [String] = ["Uma\nduas"], note: String = "Nota") -> MarkdownExport.Item {
        var entry = makeEntry(id: id, title: title, author: "Autor", rating: 4, dateRead: "Nov 02, 2026")
        entry.readDates = ["Nov 02, 2026", "Aug 1, 2020"]      // summer time: not 31 July
        return .init(book: QuoteBook(bookID: id, title: title, author: "Autor", coverURL: nil,
                                     quotes: quotes.enumerated().map { SavedQuote(bookID: id, index: $0.offset, text: $0.element) },
                                     updated: Date(), note: note),
                     entry: entry, review: "Gostei")
    }

    private func read(_ name: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    func testText() {
        let text = MarkdownExport.text(for: item("7", "O \"Livro\""))
        XCTAssertTrue(text.hasPrefix("---\ntitle: \"O \\\"Livro\\\"\"\nauthor: \"Autor\"\nrating: 4\nread: [2026-11-02, 2020-08-01]\n"), text)
        XCTAssertTrue(text.contains("\n> Uma\n> duas\n"))
        XCTAssertTrue(text.contains("\nNota\n") && text.contains("\nGostei\n"))
    }

    func testExportingAgainKeepsWhatYouWrote() throws {
        XCTAssertEqual(try MarkdownExport.write([item("7", "Livro")], to: folder), 1)
        let file = folder.appendingPathComponent("Livro.md")
        try (read("Livro.md") + "\nAs minhas ideias\n").write(to: file, atomically: true, encoding: .utf8)
        _ = try MarkdownExport.write([item("7", "Livro", quotes: ["Outra"])], to: folder)
        let text = try read("Livro.md")
        XCTAssertTrue(text.contains("> Outra") && !text.contains("> Uma"))
        XCTAssertTrue(text.hasSuffix("\nAs minhas ideias\n"))
        _ = try MarkdownExport.write([item("7", "Livro", quotes: ["Outra"])], to: folder)
        XCTAssertEqual(try read("Livro.md"), text, "and it doesn't grow")
    }

    func testNeverTouchesYourOwnFilesOrMixesBooks() throws {
        try "meu".write(to: folder.appendingPathComponent("Livro.md"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try MarkdownExport.write([item("7", "Livro"), item("8", "livro")], to: folder), 2)
        XCTAssertEqual(try read("Livro.md"), "meu")
        // The other way round, each book still finds its own file.
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(before.count, 3)
        _ = try MarkdownExport.write([item("8", "livro"), item("7", "Livro")], to: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), before)
    }

    func testFileNames() {
        XCTAssertEqual(MarkdownExport.fileName("Quem? Eu: 1/2 #3"), "Quem Eu 1 2 3")
        XCTAssertEqual(MarkdownExport.fileName("../../etc"), "etc")
        XCTAssertFalse(MarkdownExport.fileName("???").isEmpty)
    }
}

final class PageReaderTests: XCTestCase {
    func testJoinsLines() {
        XCTAssertEqual(PageReader.join(["Se podes olhar, vê. Se po-", "des ver, repara."]), "Se podes olhar, vê. Se podes ver, repara.")
        XCTAssertEqual(PageReader.join(["E ela disse-", "lhe que não."]), "E ela disse-lhe que não.")
        XCTAssertEqual(PageReader.join(["disse-", "-lhe que não"]), "disse-lhe que não")
        XCTAssertEqual(PageReader.join(["Trás-os-", "Montes"]), "Trás-os-Montes")
        XCTAssertEqual(PageReader.join(["Uma pausa -", "longa"]), "Uma pausa - longa")
        XCTAssertEqual(PageReader.join([]), "")
    }

    func testReadsTheLeftPageFirst() {
        func line(_ text: String, _ x: Double, _ y: Double, _ width: Double) -> (text: String, box: CGRect) {
            (text, CGRect(x: x, y: y, width: width, height: 0.04))
        }
        let spread = [line("d", 0.55, 0.1, 0.4), line("a", 0.05, 0.1, 0.4), line("e", 0.55, 0.2, 0.4),
                      line("b", 0.05, 0.2, 0.4), line("f", 0.55, 0.3, 0.4), line("c", 0.05, 0.3, 0.4)]
        XCTAssertEqual(PageReader.ordered(spread).map(\.text), ["a", "b", "c", "d", "e", "f"])
        let single = [line("2b", 0.6, 0.205, 0.3), line("1", 0.05, 0.1, 0.9), line("2a", 0.05, 0.2, 0.5)]
        XCTAssertEqual(PageReader.ordered(single).map(\.text), ["1", "2a", "2b"])
    }

    /// The whole way, on a picture of a page: Vision, the order and the joining.
    func testReadsAPortuguesePage() async throws {
        let page = ["Penso que não cegámos, penso que estamos", "cegos, Cegos que vêem, Cegos que, ven-", "do, não vêem."]
        let context = try XCTUnwrap(CGContext(data: nil, width: 1400, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 1400, height: 500))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, line) in page.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 80, y: 360 - index * 100),
                                    withAttributes: [.font: NSFont(name: "Georgia", size: 56) ?? .systemFont(ofSize: 56),
                                                     .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        let lines = await PageReader.read(try XCTUnwrap(context.makeImage()))
        XCTAssertEqual(PageReader.join(lines.map(\.text)),
                       "Penso que não cegámos, penso que estamos cegos, Cegos que vêem, Cegos que, vendo, não vêem.")
    }
}

final class NotesToolTests: XCTestCase {
    @MainActor
    func testMatchesNotesQuotesAndReviews() {
        func item(_ id: String, _ title: String, quotes: [String], review: String = "") -> MarkdownExport.Item {
            .init(book: QuoteBook(bookID: id, title: title, author: "José Saramago", coverURL: nil,
                                  quotes: quotes.enumerated().map { SavedQuote(bookID: id, index: $0.offset, text: $0.element) },
                                  updated: Date()), review: review)
        }
        let items = [item("1", "Cegueira", quotes: ["Se podes olhar, vê", "Outra"], review: "Forte"), item("2", "Caim", quotes: ["Nada"], review: "Um olhar novo")]
        let found = MCPTools.matching(items, query: "olhar", bookID: nil)
        XCTAssertEqual(found.map(\.book.bookID), ["1", "2"])
        XCTAssertEqual(found[0].book.quotes.map(\.text), ["Se podes olhar, vê"], "only the quote that matches")
        XCTAssertEqual(found[0].review, "")
        XCTAssertEqual(found[1].book.quotes, [])
        XCTAssertEqual(MCPTools.matching(items, query: "saramago", bookID: "2").first?.book.quotes.count, 1, "an author brings the whole book")
        XCTAssertEqual(MCPTools.matching(items, query: nil, bookID: nil).count, 2)
    }

    @MainActor
    func testNotesAreOnlyOfferedWhenAllowed() {
        XCTAssertFalse(MCPTools.tools(withNotes: false).contains { $0.name == "search_notes" })
        XCTAssertTrue(MCPTools.tools(withNotes: false).contains { $0.name == "reading_stats" })
        XCTAssertTrue(MCPTools.tools(withNotes: true).contains { $0.name == "search_notes" })
    }
}

/// Writes to the app's own folder, so it only runs in a throwaway home:
/// `CFFIXED_USER_HOME=/tmp/somewhere swift test`. Notes go straight to the
/// cache: `BookNotes.save` also updates the widgets, whose settings need the Keychain.
final class KeptDataTests: XCTestCase {
    func testOldBackupsLeaveNewKindsOfDataAlone() async throws {
        let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] ?? ""
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try XCTSkipUnless(!home.isEmpty && support.resolvingSymlinksInPath().path
            .hasPrefix(URL(fileURLWithPath: home).resolvingSymlinksInPath().path + "/"), "needs a throwaway home, not \(support.path)")

        // What an earlier run in the same home left.
        for namespace in DataCache.keptNamespaces { try? FileManager.default.removeItem(at: support.appendingPathComponent("GoodreadsGUI/cache/\(namespace)")) }

        let loan = Loan(bookID: "1", title: "T", author: "A", coverURLString: nil, person: "Ana", since: Date())
        await Loans.set(loan, for: "1")
        await MyReviews.keep(["1": "Boa", "2": ""])
        await DataCache.shared.write(["1": BookNote(quotes: ["Citação"])], "notes", "all")
        let full = await DataCache.shared.keptFiles()
        XCTAssertEqual(Set(full.keys), ["loans", "reviews", "notes"])

        await DataCache.shared.restoreKept(["progress-history": [:]])       // a backup from 3.5, without notes
        var people = await Loans.all().values.map(\.person)
        XCTAssertEqual(people, ["Ana"])
        var quotes = await BookNotes.note(for: "1").quotes
        XCTAssertEqual(quotes, [], "what 3.5 did back up is replaced, as before")

        await Loans.set(nil, for: "1")
        await DataCache.shared.restoreKept(full)
        people = await Loans.all().values.map(\.person)
        quotes = await BookNotes.note(for: "1").quotes
        let reviews = await MyReviews.all()
        XCTAssertEqual(people, ["Ana"])
        XCTAssertEqual(quotes, ["Citação"])
        XCTAssertEqual(reviews, ["1": "Boa"])

        // Reading a book again keeps the date it had.
        await EarlierReads.keep(["Jan 5, 2020"], for: "9")
        await EarlierReads.keep(["Nov 02, 2026", "Jan 5, 2020"], for: "9")
        await EarlierReads.keep([], for: "10")
        let earlier = await EarlierReads.all()
        XCTAssertEqual(earlier, ["9": ["Nov 02, 2026", "Jan 5, 2020"]])
    }
}
