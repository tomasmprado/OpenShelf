import XCTest
@testable import GoodreadsGUI

final class CloudSyncTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
    private func data(_ text: String) -> Data { Data(text.utf8) }

    /// One Mac's sync round against others' sets, as CloudSync does it.
    private func round(_ local: [String: Data], previous: SyncSet, others: [SyncSet], now: Date,
                       merge: (Data, Data) -> Data = SyncMerge.newer) -> SyncSet {
        var merged = SyncMerge.stamp(local, previous: previous, now: now)
        for other in others { merged = SyncMerge.merge(merged, other, merge: merge) }
        return SyncMerge.prune(merged, now: now)
    }

    func testStampKeepsUnchangedAndMarksNewChangedAndDeleted() {
        let previous: SyncSet = ["a": .init(stamp: at(0), value: data("1")),
                                 "b": .init(stamp: at(0), value: data("2")),
                                 "c": .init(stamp: at(0), value: data("3")),
                                 "gone": .init(stamp: at(0), value: nil)]
        let stamped = SyncMerge.stamp(["a": data("1"), "b": data("2!"), "d": data("4")], previous: previous, now: at(5))
        XCTAssertEqual(stamped["a"], .init(stamp: at(0), value: data("1")), "unchanged keeps its stamp")
        XCTAssertEqual(stamped["b"], .init(stamp: at(5), value: data("2!")), "changed")
        XCTAssertEqual(stamped["c"], .init(stamp: at(5), value: nil), "deleted here")
        XCTAssertEqual(stamped["d"], .init(stamp: at(5), value: data("4")), "new")
        XCTAssertEqual(stamped["gone"], .init(stamp: at(0), value: nil), "an old deletion stays as it was")
    }

    func testNewerWinsAndDeletionsTravel() {
        // Mac A and B both have "note"; B edits it, A deletes another.
        let start: SyncSet = ["note": .init(stamp: at(0), value: data("old")),
                              "other": .init(stamp: at(0), value: data("x"))]
        let b = round(["note": data("new"), "other": data("x")], previous: start, others: [], now: at(10))
        let a = round(["note": data("old")], previous: start, others: [b], now: at(20))
        XCTAssertEqual(SyncMerge.live(a), ["note": data("new")], "B's edit arrives, A's deletion stays")
        let b2 = round(SyncMerge.live(b), previous: b, others: [a], now: at(30))
        XCTAssertEqual(SyncMerge.live(b2), ["note": data("new")], "the deletion reaches B")
    }

    func testAnEditAfterADeletionBringsItBack() {
        let start: SyncSet = ["n": .init(stamp: at(0), value: data("v1"))]
        let a = round([:], previous: start, others: [], now: at(10))                 // deleted on A
        let b = round(["n": data("v2")], previous: start, others: [], now: at(20))     // edited later on B
        XCTAssertEqual(SyncMerge.live(SyncMerge.merge(a, b, merge: SyncMerge.newer)), ["n": data("v2")])
        XCTAssertEqual(SyncMerge.live(SyncMerge.merge(b, a, merge: SyncMerge.newer)), ["n": data("v2")])
    }

    func testBothMacsEndUpTheSame() {
        let a: SyncSet = ["x": .init(stamp: at(5), value: data("A")), "y": .init(stamp: at(1), value: nil)]
        let b: SyncSet = ["x": .init(stamp: at(5), value: data("B")), "y": .init(stamp: at(1), value: data("Y"))]
        XCTAssertEqual(SyncMerge.merge(a, b, merge: SyncMerge.newer), SyncMerge.merge(b, a, merge: SyncMerge.newer),
                       "a tie goes the same way on every Mac")
        XCTAssertNil(SyncMerge.merge(a, b, merge: SyncMerge.newer)["y"]?.value, "a tie between a deletion and a value deletes")
    }

    func testFirstSyncJoinsBothMacs() {
        let a = round(["one": data("1")], previous: [:], others: [], now: at(0))
        let b = round(["two": data("2")], previous: [:], others: [a], now: at(1))
        XCTAssertEqual(SyncMerge.live(b), ["one": data("1"), "two": data("2")])
        let a2 = round(SyncMerge.live(a), previous: a, others: [b], now: at(2))
        XCTAssertEqual(SyncMerge.live(a2), SyncMerge.live(b))
    }

    func testOldDeletionsAndSilentMacsAreForgotten() {
        let set: SyncSet = ["old": .init(stamp: at(0), value: nil), "kept": .init(stamp: at(0), value: data("k"))]
        let later = at(0).addingTimeInterval(SyncMerge.memory + 60)
        XCTAssertEqual(Set(SyncMerge.prune(set, now: later).keys), ["kept"])

        let files = [SyncFile(device: "me", written: at(0), sets: [:]),
                     SyncFile(device: "fresh", written: later, sets: [:]),
                     SyncFile(device: "silent", written: at(0), sets: [:]),
                     SyncFile(format: 99, device: "future", written: later, sets: [:])]
        XCTAssertEqual(SyncMerge.usable(files, except: "me", now: later.addingTimeInterval(60)).map(\.device), ["fresh"])
    }

    func testProgressPointsAreJoined() throws {
        let a = [ProgressPoint(date: at(0), percent: 10), ProgressPoint(date: at(30), percent: 30)]
        let b = [ProgressPoint(date: at(0), percent: 10), ProgressPoint(date: at(20), percent: 20)]
        let joined = try XCTUnwrap(SyncCoding.decode([ProgressPoint].self,
                                                     SyncMerge.progressPoints(SyncCoding.encode(a)!, SyncCoding.encode(b)!)))
        XCTAssertEqual(joined.map(\.percent), [10, 20, 30])
    }

    func testALetterReadAnywhereIsRead() throws {
        var a = Letter(id: "l", text: "hi", written: at(0), opens: at(10))
        var b = a
        a.notified = true
        b.read = true
        let joined = try XCTUnwrap(SyncCoding.decode(Letter.self, SyncMerge.letters(SyncCoding.encode(a)!, SyncCoding.encode(b)!)))
        XCTAssertTrue(joined.read)
        XCTAssertTrue(joined.notified)
    }

    func testTheModelThatLearntMoreWins() {
        var small = Feed.Model(); small.updates = 3
        var big = Feed.Model(); big.updates = 40
        let pick = SyncMerge.feedModels(SyncCoding.encode(small)!, SyncCoding.encode(big)!)
        XCTAssertEqual(SyncCoding.decode(Feed.Model.self, pick)?.updates, 40)
        XCTAssertEqual(SyncCoding.decode(Int.self, SyncMerge.larger(SyncCoding.encode(5)!, SyncCoding.encode(9)!)), 9)
    }

    func testSyncFileRoundTrips() throws {
        let file = SyncFile(device: "id", name: "MacBook", written: at(0),
                            sets: ["notes": ["1": .init(stamp: at(1), value: data("{}")), "2": .init(stamp: at(2), value: nil)]])
        let encoded = try JSONEncoder().encode(file)
        XCTAssertEqual(try JSONDecoder().decode(SyncFile.self, from: encoded), file)
    }
}

final class BackupNamesTests: XCTestCase {
    func testTrimKeepsTheNewestAcrossOldAndNewNames() {
        let names = ["Goodreads backup 2026-10-01.goodreadsbackup",
                     "Goodreads backup 2026-10-08.goodreadsbackup",
                     "OpenShelf backup 2026-11-15.openshelfbackup",
                     "OpenShelf backup 2026-11-22.openshelfbackup",
                     "notes.txt", "OpenShelf backup 2026-12-01.json"]
        XCTAssertEqual(AutoBackup.backupsToRemove(names, keeping: 2),
                       ["Goodreads backup 2026-10-08.goodreadsbackup", "Goodreads backup 2026-10-01.goodreadsbackup"])
        XCTAssertEqual(AutoBackup.backupsToRemove(names, keeping: 8), [])
    }
}
