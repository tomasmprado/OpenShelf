import Charts
import SwiftUI

/// Page count and genres for one book, from its Goodreads page. Shelf rows
/// carry neither, so these are collected as book pages get loaded (opening
/// a book, or "Fill In" on the Stats pane) and kept for good.
struct BookExtras: Codable, Sendable, Equatable {
    let pages: Int?
    let genres: [String]
    /// Goodreads' average rating, for the smart lists. Absent before 2.6.
    var rating: Double? = nil
    /// How many people rated it on Goodreads — for Year in Books' most and least shelved.
    var ratingsCount: Int? = nil
    /// The year the work first came out, negative before Christ. Absent before 3.6.
    var year: Int? = nil

    private static let namespace = "book-extras"
    private static let key = "all"

    static func all() async -> [String: BookExtras] {
        await DataCache.shared.read([String: BookExtras].self, namespace, key, ttl: .infinity)?.value ?? [:]
    }

    /// Page count and genres for one book: from its Goodreads page, or from
    /// Google Books when Goodreads won't give them. The Goodreads rating is
    /// never filled from Google, since the smart list says "on Goodreads".
    static func fetch(_ entry: ShelfEntry) async {
        _ = try? await GoodreadsBookPage.fetch(bookID: entry.bookID)
        let current = await all()[entry.bookID]
        guard current?.pages == nil || current?.genres.isEmpty != false else { return }
        guard let google = await GoogleBooksClient.details(isbn: entry.isbn13 ?? entry.isbn,
                                                           title: entry.title, author: entry.author) else { return }
        let genres = current?.genres.isEmpty == false ? current!.genres : google.genresFromCategories
        let pages = current?.pages ?? google.pageCount
        guard pages != nil || !genres.isEmpty else { return }
        await save(BookExtras(pages: pages, genres: genres, rating: current?.rating, ratingsCount: current?.ratingsCount,
                              year: current?.year), for: entry.bookID)
    }

    static func save(_ extras: BookExtras, for bookID: String) async {
        await DataCache.shared.modify([String: BookExtras].self, namespace, key, default: [:]) {
            $0[bookID] = extras
        }
    }

    static func saveYears(_ years: [String: Int]) async {
        await DataCache.shared.modify([String: BookExtras].self, namespace, key, default: [:]) { all in
            for (bookID, year) in years {
                var extras = all[bookID] ?? BookExtras(pages: nil, genres: [])
                extras.year = year
                all[bookID] = extras
            }
        }
    }
}

/// Numbers about your reading, worked out from the Read shelf. Goodreads
/// shelf rows carry no page counts, so everything here is book-based.
struct ReadingStats: Equatable {
    struct YearCount: Identifiable, Equatable {
        let year: Int
        let count: Int
        var id: Int { year }
    }

    struct AuthorCount: Identifiable, Equatable {
        let author: String
        let count: Int
        var id: String { author }
    }

    struct GenreCount: Identifiable, Equatable {
        let genre: String
        let count: Int
        var id: String { genre }
    }

    struct YearSoFar: Equatable {
        var books = 0
        var pages = 0
    }

    let totalRead: Int
    let readThisYear: Int
    /// Oldest year first, with empty years in between filled in as 0.
    let byYear: [YearCount]
    /// Average of the books you rated (unrated ones don't count as 0).
    let averageRating: Double?
    /// How many books got 1…5 stars, index 0 = 1 star.
    let ratingCounts: [Int]
    let topAuthors: [AuthorCount]
    /// Books read in each month of this year, index 0 = January.
    let thisYearByMonth: [Int]

    /// Pages read per year, over the same years as `byYear` — counting only
    /// books whose page count is known.
    var pagesByYear: [YearCount] = []
    var pagesThisYear = 0
    /// Last year up to the same day, for comparing with this one.
    var lastYearByNow = YearSoFar()
    /// Most common genres across the books read (each book's top three).
    var topGenres: [GenreCount] = []
    /// Books read more than once, most reads first.
    var reread: [ShelfEntry] = []
    /// Books read without any date, which no year counts.
    var undated = 0
    /// How many of the books read have a known page count / genre list.
    var booksWithExtras = 0

    /// Too broad to say anything — nearly every book is one or the other.
    static let ignoredGenres: Set<String> = ["Fiction", "Nonfiction", "Audiobook"]

