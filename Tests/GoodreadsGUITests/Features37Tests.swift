import PDFKit
import XCTest
@testable import GoodreadsGUI

final class ReviewTests: XCTestCase {
    func testAReviewLeavesTheFinishDateAlone() {
        let now = Date()
        let read = [makeEntry(id: "1", dateRead: "May 3, 2019")]
        XCTAssertNil(ShelfEntry.finishDate(of: "1", read: read, now: now), "read in 2019: keep that")
        XCTAssertEqual(ShelfEntry.finishDate(of: "2", read: read, now: now), now)
    }

    func testOnlyAChangedReviewIsSent() {
        XCTAssertEqual(ReviewEditor.note(" Boa \n", posted: "Boa"), "", "a new rating alone mustn't rewrite the review")
        XCTAssertEqual(ReviewEditor.note("Muito boa", posted: "Boa"), "Muito boa")
        XCTAssertEqual(ReviewEditor.note("", posted: "Boa"), "")
    }
}

final class QuoteDetailTests: XCTestCase {
    private let notes = ["1": BookNote(quotes: ["Se podes olhar, vê.", "Outra"]), "2": BookNote(text: "Só uma nota")]
    private var books: [QuoteBook] {
        QuoteLibrary.books(notes: notes, shelves: [makeEntry(id: "1", title: "Ensaio sobre a Cegueira", author: "José Saramago"), makeEntry(id: "2", title: "Caim")],
                           details: [QuoteDetail.key("Se podes olhar, vê.", in: "1"): QuoteDetail(page: "112", themes: ["Olhar", "ética"]),
                                     QuoteDetail.key("Outra", in: "2"): QuoteDetail(page: "9")])
    }

    func testPagesAndThemesReachTheirQuote() throws {
        let book = try XCTUnwrap(books.first { $0.bookID == "1" })
        XCTAssertEqual(book.quotes.map(\.detail.page), ["112", ""], "the same words in another book are another quote")
        XCTAssertEqual(QuoteLibrary.citation(book.quotes[0], in: book), "“Se podes olhar, vê.” — José Saramago, Ensaio sobre a Cegueira, p. 112")
        XCTAssertEqual(QuoteLibrary.citation(book.quotes[1], in: book), "“Outra” — José Saramago, Ensaio sobre a Cegueira")
    }

    func testThemes() {
        XCTAssertEqual(QuoteDetail.themes(from: " amor, Morte ,, AMOR ,"), ["amor", "Morte"])
        XCTAssertEqual(QuoteLibrary.themes(in: books), ["ética", "Olhar"])
        XCTAssertEqual(QuoteLibrary.filter(books, "", theme: "olhar").flatMap(\.quotes).map(\.text), ["Se podes olhar, vê."])
        XCTAssertEqual(QuoteLibrary.filter(books, "outra", theme: "olhar"), [])
        XCTAssertEqual(QuoteLibrary.filter(books, "ética").flatMap(\.quotes).count, 1, "searching finds themes too")
    }

    func testMarkdownHasThePageAndTags() throws {
        let book = try XCTUnwrap(books.first { $0.bookID == "1" })
        let text = MarkdownExport.text(for: .init(book: book))
        XCTAssertTrue(text.contains("> Se podes olhar, vê.\n>\n> — p. 112 #Olhar #ética\n\n> Outra\n\n"), text)
    }

    func testFindsThePrintedPageNumber() {
        func line(_ id: Int, _ text: String, x: CGFloat, y: CGFloat) -> PageLine {
            PageLine(id: id, text: text, box: CGRect(x: x, y: y, width: 0.3, height: 0.03))
        }
        let spread = [line(0, "um", x: 0.05, y: 0.1), line(1, "1984", x: 0.05, y: 0.3), line(2, "dois", x: 0.05, y: 0.8), line(3, "— 112 —", x: 0.05, y: 0.95),
                      line(4, "três", x: 0.6, y: 0.1), line(5, "quatro", x: 0.6, y: 0.8), line(6, "113", x: 0.6, y: 0.95)]
        XCTAssertEqual(PageReader.pageNumber(in: spread, near: 0...2), "112")
        XCTAssertEqual(PageReader.pageNumber(in: spread, near: 4...5), "113")
        XCTAssertNil(PageReader.pageNumber(in: Array(spread.prefix(3)), near: 0...0), "a year in the text isn't a page number")
    }
}

