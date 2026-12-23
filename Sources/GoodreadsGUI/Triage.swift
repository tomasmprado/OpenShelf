import SwiftUI

/// Going through Want to Read one book at a time: it stays, comes next or goes.
enum Triage {
    enum Choice { case keep, next, off }

    private static let key = "triageKept"

    /// When you last said a book stays, by book id. On this Mac only.
    static var kept: [String: Date] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: Date] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// The longest waiting first, without the ones you kept in the last half year.
    static func pile(_ entries: [ShelfEntry], kept: [String: Date], now: Date = Date()) -> [ShelfEntry] {
        let since = Calendar.current.date(byAdding: .month, value: -6, to: now) ?? now
        return entries.filter { kept[$0.bookID].map { $0 < since } ?? true }.enumerated()
            .map { (entry: $1, added: $1.dateAdded.flatMap(Suggestions.parseDate) ?? .distantPast, place: $0) }
            // The shelf has the newest at the top.
            .sorted { ($0.added, -$0.place) < ($1.added, -$1.place) }
            .map(\.entry)
    }
}

struct TriageSheet: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var books = Triage.pile(ShelfCache.read(.wantToRead)?.entries ?? [], kept: Triage.kept)
    /// What you said of each book so far, and your order before it.
    @State private var said: [(choice: Triage.Choice, order: [String])] = []
    @State private var synopsis: String?

    private var book: ShelfEntry? { books.indices.contains(said.count) ? books[said.count] : nil }
    private func count(_ choice: Triage.Choice) -> Int { said.filter { $0.choice == choice }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text("Still Want to Read?").heading()
                Spacer()
                if book != nil { Text("\(said.count + 1) of \(books.count)").appFont(size: 11).monospacedDigit().foregroundStyle(.secondary) }
            }
            if let book {
                HStack(alignment: .top, spacing: 20) {
                    BookCover(url: book.coverURL, title: book.title, author: book.author, width: 110)
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.title).heading(17).lineLimit(2)
                            Text(book.author).appFont(size: 12).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(detail(book)).appFont(size: 11).foregroundStyle(.secondary)
                        if let synopsis { Text(synopsis).appFont(size: 12).lineLimit(6) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 180, alignment: .top)
                .contentShape(Rectangle())
                .onTapGesture { model.showBookDetail(book.asBook) }
            } else {
                Text(books.isEmpty ? String(localized: "You’ve been through every book on Want to Read in the last six months.")
                                   : String(localized: "Kept: \(count(.keep)) · Next: \(count(.next)) · Taken off: \(count(.off))"))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 180)
            }
            HStack {
                if !said.isEmpty { Button("Previous", action: back) }
                Spacer()
                if book == nil {
                    Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    // SwiftUI's own .delete is another character than the key sends.
                    Button("Take Off") { say(.off) }.keyboardShortcut(KeyEquivalent("\u{7F}"), modifiers: [])
                    Button("Read Next") { say(.next) }.keyboardShortcut("n", modifiers: [])
                        .help("Goes to the top of your own order, after the others you choose now")
                    Button("Keep") { say(.keep) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 540)
        .task(id: book?.bookID) {
            synopsis = nil
            guard let id = book?.bookID else { return }
            synopsis = await DataCache.shared.read(GoodreadsBookPage.Detail.self, "book-page", id, ttl: .infinity)?.value.about?.synopsis
        }
    }

    private func detail(_ book: ShelfEntry) -> String {
        let extras = model.bookExtras[book.bookID]
        return [book.dateAdded.flatMap { $0.isEmpty ? nil : String(localized: "added \(ReadDates.shown($0))") },
                extras?.pages.map { String(localized: "\($0) pages") },
                extras?.rating.map { "★ " + $0.formatted(.number.precision(.fractionLength(2))) },
                model.ownedCopy(of: book).map { $0.place.isEmpty ? String(localized: "You have it at home") : String(localized: "At home: \($0.place)") }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func say(_ choice: Triage.Choice) {
        guard let book else { return }
        let order = QueueOrder.saved
        said.append((choice, order))
        switch choice {
        case .keep: Triage.kept[book.bookID] = Date()
        case .off:  Task { await model.remove(book, from: .wantToRead) }
        case .next:
            Triage.kept[book.bookID] = Date()
            let chosen = zip(books, said).filter { $1.choice == .next }.map(\.0.bookID)
            QueueOrder.save(chosen + order.filter { !chosen.contains($0) })
            model.refreshUpNext()
        }
    }

    /// The book before, as it was.
    private func back() {
        guard let last = said.popLast(), let book else { return }
        Triage.kept[book.bookID] = nil
        QueueOrder.save(last.order)
        model.refreshUpNext()
        if last.choice == .off { model.make(.add(bookID: book.bookID, title: book.title, shelf: Shelf.wantToRead.name), book: book) }
    }
}
