import AppKit
import Foundation

// MARK: - What goes across

/// One thing kept in step between Macs: its value as JSON and when it last
/// changed, or no value once it was deleted (so the deletion travels too).
struct SyncEntry: Codable, Equatable, Sendable {
    var stamp: Date
    var value: Data?
}

typealias SyncSet = [String: SyncEntry]

/// What one Mac writes to iCloud Drive: everything it knows, set by set.
/// Each Mac writes only its own file, so iCloud never has two versions of
/// one file to choose between.
struct SyncFile: Codable, Equatable, Sendable {
    static let currentFormat = 1

    var format = currentFormat
    /// This Mac's own id, made once.
    var device: String
    /// Its name, e.g. "MacBook Air".
    var name: String?
    var written: Date
    var sets: [String: SyncSet]
}

/// The sums, kept apart from files and iCloud so they can be tested.
enum SyncMerge {
    /// How long a deletion is remembered. A Mac that hasn't written for
    /// longer is ignored, so it can't bring deleted things back.
    static let memory: TimeInterval = 180 * 24 * 3600

    /// This Mac's values against the last sync: unchanged ones keep their
    /// stamp, new or changed ones get `now`, and missing ones become deletions.
    static func stamp(_ local: [String: Data], previous: SyncSet, now: Date) -> SyncSet {
        var result: SyncSet = [:]
        for (id, value) in local {
            if let old = previous[id], old.value == value {
                result[id] = old
            } else {
                result[id] = SyncEntry(stamp: now, value: value)
            }
        }
        for (id, old) in previous where local[id] == nil {
            result[id] = old.value == nil ? old : SyncEntry(stamp: now, value: nil)
        }
        return result
    }

    /// Two versions of one thing. Between a deletion and a value, the newer
    /// wins; two values go to `merge`, which gets the newer one first.
    static func combine(_ a: SyncEntry, _ b: SyncEntry,
                        merge: (_ newer: Data, _ older: Data) -> Data) -> SyncEntry {
        let aFirst = a.stamp > b.stamp || (a.stamp == b.stamp && order(a.value, b.value))
        let (newer, older) = aFirst ? (a, b) : (b, a)
        switch (newer.value, older.value) {
        case let (x?, y?):
            return SyncEntry(stamp: newer.stamp, value: x == y ? x : merge(x, y))
        default:
            return newer
        }
    }

    /// A fixed order for a tie, so every Mac picks the same one: a deletion
    /// first, then the larger bytes.
    private static func order(_ a: Data?, _ b: Data?) -> Bool {
        switch (a, b) {
        case (nil, _): return b != nil
        case (_, nil): return false
        case let (x?, y?): return y.lexicographicallyPrecedes(x)
        }
    }

    static func merge(_ a: SyncSet, _ b: SyncSet, merge: (Data, Data) -> Data) -> SyncSet {
        var result = a
        for (id, entry) in b {
            result[id] = result[id].map { combine($0, entry, merge: merge) } ?? entry
        }
        return result
    }

    /// Deletions older than `memory` are forgotten.
    static func prune(_ set: SyncSet, now: Date) -> SyncSet {
        set.filter { $0.value.value != nil || now.timeIntervalSince($0.value.stamp) < memory }
    }

    static func live(_ set: SyncSet) -> [String: Data] {
        set.compactMapValues(\.value)
    }

    /// Other Macs' files worth reading: a format this version understands,
    /// written within `memory`, and not this Mac's own.
    static func usable(_ files: [SyncFile], except device: String, now: Date) -> [SyncFile] {
        files.filter {
            $0.format <= SyncFile.currentFormat && $0.device != device
                && now.timeIntervalSince($0.written) < memory
        }
    }

    // MARK: Ways to join two values

    /// The newer one.
    static func newer(_ newer: Data, _ older: Data) -> Data { newer }

    /// Progress points from both, once each, in order.
    static func progressPoints(_ a: Data, _ b: Data) -> Data {
        guard let x = SyncCoding.decode([ProgressPoint].self, a),
              let y = SyncCoding.decode([ProgressPoint].self, b) else { return a }
        var seen = Set<String>()
        let all = (x + y).sorted { $0.date < $1.date }.filter {
            seen.insert("\($0.date.timeIntervalSinceReferenceDate)|\($0.percent)").inserted
        }
        return SyncCoding.encode(all) ?? a
    }

