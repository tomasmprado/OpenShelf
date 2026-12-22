import SwiftUI

struct ContentView: View {
    @ObservedObject private var model = LibraryModel.shared
    @ObservedObject private var session = WebSession.shared

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                switch model.selection {
                case .home:        HomePane(model: model)
                case .search:      SearchPane(model: model)
                case .suggestions: SuggestionsHub(model: model)
                case .friends:     FriendsPane(model: model)
                case .stats:       StatsPane(model: model)
                case .quotes:      NotesHub(model: model)
                case .shelf:       ShelfPane(model: model)
                }
            }
            .frame(minWidth: 480, minHeight: 420)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button { model.selection = .search } label: {
                        Label("Search", systemImage: "magnifyingglass")
                    }
                    .keyboardShortcut("k", modifiers: .command)
                    .help("Search Goodreads (⌘K)")
                }
            }
        }
        .task {
            model.refreshUpNext()
            await model.checkSession()
            if model.isHome {
                await model.buildSuggestions()
                await model.loadCurrentlyReading()
            }
            await model.warmUp()
        }
        .task { await model.checkForUpdate() }
        .task { FriendNotifier.startPolling(model) }
        .task {
            Connectivity.shared.onReconnect = { [model] in
                Task { await model.refreshAfterReconnect() }
            }
        }
        .onChange(of: model.selection) { _ in Task { await model.paneChanged() } }
        // One item drives every sheet in the app — a book's detail sheet
        // opening an author page, or an author page opening another book's
        // detail, just replaces `activeSheet`'s value, and SwiftUI dismisses
        // the old presentation and brings up the new one on its own. The
        // previous design used eight sibling `.sheet` modifiers (SwiftUI
        // won't stack a second sheet on a view already presenting one from
        // the same modifier chain) and papered over that with a "dismiss,
        // sleep 350ms, then present" hand-off; a single `.sheet(item:)`
        // doesn't need it.
        .sheet(item: $model.activeSheet) { sheet in
            switch sheet {
            case .signIn:
                SignInSheet()
                    .onDisappear { Task { await model.signInSheetClosed() } }
            case .browser:
                BrowserSheet(isPresented: Binding(
                    get: { model.activeSheet == .browser },
                    set: { if !$0 { model.activeSheet = nil } }
                ))
            case .diagnostics:
                DiagnosticsSheet(isPresented: Binding(
                    get: { model.activeSheet == .diagnostics },
                    set: { if !$0 { model.activeSheet = nil } }
                ))
            case .progress(let entry):
                ProgressSheet(entry: entry, totalPages: model.bookExtras[entry.bookID]?.pages) { percent, page, note in
                    Task { await model.updateProgress(entry, percent: percent, page: page, note: note) }
                }
            case .finish(let entry):
                FinishSheet(title: entry.title, author: entry.author, bookID: entry.bookID, cover: entry.coverURL) { rating, date, note in
                    Task {
                        await model.finish(bookID: entry.bookID, title: entry.title,
                                           rating: rating, dateRead: date, note: note)
                    }
                }
            case .finishBook(let book):
                FinishSheet(title: book.title, author: book.author, bookID: book.goodreadsID, cover: book.coverURL) { rating, date, note in
                    Task {
                        await model.finishBook(book, rating: rating, dateRead: date, note: note)
                    }
                }
            case .abandon(let entry):
                AbandonSheet(entry: entry, dnfShelf: AbandonedBooks.dnfShelf(in: model.shelves)) { reason, destination, alsoShelf in
                    Task {
                        await model.abandon(entry, reason: reason, destination: destination, alsoShelf: alsoShelf)
                    }
                }
            case .importHighlights:
                HighlightsImportSheet(model: model)
            case .readingApps:
                ReadingAppsSheet()
            case .koboSync:
                KoboSyncSheet(model: model)
            case .detail(let book):
                BookDetailView(book: book)
            case .friendProfile:
                FriendProfileSheet(model: model)
            case .authorPage:
                AuthorPageSheet(model: model)
            case .scanBarcode:
                BarcodeScanSheet(model: model)
            case .lend(let book):
                LendSheet(book: book, bookID: book.goodreadsID ?? book.id)
            case .captureQuote:
                QuoteCaptureSheet(model: model)
            }
        }
    }

    private var sidebar: some View {
        List(selection: $model.selection) {
            Label("Home", systemImage: "house")
                .tag(LibraryModel.Pane.home)

            Label("Suggestions", systemImage: "sparkles")
                .tag(LibraryModel.Pane.suggestions)

            Label("Friends", systemImage: "person.2")
                .tag(LibraryModel.Pane.friends)

            Label("Stats", systemImage: "chart.bar")
                .tag(LibraryModel.Pane.stats)

            NotesSidebarRow()
                .tag(LibraryModel.Pane.quotes)

            Section("Shelves") {
                ForEach(model.shelves) { shelf in
                    ShelfSidebarRow(model: model, shelf: shelf)
                        .tag(LibraryModel.Pane.shelf(shelf.name))
                }
            }
        }
        .frame(minWidth: 190)
        .safeAreaInset(edge: .bottom) {
            SidebarStatus(model: model, session: session)
        }
    }
}

/// A shelf in the sidebar — also a drop target for books dragged out of
/// the shelf on screen.
private struct ShelfSidebarRow: View {
    @ObservedObject var model: LibraryModel
    let shelf: Shelf
    @State private var isTargeted = false

    var body: some View {
        HStack {
            Label(shelf.title, systemImage: shelf.symbol)
            Spacer()
            if let count = shelf.count {
                Text("\(count)")
                    .appFont(size: 11)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.accentColor.opacity(isTargeted ? 0.25 : 0))
        )
        .dropDestination(for: String.self) { payloads, _ in
            model.drop(payloads, on: shelf)
        } isTargeted: { targeted in
            isTargeted = targeted && model.currentShelf?.name != shelf.name
        }
        .accessibilityHint(Text("Drop books here to move them to this shelf"))
    }
}

// MARK: - Home

/// A calm landing screen — an animated welcome, the app's own icon, what
/// you're currently reading, and one pick for what's next. Suggestions live
/// in their own section now; this only ever shows the single top pick.
private struct HomePane: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        HomeDashboard(model: model)
    }
}


// MARK: - Suggestions

/// Suggestions, Discover and Bingo, one pane with a switch at the top.
private struct SuggestionsHub: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        Group {
            switch model.suggestionsTab {
            case .picks:    SuggestionsPane(model: model)
            case .discover: DiscoverPane(model: model)
            case .bingo:    BingoPane(model: model)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                PaneTabs(selection: $model.suggestionsTab)
            }
        }
    }
}

/// Notes and quotes, and letters to yourself.
private struct NotesHub: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        Group {
            switch model.notesTab {
            case .notes:   QuotesPane(model: model)
            case .letters: LettersPane(model: model)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                PaneTabs(selection: $model.notesTab)
            }
        }
    }
}

