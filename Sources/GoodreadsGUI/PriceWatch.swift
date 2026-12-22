import Foundation
import UserNotifications

/// Watches the Apple Books price of the ebooks on Want to Read and sends a
/// notification when one gets cheaper or goes free. Uses Apple's free store
/// search; checked once a day while the app runs.
enum PriceWatch {

    struct Price: Codable, Equatable, Sendable {
        let amount: Double
        let formatted: String
        let currency: String
        let url: URL
        /// When it was looked up. Absent before 3.6.
        var checked: Date? = nil
    }

    /// The cheapest price found for a book, and where.
    struct Offer: Equatable, Sendable {
        let price: Price
        let store: String
    }

    static let cheapAmount = 5.0
    /// "5 €", in the Mac's currency.
    static var cheapLimit: String {
        cheapAmount.formatted(.currency(code: Locale.current.currency?.identifier ?? "EUR").precision(.fractionLength(0)))
    }

    /// The cheapest of each book's saved prices, by book id. Prices change,
    /// so ones older than two weeks don't count.
    static func offers(_ saved: [String: Price], now: Date = Date()) -> [String: Offer] {
        var best: [String: Offer] = [:]
        for (key, price) in saved.sorted(by: { $0.key < $1.key }) {
            guard let checked = price.checked, now.timeIntervalSince(checked) < 14 * 86400 else { continue }
            let isWook = key.hasPrefix(wookPrefix)
            let bookID = isWook ? String(key.dropFirst(wookPrefix.count)) : key
            if let other = best[bookID]?.price, other.currency != price.currency || other.amount <= price.amount { continue }
            best[bookID] = Offer(price: price, store: isWook ? "Wook" : "Apple Books")
        }
        return best
    }

    /// Books with a price first, cheapest to dearest; the rest keep their order.
    static func cheapestFirst(_ entries: [ShelfEntry], _ offers: [String: Offer]) -> [ShelfEntry] {
        entries.enumerated().sorted { a, b in
            let (x, y) = (offers[a.element.bookID]?.price.amount ?? .infinity, offers[b.element.bookID]?.price.amount ?? .infinity)
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
    }

    private static let namespace = "prices"
    private static let key = "apple-books"
    private static let wookPrefix = "wook:"

    static func saved() async -> [String: Price] {
        await DataCache.shared.read([String: Price].self, namespace, key, ttl: .infinity)?.value ?? [:]
    }

    /// The book itself, not a study guide to it by someone else.
    static func match(_ found: [Book], title: String, author: String) -> Book? {
        GoogleBooksClient.bestMatch(found.filter { book in
            author.isEmpty || book.author.components(separatedBy: CharacterSet(charactersIn: "&,"))
                .contains { Suggestions.looksLikeSameAuthor($0, author) }
        }, title: title)
    }

    /// The Apple Books price for a book in your store's country, if it's there.
    static func lookup(title: String, author: String,
                       region: String? = Locale.current.region?.identifier) async -> Price? {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: [title, author].filter { !$0.isEmpty }.joined(separator: " ")),
            URLQueryItem(name: "media", value: "ebook"), URLQueryItem(name: "entity", value: "ebook"),
            URLQueryItem(name: "limit", value: "10"), URLQueryItem(name: "country", value: (region ?? "US").lowercased()),
        ]
        guard let url = components.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let result = try? JSONDecoder().decode(Search.self, from: data) else { return nil }
        let candidates = result.results.enumerated().map { offset, item in
            Book(id: String(offset), title: item.trackName ?? "", author: item.artistName ?? "", coverURL: nil, rating: nil)
        }
        guard let best = match(candidates, title: title, author: author), let index = Int(best.id) else { return nil }
        let item = result.results[index]
        guard let amount = item.price, let link = item.trackViewUrl else { return nil }
        return Price(amount: amount, formatted: item.formattedPrice ?? String(format: "%.2f", amount),
                     currency: item.currency ?? "", url: link, checked: Date())
    }

    /// Whether going from `old` to `new` is worth a notification.
    static func isDrop(from old: Price?, to new: Price) -> Bool {
        guard let old, old.currency == new.currency else { return false }
        return new.amount < old.amount - 0.009
    }

    /// Checks every Want to Read book and notifies about drops: Apple
    /// Books for all of them, and Wook (in Portugal) for up to 40 a day,
    /// taking turns so every book gets looked at.
    /// `asked` is Filter → Check Prices Now, which works with alerts off too.
    @MainActor
    static func check(asked: Bool = false) async {
        let model = LibraryModel.shared
        guard asked || Preferences.shared.notifyPriceDrops, !model.isCheckingPrices else { return }
        model.isCheckingPrices = true
        defer { model.isCheckingPrices = false }
        var prices = await saved()
        let wanted = ShelfCache.read(.wantToRead)?.entries ?? []
        for entry in wanted where !Task.isCancelled {
            guard let price = await lookup(title: entry.title, author: entry.author) else { continue }
            if isDrop(from: prices[entry.bookID], to: price) {
                await notifyDrop(entry, store: "Apple Books", price: price, was: prices[entry.bookID])
            }
            prices[entry.bookID] = price
            model.offers = offers(prices)
            try? await Task.sleep(for: .milliseconds(400))   // gentle on Apple's search
        }
        await DataCache.shared.write(prices, namespace, key)

        guard Locale.current.region?.identifier == "PT", !wanted.isEmpty else { return }
        let page = HeadlessPage()
        let start = UserDefaults.standard.integer(forKey: wookTurnKey) % wanted.count
        let turn = (0..<min(40, wanted.count)).map { wanted[(start + $0) % wanted.count] }
        for entry in turn where !Task.isCancelled {
            let key = wookPrefix + entry.bookID
            if let price = await WookPrices.lookup(entry, page: page) {
                if isDrop(from: prices[key], to: price) {
                    await notifyDrop(entry, store: "Wook", price: price, was: prices[key])
                }
                prices[key] = price
                model.offers = offers(prices)
            }
            try? await Task.sleep(for: .seconds(2))   // one page at a time, like a person
        }
        UserDefaults.standard.set(start + turn.count, forKey: wookTurnKey)
        await DataCache.shared.write(prices, namespace, key)
    }

    private static let wookTurnKey = "wookPriceTurn"

    private static func notifyDrop(_ entry: ShelfEntry, store: String, price: Price, was old: Price?) async {
        guard await Preferences.shared.notifyPriceDrops else { return }
        let content = UNMutableNotificationContent()
        content.title = price.amount == 0
            ? String(localized: "\(entry.title) is free at \(store)")
            : String(localized: "\(entry.title) is cheaper at \(store)")
        content.body = String(localized: "Now \(price.formatted) (was \(old?.formatted ?? "")).")
        content.userInfo = ["url": price.url.absoluteString]
        content.sound = .default
        let request = UNNotificationRequest(identifier: "price-\(store)-\(entry.bookID)-\(price.amount)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// A first check a few minutes after launch, then daily.
    @MainActor
    static func start() {
        Task {
            try? await Task.sleep(for: .seconds(180))
            while !Task.isCancelled {
                await check()
                try? await Task.sleep(for: .seconds(24 * 3600))
            }
        }
    }

    private struct Search: Decodable {
        struct Item: Decodable {
            let trackName: String?
            let artistName: String?
            let trackViewUrl: URL?
            let price: Double?
            let formattedPrice: String?
            let currency: String?
        }
        let results: [Item]
    }
}
