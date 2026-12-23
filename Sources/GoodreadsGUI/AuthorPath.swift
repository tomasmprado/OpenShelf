import SwiftUI

/// An author's books in the order they came out, with where you are in them.
enum AuthorPath {
    enum State: Equatable { case none, wanted, reading, read(Int?) }

    struct Step: Identifiable, Equatable {
        /// The edition on your shelves when there is one.
        let book: Book
        let year: Int?
        let average: Double?
        let ratings: Int
        var state = State.none
        var atHome = false
        var id: String { book.id }
    }

    /// `works` is Goodreads' list. Your edition is often another one, under a
    /// translated title, so books are matched by the work they share too.
    static func steps(works: [GoodreadsAuthorPage.Work], author: String, read: [ShelfEntry], reading: [ShelfEntry], wanted: [ShelfEntry],
                      workIDs: [String: String], years: [String: Int] = [:]) -> [Step] {
        let mine = [(read, State.read(nil)), (reading, .reading), (wanted, .wanted)].flatMap { entries, state in
            entries.map { ($0, state == .read(nil) ? State.read($0.rating.flatMap { $0 > 0 ? $0 : nil }) : state) }
        }
        // The surest signs first, so a likeness doesn't take a book from the work it is.
        let signs: [(ShelfEntry, GoodreadsAuthorPage.Work) -> Bool] = [
            { $0.bookID == $1.id || $1.workID != nil && workIDs[$0.bookID] == $1.workID },
            { Candidate.key($0.title) == Candidate.key($1.title) },
            { entry, work in series(entry.title).map { a in series(work.title).map { $0 == a } ?? false } ?? false },
        ]
        var used = Set<String>(), matches: [String: (ShelfEntry, State)] = [:]
        for sign in signs {
            for work in works where matches[work.id] == nil {
                guard let match = mine.first(where: { !used.contains($0.0.bookID) && sign($0.0, work) }) else { continue }
                matches[work.id] = match
                used.insert(match.0.bookID)
            }
        }
        var steps = works.map { work -> Step in
            let match = matches[work.id]
            let book = match?.0.asBook ?? Book(id: "gr:\(work.id)", title: work.title, author: author, coverURL: work.coverURL, rating: nil, goodreadsID: work.id)
            return Step(book: book, year: work.year, average: work.average, ratings: work.ratings, state: match?.1 ?? .none)
        }
        // On your shelves but not on the list: a volume, or a rare edition.
        for (entry, state) in mine where used.insert(entry.bookID).inserted {
            steps.append(Step(book: entry.asBook, year: years[entry.bookID], average: nil, ratings: 0, state: state))
        }
        return steps.enumerated().sorted { ($0.element.year ?? .max, $0.offset) < ($1.element.year ?? .max, $1.offset) }.map(\.element)
    }

    /// Leaves out what hardly anyone has read: extracts, box sets, odd editions.
    static func main(_ steps: [Step]) -> [Step] {
        let least = (steps.map(\.ratings).max() ?? 0) / 100
        return steps.filter { $0.state != .none || $0.ratings > least }
    }

    enum Reason { case first, atHome, wanted, popular }

    /// Where to go on: a book from Want to Read, one you have at home before
    /// the others, then the most read; with none there, the author's most read
    /// that you haven't. A series starts at its first unread book.
    static func next(_ steps: [Step]) -> (step: Step, reason: Reason)? {
        let wanted = steps.filter { $0.state == .wanted }, open = wanted.isEmpty ? steps.filter { $0.state == .none } : wanted
        guard let pick = open.max(by: { ($0.atHome ? 1 : 0, $0.ratings) < ($1.atHome ? 1 : 0, $1.ratings) }) else { return nil }
        if let place = series(pick.book.title),
           let first = steps.filter({ $0.state == .none || $0.state == .wanted })
               .compactMap({ step in series(step.book.title).flatMap { $0.name == place.name ? (step, $0.number) : nil } })
               .min(by: { $0.1 < $1.1 }), first.1 < place.number {
            return (first.0, .first)
        }
        return (pick, wanted.isEmpty ? .popular : pick.atHome ? .atHome : .wanted)
    }