/// The parts of a pane, as a switch at the top.
protocol PaneTab: Hashable, Identifiable, CaseIterable where AllCases: RandomAccessCollection {
    var title: String { get }
}

extension LibraryModel.SuggestionsTab: PaneTab {}
extension LibraryModel.NotesTab: PaneTab {}

private struct PaneTabs<Tab: PaneTab>: View {
    @Binding var selection: Tab

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(Tab.allCases) { tab in Text(tab.title).tag(tab) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

private struct SuggestionsPane: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject private var prefs = Preferences.shared
    @State private var showAllSeries = false

    private var subtitle: String {
        var bits: [String] = [String(localized: "from your ratings, favourites, friends and swipes")]
        if prefs.bookLanguage != .any { bits.append(prefs.bookLanguage.label) }
        return bits.joined(separator: " · ")
    }

    private func suggestionRow(_ suggestion: Suggestion, detail: String?) -> some View {
        BookRow(
            title: suggestion.book.title,
            author: suggestion.book.author,
            cover: suggestion.book.coverURL,
            detail: detail,
            stars: nil,
            isBusy: model.busyBookID == suggestion.book.id,
            onOpen: { model.showBookDetail(suggestion.book) }
        ) {
            ForEach(model.shelves) { shelf in
                Button {
                    Task { await model.shelve(suggestion.book, to: shelf) }
                } label: {
                    Label(shelf.title, systemImage: shelf.symbol)
                }
            }
            Divider()
            Button("View Details…") { model.showBookDetail(suggestion.book) }
            Button("Open on Goodreads") { Task { await model.openOnGoodreads(suggestion.book) } }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.recommendations.isEmpty && model.newReleases.isEmpty && model.seriesProgress.isEmpty {
                EmptyPane(symbol: model.isBuildingRecommendations ? "hourglass" : "sparkles",
                          text: model.recommendationNote ?? String(localized: "Nothing to suggest yet."))
            } else {
                List {
                    if !model.seriesProgress.isEmpty {
                        Section {
                            ForEach(showAllSeries ? model.seriesProgress : model.seriesProgress.filter { !$0.isComplete }) { series in
                                SeriesRow(series: series, model: model)
                            }
                            let complete = model.seriesProgress.filter(\.isComplete).count
                            if complete > 0 {
                                Button(showAllSeries ? String(localized: "Hide finished series")
                                                     : String(localized: "Show \(complete) finished series")) { showAllSeries.toggle() }
                                    .buttonStyle(.link)
                                    .appFont(size: 11)
                            }
                        } header: {
                            HStack {
                                Text("Your Series")
                                if model.isLoadingSeries { ProgressView().controlSize(.mini) }
                            }
                        }
                    }
                    if !model.recommendations.isEmpty {
                        Section {
                            ForEach(model.recommendations.prefix(25)) { item in
                                suggestionRow(Suggestion(book: item.book, reason: item.reason),
                                              detail: [item.reason, item.communityRating.map { String(format: "%.2f ★", $0) }]
                                                .compactMap { $0 }.joined(separator: " · "))
                            }
                        } header: {
                            HStack {
                                Text("Picked for You")
                                if model.isBuildingRecommendations { ProgressView().controlSize(.mini) }
                            }
                        }
                    }
                    if !model.newReleases.isEmpty {
                        Section("New from Your Authors") {
                            ForEach(model.newReleases) { suggestion in
                                suggestionRow(suggestion, detail: [suggestion.reason, suggestion.book.publishedDate]
                                    .compactMap { $0 }.joined(separator: " · "))
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }

            if let note = model.recommendationNote, !model.recommendations.isEmpty {
                Divider()
                Text(note)
                    .appFont(size: 11)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
        }
        .navigationTitle("Suggestions")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if model.isBuildingRecommendations {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        Task {
                            await model.loadNewReleases(force: true)
                            await model.loadSeries(force: true)
                            await model.buildRecommendations(force: true)
                        }
                    } label: {
                        Label("Rebuild suggestions", systemImage: "arrow.clockwise")
                    }
                    .help("Rebuild suggestions")
                }
            }
        }
    }
}

// MARK: - Friends

/// One friend's recent activity, up to five books, grouped from the flat
/// scrape result — preserves the order friends first appear in the feed.
private struct FriendGroup: Identifiable {
    let id: String
    let name: String
    let avatarURL: URL?
    let profileURL: URL?
    let items: [GoodreadsFriends.Activity]
}

private struct FriendsPane: View {
    @ObservedObject var model: LibraryModel

    private var groups: [FriendGroup] {
        var order: [String] = []
        var byFriend: [String: [GoodreadsFriends.Activity]] = [:]

        for item in model.friendActivity {
            let key = item.friendProfileURL?.absoluteString ?? item.friendName
            if byFriend[key] == nil {
                byFriend[key] = []
                order.append(key)
            }
            if byFriend[key]!.count < 5 {
                byFriend[key]!.append(item)
            }
        }

        return order.compactMap { key in
            guard let items = byFriend[key], let first = items.first else { return nil }
            return FriendGroup(id: key, name: first.friendName,
                               avatarURL: model.avatarURL(forFriendProfile: first.friendProfileURL),
                               profileURL: first.friendProfileURL, items: items)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            let groups = groups
            if !groups.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        ForEach(groups) { group in
                            FriendSection(model: model, group: group)
                        }
                    }
                    .padding(14)
                }
            } else if !model.friends.isEmpty {
                // The home feed's activity table came back empty — Goodreads
                // seems to have restructured it. Fall back to each friend's
                // own status line from `/friend`, which does still parse.
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.friends) { friend in
                            FriendStatusRow(model: model, friend: friend)
                            if friend.id != model.friends.last?.id { Divider() }
                        }
                    }
                    .padding(.vertical, 8)
                }
            } else {
                EmptyPane(symbol: model.isLoadingFriends ? "hourglass" : "person.2",
                          text: model.friendsNote ?? String(localized: "No friends found yet."))
            }
        }
        .navigationTitle("Friends")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if model.isLoadingFriends {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await model.loadFriends(force: true) } } label: {
                        Label("Refresh friends", systemImage: "arrow.clockwise")
                    }
                    .help("Refresh")
                }
            }
        }
    }
}

private struct FriendStatusRow: View {
    @ObservedObject var model: LibraryModel
    let friend: GoodreadsFriends.Friend

