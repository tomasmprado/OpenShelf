import SwiftUI

/// A paper book you have at home, and where. Kept on this Mac (and in
/// backups and iCloud); it doesn't have to be on a Goodreads shelf.
struct OwnedBook: Codable, Sendable, Equatable, Identifiable {
    let bookID: String
    let title: String
    let author: String
    let coverURLString: String?
    /// "Living room, top shelf"; may be empty.
    var place: String
    var added = Date()

    static let store = KeptStore<OwnedBook>(namespace: "owned")
    /// The ones you don't want to read, by book id, and when you said so.
    /// Apart from `OwnedBook`, or a Mac on an older version would sync the
    /// mark away. Goodreads never hears of it.
    static let unwanted = KeptStore<Date>(namespace: "not-to-read")

    var id: String { bookID }
    var asBook: Book {
        // A book Goodreads doesn't have is kept by its ISBN or Google's id.
        let isbn = ISBN.normalized(bookID)
        return Book(id: bookID, title: title, author: author, coverURL: coverURLString.flatMap(URL.init(string:)),
                    rating: nil, isbn: isbn, goodreadsID: isbn == nil && !bookID.hasPrefix("gb:") ? bookID : nil)
    }

    /// The same work in any edition: Want to Read often has another one.
    static func workKey(_ title: String, _ author: String) -> String {
        Candidate.key(title) + "|" + ShelfFilters.authorKey(author)
    }

    static func index(_ owned: [String: OwnedBook]) -> [String: OwnedBook] {
        Dictionary(owned.values.flatMap { [($0.bookID, $0), (workKey($0.title, $0.author), $0)] }, uniquingKeysWith: { first, _ in first })
    }
}

extension LibraryModel {
    func reloadOwned() async {
        owned = await OwnedBook.store.all()
        ownedIndex = OwnedBook.index(owned).merging(await shelvedEditions(of: Array(owned.values))) { own, _ in own }
        unwanted = Set(await OwnedBook.unwanted.all().keys)
    }

    func ownedCopy(_ bookID: String, _ title: String, _ author: String) -> OwnedBook? {
        ownedIndex[bookID] ?? ownedIndex[OwnedBook.workKey(title, author)]
    }

    func ownedCopy(of entry: ShelfEntry) -> OwnedBook? { ownedCopy(entry.bookID, entry.title, entry.author) }

    /// Puts books at `place`, or takes them off the list with nil.
    func setAtHome(_ books: [Book], place: String?) async {
        let marks = place == nil ? await OwnedBook.unwanted.all() : [:]
        var removed: [OwnedBook] = []
        for book in books {
            let id = ownedCopy(book.goodreadsID ?? book.id, book.title, book.author)?.bookID ?? book.goodreadsID ?? book.id
            guard let place else {
                if let copy = owned[id] { removed.append(copy) }
                await OwnedBook.store.set(nil, for: id)
                await OwnedBook.unwanted.set(nil, for: id)
                continue
            }
            var copy = owned[id] ?? OwnedBook(bookID: id, title: book.title, author: book.author,
                                              coverURLString: book.coverURL?.absoluteString, place: "")
            copy.place = place.trimmingCharacters(in: .whitespacesAndNewlines)
            await OwnedBook.store.set(copy, for: id)
        }
        await reloadOwned()
        guard !removed.isEmpty else { return }
        offerUndo(String(localized: "Undo")) { [weak self, removed] in
            for copy in removed {
                await OwnedBook.store.set(copy, for: copy.bookID)
                await OwnedBook.unwanted.set(marks[copy.bookID], for: copy.bookID)
            }
            await self?.reloadOwned()
        }
    }

    /// Puts books from At Home on a shelf, with one Undo for them all.
    func shelve(_ books: [Book], to shelf: Shelf) async {
        var undos: [PendingChange] = []
        for book in books {
            guard let id = try? await GoodreadsLookup.bookID(for: book) else { await shelve(book, to: shelf); continue }
            let on = shelves.filter { ShelfCache.read($0)?.entries.contains { $0.bookID == id } == true }
            guard !on.contains(where: { $0.name == shelf.name }), await shelve(book, to: shelf) else { continue }
            // Back to the one of the three it was on, or off this one.
            let previous = shelf.isExclusive ? on.first(where: \.isExclusive) : nil
            undos.append(previous.map { .add(bookID: id, title: book.title, shelf: $0.name) } ?? .remove(bookID: id, title: book.title, shelf: shelf.name))
        }
        guard !undos.isEmpty else { return }
        offerUndo(String(localized: "Undo")) { [weak self, undos] in for change in undos.reversed() { self?.make(change) } }
    }

    func isUnwanted(_ book: Book) -> Bool {
        ownedCopy(book.goodreadsID ?? book.id, book.title, book.author).map { unwanted.contains($0.bookID) } ?? false
    }

