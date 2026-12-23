import Foundation

/// The JSON-RPC side of the MCP server: `initialize`, `tools/list` and
/// `tools/call`. Runs on the main actor, through `LibraryModel` and the
/// signed-in `WebSession`, exactly like the buttons in the window.
@MainActor
enum MCPTools {
    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    // MARK: JSON-RPC

    /// The reply body for one POST, or nil when it only held notifications.
    static func handle(_ body: Data) async -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: body) else {
            return encode(failure(id: NSNull(), code: -32700, message: "Parse error"))
        }
        if let batch = json as? [[String: Any]] {
            var replies: [[String: Any]] = []
            for message in batch {
                if let reply = await reply(to: message) { replies.append(reply) }
            }
            return replies.isEmpty ? nil : encode(replies)
        }
        guard let message = json as? [String: Any] else {
            return encode(failure(id: NSNull(), code: -32600, message: "Invalid Request"))
        }
        return await reply(to: message).map(encode)
    }

    private static func reply(to message: [String: Any]) async -> [String: Any]? {
        // Notifications (and replies to requests we never make) get no answer.
        guard let id = message["id"], let method = message["method"] as? String else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            let version = supportedVersions.contains(asked) ? asked : supportedVersions[0]
            let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
            return success(id: id, result: [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "OpenShelf", "title": "OpenShelf (Goodreads)", "version": appVersion],
                "instructions": """
                    OpenShelf is the user's Goodreads library on this Mac. Read tools use the app's cache \
                    (pass refresh=true for fresh data). Write tools change the user's real Goodreads account: \
                    only call them when the user asked for that change. Book ids are Goodreads book ids; \
                    get them from list_shelf, currently_reading, search_library or search_goodreads.
                    """
            ])
        case "ping":
            return success(id: id, result: [:])
        case "tools/list":
            return success(id: id, result: ["tools": tools.map(\.schema)])
        case "tools/call":
            guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }) else {
                return failure(id: id, code: -32602, message: "Unknown tool")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                let output = try await tool.run(Arguments(arguments))
                return success(id: id, result: ["content": [["type": "text", "text": text(output)]], "isError": false])
            } catch {
                return success(id: id, result: ["content": [["type": "text", "text": error.localizedDescription]],
                                                "isError": true])
            }
        default:
            return failure(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private static func success(id: Any, result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func failure(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private static func encode(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private static func text(_ object: Any) -> String {
        if let string = object as? String { return string }
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let string = String(data: data, encoding: .utf8) else { return "\(object)" }
        return string
    }

    // MARK: Tools

    struct Arguments {
        let raw: [String: Any]
        init(_ raw: [String: Any]) { self.raw = raw }

        func string(_ key: String) -> String? {
            (raw[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? (raw[key] as? NSNumber)?.stringValue
        }
        func requiredString(_ key: String) throws -> String {
            guard let value = string(key) else { throw AppError(verbatim: "Missing argument “\(key)”.") }
            return value
        }
        func int(_ key: String) -> Int? {
            if let number = raw[key] as? NSNumber { return number.intValue }
            return (raw[key] as? String).flatMap { Int($0) }
        }
        func bool(_ key: String) -> Bool {
            (raw[key] as? Bool) ?? ((raw[key] as? String) == "true")
        }
    }

    struct Tool {
        let name: String
        let title: String
        let description: String
        let properties: [String: Any]
        let required: [String]
        let readOnly: Bool
        var destructive = false
        let run: @MainActor (Arguments) async throws -> Any

        init(name: String, title: String, description: String, properties: [String: Any],
             required: [String], readOnly: Bool, destructive: Bool = false,
             run: @escaping @MainActor (Arguments) async throws -> Any) {
            self.name = name; self.title = title; self.description = description
            self.properties = properties; self.required = required
            self.readOnly = readOnly; self.destructive = destructive; self.run = run
        }

        var schema: [String: Any] {
            [
                "name": name,
                "title": title,
                "description": description,
                "inputSchema": ["type": "object", "properties": properties, "required": required],
                "annotations": ["title": title, "readOnlyHint": readOnly, "destructiveHint": destructive,
                                "openWorldHint": true]
            ]
        }
    }

    private static let bookID: [String: Any] = ["type": "string", "description": "Goodreads book id"]
    private static let shelfArg: [String: Any] = [
        "type": "string",
        "description": "Shelf: to-read (Want to Read), currently-reading, read, or a custom shelf's name"
    ]

    static let notesKey = "mcpNotes"
    static var tools: [Tool] { tools(withNotes: UserDefaults.standard.bool(forKey: notesKey)) }

    /// The notes are only offered when Settings → Assistants says so.
    static func tools(withNotes: Bool) -> [Tool] { withNotes ? libraryTools + [notesTool] : libraryTools }

    private static var notesTool: Tool {
        Tool(name: "search_notes", title: "Search my notes and quotes",
             description: "The user's own notes, saved quotes and highlights, and Goodreads reviews, by book. Without a query, the most recently changed books.",
             properties: ["query": ["type": "string", "description": "Words in a note, quote or review, or a title or author"],
                          "book_id": bookID,
                          "limit": ["type": "integer", "description": "Most books to return (default 20, max 200)"]],
             required: [], readOnly: true) { args in
            let limit = min(max(args.int("limit") ?? 20, 1), 200)
            let found = matching(await LibraryModel.shared.markdownItems(), query: args.string("query"), bookID: args.string("book_id"))
            guard !found.isEmpty else { return "No notes, quotes or reviews match." }
            return ["total_books": found.count, "books": found.prefix(limit).map { item -> [String: Any] in
                var row: [String: Any] = ["book_id": item.book.bookID, "title": item.book.title, "author": item.book.author]
                if !item.book.note.isEmpty { row["note"] = item.book.note }
                if !item.book.quotes.isEmpty { row["quotes"] = item.book.quotes.map { quote -> [String: Any] in
                    var line: [String: Any] = ["text": quote.text]
                    if !quote.detail.page.isEmpty { line["page"] = quote.detail.page }
                    if !quote.detail.themes.isEmpty { line["themes"] = quote.detail.themes }
                    return line
                } }
                if !item.review.isEmpty { row["my_review"] = item.review }
                return row
            }] as [String: Any]
        }
    }

    /// Books whose title or author match come whole; others with only the
    /// quotes, note or review that do.
    static func matching(_ items: [MarkdownExport.Item], query: String?, bookID: String?) -> [MarkdownExport.Item] {
        items.filter { bookID == nil || $0.book.bookID == bookID }.compactMap { item in
            guard let query else { return item }
            let inReview = item.review.localizedStandardContains(query)
            if let book = QuoteLibrary.filter([item.book], query).first {
                let whole = book == item.book
                return .init(book: book, entry: item.entry, review: whole || inReview ? item.review : "")
            }
            guard inReview else { return nil }
            var book = QuoteBook(bookID: item.book.bookID, title: item.book.title, author: item.book.author,
                                 coverURL: item.book.coverURL, quotes: [], updated: item.book.updated)
            book.note = ""
            return .init(book: book, entry: item.entry, review: item.review)
        }
    }

    private static var libraryTools: [Tool] { [
        Tool(name: "list_shelves", title: "List shelves",
             description: "The user's Goodreads shelves with how many books each has.",
             properties: [:], required: [], readOnly: true) { _ in
            let model = LibraryModel.shared
            if model.shelves.count <= Shelf.builtIn.count, model.loggedIn { await model.refreshShelfList() }
            return model.shelves.map { shelf -> [String: Any] in
                var row: [String: Any] = ["shelf": shelf.name, "title": shelf.title]
                if let count = shelf.count ?? ShelfCache.read(shelf)?.entries.count { row["books"] = count }
                return row
            }
        },
        Tool(name: "list_shelf", title: "List books on a shelf",
             description: "Books on one shelf, newest first as Goodreads lists them. Optional filter by title, author or ISBN.",
             properties: ["shelf": shelfArg,
                          "query": ["type": "string", "description": "Filter by title, author or ISBN"],
                          "limit": ["type": "integer", "description": "Most books to return (default 50, max 1000)"],
                          "refresh": ["type": "boolean", "description": "Fetch from Goodreads instead of the cache"]],
             required: ["shelf"], readOnly: true) { args in
            let shelf = try findShelf(try args.requiredString("shelf"))
            let (entries, fetched) = try await entries(of: shelf, refresh: args.bool("refresh"))
            let query = args.string("query") ?? ""
            let matching = entries.filter { $0.matches(query) }
            let limit = min(max(args.int("limit") ?? 50, 1), 1000)
            return ["shelf": shelf.name, "total": matching.count, "returned": min(limit, matching.count),
                    "updated": ISO8601DateFormatter().string(from: fetched),
                    "books": matching.prefix(limit).map(describe)] as [String: Any]
        },
        Tool(name: "currently_reading", title: "Currently reading",
             description: "Books on Currently Reading with progress and an estimated finish date.",
             properties: ["refresh": ["type": "boolean", "description": "Fetch from Goodreads first"]],
             required: [], readOnly: true) { args in
            let model = LibraryModel.shared
            if args.bool("refresh") || model.currentlyReading.isEmpty {
                await model.loadCurrentlyReading(force: args.bool("refresh"))
            }
            let books = model.currentlyReading.isEmpty
                ? (ShelfCache.read(.currentlyReading)?.entries ?? []) : model.currentlyReading
            return books.map { entry -> [String: Any] in
                var row = describe(entry)
                if let date = model.finishEstimate(for: entry) {
                    row["estimated_finish"] = ISO8601DateFormatter().string(from: date)
                }
                return row
            }
        },
        Tool(name: "reading_goal", title: "Reading goal",
             description: "Books read this year against the yearly goal, and whether the user is ahead or behind.",
             properties: [:], required: [], readOnly: true) { _ in
            let model = LibraryModel.shared
            if model.readingStats == nil { await model.loadStats() }
            let read = model.readThisYear
            let goal = Preferences.shared.yearlyGoal
            return ["read_this_year": read, "goal": goal,
                    "expected_by_today": ReadingStats.expectedByToday(goal: goal),
                    "ahead_by": read - ReadingStats.expectedByToday(goal: goal)] as [String: Any]
        },
        Tool(name: "reading_stats", title: "Reading stats",
             description: "Totals from the user's Read shelf: books and pages per year, average rating, top authors and genres, and books read more than once.",
             properties: [:], required: [], readOnly: true) { _ in
            let model = LibraryModel.shared
            if model.readingStats == nil { await model.loadStats() }
            guard let stats = model.readingStats else { throw AppError(verbatim: "The Read shelf hasn’t loaded yet.") }
            var result: [String: Any] = [
                "books_read": stats.totalRead, "read_this_year": model.readThisYear, "pages_this_year": stats.pagesThisYear,
                "books_with_known_pages": stats.booksWithExtras,
                "by_year": zip(stats.byYear, stats.pagesByYear).map { ["year": $0.year, "books": $0.count, "pages": $1.count] },
                "books_by_stars": Dictionary(uniqueKeysWithValues: stats.ratingCounts.enumerated().map { (String($0.offset + 1), $0.element) }),
                "top_authors": stats.topAuthors.map { ["author": $0.author, "books": $0.count] as [String: Any] },
                "top_genres": stats.topGenres.map { ["genre": $0.genre, "books": $0.count] as [String: Any] },
                "read_more_than_once": stats.reread.map { ["title": $0.title, "dates": $0.readDateTexts] as [String: Any] }
            ]
            if let average = stats.averageRating { result["average_rating"] = (average * 100).rounded() / 100 }
            return result
        },
        Tool(name: "search_library", title: "Search my library",
             description: "Finds books by title, author or ISBN across all of the user's cached shelves.",
             properties: ["query": ["type": "string", "description": "Title, author or ISBN"]],
             required: ["query"], readOnly: true) { args in
            let query = try args.requiredString("query")
            var hits: [[String: Any]] = []
            for shelf in LibraryModel.shared.shelves {
                for entry in ShelfCache.read(shelf)?.entries ?? [] where entry.matches(query) {
                    var row = describe(entry)
                    row["shelf"] = shelf.name
                    hits.append(row)
                }
            }
            return hits.isEmpty ? "No book on your shelves matches “\(query)”." as Any : hits as Any
        },
        Tool(name: "search_goodreads", title: "Search Goodreads",
             description: "Searches all of Goodreads for books, returning ids that the write tools accept.",
             properties: ["query": ["type": "string", "description": "Title, author or ISBN"]],
             required: ["query"], readOnly: true) { args in
            let books = try await SearchClient.search(try args.requiredString("query"))
            let shelved = shelvedIDs()
            return books.prefix(20).map { book -> [String: Any] in
                var row: [String: Any] = ["book_id": book.goodreadsID ?? book.id, "title": book.title,
                                          "author": book.author]
                if let rating = book.rating { row["average_rating"] = rating }
                if let shelf = shelved[book.goodreadsID ?? book.id] { row["on_shelf"] = shelf }
                return row
            }
        },
        Tool(name: "add_to_shelf", title: "Add a book to a shelf",
             description: "Puts a book on a shelf in the user's Goodreads account (moves it off its old exclusive shelf).",
             properties: ["book_id": bookID, "shelf": shelfArg], required: ["book_id", "shelf"],
             readOnly: false) { args in
            try await requireSignIn()
            let id = try args.requiredString("book_id")
            let shelf = try findShelf(try args.requiredString("shelf"))
            let before = shelvesHolding(id)
            let verification = try await ShelfService.add(bookID: id, to: shelf)
            await refresh(before + [shelf])
            let title = knownTitle(id) ?? id
            return verification == .confirmed
                ? "“\(title)” is now on \(shelf.title)."
                : "Sent “\(title)” to \(shelf.title); Goodreads didn’t confirm it yet."
        },
        Tool(name: "remove_from_shelf", title: "Remove a book from a shelf",
             description: "Takes a book off a shelf in the user's Goodreads account. On Want to Read, Currently Reading or Read this removes it from the library (and its rating/review).",
             properties: ["book_id": bookID, "shelf": shelfArg], required: ["book_id", "shelf"],
             readOnly: false, destructive: true) { args in
            try await requireSignIn()
            let id = try args.requiredString("book_id")
            let shelf = try findShelf(try args.requiredString("shelf"))
            let title = knownTitle(id) ?? id
            let verification = try await ShelfService.remove(bookID: id, from: shelf)
            await refresh([shelf])
            return verification == .confirmed
                ? "Removed “\(title)” from \(shelf.title)."
                : "Asked Goodreads to remove “\(title)” from \(shelf.title); not confirmed yet."
        },
        Tool(name: "add_book", title: "Find and shelve a book",
             description: "Searches Goodreads for a title (and optional author) and puts the best match on a shelf. Returns which book it picked.",
             properties: ["title": ["type": "string"], "author": ["type": "string"], "shelf": shelfArg],
             required: ["title", "shelf"], readOnly: false) { args in
            try await requireSignIn()
            let title = try args.requiredString("title")
            let author = args.string("author")
            let shelf = try findShelf(try args.requiredString("shelf"))
            var results = try await SearchClient.search(title)
            if let author, bestMatch(results, title: title, author: author).map({ !authorMatches($0, author) }) ?? true {
                results += try await SearchClient.search("\(title) \(author)")
            }
            guard let pick = bestMatch(results, title: title, author: author), let id = pick.goodreadsID else {
                throw AppError(verbatim: "Nothing on Goodreads matches “\(title)”.")
            }
            let before = shelvesHolding(id)
            try await ShelfService.add(bookID: id, to: shelf)
            await refresh(before + [shelf])
            return ["book_id": id, "title": pick.title, "author": pick.author, "shelf": shelf.name] as [String: Any]
        },
        Tool(name: "update_progress", title: "Update reading progress",
             description: "Sets how far the user is in a book on Currently Reading, by percent or page.",
             properties: ["book_id": bookID,
                          "percent": ["type": "integer", "minimum": 0, "maximum": 100],
                          "page": ["type": "integer", "minimum": 0],
                          "note": ["type": "string", "description": "Optional status note"]],
             required: ["book_id"], readOnly: false) { args in
            let model = try await requireSignIn()
            let id = try args.requiredString("book_id")
            let percent = args.int("percent"), page = args.int("page")
            guard percent != nil || page != nil else { throw AppError(verbatim: "Give percent or page.") }
            if model.currentlyReading.isEmpty { await model.loadCurrentlyReading() }
            guard let entry = model.currentlyReading.first(where: { $0.bookID == id }) else {
                throw AppError(verbatim: "Book \(id) isn’t on Currently Reading.")
            }
            await model.updateProgress(entry, percent: percent, page: page, note: args.string("note") ?? "")
            await model.sendOutbox()
            try checkStatus(model)
            return model.status?.text ?? "Updated “\(entry.title)”."
        },
        Tool(name: "mark_read", title: "Mark a book as read",
             description: "Moves a book to Read with today's date and an optional 1–5 star rating and note. A book already on Read keeps the date it has.",
             properties: ["book_id": bookID,
                          "rating": ["type": "integer", "minimum": 1, "maximum": 5],
                          "note": ["type": "string", "description": "Optional review/note"]],
             required: ["book_id"], readOnly: false) { args in
            let model = try await requireSignIn()
            let id = try args.requiredString("book_id")
            let title = knownTitle(id) ?? id
            await model.finish(bookID: id, title: title, rating: args.int("rating").map { min(max($0, 1), 5) },
                               dateRead: ShelfEntry.finishDate(of: id, read: ShelfCache.read(.read)?.entries ?? []),
                               note: args.string("note") ?? "")
            await model.sendOutbox()
            try checkStatus(model)
            await model.loadCurrentlyReading(force: true)
            await refresh([.read])
            return model.status?.text ?? "Marked “\(title)” as read."
        },
        Tool(name: "rate_book", title: "Rate a book",
             description: "Gives a book 1–5 stars on Goodreads.",
             properties: ["book_id": bookID, "stars": ["type": "integer", "minimum": 1, "maximum": 5]],
             required: ["book_id", "stars"], readOnly: false) { args in
            try await requireSignIn()
            let id = try args.requiredString("book_id")
            guard let stars = args.int("stars"), (1...5).contains(stars) else {
                throw AppError(verbatim: "stars must be 1 to 5.")
            }
            try await ShelfService.rate(bookID: id, stars: stars)
            await refresh(shelvesHolding(id))
            return "Rated “\(knownTitle(id) ?? id)” \(stars)★."
        }
    ] }

    // MARK: Helpers

    @discardableResult
    private static func requireSignIn() async throws -> LibraryModel {
        let model = LibraryModel.shared
        if !model.loggedIn { await model.checkSession() }
        guard model.loggedIn else { throw AppError(verbatim: "Sign in to Goodreads in OpenShelf first.") }
        await model.sendOutbox()     // what you changed in the window goes first
        return model
    }

    private static func checkStatus(_ model: LibraryModel) throws {
        if let status = model.status, status.isError { throw AppError(verbatim: status.text) }
    }

    static func findShelf(_ name: String) throws -> Shelf {
        let wanted = name.lowercased().replacingOccurrences(of: " ", with: "-")
        let aliases = ["want-to-read": "to-read", "wanttoread": "to-read", "reading": "currently-reading",
                       "lidos": "read", "quero-ler": "to-read", "a-ler": "currently-reading"]
        let slug = aliases[wanted] ?? wanted
        let all = LibraryModel.shared.shelves + Shelf.builtIn
        if let shelf = all.first(where: { $0.name.lowercased() == slug || $0.title.lowercased() == name.lowercased()
                                          || $0.label.lowercased() == name.lowercased() }) {
            return shelf
        }
        throw AppError(verbatim: "No shelf called “\(name)”. Shelves: \(all.map(\.name).joined(separator: ", ")).")
    }

    private static func entries(of shelf: Shelf, refresh: Bool) async throws -> ([ShelfEntry], Date) {
        if !refresh, let cached = ShelfCache.read(shelf) { return (cached.entries, cached.fetched) }
        try await requireSignIn()
        let fetched = try await ShelfLibrary.mine(shelf)
        ShelfCache.write(fetched, for: shelf)
        return (fetched, Date())
    }

    private static func describe(_ entry: ShelfEntry) -> [String: Any] {
        var row: [String: Any] = ["book_id": entry.bookID, "title": entry.title, "author": entry.author]
        if let rating = entry.rating, rating > 0 { row["my_rating"] = rating }
        if let progress = entry.progress { row["progress_percent"] = progress }
        if let date = entry.readDateTexts.first { row["date_read"] = date }
        if entry.readDateTexts.count > 1 { row["all_dates_read"] = entry.readDateTexts }
        if let date = entry.dateAdded, !date.isEmpty { row["date_added"] = date }
        if let isbn = entry.isbn13 ?? entry.isbn, !isbn.isEmpty { row["isbn"] = isbn }
        return row
    }

    /// The search result most likely to be the book asked for: the right
    /// author first, then the closest title, never a study guide when the
    /// real thing is there.
    static func bestMatch(_ books: [Book], title: String, author: String?) -> Book? {
        let wanted = fold(title)
        func score(_ book: Book) -> Int {
            let name = fold(book.title)
            var points = 0
            if let author, authorMatches(book, author) { points += 100 }
            if name == wanted { points += 40 } else if name.hasPrefix(wanted) { points += 25 }
            else if name.contains(wanted) { points += 10 }
            if Recommender.studyGuides.contains(where: name.contains) { points -= 80 }
            return points
        }
        return books.enumerated().max { a, b in
            let (sa, sb) = (score(a.element), score(b.element))
            return sa == sb ? a.offset > b.offset : sa < sb   // ties: Goodreads' order
        }?.element
    }

    static func authorMatches(_ book: Book, _ author: String) -> Bool {
        let have = fold(book.author)
        let parts = fold(author).split(separator: " ").filter { $0.count > 2 }
        return !parts.isEmpty && parts.allSatisfy { have.contains($0) }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "[^a-z0-9 ]", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }

    /// Shelves whose cache has this book.
    private static func shelvesHolding(_ id: String) -> [Shelf] {
        (LibraryModel.shared.shelves + Shelf.builtIn).filter { shelf in
            ShelfCache.read(shelf)?.entries.contains { $0.bookID == id } ?? false
        }
    }

    /// Re-reads shelves after a write, so the next read tool (and the window)
    /// sees the change. Failures are fine: the cache just stays as it was.
    private static func refresh(_ shelves: [Shelf]) async {
        var seen = Set<String>()
        for shelf in shelves where seen.insert(shelf.name).inserted {
            if let fresh = try? await ShelfLibrary.mine(shelf) { ShelfCache.write(fresh, for: shelf) }
        }
    }

    private static func shelvedIDs() -> [String: String] {
        var ids: [String: String] = [:]
        for shelf in Shelf.builtIn {
            for entry in ShelfCache.read(shelf)?.entries ?? [] { ids[entry.bookID] = shelf.name }
        }
        return ids
    }

    private static func knownTitle(_ id: String) -> String? {
        for shelf in LibraryModel.shared.shelves + Shelf.builtIn {
            if let entry = ShelfCache.read(shelf)?.entries.first(where: { $0.bookID == id }) { return entry.title }
        }
        return nil
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
