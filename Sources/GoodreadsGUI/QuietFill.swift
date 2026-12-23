import Foundation

extension LibraryModel {
    /// What the app does better with, fetched while nobody waits for it: pages,
    /// genres and Goodreads' rating for the books on your shelves without them;
    /// the editions in your language of books like your favourites; and the
    /// genres of what's suggested. One page at a time and well apart, because a
    /// quick run of them brings on Goodreads' robot check.
    func fillQuietly() async {
        guard !isFillingQuietly else { return }
        isFillingQuietly = true
        defer { isFillingQuietly = false }

        let known = await BookExtras.all()
        let shelved = Shelf.builtIn.flatMap { ShelfCache.read($0)?.entries ?? [] }.filter { known[$0.bookID] == nil }
        let details = await slowly(shelved, fetchDetails)
        var found = 0
        if let language = languageToFind {
            found = await slowly(Array(worksToFind.prefix(20))) { await Editions.find(work: $0, language: language) }
        }
        if found > 0 { await buildRecommendations(force: true) }

        let suggested = recommendations.prefix(30).compactMap { item -> ShelfEntry? in
            guard let id = item.book.goodreadsID, known[id] == nil else { return nil }
            return ShelfEntry(id: id, bookID: id, reviewID: nil, title: item.book.title, author: item.book.author,
                              coverURLString: nil, isbn13: item.book.isbn)
        }
        let judged = await slowly(suggested, fetchDetails)
        if judged > 0 { await buildRecommendations(force: true) }
        if details + found + judged > 0 {
            Diagnostics.shared.log("filled in", "\(details) of \(shelved.count) books, \(found) editions, \(judged) suggestions")
        }
    }

    private func fetchDetails(_ entry: ShelfEntry) async -> Bool {
        await BookExtras.fetch(entry)
        let extras = await BookExtras.all()
        // Each change redraws the window, so a few at a time.
        if extras.count >= bookExtras.count + 5 { bookExtras = extras }
        return extras[entry.bookID] != nil
    }

    /// One at a time, well apart. A page that doesn't come is skipped; two in
    /// a row means Goodreads has had enough for now. Returns how many went well.
    private func slowly<T: Sendable>(_ items: [T], _ step: @MainActor (T) async -> Bool) async -> Int {
        var done = 0, missed = 0
        for item in items {
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, loggedIn, Connectivity.shared.isOnline else { break }
            if await step(item) { done += 1; missed = 0 } else { missed += 1 }
            if missed == 2 { break }
        }
        if done > 0 { bookExtras = await BookExtras.all() }
        return done
    }
}