    static func compute(from entries: [ShelfEntry],
                        extras: [String: BookExtras] = [:],
                        now: Date = Date(),
                        calendar: Calendar = .current) -> ReadingStats {
        let thisYear = calendar.component(.year, from: now)
        var perYear: [Int: Int] = [:]
        var pagesPerYear: [Int: Int] = [:]
        var perMonth = Array(repeating: 0, count: 12)
        var lastYearByNow = YearSoFar()
        let yearAgo = calendar.date(byAdding: .year, value: -1, to: now) ?? now

        // Each read counts, as in Goodreads' own Reading Challenge.
        for entry in entries { for text in entry.readDateTexts {
            guard let date = Suggestions.parseDate(text) else { continue }
            let year = calendar.component(.year, from: date)
            perYear[year, default: 0] += 1
            if let pages = extras[entry.bookID]?.pages {
                pagesPerYear[year, default: 0] += pages
            }
            if year == thisYear - 1, date <= yearAgo {
                lastYearByNow.books += 1
                lastYearByNow.pages += extras[entry.bookID]?.pages ?? 0
            }
            // Only the year is known: no month to count it in.
            if year == thisYear, text.count > 4 {
                perMonth[calendar.component(.month, from: date) - 1] += 1
            }
        } }

        var byYear: [YearCount] = []
        var pagesByYear: [YearCount] = []
        if let first = perYear.keys.min() {
            for year in first...max(thisYear, perYear.keys.max() ?? thisYear) {
                byYear.append(YearCount(year: year, count: perYear[year] ?? 0))
                pagesByYear.append(YearCount(year: year, count: pagesPerYear[year] ?? 0))
            }
        }

        var perGenre: [String: Int] = [:]
        var withExtras = 0
        for entry in entries {
            guard let found = extras[entry.bookID] else { continue }
            withExtras += 1
            for genre in found.genres.filter({ !ignoredGenres.contains($0) }).prefix(3) {
                perGenre[genre, default: 0] += 1
            }
        }
        let topGenres = perGenre
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(6)
            .map { GenreCount(genre: $0.key, count: $0.value) }

        let ratings = entries.compactMap(\.rating).filter { (1...5).contains($0) }
        var ratingCounts = Array(repeating: 0, count: 5)
        for rating in ratings { ratingCounts[rating - 1] += 1 }

        var perAuthor: [String: Int] = [:]
        for entry in entries where !entry.author.isEmpty {
            perAuthor[entry.author, default: 0] += 1
        }
        let topAuthors = perAuthor
            .filter { $0.value > 1 }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(5)
            .map { AuthorCount(author: $0.key, count: $0.value) }

        return ReadingStats(
            totalRead: entries.count,
            readThisYear: perYear[thisYear] ?? 0,
            byYear: byYear,
            averageRating: ratings.isEmpty ? nil : Double(ratings.reduce(0, +)) / Double(ratings.count),
            ratingCounts: ratingCounts,
            topAuthors: Array(topAuthors),
            thisYearByMonth: perMonth,
            pagesByYear: pagesByYear,
            pagesThisYear: pagesPerYear[thisYear] ?? 0,
            lastYearByNow: lastYearByNow,
            topGenres: Array(topGenres),
            reread: entries.filter { $0.readDateTexts.count > 1 }
                .sorted { ($0.readDateTexts.count, $1.title) > ($1.readDateTexts.count, $0.title) },
            undated: entries.filter { $0.datesRead.isEmpty }.count,
            booksWithExtras: withExtras
        )
    }

    /// Where you should be by today to finish `goal` books by 31 December.
    static func expectedByToday(goal: Int, now: Date = Date(), calendar: Calendar = .current) -> Int {
        guard goal > 0,
              let dayOfYear = calendar.ordinality(of: .day, in: .year, for: now),
              let days = calendar.range(of: .day, in: .year, for: now)?.count else { return 0 }
        return Int((Double(goal) * Double(dayOfYear) / Double(days)).rounded(.down))
    }
}

// MARK: - Pane