    var body: some View {
        Button {
            guard let url = friend.profileURL else { return }
            Task { await model.openFriendProfile(url) }
        } label: {
            HStack(spacing: 10) {
                CachedAsyncImage(url: friend.avatarURL) { phase in
                    if case .success(let image) = phase {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Circle().fill(Color.secondary.opacity(0.15))
                    }
                }
                .frame(width: 30, height: 30)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(friend.name)
                        .appFont(size: 12, weight: .semibold)
                        .foregroundStyle(.primary)

                    if let label = friend.statusLabel, let title = friend.statusBookTitle {
                        Text("\(label) \(title)")
                            .appFont(size: 11)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let title = friend.statusBookTitle {
                        Text(title)
                            .appFont(size: 11)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("No current status")
                            .appFont(size: 11)
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer(minLength: 8)

                if let cover = friend.statusCoverURL {
                    CachedAsyncImage(url: cover) { phase in
                        if case .success(let image) = phase {
                            image.resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Color.secondary.opacity(0.15)
                        }
                    }
                    .frame(width: 24, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }

                Image(systemName: "chevron.right")
                    .appFont(size: 9)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(friend.profileURL == nil ? "" : String(localized: "See \(friend.name)’s profile"))
    }
}

private struct FriendSection: View {
    @ObservedObject var model: LibraryModel
    let group: FriendGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                guard let url = group.profileURL else { return }
                Task { await model.openFriendProfile(url) }
            } label: {
                HStack(spacing: 8) {
                    CachedAsyncImage(url: group.avatarURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Circle().fill(Color.secondary.opacity(0.15))
                        }
                    }
                    .frame(width: 30, height: 30)
                    .clipShape(Circle())

                    Text(group.name)
                        .appFont(size: 13, weight: .semibold)
                        .foregroundStyle(.primary)

                    Image(systemName: "chevron.right")
                        .appFont(size: 10)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help("See \(group.name)’s profile")

            VStack(spacing: 0) {
                ForEach(group.items) { item in
                    FriendActivityRow(item: item)
                    if item.id != group.items.last?.id { Divider() }
                }
            }
            .padding(.leading, 4)
        }
    }
}

private struct FriendActivityRow: View {
    let item: GoodreadsFriends.Activity

    /// The book this update is about, for its details.
    private var book: Book? {
        guard let title = item.bookTitle,
              let id = item.bookURL.flatMap({ GoodreadsLookup.bookID(fromURL: $0.absoluteString) }) else { return nil }
        return Book(id: "gr:\(id)", title: title, author: "", coverURL: item.coverURL, rating: nil, goodreadsID: id)
    }

    var body: some View {
        content
            .contentShape(Rectangle())
            .onTapGesture { if let book { LibraryModel.shared.showBookDetail(book) } }
            .help(book == nil ? "" : String(localized: "View Details"))
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let cover = item.coverURL {
                    CachedAsyncImage(url: cover) { phase in
                        if case .success(let image) = phase {
                            image.resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Color.secondary.opacity(0.15)
                        }
                    }
                } else {
                    Color.secondary.opacity(0.15)
                }
            }
            .frame(width: 30, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 3))

            VStack(alignment: .leading, spacing: 2) {
                if let title = item.bookTitle {
                    Text(title)
                        .appFont(size: 12, weight: .medium)
                }

                HStack(spacing: 5) {
                    Text(item.action)
                        .appFont(size: 10)
                        .foregroundStyle(.tertiary)
                    if let rating = item.rating {
                        Text(String(repeating: "★", count: rating))
                            .appFont(size: 10)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel(Text("\(rating) stars"))
                    }
                }

                if let comment = item.comment, !comment.isEmpty {
                    Text(comment)
                        .appFont(size: 11)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Friend profile

private struct FriendProfileSheet: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            GlassHeader {
                Text("Profile")
                    .appFont(size: 13, weight: .semibold)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .glassButton()
            }

            if model.isLoadingFriendProfile {
                EmptyPane(symbol: "hourglass", text: String(localized: "Loading…"))
            } else if let error = model.friendProfileError {
                EmptyPane(symbol: "exclamationmark.triangle", text: error)
            } else if let profile = model.friendProfile {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 12) {
                            CachedAsyncImage(url: profile.avatarURL) { phase in
                                if case .success(let image) = phase {
                                    image.resizable().aspectRatio(contentMode: .fill)
                                } else {
                                    Circle().fill(Color.secondary.opacity(0.15))
                                }
                            }
                            .frame(width: 64, height: 64)
                            .clipShape(Circle())

                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.name)
                                    .appFont(size: 16, weight: .semibold)
                                if let stats = profile.stats {
                                    Text(GoodreadsFriends.cleanStats(stats))
                                        .appFont(size: 12)
                                        .foregroundStyle(.secondary)
                                }
                                if let url = model.friendProfileURL {
                                    Button("Open on Goodreads") { NSWorkspace.shared.open(url) }
                                        .appFont(size: 11)
                                        .buttonStyle(.link)
                                }
                            }
                        }

                        if let details = profile.details, !details.isEmpty, model.friendShelf == nil, model.tasteComparison == nil {
                            ProfileSections(model: model, details: details,
                                            firstName: profile.name.split(separator: " ").first.map(String.init) ?? profile.name)
                            Divider()
                        }

                        FriendCollectionsPicker(model: model)

                        HStack(spacing: 8) {
                            Button {
                                Task { await model.compareTastes() }
                            } label: {
                                Label("Compare Tastes", systemImage: "person.2.wave.2")
                                    .appFont(size: 11)
                            }
                            .buttonStyle(.bordered)
                            .tint(model.tasteComparison != nil && model.friendShelf == nil ? .accentColor : .secondary)
                            .disabled(model.isComparingTastes)
                            if model.isComparingTastes { ProgressView().controlSize(.small) }
                            if let error = model.tasteError {
                                Text(error).appFont(size: 11).foregroundStyle(.orange).lineLimit(2)
                            }
                        }

                        if model.friendShelf != nil {
                            FriendShelfContent(model: model)
                        } else if let comparison = model.tasteComparison {
                            TasteComparisonView(comparison: comparison,
                                                friendName: profile.name.split(separator: " ").first.map(String.init) ?? profile.name) { entry in
                                model.showBookDetail(entry.asBook)
                            }
                        } else if !profile.activity.isEmpty {
                            Text("Recent Activity")
                                .appFont(size: 12, weight: .semibold)
                                .foregroundStyle(.secondary)

                            VStack(spacing: 0) {
                                ForEach(profile.activity.prefix(20)) { item in
                                    FriendActivityRow(item: item)
                                    if item.id != profile.activity.prefix(20).last?.id { Divider() }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(width: 640, height: 760)
        .fixedSheetWindow()
    }
}

/// Want to Read / Currently Reading / Read — a friend's collections, same as
/// the sidebar's own shelf list but scoped to their id.
private struct FriendCollectionsPicker: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Collections")
                .appFont(size: 12, weight: .semibold)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                ForEach(Shelf.builtIn) { shelf in
                    let isSelected = model.friendShelf?.name == shelf.name
                    Button {
                        Task { await model.openFriendShelf(shelf) }
                    } label: {
                        Label(shelf.title, systemImage: shelf.symbol)
                            .appFont(size: 11)
                    }
                    .buttonStyle(.bordered)
                    .tint(isSelected ? .accentColor : .secondary)
                }
            }
        }
    }
}

