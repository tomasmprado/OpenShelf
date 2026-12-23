import Foundation

/// A change to your library on its way to Goodreads.
enum PendingChange: Codable, Sendable, Equatable {
    case rate(bookID: String, title: String, stars: Int)
    case add(bookID: String, title: String, shelf: String)
    case remove(bookID: String, title: String, shelf: String)
    case progress(bookID: String, title: String, percent: Int?, page: Int?, note: String)
    case finish(bookID: String, title: String, rating: Int?, dateRead: Date?, note: String)
    /// `date` as Goodreads writes it, maybe only the month or the year.
    case dateRead(bookID: String, title: String, date: String)

    var title: String {
        switch self {
        case .rate(_, let title, _), .add(_, let title, _), .remove(_, let title, _),
             .progress(_, let title, _, _, _), .finish(_, let title, _, _, _),
             .dateRead(_, let title, _): title
        }
    }

    var bookID: String {
        switch self {
        case .rate(let id, _, _), .add(let id, _, _), .remove(let id, _, _),
             .progress(let id, _, _, _, _), .finish(let id, _, _, _, _),
             .dateRead(let id, _, _): id
        }
    }

    /// The shelf an `add` or `remove` is about.
    var shelf: String? {
        switch self {
        case .add(_, _, let shelf), .remove(_, _, let shelf): shelf
        default: nil
        }
    }

    /// A newer change that makes this one pointless: a second rating of the
    /// same book, a newer progress update or another date.
    func isReplaced(by newer: PendingChange) -> Bool {
        switch (self, newer) {
        case (.rate(let a, _, _), .rate(let b, _, _)): a == b
        case (.progress(let a, _, _, _, _), .progress(let b, _, _, _, _)): a == b
        case (.progress(let a, _, _, _, _), .finish(let b, _, _, _, _)): a == b
        case (.dateRead(let a, _, _), .dateRead(let b, _, _)): a == b
        default: false
        }
    }

    /// `shelves` (by slug) as they'll be once Goodreads has the change, so the
    /// app can show it without waiting. A shelf that was never loaded isn't in
    /// `shelves` and stays out. `book` is for one that's on none of them.
    func applied(to shelves: [String: [ShelfEntry]], book: ShelfEntry? = nil) -> [String: [ShelfEntry]] {
        var shelves = shelves
        func edit(_ change: (inout ShelfEntry) -> Void) {
            for name in shelves.keys {
                shelves[name] = shelves[name]?.map { entry in
                    guard entry.bookID == bookID else { return entry }
                    var entry = entry
                    change(&entry)
                    return entry
                }
            }
        }
        func put(on shelf: String) {
            var entry = shelves.values.lazy.joined().first { $0.bookID == bookID } ?? book
            if Shelf.fromSlug(shelf).isExclusive {
                for other in Shelf.builtIn where other.name != shelf { shelves[other.name]?.removeAll { $0.bookID == bookID } }
                if shelf != Shelf.currentlyReading.name { entry?.progress = nil }
            }
            if let entry, shelves[shelf]?.contains(where: { $0.bookID == bookID }) == false { shelves[shelf]?.insert(entry, at: 0) }
        }
        switch self {
        case .rate(_, _, let stars): edit { $0.rating = stars }
        case .add(_, _, let shelf): put(on: shelf)
        case .remove(_, _, let shelf): shelves[shelf]?.removeAll { $0.bookID == bookID }
        case .progress(_, _, let percent, _, _): if let percent { edit { $0.progress = percent } }
        case .finish(_, _, let rating, let date, _):
            put(on: Shelf.read.name)
            edit { entry in
                if let rating { entry.rating = rating }
                guard let date else { return }
                let dates = ReadDates.newestFirst([ReadDates.goodreads(date)] + entry.readDateTexts)
                entry.dateRead = dates.first
                entry.readDates = dates.count > 1 ? dates : nil
            }
        case .dateRead(_, _, let date): edit { ($0.dateRead, $0.readDates) = (date, nil) }
        }
        return shelves
    }
}

struct QueuedChange: Codable, Sendable, Identifiable, Equatable {
    var id = UUID()
    let change: PendingChange
    let date: Date
}

