import SwiftUI

/// Google Books' metadata plus Goodreads' community reviews for one book, with
/// the ability to post your own rating and review — which, like every other
/// rating action in this app, also moves the book to your Read shelf.
struct BookDetailView: View {
    let book: Book

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var model = LibraryModel.shared

    @State private var goodreadsID: String?
    @State private var resolveError: String?

    @State private var reviews: [GoodreadsBookPage.Review] = []
    @State private var pageLanguage: String?
    @State private var authorURL: URL?
    @State private var series: GoodreadsSeries.Ref?
    @State private var about: GoodreadsBookPage.About?
    @State private var genres: [String] = []
    @State private var pageCount: Int?
    /// Google Books' record, for what the Goodreads page didn't have.
    @State private var google: Book?
    @State private var note = BookNote()
    @State private var noteLoaded = false
    @State private var savedNote = BookNote()
    @State private var newQuote = ""
    @State private var photographing = false
    @State private var myReview = ""
    @State private var nextInSeries: GoodreadsSeries.Volume?
    @State private var isLoadingReviews = false
    @State private var reviewsError: String?

    @State private var rating = 0
    /// The rating Goodreads has.
    @State private var savedRating = 0
    @State private var reviewText = ""
    @State private var isPosting = false
    @State private var postError: String?
    @State private var quoteDetails: [String: QuoteDetail] = [:]
    @State private var newPage = ""
    @State private var editingQuote: Int?

    var body: some View {
        VStack(spacing: 0) {
            GlassHeader {
                Text("Book Details")
                    .heading(13)
                Spacer()
                if let goodreadsID, let url = LibraryModel.goodreadsURL(bookID: goodreadsID) {
                    ShareLink(item: url,
                              subject: Text(book.title),
                              message: Text("\(book.title) — \(book.author)")) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .glassButton()
                    .help("Share this book")
                }
                Button("Close") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .glassButton()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    BookAboutView(about: about, genres: genres.isEmpty ? shownBook.genresFromCategories : genres,
                                  book: shownBook,
                                  pages: pageCount, language: pageLanguage, preferBook: preferGoogle)
                    // Without the "(Series, #1)" Goodreads adds, which shops don't know.
                    StoreLinksView(title: book.title.replacingOccurrences(of: #"\s*\([^()]*#[^()]*\)\s*$"#, with: "",
                                                                          options: .regularExpression),
                                   author: authorName, isbn: about?.isbn13 ?? about?.isbn ?? book.isbn)
                    friendsSection
                    // Not while the page loads: it would say there are no characters.
                    if let noteKey, about != nil || !isLoadingReviews { WhoIsWho(bookID: noteKey, goodreads: about?.characters ?? [], short: true) }
                    if let id = goodreadsID ?? (resolveError != nil ? book.id : nil) {
                        BookFileSection(bookID: id, title: book.title, author: authorName)
                        HStack(spacing: 24) {
                            AtHomeSection(book: book, bookID: id, model: model)
                            LoanSection(book: book, bookID: id, model: model)
                        }
                    }
                    Divider()
                    composeBox
                    Divider()
                    notesSection
                    Divider()
                    reviewsSection
                }
                .padding(28)
            }
        }
        .frame(width: 720, height: 720)
        .fixedSheetWindow()
        .task { await resolveAndLoad() }
        .task(id: series) { await loadNextInSeries() }
        .task(id: noteKey) {
            guard let noteKey else { return }
            note = await BookNotes.note(for: noteKey)
            savedNote = note
            noteLoaded = true
            quoteDetails = await QuoteDetail.store.all()
            savedRating = ShelfCache.entry(bookID: noteKey)?.rating ?? 0
            if rating == 0 { rating = savedRating }
        }
        .task(id: note) {
            // Saved a moment after typing stops.
            guard noteLoaded, let noteKey, note != savedNote else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await BookNotes.save(note, for: noteKey)
            savedNote = note
        }
        .onDisappear {
            // Closing within the pause above would otherwise drop the last edit.
            guard noteLoaded, let noteKey, note != savedNote else { return }
            let pending = note
            Task { await BookNotes.save(pending, for: noteKey) }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 24) {
            BookCover(url: book.coverURL, title: shownBook.title, author: authorName, width: 132, whole: true)

            VStack(alignment: .leading, spacing: 4) {
                Text(shownBook.title)
                    .appFont(size: 26, weight: .semibold, design: .serif)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if preferGoogle, Suggestions.normalizedTitle(shownBook.title) != Suggestions.normalizedTitle(book.title) {
                    Text(book.title)
                        .appFont(size: 12)
                        .foregroundStyle(.secondary)
                        .help("The title on Goodreads")
                }
                if let authorURL {
                    Button(authorName) { model.showAuthorPage(authorURL) }
                        .appFont(size: 15)
                        .textLink()
                } else {
                    Text(authorName)
                        .appFont(size: 15)
                        .foregroundStyle(.secondary)
                }

                if let series {
                    seriesLine(series)
                }

                if !metaBits.isEmpty {
                    Text(metaBits.joined(separator: ", "))
                        .appFont(size: 12)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }

                if let rating = book.rating {
                    Text("Google rating: ★ \(rating)")
                        .appFont(size: 11)
                        .foregroundStyle(.secondary)
                }

                if let resolveError {
                    Text(resolveError)
                        .appFont(size: 11)
                        .foregroundStyle(.orange)
                } else if goodreadsID == nil {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small)
                        Text("Finding this book on Goodreads…")
                            .appFont(size: 11)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()
        }
    }

