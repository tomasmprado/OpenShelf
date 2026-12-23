import XCTest
@testable import GoodreadsGUI

private func date(_ text: String) -> Date { Suggestions.parseDate(text)! }

final class TidyTests: XCTestCase {
    func testADateMayBeOnlyAYearOrAMonth() {
        let day = date("Dec 02, 2019")
        XCTAssertEqual(TidyLibrary.Precision.allCases.map { TidyLibrary.text(day, $0) }, ["Dec 02, 2019", "Dec 2019", "2019", nil])
        func parts(_ text: String) -> [Int?] { ReadDates.parts(text).map { [$0.year, $0.month, $0.day] } ?? [] }
        XCTAssertEqual(parts("Dec 02, 2019"), [2019, 12, 2])
        XCTAssertEqual(parts("Dec 2019"), [2019, 12, nil])
        XCTAssertEqual(parts("2019"), [2019, nil, nil], "January 1st would be made up")
        XCTAssertEqual(parts("not set"), [])
        XCTAssertEqual(ReadDates.shown("2019"), "2019")
    }

    func testWhatIsMissing() {
        let read = [makeEntry(id: "1", rating: 4, dateRead: "2019"), makeEntry(id: "2", rating: 4), makeEntry(id: "3", rating: 0, dateRead: "Feb 2026")]
        XCTAssertEqual(TidyLibrary.missing(in: read).map(\.id), ["2", "3"])
    }

    func testADateShowsAtOnceAndTheLastOneWins() {
        let change = PendingChange.dateRead(bookID: "1", title: "T", date: "2019")
        let after = change.applied(to: ["read": [makeEntry(id: "1", rating: 4), makeEntry(id: "2")]])["read"]!
        XCTAssertEqual(after.map(\.dateRead), ["2019", nil])
        XCTAssertEqual(after[0].rating, 4)
        XCTAssertTrue(change.isReplaced(by: .dateRead(bookID: "1", title: "T", date: "2020")))
        XCTAssertFalse(change.isReplaced(by: .rate(bookID: "1", title: "T", stars: 3)))
    }

