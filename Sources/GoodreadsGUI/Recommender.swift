import Foundation
import NaturalLanguage

/// What you like, worked out from your Read shelf: authors and genres,
/// weighed by how you rated them against your own average and by how
/// recently you read them, minus what you gave up on or swiped away.
struct TasteProfile: Equatable, Sendable {
    var authors: [String: Double] = [:]
    var genres: [String: Double] = [:]
    /// Your favourites, best first, to find books like them.
    var seeds: [(entry: ShelfEntry, weight: Double)] = []

    static func == (a: TasteProfile, b: TasteProfile) -> Bool {
        a.authors == b.authors && a.genres == b.genres && a.seeds.map(\.entry.bookID) == b.seeds.map(\.entry.bookID)
    }

    static func authorKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 }.joined(separator: " ")
    }

    static func build(read: [ShelfEntry], extras: [String: BookExtras], abandoned: [AbandonedBook] = [],
                      swipes: [SwipeDecision] = [], now: Date = Date()) -> TasteProfile {
        var profile = TasteProfile()
        let rated = read.compactMap { ($0.rating ?? 0) > 0 ? Double($0.rating!) : nil }
        let mean = rated.isEmpty ? 3.5 : rated.reduce(0, +) / Double(rated.count)

        var seeds: [(ShelfEntry, Double)] = []
        for entry in read {
            // Above your own average is liking it; an unrated read is a mild yes.
            var weight = (entry.rating ?? 0) > 0 ? (Double(entry.rating!) - mean + 0.5) : 0.3
            if let date = Suggestions.parseDate(entry.dateRead ?? "") {
                let years = max(0, now.timeIntervalSince(date) / (365 * 86400))
                weight *= pow(0.5, years / 3)            // halves every three years
            } else {
                weight *= 0.6
            }
            profile.add(author: entry.author, genres: extras[entry.bookID]?.genres ?? [], weight: weight)
            if (entry.rating ?? 0) >= 4 { seeds.append((entry, weight)) }
        }
        for book in abandoned {
            profile.add(author: book.author, genres: extras[book.bookID]?.genres ?? [], weight: -1)
        }
        for swipe in swipes {
            switch swipe.verdict {
            case .want: profile.add(author: swipe.author, genres: swipe.genres, weight: 0.5)
            case .pass: profile.add(author: swipe.author, genres: swipe.genres, weight: -0.35)
            case .read: profile.add(author: swipe.author, genres: swipe.genres, weight: 0.2)
            }
        }
        // Several favourites by one author shouldn't crowd out the rest.
        var perAuthor: [String: Int] = [:]
        profile.seeds = seeds.sorted { $0.1 > $1.1 }.filter { seed in
            let key = authorKey(seed.0.author)
            perAuthor[key, default: 0] += 1
            return perAuthor[key]! <= 2
        }.map { (entry: $0.0, weight: $0.1) }
        return profile
    }

    private mutating func add(author: String, genres: [String], weight: Double) {
        if !author.isEmpty { authors[Self.authorKey(author), default: 0] += weight }
        for genre in genres.filter({ !ReadingStats.ignoredGenres.contains($0) }).prefix(3) {
            self.genres[genre.lowercased(), default: 0] += weight
        }
    }

    func authorAffinity(_ name: String) -> Double { authors[Self.authorKey(name)] ?? 0 }

    /// −1…1: how much the genres sound like yours.
    func genreMatch(_ list: [String]) -> Double? {
        let known = list.prefix(4).map { $0.lowercased() }
        guard !known.isEmpty, let top = genres.values.map(abs).max(), top > 0 else { return nil }
        let total = known.reduce(0) { $0 + (genres[$1] ?? 0) / top }
        return max(-1, min(1, total / Double(known.count)))
    }

    /// Your favourite genres, most loved first.
    var topGenres: [String] {
        genres.filter { $0.value > 0 }.sorted { $0.value > $1.value }.map(\.key)
    }
}