    /// "Sinopse de Amor e Guerra (Geografias, #2)" → Geografias, 2
    static func series(_ title: String) -> (name: String, number: Double)? {
        guard let match = title.firstMatch(of: /\(([^()#]+?),?\s*#(\d+(?:\.\d+)?)\)\s*$/), let number = Double(match.2) else { return nil }
        return (match.1.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil), number)
    }

    // MARK: Your authors

    struct Author: Identifiable, Equatable {
        let id: String
        let name: String
        let read: Int
        let toRead: Int
        /// One of their books, for finding their page.
        let bookID: String
    }

    /// Authors you've started or have several books of, with something left to read.
    static func authors(read: [ShelfEntry], reading: [ShelfEntry], wanted: [ShelfEntry]) -> [Author] {
        let done = Dictionary(grouping: read) { ShelfFilters.authorKey($0.author) }
        let started = Set(done.keys).union(reading.map { ShelfFilters.authorKey($0.author) })
        return Dictionary(grouping: wanted) { ShelfFilters.authorKey($0.author) }.compactMap { key, books in
            guard !key.isEmpty, books.count > 1 || started.contains(key) else { return nil }
            return Author(id: key, name: books[0].author, read: done[key]?.count ?? 0, toRead: books.count, bookID: books[0].bookID)
        }
        .sorted { ($1.toRead, $1.read, $0.name) < ($0.toRead, $0.read, $1.name) }
    }
}

extension LibraryModel {
    /// The author's page, through one of their books' pages.
    func showAuthor(_ author: AuthorPath.Author) async {
        var url = await DataCache.shared.read(GoodreadsBookPage.Detail.self, "book-page", author.bookID, ttl: .infinity)?.value.about?.authorURL
        if url == nil { url = (try? await GoodreadsBookPage.fetch(bookID: author.bookID))?.about?.authorURL }
        if let url { showAuthorPage(url) } else {
            status = Status(text: String(localized: "Couldn’t find \(author.name)’s page on Goodreads."), isError: true)
        }
    }

    func authorPath(_ url: URL, name: String) async -> [AuthorPath.Step] {
        var works: [GoodreadsAuthorPage.Work] = []
        try? await DataCache.load("author-works", url.absoluteString, ttl: 30 * 86400) {
            try await GoodreadsAuthorPage.works(url: url)
        } show: { found, _ in works = found }
        guard !works.isEmpty else { return [] }
        let key = ShelfFilters.authorKey(name)
        func own(_ shelf: Shelf) -> [ShelfEntry] { (ShelfCache.read(shelf)?.entries ?? []).filter { ShelfFilters.authorKey($0.author) == key } }
        let (read, reading, wanted) = (own(.read), own(.currentlyReading), own(.wantToRead))
        var workIDs: [String: String] = [:]
        for entry in read + reading + wanted {
            workIDs[entry.bookID] = await DataCache.shared.read(GoodreadsBookPage.Detail.self, "book-page", entry.bookID, ttl: .infinity)?.value.workID
        }
        return AuthorPath.steps(works: works, author: name, read: read, reading: reading, wanted: wanted, workIDs: workIDs,
                                years: bookExtras.compactMapValues(\.year)).map { step in
            var step = step
            step.atHome = ownedCopy(step.book.goodreadsID ?? step.book.id, step.book.title, name) != nil && !isUnwanted(step.book)
            return step
        }
    }
}

/// On an author's page: the books by year, and which to read next.
struct AuthorPathView: View {
    @ObservedObject var model: LibraryModel
    let url: URL
    let author: GoodreadsAuthorPage.Detail
    @State private var steps: [AuthorPath.Step]?
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let steps, !steps.isEmpty {
                let main = AuthorPath.main(steps), shown = showsAll ? steps : main
                let done = steps.filter { if case .read = $0.state { true } else { false } }.count
                HStack(alignment: .firstTextBaseline) {
                    Text("Books, in Order").heading(14)
                    Spacer()
                    if done > 0 { Text("Read: \(done) of \(main.count)").appFont(size: 11).foregroundStyle(.secondary) }
                }
                if let next = AuthorPath.next(main) { nextLine(next.step, next.reason) }
                VStack(alignment: .leading, spacing: 9) { ForEach(shown) { row($0) } }
                if main.count < steps.count {
                    Button(showsAll ? String(localized: "Show Less") : String(localized: "Show all \(steps.count)")) { showsAll.toggle() }
                        .textLink().appFont(size: 11)
                }
            } else {
                HStack {
                    Text("Books").heading(14)
                    if steps == nil { ProgressView().controlSize(.mini) }
                }
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(author.books) { book in
                        row(.init(book: Book(id: "gr:\(book.id)", title: book.title, author: author.name, coverURL: book.coverURL,
                                             rating: nil, goodreadsID: book.id), year: nil, average: nil, ratings: 0))
                    }
                }
            }
        }
        .task(id: url) { steps = await model.authorPath(url, name: author.name) }
        // A book moved from here shows it at once.
        .onChange(of: model.shelves) { _ in Task { steps = await model.authorPath(url, name: author.name) } }
    }

