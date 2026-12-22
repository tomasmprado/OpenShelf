import SwiftUI

/// A review being written, or an edit not posted yet, by book id. Kept until
/// Goodreads has it, so closing the window or a failed post loses nothing.
enum ReviewDrafts {
    static let store = KeptStore<String>(namespace: "review-drafts")

    static func save(_ text: String, for bookID: String) async {
        let posted = await MyReviews.all()[bookID] ?? ""
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let changed = !trimmed.isEmpty && trimmed != posted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard await store.all()[bookID] != (changed ? text : nil) else { return }
        await store.set(changed ? text : nil, for: bookID)
    }
}

/// Where a review is written: opens with the draft, or with the review
/// already on Goodreads, and keeps what you type.
struct ReviewEditor: View {
    let bookID: String?
    @Binding var text: String
    /// The review Goodreads has, "" when there's none.
    @Binding var posted: String
    var height: CGFloat = 170
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WritingBox(text: $text, label: "Review (optional)", height: height)
                .disabled(bookID != nil && !loaded)
            Group {
                if !posted.isEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Your review stays on Goodreads. To delete it, open the book there.")
                } else if !posted.isEmpty, text != posted {
                    Text("This replaces the review on Goodreads as plain text: bold, links and spoiler tags are lost.")
                } else if loaded, text != posted {
                    Text("Draft kept until you post it.")
                }
            }
            .appFont(size: 11).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .task(id: bookID) {
            guard let bookID else { return }
            posted = await MyReviews.all()[bookID] ?? ""
            let draft = await ReviewDrafts.store.all()[bookID]
            if text.isEmpty { text = draft ?? posted }
            loaded = true
        }
        .task(id: text) {
            guard loaded, let bookID else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await ReviewDrafts.save(text, for: bookID)
        }
        .onDisappear {
            guard loaded, let bookID else { return }
            let text = text
            Task { await ReviewDrafts.save(text, for: bookID) }
        }
    }

    /// What to send: nothing when the review is as Goodreads has it.
    static func note(_ text: String, posted: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text == posted ? "" : text
    }
}

/// A copy of the reviews you wrote on Goodreads, by book id, taken each time
/// one of your shelves loads. A review that disappears from Goodreads stays
/// here: that's what the copy is for.
enum MyReviews {
    private static let namespace = "reviews"
    private static let key = "all"

    static func all() async -> [String: String] {
        await DataCache.shared.read([String: String].self, namespace, key, ttl: .infinity)?.value ?? [:]
    }

    static func keep(_ reviews: [String: String]) async {
        let known = await all()
        let fresh = reviews.filter { !$0.value.isEmpty && known[$0.key] != $0.value }
        guard !fresh.isEmpty else { return }
        await DataCache.shared.modify([String: String].self, namespace, key, default: [:]) {
            $0.merge(fresh) { _, new in new }
        }
    }
}
