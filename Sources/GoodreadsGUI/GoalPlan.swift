import SwiftUI

/// A goal for the year to come, from how much you've been reading and how
/// long the books on Want to Read are. Offered from mid-December to the end
/// of January.
struct GoalPlan: Equatable {
    let year: Int
    /// Finished in the year before.
    let finished: Int
    /// What a whole year would come to at the pace of the last three months.
    let recentPace: Int
    /// Average lengths, when enough of them are known.
    let readPages: Int?
    let wantedPages: Int?
    let books: Int

    static func year(on now: Date = Date(), calendar: Calendar = .current) -> Int? {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return month == 1 ? year : month == 12 && day >= 15 ? year + 1 : nil
    }

    /// `counted` is Goodreads' own count for this year, which may include
    /// books without a date.
    static func suggest(for year: Int, read: [ShelfEntry], counted: Int, wanted: [ShelfEntry], pages: [String: Int],
                        now: Date = Date(), calendar: Calendar = .current) -> GoalPlan {
        let before = year - 1, thisYear = calendar.component(.year, from: now)
        let dated = read.flatMap(\.datesRead).filter { $0 <= now }
        let finished = max(dated.filter { calendar.component(.year, from: $0) == before }.count, before == thisYear ? counted : 0)
        var wholeYear = Double(finished)
        if before == thisYear, let day = calendar.ordinality(of: .day, in: .year, for: now) { wholeYear *= 365 / Double(min(day, 365)) }
        let since = now.addingTimeInterval(-91 * 86400)
        let recent = dated.filter { $0 > since }.count * 4

        func average(_ entries: [ShelfEntry]) -> Double? {
            let known = entries.compactMap { pages[$0.bookID] }
            return known.count < 3 ? nil : Double(known.reduce(0, +)) / Double(known.count)
        }
        let long = average(read.filter { $0.datesRead.contains { $0 > now.addingTimeInterval(-365 * 86400) } }), next = average(wanted)
        var books = (wholeYear + Double(recent)) / 2
        // Longer books ahead, fewer of them; within reason, as the list may never be read whole.
        if let long, let next { books *= min(1.5, max(0.6, long / next)) }
        return GoalPlan(year: year, finished: finished, recentPace: recent, readPages: long.map { Int($0.rounded()) },
                        wantedPages: next.map { Int($0.rounded()) }, books: max(1, Int(books.rounded())))
    }
}

/// "Goal for 2027 · Choose…", under the year's shelf.
struct GoalPlanLine: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject private var prefs = Preferences.shared

    var body: some View {
        // A goal you've pledged on Goodreads for the year is the goal.
        if let year = GoalPlan.year(), !(prefs.useGoodreadsChallenge && model.challenge?.year == year && model.challenge?.goal != nil) {
            HStack(spacing: 8) {
                if let goal = prefs.plannedGoals[String(year)] {
                    Text("Goal for \(String(year)): \(goal) books").foregroundStyle(.secondary)
                    Button("Change") { model.activeSheet = .goal(year) }.textLink()
                } else {
                    Text("How many books in \(String(year))?").foregroundStyle(.secondary)
                    Button("Choose a Goal…") { model.activeSheet = .goal(year) }.textLink()
                }
            }
            .appFont(size: 12)
        }
    }
}

struct GoalPlanSheet: View {
    @ObservedObject var model: LibraryModel
    let year: Int
    @Environment(\.dismiss) private var dismiss
    @State private var plan: GoalPlan?
    @State private var goal = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Goal for \(String(year))").heading(17)
            if let plan {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "\(goal)").appFont(size: 44, weight: .semibold, design: .serif).monospacedDigit()
                    Text("books").appFont(size: 16, design: .serif).foregroundStyle(.secondary)
                    Stepper("Goal: \(goal)", value: $goal, in: 1...500).labelsHidden()
                    Spacer()
                    if goal != plan.books { Button("Suggested: \(plan.books)") { goal = plan.books }.textLink().appFont(size: 12) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("You finished \(plan.finished) books in \(String(plan.year - 1)). At the pace of the last three months, a year comes to \(plan.recentPace).")
                    if let read = plan.readPages, let wanted = plan.wantedPages {
                        Text("The books on Want to Read have \(wanted) pages on average; the ones you read this past year, \(read).")
                    }
                    if goal > 0 {
                        Text("\(goal) books is one every \(max(1, 365 / goal)) days.")
                    }
                }
                .appFont(size: 12).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Goodreads Reading Challenge") { NSWorkspace.shared.open(GoodreadsChallenge.url(year: year)) }
                    .textLink().appFont(size: 11)
                    .help("The goal is only here. If you pledge one on Goodreads, the app uses that one.")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set Goal") { Preferences.shared.plan(goal: goal, for: year); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(plan == nil)
            }
        }
        .padding(22)
        .frame(width: 440)
        .task {
            let found = GoalPlan.suggest(for: year, read: ShelfCache.read(.read)?.entries ?? [], counted: model.readThisYear,
                                         wanted: ShelfCache.read(.wantToRead)?.entries ?? [], pages: await BookExtras.all().compactMapValues(\.pages))
            goal = Preferences.shared.plannedGoals[String(year)] ?? found.books
            plan = found
        }
    }
}

extension Preferences {
    func plan(goal: Int, for year: Int) {
        plannedGoals[String(year)] = goal
        startPlannedGoal(again: true)
    }

    /// The goal chosen for a year becomes the goal once it begins, one time:
    /// changing it later in Stats stays.
    func startPlannedGoal(again: Bool = false, now: Date = Date()) {
        let year = Calendar.current.component(.year, from: now), key = "plannedGoalStarted"
        guard let goal = plannedGoals[String(year)], again || UserDefaults.standard.integer(forKey: key) != year else { return }
        yearlyGoal = goal
        UserDefaults.standard.set(year, forKey: key)
    }
}
