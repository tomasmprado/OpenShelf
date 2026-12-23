import SwiftUI

// MARK: - Data

/// One runner in the reading-challenge race on Home.
struct RaceEntry: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let avatarURL: URL?
    let profileURL: URL?
    let read: Int
    let goal: Int
    let isMe: Bool

    var fraction: Double { goal > 0 ? min(1, Double(read) / Double(goal)) : 0 }
}

/// This week's reading, worked out from the progress history.
struct WeekSummary: Equatable {
    var pages = 0
    var finishedThisMonth = 0

    static func compute(history: [String: [ProgressPoint]], pages: [String: Int], read: [ShelfEntry],
                        now: Date = Date(), calendar: Calendar = .current) -> WeekSummary {
        var summary = WeekSummary()
        let weekStart = calendar.date(byAdding: .day, value: -7, to: now) ?? now

        for (bookID, points) in history {
            guard let total = pages[bookID], total > 0 else { continue }
            let sorted = points.sorted { $0.date < $1.date }
            let inWeek = sorted.filter { $0.date >= weekStart && $0.date <= now }
            guard let latest = inWeek.last else { continue }
            let before = sorted.last { $0.date < weekStart }?.percent ?? inWeek.first?.percent ?? 0
            let gained = max(0, latest.percent - before)
            summary.pages += Int((Double(total) * Double(gained) / 100).rounded())
        }

        let month = calendar.dateComponents([.year, .month], from: now)
        summary.finishedThisMonth = read.filter { entry in
            entry.datesRead.contains { calendar.dateComponents([.year, .month], from: $0) == month }
        }.count
        return summary
    }
}

extension LibraryModel {
    /// Friends' reading-challenge progress, from their profiles (saved for
    /// half a day; at most eight friends, one page at a time).
    func loadFriendRace() async {
        let year = Calendar.current.component(.year, from: Date())
        if friends.isEmpty { await loadFriends() }
        var runners: [RaceEntry] = []
        for friend in friends.prefix(8) {
            guard let url = friend.profileURL else { continue }
            var profile = await DataCache.shared.read(GoodreadsFriends.Profile.self, "profile", url.absoluteString,
                                                      ttl: 12 * 3600)
            if profile == nil || profile!.isStale || profile!.value.details == nil {
                if let fresh = try? await GoodreadsFriends.fetchProfile(url: url) {
                    await DataCache.shared.write(fresh, "profile", url.absoluteString)
                    profile = .init(value: fresh, fetched: Date(), isStale: false)
                }
            }
            guard let challenge = profile?.value.details?.challenge, challenge.year == nil || challenge.year == year else { continue }
            runners.append(RaceEntry(id: friend.id, name: friend.name, avatarURL: friend.avatarURL, profileURL: url,
                                     read: challenge.read, goal: challenge.goal, isMe: false))
            friendRace = runners
        }
        friendRace = runners
    }

    /// You and your friends, furthest along first.
    var race: [RaceEntry] {
        let me = RaceEntry(id: "me", name: String(localized: "You"), avatarURL: nil, profileURL: nil,
                           read: readThisYear, goal: Preferences.shared.yearlyGoal, isMe: true)
        return ([me] + friendRace).sorted { $0.fraction > $1.fraction }
    }

    /// Days in a row read, from every reading day the app knows: Kobo time,
    /// Apple Books, progress updates and "I read today".
    var readingStreak: ReadingStreak? {
        ReadingStreak.compute(days: ReadingLog.readingDays(readingLog, progress: progressHistory),
                              weekGoal: Preferences.shared.weeklyReadingDays)
    }

    /// Counts today as a reading day, for reading the app didn't see.
    func markReadToday() async {
        let book = currentlyReading.first
        await ReadingLog.add([ReadingRecord(bookID: book?.bookID, title: book?.title ?? "", start: Date(),
                                            seconds: 0, source: .timer)])
        readingLog = await ReadingLog.all()
        WidgetBridge.scheduleUpdate()
    }

    var weekSummary: WeekSummary {
        WeekSummary.compute(history: progressHistory, pages: bookExtras.compactMapValues(\.pages),
                            read: ShelfCache.read(.read)?.entries ?? [])
    }
}

// MARK: - Views