struct StatsPane: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject private var prefs = Preferences.shared
    @State private var showingYear = false

    var body: some View {
        Group {
            if let stats = model.readingStats, stats.totalRead > 0 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        goalPart(stats)
                        figures(stats).pagePart()
                        lastYear(stats)
                        perYear(stats).pagePart()
                        ReadingTimeCard(model: model)
                        HStack(alignment: .top, spacing: 48) {
                            ratings(stats)
                            authors(stats)
                        }
                        .pagePart()
                        pagesAndGenres(stats).pagePart()
                        CenturiesCard(model: model, totalRead: stats.totalRead).pagePart()
                        RereadsCard(model: model, books: stats.reread)
                        AuthorsMapCard(model: model)
                        LoansCard(model: model)
                        AbandonedCard(model: model)
                    }
                    .padding(28)
                    .frame(maxWidth: 1040)
                    .frame(maxWidth: .infinity)
                }
            } else {
                EmptyPane(text: model.isLoadingStats ? String(localized: "Counting your books…")
                                                     : String(localized: "Mark a book read and your stats show up here."),
                          isLoading: model.isLoadingStats)
            }
        }
        .navigationTitle("Stats")
        .sheet(isPresented: $showingYear) { YearWrappedSheet(model: model) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showingYear = true } label: {
                    Label("Your Year in Books", systemImage: "gift")
                }
                .help("Your year in books, as an image to save or share")
                .disabled(model.readingStats == nil)
            }
            ToolbarItem(placement: .primaryAction) {
                if model.isLoadingStats {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await model.loadStats(force: true) } } label: {
                        Label("Refresh stats", systemImage: "arrow.clockwise")
                    }
                    .help("Reload your Read shelf")
                }
            }
        }
        .task { await model.loadStats() }
    }

    // MARK: Parts

    private func goalPart(_ stats: ReadingStats) -> some View {
        let year = Calendar.current.component(.year, from: Date())
        return VStack(alignment: .leading, spacing: 16) {
            YearShelf(model: model, goal: prefs.yearlyGoal, height: 132)
            GoalPlanLine(model: model)
            HStack {
                Text("Books read each month this year").heading(13)
                Spacer()
                if prefs.useGoodreadsChallenge, model.challenge?.goal != nil {
                    Button("Goodreads Reading Challenge") {
                        NSWorkspace.shared.open(GoodreadsChallenge.url(year: year))
                    }
                    .textLink()
                    .appFont(size: 11)
                    .help("Your goal comes from your Reading Challenge. Change it there.")
                } else {
                    Stepper("Goal: \(prefs.yearlyGoal)", value: $prefs.yearlyGoal, in: 1...500)
                        .appFont(size: 11)
                        .fixedSize()
                }
            }
            bars(stats.thisYearByMonth.enumerated().map { (monthName($0.offset), $0.element) }, "Month", "Books",
                 current: monthName(Calendar.current.component(.month, from: Date()) - 1), height: 96)
                .accessibilityLabel(Text("Books read each month this year"))
        }
    }

    /// Bars in ink, the current one in the accent colour, with their numbers on top.
    private func bars(_ items: [(label: String, count: Int)], _ axis: LocalizedStringKey, _ unit: LocalizedStringKey,
                      current: String, height: CGFloat) -> some View {
        Chart(items, id: \.label) { item in
            BarMark(x: .value(axis, item.label), y: .value(unit, item.count), width: .ratio(0.55))
                .foregroundStyle(item.label == current ? Color.rubric : Color.primary.opacity(0.32))
                .annotation(position: .top, spacing: 3) {
                    if item.count > 0 {
                        Text(verbatim: item.count.formatted()).appFont(size: 11, design: .serif).foregroundStyle(.secondary)
                    }
                }
        }
        .chartXScale(domain: items.map(\.label))
        .chartXAxis { AxisMarks { AxisValueLabel() } }
        .chartYAxis(.hidden)
        .frame(height: height)
    }

    private func figures(_ stats: ReadingStats) -> some View {
        HStack(alignment: .top, spacing: 24) {
            figure(String(localized: "Books read"), stats.totalRead.formatted())
            figure(String(localized: "Average rating"),
                   stats.averageRating.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "—")
            figure(String(localized: "Currently reading"), "\(model.currentlyReading.count)")
            if stats.pagesThisYear > 0 {
                figure(String(localized: "Pages this year"), stats.pagesThisYear.formatted())
            }
        }
    }

    /// This year against last year up to the same day.
    @ViewBuilder
    private func lastYear(_ stats: ReadingStats) -> some View {
        if stats.lastYearByNow.books > 0 {
            let year = Calendar.current.component(.year, from: Date())
            VStack(alignment: .leading, spacing: 14) {
                Text("Up to \(Date().formatted(.dateTime.day().month(.wide)))").heading()
                Grid(alignment: .trailing, horizontalSpacing: 36, verticalSpacing: 8) {
                    GridRow {
                        Text(verbatim: "").gridColumnAlignment(.leading)
                        Text(verbatim: String(year)).foregroundStyle(Color.rubric)
                        Text(verbatim: String(year - 1)).foregroundStyle(.secondary)
                    }
                    .appFont(size: 12, design: .serif)
                    comparison("Books", stats.readThisYear, stats.lastYearByNow.books)
                    if stats.pagesThisYear > 0, stats.lastYearByNow.pages > 0 {
                        comparison("Pages", stats.pagesThisYear, stats.lastYearByNow.pages)
                    }
                }
            }
            .pagePart()
        }
    }

    private func comparison(_ title: LocalizedStringKey, _ now: Int, _ before: Int) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title).appFont(size: 12).foregroundStyle(.secondary)
            Text(verbatim: now.formatted()).appFont(size: 18, weight: .semibold, design: .serif)
            Text(verbatim: before.formatted()).appFont(size: 18, design: .serif).foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: value).appFont(size: 26, weight: .semibold, design: .serif)
            Text(title).appFont(size: 12).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var thisYear: String { String(Calendar.current.component(.year, from: Date())) }

    private func perYear(_ stats: ReadingStats) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Books per Year").heading()
            bars(stats.byYear.suffix(10).map { (String($0.year), $0.count) }, "Year", "Books", current: thisYear, height: 160)
                .accessibilityLabel(Text("Books per year"))
            if stats.undated > 0 {
                HStack(spacing: 8) {
                    Text("Without a date, so not here: \(stats.undated).").foregroundStyle(.secondary)
                    Button("Tidy Up…") { model.activeSheet = .tidy }.textLink()
                }
                .appFont(size: 11)
            }
        }
    }

    /// Pages per year and top genres — only as complete as the book pages
    /// fetched so far, which this part also offers to fill in.
    private func pagesAndGenres(_ stats: ReadingStats) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Pages and Genres").heading()
                Text("Known for \(stats.booksWithExtras) of \(stats.totalRead) books read.")
                    .appFont(size: 11)
                    .foregroundStyle(.secondary)
                Spacer()
                if model.isFillingExtras {
                    ProgressView(value: Double(model.extrasDone), total: Double(max(model.extrasTotal, 1)))
                        .frame(width: 120)
                    Text("\(model.extrasDone) of \(model.extrasTotal)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if stats.booksWithExtras < stats.totalRead {
                    Button("Fill In") { Task { await model.fillBookExtras() } }
                        .controlSize(.small)
                        .glassButton()
                        .help("Fetch the Goodreads page of each read book for its page count and genres")
                }
            }

            if stats.booksWithExtras > 0 {
                HStack(alignment: .top, spacing: 48) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Pages per Year").heading(13)
                        bars(stats.pagesByYear.suffix(10).map { (String($0.year), $0.count) }, "Year", "Pages",
                             current: thisYear, height: 150)
                            .accessibilityLabel(Text("Pages per year"))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Top Genres").heading(13)
                        ForEach(stats.topGenres) { CountRow(name: GenreNames.display($0.genre), count: $0.count) }
                    }
                    .frame(width: 220)
                }
            }
        }
    }

    private func ratings(_ stats: ReadingStats) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your Ratings").heading()
            RatingBars(counts: stats.ratingCounts, showsCounts: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func authors(_ stats: ReadingStats) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Most-Read Authors").heading().padding(.bottom, 4)
            if stats.topAuthors.isEmpty {
                Text("No author read more than once yet.")
                    .appFont(size: 12)
                    .foregroundStyle(.secondary)
            }
            ForEach(stats.topAuthors) { CountRow(name: $0.author, count: $0.count) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func monthName(_ index: Int) -> String {
        // Three-letter names: the one-letter ones repeat (J, J, M, M…), and
        // the chart would merge their bars.
        Calendar.current.shortMonthSymbols[index]
    }
}

/// A name and how many, for authors, genres and countries.
struct CountRow: View {
    let name: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).appFont(size: 12).lineLimit(1)
            Spacer()
            Text(verbatim: "\(count)").appFont(size: 13, design: .serif).monospacedDigit().foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