    func testAYearAloneCountsForTheYearButNoMonth() {
        let stats = ReadingStats.compute(from: [makeEntry(id: "1", dateRead: "2026"), makeEntry(id: "2", dateRead: "Mar 2026"), makeEntry(id: "3")],
                                         now: date("Dec 23, 2026"))
        XCTAssertEqual(stats.readThisYear, 2)
        XCTAssertEqual(stats.thisYearByMonth, [0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(stats.undated, 1)
    }
}

final class GoalPlanTests: XCTestCase {
    func testWhenItIsOffered() {
        XCTAssertEqual(["Dec 14, 2026", "Dec 15, 2026", "Jan 31, 2027", "Feb 01, 2027"].map { GoalPlan.year(on: date($0)) }, [nil, 2027, 2027, nil])
    }

    func testTheSuggestion() {
        // Fifteen in the year, three of them since the end of September.
        let days = ["Nov 04, 2026", "Nov 20, 2026", "Dec 01, 2026"] + (1...9).map { "Feb 0\($0), 2026" }
        let read = days.enumerated().map { makeEntry(id: "r\($0.offset)", dateRead: $0.element) }
        let wanted = (0..<5).map { makeEntry(id: "w\($0)") }
        let now = date("Dec 23, 2026")
        let plain = GoalPlan.suggest(for: 2027, read: read, counted: 15, wanted: wanted, pages: [:], now: now)
        XCTAssertEqual([plain.finished, plain.recentPace, plain.books], [15, 12, 14], "Goodreads counts the undated ones too")
        XCTAssertNil(plain.wantedPages)

        var pages = Dictionary(uniqueKeysWithValues: read.map { ($0.bookID, 200) })
        for book in wanted { pages[book.bookID] = 250 }
        let longer = GoalPlan.suggest(for: 2027, read: read, counted: 15, wanted: wanted, pages: pages, now: now)
        XCTAssertEqual([longer.readPages, longer.wantedPages, longer.books], [200, 250, 11], "longer books, fewer of them")

        let january = GoalPlan.suggest(for: 2027, read: read, counted: 1, wanted: wanted, pages: [:], now: date("Jan 10, 2027"))
        XCTAssertEqual(january.finished, 12, "last year's books, not the new year's count")
        XCTAssertEqual(GoalPlan.suggest(for: 2027, read: [], counted: 0, wanted: [], pages: [:], now: now).books, 1)
    }
}

final class WhoIsWhoTests: XCTestCase {
    func testOtherNamesComeOffGoodreadsName() {
        let polina = BookCharacter.from(goodreads: "Polina Mikhailovna Marmeladov (“Polya,” “Polenka,” “Polechka”)")
        XCTAssertEqual([polina.name, polina.others], ["Polina Mikhailovna Marmeladov", "Polya, Polenka, Polechka"])
        XCTAssertEqual(BookCharacter.from(goodreads: "Zossimov").others, "")
    }

    func testYourChangesStayOverGoodreadsList() {
        var dunya = BookCharacter.from(goodreads: "Avdotya Romanovna Raskolnikova")
        dunya.name = "Dúnia"; dunya.note = "irmã de Raskólnikov"
        let mine = BookCharacter(id: "x", name: "Marfa Petrovna")
        let all = BookCharacter.merged([mine, dunya], goodreads: ["Zossimov", "Avdotya Romanovna Raskolnikova", "Zossimov"])
        XCTAssertEqual(all.map(\.name), ["Zossimov", "Dúnia", "Marfa Petrovna"])
        XCTAssertTrue(all[1].matches("irma raskolnikov"))
        XCTAssertFalse(all[0].matches("irma"))
    }
}

final class AuthorPathTests: XCTestCase {
    private func work(_ id: String, _ title: String, _ year: Int?, _ ratings: Int, work: String? = nil) -> GoodreadsAuthorPage.Work {
        .init(id: id, workID: work, title: title, coverURL: nil, year: year, average: 4, ratings: ratings)
    }

    func testYourEditionsAreFoundUnderAnotherTitle() {
        let steps = AuthorPath.steps(works: [work("7144", "Crime and Punishment", 1866, 900_000, work: "3393917"), work("12505", "The Idiot", 1869, 200_000),
                                             work("9", "Letters", nil, 40)],
                                     author: "Dostoevsky", read: [makeEntry(id: "2", title: "Cadernos do Subterrâneo", rating: 5)],
                                     reading: [makeEntry(id: "1", title: "Crime e castigo")], wanted: [makeEntry(id: "3", bookID: "12505", title: "O Idiota")],
                                     workIDs: ["1": "3393917"], years: ["2": 1864])
        XCTAssertEqual(steps.map(\.book.title), ["Cadernos do Subterrâneo", "Crime e castigo", "O Idiota", "Letters"], "by year, with your titles")
        XCTAssertEqual(steps.map(\.state), [.read(5), .reading, .wanted, .none])
        XCTAssertEqual(AuthorPath.main(steps).count, 3)
        XCTAssertEqual(AuthorPath.next(steps)?.step.book.title, "O Idiota")
    }

    func testATranslationIsFoundByItsPlaceInTheSeries() {
        let steps = AuthorPath.steps(works: [work("1", "After the Funeral (Hercule Poirot, #30)", 1953, 5), work("2", "Dead Man's Folly (Hercule Poirot, #35)", 1956, 4)],
                                     author: "Agatha Christie", read: [makeEntry(id: "9", title: "O Caso do Funeral Fatal (Hercule Poirot, #30)", rating: 3)],
                                     reading: [], wanted: [], workIDs: [:])
        XCTAssertEqual(steps.map(\.state), [.read(3), .none])
        XCTAssertEqual(steps.count, 2, "once, not twice")
    }

    func testWhereToGoOn() {
        func step(_ title: String, _ state: AuthorPath.State, _ ratings: Int, home: Bool = false) -> AuthorPath.Step {
            .init(book: Book(id: title, title: title, author: "A", coverURL: nil, rating: nil), year: 2000, average: nil, ratings: ratings, state: state, atHome: home)
        }
        let two = step("Sinopse de Amor e Guerra (Geografias, #2)", .wanted, 900), one = step("O Vício dos Livros (Geografias, #1)", .none, 10)
        XCTAssertEqual(AuthorPath.next([two, one])?.step, one, "a series from its first unread book")
        XCTAssertEqual(AuthorPath.next([two, step("O Vício (Geografias, #1)", .read(4), 10)])?.step, two)
        let flores = step("Flores", .wanted, 500), poeta = step("Vamos Comprar um Poeta", .wanted, 90, home: true)
        XCTAssertEqual(AuthorPath.next([flores, poeta])?.reason, .atHome)
        XCTAssertEqual(AuthorPath.next([flores, step("Outro", .none, 9_000)])?.reason, .wanted)
        XCTAssertEqual(AuthorPath.next([step("Outro", .none, 9_000), step("Lido", .read(nil), 1)])?.reason, .popular)
        XCTAssertNil(AuthorPath.next([step("Lido", .read(nil), 1)]))
    }

    func testTheListsNumbers() {
        let line = "really liked it 4.02 avg rating — 1,234 ratings — published 2012 — 13 editions"
        XCTAssertEqual([#"published\s+(-?\d+)"#, #"([\d.]+)\s+avg"#, #"([\d,]+)\s+ratings?"#].map { GoodreadsAuthorPage.number($0, in: line) }, [2012, 4.02, 1234])
    }

    func testYourAuthors() {
        let wanted = [makeEntry(id: "1", author: "Afonso Cruz"), makeEntry(id: "2", author: "Cruz, Afonso"), makeEntry(id: "3", author: "Sebald"), makeEntry(id: "4", author: "Camus")]
        let authors = AuthorPath.authors(read: [makeEntry(id: "5", author: "Albert Camus"), makeEntry(id: "6", author: "Camus")], reading: [], wanted: wanted)
        XCTAssertEqual(authors.map(\.name), ["Afonso Cruz", "Camus"], "one book by someone new isn't a path yet")
        XCTAssertEqual([authors[0].read, authors[0].toRead, authors[1].read], [0, 2, 1])
    }
}

final class YearCalendarTests: XCTestCase {
    func testEveryDayOfTheYearOnceFromMonday() {
        for year in [2024, 2026, 2027] {
            let weeks = ReadingLog.weeks(of: year), days = weeks.flatMap { $0 }.compactMap { $0 }
            XCTAssertEqual(days.count, year == 2024 ? 366 : 365)
            XCTAssertTrue(weeks.allSatisfy { $0.count == 7 })
            XCTAssertEqual(Set(weeks.compactMap(\.first).compactMap { $0 }.map { Calendar.current.component(.weekday, from: $0) }), [2])
        }
    }

    func testOnlyKnownDaysAreFinishDays() {
        let days = ReadingLog.finishDays([makeEntry(id: "1", title: "A", dateRead: "Nov 20, 2026"), makeEntry(id: "2", title: "B", dateRead: "Nov 20, 2026"),
                                          makeEntry(id: "3", dateRead: "Feb 2026"), makeEntry(id: "4", dateRead: "2026")])
        XCTAssertEqual(days, [Calendar.current.startOfDay(for: date("Nov 20, 2026")): ["A", "B"]])
    }
}

final class ShelfNameTests: XCTestCase {
    func testOnlyMovesNameAShelf() {
        XCTAssertEqual(PendingChange.add(bookID: "1", title: "", shelf: "want-to-buy").shelf, "want-to-buy")
        XCTAssertNil(PendingChange.rate(bookID: "1", title: "", stars: 1).shelf)
    }
}
