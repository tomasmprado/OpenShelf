import CoreServices
import SwiftUI

/// A word you met while reading: the sentence it was in and what it means.
struct SavedWord: Codable, Sendable, Equatable, Identifiable {
    var id = UUID().uuidString
    var word = ""
    var sentence = ""
    var definition = ""
    var bookID: String?
    var title: String?
    var added = Date()

    static let store = KeptStore<SavedWord>(namespace: "words")

    /// What the Mac's own dictionaries say, in whichever is first in the
    /// Dictionary app's settings.
    static func look(up word: String) -> String? {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return nil }
        let range = DCSGetTermRangeInString(nil, word as CFString, 0)
        guard range.location != kCFNotFound else { return nil }
        return DCSCopyTextDefinition(nil, word as CFString, range)?.takeRetainedValue() as String?
    }

    static func newestFirst(_ words: [String: SavedWord], matching term: String = "") -> [SavedWord] {
        let needle = term.trimmingCharacters(in: .whitespaces)
        return words.values
            .filter { word in needle.isEmpty || [word.word, word.sentence, word.definition, word.title ?? ""].contains { $0.localizedStandardContains(needle) } }
            .sorted { $0.added > $1.added }
    }
}

struct WordsPane: View {
    @ObservedObject var model: LibraryModel
    @State private var search = ""
    @State private var editing: SavedWord?

    var body: some View {
        let shown = SavedWord.newestFirst(model.words, matching: search)
        Group {
            if model.words.isEmpty {
                EmptyPane(text: String(localized: "Words you meet while reading, with the sentence they were in and what they mean. Save one with +, or from a quote’s menu."))
            } else if shown.isEmpty {
                EmptyPane(text: String(localized: "Nothing matches “\(search)”."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ForEach(shown) { row($0) }
                    }
                    .padding(28)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Words")
        .searchable(text: $search, placement: .toolbar, prompt: "Search words")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { editing = SavedWord() } label: { Label("Save a Word…", systemImage: "plus") }
                    .help("Save a word and look it up in your Mac’s dictionary")
            }
        }
        .task { model.words = await SavedWord.store.all() }
        .sheet(item: $editing) { WordSheet(model: model, word: $0) }
    }

    private func row(_ word: SavedWord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(word.word).heading(18).textSelection(.enabled)
                Spacer()
                if let title = word.title {
                    Text(title).appFont(size: 11).foregroundStyle(.secondary).lineLimit(1)
                }
                Menu { actions(word) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().opacity(0.4)
                    .accessibilityLabel("More actions for \(word.word)")
            }
            if !word.definition.isEmpty { ExpandableText(text: word.definition, lines: 4) }
            if !word.sentence.isEmpty { QuoteText(text: word.sentence, size: 14).padding(.top, 2) }
        }
        .contentShape(Rectangle())
        .contextMenu { actions(word) }
    }

    @ViewBuilder
    private func actions(_ word: SavedWord) -> some View {
        Button("Edit…") { editing = word }
        Button("Open in Dictionary") {
            guard let term = word.word.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                  let url = URL(string: "dict://\(term)") else { return }
            NSWorkspace.shared.open(url)
        }
        Button("Delete Word", role: .destructive) {
            Task {
                await SavedWord.store.set(nil, for: word.id)
                model.words = await SavedWord.store.all()
            }
        }
    }
}

struct WordSheet: View {
    @ObservedObject var model: LibraryModel
    @State var word: SavedWord
    /// The definition last filled in by the Mac; one you changed is left alone.
    @State private var looked = ""
    @Environment(\.dismiss) private var dismiss

    private var books: [ShelfEntry] {
        let read = (ShelfCache.read(.read)?.entries ?? [])
            .sorted { ($0.datesRead.first ?? .distantPast) > ($1.datesRead.first ?? .distantPast) }
        return (ShelfCache.read(.currentlyReading)?.entries ?? []) + read.prefix(30)
    }

    var body: some View {
        let books = books
        VStack(alignment: .leading, spacing: 14) {
            Text("Save a Word").heading(17)
            TextField("Word", text: $word.word).textFieldStyle(.roundedBorder).appFont(size: 15, design: .serif)
            WritingBox(text: $word.definition, label: "What it means", height: 110)
            WritingBox(text: $word.sentence, label: "The sentence it was in (optional)", height: 80)
            Picker("Book", selection: $word.bookID) {
                Text("No book").tag(String?.none)
                if let id = word.bookID, let title = word.title, !books.contains(where: { $0.bookID == id }) {
                    Text(title).tag(String?.some(id))
                }
                ForEach(books) { Text($0.title).tag(String?.some($0.bookID)) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(word.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task(id: word.word) {
            guard word.definition == looked else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            looked = SavedWord.look(up: word.word) ?? ""
            word.definition = looked
        }
    }

    private func save() {
        var word = word
        word.word = word.word.trimmingCharacters(in: .whitespacesAndNewlines)
        word.sentence = word.sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        word.title = word.bookID.flatMap { id in books.first { $0.bookID == id }?.title ?? word.title }
        // Saved before the pause above was over.
        if word.definition.isEmpty { word.definition = SavedWord.look(up: word.word) ?? "" }
        Task { [word] in
            await SavedWord.store.set(word, for: word.id)
            model.words = await SavedWord.store.all()
        }
        dismiss()
    }
}
