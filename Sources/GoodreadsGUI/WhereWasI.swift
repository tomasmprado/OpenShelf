import SwiftUI

/// Picking a book up again: the page you stopped at, what you wrote and
/// marked, and who everyone is.
enum WhereWasI {
    /// Days since the last sign of reading; nil when there's none. Home only
    /// mentions it from the third.
    static func daysAway(_ bookID: String, progress: [ProgressPoint], log: [ReadingRecord],
                         now: Date = Date(), calendar: Calendar = .current) -> Int? {
        let last = (progress.map(\.date) + log.filter { $0.bookID == bookID }.map(\.start)).max()
        return last.flatMap { calendar.dateComponents([.day], from: calendar.startOfDay(for: $0), to: calendar.startOfDay(for: now)).day }
    }
}

extension LibraryModel {
    func daysAway(from entry: ShelfEntry) -> Int? {
        WhereWasI.daysAway(entry.bookID, progress: progressHistory[entry.bookID] ?? [], log: readingLog)
    }

    /// "last read 11 days ago"
    static func lastRead(daysAgo days: Int) -> String {
        let relative = RelativeDateTimeFormatter()
        relative.dateTimeStyle = .named
        return String(localized: "last read \(relative.localizedString(from: DateComponents(day: -days)))")
    }
}

struct WhereWasISheet: View {
    @ObservedObject var model: LibraryModel
    let entry: ShelfEntry
    @Environment(\.dismiss) private var dismiss
    @State private var note = BookNote()
    @State private var saved: BookNote?
    @State private var details: [String: QuoteDetail] = [:]
    @State private var names: [String]?

    var body: some View {
        VStack(spacing: 0) {
            GlassHeader {
                Text("Where Was I?").heading(13)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).glassButton()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    place
                    notes
                    if !note.quotes.isEmpty { quotes }
                    if let names { WhoIsWho(bookID: entry.bookID, goodreads: names, short: true) }
                }
                .padding(24)
            }
        }
        .frame(width: 520, height: 620)
        .fixedSheetWindow()
        .task {
            note = await BookNotes.note(for: entry.bookID)
            saved = note
            details = await QuoteDetail.store.all()
        }
        .task {
            try? await DataCache.load("book-page", entry.bookID, ttl: DataCache.TTL.bookPage) {
                try await GoodreadsBookPage.fetch(bookID: entry.bookID)
            } show: { detail, _ in names = detail.about?.characters ?? [] }
            if names == nil { names = [] }
        }
        // A moment after the typing stops, as in Book Details.
        .task(id: note) {
            guard let saved, note != saved else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await BookNotes.save(note, for: entry.bookID)
            self.saved = note
        }
        .onDisappear {
            guard let saved, note != saved else { return }
            let pending = note
            Task { await BookNotes.save(pending, for: entry.bookID) }
        }
    }

    private var place: some View {
        HStack(alignment: .top, spacing: 18) {
            BookCover(url: entry.coverURL, title: entry.title, author: entry.author, width: 80)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).heading(17).lineLimit(2)
                Text(entry.author).appFont(size: 12).foregroundStyle(.secondary).lineLimit(1)
                Text(position).appFont(size: 20, weight: .medium, design: .serif).monospacedDigit().padding(.top, 6)
                ProgressLine(percent: entry.progress ?? 0)
                if let days = model.daysAway(from: entry) {
                    Text(LibraryModel.lastRead(daysAgo: days)).appFont(size: 11).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var position: String {
        if let pages = model.pages(for: entry) { return String(localized: "Page \(pages.page) of \(pages.total)") }
        return entry.progress.map { "\($0)%" } ?? String(localized: "No progress yet")
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your Notes").heading()
            TextField("What’s happening in the story? You’ll find it here next time.", text: $note.text, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(3...10)
                .disabled(saved == nil)
        }
    }

    /// The last ones you marked, which are the nearest to where you stopped.
    private var quotes: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your Last Quotes").heading()
            ForEach(note.quotes.suffix(3).reversed(), id: \.self) { quote in
                VStack(alignment: .leading, spacing: 3) {
                    Text(quote).appFont(size: 13, design: .serif).lineLimit(5)
                    if let caption = details[QuoteDetail.key(quote, in: entry.bookID)]?.caption {
                        Text(caption).appFont(size: 11).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Color.rubric).frame(width: 1.5) }
            }
        }
    }
}