    /// Says you don't want to read books you have, or takes it back. Only
    /// here: nothing changes on Goodreads.
    func setUnwanted(_ books: [Book], _ on: Bool) async {
        if on { await setAtHome(books.filter { ownedCopy($0.goodreadsID ?? $0.id, $0.title, $0.author) == nil }, place: "") }
        for copy in books.compactMap({ ownedCopy($0.goodreadsID ?? $0.id, $0.title, $0.author) }) {
            await OwnedBook.unwanted.set(on ? Date() : nil, for: copy.bookID)
        }
        await reloadOwned()
        guard on else { return }
        // Suggested until now: off the lists on screen and the saved ones.
        if recommendations.contains(where: { isUnwanted($0.book) }) {
            recommendations.removeAll { isUnwanted($0.book) }
            await DataCache.shared.write(recommendations, "picks", "v2")
        }
        if suggestions.contains(where: { isUnwanted($0.book) }) {
            suggestions.removeAll { isUnwanted($0.book) }
            await DataCache.shared.write(SavedSuggestions(items: suggestions, basis: suggestionBasis), "suggestions", "home")
        }
    }

    /// The places in use, for the menus.
    var homePlaces: [String] {
        Set(owned.values.map(\.place)).filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// "At Home ▸ Living room / New Place… / Not at Home", for one book or several.
struct AtHomeMenu: View {
    @ObservedObject var model: LibraryModel
    let books: [Book]
    var label: LocalizedStringKey = "At Home"
    let newPlace: () -> Void

    var body: some View {
        let copies = books.compactMap { model.ownedCopy($0.goodreadsID ?? $0.id, $0.title, $0.author) }
        let unwanted = !books.isEmpty && books.allSatisfy(model.isUnwanted)
        Menu(label) {
            ForEach(model.homePlaces, id: \.self) { place in
                Button { set(place) } label: {
                    if copies.count == books.count, copies.allSatisfy({ $0.place == place }) { Label(place, systemImage: "checkmark") } else { Text(place) }
                }
            }
            Button("New Place…", action: newPlace)
            if copies.isEmpty { Button("Without a Place") { set("") } }
            Divider()
            Button { Task { await model.setUnwanted(books, !unwanted) } } label: {
                if unwanted { Label("Don’t Want to Read", systemImage: "checkmark") } else { Text("Don’t Want to Read") }
            }
            if !copies.isEmpty { Button("Not at Home") { set(nil) } }
        }
    }

    private func set(_ place: String?) { Task { await model.setAtHome(books, place: place) } }
}

struct PlaceSheet: View {
    @ObservedObject var model: LibraryModel
    let books: [Book]
    @Environment(\.dismiss) private var dismiss
    @State private var place = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("At Home").heading(17)
                Text(books.count == 1 ? books[0].title : String(localized: "\(books.count) books"))
                    .appFont(size: 12).foregroundStyle(.secondary).lineLimit(2)
            }
            TextField("Where is it? “Living room, top shelf”", text: $place).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task { await model.setAtHome(books, place: place) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

/// Book Details: whether you have the book, and where.
struct AtHomeSection: View {
    let book: Book
    let bookID: String
    @ObservedObject var model: LibraryModel
    @State private var placing = false

    var body: some View {
        var book = book
        book.goodreadsID = bookID
        let books = [book]
        let copy = model.ownedCopy(bookID, book.title, book.author)
        return HStack(spacing: 10) {
            if let copy {
                Label((copy.place.isEmpty ? String(localized: "You have it at home") : String(localized: "At home: \(copy.place)"))
                          + (model.unwanted.contains(copy.bookID) ? " · " + String(localized: "you don’t want to read it") : ""),
                      systemImage: "house").appFont(size: 12)
            }
            AtHomeMenu(model: model, books: books, label: copy == nil ? "At Home" : "Change") { placing = true }.fixedSize().controlSize(.small)
        }
        .sheet(isPresented: $placing) { PlaceSheet(model: model, books: books) }
    }
}

/// Every book you have at home, by place, and apart the ones you don't want to read.
struct AtHomePane: View {
    @ObservedObject var model: LibraryModel
    @State private var search = ""
    @State private var selecting = false
    /// The books ticked, by id.
    @State private var picked: Set<String> = []

    private var shown: [OwnedBook] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        return model.owned.values
            .filter { needle.isEmpty || [$0.title, $0.author, $0.place].contains { $0.localizedStandardContains(needle) } }
            .sorted { ($0.author, $0.title) < ($1.author, $1.title) }
    }

    private func places(_ books: [OwnedBook]) -> [(place: String, books: [OwnedBook])] {
        Dictionary(grouping: books, by: \.place).map { (place: $0.key, books: $0.value) }
            // Books without a place last: they're the ones to sort out.
            .sorted { $0.place.isEmpty != $1.place.isEmpty ? $1.place.isEmpty : $0.place.localizedStandardCompare($1.place) == .orderedAscending }
    }

    var body: some View {
        let shown = shown
        let unwanted = shown.filter { model.unwanted.contains($0.bookID) }
        let borrowed = Borrowed.sorted(model.borrowed).filter { loan in
            search.isEmpty || [loan.title, loan.author, loan.person].contains { $0.localizedStandardContains(search) }
        }
        VStack(spacing: 0) {
            if model.owned.isEmpty, model.borrowed.isEmpty {
                EmptyPane(text: String(localized: "The paper books you have, and which shelf they’re on. Scan their barcodes one after another, or choose At Home in a book’s menu. The ones you don’t want to read get a part of their own. None of this goes to Goodreads."))
            } else if shown.isEmpty, borrowed.isEmpty {
                EmptyPane(text: String(localized: "Nothing matches “\(search)”."))
            } else {
                List {
                    if !borrowed.isEmpty { BorrowedPart(model: model, books: borrowed) }
                    ForEach(places(shown.filter { !model.unwanted.contains($0.bookID) }), id: \.place) { group in
                        part(group.place.isEmpty ? String(localized: "Without a Place") : group.place, group.books)
                    }
                    if !unwanted.isEmpty { part(String(localized: "Don’t Want to Read"), unwanted, showsPlace: true) }
                }
                .listStyle(.inset)
            }
            if selecting {
                Divider()
                selectionBar(shown)
            }
        }
        .onChange(of: selecting) { if !$0 { picked = [] } }
        .navigationTitle("At Home")
        .navigationSubtitle(model.owned.isEmpty ? "" : String(localized: "\(model.owned.count) books"))
        .searchable(text: $search, placement: .toolbar, prompt: "Filter")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Toggle(isOn: $selecting) { Label("Select", systemImage: "checkmark.circle") }
                    .help("Select several books to change their place or take them off the list (or ⌘-click one)")
                    .disabled(model.owned.isEmpty)
                Button { model.activeSheet = .photoHome } label: { Label("Photograph a Shelf…", systemImage: "camera") }
                    .help("Take a photo of a whole shelf and add its books at once")
                Button { model.activeSheet = .scanHome } label: { Label("Scan Books at Home…", systemImage: "barcode.viewfinder") }
                    .help("Hold up one book after another; each goes straight on this list")
            }
        }
    }

