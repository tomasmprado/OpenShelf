import AppKit

/// Your notes, quotes and reviews as Markdown, one file per book, for
/// Obsidian or any folder of notes. Exporting again updates the app's part
/// of each file and leaves what you wrote under it alone.
enum MarkdownExport {

    struct Item: Equatable, Sendable {
        let book: QuoteBook
        var entry: ShelfEntry?
        var review = ""
    }

    /// Ends the app's part of a file; what follows that line is yours.
    static let marker = "%% openshelf:"

    static func text(for item: Item) -> String {
        let book = item.book
        var lines = ["---", "title: \(quoted(book.title))", "author: \(quoted(book.author))"]
        if let rating = item.entry?.rating, rating > 0 { lines.append("rating: \(rating)") }
        let dates = (item.entry?.datesRead ?? []).map { $0.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }
        if !dates.isEmpty { lines.append("read: [\(dates.joined(separator: ", "))]") }
        if let isbn = item.entry?.isbn13 ?? item.entry?.isbn { lines.append("isbn: \(quoted(isbn))") }
        if let url = LibraryModel.goodreadsURL(bookID: book.bookID), Int(book.bookID) != nil {
            lines.append("goodreads: \(url.absoluteString)")
        }
        lines += [owner(book.bookID), "---", "", "# \(book.title)", ""]
        if !book.author.isEmpty { lines += ["*\(book.author)*", ""] }
        if !book.note.isEmpty { lines += ["## " + String(localized: "Notes"), "", book.note, ""] }
        if !book.quotes.isEmpty {
            lines += ["## " + String(localized: "Quotes"), ""]
            for quote in book.quotes {
                lines += quote.text.components(separatedBy: .newlines).map { "> \($0)" }
                // Obsidian's tags can't have spaces.
                let tags = quote.detail.themes.map { "#" + $0.split(whereSeparator: \.isWhitespace).joined(separator: "-") }
                let source = ([quote.detail.pageLabel].compactMap { $0 } + tags).joined(separator: " ")
                if !source.isEmpty { lines += [">", "> — \(source)"] }
                lines.append("")
            }
        }
        if !item.review.isEmpty { lines += ["## " + String(localized: "My Review"), "", item.review, ""] }
        lines.append("\(marker) \(String(localized: "what you write below this line stays when you export again")) %%")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Says which book a file is, so two with one title never swap notes.
    private static func owner(_ bookID: String) -> String { "openshelf: \(quoted(bookID))" }

    /// The new file with what you added to the old one, or nil when the old
    /// one isn't the app's and mustn't be touched.
    static func merge(_ new: String, into existing: String?) -> String? {
        guard let existing else { return new }
        guard let mark = existing.range(of: marker) else { return nil }
        guard let end = existing[mark.upperBound...].firstIndex(where: \.isNewline) else { return new }
        return new + existing[existing.index(after: end)...]
    }

    /// The title as a file name every system (and Obsidian's links) accepts.
    static func fileName(_ title: String) -> String {
        let clean = title.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|#^[]").union(.newlines).union(.controlCharacters))
            .joined(separator: " ").split(separator: " ").joined(separator: " ")
        let name = clean.drop { ". ".contains($0) }.prefix(100).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? String(localized: "Unknown book") : name
    }

    /// Writes every item and returns how many files were written.
    static func write(_ items: [Item], to folder: URL) throws -> Int {
        var used = Set<String>()
        for item in items {
            let title = fileName(item.book.title)
            // Two books with one title; then a file of yours with that name.
            var names = [title, fileName("\(item.book.title) - \(item.book.author)"), "\(title) (\(item.book.bookID))"]
            names += names.map { "\($0) (OpenShelf)" }
            for name in names where !used.contains(name.lowercased()) {
                let file = folder.appendingPathComponent(name + ".md")
                let exists = FileManager.default.fileExists(atPath: file.path)
                // A file that can't be read is an error, not a blank to write over.
                let old = exists ? try String(contentsOf: file, encoding: .utf8) : nil
                if let old, !old.contains(owner(item.book.bookID)) { continue }
                guard let text = merge(Self.text(for: item), into: old) else { continue }
                if text != old { try text.write(to: file, atomically: true, encoding: .utf8) }
                used.insert(name.lowercased())
                break
            }
        }
        return used.count
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .components(separatedBy: .newlines).joined(separator: " ") + "\""
    }
}

extension LibraryModel {
    /// Every book with a note, a quote or a review of yours.
    func markdownItems() async -> [MarkdownExport.Item] {
        let reviews = await MyReviews.all()
        let entries = Dictionary(shelves.flatMap { ShelfCache.read($0)?.entries ?? [] }.map { ($0.bookID, $0) },
                                 uniquingKeysWith: { first, _ in first })
        var books = await QuoteLibrary.load(shelves: shelves)
        let known = Set(books.map(\.bookID))
        for bookID in reviews.keys.sorted() where !known.contains(bookID) {
            guard let entry = entries[bookID] else { continue }
            books.append(QuoteBook(bookID: bookID, title: entry.title, author: entry.author,
                                   coverURL: entry.coverURL, quotes: [], updated: Date()))
        }
        return books.map { .init(book: $0, entry: entries[$0.bookID], review: reviews[$0.bookID] ?? "") }
    }

    func exportMarkdown() async {
        let items = await markdownItems()
        guard !items.isEmpty else {
            status = Status(text: String(localized: "No notes, quotes or reviews to export yet."), isError: false)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = String(localized: "Choose a folder for your notes, such as one in your Obsidian vault.")
        panel.prompt = String(localized: "Export")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let count = try MarkdownExport.write(items, to: folder)
            status = Status(text: String(localized: "Exported \(count) books to \(folder.lastPathComponent)."), isError: false)
        } catch {
            status = Status(text: String(localized: "Couldn’t save the export: \(error.localizedDescription)"), isError: true)
        }
    }
}