/// A swipe in Discover, remembered so the deck and suggestions learn from it.
struct SwipeDecision: Codable, Sendable, Equatable {
    enum Verdict: String, Codable, Sendable { case want, pass, read }
    let key: String
    let title: String
    let author: String
    var genres: [String] = []
    let verdict: Verdict
    let date: Date
    /// The Goodreads book and work, when known — books you liked lead to more like them.
    var bookID: String? = nil
    var workID: String? = nil
}

enum SwipeHistory {
    private static let namespace = "swipes"
    private static let key = "all"

    static func all() async -> [SwipeDecision] {
        await DataCache.shared.read([SwipeDecision].self, namespace, key, ttl: .infinity)?.value ?? []
    }

    static func add(_ decision: SwipeDecision) async {
        await DataCache.shared.modify([SwipeDecision].self, namespace, key, default: []) { all in
            all.removeAll { $0.key == decision.key }
            all.append(decision)
        }
    }

    static func remove(_ key: String) async {
        await DataCache.shared.modify([SwipeDecision].self, namespace, key, default: []) { all in
            all.removeAll { $0.key == key }
        }
    }
}

/// One possible suggestion and everything that points to it.
struct Candidate: Sendable {
    enum Source: Sendable, Equatable {
        case similar(seed: String, weight: Double)
        /// Like a book you've only said you want to read.
        case wanted(seed: String)
        case friend(reason: String, weight: Double)
        case author(String)
        case series(String)
        case newRelease(String)
        case genre(String)
        /// A writer who shaped authors you've read (from Wikidata).
        case influence(String, shaped: [String])

        /// The kind alone, as Discover's feed learns it.
        var kind: String {
            switch self {
            case .similar: "similar"
            case .wanted: "wanted"
            case .friend: "friend"
            case .author: "author"
            case .series: "series"
            case .newRelease: "new"
            case .genre: "genre"
            case .influence: "influence"
            }
        }
    }

    var book: Book
    var sources: [Source] = []
    var genres: [String] = []
    var communityRating: Double?
    var ratingsCount: Int?
    var workID: String?

    static func key(_ title: String) -> String {
        Suggestions.normalizedTitle(SeriesTracker.bareTitle(title))
    }
}

/// A suggestion with its score and the reason shown for it.
struct Recommendation: Codable, Sendable, Identifiable, Equatable {
    let book: Book
    let score: Double
    let reason: String
    var genres: [String] = []
    var communityRating: Double?
    var ratingsCount: Int?
    var workID: String?
    /// Where it came from ("similar", "friend", "series"…), for Discover's feed.
    var sources: [String]? = nil
    var id: String { Candidate.key(book.title) }

    func rescored(by delta: Double) -> Recommendation {
        Recommendation(book: book, score: score + delta, reason: reason, genres: genres, communityRating: communityRating,
                       ratingsCount: ratingsCount, workID: workID, sources: sources)
    }
}

/// Which languages you read in, and a guess at a book's from its description.
enum ReadingLanguages {
    /// Two-letter codes, from the edition languages on your saved book
    /// pages: any with two or more books, or a tenth of them.
    static func codes(of languages: [String]) -> Set<String> {
        var counts: [String: Int] = [:]
        for name in languages {
            let first = name.lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if let code = code(for: first) { counts[code, default: 0] += 1 }
        }
        let total = counts.values.reduce(0, +)
        return Set(counts.filter { $0.value >= 2 || Double($0.value) >= Double(total) * 0.1 }.keys)
    }

    static func code(for name: String) -> String? {
        if name.count == 2 { return name }
        let names = ["english": "en", "portuguese": "pt", "spanish": "es", "french": "fr", "german": "de",
                     "italian": "it", "russian": "ru", "dutch": "nl", "catalan": "ca", "galician": "gl",
                     "polish": "pl", "turkish": "tr", "romanian": "ro", "greek": "el", "japanese": "ja",
                     "chinese": "zh", "arabic": "ar", "persian": "fa", "swedish": "sv", "czech": "cs"]
        return names[name]
    }