final class QuoteBookPDFTests: XCTestCase {
    func testEveryWordIsThereAndHeadingsKeepTheirQuotes() throws {
        let long = (1...900).map { "palavra\($0)" }.joined(separator: " ")
        var books: [QuoteBook] = []
        for index in 1...14 {
            let id = "\(index)"
            let quotes = [SavedQuote(bookID: id, index: 0, text: index == 3 ? long : "Citação curta número \(index), com algumas palavras para encher mais do que uma linha.",
                                     detail: QuoteDetail(page: "\(100 + index)"))]
            books.append(QuoteBook(bookID: id, title: "Livro \(index)", author: "Autora \(index)", coverURL: nil, quotes: quotes, updated: Date()))
        }
        books.append(QuoteBook(bookID: "x", title: "Sem citações", author: "", coverURL: nil, quotes: [], updated: Date(), note: "Nota"))
        let document = try XCTUnwrap(PDFDocument(data: QuoteBookPDF.data(books, theme: "olhar", owner: "Ana Reis")))
        let pages = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }
        XCTAssertGreaterThan(pages.count, 5)
        XCTAssertTrue(pages[0].contains("olhar") && pages[0].contains("Ana Reis"))
        let words = Set(pages.joined(separator: "\n").components(separatedBy: .whitespacesAndNewlines))
        // A word cut at the end of a line comes in two pieces.
        XCTAssertGreaterThan((1...900).filter { words.contains("palavra\($0)") }.count, 780)
        XCTAssertTrue(words.contains("palavra1") && words.contains("palavra900"))
        XCTAssertFalse(pages.joined().contains("Sem citações"))
        for index in 1...14 where index != 3 {
            let page = try XCTUnwrap(pages.first { $0.contains("Autora \(index)\n") }, "Livro \(index)")
            XCTAssertTrue(page.contains("número \(index),"), "Livro \(index) is a heading alone at the foot of a page")
        }
    }
}

final class AtHomeTests: XCTestCase {
    func testFindsAnotherEditionOfTheSameBook() {
        let copy = OwnedBook(bookID: "10", title: "Os Maias", author: "Eça de Queirós", coverURLString: nil, place: "Sala")
        let index = OwnedBook.index(["10": copy])
        XCTAssertEqual(index["10"], copy)
        XCTAssertEqual(index[OwnedBook.workKey("OS MAIAS", "Eça de Queiros")], copy)
        XCTAssertNil(index[OwnedBook.workKey("Os Maias", "Outra Pessoa")])
        var filters = ShelfFilters()
        filters.smart = .atHome
        XCTAssertTrue(filters.matches(makeEntry(), extras: [:], isAtHome: true))
        XCTAssertFalse(filters.matches(makeEntry(), extras: [:]))
    }

    func testABookGoodreadsDoesntHaveIsntTakenForOne() {
        func book(_ id: String) -> Book { OwnedBook(bookID: id, title: "T", author: "A", coverURLString: nil, place: "").asBook }
        XCTAssertEqual(book("58656585").goodreadsID, "58656585")
        XCTAssertNil(book("9789722000314").goodreadsID)
        XCTAssertEqual(book("9789722000314").isbn, "9789722000314")
        XCTAssertNil(book("gb:abc").goodreadsID)
        XCTAssertEqual(book("gb:abc").id, "gb:abc")
    }

    func testTheMarkIsKeptAndSyncedApartFromTheBook() async {
        XCTAssertTrue(DataCache.keptNamespaces.contains("not-to-read"))
        XCTAssertTrue(DataCache.keptSince36.contains("not-to-read"), "an older backup mustn't empty it")
        XCTAssertTrue(SyncDataset.cacheNamespaces.contains("not-to-read"))
        await OwnedBook.unwanted.set(Date(), for: "10")
        let synced = await SyncDataset.all.first { $0.name == "not-to-read" }?.read()
        XCTAssertEqual(synced?.keys.sorted(), ["10"])
        await OwnedBook.unwanted.set(nil, for: "10")
        let left = await OwnedBook.unwanted.all()
        XCTAssertTrue(left.isEmpty)
        await DataCache.shared.restoreKept(["not-to-read": [:]])       // nothing left for the other tests
    }
}

final class CenturyTests: XCTestCase {
    func testNumbers() {
        XCTAssertEqual([1, 100, 101, 1888, 1900, 1901, 2000, 2001].map(Century.number), [1, 1, 2, 19, 19, 20, 20, 21])
        XCTAssertEqual([-1, -100, -101, -725].map(Century.number), [-1, -1, -2, -8])
        XCTAssertEqual([1, 4, 9, 14, 19, 20, 21].map(Century.roman), ["I", "IV", "IX", "XIV", "XIX", "XX", "XXI"])
    }

    func testYearsBeforeChrist() throws {
        let calendar = Calendar(identifier: .gregorian)
        let homer = try XCTUnwrap(calendar.date(from: DateComponents(era: 0, year: 725, month: 6, day: 1)))
        XCTAssertEqual(Century.year(of: homer), -725)
        XCTAssertEqual(Century.year(of: try XCTUnwrap(calendar.date(from: DateComponents(year: 1888, month: 6)))), 1888)
    }

    func testGroupsOldestFirst() {
        let entries = [makeEntry(id: "1", title: "Os Maias"), makeEntry(id: "2", title: "Odisseia"), makeEntry(id: "3", title: "Dom Casmurro"), makeEntry(id: "4")]
        let groups = Century.group(entries, years: ["1": 1888, "2": -725, "3": 1899])
        XCTAssertEqual(groups.map(\.number), [-8, 19])
        XCTAssertEqual(groups[1].books.map(\.entry.title), ["Os Maias", "Dom Casmurro"])
    }

