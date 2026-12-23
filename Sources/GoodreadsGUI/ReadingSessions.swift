import SwiftUI

/// Time spent reading, from the reading time a Kobo keeps and the days a
/// book was open in Apple Books. Kept on this Mac.
struct ReadingRecord: Codable, Sendable, Equatable, Identifiable {
    enum Source: String, Codable, Sendable { case timer, kobo, appleBooks }

    var id = UUID()
    /// The Goodreads book id, when the book is on your shelves.
    let bookID: String?
    let title: String
    let start: Date
    let seconds: Int
    var startPage: Int? = nil
    var endPage: Int? = nil
    let source: Source

    var pages: Int? {
        guard let startPage, let endPage, endPage > startPage else { return nil }
        return endPage - startPage
    }
}

enum ReadingLog {
    private static let namespace = "reading-log"
    private static let key = "all"

    static func all() async -> [ReadingRecord] {
        await DataCache.shared.read([ReadingRecord].self, namespace, key, ttl: .infinity)?.value ?? []
    }

    static func add(_ records: [ReadingRecord]) async {
        guard !records.isEmpty else { return }
        await DataCache.shared.modify([ReadingRecord].self, namespace, key, default: []) { all in
            all.append(contentsOf: records)
            all.sort { $0.start < $1.start }
        }
    }

    /// Seconds read per day.
    static func secondsByDay(_ records: [ReadingRecord], calendar: Calendar = .current) -> [Date: Int] {
        var days: [Date: Int] = [:]
        for record in records { days[calendar.startOfDay(for: record.start), default: 0] += record.seconds }
        return days
    }

    /// Every day you read: Kobo time, a day Apple Books
    /// was opened on a book, or a progress update.
    static func readingDays(_ records: [ReadingRecord], progress: [String: [ProgressPoint]],
                            calendar: Calendar = .current) -> Set<Date> {
        var days = Set(records.map { calendar.startOfDay(for: $0.start) })
        for points in progress.values { for point in points { days.insert(calendar.startOfDay(for: point.date)) } }
        return days
    }

    /// What you read each day.
    static func titlesByDay(_ records: [ReadingRecord], progress: [String: [ProgressPoint]], titles: [String: String],
                            calendar: Calendar = .current) -> [Date: [String]] {
        var days: [Date: Set<String>] = [:]
        for record in records { days[calendar.startOfDay(for: record.start), default: []].insert(record.bookID.flatMap { titles[$0] } ?? record.title) }
        for (id, points) in progress {
            guard let title = titles[id] else { continue }
            for point in points { days[calendar.startOfDay(for: point.date), default: []].insert(title) }
        }
        return days.mapValues { $0.sorted() }
    }

    /// The books finished each day, where the day is known.
    static func finishDays(_ read: [ShelfEntry], calendar: Calendar = .current) -> [Date: [String]] {
        var days: [Date: [String]] = [:]
        for entry in read {
            for text in entry.readDateTexts where ReadDates.parts(text)?.day != nil {
                if let date = Suggestions.parseDate(text) { days[calendar.startOfDay(for: date), default: []].append(entry.title) }
            }
        }
        return days
    }

    /// The year in weeks from Monday, with nil for the days of other years.
    static func weeks(of year: Int, calendar: Calendar = .current) -> [[Date?]] {
        guard let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let count = calendar.range(of: .day, in: .year, for: first)?.count else { return [] }
        let before = (calendar.component(.weekday, from: first) + 5) % 7      // Monday = 0
        let days: [Date?] = Array(repeating: nil, count: before) + (0..<count).map { calendar.date(byAdding: .day, value: $0, to: first) }
        return stride(from: 0, to: days.count, by: 7).map { start in
            let week = Array(days[start..<min(start + 7, days.count)])
            return week + Array(repeating: nil, count: 7 - week.count)
        }
    }