/// A friend's shelf, read back the same way the sidebar reads your own —
/// `ShelfLibrary.load(_:ofUser:)` — so their star ratings come along with it.
/// Read-only: no shelving actions against someone else's library.
private struct FriendShelfContent: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(model.friendShelf?.title ?? "")
                    .appFont(size: 12, weight: .semibold)
                    .foregroundStyle(.secondary)
                if model.isLoadingFriendShelf {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Close") { model.closeFriendShelf() }
                    .appFont(size: 11)
                    .buttonStyle(.link)
            }

            if let error = model.friendShelfError {
                Text(error)
                    .appFont(size: 12)
                    .foregroundStyle(.secondary)
            } else if model.friendShelfEntries.isEmpty {
                Text(model.isLoadingFriendShelf ? String(localized: "Loading…") : String(localized: "Nothing on this shelf."))
                    .appFont(size: 12)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(model.friendShelfEntries) { entry in
                        BookRow(
                            title: entry.title,
                            author: entry.author,
                            cover: entry.coverURL,
                            detail: entry.dateRead.map { String(localized: "read \($0)") },
                            stars: entry.rating,
                            isBusy: false,
                            onOpen: { model.showBookDetail(entry.asBook) }
                        ) {
                            Button("View Details…") { model.showBookDetail(entry.asBook) }
                            Button("Open on Goodreads") { model.openOnGoodreads(bookID: entry.bookID) }
                        }
                        if entry.id != model.friendShelfEntries.last?.id { Divider() }
                    }
                }
            }
        }
    }
}

// MARK: - Author page