    /// The language a text is in, when it's clear enough to say.
    static func guess(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence > 0.55 else { return nil }
        return String(language.rawValue.prefix(2))
    }

    /// Whether a book written as `title` (and described by `blurb`) is in
    /// one of `allowed`. Unknown counts as yes; only a clear guess rules out.
    static func fits(title: String, author: String = "", blurb: String?, allowed: Set<String>) -> Bool {
        guard !allowed.isEmpty else { return true }
        if let blurb, blurb.count >= 60, let language = guess(blurb) { return allowed.contains(language) }
        // A title in another alphabet says enough on its own.
        let letters = title.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        let latin = letters.filter { $0.value < 0x0250 }
        if !letters.isEmpty, latin.count * 2 < letters.count, let language = guess(title) {
            return allowed.contains(language)
        }
        // A short Latin title (with its author's name as written) only counts
        // when the guess is sure of itself.
        let recognizer = NLLanguageRecognizer()
        recognizer.processString([title, author].joined(separator: " "))
        if let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence > 0.85 {
            return allowed.contains(String(language.rawValue.prefix(2)))
        }
        return true
    }
}

/// Books you know already, on a shelf or decided in Discover, recognised in
/// other editions too: "Ensaio sobre a cegueira (Edição de 30 anos)".
struct KnownBooks: Sendable {
    private var titles: Set<String> = []
    private var byAuthor: [String: [(words: Set<String>, volume: Int)]] = [:]

    mutating func insert(_ title: String, by author: String) {
        titles.insert(Candidate.key(title))
        byAuthor[Self.surname(author), default: []].append(Self.work(title))
    }

    func contains(_ title: String, by author: String) -> Bool {
        if titles.contains(Candidate.key(title)) { return true }
        let work = Self.work(title)
        guard !work.words.isEmpty, !author.isEmpty else { return false }
        return (byAuthor[Self.surname(author)] ?? []).contains { known in
            let (short, long) = known.words.count < work.words.count ? (known.words, work.words) : (work.words, known.words)
            // One word in common says little: "Contos" isn't "Contos da Montanha".
            return known.volume == work.volume && (short == long || short.count > 1) && !short.isEmpty && short.isSubset(of: long)
        }
    }

    /// The start is enough: "Tolstoy" and "Tolstói".
    private static func surname(_ author: String) -> String {
        TasteProfile.authorKey(author).split(separator: " ").last.map { String($0.prefix(5)) } ?? ""
    }

    private static func work(_ title: String) -> (words: Set<String>, volume: Int) {
        let (base, volume) = Volumes.split(title) ?? (title, 1)
        let words = base.replacingOccurrences(of: #"[(\[][^)\]]*[)\]]"#, with: " ", options: .regularExpression)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { ($0.count > 2 || Int($0) != nil) && !["the", "and", "uma", "dos", "das"].contains($0) }
        return (Set(words), volume)
    }
}

enum Recommender {
    /// Books about a book, which aren't one to suggest.
    static let studyGuides = ["sparknotes", "study guide", "cliffsnotes", "summary", "novel ideas", "analysis", "resumo",
                              "analise da obra", "guia de leitura"]