    @ViewBuilder
    private func seriesLine(_ series: GoodreadsSeries.Ref) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                NSWorkspace.shared.open(series.url)
            } label: {
                Label(series.position.map { String(localized: "\(series.title) #\($0)") } ?? series.title,
                      systemImage: "books.vertical")
            }
            .textLink()
            .appFont(size: 12)
            .help("Open the series on Goodreads")

            if let next = nextInSeries {
                HStack(spacing: 6) {
                    Text("Next: \(next.title)")
                        .appFont(size: 11)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button("Details") { model.showBookDetail(next.asBook) }
                        .controlSize(.small)
                        .glassButton()
                    Button("Want to Read") {
                        Task { await model.shelve(next.asBook, to: .wantToRead) }
                    }
                    .controlSize(.small)
                    .glassButton()
                    .disabled(model.busyBookID != nil)
                }
            }
        }
    }

    private func loadNextInSeries() async {
        guard let series else { nextInSeries = nil; return }
        let volumes = (try? await GoodreadsSeries.volumes(at: series.url)) ?? []
        nextInSeries = GoodreadsSeries.next(after: series.position, in: volumes)
    }

    /// A short line under the title; the full list is under Details.
    private var metaBits: [String] {
        var bits: [String] = []
        if let format = about?.format { bits.append(format) }
        if let pages = pageCount ?? book.pageCount { bits.append(String(localized: "\(pages) pages")) }
        if let year = (about?.firstPublished ?? about?.published).map({ $0.formatted(.dateTime.year()) })
            ?? book.publishedDate.map({ String($0.prefix(4)) }) {
            bits.append(year)
        }
        return bits
    }

    /// Books opened from a friend's update arrive without an author.
    private var authorName: String {
        book.author.isEmpty ? (about?.authorName ?? "") : book.author
    }

    // MARK: - Friends

    @ViewBuilder
    private var friendsSection: some View {
        if let goodreadsID {
            let readers = FriendsBooks.friends(with: goodreadsID, in: model.friendsBooks)
            if !readers.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Friends Who Read This").heading()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(readers) { friendChip($0) }
                        }
                    }
                }
            } else if let progress = model.friendsBooksProgress {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(progress).appFont(size: 11).foregroundStyle(.secondary)
                }
            } else if model.friendsBooks.isEmpty {
                Button {
                    Task { await model.syncFriendsBooks() }
                } label: {
                    Label("See which friends have read this", systemImage: "person.2")
                }
                .textLink()
                .appFont(size: 11)
                .help("Reads your friends’ Read and Currently Reading shelves once; refreshed every few days")
            }
        }
    }

    private func friendChip(_ friend: FriendReading) -> some View {
        Button {
            if let url = friend.profileURL { Task { await model.openFriendProfile(url) } }
        } label: {
            HStack(spacing: 6) {
                Avatar(url: friend.avatarURL, name: friend.name, size: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(friend.name).appFont(size: 11, weight: .medium).lineLimit(1)
                    Group {
                        switch friend.book.state {
                        case .reading:
                            Text("Reading now")
                        case .read:
                            if let rating = friend.book.rating {
                                Stars(rating: rating, size: 9)
                            } else {
                                Text("Read it")
                            }
                        }
                    }
                    .appFont(size: 10)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.secondary.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText(friend)))
    }

    private func accessibilityText(_ friend: FriendReading) -> String {
        switch friend.book.state {
        case .reading: return String(localized: "\(friend.name), reading it now")
        case .read:
            if let rating = friend.book.rating { return String(localized: "\(friend.name), rated it \(rating) stars") }
            return String(localized: "\(friend.name), read it")
        }
    }

    // MARK: - Notes

    /// Notes are filed under the Goodreads id, so they're found again from
    /// any shelf or search result. A book Goodreads doesn't know falls back
    /// to its own id.
    private var noteKey: String? {
        goodreadsID ?? (resolveError != nil ? book.id : nil)
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("My Notes").heading()
                Spacer()
                Text("Only on this Mac")
                    .appFont(size: 10)
                    .foregroundStyle(.tertiary)
            }

            TextEditor(text: $note.text)
                .appFont(size: 12)
                .frame(minHeight: 54, maxHeight: 110)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                .disabled(!noteLoaded)
                .accessibilityLabel(Text("My notes"))

            ForEach(Array(note.quotes.enumerated()), id: \.offset) { index, quote in
                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .leading, spacing: 3) {
                        QuoteText(text: quote, size: 14)
                        if let caption = detail(of: quote).caption {
                            Text(caption).appFont(size: 11).foregroundStyle(.secondary).padding(.leading, 11)
                        }
                    }
                    Spacer()
                    Button { editingQuote = index } label: { Image(systemName: "pencil") }
                        .buttonStyle(.borderless)
                        .help("Page and Themes…")
                        .accessibilityLabel(Text("Page and Themes…"))
                    Button {
                        note.quotes.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Remove quote"))
                }
            }

            HStack {
                TextField("Add a quote", text: $newQuote, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...3)
                    .onSubmit(addQuote)
                TextField("Page", text: $newPage)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                    .onSubmit(addQuote)
                Button("Add", action: addQuote)
                    .disabled(newQuote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !noteLoaded)
                Button { photographing = true } label: { Image(systemName: "text.viewfinder") }
                    .disabled(!noteLoaded)
                    .help("Photograph a page and keep a quote from it")
                    .accessibilityLabel(Text("Photograph a Quote…"))
            }
            .sheet(isPresented: $photographing) {
                QuoteCaptureSheet(model: model, bookTitle: book.title) { quote, detail in
                    note.quotes.append(quote)
                    setDetail(detail, for: quote)
                }
            }
            .sheet(isPresented: Binding(get: { editingQuote != nil }, set: { if !$0 { editingQuote = nil } })) {
                if let index = editingQuote, note.quotes.indices.contains(index) {
                    let old = note.quotes[index]
                    EditQuoteSheet(text: old, detail: detail(of: old)) { text, detail in
                        guard note.quotes.indices.contains(index), note.quotes[index] == old else { return }
                        note.quotes[index] = text
                        setDetail(detail, for: text, replacing: old)
                    }
                }
            }
        }
    }

    private func addQuote() {
        let quote = newQuote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, noteLoaded else { return }
        note.quotes.append(quote)
        setDetail(QuoteDetail(page: newPage.trimmingCharacters(in: .whitespaces)), for: quote)
        newQuote = ""
        newPage = ""
    }

    private func detail(of quote: String) -> QuoteDetail {
        noteKey.flatMap { quoteDetails[QuoteDetail.key(quote, in: $0)] } ?? QuoteDetail()
    }

    private func setDetail(_ detail: QuoteDetail, for quote: String, replacing old: String? = nil) {
        guard let noteKey else { return }
        quoteDetails[QuoteDetail.key(quote, in: noteKey)] = detail
        Task { await QuoteDetail.save(detail, for: quote, replacing: old, in: noteKey) }
    }

    // MARK: - Compose

    private var composeBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("My Review").heading()

            StarPicker(rating: $rating)

            ReviewEditor(bookID: goodreadsID, text: $reviewText, posted: $myReview)

            HStack {
                if let postError {
                    Text(postError).appFont(size: 11).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if isPosting {
                    ProgressView().controlSize(.small)
                } else {
                    Button(myReview.isEmpty ? String(localized: "Post") : String(localized: "Update Review")) { Task { await post() } }
                        .disabled(goodreadsID == nil || (rating == savedRating && ReviewEditor.note(reviewText, posted: myReview).isEmpty))
                }
            }
        }
    }

    private func post() async {
        guard let goodreadsID else { return }
        isPosting = true
        defer { isPosting = false }

        await model.finish(bookID: goodreadsID, title: book.title, rating: rating > 0 ? rating : nil,
                           dateRead: ShelfEntry.finishDate(of: goodreadsID, read: ShelfCache.read(.read)?.entries ?? []),
                           note: ReviewEditor.note(reviewText, posted: myReview))
        // The shelves show it already; what you wrote stays in the box, as a
        // draft, until Goodreads has it.
        await model.sendOutbox()
        postError = model.status.flatMap { $0.isError ? $0.text : nil }
        guard postError == nil, !Outbox.shared.queue.contains(where: { $0.change.bookID == goodreadsID }) else { return }
        savedRating = rating
        myReview = await MyReviews.all()[goodreadsID] ?? ""
        reviewText = myReview
        await loadReviews(bookID: goodreadsID)
    }

    // MARK: - Reviews

    private var reviewsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Goodreads Reviews").heading()
                if isLoadingReviews {
                    ProgressView().controlSize(.small)
                }
            }

            if let reviewsError {
                Text(reviewsError)
                    .appFont(size: 12)
                    .foregroundStyle(.secondary)
            } else if reviews.isEmpty && !isLoadingReviews {
                Text("No reviews to show yet.")
                    .appFont(size: 12)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(reviews) { review in
                        ReviewRow(review: review)
                    }
                }
            }
        }
    }

    // MARK: - Loading

    private func resolveAndLoad() async {
        do {
            let id = try await GoodreadsLookup.bookID(for: book)
            goodreadsID = id
            await loadReviews(bookID: id)
        } catch {
            resolveError = String(localized: "Couldn't find this book on Goodreads.")
        }
        await fillFromGoogle()
    }

    /// With a Google Books key, Google's title, synopsis and edition details
    /// come first; without one, it only fills what Goodreads didn't give.
    private var hasGoogleKey: Bool {
        !Preferences.shared.googleBooksAPIKey.trimmingCharacters(in: .whitespaces).isEmpty
    }
    private var preferGoogle: Bool { hasGoogleKey && google != nil }
    private var shownBook: Book { preferGoogle ? book.preferring(google) : book.filled(from: google) }

    /// Whatever Goodreads didn't give — synopsis first of all — from Google Books.
    private func fillFromGoogle() async {
        if hasGoogleKey {
            google = await GoogleBooksClient.details(isbn: about?.isbn13 ?? about?.isbn ?? book.isbn,
                                                     title: book.title, author: authorName)
            return
        }
        let missing = (about?.synopsis == nil && (book.description ?? "").isEmpty)
            || (about?.publisher == nil && book.publisher == nil)
            || (pageCount == nil && book.pageCount == nil)
            || genres.isEmpty
        guard missing else { return }
        google = await GoogleBooksClient.details(isbn: about?.isbn13 ?? about?.isbn ?? book.isbn,
                                                 title: book.title, author: authorName)
    }

    private func loadReviews(bookID: String) async {
        isLoadingReviews = true
        defer { isLoadingReviews = false }

        do {
            // A book seen before opens with its reviews already there.
            try await DataCache.load("book-page", bookID, ttl: DataCache.TTL.bookPage) {
                try await GoodreadsBookPage.fetch(bookID: bookID)
            } show: { detail, _ in
                apply(detail)
            }
            // Pages saved before the app read synopses and publishers get
            // fetched again once, so those show up straight away.
            if about == nil {
                try await DataCache.load("book-page", bookID, ttl: DataCache.TTL.bookPage, force: true) {
                    try await GoodreadsBookPage.fetch(bookID: bookID)
                } show: { detail, _ in
                    apply(detail)
                }
            }
        } catch {
            reviewsError = String(localized: "Couldn't load reviews: \(error.localizedDescription)")
        }
    }

    private func apply(_ detail: GoodreadsBookPage.Detail) {
        reviews = GoodreadsBookPage.inOrder(detail.reviews, language: Bundle.main.preferredLocalizations.first ?? "en")
        pageLanguage = detail.language
        authorURL = detail.authorURL ?? detail.about?.authorURL
        series = detail.series
        about = detail.about
        genres = detail.genres ?? []
        pageCount = detail.pageCount
        reviewsError = nil
    }
}