private struct AuthorPageSheet: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            GlassHeader {
                Text("Author")
                    .appFont(size: 13, weight: .semibold)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .glassButton()
            }

            if model.isLoadingAuthorPage {
                EmptyPane(symbol: "hourglass", text: String(localized: "Loading…"))
            } else if let error = model.authorPageError {
                EmptyPane(symbol: "exclamationmark.triangle", text: error)
            } else if let author = model.authorPage {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .top, spacing: 14) {
                            CachedAsyncImage(url: author.photoURL) { phase in
                                if case .success(let image) = phase {
                                    image.resizable().aspectRatio(contentMode: .fill)
                                } else {
                                    Circle().fill(Color.secondary.opacity(0.15))
                                }
                            }
                            .frame(width: 80, height: 80)
                            .clipShape(Circle())

                            VStack(alignment: .leading, spacing: 4) {
                                Text(author.name)
                                    .appFont(size: 17, weight: .semibold)
                                if let born = author.born {
                                    Text(author.birthplace.map { String(localized: "Born \(born) in \($0)") } ?? String(localized: "Born \(born)"))
                                        .appFont(size: 12)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if let died = author.died {
                                    Text("Died \(died)")
                                        .appFont(size: 12)
                                        .foregroundStyle(.secondary)
                                }
                                if let genres = author.genres {
                                    Text(genres)
                                        .appFont(size: 12)
                                        .foregroundStyle(.secondary)
                                }
                                if let avg = author.averageRating {
                                    Text("★ \(avg)" + (author.ratingsCount.map { " (\($0))" } ?? ""))
                                        .appFont(size: 12)
                                        .foregroundStyle(.secondary)
                                }
                                let counts = [author.reviewsCount.map { String(localized: "\($0) reviews") },
                                              author.distinctWorks.map { String(localized: "\($0) works") },
                                              author.followers.map { String(localized: "\($0) followers") }].compactMap { $0 }
                                if !counts.isEmpty {
                                    Text(counts.joined(separator: " · "))
                                        .appFont(size: 11)
                                        .foregroundStyle(.secondary)
                                }
                                HStack(spacing: 12) {
                                    if let website = author.website {
                                        Button("Website") { NSWorkspace.shared.open(website) }
                                            .appFont(size: 11)
                                            .buttonStyle(.link)
                                    }
                                    if let url = model.authorPageURL {
                                        Button("Open on Goodreads") { NSWorkspace.shared.open(url) }
                                            .appFont(size: 11)
                                            .buttonStyle(.link)
                                    }
                                    WikipediaLink(name: author.name)
                                }
                            }
                        }

                        if let bio = author.bio, !bio.isEmpty {
                            ExpandableText(text: bio)
                        }

                        if let influences = author.influences, !influences.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Influences").appFont(size: 12, weight: .semibold).foregroundStyle(.secondary)
                                Text(influences).appFont(size: 12).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        if let series = author.series, !series.isEmpty {
                            AuthorSeriesList(model: model, series: series, author: author.name)
                        }

                        if let quotes = author.quotes, !quotes.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Quotes").appFont(size: 12, weight: .semibold).foregroundStyle(.secondary)
                                ForEach(quotes, id: \.self) { quote in
                                    Text(quote).appFont(size: 12, italic: true).textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }

                        if !author.books.isEmpty {
                            Divider()
                            Text("Books")
                                .appFont(size: 12, weight: .semibold)
                                .foregroundStyle(.secondary)

                            ForEach(author.books) { book in
                                Button {
                                    model.showBookDetail(Book(
                                        id: "gr:\(book.id)", title: book.title, author: author.name,
                                        coverURL: book.coverURL, rating: nil, goodreadsID: book.id
                                    ))
                                } label: {
                                    HStack(spacing: 10) {
                                        Group {
                                            if let cover = book.coverURL {
                                                CachedAsyncImage(url: cover) { phase in
                                                    if case .success(let image) = phase {
                                                        image.resizable().aspectRatio(contentMode: .fill)
                                                    } else {
                                                        Color.secondary.opacity(0.15)
                                                    }
                                                }
                                            } else {
                                                Color.secondary.opacity(0.15)
                                            }
                                        }
                                        .frame(width: 30, height: 44)
                                        .clipShape(RoundedRectangle(cornerRadius: 3))

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(book.title)
                                                .appFont(size: 12, weight: .medium)
                                                .foregroundStyle(.primary)
                                            if let line = book.ratingLine {
                                                Text(line)
                                                    .appFont(size: 10)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                    }
                                }
                                .buttonStyle(.plain)
                                Divider()
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(width: 600, height: 720)
        .fixedSheetWindow()
    }
}

// MARK: - Search

private struct SearchFilterRow: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        HStack(spacing: 10) {
            Picker("", selection: $model.searchLanguage) {
                ForEach(BookLanguage.allCases) { language in
                    Text(language.label).tag(language)
                }
            }
            .labelsHidden()
            .frame(width: 130)
            .onChange(of: model.searchLanguage) { _ in model.filtersChanged() }

            Picker("", selection: $model.searchSortNewest) {
                Text("Relevance").tag(false)
                Text("Newest").tag(true)
            }
            .labelsHidden()
            .frame(width: 110)
            .onChange(of: model.searchSortNewest) { _ in model.filtersChanged() }

            HStack(spacing: 5) {
                Image(systemName: "bookmark").appFont(size: 10).foregroundStyle(.secondary)
                TextField("Subject", text: $model.searchSubject)
                    .textFieldStyle(.plain)
                    .appFont(size: 12)
                    .onChange(of: model.searchSubject) { _ in model.filtersChanged() }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(width: 140)
            .glassCapsule(interactive: true)

            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }
}

private struct SearchPane: View {
    @ObservedObject var model: LibraryModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)

                TextField("Search Goodreads", text: $model.query)
                    .textFieldStyle(.plain)
                    .appFont(size: 15)
                    .focused($focused)
                    .onChange(of: model.query) { _ in model.queryChanged() }
                    .onSubmit { model.searchNow() }

                Button { model.activeSheet = .scanBarcode } label: {
                    Image(systemName: "barcode.viewfinder")
                }
                .buttonStyle(.borderless)
                .help("Scan a book’s barcode with the camera")

                if model.isSearching {
                    ProgressView().controlSize(.small)
                } else if !model.query.isEmpty {
                    Button { model.query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassCapsule(interactive: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            SearchFilterRow(model: model)
                .glassGroup()

            if model.results.isEmpty && model.libraryMatches.isEmpty {
                EmptyPane(symbol: "books.vertical",
                          text: String(localized: "Search for a book, then add it to a shelf."))
            } else {
                List {
                    if !model.libraryMatches.isEmpty {
                        Section("On Your Shelves") {
                            ForEach(model.libraryMatches) { match in
                                BookRow(
                                    title: match.entry.title,
                                    author: match.entry.author,
                                    cover: match.entry.coverURL,
                                    detail: match.shelves.joined(separator: " · "),
                                    stars: match.entry.rating,
                                    isBusy: model.busyBookID == match.entry.bookID,
                                    onOpen: { model.showBookDetail(match.entry.asBook) }
                                ) {
                                    Button("View Details…") { model.showBookDetail(match.entry.asBook) }
                                    Button("Open on Goodreads") { model.openOnGoodreads(bookID: match.entry.bookID) }
                                }
                            }
                        }
                    }
                    if !model.results.isEmpty {
                        Section("Goodreads") {
                            ForEach(model.results) { book in
                                BookRow(
                                    title: book.title,
                                    author: book.author,
                                    cover: book.coverURL,
                                    detail: detailLine(book.rating.map { "★ \($0)" }, publisher: book.publisher),
                                    stars: nil,
                                    isBusy: model.busyBookID == book.id,
                                    onOpen: { model.showBookDetail(book) }
                                ) {
                                    ForEach(model.shelves) { shelf in
                                        Button {
                                            Task { await model.shelve(book, to: shelf) }
                                        } label: {
                                            Label(shelf.title, systemImage: shelf.symbol)
                                        }
                                    }
                                    Divider()
                                    Button {
                                        model.activeSheet = .finishBook(book)
                                    } label: {
                                        Label("Mark Read & Rate…", systemImage: "star")
                                    }
                                    Button("View Details…") { model.showBookDetail(book) }
                                    Button("Open on Goodreads") { Task { await model.openOnGoodreads(book) } }
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Search")
        .onAppear { focused = true }
    }
}

// MARK: - Shelf

private struct ShelfPane: View {
    @ObservedObject var model: LibraryModel
    @AppStorage("shelfLayout") private var layout = "list"
    @State private var picking = false
    @State private var quickRating = false

    private var isReadingNow: Bool { model.currentShelf?.name == Shelf.currentlyReading.name }
    private var isWantToRead: Bool { model.currentShelf?.name == Shelf.wantToRead.name }

    /// The bookcase isn't offered for what you're reading now.
    private var shownLayout: String { layout == "spines" && isReadingNow ? "list" : layout }

    /// How many of each work's volumes you've read, of those on your shelves.
    @State private var volumeCounts: [String: Volumes.Count] = [:]

    /// The shelf with volumes of one work joined ("Os Maias I" and "II").
    /// Not in your own order, where each book is dragged on its own.
    private var items: [ShelfItem] {
        model.sortOrder == .myOrder
            ? model.visibleEntries.map { ShelfItem(entry: $0, volumes: [$0], key: nil) }
            : Volumes.group(model.visibleEntries)
    }

    /// "1/2": volumes read, of the volumes you have.
    private func badge(_ item: ShelfItem) -> String? {
        guard item.isSet else { return nil }
        if let key = item.key, let count = volumeCounts[key] { return count.label }
        let onRead = model.currentShelf?.name == Shelf.read.name
        return Volumes.Count(read: onRead ? item.volumes.count : 0, total: item.volumes.count).label
    }

    private func countVolumes() {
        var read = ShelfCache.read(.read)?.entries ?? []
        var all = model.shelves.filter { $0.name != model.currentShelf?.name }
            .flatMap { ShelfCache.read($0)?.entries ?? [] } + model.shelfEntries
        if model.currentShelf?.name == Shelf.read.name { read = model.shelfEntries }
        all += read
        volumeCounts = Volumes.counts(read: read, all: all)
    }

    /// A work in volumes gets each volume's actions in its own submenu.
    @ViewBuilder
    private func itemActions(_ item: ShelfItem) -> some View {
        if item.isSet {
            ForEach(item.volumes) { volume in
                Menu(volume.title) { rowActions(volume) }
            }
        } else {
            rowActions(item.entry)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.visibleEntries.isEmpty {
                EmptyPane(
                    symbol: model.isLoadingShelf ? "hourglass" : "tray",
                    text: emptyText
                )
            } else if shownLayout == "spines" {
                BookshelfView(model: model, items: items, badge: badge) { item in
                    itemActions(item)
                }
            } else if shownLayout == "grid" {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 16, alignment: .top)],
                              spacing: 18) {
                        ForEach(items) { item in
                            CoverTile(entry: item.entry, isBusy: item.volumes.contains { model.busyBookID == $0.bookID },
                                      badge: badge(item)) {
                                model.showBookDetail(item.volumes[0].asBook)
                            }
                            .contextMenu { itemActions(item) }
                            .draggable(LibraryModel.dragPrefix + item.entry.id) {
                                Label(item.entry.title, systemImage: "book.closed").padding(6)
                            }
                        }
                    }
                    .padding(16)
                }
            } else {
                List {
                    ForEach(items) { item in
                        BookRow(
                            title: item.entry.title,
                            author: item.entry.author,
                            cover: item.entry.coverURL,
                            detail: detailLine(item.entry),
                            stars: item.entry.rating,
                            isBusy: item.volumes.contains { model.busyBookID == $0.bookID },
                            onOpen: { model.showBookDetail(item.volumes[0].asBook) },
                            badge: badge(item)
                        ) {
                            itemActions(item)
                        }
                        .draggable(LibraryModel.dragPrefix + item.entry.id) {
                            Label(item.entry.title, systemImage: "book.closed")
                                .padding(6)
                        }
                    }
                    .onMove(perform: model.canReorder ? { model.moveInQueue(from: $0, to: $1) } : nil)
                }
                .listStyle(.inset)
            }
            if model.sortOrder == .myOrder && !model.canReorder && !model.visibleEntries.isEmpty {
                Divider()
                Text("Clear the filters to drag books into your order.")
                    .appFont(size: 11)
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
        }
        .navigationTitle(model.currentShelf?.title ?? "")
        .navigationSubtitle(subtitle)
        .searchable(text: $model.filter, placement: .toolbar, prompt: "Filter")
        .task(id: model.shelfEntries.count) {
            ImageMemoryCache.shared.prefetch(model.visibleEntries.prefix(40).compactMap(\.coverURL))
        }
        .task(id: model.shelfEntries) { countVolumes() }
        .toolbar { toolbarContent }
        .sheet(isPresented: $picking) { PickForMeSheet(model: model, candidates: model.visibleEntries) }
        .sheet(isPresented: $quickRating) {
            QuickRateSheet(model: model, unrated: model.shelfEntries.filter { ($0.rating ?? 0) == 0 })
        }
    }

    private var subtitle: String {
        var bits: [String] = []
        if !model.shelfEntries.isEmpty { bits.append(String(localized: "\(model.visibleEntries.count) books")) }
        if let note = model.loadProgress ?? model.cacheNote { bits.append(note) }
        if model.isFillingExtras, model.extrasTotal > 0 {
            bits.append(String(localized: "Reading book pages… \(model.extrasDone) of \(model.extrasTotal)"))
        }
        return bits.joined(separator: " · ")
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("Layout", selection: Binding(get: { shownLayout }, set: { layout = $0 })) {
                Label("List", systemImage: "list.bullet").tag("list")
                Label("Covers", systemImage: "square.grid.2x2").tag("grid")
                if !isReadingNow {
                    Label("Bookcase", systemImage: "books.vertical").tag("spines")
                }
            }
            .pickerStyle(.segmented)
            .help("Show as a list, as covers or as spines on a bookcase")

            filterMenu

            Menu {
                Picker("Sort", selection: $model.sortOrder) {
                    ForEach(ShelfSortOrder.allCases.filter {
                        !$0.isForWantToRead || model.currentShelf?.name == Shelf.wantToRead.name
                    }) { order in
                        Text(order.title).tag(order)
                    }
                }
            } label: {
                Label("Sort shelf", systemImage: "arrow.up.arrow.down")
            }
            .help("Sort: \(model.sortOrder.title)")

            if model.currentShelf?.name == Shelf.wantToRead.name {
                Button { picking = true } label: {
                    Label("Pick for Me", systemImage: "dice")
                }
                .help("Suggest a book from this shelf (filters and smart lists narrow it)")
                .disabled(model.visibleEntries.isEmpty)
            }
            if model.currentShelf?.name == Shelf.read.name {
                Button { quickRating = true } label: {
                    Label("Rate Unrated", systemImage: "star.leadinghalf.filled")
                }
                .help("Rate the books on Read that have no stars, one at a time")
                .disabled(!model.shelfEntries.contains { ($0.rating ?? 0) == 0 })
            }

            Button { model.exportCurrentShelf() } label: {
                Label("Export shelf as CSV", systemImage: "square.and.arrow.down")
            }
            .help("Export this shelf as CSV")

            if model.isLoadingShelf {
                ProgressView().controlSize(.small)
            } else {
                Button { Task { await model.loadShelf(force: true) } } label: {
                    Label("Reload shelf", systemImage: "arrow.clockwise")
                }
                .help("Reload this shelf")
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("Show", selection: $model.filters.smart) {
                ForEach(ShelfFilters.SmartList.allCases.filter { $0 != .cheap || isWantToRead }) { Text($0.title).tag($0) }
            }
            if isWantToRead {
                Button(model.isCheckingPrices ? String(localized: "Checking prices…") : String(localized: "Check Prices Now")) {
                    Task { await PriceWatch.check(asked: true) }
                }
                .disabled(model.isCheckingPrices)
            }
            if model.filters.smart.needsBookPages, !model.shelfEntriesMissingPages.isEmpty {
                Button(model.isFillingExtras
                       ? String(localized: "Reading book pages… \(model.extrasDone) of \(model.extrasTotal)")
                       : String(localized: "Get page counts and ratings (\(model.shelfEntriesMissingPages.count) books)")) {
                    Task { await model.fillShelfExtras() }
                }
                .disabled(model.isFillingExtras)
            }
            Divider()
            Picker("Rating", selection: $model.filters.rating) {
                ForEach(ShelfFilters.Rating.allCases) { Text($0.title).tag($0) }
            }
            let years = ShelfFilters.years(in: model.shelfEntries)
            if !years.isEmpty {
                Picker("Year Read", selection: $model.filters.year) {
                    Text("Any year").tag(Int?.none)
                    ForEach(years, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
                }
            }
            let genres = ShelfFilters.genres(in: model.shelfEntries, extras: model.bookExtras)
            if !genres.isEmpty {
                Picker("Genre", selection: $model.filters.genre) {
                    Text("Any genre").tag(String?.none)
                    ForEach(genres, id: \.self) { Text(GenreNames.display($0)).tag(String?.some($0)) }
                }
            } else {
                Text("Genres appear once books have been opened, or after Stats → Fill In.")
            }
            if model.filters.isActive {
                Divider()
                Button("Clear Filters") { model.filters = ShelfFilters() }
            }
        } label: {
            Label("Filter shelf",
                  systemImage: model.filters.isActive
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle")
        }
        .help("Filter by rating, year read or genre")
    }

    private var emptyText: String {
        if model.isLoadingShelf { return model.loadProgress ?? String(localized: "Loading your shelf…") }
        if model.filters.smart.needsBookPages, !model.shelfEntriesMissingPages.isEmpty {
            return model.isFillingExtras
                ? String(localized: "Reading book pages… \(model.extrasDone) of \(model.extrasTotal)")
                : String(localized: "This list needs page counts and ratings. Choose Filter → Get page counts and ratings.")
        }
        if model.filters.smart == .cheap, model.offers.isEmpty {
            return model.isCheckingPrices ? String(localized: "Checking prices…")
                : String(localized: "No prices yet. Choose Filter → Check Prices Now.")
        }
        if model.filters.isActive { return String(localized: "No books match these filters.") }
        if !model.filter.isEmpty { return String(localized: "Nothing matches “\(model.filter)”.") }
        return String(localized: "Nothing here yet.")
    }

    private func detailLine(_ entry: ShelfEntry) -> String? {
        var bits: [String] = []
        if let progress = entry.progress { bits.append("\(progress)%") }
        if let date = entry.readDateTexts.first {
            let times = entry.readDateTexts.count
            bits.append(String(localized: "read \(date)") + (times > 1 ? " (\(times)×)" : ""))
        }
        if isWantToRead, let offer = model.offers[entry.bookID] {
            bits.append(String(localized: "\(offer.price.formatted) at \(offer.store)"))
        }
        if let loan = model.loans[entry.bookID] { bits.append(String(localized: "lent to \(loan.person)")) }
        return bits.isEmpty ? nil : bits.joined(separator: " · ")
    }

    @ViewBuilder
    private func rowActions(_ entry: ShelfEntry) -> some View {
        if model.currentShelf?.name == "currently-reading" {
            Button {
                model.activeSheet = .progress(entry)
            } label: {
                Label("Update Progress…", systemImage: "chart.bar")
            }
            Button {
                model.activeSheet = .abandon(entry)
            } label: {
                Label("Stop Reading…", systemImage: "xmark.circle")
            }
        }

        Button {
            model.activeSheet = .finish(entry)
        } label: {
            Label("Mark Read & Rate…", systemImage: "star")
        }

        Menu("Rate") {
            ForEach((1...5).reversed(), id: \.self) { stars in
                Button("\(stars) ★ — \(StarPicker.phrase(stars))") {
                    Task { await model.rate(entry, stars: stars) }
                }
            }
        }

        Divider()

        Menu("Move to") {
            ForEach(model.shelves.filter { $0.name != model.currentShelf?.name }) { shelf in
                Button {
                    Task { await model.move(entry, to: shelf) }
                } label: {
                    Label(shelf.title, systemImage: shelf.symbol)
                }
            }
        }

        Divider()

        Button("View Details…") { model.showBookDetail(entry.asBook) }
        if let file = BookFiles.file(for: entry.bookID) {
            Button("Open in Apple Books") {
                BookFiles.openInAppleBooks(file, bookID: entry.bookID, title: entry.title, author: entry.author)
            }
        }
        if let loan = model.loans[entry.bookID] {
            Button("Back from \(loan.person)") { Task { await model.setLoan(nil, for: entry.bookID) } }
        } else {
            Button("Lend…") { model.activeSheet = .lend(entry.asBook) }
        }
        if isWantToRead, let offer = model.offers[entry.bookID] {
            Button("Open at \(offer.store)") { NSWorkspace.shared.open(offer.price.url) }
        }
        Button("Open on Goodreads") { model.openOnGoodreads(bookID: entry.bookID) }
        if let url = LibraryModel.goodreadsURL(bookID: entry.bookID) {
            ShareLink(item: url, subject: Text(entry.title),
                      message: Text("\(entry.title) — \(entry.author)")) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
        }
        Button("Remove from Shelf", role: .destructive) {
            Task { await model.remove(entry) }
        }
    }
}

/// Combines an existing detail string (a rating, a suggestion's reason) with
/// the publisher, when there is one, into one line for `BookRow`.
private func detailLine(_ existing: String?, publisher: String?) -> String? {
    let parts = [existing, publisher.map { "· \($0)" }].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
}

/// A shelf book in the Covers layout.
private struct CoverTile: View {
    let entry: ShelfEntry
    let isBusy: Bool
    var badge: String? = nil
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button(action: open) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.secondary.opacity(0.15))
                        .overlay(Image(systemName: "book.closed").foregroundStyle(.tertiary))
                    if let cover = entry.coverURL {
                        CachedAsyncImage(url: cover) { phase in
                            if case .success(let image) = phase {
                                image.resizable().aspectRatio(contentMode: .fill)
                            }
                        }
                    }
                    if isBusy {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: 112, height: 166)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        Text(badge)
                            .appFont(size: 10, weight: .bold)
                            .monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .glassCapsule()
                            .padding(5)
                            .help("Volumes read, of the volumes on your shelves")
                    }
                }
                .shadow(color: .black.opacity(0.15), radius: 3, y: 2)
            }
            .buttonStyle(.plain)

            Text(entry.title)
                .appFont(size: 11, weight: .medium)
                .lineLimit(2)
            Text(entry.author)
                .appFont(size: 10)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let stars = entry.rating, stars > 0 {
                Text(String(repeating: "★", count: stars))
                    .appFont(size: 9)
                    .foregroundStyle(.yellow)
                    .accessibilityLabel(Text("\(stars) stars"))
            } else if let progress = entry.progress {
                ProgressView(value: Double(progress), total: 100)
                    .accessibilityLabel(Text("Progress"))
            }
        }
        .frame(width: 112, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Currently Reading carousel

struct CurrentlyReadingCarousel: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Currently Reading")
                    .appFont(size: 13, weight: .semibold)
                if model.isLoadingCurrentlyReading {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 14)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(model.currentlyReading) { entry in
                        CurrentlyReadingCard(entry: entry, isBusy: model.busyBookID == entry.bookID,
                                             finishEstimate: model.finishEstimate(for: entry),
                                             pages: model.pages(for: entry),
                                             friends: model.friendsReading(entry.bookID)) {
                            model.activeSheet = .progress(entry)
                        } onOpenDetail: {
                            model.showBookDetail(entry.asBook)
                        }
                        .contextMenu {
                            Button("Update Progress…") { model.activeSheet = .progress(entry) }
                            Button("Mark Read & Rate…") { model.activeSheet = .finish(entry) }
                            Button("Stop Reading…") { model.activeSheet = .abandon(entry) }
                            Divider()
                            Button("View Details…") { model.showBookDetail(entry.asBook) }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .glassGroup(spacing: 12)
            }
        }
        .padding(.vertical, 10)
    }
}

private struct CurrentlyReadingCard: View {
    let entry: ShelfEntry
    let isBusy: Bool
    let finishEstimate: Date?
    let pages: ReadingPace.Pages?
    let friends: [FriendReading]
    let onUpdateProgress: () -> Void
    let onOpenDetail: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onOpenDetail) {
                Group {
                    if let cover = entry.coverURL {
                        CachedAsyncImage(url: cover) { phase in
                            if case .success(let image) = phase {
                                image.resizable().aspectRatio(contentMode: .fill)
                            } else {
                                coverPlaceholder
                            }
                        }
                    } else {
                        coverPlaceholder
                    }
                }
                .frame(width: 96, height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Details for \(entry.title)"))

            Text(entry.title)
                .appFont(size: 12, weight: .medium)
                .lineLimit(2)
                .frame(width: 96, alignment: .leading)

            if let progress = entry.progress {
                ProgressView(value: Double(progress), total: 100)
                    .frame(width: 96)
                    .accessibilityLabel(Text("Progress"))
                Text(pages.map { String(localized: "\(progress)% · p. \($0.page) of \($0.total)") } ?? "\(progress)%")
                    .appFont(size: 10)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let pages, pages.left > 0 {
                    Text(pagesLeftText(pages))
                        .appFont(size: 10)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let finishEstimate {
                    Text("Done around \(LibraryModel.shortDate(finishEstimate))")
                        .appFont(size: 10)
                        .foregroundStyle(.secondary)
                        .help("At your pace so far")
                }
            } else {
                Text("No progress yet")
                    .appFont(size: 10)
                    .foregroundStyle(.tertiary)
            }

            if !friends.isEmpty {
                HStack(spacing: -5) {
                    ForEach(friends.prefix(3)) { friend in
                        CachedAsyncImage(url: friend.avatarURL) { phase in
                            if case .success(let image) = phase {
                                image.resizable().aspectRatio(contentMode: .fill)
                            } else {
                                Circle().fill(Color.secondary.opacity(0.25))
                            }
                        }
                        .frame(width: 16, height: 16)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                    }
                    Text(friendsText)
                        .appFont(size: 10)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.leading, 9)
                }
                .help(friends.map(\.name).joined(separator: ", "))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(friendsText))
            }

            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                Button("Update Progress…", action: onUpdateProgress)
                    .appFont(size: 10)
                    .buttonStyle(.link)
            }
        }
        .frame(width: 96)
        .padding(10)
        .glassCard(cornerRadius: 14)
    }

    private var friendsText: String {
        guard let first = friends.first?.name.split(separator: " ").first.map(String.init) else { return "" }
        return friends.count == 1
            ? String(localized: "\(first) is reading it too")
            : String(localized: "\(first) and \(friends.count - 1) more are reading it too")
    }

    private func pagesLeftText(_ pages: ReadingPace.Pages) -> String {
        if let plan = FinishPlans.date(for: entry.bookID),
           let needed = FinishPlans.pagesPerDay(left: pages.left, by: plan) {
            return String(localized: "\(needed) a day to finish by \(LibraryModel.shortDate(plan))")
        }
        if let perDay = pages.perDay, perDay >= 1 {
            return String(localized: "\(pages.left) pages left · ~\(Int(perDay.rounded())) a day")
        }
        return String(localized: "\(pages.left) pages left")
    }

    private var coverPlaceholder: some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(Color.secondary.opacity(0.15))
            .overlay(Image(systemName: "book.closed").foregroundStyle(.tertiary))
    }
}