/// Every change you make waits here, on disk, while it goes to Goodreads: the
/// app shows it at once, and neither quitting nor losing the connection loses it.
@MainActor
final class Outbox: ObservableObject {
    static let shared = Outbox()

    @Published private(set) var queue: [QueuedChange] = []
    @Published private(set) var isSending = false
    /// How many changes were made since launch, to tell a shelf read before one.
    private(set) var changes = 0
    private var sending: Task<Void, Never>?

    private var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GoodreadsGUI/outbox.json")
    }

    private init() {
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([QueuedChange].self, from: data) {
            queue = saved
        }
    }

    func add(_ change: PendingChange) {
        queue = Self.adding(change, to: queue)
        changes += 1
        save()
    }

    /// The queue with `change` at the end and anything it replaces gone.
    nonisolated static func adding(_ change: PendingChange, to queue: [QueuedChange], now: Date = Date()) -> [QueuedChange] {
        queue.filter { !$0.change.isReplaced(by: change) } + [QueuedChange(change: change, date: now)]
    }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if queue.isEmpty {
            try? FileManager.default.removeItem(at: file)
        } else if let data = try? JSONEncoder().encode(queue) {
            try? data.write(to: file, options: .atomic)
        }
    }

    /// Whether `error` means "no connection", so the change should wait
    /// rather than fail.
    nonisolated static func isOffline(_ error: Error) -> Bool {
        let codes: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .timedOut,
                                         .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                                         .dataNotAllowed, .internationalRoamingOff]
        if let urlError = error as? URLError { return codes.contains(urlError.code) }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain { return codes.contains(URLError.Code(rawValue: nsError.code)) }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error { return isOffline(underlying) }
        return false
    }

    /// Sends what's waiting, oldest first, and returns when it's all gone or
    /// can't go for now. Changes made meanwhile go too. One Goodreads turns
    /// down is dropped and given to `refused`.
    func send(using shelves: [Shelf], refused: @escaping @MainActor (PendingChange, Error) -> Void) async {
        if sending == nil {
            guard !queue.isEmpty, Connectivity.shared.isOnline else { return }
            isSending = true
            sending = Task { await sendAll(shelves, refused) }
        }
        await sending?.value
    }

    private func sendAll(_ shelves: [Shelf], _ refused: @MainActor (PendingChange, Error) -> Void) async {
        defer {
            isSending = false
            sending = nil
        }
        while let next = queue.first {
            do {
                try await Self.perform(next.change, shelves: shelves)
            } catch {
                // No connection, the robot check or a session that ran out:
                // it goes another time. Only a real no is given up on.
                guard !Self.isOffline(error), !error.localizedDescription.contains(WebSession.robotCheckMessage),
                      await WebSession.shared.askSignedIn() == true else {
                    Diagnostics.shared.log("outbox", "\(queue.count) waiting: \(error.localizedDescription)", ok: false)
                    return
                }
                refused(next.change, error)
            }
            // Not `removeFirst`: a newer change may have replaced this one.
            queue.removeAll { $0.id == next.id }
            save()
        }
    }

    private static func perform(_ change: PendingChange, shelves: [Shelf]) async throws {
        func shelf(_ name: String) -> Shelf { shelves.first { $0.name == name } ?? Shelf.fromSlug(name) }
        switch change {
        case .rate(let id, _, let stars):
            try await ShelfService.rate(bookID: id, stars: stars)
        case .add(let id, _, let name):
            try await ShelfService.add(bookID: id, to: shelf(name))
        case .remove(let id, _, let name):
            try await ShelfService.remove(bookID: id, from: shelf(name))
        case .progress(let id, _, let percent, let page, let note):
            _ = try await ShelfService.updateProgress(bookID: id, percent: percent, page: page, note: note)
        case .dateRead(let id, _, let date):
            try await ShelfService.setDateRead(bookID: id, date: date)
        case .finish(let id, _, let rating, let date, let note):
            try await ShelfService.finish(bookID: id, rating: rating, dateRead: date, note: note)
            guard !note.isEmpty else { return }
            // Posted: what's in the draft goes, unless you've written more since.
            await MyReviews.keep([id: note])
            if let draft = await ReviewDrafts.store.all()[id] { await ReviewDrafts.save(draft, for: id) }
        }
    }
}