    private func nextLine(_ step: AuthorPath.Step, _ reason: AuthorPath.Reason) -> some View {
        HStack(spacing: 14) {
            BookCover(url: step.book.coverURL, title: step.book.title, author: author.name, width: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text("Go on with").appFont(size: 11).foregroundStyle(Color.rubric)
                Text(step.book.title).appFont(size: 16, weight: .medium, design: .serif)
                Group {
                    switch reason {
                    case .first:   Text("The first you haven’t read in its series.")
                    case .atHome:  Text("On Want to Read, and you have it at home.")
                    case .wanted:  Text("The most read of those on Want to Read.")
                    case .popular: Text("The author’s most read book that you haven’t.")
                    }
                }
                .appFont(size: 11).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture { model.showBookDetail(step.book) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .padding(.bottom, 6)
    }

    private func row(_ step: AuthorPath.Step) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: step.year.map(String.init) ?? "–").appFont(size: 12, design: .serif).monospacedDigit()
                .foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
            Button { model.showBookDetail(step.book) } label: {
                HStack(spacing: 10) {
                    BookCover(url: step.book.coverURL, title: step.book.title, author: author.name, width: 24)
                    Text(step.book.title).appFont(size: 13, weight: .medium, design: .serif).lineLimit(1)
                        .foregroundStyle(step.state == .none ? .secondary : .primary)
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            switch step.state {
            case .read(let stars):
                if let stars { Stars(rating: stars, size: 9) }
                Label("You’ve read it", systemImage: "checkmark").appFont(size: 11).foregroundStyle(Color.rubric)
            case .reading: Text("Reading now").appFont(size: 11).foregroundStyle(Color.rubric)
            case .wanted:  Text("Want to Read").appFont(size: 11).foregroundStyle(.secondary)
            case .none:
                Button("Add") { Task { await model.shelve(step.book, to: .wantToRead) } }
                    .textLink().appFont(size: 11).disabled(model.busyBookID != nil)
                    .help("Put it on Want to Read")
                    .accessibilityLabel(Text("Put “\(step.book.title)” on Want to Read"))
            }
        }
    }
}

/// In Suggestions: the authors you have more to read of.
struct YourAuthorsSection: View {
    @ObservedObject var model: LibraryModel
    let authors: [AuthorPath.Author]
    @State private var showsAll = false
    @State private var opening: String?

    var body: some View {
        Section {
            ForEach(showsAll ? authors : Array(authors.prefix(5))) { author in
                Button {
                    opening = author.id
                    Task { await model.showAuthor(author); opening = nil }
                } label: {
                    HStack {
                        Text(author.name).appFont(size: 14, weight: .medium, design: .serif)
                        Spacer()
                        if opening == author.id { ProgressView().controlSize(.mini) }
                        Text("Read: \(author.read) · Want to Read: \(author.toRead)").appFont(size: 12).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Their books in order, and which to read next")
            }
            if authors.count > 5 {
                Button(showsAll ? String(localized: "Show Less") : String(localized: "Show all \(authors.count)")) { showsAll.toggle() }
                    .textLink().appFont(size: 11)
            }
        } header: {
            Text("Your Authors").heading(14)
        }
    }
}
