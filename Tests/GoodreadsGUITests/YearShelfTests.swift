import XCTest
@testable import GoodreadsGUI

final class YearShelfTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)

    func testBooksOfTheYearOldestFirst() {
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        var twice = makeEntry(id: "1", title: "Twice", dateRead: "Nov 02, 2026")
        twice.readDates = ["Nov 02, 2026", "Jan 5, 2026", "Jan 5, 2020"]
        let once = makeEntry(id: "2", title: "Once", dateRead: "Mar 1, 2026")
        let old = makeEntry(id: "3", title: "Old", dateRead: "Mar 1, 2025"), undated = makeEntry(id: "4", title: "Undated")
        XCTAssertEqual(YearShelf.books(in: [twice, once, old, undated], now: now, calendar: calendar).map(\.title),
                       ["Twice", "Once", "Twice"])
    }

    /// The whole goal stays on one shelf, whatever its size.
    func testSpinesAlwaysFit() {
        for goal in [1, 12, 24, 60, 100, 365, 500] {
            let gap = YearShelf.gap(goal), read = goal / 2
            let widths = YearShelf.widths(pages: (0..<read).map { $0 % 3 == 0 ? nil : 100 + $0 * 10 }, toGo: goal - read, available: 500, gap: gap)
            XCTAssertEqual(widths.count, goal)
            XCTAssertLessThanOrEqual(widths.reduce(0, +) + gap * CGFloat(goal - 1), 500.01, "\(goal) books")
            XCTAssertTrue(widths.allSatisfy { $0 > 0 }, "\(goal) books")
        }
        XCTAssertEqual(YearShelf.widths(pages: [], toGo: 0, available: 500, gap: 2), [])
        XCTAssertEqual(YearShelf.widths(pages: [300], toGo: 0, available: 0, gap: 2), [0], "no room yet, while the window opens")
        let two = YearShelf.widths(pages: [100, 800], toGo: 0, available: 900, gap: 2)
        XCTAssertGreaterThan(two[1], two[0], "longer books are thicker")
    }

    func testDatesReadNaturally() {
        XCTAssertFalse(ReadDates.shown("Dec 12, 2026").contains("Dec 12,") && Locale.current.language.languageCode != .english)
        XCTAssertTrue(ReadDates.shown("Dec 12, 2026").contains("12") && ReadDates.shown("Dec 12, 2026").contains("2026"))
        XCTAssertFalse(ReadDates.shown("Mar 2019").contains("1 "), "no day that Goodreads didn't give")
        XCTAssertEqual(ReadDates.shown("not set"), "not set")
    }
}