    /// Scores every candidate against your taste: what points to it (and how
    /// many things do), how its genres and author sit with you, and how well
    /// readers rate it — then picks a varied list, two books per author at most.
    static func rank(_ candidates: [Candidate], profile: TasteProfile, known: KnownBooks,
                     excludedWorks: Set<String> = [], limit: Int = 60) -> [Recommendation] {
        var merged: [String: Candidate] = [:]
        for candidate in candidates {
            let key = Candidate.key(candidate.book.title)
            let title = candidate.book.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            guard !key.isEmpty, !known.contains(candidate.book.title, by: candidate.book.author),
                  !studyGuides.contains(where: title.contains) else { continue }
            if let work = candidate.workID, excludedWorks.contains(work) { continue }
            if var existing = merged[key] {
                existing.sources += candidate.sources
                if existing.genres.isEmpty { existing.genres = candidate.genres }
                existing.communityRating = existing.communityRating ?? candidate.communityRating
                existing.ratingsCount = existing.ratingsCount ?? candidate.ratingsCount
                existing.workID = existing.workID ?? candidate.workID
                if existing.book.coverURL == nil { existing.book = existing.book.filled(from: candidate.book) }
                if existing.book.goodreadsID == nil { existing.book.goodreadsID = candidate.book.goodreadsID }
                merged[key] = existing
            } else {
                merged[key] = candidate
            }
        }

        let scored = merged.values.map { candidate -> (item: Recommendation, seed: String?) in
            var score = 0.0
            var seeds: [String] = []
            var wanted: String?
            for source in candidate.sources {
                switch source {
                case .similar(let seed, let weight):
                    score += 1.0 * min(2, max(0.2, weight))
                    if !seeds.contains(seed) { seeds.append(seed) }
                case .wanted(let seed):
                    score += 0.1
                    wanted = wanted ?? seed
                case .friend(_, let weight): score += 0.9 * weight
                case .author: score += 0.5
                case .series: score += 1.6
                case .newRelease: score += 0.4
                case .genre: score += 0.25
                case .influence(_, let shaped): score += 0.35 + 0.2 * Double(min(3, shaped.count))
                }
            }
            // Measured on 143 of one reader’s swipes: the author says the most about a yes,
            // then being like a book they loved; being like one they only want, nothing.
            score += 1.2 * tanh(profile.authorAffinity(candidate.book.author))
            if let match = profile.genreMatch(candidate.genres) { score += 0.6 * match }
            // A rating from a few dozen readers says less than one from thousands.
            if let rating = candidate.communityRating {
                let votes = Double(candidate.ratingsCount ?? 1000)
                let steady = (votes * rating + 500 * 3.9) / (votes + 500)
                score += (steady - 3.9) * 1.2
            }
            if let count = candidate.ratingsCount, count > 0 { score += min(0.3, log10(Double(count)) / 20) }
            let onlyWanted = candidate.sources.allSatisfy { if case .wanted = $0 { true } else { false } }
            let why = onlyWanted && profile.authorAffinity(candidate.book.author) > 0.4
                ? String(localized: "More from \(candidate.book.author)") : reason(for: candidate, seeds: seeds)
            let item = Recommendation(book: candidate.book, score: score, reason: why,
                                      genres: candidate.genres, communityRating: candidate.communityRating,
                                      ratingsCount: candidate.ratingsCount, workID: candidate.workID,
                                      sources: Array(Set(candidate.sources.map(\.kind))).sorted())
            return (item, seeds.first ?? wanted)
        }

        var perAuthor: [String: Int] = [:], perSeed: [String: Int] = [:]
        var picked = KnownBooks()
        var list: [Recommendation] = []
        for (item, seed) in scored.sorted(by: { $0.item.score > $1.item.score }) where list.count < limit {
            let author = TasteProfile.authorKey(item.book.author)
            // One book you liked shouldn't fill the list, nor two editions of the same one.
            guard perAuthor[author, default: 0] < 2, seed.map({ perSeed[$0, default: 0] < 5 }) ?? true,
                  !picked.contains(item.book.title, by: item.book.author) else { continue }
            perAuthor[author, default: 0] += 1
            if let seed { perSeed[seed, default: 0] += 1 }
            picked.insert(item.book.title, by: item.book.author)
            list.append(item)
        }
        return list
    }