// MARK: - Shared pieces

struct EmptyPane: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: symbol)
                .appFont(size: 40)
                .foregroundStyle(.tertiary)
            Text(text).foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

private struct BookRow<Actions: View>: View {
    let title: String
    let author: String
    let cover: URL?
    let detail: String?
    let stars: Int?
    let isBusy: Bool
    /// Clicking the row opens the book's details.
    var onOpen: (() -> Void)? = nil
    /// Shown on the right, e.g. "1/2" for a work's volumes.
    var badge: String? = nil
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 12) {
            coverImage

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .appFont(size: 13, weight: .medium)
                    .lineLimit(2)
                Text(author)
                    .appFont(size: 12)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if let stars, stars > 0 {
                        Text(String(repeating: "★", count: stars))
                            .appFont(size: 11)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel(Text("\(stars) stars"))
                    }
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .appFont(size: 11)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 8)

            if let badge {
                Text(badge)
                    .appFont(size: 12, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help("Volumes read, of the volumes on your shelves")
                    .accessibilityLabel(Text("\(badge) volumes read"))
            }

            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                Menu { actions() } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("More actions for \(title)")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { onOpen?() }
        .contextMenu { actions() }
        .accessibilityAction(named: Text("View Details")) { onOpen?() }
    }

    @ViewBuilder
    private var coverImage: some View {
        if let cover {
            CachedAsyncImage(url: cover) { phase in
                if case .success(let image) = phase {
                    image.resizable().aspectRatio(contentMode: .fit)
                } else {
                    placeholder
                }
            }
            .frame(width: 34, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
            placeholder.frame(width: 34, height: 50)
        }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.secondary.opacity(0.15))
            .overlay(
                Image(systemName: "book.closed")
                    .appFont(size: 14)
                    .foregroundStyle(.tertiary)
            )
            .accessibilityHidden(true)
    }
}