    /// "1 h 20 min", "45 min".
    static func duration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        formatter.unitsStyle = .short
        formatter.zeroFormattingBehavior = .dropAll
        return formatter.string(from: max(60, seconds)) ?? ""
    }

    // MARK: Reading apps

    static let koboTotalsKey = "koboTimeTotals"
    static let appleBooksDaysKey = "appleBooksReadingDays"

    /// Kobo keeps a running total of reading time per book; what's new
    /// since the last look becomes a record on the day it was last read.
    /// The first look brings the whole total in.
    static func koboRecords(_ books: [ReaderBook], matches: [String: ShelfEntry],
                            previous: [String: Int]) -> (records: [ReadingRecord], totals: [String: Int]) {
        var totals = previous
        var records: [ReadingRecord] = []
        for book in books where book.source == .kobo {
            guard let total = book.secondsRead, total > 0 else { continue }
            let delta = total - (previous[book.sourceID] ?? 0)
            totals[book.sourceID] = total
            guard delta >= 60 else { continue }
            records.append(ReadingRecord(bookID: matches[book.id]?.bookID, title: book.title,
                                         start: book.lastOpened ?? Date(), seconds: delta, source: .kobo))
        }
        return (records, totals)
    }

    /// Apple Books keeps no reading time, only when a book was last opened:
    /// each new day becomes a record with no time, so the calendar shows it.
    static func appleBooksRecords(_ books: [ReaderBook], matches: [String: ShelfEntry],
                                  seen: Set<String>, calendar: Calendar = .current) -> (records: [ReadingRecord], seen: Set<String>) {
        var seen = seen
        var records: [ReadingRecord] = []
        let formatter = ISO8601DateFormatter()
        for book in books where book.source == .appleBooks {
            guard let opened = book.lastOpened else { continue }
            let key = "\(book.sourceID)@\(formatter.string(from: calendar.startOfDay(for: opened)))"
            guard seen.insert(key).inserted else { continue }
            records.append(ReadingRecord(bookID: matches[book.id]?.bookID, title: book.title, start: opened,
                                         seconds: 0, source: .appleBooks))
        }
        return (records, seen)
    }

    /// Called after every reading-apps scan.
    static func importReaderTime(_ books: [ReaderBook], matches: [String: ShelfEntry]) async {
        let defaults = UserDefaults.standard
        let kobo = koboRecords(books, matches: matches,
                               previous: defaults.dictionary(forKey: koboTotalsKey) as? [String: Int] ?? [:])
        defaults.set(kobo.totals, forKey: koboTotalsKey)
        let firstAppleLook = defaults.object(forKey: appleBooksDaysKey) == nil
        let apple = appleBooksRecords(books, matches: matches,
                                      seen: Set(defaults.stringArray(forKey: appleBooksDaysKey) ?? []))
        defaults.set(Array(apple.seen), forKey: appleBooksDaysKey)
        // Only the last-opened day is known, so the first look can't tell
        // anything useful about the past beyond that one day per book.
        await add(kobo.records + (firstAppleLook ? apple.records.filter { Date().timeIntervalSince($0.start) < 30 * 86400 } : apple.records))
    }
}

/// Stats: time spent reading in a year, and all its days in one picture.
struct ReadingTimeCard: View {
    @ObservedObject var model: LibraryModel
    @State private var year = Calendar.current.component(.year, from: Date())
    @State private var finished: [Date: [String]] = [:]
    @State private var titles: [String: String] = [:]