    /// A letter read or delivered on either Mac counts as read or delivered.
    static func letters(_ a: Data, _ b: Data) -> Data {
        guard var x = SyncCoding.decode(Letter.self, a), let y = SyncCoding.decode(Letter.self, b) else { return a }
        x.read = x.read || y.read
        x.notified = x.notified || y.notified
        return SyncCoding.encode(x) ?? a
    }

    /// Discover's model that has learnt from more.
    static func feedModels(_ a: Data, _ b: Data) -> Data {
        guard let x = SyncCoding.decode(Feed.Model.self, a),
              let y = SyncCoding.decode(Feed.Model.self, b) else { return a }
        return y.updates > x.updates ? b : a
    }

    /// The larger number (Kobo's running reading-time totals).
    static func larger(_ a: Data, _ b: Data) -> Data {
        guard let x = SyncCoding.decode(Int.self, a), let y = SyncCoding.decode(Int.self, b) else { return a }
        return y > x ? b : a
    }
}

enum SyncCoding {
    static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) -> T? {
        try? JSONDecoder().decode(type, from: data)
    }
}

// MARK: - The sets

/// One kind of thing that's kept in step: how to read it from this Mac,
/// how to put the joined version back, and how to join two versions.
struct SyncDataset: Sendable {
    let name: String
    let read: @Sendable () async -> [String: Data]
    let write: @Sendable ([String: Data]) async -> Void
    var merge: @Sendable (Data, Data) -> Data = SyncMerge.newer
}

extension SyncDataset {
    /// A `[id: value]` kept in the data cache.
    static func cached<T: Codable & Sendable>(_ name: String, _ type: T.Type, namespace: String,
                                               merge: @escaping @Sendable (Data, Data) -> Data = SyncMerge.newer) -> SyncDataset {
        SyncDataset(name: name, read: {
            let all = await DataCache.shared.read([String: T].self, namespace, "all", ttl: .infinity)?.value ?? [:]
            return all.compactMapValues { SyncCoding.encode($0) }
        }, write: { values in
            let all = values.compactMapValues { SyncCoding.decode(T.self, $0) }
            await DataCache.shared.write(all, namespace, "all")
        }, merge: merge)
    }

    /// A list kept in the data cache, each item known by `id`.
    static func cachedList<T: Codable & Sendable>(_ name: String, _ type: T.Type, namespace: String,
                                                   id: @escaping @Sendable (T) -> String,
                                                   order: @escaping @Sendable (T, T) -> Bool) -> SyncDataset {
        SyncDataset(name: name, read: {
            let all = await DataCache.shared.read([T].self, namespace, "all", ttl: .infinity)?.value ?? []
            var result: [String: Data] = [:]
            for item in all { result[id(item)] = SyncCoding.encode(item) }
            return result
        }, write: { values in
            let all = values.values.compactMap { SyncCoding.decode(T.self, $0) }.sorted(by: order)
            await DataCache.shared.write(all, namespace, "all")
        })
    }

