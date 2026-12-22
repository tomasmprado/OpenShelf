import Foundation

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