/// Home: the book you're in the middle of, the year's shelf, and below them
/// the race with your friends, your week and what's next. Fits the window;
/// only a small one has to scroll.
struct HomeDashboard: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject private var prefs = Preferences.shared

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 740
            // What the covers and spines can have once the text has its room.
            let spare = proxy.size.height - 460
            let cover = min(250, max(138, spare * 0.62))
            let spines = min(140, max(72, spare * 0.4))
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(today).appFont(size: 24, weight: .semibold, design: .serif)
                        .accessibilityAddTraits(.isHeader)
                    ReadingNow(model: model, height: cover, wide: wide)
                    Divider()
                    YearShelf(model: model, goal: prefs.yearlyGoal, height: spines)
                    GoalPlanLine(model: model)
                    Divider()
                    if wide {
                        HStack(alignment: .top, spacing: 40) {
                            race(lanes: max(4, Int((spare - cover - spines + 130) / 32)))
                            WeekPart(model: model, summary: model.weekSummary).frame(width: 190)
                            NextPart(model: model).frame(width: 220)
                        }
                    } else {
                        race(lanes: 4)
                        Divider()
                        HStack(alignment: .top, spacing: 28) {
                            WeekPart(model: model, summary: model.weekSummary)
                            NextPart(model: model)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: 1240)
                .frame(maxWidth: .infinity)
            }
        }
        .task {
            await model.loadStats()
            if model.friendRace.isEmpty { await model.loadFriendRace() }
        }
    }

    private func race(lanes: Int) -> some View {
        RacePart(model: model, lanes: lanes).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var today: String {
        let text = Date().formatted(.dateTime.weekday(.wide).day().month(.wide))
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// The first book on Currently Reading, large, with where you are in it;
/// the others in a list beside it.
private struct ReadingNow: View {
    @ObservedObject var model: LibraryModel
    let height: CGFloat
    let wide: Bool

    var body: some View {
        if let first = model.currentlyReading.first {
            let others = Array(model.currentlyReading.dropFirst())
            if wide {
                HStack(alignment: .top, spacing: 40) {
                    lead(first).frame(maxWidth: .infinity, alignment: .leading)
                    if !others.isEmpty { list(others).frame(width: 280, height: height) }
                }
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    lead(first)
                    if !others.isEmpty { list(others).frame(height: min(CGFloat(others.count) * 50 + 24, 180)) }
                }
            }
        } else {
            Text(model.isLoadingCurrentlyReading ? String(localized: "Loading…") : String(localized: "Nothing on Currently Reading yet."))
                .appFont(size: 16, design: .serif).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: height)
        }
    }

    private func lead(_ entry: ShelfEntry) -> some View {
        let pages = model.pages(for: entry)
        return HStack(alignment: .top, spacing: 24) {
            Button { model.showBookDetail(entry.asBook) } label: {
                BookCover(url: entry.coverURL, title: entry.title, author: entry.author, width: height / 1.5)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Details for \(entry.title)"))
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.title).appFont(size: 26, weight: .semibold, design: .serif)
                    .lineLimit(3).minimumScaleFactor(0.75)
                Text(entry.author).appFont(size: 14).foregroundStyle(.secondary).lineLimit(1).padding(.top, 4)
                Spacer(minLength: 8)
                ProgressLine(percent: entry.progress ?? 0).frame(maxWidth: 380)
                Text(position(entry, pages))
                    .appFont(size: 12).monospacedDigit().padding(.top, 8)
                let away = model.daysAway(from: entry).flatMap { $0 >= 3 ? LibraryModel.lastRead(daysAgo: $0) : nil }
                let note = [ahead(entry, pages), away, model.borrowed[entry.bookID]?.borrowedText].compactMap { $0 }.joined(separator: " · ")
                if !note.isEmpty {
                    Text(note).appFont(size: 12).foregroundStyle(.secondary).padding(.top, 2)
                }
                HStack(spacing: 12) {
                    Button("Update Progress…") { model.activeSheet = .progress(entry) }.glassButton()
                    Button("Where Was I?") { model.activeSheet = .whereWasI(entry) }.textLink().appFont(size: 12)
                    Button("Who’s Who") { model.activeSheet = .whoIsWho(entry) }.textLink().appFont(size: 12)
                    if let friends = friendsText(model.friendsReading(entry.bookID)) {
                        Text(friends).appFont(size: 11).foregroundStyle(.secondary).lineLimit(1)
                            .help(model.friendsReading(entry.bookID).map(\.name).joined(separator: ", "))
                    }
                }
                .padding(.top, 10)
            }
            .frame(height: height, alignment: .topLeading)
        }
        .contextMenu { actions(entry) }
    }

    private func list(_ entries: [ShelfEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Also Reading").heading(13)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(entries) { entry in
                        HStack(spacing: 12) {
                            BookCover(url: entry.coverURL, title: entry.title, author: entry.author, width: 27)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title).appFont(size: 13, weight: .medium, design: .serif).lineLimit(1)
                                Text(entry.author).appFont(size: 11).foregroundStyle(.secondary).lineLimit(1)
                                ProgressLine(percent: entry.progress ?? 0).padding(.top, 3)
                            }
                            Button { model.activeSheet = .progress(entry) } label: {
                                Text(verbatim: "\(entry.progress ?? 0)%").appFont(size: 11).monospacedDigit()
                                    .frame(width: 34, alignment: .trailing)
                            }
                            .textLink()
                            .help("Update Progress…")
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.showBookDetail(entry.asBook) }
                        .accessibilityAction(named: Text("View Details")) { model.showBookDetail(entry.asBook) }
                        .contextMenu { actions(entry) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func actions(_ entry: ShelfEntry) -> some View {
        Button("Update Progress…") { model.activeSheet = .progress(entry) }
        Button("Where Was I?") { model.activeSheet = .whereWasI(entry) }
        Button("Mark Read & Rate…") { model.activeSheet = .finish(entry) }
        Button("Stop Reading…") { model.activeSheet = .abandon(entry) }
        Divider()
        Button("View Details…") { model.showBookDetail(entry.asBook) }
    }

    private func position(_ entry: ShelfEntry, _ pages: ReadingPace.Pages?) -> String {
        guard let progress = entry.progress else { return String(localized: "No progress yet") }
        return pages.map { String(localized: "\(progress)% · p. \($0.page) of \($0.total)") } ?? "\(progress)%"
    }

    /// What's left: the pages a day a plan needs, or your pace and when that ends.
    private func ahead(_ entry: ShelfEntry, _ pages: ReadingPace.Pages?) -> String? {
        if let pages, let plan = FinishPlans.date(for: entry.bookID),
           let needed = FinishPlans.pagesPerDay(left: pages.left, by: plan) {
            return String(localized: "\(needed) a day to finish by \(LibraryModel.shortDate(plan))")
        }
        if let estimate = model.finishEstimate(for: entry) {
            return String(localized: "Done around \(LibraryModel.shortDate(estimate))")
        }
        guard let pages, pages.left > 0 else { return nil }
        return String(localized: "\(pages.left) pages left")
    }

    private func friendsText(_ friends: [FriendReading]) -> String? {
        guard let first = friends.first?.name.split(separator: " ").first.map(String.init) else { return nil }
        return friends.count == 1 ? String(localized: "\(first) is reading it too")
            : String(localized: "\(first) and \(friends.count - 1) more are reading it too")
    }
}

