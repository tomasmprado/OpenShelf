import Foundation

/// Your own notes and saved quotes for a book. Kept on this Mac only —
/// Goodreads has nowhere private to put them — and included in CSV exports.
struct BookNote: Codable, Sendable, Equatable {
    var text: String = ""
    var quotes: [String] = []
    var updated = Date()

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && quotes.isEmpty
    }
}

enum BookNotes {

    private static let namespace = "notes"
    private static let key = "all"

    /// Every note, keyed by Goodreads book id.
    static func all() async -> [String: BookNote] {
        await DataCache.shared.read([String: BookNote].self, namespace, key, ttl: .infinity)?.value ?? [:]
    }

    static func note(for bookID: String) async -> BookNote {
        await all()[bookID] ?? BookNote()
    }

    static func add(_ quote: String, _ detail: QuoteDetail, to bookID: String) async {
        var note = await note(for: bookID)
        note.quotes.append(quote)
        await save(note, for: bookID)
        await QuoteDetail.save(detail, for: quote, in: bookID)
    }

    static func save(_ note: BookNote, for bookID: String) async {
        await DataCache.shared.modify([String: BookNote].self, namespace, key, default: [:]) { all in
            if note.isEmpty {
                all[bookID] = nil
            } else {
                var stamped = note
                stamped.updated = Date()
                all[bookID] = stamped
            }
        }
        await SpotlightIndex.refreshNotes()
        await MainActor.run { WidgetBridge.scheduleUpdate() }
    }
}

/// Where in the book a quote is, and what it's about. Kept apart from the
/// notes: a Mac on 3.5 rewrites those through iCloud and would drop it.
struct QuoteDetail: Codable, Sendable, Equatable {
    var page = ""
    var themes: [String] = []

    static let store = KeptStore<QuoteDetail>(namespace: "quote-details")

    static func key(_ quote: String, in bookID: String) -> String { "\(bookID)#\(DataCache.stableHash(quote))" }

    /// `old` is the quote's text before it was edited.
    static func save(_ detail: QuoteDetail, for quote: String, replacing old: String? = nil, in bookID: String) async {
        if let old, old != quote { await store.set(nil, for: key(old, in: bookID)) }
        await store.set(detail == QuoteDetail() ? nil : detail, for: key(quote, in: bookID))
    }

    /// "love, Death , love" → ["love", "Death"]
    static func themes(from text: String) -> [String] {
        var seen = Set<String>()
        return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert(fold($0)).inserted }
    }

    static func fold(_ theme: String) -> String {
        theme.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    var pageLabel: String? { page.isEmpty ? nil : String(localized: "p. \(page)") }

    /// "p. 112 · love, death"
    var caption: String? {
        let bits = [pageLabel, themes.isEmpty ? nil : themes.joined(separator: ", ")].compactMap { $0 }
        return bits.isEmpty ? nil : bits.joined(separator: " · ")
    }
}
