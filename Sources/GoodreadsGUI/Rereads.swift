import SwiftUI

/// The dates in Goodreads' "date read" cell: one for each time you read the
/// book, "not set" for a read without one, and sometimes the same day twice —
/// so only different days count as different reads.
enum ReadDates {
    static func split(_ cell: String) -> [String] {
        newestFirst(cell.matches(of: /[A-Z][a-z]{2} \d{1,2}, \d{4}|[A-Z][a-z]{2} \d{4}|\d{4}-\d{2}-\d{2}|\d{4}/)
            .map { String($0.output) })
    }

    static func newestFirst(_ dates: [String]) -> [String] {
        var seen = Set<Date>()
        return dates.map { (text: $0, date: Suggestions.parseDate($0) ?? .distantPast) }
            .sorted { $0.date > $1.date }
            .filter { seen.insert($0.date).inserted }
            .map(\.text)
    }
}

extension ShelfEntry {
    /// Every date you finished it, as Goodreads writes them, newest first.
    var readDateTexts: [String] { readDates ?? ReadDates.split(dateRead ?? "") }

    var datesRead: [Date] { readDateTexts.compactMap(Suggestions.parseDate) }

    /// The (latest) time you finished it in `year`.
    func dateRead(in year: Int, calendar: Calendar = .current) -> Date? {
        datesRead.first { calendar.component(.year, from: $0) == year }
    }
}

/// Dates of earlier reads, kept here because finishing a book again may
/// replace the date Goodreads had.
enum EarlierReads {
    private static let namespace = "earlier-reads"
    private static let key = "all"

    static func all() async -> [String: [String]] {
        await DataCache.shared.read([String: [String]].self, namespace, key, ttl: .infinity)?.value ?? [:]
    }

    /// Call before finishing a book: one on Currently Reading that already
    /// has a read date is being read again.
    static func keepIfRereading(_ bookID: String) async {
        let reading = ShelfCache.read(.currentlyReading)?.entries.first { $0.bookID == bookID }
        await keep(reading?.readDateTexts ?? [], for: bookID)
    }

    static func keep(_ dates: [String], for bookID: String) async {
        guard !dates.isEmpty else { return }
        await DataCache.shared.modify([String: [String]].self, namespace, key, default: [:]) {
            $0[bookID] = ReadDates.newestFirst(($0[bookID] ?? []) + dates)
        }
    }

    static func apply(_ earlier: [String: [String]], to entries: [ShelfEntry]) -> [ShelfEntry] {
        entries.map { entry in
            guard let kept = earlier[entry.bookID] else { return entry }
            let dates = ReadDates.newestFirst(entry.readDateTexts + kept)
            var entry = entry
            entry.dateRead = dates.first
            entry.readDates = dates.count > 1 ? dates : nil
            return entry
        }
    }
}

/// The Stats card listing the books you've read more than once.
struct RereadsCard: View {
    @ObservedObject var model: LibraryModel
    let books: [ShelfEntry]

    var body: some View {
        if !books.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Read More Than Once").appFont(size: 13, weight: .semibold)
                ForEach(books.prefix(12)) { book in
                    Button { model.showBookDetail(book.asBook) } label: {
                        HStack(spacing: 10) {
                            CachedAsyncImage(url: book.coverURL) { phase in
                                if case .success(let image) = phase {
                                    image.resizable().aspectRatio(contentMode: .fill)
                                } else {
                                    RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.15))
                                }
                            }
                            .frame(width: 28, height: 42)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(book.title).appFont(size: 12, weight: .medium).lineLimit(1)
                                Text(book.datesRead.map { $0.formatted(date: .abbreviated, time: .omitted) }
                                    .joined(separator: " · "))
                                    .appFont(size: 10).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            Text(verbatim: "\(book.datesRead.count)×")
                                .appFont(size: 12, weight: .semibold).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 14)
        }
    }
}