/// The reading challenge as a race: everyone's share of their own goal, and
/// where an even pace would put you today.
private struct RacePart: View {
    @ObservedObject var model: LibraryModel
    let lanes: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("The Race").heading()
            VStack(spacing: 10) {
                ForEach(model.race.prefix(lanes)) { lane($0) }
            }
            Text(model.race.count == 1 ? String(localized: "Friends who’ve joined this year’s Reading Challenge race here too.")
                 : String(localized: "Each towards their own goal. The mark is an even pace today."))
                .appFont(size: 11).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dayFraction: Double {
        let calendar = Calendar.current
        let now = Date()
        guard let day = calendar.ordinality(of: .day, in: .year, for: now),
              let days = calendar.range(of: .day, in: .year, for: now)?.count else { return 0 }
        return Double(day) / Double(days)
    }

    private func lane(_ runner: RaceEntry) -> some View {
        HStack(spacing: 12) {
            Text(runner.name.split(separator: " ").first.map(String.init) ?? runner.name)
                .appFont(size: 12, weight: runner.isMe ? .semibold : .regular)
                .frame(width: 60, alignment: .leading)
                .lineLimit(1)
            GeometryReader { proxy in
                let width = proxy.size.width - 20
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 1)
                    Rectangle().fill(runner.isMe ? Color.rubric : Color.primary.opacity(0.45))
                        .frame(width: width * runner.fraction + 10, height: 2)
                    Rectangle().fill(Color.primary.opacity(0.35)).frame(width: 1, height: 9)
                        .offset(x: 10 + width * dayFraction)
                    Group {
                        if runner.isMe {
                            Circle().fill(Color.rubric).frame(width: 10, height: 10).frame(width: 20)
                        } else {
                            Avatar(url: runner.avatarURL, name: runner.name, size: 20)
                        }
                    }
                    .offset(x: width * runner.fraction)
                    .animation(.easeOut(duration: 0.5), value: runner.fraction)
                }
                .frame(height: 20)
            }
            .frame(height: 20)
            Text(verbatim: "\(runner.read)/\(runner.goal)")
                .appFont(size: 11).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let url = runner.profileURL { Task { await model.openFriendProfile(url) } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(runner.name): \(runner.read) of \(runner.goal) books"))
    }
}