    var body: some View {
        let calendar = Calendar.current
        let byDay = ReadingLog.secondsByDay(model.readingLog)
        let days = ReadingLog.readingDays(model.readingLog, progress: model.progressHistory).union(finished.keys)
        let books = ReadingLog.titlesByDay(model.readingLog, progress: model.progressHistory, titles: titles)
        let seconds = byDay.filter { calendar.component(.year, from: $0.key) == year }.values.reduce(0, +)
        let years = days.map { calendar.component(.year, from: $0) }

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Days You Read").heading()
                Spacer()
                if let first = years.min(), first < calendar.component(.year, from: Date()) {
                    Button { year -= 1 } label: { Image(systemName: "chevron.left") }.disabled(year <= first)
                        .accessibilityLabel(Text("Previous Year"))
                    Text(verbatim: String(year)).appFont(size: 13, design: .serif).monospacedDigit()
                    Button { year += 1 } label: { Image(systemName: "chevron.right") }.disabled(year >= calendar.component(.year, from: Date()))
                        .accessibilityLabel(Text("Next Year"))
                }
            }
            .buttonStyle(.borderless)
            HStack(spacing: 40) {
                figure("\(years.filter { $0 == year }.count)", String(localized: "days read"))
                if seconds > 0 { figure(ReadingLog.duration(TimeInterval(seconds)), String(localized: "of reading time")) }
            }
            grid(ReadingLog.weeks(of: year, calendar: calendar), byDay: byDay, days: days, books: books, calendar: calendar)
            Text("From Kobo’s reading time, the days a book was open in Apple Books, your progress updates and the days you finished a book, which are ringed.")
                .appFont(size: 11).foregroundStyle(.secondary)
        }
        .pagePart()
        .task { if model.readingLog.isEmpty { model.readingLog = await ReadingLog.all() } }
        .task(id: model.readingStats?.totalRead) {
            let read = ShelfCache.read(.read)?.entries ?? []
            finished = ReadingLog.finishDays(read)
            titles = Dictionary((read + model.currentlyReading).map { ($0.bookID, $0.title) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).appFont(size: 20, weight: .semibold, design: .serif)
            Text(label).appFont(size: 11).foregroundStyle(.secondary)
        }
    }

    /// A column a week, Monday at the top, with the months above.
    private func grid(_ weeks: [[Date?]], byDay: [Date: Int], days: Set<Date>, books: [Date: [String]], calendar: Calendar) -> some View {
        let today = calendar.startOfDay(for: Date())
        return HStack(alignment: .top, spacing: 3) {
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                VStack(spacing: 3) {
                    // The month's name over the week its 1st is in.
                    let first = week.compactMap { $0 }.first { calendar.component(.day, from: $0) == 1 }
                    Color.clear.frame(height: 13).overlay(alignment: .leading) {
                        if let first {
                            Text(calendar.shortMonthSymbols[calendar.component(.month, from: first) - 1])
                                .appFont(size: 10, design: .serif).foregroundStyle(.secondary).fixedSize()
                        }
                    }
                    ForEach(0..<7, id: \.self) { index in
                        if let date = week[index] {
                            let read = days.contains(date)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(color(seconds: byDay[date] ?? 0, read: read, future: date > today))
                                .overlay { if finished[date] != nil { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.primary.opacity(0.75), lineWidth: 1.2) } }
                                .aspectRatio(1, contentMode: .fit)
                                .help(tooltip(date, seconds: byDay[date] ?? 0, books: books[date] ?? []))
                        } else {
                            Color.clear.aspectRatio(1, contentMode: .fit)
                        }
                    }
                }
                .frame(maxWidth: 15)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Days you read in \(String(year)): \(days.filter { calendar.component(.year, from: $0) == year }.count)"))
    }

    private func color(seconds: Int, read: Bool, future: Bool) -> Color {
        guard read || seconds > 0 else { return Color.primary.opacity(future ? 0.03 : 0.07) }
        switch seconds {
        case 0..<900:    return Color.rubric.opacity(0.4)
        case 900..<2700: return Color.rubric.opacity(0.7)
        default:         return Color.rubric
        }
    }

    private func tooltip(_ date: Date, seconds: Int, books: [String]) -> String {
        var lines = [date.formatted(date: .long, time: .omitted) + (seconds >= 60 ? " · \(ReadingLog.duration(TimeInterval(seconds)))" : "")]
        lines += books.filter { !(finished[date] ?? []).contains($0) }
        lines += (finished[date] ?? []).map { String(localized: "You finished \($0)") }
        return lines.joined(separator: "\n")
    }
}
