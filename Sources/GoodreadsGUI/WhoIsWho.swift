import SwiftUI

/// Someone in a book: the names they go by and what you want to remember
/// about them. Kept on this Mac (and in backups and iCloud).
struct BookCharacter: Codable, Sendable, Equatable, Identifiable {
    /// The name on Goodreads' list, or a made-up id for one you added.
    let id: String
    var name: String
    /// "Sonya, Sonechka"
    var others = ""
    var note = ""
    /// Taken off the list; Goodreads would bring it back.
    var hidden = false

    /// By book id: only the ones you added or changed.
    static let store = KeptStore<[BookCharacter]>(namespace: "characters")

    /// Goodreads writes other names after the main one: "Nikolai Dementiev (“Mikolka”)".
    static func from(goodreads text: String) -> BookCharacter {
        var character = BookCharacter(id: text, name: text)
        if let match = text.firstMatch(of: /^(.+?)\s*\(([^()]+)\)$/) {
            character.name = String(match.1)
            character.others = match.2.split(separator: ",")
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"“”'‘’,")) }
                .filter { !$0.isEmpty }.joined(separator: ", ")
        }
        return character
    }

    /// Goodreads' list with your changes, then the ones you added.
    static func merged(_ saved: [BookCharacter], goodreads: [String]) -> [BookCharacter] {
        var seen = Set<String>()
        let known = goodreads.filter { seen.insert($0).inserted }
        return known.map { name in saved.first { $0.id == name } ?? from(goodreads: name) } + saved.filter { !seen.contains($0.id) }
    }

    func matches(_ text: String) -> Bool {
        let words = text.split(separator: " ")
        return words.allSatisfy { word in [name, others, note].contains { $0.localizedStandardContains(word) } }
    }
}

/// The people in a book, in Book Details and in a sheet of their own.
struct WhoIsWho: View {
    let bookID: String
    /// Names from the book's page.
    let goodreads: [String]
    /// In Book Details only the first few show until asked.
    var short = false
    @State private var saved: [BookCharacter]?
    @State private var search = ""
    @State private var editing: BookCharacter?
    @State private var showsAll = false

    var body: some View {
        let all = BookCharacter.merged(saved ?? [], goodreads: goodreads).filter { !$0.hidden }
        let found = search.isEmpty ? all : all.filter { $0.matches(search) }
        let shown = short && !showsAll && search.isEmpty ? Array(found.prefix(6)) : found
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("Who’s Who").heading()
                Spacer()
                if all.count > 6 {
                    TextField("Name or note", text: $search).textFieldStyle(.roundedBorder).frame(width: 180)
                }
                Button("Add Character") { editing = BookCharacter(id: UUID().uuidString, name: search) }
                    .controlSize(.small).disabled(saved == nil)
            }
            if let editing, !all.contains(where: { $0.id == editing.id }) { editor }
            ForEach(shown) { character in
                if editing?.id == character.id { editor } else { row(character) }
            }
            if all.isEmpty, editing == nil {
                Text("Goodreads has no characters for this book. Add the ones you want to keep straight.")
                    .appFont(size: 12).foregroundStyle(.secondary)
            } else if found.isEmpty {
                Text("Nothing matches “\(search)”.").appFont(size: 12).foregroundStyle(.secondary)
            }
            if shown.count < found.count {
                Button("Show all \(found.count)") { showsAll = true }.textLink().appFont(size: 11)
            }
        }
        .task(id: bookID) { saved = await BookCharacter.store.all()[bookID] ?? [] }
    }

    private func row(_ character: BookCharacter) -> some View {
        Button { editing = character } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(character.name).appFont(size: 14, weight: .medium, design: .serif)
                    if !character.others.isEmpty {
                        Text(character.others).appFont(size: 12, design: .serif).italic().foregroundStyle(.secondary)
                    }
                }
                if !character.note.isEmpty { Text(character.note).appFont(size: 12).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(saved == nil)
        .help("Write who this is")
    }

    @ViewBuilder
    private var editor: some View {
        if let character = editing {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Name", text: field(\.name))
                TextField("Other names: “Sonya, Sonechka”", text: field(\.others))
                TextField("Who is it? “Raskolnikov’s sister”", text: field(\.note), axis: .vertical).lineLimit(1...4)
                HStack {
                    if saved?.contains(where: { $0.id == character.id }) == true || goodreads.contains(character.id) {
                        Button("Remove", role: .destructive) { remove(character) }
                    }
                    Spacer()
                    Button("Cancel") { editing = nil }
                    Button("Save") { save(character) }
                        .disabled(character.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .controlSize(.small)
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit { save(character) }
            .padding(.leading, 12)
            .overlay(alignment: .leading) { Rectangle().fill(Color.rubric).frame(width: 1.5) }
        }
    }

    private func field(_ path: WritableKeyPath<BookCharacter, String>) -> Binding<String> {
        Binding(get: { editing?[keyPath: path] ?? "" }, set: { editing?[keyPath: path] = $0 })
    }

    private func save(_ character: BookCharacter) {
        var character = character
        character.name = character.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !character.name.isEmpty else { return }
        put(character, for: character.id)
        search = ""
    }

    private func remove(_ character: BookCharacter) {
        guard goodreads.contains(character.id) else { return put(nil, for: character.id) }
        var character = BookCharacter.from(goodreads: character.id)
        character.hidden = true
        put(character, for: character.id)
    }

    private func put(_ character: BookCharacter?, for id: String) {
        var list = saved ?? []
        if let index = list.firstIndex(where: { $0.id == id }) {
            if let character { list[index] = character } else { list.remove(at: index) }
        } else if let character {
            list.append(character)
        }
        // As Goodreads has it: nothing of yours to keep.
        list.removeAll { goodreads.contains($0.id) && $0 == .from(goodreads: $0.id) }
        saved = list
        editing = nil
        Task { await BookCharacter.store.set(list.isEmpty ? nil : list, for: bookID) }
    }
}

/// Who's Who on its own, for the book you're in the middle of.
struct WhoIsWhoSheet: View {
    let entry: ShelfEntry
    @Environment(\.dismiss) private var dismiss
    @State private var names: [String]?

    var body: some View {
        VStack(spacing: 0) {
            GlassHeader {
                Text(entry.title).heading(13).lineLimit(1)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).glassButton()
            }
            if let names {
                ScrollView { WhoIsWho(bookID: entry.bookID, goodreads: names).padding(24) }
            } else {
                EmptyPane(text: String(localized: "Loading…"), isLoading: true)
            }
        }
        .frame(width: 520, height: 620)
        .fixedSheetWindow()
        .task {
            try? await DataCache.load("book-page", entry.bookID, ttl: DataCache.TTL.bookPage) {
                try await GoodreadsBookPage.fetch(bookID: entry.bookID)
            } show: { detail, _ in names = detail.about?.characters ?? [] }
            // Without Goodreads, your own list is still there.
            if names == nil { names = [] }
        }
    }
}