    /// The strongest thing pointing to the book, in words.
    static func reason(for candidate: Candidate, seeds: [String]) -> String {
        if case .series(let title)? = candidate.sources.first(where: { if case .series = $0 { return true }; return false }) {
            return String(localized: "Next in \(title)")
        }
        if seeds.count > 1 {
            return String(localized: "Readers of \(seeds[0]) and \(seeds.count - 1) more of your favourites loved it")
        }
        if let seed = seeds.first {
            return String(localized: "Because you loved \(seed)")
        }
        for source in candidate.sources {
            switch source {
            case .friend(let reason, _): return reason
            case .wanted(let seed): return String(localized: "Because you want to read \(seed)")
            case .newRelease(let author): return String(localized: "New from \(author)")
            case .author(let author): return String(localized: "More from \(author)")
            case .genre(let genre): return String(localized: "Well loved in \(GenreNames.display(genre))")
            case .influence(_, let shaped):
                return shaped.count > 1
                    ? String(localized: "An influence on \(shaped[0]) and \(shaped.count - 1) more of your authors")
                    : String(localized: "An influence on \(shaped.first ?? "")")
            default: continue
            }
        }
        return String(localized: "Picked for you")
    }
}

// MARK: - Gathering candidates

extension LibraryModel {
    /// Builds "Picked for You" and the Discover deck: books like your
    /// favourites (Goodreads' "Readers also enjoyed"), friends' favourites,
    /// more by authors you love, next in your series, new releases, writers
    /// who shaped your authors and well-rated books in your genres — scored
    /// against your taste.
    func buildRecommendations(force: Bool = false) async {
        if recommendations.isEmpty,
           let saved = await DataCache.shared.read([Recommendation].self, "picks", "v2", ttl: 12 * 3600) {
            recommendations = saved.value
            if !saved.isStale && !force { return }
        } else if !force, !recommendations.isEmpty {
            return
        }
        guard !isBuildingRecommendations, let read = ShelfCache.read(.read)?.entries, !read.isEmpty else { return }
        isBuildingRecommendations = true
        defer { isBuildingRecommendations = false }

        let extras = await BookExtras.all()
        let swipes = await SwipeHistory.all()
        let abandoned = Array(await AbandonedBooks.all().values)
        let profile = TasteProfile.build(read: read, extras: extras, abandoned: abandoned, swipes: swipes)
        let prefs = Preferences.shared

        // Anything on a shelf, by title, by its original title and by its work.
        var known = KnownBooks()
        for book in abandoned { known.insert(book.title, by: book.author) }
        for book in owned.values where unwanted.contains(book.bookID) { known.insert(book.title, by: book.author) }
        var excludedWorks = Set<String>()
        for swipe in swipes {
            known.insert(swipe.title, by: swipe.author)
            if let work = swipe.workID { excludedWorks.insert(work) }
        }
        var languages: [String] = []
        for shelf in shelves {
            for entry in ShelfCache.read(shelf)?.entries ?? [] {
                known.insert(entry.title, by: entry.author)
                guard let page = await DataCache.shared.read(GoodreadsBookPage.Detail.self, "book-page", entry.bookID, ttl: .infinity)?.value
                else { continue }
                if let work = page.workID { excludedWorks.insert(work) }
                if let original = page.about?.originalTitle { known.insert(original, by: entry.author) }
                if shelf.name == Shelf.read.name, let language = page.language { languages.append(language) }
            }
        }
        let allowed: Set<String> = prefs.bookLanguage == .any
            ? ReadingLanguages.codes(of: languages)
            : Set(prefs.bookLanguage.codes.filter { $0.count == 2 })
        let appLanguage = String(Bundle.main.preferredLocalizations.first?.prefix(2) ?? "en")
        let ownLanguage = allowed.contains(appLanguage) ? appLanguage : allowed.sorted().first
        /// Works like your favourites whose edition in your language isn't known yet, by how much points to them.
        var lacking: [String: Double] = [:]
        /// A Google Books result in a language you read (its own field, else its title).
        func fitsLanguage(_ book: Book) -> Bool {
            if book.title.range(of: #"\((\w+ )?edition\)"#, options: [.regularExpression, .caseInsensitive]) != nil,
               let named = book.title.range(of: #"\((\w+) edition\)"#, options: [.regularExpression, .caseInsensitive]),
               let code = ReadingLanguages.code(for: book.title[named].dropFirst().split(separator: " ").first.map { $0.lowercased() } ?? ""),
               !allowed.isEmpty, !allowed.contains(code) { return false }
            if let language = book.language, !language.isEmpty, !allowed.isEmpty {
                return allowed.contains(String(language.prefix(2)).lowercased())
            }
            return prefs.includeUnknownLanguage && ReadingLanguages.fits(title: book.title, blurb: book.description, allowed: allowed)
        }
        var candidates: [Candidate] = []
        // What your gestures in Discover taught also moves the list.
        let learner = FeedLearner.shared
        await learner.load()
        func publish() {
            recommendations = Recommender.rank(candidates, profile: profile, known: known, excludedWorks: excludedWorks)
                .map { $0.rescored(by: learner.boost($0)) }
                .sorted { $0.score > $1.score }
        }

        // 1. Books readers of your favourites also enjoyed.
        recommendationNote = String(localized: "Looking at books like your favourites…")
        // Books you said yes to in Discover lead to more like them.
        let wanted = ShelfCache.read(.wantToRead)?.entries ?? []
        let liked: [(bookID: String, work: String?, title: String, weight: Double?)] = swipes.filter { $0.verdict == .want }.suffix(12).reversed().compactMap { swipe in
            let id = swipe.bookID ?? wanted.first { Candidate.key($0.title) == swipe.key }?.bookID
            return id.map { ($0, swipe.workID, swipe.title, nil) }
        }
        let seeds = profile.seeds.prefix(force ? 24 : 16).map { (bookID: $0.entry.bookID, work: String?.none, title: $0.entry.title, weight: Double?.some($0.weight)) } + liked
        // Goodreads turns away a quick run of book pages, so only a few new
        // ones are asked for each time; the rest come on later runs.
        var pagesLeft = 4
        for seed in seeds where !Task.isCancelled {
            let saved = await DataCache.shared.read([GoodreadsSimilar.Item].self, "similar-books", seed.bookID, ttl: .infinity) != nil
            var work = seed.work
            if work == nil { work = await GoodreadsSimilar.workID(for: seed.bookID, fetch: false) }
            guard saved || work != nil || pagesLeft > 0 else { continue }
            if !saved && work == nil {
                pagesLeft -= 1
                try? await Task.sleep(for: .seconds(2))
            }
            let similar = await GoodreadsSimilar.similar(to: seed.bookID, work: work).filter {
                // An edition hardly anyone has read, with no description, is usually a stray translation.
                !(($0.blurb ?? "").isEmpty && ($0.ratingsCount ?? 0) < 100)
            }
            // Telling languages apart is slow enough to be felt on the main thread.
            let fitting = await Task.detached {
                Set(similar.filter { ReadingLanguages.fits(title: $0.title, author: $0.author, blurb: $0.blurb, allowed: allowed) }.map(\.bookID))
            }.value
            for item in similar {
                var book = item.asBook
                if !fitting.contains(item.bookID) {
                    // Only for books you've read: that's what says you'd like it.
                    guard let weight = seed.weight, let work = item.workID, let ownLanguage, !excludedWorks.contains(work),
                          !known.contains(item.title, by: item.author) else { continue }
                    guard let answer = await Editions.saved(work: work, language: ownLanguage) else {
                        lacking[work, default: 0] += min(2, max(0.2, weight))
                        continue
                    }
                    guard let own = answer.value else { continue }
                    book = Book(id: own.bookID, title: own.title, author: item.author, coverURL: own.coverURL ?? item.coverURL,
                                rating: book.rating, isbn: own.isbn, goodreadsID: own.bookID)
                }
                var candidate = Candidate(book: book, communityRating: item.rating, ratingsCount: item.ratingsCount)
                candidate.workID = item.workID
                let title = SeriesTracker.bareTitle(seed.title)
                candidate.sources = [seed.weight.map { .similar(seed: title, weight: $0) } ?? .wanted(seed: title)]
                candidate.genres = extras[book.goodreadsID ?? item.bookID]?.genres ?? []
                candidates.append(candidate)
            }
            // Each publish redraws the window: only while there's nothing to show.
            if recommendations.count < 5 { publish() }
        }

        worksToFind = lacking.sorted { $0.value > $1.value }.map(\.key)
        languageToFind = ownLanguage

        // 2. Friends with your taste.
        await loadLovedSuggestions()
        for suggestion in lovedSuggestions {
            candidates.append(Candidate(book: suggestion.book, sources: [.friend(reason: suggestion.reason, weight: 0.8)]))
        }

        // 3. Next in your series, and new books by your authors.
        for series in seriesProgress where !series.isComplete && !series.nextIsWanted {
            if let next = series.next { candidates.append(Candidate(book: next, sources: [.series(series.title)])) }
        }
        for release in newReleases {
            candidates.append(Candidate(book: release.book, sources: [.newRelease(release.book.author)],
                                        genres: release.book.genresFromCategories))
        }

        // 4. More by the authors you rate highest.
        recommendationNote = String(localized: "Looking at your favourite authors…")
        let topAuthors = read.map(\.author).filter { !$0.isEmpty }
        var seenAuthors = Set<String>()
        let favouriteAuthors = topAuthors.filter { seenAuthors.insert(TasteProfile.authorKey($0)).inserted }
            .sorted { profile.authorAffinity($0) > profile.authorAffinity($1) }
            .filter { profile.authorAffinity($0) > 0.4 }.prefix(8)
        for author in favouriteAuthors where !Task.isCancelled {
            for book in ((try? await GoogleBooksClient.searchByAuthor(author)) ?? []).prefix(8)
            where Suggestions.looksLikeSameAuthor(book.author, author) && fitsLanguage(book) {
                candidates.append(Candidate(book: book, sources: [.author(author)], genres: book.genresFromCategories,
                                            communityRating: book.rating.flatMap(Double.init)))
            }
        }

        // 5. Writers who shaped your authors (Wikidata) and you haven't read.
        let atlas = InfluenceAtlas.shared
        if atlas.discoveries.isEmpty { await atlas.load(lookUp: false) }
        for discovery in atlas.discoveries.prefix(4) where !Task.isCancelled {
            let name = discovery.person.name
            for book in ((try? await GoogleBooksClient.searchByAuthor(name)) ?? []).prefix(5)
            where Suggestions.looksLikeSameAuthor(book.author, name) && fitsLanguage(book) {
                candidates.append(Candidate(book: book, sources: [.influence(name, shaped: discovery.influencedYours)],
                                            genres: book.genresFromCategories,
                                            communityRating: book.rating.flatMap(Double.init)))
            }
        }

        // 6. Well-rated books in the genres you love most.
        // Goodreads counts places ("Portugal") as genres; they make poor searches.
        let places = Set(Locale.Region.isoRegions.compactMap { Locale(identifier: "en").localizedString(forRegionCode: $0.identifier)?.lowercased() })
        for genre in profile.topGenres.filter({ !places.contains($0) }).prefix(3) where !Task.isCancelled {
            for book in ((try? await GoogleBooksClient.search("subject:\"\(genre)\"", language: prefs.bookLanguage)) ?? []).prefix(10)
            where fitsLanguage(book) {
                candidates.append(Candidate(book: book, sources: [.genre(genre)], genres: [genre] + book.genresFromCategories,
                                            communityRating: book.rating.flatMap(Double.init)))
            }
        }

        publish()
        Diagnostics.shared.log("suggestions", "\(candidates.count) candidates from \(seeds.count) favourites → \(recommendations.count) picks; top: \(recommendations.prefix(3).map(\.book.title).joined(separator: ", "))",
                               ok: !recommendations.isEmpty)
        recommendationNote = recommendations.isEmpty ? String(localized: "Rate a few books you’ve read, and suggestions show up here.") : nil
        await DataCache.shared.write(recommendations, "picks", "v2")
        suggestions = recommendations.prefix(15).map { Suggestion(book: $0.book, reason: $0.reason) }
    }
}