private struct WeekPart: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject private var prefs = Preferences.shared
    let summary: WeekSummary

    var body: some View {
        let streak = model.readingStreak
        let current = streak?.current() ?? 0
        let days = streak?.daysThisWeek() ?? 0
        let goal = prefs.weeklyReadingDays
        VStack(alignment: .leading, spacing: 14) {
            Text("Your Week").heading()
            VStack(spacing: 8) {
                row(current == 1 ? String(localized: "day in a row") : String(localized: "days in a row"), "\(current)")
                    .help(streak?.atRisk() ?? false ? String(localized: "Read today to keep it going")
                                                    : String(localized: "Longest: \(streak?.longest ?? 0) days"))
                row(days >= goal ? String(localized: "week’s goal met") : String(localized: "days this week"), "\(days)/\(goal)")
                    .help("Right-click to change the weekly goal")
                row(String(localized: "pages"), "\(summary.pages)")
            }
            if !(streak?.readToday() ?? false) {
                Button("I read today") { Task { await model.markReadToday() } }
                    .controlSize(.small)
                    .glassButton()
                    .help("Count today as a reading day, for reading the app didn’t see")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu {
            Picker("Weekly goal", selection: $prefs.weeklyReadingDays) {
                ForEach(1...7, id: \.self) { days in
                    Text(days == 7 ? String(localized: "Every day") : String(localized: "\(days) days a week")).tag(days)
                }
            }
        }
        .task { if model.readingLog.isEmpty { model.readingLog = await ReadingLog.all() } }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).appFont(size: 12).foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: value).appFont(size: 15, weight: .medium, design: .serif).monospacedDigit()
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct NextPart: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Next").heading()
            if let volume = model.nextVolume, volume.entry.id != model.upNext?.id {
                row(volume.entry.asBook, String(localized: "Next volume · \(volume.read)/\(volume.total) read"))
            }
            if let next = model.upNext {
                row(next.asBook, model.queueDates[next.bookID].map { String(localized: "Done around \(LibraryModel.shortDate($0))") }
                    ?? String(localized: "Up next on Want to Read"))
            }
            // Two at most, so Home still fits the window.
            if let suggestion = model.suggestions.first, model.nextVolume == nil || model.upNext == nil {
                row(suggestion.book, String(localized: "Suggested for you"))
            }
            if model.upNext == nil && model.nextVolume == nil && model.suggestions.isEmpty {
                Text("Put Want to Read in your order, or open Suggestions.").appFont(size: 12).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ book: Book, _ label: String) -> some View {
        Button { model.showBookDetail(book) } label: {
            HStack(spacing: 12) {
                BookCover(url: book.coverURL, title: book.title, author: book.author, width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title).appFont(size: 13, weight: .medium, design: .serif).foregroundStyle(.primary).lineLimit(2)
                    Text(label).appFont(size: 11).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(book.author)
    }
}