    func testExtrasFromBeforeStillLoad() throws {
        let old = Data(#"{"pages": 300, "genres": ["Classics"]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(BookExtras.self, from: old).year)
    }
}

final class ForecastTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func days(_ date: Date?) -> Int? { date.map { Int(($0.timeIntervalSince(now) / 86400).rounded()) } }

    func testBooksOneAfterAnother() throws {
        let read = (1...4).map { makeEntry(id: "r\($0)", dateRead: goodreadsDateString(daysAgo: 30 * $0, from: now)) }
            + [makeEntry(id: "old", dateRead: goodreadsDateString(daysAgo: 500, from: now))]
        var pages = ["old": 9000]
        for index in 1...4 { pages["r\(index)"] = 365 }
        let pace = try XCTUnwrap(ReadingForecast.pace(read: read, pages: pages, now: now))
        XCTAssertEqual(pace, .init(pagesPerDay: 4, usualPages: 365), "only the last twelve months count")

        pages["now"] = 400; pages["a"] = 200
        let dates = ReadingForecast.dates(reading: [makeEntry(id: "now", progress: 50)], queue: [makeEntry(id: "a"), makeEntry(id: "b")], pages: pages, pace: pace, now: now)
        XCTAssertEqual(days(dates["a"]), 100, "what's left of the current one, then this")
        XCTAssertEqual(days(dates["b"]), 191, "unknown length: the usual one")
        XCTAssertNil(ReadingForecast.pace(read: Array(read.prefix(2)), pages: pages, now: now), "too little to go by")
    }

    func testLastYearUpToTheSameDay() {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 9))!
        let entries = [makeEntry(id: "1", dateRead: "Jun 15, 2025"), makeEntry(id: "2", dateRead: "Jun 16, 2025"), makeEntry(id: "3", dateRead: "Jan 2, 2025"),
                       makeEntry(id: "4", dateRead: "Feb 2, 2026"), makeEntry(id: "5", dateRead: "Mar 1, 2024")]
        let stats = ReadingStats.compute(from: entries, extras: ["1": BookExtras(pages: 100, genres: []), "2": BookExtras(pages: 900, genres: [])],
                                         now: now, calendar: calendar)
        XCTAssertEqual(stats.lastYearByNow, .init(books: 2, pages: 100))
        XCTAssertEqual(stats.readThisYear, 1)
    }
}

final class WordTests: XCTestCase {
    func testSearchAndOrder() {
        let old = SavedWord(id: "a", word: "alpendre", sentence: "Sentou-se no alpendre.", added: Date(timeIntervalSince1970: 1))
        let new = SavedWord(id: "b", word: "quimera", title: "Os Maias", added: Date(timeIntervalSince1970: 2))
        let words = ["a": old, "b": new]
        XCTAssertEqual(SavedWord.newestFirst(words).map(\.word), ["quimera", "alpendre"])
        XCTAssertEqual(SavedWord.newestFirst(words, matching: "maias").map(\.word), ["quimera"])
        XCTAssertEqual(SavedWord.newestFirst(words, matching: "SENTOU").map(\.word), ["alpendre"])
    }

    func testNonsenseHasNoDefinition() {
        XCTAssertNil(SavedWord.look(up: "xqzzyqx"))
        XCTAssertNil(SavedWord.look(up: "  "))
    }
}

/// Needs a throwaway home, like `KeptDataTests`.
final class DraftTests: XCTestCase {
    func testDraftsAndQuoteDetails() async throws {
        let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] ?? ""
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try XCTSkipUnless(!home.isEmpty && support.resolvingSymlinksInPath().path
            .hasPrefix(URL(fileURLWithPath: home).resolvingSymlinksInPath().path + "/"), "needs a throwaway home, not \(support.path)")

        await MyReviews.keep(["d1": "Publicada"])
        await ReviewDrafts.save("Publicada, com mais", for: "d1")
        var draft = await ReviewDrafts.store.all()["d1"]
        XCTAssertEqual(draft, "Publicada, com mais")
        await ReviewDrafts.save("Publicada ", for: "d1")
        draft = await ReviewDrafts.store.all()["d1"]
        XCTAssertNil(draft, "the same as on Goodreads isn't a draft")
        await ReviewDrafts.save("  ", for: "d1")
        draft = await ReviewDrafts.store.all()["d1"]
        XCTAssertNil(draft)

        await QuoteDetail.save(QuoteDetail(page: "7"), for: "Velha", in: "d1")
        await QuoteDetail.save(QuoteDetail(page: "8"), for: "Nova", replacing: "Velha", in: "d1")
        let details = await QuoteDetail.store.all()
        XCTAssertEqual(details[QuoteDetail.key("Nova", in: "d1")]?.page, "8")
        XCTAssertNil(details[QuoteDetail.key("Velha", in: "d1")])
        XCTAssertTrue(DataCache.keptNamespaces.isSuperset(of: ["quote-details", "review-drafts", "owned", "words"]))
        XCTAssertTrue(SyncDataset.cacheNamespaces.isSuperset(of: ["quote-details", "review-drafts", "owned", "words"]))
        await DataCache.shared.restoreKept(["reviews": [:], "review-drafts": [:], "quote-details": [:]])       // nothing left for the other tests
    }
}
