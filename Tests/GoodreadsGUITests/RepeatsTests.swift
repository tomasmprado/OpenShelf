import XCTest
@testable import GoodreadsGUI

final class RepeatsTests: XCTestCase {
    private func copy(_ id: String, _ title: String, _ author: String, _ shelf: Shelf = .wantToRead) -> Repeats.Copy {
        .init(entry: makeEntry(id: id, title: title, author: author), shelf: shelf)
    }

    private func ids(_ groups: [[Repeats.Copy]]) -> [[String]] { groups.map { $0.map(\.id) } }

    func testTheWorkIdFindsAnEditionWithoutItsAuthor() {
        let books = [copy("1", "Memorial do Convento", "Autor Desconhecido"), copy("2", "Flores", "Afonso Cruz"),
                     copy("3", "Memorial do Convento", "José Saramago")]
        XCTAssertEqual(ids(Repeats.groups(books, works: ["1": "1517", "3": "1517"])), [["1", "3"]])
        XCTAssertEqual(ids(Repeats.groups(books, works: [:])), [], "Without it, the authors say otherwise")
    }

    func testTranslationsAndTitlesInCommon() {
        let books = [copy("1", "Memórias do subsolo", "Fyodor Dostoevsky", .read), copy("2", "Cadernos do Subterrâneo", "Fyodor Dostoevsky"),
                     copy("3", "Contos", "Eça de Queirós"), copy("4", "Contos", "Machado de Assis"), copy("5", "CONTOS", "Eça de Queirós")]
        XCTAssertEqual(ids(Repeats.groups(books, works: ["1": "9", "2": "9"])), [["1", "2"], ["3", "5"]])
        // Same title and author, but Goodreads knows them for two works.
        XCTAssertEqual(ids(Repeats.groups(books, works: ["3": "7", "5": "8"])), [])
    }

    func testVolumesAndOtherShelvesArentRepeats() {
        let books = [copy("1", "Os Irmãos Karamázov I", "Fyodor Dostoevsky", .read), copy("2", "Os Irmãos Karamázov II", "Fyodor Dostoevsky", .read),
                     copy("3", "Flores", "Afonso Cruz"), copy("3", "Flores", "Afonso Cruz", .fromSlug("favoritos"))]
        XCTAssertEqual(ids(Repeats.groups(books, works: ["1": "4", "2": "4"])), [])
    }
}

final class TriageTests: XCTestCase {
    func testTheLongestWaitingComeFirstAndTheKeptOnesWait() {
        let now = Date(), day = 86400.0
        let books = [makeEntry(id: "new", dateAdded: "Dec 20, 2026"), makeEntry(id: "b", dateAdded: "Jan 5, 2026"),
                     makeEntry(id: "a", dateAdded: "Jan 5, 2026"), makeEntry(id: "none")]
        XCTAssertEqual(Triage.pile(books, kept: [:], now: now).map(\.bookID), ["none", "a", "b", "new"])
        XCTAssertEqual(Triage.pile(books, kept: ["a": now - 10 * day, "b": now - 300 * day], now: now).map(\.bookID), ["none", "b", "new"])
    }
}

final class BorrowedTests: XCTestCase {
    private var lisbon: Calendar { var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Europe/Lisbon")!; return calendar }
    private func day(_ day: Int, _ hour: Int = 0) -> Date { lisbon.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))! }

    func testRemindsTheDayBeforeAndOnTheDay() {
        XCTAssertEqual(Borrowed.reminders(for: day(10, 18), now: day(2), calendar: lisbon), [day(9, 10), day(10, 10)])
        XCTAssertEqual(Borrowed.reminders(for: day(10), now: day(9, 12), calendar: lisbon), [day(10, 10)])
        XCTAssertEqual(Borrowed.reminders(for: day(10), now: day(10, 12), calendar: lisbon), [])
    }

    func testTheFirstToGiveBackComeFirst() {
        func loan(_ id: String, _ due: Date?) -> Loan { Loan(bookID: id, title: id, author: "", coverURLString: nil, person: "Rui", since: day(1), remind: due) }
        let books = ["a": loan("a", nil), "b": loan("b", day(20)), "c": loan("c", day(5))]
        XCTAssertEqual(Borrowed.sorted(books).map(\.bookID), ["c", "b", "a"])
    }

    func testDaysAwayCountsProgressAndReadingTime() {
        let progress = [ProgressPoint(date: day(2, 23), percent: 10)]
        let log = [ReadingRecord(bookID: "1", title: "", start: day(4, 23), seconds: 60, source: .kobo),
                   ReadingRecord(bookID: "2", title: "", start: day(9), seconds: 60, source: .kobo)]
        XCTAssertEqual(WhereWasI.daysAway("1", progress: progress, log: log, now: day(10, 1), calendar: lisbon), 6)
        XCTAssertEqual(WhereWasI.daysAway("1", progress: progress, log: [], now: day(3), calendar: lisbon), 1)
        XCTAssertNil(WhereWasI.daysAway("1", progress: [], log: [], now: day(3), calendar: lisbon))
    }
}

final class SpineTests: XCTestCase {
    func testPiecesOfOneSpineGoTogetherAndASecondReadingIsDropped() {
        let found: [SpineReader.Found] = [
            ("Serotonina", CGRect(x: 0.51, y: 0.45, width: 0.02, height: 0.2), 1),
            ("Michel Houellebecq", CGRect(x: 0.5, y: 0.2, width: 0.03, height: 0.2), 1),
            ("Michel Hou", CGRect(x: 0.5, y: 0.21, width: 0.03, height: 0.1), 0.5),       // the same, read another way round
            ("Os Maias", CGRect(x: 0.1, y: 0.2, width: 0.03, height: 0.3), 1),
            ("77", CGRect(x: 0.8, y: 0.2, width: 0.03, height: 0.3), 1), ("Borrão", CGRect(x: 0.9, y: 0.2, width: 0.03, height: 0.3), 0.3),
        ]
        XCTAssertEqual(SpineReader.spines(from: found).map(\.lines), [["Os Maias"], ["Michel Houellebecq", "Serotonina"]])
    }

    func testBoxesComeBackUpright() {
        let box = CGRect(x: 0.25, y: 0.75, width: 0.5, height: 0.125)
        XCTAssertEqual(SpineReader.upright(box, from: .right), CGRect(x: 0.75, y: 0.25, width: 0.125, height: 0.5))
        XCTAssertEqual(SpineReader.upright(box, from: .left), CGRect(x: 0.125, y: 0.25, width: 0.125, height: 0.5))
    }

    func testTheRightBookIsSurerThanOneThatOnlySharesWords() {
        func book(_ title: String, _ author: String) -> Book { Book(id: "1", title: title, author: author, coverURL: nil, rating: nil) }
        let text = "FIODOR DOSTOIEVSKI CR1ME E CASTIGO"
        XCTAssertEqual(SpineReader.match(book("Crime e Castigo", "Fiódor Dostoiévski"), text), 1)
        XCTAssertLessThan(SpineReader.match(book("Crime no Expresso do Oriente", "Agatha Christie"), text), 0.4)
        XCTAssertLessThan(SpineReader.match(book("Crime e Castigo", "Outra Pessoa"), text), 0.8, "Not ticked by itself")
        XCTAssertTrue(SpineReader.isNearly("houellereco", "houellebecq"))
        XCTAssertFalse(SpineReader.isNearly("maias", "meios"))
    }
}