private struct ReviewRow: View {
    let review: GoodreadsBookPage.Review
    @State private var expanded = false

    private func openReviewer() {
        guard let url = review.reviewerURL else { return }
        if review.reviewerIsAuthor == true {
            LibraryModel.shared.showAuthorPage(url)
        } else {
            Task { await LibraryModel.shared.openFriendProfile(url) }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: openReviewer) { avatar }
                .buttonStyle(.plain)
                .disabled(review.reviewerURL == nil)
                .accessibilityLabel(Text("\(review.reviewerName)’s profile"))
            content
        }
    }

    private var avatar: some View {
            Avatar(url: review.reviewerAvatarURL, name: review.reviewerName, size: 32)
    }

    @ViewBuilder
    private var content: some View {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if review.reviewerURL != nil {
                        Button(review.reviewerName, action: openReviewer)
                            .appFont(size: 12, weight: .medium)
                            .textLink()
                            .help("See \(review.reviewerName)’s profile")
                    } else {
                        Text(review.reviewerName)
                            .appFont(size: 12, weight: .medium)
                    }
                    if review.reviewerIsAuthor == true {
                        Text("Author").appFont(size: 11).foregroundStyle(Color.rubric)
                    }
                    if let rating = review.rating {
                        Stars(rating: rating).foregroundStyle(.secondary)
                    }
                }
                Text(review.text)
                    .appFont(size: 12)
                    .foregroundStyle(.secondary)
                    .lineLimit(expanded ? nil : 6)
                    .textSelection(.enabled)
                HStack(spacing: 10) {
                    if review.text.count > 350 {
                        Button(expanded ? String(localized: "Show Less") : String(localized: "Show More")) { expanded.toggle() }
                            .textLink()
                            .appFont(size: 10)
                    }
                    if let likes = review.likeCount, likes > 0 {
                        Text("\(likes) likes")
                            .appFont(size: 10)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
    }
}