    static let all: [SyncDataset] = [
        .cached("notes", BookNote.self, namespace: "notes"),
        .cached("progress", [ProgressPoint].self, namespace: "progress-history", merge: SyncMerge.progressPoints),
        .cached("abandoned", AbandonedBook.self, namespace: "abandoned"),
        .cached("loans", Loan.self, namespace: "loans"),
        .cached("borrowed", Loan.self, namespace: "borrowed"),
        .cached("earlier-reads", [String].self, namespace: "earlier-reads"),
        .cached("quote-details", QuoteDetail.self, namespace: "quote-details"),
        .cached("review-drafts", String.self, namespace: "review-drafts"),
        .cached("owned", OwnedBook.self, namespace: "owned"),
        .cached("not-to-read", Date.self, namespace: "not-to-read"),
        .cached("characters", [BookCharacter].self, namespace: "characters"),
        .cached("words", SavedWord.self, namespace: "words"),
        .cachedList("reading-log", ReadingRecord.self, namespace: "reading-log",
                    id: { $0.id.uuidString }, order: { $0.start < $1.start }),
        .cachedList("swipes", SwipeDecision.self, namespace: "swipes",
                    id: \.key, order: { $0.date < $1.date }),
        SyncDataset(name: "discover-model", read: {
            guard let model = await DataCache.shared.read(Feed.Model.self, "discover-model", "all", ttl: .infinity)?.value,
                  let data = SyncCoding.encode(model) else { return [:] }
            return ["model": data]
        }, write: { values in
            guard let data = values["model"], let model = SyncCoding.decode(Feed.Model.self, data) else { return }
            await DataCache.shared.write(model, "discover-model", "all")
        }, merge: SyncMerge.feedModels),
        SyncDataset(name: "letters", read: {
            let letters = SavedFile.read([Letter].self, "letters") ?? []
            var result: [String: Data] = [:]
            for letter in letters { result[letter.id] = SyncCoding.encode(letter) }
            return result
        }, write: { values in
            let letters = values.values.compactMap { SyncCoding.decode(Letter.self, $0) }.sorted { $0.written < $1.written }
            SavedFile.write(letters, "letters")
        }, merge: SyncMerge.letters),
        SyncDataset(name: "bingo", read: {
            var result: [String: Data] = [:]
            let folder = SavedFile.url("x").deletingLastPathComponent()
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasPrefix("bingo-") && name.hasSuffix(".json") {
                let year = String(name.dropFirst(6).dropLast(5))
                if let card = SavedFile.read(BingoCard.self, "bingo-\(year)") { result[year] = SyncCoding.encode(card) }
            }
            return result
        }, write: { values in
            for (year, data) in values where Int(year) != nil {
                if let card = SyncCoding.decode(BingoCard.self, data) { SavedFile.write(card, "bingo-\(year)") }
            }
        }),
        // How much Kobo time and which Apple Books days were already
        // counted, so a book read on one Mac isn't counted again on another.
        SyncDataset(name: "kobo-totals", read: {
            let totals = UserDefaults.standard.dictionary(forKey: ReadingLog.koboTotalsKey) as? [String: Int] ?? [:]
            return totals.compactMapValues { SyncCoding.encode($0) }
        }, write: { values in
            UserDefaults.standard.set(values.compactMapValues { SyncCoding.decode(Int.self, $0) }, forKey: ReadingLog.koboTotalsKey)
        }, merge: SyncMerge.larger),
        SyncDataset(name: "apple-books-days", read: {
            let days = UserDefaults.standard.stringArray(forKey: ReadingLog.appleBooksDaysKey) ?? []
            return Dictionary(days.map { ($0, Data("1".utf8)) }, uniquingKeysWith: { a, _ in a })
        }, write: { values in
            UserDefaults.standard.set(values.keys.sorted(), forKey: ReadingLog.appleBooksDaysKey)
        }),
    ]

    /// The data-cache namespaces above: a change in one starts a sync.
    static let cacheNamespaces: Set<String> = ["notes", "progress-history", "abandoned", "reading-log",
                                               "loans", "borrowed", "earlier-reads", "swipes", "discover-model",
                                               "quote-details", "review-drafts", "owned", "not-to-read", "characters", "words"]
}

// MARK: - Keeping in step

/// Keeps what lives only on this Mac — notes, letters, progress, reading
/// time, Discover — in step with your other Macs, through a folder in
/// iCloud Drive. Shelves and ratings already come from Goodreads.
@MainActor
final class CloudSync: ObservableObject {
    static let shared = CloudSync()

    private static let enabledKey = "iCloudSync"
    private static let deviceKey = "syncDeviceID"
    private static let lastKey = "iCloudSyncLast"

    @Published private(set) var lastSync: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var isSyncing = false
    /// The other Macs seen in the folder, by name.
    @Published private(set) var otherMacs: [String] = []

    private var runAgain = false
    private var pending: Task<Void, Never>?
    private var watcher: DispatchSourceFileSystemObject?
    private var started = false

    private init() {
        lastSync = UserDefaults.standard.object(forKey: Self.lastKey) as? Date
    }

