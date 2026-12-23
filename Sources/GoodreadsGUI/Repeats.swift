import SwiftUI

/// The same work twice on your shelves, in different editions.
enum Repeats {
    struct Copy: Equatable, Identifiable {
        let entry: ShelfEntry
        let shelf: Shelf
        var id: String { entry.bookID }
    }

    /// `works` has Goodreads' work ids by book id, for the ones known. They
    /// decide when both are: an edition's author can be "Autor Desconhecido".
    static func areSame(_ a: ShelfEntry, _ b: ShelfEntry, works: [String: String]) -> Bool {
        // Two volumes of one work can share its id, and aren't repeats.
        guard a.bookID != b.bookID, Volumes.split(a.title)?.number == Volumes.split(b.title)?.number else { return false }
        if let first = works[a.bookID], let second = works[b.bookID] { return first == second }
        return OwnedBook.workKey(a.title, a.author) == OwnedBook.workKey(b.title, b.author)
    }

    /// The works you have more than one edition of, in the shelves' order.
    static func groups(_ copies: [Copy], works: [String: String]) -> [[Copy]] {
        var groups: [[Copy]] = []
        var seen = Set<String>()
        // A book on a shelf of your own is on one of the three as well.
        for copy in copies where seen.insert(copy.id).inserted {
            if let index = groups.firstIndex(where: { $0.contains { areSame($0.entry, copy.entry, works: works) } }) {
                groups[index].append(copy)
            } else {
                groups.append([copy])
            }
        }
        return groups.filter { $0.count > 1 }
    }
}

extension LibraryModel {
    private var shelvedCopies: [Repeats.Copy] {
        Shelf.builtIn.flatMap { shelf in (ShelfCache.read(shelf)?.entries ?? []).map { .init(entry: $0, shelf: shelf) } }
    }

    private func savedWorks(_ copies: [Repeats.Copy]) async -> [String: String] {
        var works: [String: String] = [:]
        for copy in copies { works[copy.id] = await GoodreadsSimilar.workID(for: copy.id, fetch: false) }
        return works
    }

    /// Works with an edition on Want to Read and another there or on the other two shelves.
    func findRepeats() async {
        let copies = shelvedCopies
        let found = Repeats.groups(copies, works: await savedWorks(copies))
            .filter { $0.contains { $0.shelf.name == Shelf.wantToRead.name } }
        if found != repeats { repeats = found }
    }

    /// The editions on your shelves of books you have at home in another one.
    func shelvedEditions(of owned: [OwnedBook]) async -> [String: OwnedBook] {
        let copies = shelvedCopies
        var works = await savedWorks(copies), found: [String: OwnedBook] = [:]
        for book in owned {
            works[book.bookID] = await GoodreadsSimilar.workID(for: book.bookID, fetch: false)
            let entry = ShelfEntry(id: book.bookID, bookID: book.bookID, reviewID: nil, title: book.title, author: book.author, coverURLString: nil)
            for copy in copies where Repeats.areSame(copy.entry, entry, works: works) { found[copy.id] = book }
        }
        return found
    }

    /// Another edition of `entry` on your shelves already.
    func otherEdition(of entry: ShelfEntry) async -> Repeats.Copy? {
        let copies = shelvedCopies
        guard !copies.contains(where: { $0.id == entry.bookID }) else { return nil }
        var works = await savedWorks(copies)
        // Its page takes seconds, so it's only asked for when a title makes it likely.
        let likely = copies.contains { Candidate.key($0.entry.title) == Candidate.key(entry.title) }
        works[entry.bookID] = await GoodreadsSimilar.workID(for: entry.bookID, fetch: likely)
        return copies.first { Repeats.areSame($0.entry, entry, works: works) }
    }

    /// Whether to add `entry` all the same. A dialog of its own, because the
    /// scanner and Book Details, where this comes up, are sheets.
    func confirmsAnotherEdition(_ entry: ShelfEntry) async -> Bool {
        guard let other = await otherEdition(of: entry) else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "You already have another edition of this book")
        alert.informativeText = String(localized: "“\(other.entry.title)”, by \(other.entry.author), is on \(other.shelf.title).")
        alert.addButton(withTitle: String(localized: "Don’t Add"))
        alert.addButton(withTitle: String(localized: "Add Anyway"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// "Repeated Books" on Want to Read: each work's editions, to take off the
/// ones you don't need. Only from Want to Read: the others have dates and stars.
struct RepeatsSheet: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Repeated Books").heading()
                Text("The same book in different editions. Take off the ones you don’t need.").appFont(size: 12).foregroundStyle(.secondary)
            }
            if model.repeats.isEmpty {
                Text("No book is repeated.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(model.repeats, id: \.first?.id) { group in
                            if group != model.repeats.first { Divider() }
                            ForEach(group) { row($0) }
                        }
                    }
                }
                .frame(height: min(420, CGFloat(model.repeats.joined().count) * 74 + CGFloat(model.repeats.count) * 15))
            }
            HStack {
                if model.pendingUndo != nil { Button("Undo") { Task { await model.performPendingUndo(); await model.findRepeats() } } }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 520)
        .task { await model.findRepeats() }
    }

    private func row(_ copy: Repeats.Copy) -> some View {
        HStack(spacing: 14) {
            BookCover(url: copy.entry.coverURL, title: copy.entry.title, author: copy.entry.author, width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(copy.entry.title).appFont(size: 14, weight: .medium, design: .serif).lineLimit(1)
                Text(copy.entry.author).appFont(size: 12).foregroundStyle(.secondary).lineLimit(1)
                Text(detail(copy)).appFont(size: 11).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if copy.shelf.name == Shelf.wantToRead.name {
                Button("Take Off") {
                    Task {
                        await model.remove(copy.entry, from: copy.shelf)
                        await model.findRepeats()
                    }
                }
                .controlSize(.small)
                .accessibilityLabel(Text("Take “\(copy.entry.title)” off Want to Read"))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.showBookDetail(copy.entry.asBook) }
    }

    private func detail(_ copy: Repeats.Copy) -> String {
        var bits = [copy.shelf.title]
        if model.owned[copy.id] != nil { bits.append(String(localized: "At Home")) }
        if let added = copy.entry.dateAdded, !added.isEmpty { bits.append(String(localized: "added \(ReadDates.shown(added))")) }
        return bits.joined(separator: " · ")
    }
}
