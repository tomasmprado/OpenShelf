import XCTest
@testable import GoodreadsGUI

/// What the shelves show before Goodreads has answered.
final class InstantChangeTests: XCTestCase {
    private let shelves = ["to-read": [makeEntry(id: "1", title: "A"), makeEntry(id: "2", title: "B")],
                           "currently-reading": [makeEntry(id: "3", title: "C", dateRead: "Feb 01, 2024", progress: 40)],
                           "read": [], "poesia": [makeEntry(id: "1", title: "A")]]

    private func ids(_ shelves: [String: [ShelfEntry]], _ name: String) -> [String]? { shelves[name]?.map(\.bookID) }

    func testMovingLeavesTheOldShelfAndKeepsYourOwnShelves() {
        let after = PendingChange.add(bookID: "1", title: "A", shelf: "currently-reading").applied(to: shelves)
        XCTAssertEqual(ids(after, "to-read"), ["2"])
        XCTAssertEqual(ids(after, "currently-reading"), ["1", "3"])
        XCTAssertEqual(ids(after, "poesia"), ["1"])
        let stacked = PendingChange.add(bookID: "2", title: "B", shelf: "poesia").applied(to: shelves)
        XCTAssertEqual(ids(stacked, "to-read"), ["1", "2"], "your own shelves don't take it off the others")
        XCTAssertEqual(ids(stacked, "poesia"), ["2", "1"])
    }

    func testUndoingAMovePutsItBack() {
        let moved = PendingChange.add(bookID: "3", title: "C", shelf: "to-read").applied(to: shelves)
        XCTAssertNil(moved["to-read"]?.first?.progress)
        let back = PendingChange.add(bookID: "3", title: "C", shelf: "currently-reading").applied(to: moved)
        XCTAssertEqual(ids(back, "currently-reading"), ["3"])
        XCTAssertEqual(ids(back, "to-read"), ["1", "2"])
    }

    func testABookFromSearchAppearsOnceAndOnlyOnLoadedShelves() {
        let new = makeEntry(id: "9", title: "New")
        let change = PendingChange.add(bookID: "9", title: "New", shelf: "to-read")
        let after = change.applied(to: shelves, book: new)
        XCTAssertEqual(ids(after, "to-read"), ["9", "1", "2"])
        XCTAssertEqual(ids(change.applied(to: after, book: new), "to-read"), ["9", "1", "2"])
        XCTAssertNil(PendingChange.add(bookID: "9", title: "New", shelf: "other").applied(to: shelves, book: new)["other"],
                     "one book isn't the whole of a shelf that was never loaded")
    }

    func testFinishingKeepsTheEarlierRead() {
        let day = Suggestions.parseDate("Dec 23, 2026")!
        let after = PendingChange.finish(bookID: "3", title: "C", rating: 5, dateRead: day, note: "").applied(to: shelves)
        let book = after["read"]?.first
        XCTAssertEqual(ids(after, "currently-reading"), [])
        XCTAssertEqual(book?.rating, 5)
        XCTAssertEqual(book?.readDates, ["Dec 23, 2026", "Feb 01, 2024"])
        // Rating again, without a date, leaves the date alone.
        let again = PendingChange.finish(bookID: "3", title: "C", rating: nil, dateRead: nil, note: "x").applied(to: after)
        XCTAssertEqual(again["read"]?.first, book)
    }

    func testRatingRemovingAndProgress() {
        let rated = PendingChange.rate(bookID: "1", title: "A", stars: 4).applied(to: shelves)
        XCTAssertEqual(rated["to-read"]?.first?.rating, 4)
        XCTAssertEqual(rated["poesia"]?.first?.rating, 4)
        XCTAssertEqual(ids(PendingChange.remove(bookID: "1", title: "A", shelf: "poesia").applied(to: shelves), "to-read"), ["1", "2"])
        let page = PendingChange.progress(bookID: "3", title: "C", percent: nil, page: 90, note: "").applied(to: shelves)
        XCTAssertEqual(page["currently-reading"]?.first?.progress, 40, "a page alone says no percentage")
    }

    func testDatesAsGoodreadsWritesThem() {
        for text in ["Dec 02, 2026", "Dec 2, 2026", "2026-12-02"] {
            XCTAssertEqual(ReadDates.goodreads(Suggestions.parseDate(text)!), "Dec 02, 2026")
        }
        XCTAssertNil(Suggestions.parseDate(""))
        XCTAssertNil(Suggestions.parseDate("not set"))
    }
}