    var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            if newValue { watch(); syncSoon(after: 0) } else { stopWatching() }
        }
    }

    static var iCloudDrive: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    /// Whether iCloud Drive is on for this Mac.
    static var isAvailable: Bool { FileManager.default.fileExists(atPath: iCloudDrive.path) }

    static var folder: URL { iCloudDrive.appendingPathComponent("OpenShelf/Sync", isDirectory: true) }

    private static var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: deviceKey) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: deviceKey)
        return id
    }

    private static var ownFile: URL { folder.appendingPathComponent("\(deviceID).json") }

    /// At launch: a sync now, when the app comes to the front, when another
    /// Mac's file changes, and every five minutes.
    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { _ in
            Task { @MainActor in CloudSync.shared.syncSoon(after: 1) }
        }
        Task {
            while !Task.isCancelled {
                if isEnabled { await sync() }
                try? await Task.sleep(for: .seconds(300))
            }
        }
        if isEnabled { watch() }
    }

    /// Something synced changed on this Mac: send it in a few seconds,
    /// once the typing stops.
    func noteChange() {
        guard isEnabled else { return }
        syncSoon(after: 4)
    }

    func syncSoon(after seconds: Double) {
        guard isEnabled else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await sync()
        }
    }

    func sync() async {
        guard isEnabled else { return }
        guard Self.isAvailable else {
            lastError = String(localized: "iCloud Drive is off on this Mac.")
            return
        }
        if isSyncing { runAgain = true; return }
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            runAgain = false
            await syncOnce()
        } while runAgain
    }

    private func syncOnce() async {
        let now = Date()
        let device = Self.deviceID
        let folder = Self.folder
        let own = Self.ownFile
        do {
            let found = try await Task.detached { try Self.readFiles(in: folder) }.value
            let others = SyncMerge.usable(found.map(\.file), except: device, now: now)
            let previousOwn = found.first { $0.url.lastPathComponent == own.lastPathComponent }?.file

            var state = SavedFile.read([String: SyncSet].self, "sync-state") ?? [:]
            var changed: Set<String> = []
            for dataset in SyncDataset.all {
                let local = await dataset.read()
                var merged = SyncMerge.stamp(local, previous: state[dataset.name] ?? [:], now: now)
                for other in others {
                    merged = SyncMerge.merge(merged, other.sets[dataset.name] ?? [:], merge: dataset.merge)
                }
                merged = SyncMerge.prune(merged, now: now)
                let live = SyncMerge.live(merged)
                if live != local {
                    await dataset.write(live)
                    changed.insert(dataset.name)
                }
                state[dataset.name] = merged
            }
            SavedFile.write(state, "sync-state")

            if previousOwn?.sets != state {
                let file = SyncFile(device: device, name: Self.deviceName, written: now, sets: state)
                try await Task.detached { try Self.write(file, to: own) }.value
            }

            otherMacs = others.map(\.deviceName).sorted()
            lastSync = now
            lastError = nil
            UserDefaults.standard.set(now, forKey: Self.lastKey)
            if !changed.isEmpty {
                Diagnostics.shared.log("icloud", "brought in changes to \(changed.sorted().joined(separator: ", "))")
                await refresh(changed)
            }
        } catch {
            lastError = error.localizedDescription
            Diagnostics.shared.log("icloud", "sync failed: \(error.localizedDescription)", ok: false)
        }
    }

    /// What's on screen catches up with what came in.
    private func refresh(_ changed: Set<String>) async {
        let model = LibraryModel.shared
        if changed.contains("progress") || changed.contains("abandoned") || changed.contains("reading-log") {
            await model.reloadLocalData()
        }
        if changed.contains("loans") { await model.reloadLoans() }
        if changed.contains("borrowed") { await model.reloadBorrowed() }
        if changed.contains("owned") || changed.contains("not-to-read") { await model.reloadOwned() }
        if changed.contains("words") { model.words = await SavedWord.store.all() }
        if changed.contains("letters") { LetterBox.shared.reload() }
        if changed.contains("discover-model") { await FeedLearner.shared.reload() }
        if changed.contains("notes") { await SpotlightIndex.refreshNotes() }
        WidgetBridge.scheduleUpdate()
    }

    // MARK: Files

    private struct Found: Sendable {
        let url: URL
        let file: SyncFile
    }

    nonisolated private static func readFiles(in folder: URL) throws -> [Found] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        let decoder = JSONDecoder()
        var found: [Found] = []
        for url in urls {
            var data: Data?
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
                data = try? Data(contentsOf: url)
            }
            guard let data, let file = try? decoder.decode(SyncFile.self, from: data) else { continue }
            found.append(Found(url: url, file: file))
        }
        return found
    }

    nonisolated private static func write(_ file: SyncFile, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(file)
        var writeError: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            do { try data.write(to: url, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
    }

    /// Another Mac's file arriving in the folder starts a sync.
    private func watch() {
        guard watcher == nil, Self.isAvailable else { return }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let descriptor = open(Self.folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { Task { @MainActor in CloudSync.shared.syncSoon(after: 2) } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
    }

    private func stopWatching() {
        watcher?.cancel()
        watcher = nil
    }

    /// "MacBook Air", for the file and for Settings.
    nonisolated static var deviceName: String {
        Host.current().localizedName ?? "Mac"
    }
}

extension SyncFile {
    /// The Mac's name, kept beside its id for Settings.
    var deviceName: String { name ?? String(localized: "another Mac") }
}