/// At the foot of the sidebar, only when there's something to say: an
/// action that failed, Undo, being offline, an update, and signing in when
/// signed out.
private struct SidebarStatus: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var session: WebSession
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject private var connectivity = Connectivity.shared
    @ObservedObject private var outbox = Outbox.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.isExporting, let note = model.exportProgress {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(note).appFont(size: 10).foregroundStyle(.secondary)
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var content: some View {
            if !outbox.queue.isEmpty {
                Label(outbox.isSending ? String(localized: "Sending \(outbox.queue.count) changes to Goodreads…")
                                       : String(localized: "\(outbox.queue.count) changes will go to Goodreads when you’re online"),
                      systemImage: outbox.isSending ? "arrow.triangle.2.circlepath" : "tray.and.arrow.up")
                    .appFont(size: 10)
                    .foregroundStyle(.secondary)
                    .help(outbox.queue.map(\.change.title).joined(separator: "\n"))
            }
            if !connectivity.isOnline {
                Label("Offline — showing saved data", systemImage: "wifi.slash")
                    .appFont(size: 11, weight: .medium)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .glassCapsule()
                    .help("No internet connection. What you see is from the cache, and refreshes once you're back online.")
            }
            // Only what went wrong; things that worked don't need saying.
            if let status = model.status, status.isError {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(status.text)
                        .lineLimit(4)
                        .appFont(size: 11)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let pending = model.pendingUndo {
                Button("Undo") { Task { await model.performPendingUndo() } }
                    .controlSize(.small)
                    .glassButton()
                    .help(pending.label)
            }

            if let update = model.updateAvailable {
                UpdateButton(update: update)
            }

            if prefs.showBrowserButton {
                Button("Browser") { model.startBrowser() }
                    .controlSize(.small)
                    .glassButton()
                    .help("Watch what the app is doing in the page — for troubleshooting.")
            }

            if !model.loggedIn {
                Button("Log In") { model.startSignIn() }
                    .controlSize(.small)
                    .glassProminentButton()
            }
    }
}

/// "Update to x.y.z…" in the status bar — shows what's new first, then
/// installs and relaunches when it can, otherwise opens the release page.
private struct UpdateButton: View {
    let update: UpdateChecker.Available
    @ObservedObject private var updater = SelfUpdater.shared
    @State private var showingNotes = false

    var body: some View {
        switch updater.state {
        case .downloading(let fraction):
            HStack(spacing: 6) {
                Text("Downloading \(update.version)…")
                    .appFont(size: 11).foregroundStyle(.secondary)
                if let fraction {
                    ProgressView(value: fraction)
                        .frame(width: 80)
                        .accessibilityLabel(Text("Download progress"))
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        case .installing:
            Label("Installing…", systemImage: "gearshape")
                .appFont(size: 11).foregroundStyle(.secondary)
        case .idle, .failed:
            Button(String(localized: "Update to \(update.version)…")) { showingNotes = true }
                .controlSize(.small)
                .glassProminentButton()
                .help(helpText)
                .popover(isPresented: $showingNotes, arrowEdge: .top) {
                    UpdateNotesView(update: update,
                                    canInstallInPlace: updater.canInstallInPlace && update.dmgURL != nil) {
                        showingNotes = false
                        updater.install(update)
                    }
                }
        }
    }

    private var helpText: String {
        if case .failed(let message) = updater.state {
            return String(localized: "The last attempt failed: \(message). Click to try again.")
        }
        return String(localized: "See what's new in \(update.version)")
    }
}

/// Notes in the sidebar, with how many opened letters you haven't read.
private struct NotesSidebarRow: View {
    @ObservedObject private var box = LetterBox.shared

    var body: some View {
        HStack {
            Label("Notes", systemImage: "note.text")
            Spacer()
            if box.unread > 0 {
                Text("\(box.unread)")
                    .appFont(size: 10, weight: .bold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor))
            }
        }
    }
}
