import Foundation

extension LibraryModel {
    /// Pages, genres and Goodreads' rating for the books on your shelves that
    /// don't have them, then for the suggestions, which are judged by genre.
    /// One book page at a time and well apart: a quick run of them brings on
    /// Goodreads' robot check. Stops at the first that doesn't come.
    func fillQuietly() async {
        guard !isFillingQuietly else { return }
        isFillingQuietly = true
        defer { isFillingQuietly = false }

        let known = await BookExtras.all()
        let shelved = Shelf.builtIn.flatMap { ShelfCache.read($0)?.entries ?? [] }.filter { known[$0.bookID] == nil }
        let suggested = recommendations.prefix(40).compactMap { item -> ShelfEntry? in
            guard let id = item.book.goodreadsID, known[id] == nil else { return nil }
            return ShelfEntry(id: id, bookID: id, reviewID: nil, title: item.book.title, author: item.book.author,
                              coverURLString: nil, isbn13: item.book.isbn)
        }
        var done = 0
        for entry in shelved + suggested {
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, Connectivity.shared.isOnline else { break }
            await BookExtras.fetch(entry)
            let extras = await BookExtras.all()
            guard extras[entry.bookID] != nil else { break }
            done += 1
            // Each change redraws the window, so a few at a time.
            if done % 5 == 0 { bookExtras = extras }
        }
        guard done > 0 else { return }
        bookExtras = await BookExtras.all()
        Diagnostics.shared.log("book details", "filled in \(done) of \(shelved.count + suggested.count)")
        if done > shelved.count { await buildRecommendations(force: true) }
    }
}