    /// A click opens the book, or ticks it while selecting; ⌘-click starts selecting.
    private func click(_ copy: OwnedBook) {
        guard selecting || NSEvent.modifierFlags.contains(.command) else { return model.showBookDetail(copy.asBook) }
        selecting = true
        picked.formSymmetricDifference([copy.bookID])
    }

    /// What to do with the books ticked, of those shown.
    private func selectionBar(_ shown: [OwnedBook]) -> some View {
        let books = shown.filter { picked.contains($0.bookID) }.map(\.asBook)
        return HStack(spacing: 12) {
            Text("Selected: \(books.count)").appFont(size: 13, design: .serif)
            Button(books.count < shown.count ? String(localized: "Select All") : String(localized: "Select None")) {
                picked = books.count < shown.count ? Set(shown.map(\.bookID)) : []
            }
            .textLink()
            Spacer()
            Group {
                Menu("Move to") {
                    ForEach(model.shelves) { shelf in Button(shelf.title) { Task { await model.shelve(books, to: shelf) } } }
                }
                AtHomeMenu(model: model, books: books, label: "Change") { model.activeSheet = .place(books) }
            }
            .fixedSize()
            .disabled(books.isEmpty)
            Button("Done") { selecting = false }.keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
    }

    private func part(_ title: String, _ books: [OwnedBook], showsPlace: Bool = false) -> some View {
        Section {
            ForEach(books) { row($0, showsPlace: showsPlace) }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text(title).heading(14).foregroundStyle(.primary)
                Text(verbatim: "\(books.count)").appFont(size: 12, design: .serif).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ copy: OwnedBook, showsPlace: Bool) -> some View {
        HStack(spacing: 14) {
            if selecting { PickMark(picked: picked.contains(copy.bookID)) }
            BookCover(url: copy.asBook.coverURL, title: copy.title, author: copy.author, width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(copy.title).appFont(size: 14, weight: .medium, design: .serif).lineLimit(1)
                Text(copy.author).appFont(size: 12).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if showsPlace { Text(copy.place).appFont(size: 11).foregroundStyle(.secondary).lineLimit(1) }
            if let loan = model.loans[copy.bookID] {
                Text("lent to \(loan.person)").appFont(size: 11).foregroundStyle(loan.isDue ? Color.rubric : Color.secondary)
            }
            Menu { actions(copy) } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().opacity(0.4)
                .accessibilityLabel("More actions for \(copy.title)")
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture { click(copy) }
        .contextMenu { actions(copy) }
        .accessibilityAction(named: Text("View Details")) { click(copy) }
    }

    @ViewBuilder
    private func actions(_ copy: OwnedBook) -> some View {
        Menu("Move to") {
            ForEach(model.shelves) { shelf in Button(shelf.title) { Task { await model.shelve([copy.asBook], to: shelf) } } }
        }
        AtHomeMenu(model: model, books: [copy.asBook]) { model.activeSheet = .place([copy.asBook]) }
        if let loan = model.loans[copy.bookID] {
            Button("Back from \(loan.person)") { Task { await model.setLoan(nil, for: copy.bookID) } }
        } else {
            Button("Lend…") { model.activeSheet = .lend(copy.asBook) }
        }
        Button("View Details…") { model.showBookDetail(copy.asBook) }
    }
}
