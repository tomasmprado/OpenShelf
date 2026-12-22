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

    var id: String { bookID }
    var asBook: Book {
        Book(id: bookID, title: title, author: author, coverURL: coverURLString.flatMap(URL.init(string:)),
             rating: nil, goodreadsID: bookID)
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
        ownedIndex = OwnedBook.index(owned)
    }

    func ownedCopy(_ bookID: String, _ title: String, _ author: String) -> OwnedBook? {
        ownedIndex[bookID] ?? ownedIndex[OwnedBook.workKey(title, author)]
    }

    func ownedCopy(of entry: ShelfEntry) -> OwnedBook? { ownedCopy(entry.bookID, entry.title, entry.author) }

    /// Puts books at `place`, or takes them off the list with nil.
    func setAtHome(_ books: [Book], place: String?) async {
        for book in books {
            let id = ownedCopy(book.goodreadsID ?? book.id, book.title, book.author)?.bookID ?? book.goodreadsID ?? book.id
            guard let place else { await OwnedBook.store.set(nil, for: id); continue }
            var copy = owned[id] ?? OwnedBook(bookID: id, title: book.title, author: book.author,
                                              coverURLString: book.coverURL?.absoluteString, place: "")
            copy.place = place.trimmingCharacters(in: .whitespacesAndNewlines)
            await OwnedBook.store.set(copy, for: id)
        }
        await reloadOwned()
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
        Menu(label) {
            ForEach(model.homePlaces, id: \.self) { place in
                Button { set(place) } label: {
                    if copies.count == books.count, copies.allSatisfy({ $0.place == place }) { Label(place, systemImage: "checkmark") } else { Text(place) }
                }
            }
            Button("New Place…", action: newPlace)
            if !copies.isEmpty {
                Divider()
                Button("Not at Home") { set(nil) }
            } else {
                Button("Without a Place") { set("") }
            }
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
                Label(copy.place.isEmpty ? String(localized: "You have it at home") : String(localized: "At home: \(copy.place)"),
                      systemImage: "house").appFont(size: 12)
            }
            AtHomeMenu(model: model, books: books, label: copy == nil ? "At Home" : "Change") { placing = true }.fixedSize().controlSize(.small)
        }
        .sheet(isPresented: $placing) { PlaceSheet(model: model, books: books) }
    }
}

/// Every book you have at home, by place.
struct AtHomePane: View {
    @ObservedObject var model: LibraryModel
    @State private var search = ""
    @State private var placing: OwnedBook?

    private var places: [(place: String, books: [OwnedBook])] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        let shown = model.owned.values.filter {
            needle.isEmpty || [$0.title, $0.author, $0.place].contains { $0.localizedStandardContains(needle) }
        }
        return Dictionary(grouping: shown, by: \.place)
            .map { (place: $0.key, books: $0.value.sorted { ($0.author, $0.title) < ($1.author, $1.title) }) }
            // Books without a place last: they're the ones to sort out.
            .sorted { $0.place.isEmpty != $1.place.isEmpty ? $1.place.isEmpty : $0.place.localizedStandardCompare($1.place) == .orderedAscending }
    }

    var body: some View {
        let places = places
        Group {
            if model.owned.isEmpty {
                EmptyPane(text: String(localized: "The paper books you have, and which shelf they’re on. Scan their barcodes one after another, or choose At Home in a book’s menu."))
            } else if places.isEmpty {
                EmptyPane(text: String(localized: "Nothing matches “\(search)”."))
            } else {
                List {
                    ForEach(places, id: \.place) { group in
                        Section {
                            ForEach(group.books) { row($0) }
                        } header: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(group.place.isEmpty ? String(localized: "Without a Place") : group.place).heading(14).foregroundStyle(.primary)
                                Text(verbatim: "\(group.books.count)").appFont(size: 12, design: .serif).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("At Home")
        .navigationSubtitle(model.owned.isEmpty ? "" : String(localized: "\(model.owned.count) books"))
        .searchable(text: $search, placement: .toolbar, prompt: "Filter")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.activeSheet = .scanHome } label: { Label("Scan Books at Home…", systemImage: "barcode.viewfinder") }
                    .help("Hold up one book after another; each goes straight on this list")
            }
        }
        .sheet(item: $placing) { PlaceSheet(model: model, books: [$0.asBook]) }
    }

    private func row(_ copy: OwnedBook) -> some View {
        HStack(spacing: 14) {
            BookCover(url: copy.asBook.coverURL, title: copy.title, author: copy.author, width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(copy.title).appFont(size: 14, weight: .medium, design: .serif).lineLimit(1)
                Text(copy.author).appFont(size: 12).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let loan = model.loans[copy.bookID] {
                Text("lent to \(loan.person)").appFont(size: 11).foregroundStyle(loan.isDue ? Color.rubric : Color.secondary)
            }
            Menu { actions(copy) } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().opacity(0.4)
                .accessibilityLabel("More actions for \(copy.title)")
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture { model.showBookDetail(copy.asBook) }
        .contextMenu { actions(copy) }
        .accessibilityAction(named: Text("View Details")) { model.showBookDetail(copy.asBook) }
    }

    @ViewBuilder
    private func actions(_ copy: OwnedBook) -> some View {
        AtHomeMenu(model: model, books: [copy.asBook]) { placing = copy }
        if let loan = model.loans[copy.bookID] {
            Button("Back from \(loan.person)") { Task { await model.setLoan(nil, for: copy.bookID) } }
        } else {
            Button("Lend…") { model.activeSheet = .lend(copy.asBook) }
        }
        Button("View Details…") { model.showBookDetail(copy.asBook) }
    }
}
