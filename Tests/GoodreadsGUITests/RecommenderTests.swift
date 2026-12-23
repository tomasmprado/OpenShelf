import XCTest
@testable import GoodreadsGUI

final class RecommenderTests: XCTestCase {
    private func read(_ id: String, _ title: String, _ author: String, _ rating: Int, _ date: String = "Oct 1, 2026") -> ShelfEntry {
        var entry = ShelfEntry(id: id, bookID: id, reviewID: nil, title: title, author: author, coverURLString: nil)
        entry.rating = rating
        entry.dateRead = date
        return entry
    }

    private func book(_ title: String, _ author: String) -> Book {
        Book(id: title, title: title, author: author, coverURL: nil, rating: nil)
    }

    func testTasteWeighsRatingsAgainstYourAverageAndRecency() {
        let shelf = [read("1", "Dune", "Frank Herbert", 5), read("2", "Emma", "Jane Austen", 2),
                     read("3", "Old", "Old Author", 5, "Jan 1, 2005")]
        let extras = ["1": BookExtras(pages: nil, genres: ["Science Fiction"]), "2": BookExtras(pages: nil, genres: ["Romance"])]
        let profile = TasteProfile.build(read: shelf, extras: extras, now: Suggestions.parseDate("Nov 1, 2026")!)
        XCTAssertGreaterThan(profile.authorAffinity("Frank Herbert"), 0)
        XCTAssertLessThan(profile.authorAffinity("Jane Austen"), 0, "below your average counts against")
        XCTAssertGreaterThan(profile.authorAffinity("Frank Herbert"), profile.authorAffinity("Old Author"), "recent counts more")
        XCTAssertEqual(profile.topGenres.first, "science fiction")
        XCTAssertEqual(profile.seeds.first?.entry.title, "Dune")
    }

    func testSwipesAndAbandonedBooksTeachIt() {
        let shelf = [read("1", "Dune", "Frank Herbert", 4)]
        let passed = SwipeDecision(key: "x", title: "X", author: "Frank Herbert", genres: [], verdict: .pass, date: Date())
        let base = TasteProfile.build(read: shelf, extras: [:])
        let after = TasteProfile.build(read: shelf, extras: [:], swipes: [passed, passed])
        XCTAssertLessThan(after.authorAffinity("Frank Herbert"), base.authorAffinity("Frank Herbert"))
    }

    func testBooksPointedToByManyFavouritesRankFirst() {
        let profile = TasteProfile()
        let a = Candidate(book: book("Hyperion", "Dan Simmons"), sources: [.similar(seed: "Dune", weight: 1)], communityRating: 4.2)
        let a2 = Candidate(book: book("Hyperion (Hyperion Cantos, #1)", "Dan Simmons"), sources: [.similar(seed: "Foundation", weight: 1)])
        let b = Candidate(book: book("Solaris", "Stanisław Lem"), sources: [.similar(seed: "Dune", weight: 1)], communityRating: 4.0)
        let ranked = Recommender.rank([b, a, a2], profile: profile, known: KnownBooks())
        XCTAssertEqual(ranked.map(\.book.title).first, "Hyperion")
        XCTAssertEqual(ranked.count, 2, "two editions of one book are one suggestion")
        XCTAssertTrue(ranked[0].reason.contains("Dune") || ranked[0].reason.contains("Foundation"))
    }

    func testShelvedAndSwipedAreLeftOutAndAuthorsAreCapped() {
        let profile = TasteProfile()
        let many = (1...4).map { Candidate(book: book("Book \($0)", "Same Author"), sources: [.author("Same Author")]) }
        let shelved = Candidate(book: book("Dune", "Frank Herbert"), sources: [.series("Dune")])
        var known = KnownBooks()
        known.insert("Dune", by: "Frank Herbert")
        let ranked = Recommender.rank(many + [shelved], profile: profile, known: known)
        XCTAssertEqual(ranked.count, 2)
        XCTAssertFalse(ranked.contains { $0.book.title == "Dune" })
    }

    func testRatingsAndTasteMoveTheScore() {
        var profile = TasteProfile()
        profile.genres = ["fantasy": 3, "horror": -2]
        let loved = Candidate(book: book("A", "X"), sources: [.genre("fantasy")], genres: ["Fantasy"], communityRating: 4.4)
        let disliked = Candidate(book: book("B", "Y"), sources: [.genre("fantasy")], genres: ["Horror"], communityRating: 4.4)
        let ranked = Recommender.rank([disliked, loved], profile: profile, known: KnownBooks())
        XCTAssertEqual(ranked.map(\.book.title), ["A", "B"])
    }

    func testAFewVotesCountLessThanMany() {
        let obscure = Candidate(book: book("Obscure", "X"), sources: [.genre("x")], communityRating: 4.8, ratingsCount: 80)
        let loved = Candidate(book: book("Loved", "Y"), sources: [.genre("x")], communityRating: 4.4, ratingsCount: 200_000)
        XCTAssertEqual(Recommender.rank([obscure, loved], profile: TasteProfile(), known: KnownBooks()).first?.book.title, "Loved")
    }
}

final class KnownBooksTests: XCTestCase {
    private func knows(_ title: String, _ author: String, _ other: String, _ otherAuthor: String) -> Bool {
        var known = KnownBooks()
        known.insert(title, by: author)
        return known.contains(other, by: otherAuthor)
    }

    func testOtherEditionsAreTheSameBook() {
        XCTAssertTrue(knows("Ensaio sobre a cegueira", "José Saramago", "Ensaio sobre a cegueira (Edição de 30 anos)", "José Saramago"))
        XCTAssertTrue(knows("De Quanta Terra Precisa um Homem? E Outras Histórias", "Leo Tolstoy", "De Quanta Terra Precisa o Homem", "Lev Tolstói"))
        XCTAssertTrue(knows("Dune", "Frank Herbert", "Dune (Dune, #1)", "Frank Herbert"))
    }

    func testOtherBooksAreNot() {
        XCTAssertFalse(knows("O Vício dos Livros", "Afonso Cruz", "O Vício dos Livros II", "Afonso Cruz"))
        XCTAssertFalse(knows("Contos", "Miguel Torga", "Contos da Montanha", "Miguel Torga"))
        XCTAssertFalse(knows("A Montanha", "José Luís Peixoto", "A Montanha Mágica", "Thomas Mann"))
        XCTAssertFalse(knows("Memorial do Convento", "José Saramago", "A Viagem do Elefante", "José Saramago"))
    }

    func testOnlyBooksYouReadAreOnesYouLoved() {
        let wanted = Candidate(book: Book(id: "1", title: "Aparição", author: "Vergílio Ferreira", coverURL: nil, rating: nil),
                               sources: [.wanted(seed: "Memorial do Convento")])
        XCTAssertEqual(Recommender.reason(for: wanted, seeds: []), "Because you want to read Memorial do Convento")
        let guide = Candidate(book: Book(id: "2", title: "Memorial do Convento: Análise da Obra", author: "C", coverURL: nil, rating: nil),
                              sources: [.similar(seed: "X", weight: 2)])
        let many = "abcdefghi".map { Candidate(book: Book(id: "b\($0)", title: "Livro \($0)\($0)\($0)", author: "Ana \($0)\($0)\($0)", coverURL: nil, rating: nil),
                                           sources: [.similar(seed: "X", weight: 1)]) }
        let ranked = Recommender.rank([guide, wanted] + many, profile: TasteProfile(), known: KnownBooks())
        XCTAssertFalse(ranked.contains { $0.id == Candidate.key(guide.book.title) })
        XCTAssertEqual(ranked.count, 6, "five at most from one favourite, and the one you want")
    }

    func testEditionsFromYourSideOfTheAtlanticComeFirst() {
        func edition(_ id: String, _ isbn: String?) -> Editions.Found { .init(bookID: id, title: "O Grande Gatsby", coverURL: nil, isbn: isbn) }
        let editions = [edition("br", "9788563560292"), edition("none", nil), edition("pt", "9789726115991")]
        XCTAssertEqual(Editions.best(editions, region: "PT")?.bookID, "pt")
        XCTAssertEqual(Editions.best(editions, region: "BR")?.bookID, "br")
        XCTAssertEqual(Editions.best(editions, region: "FR")?.bookID, "br")
        XCTAssertEqual(Editions.best([editions[1]], region: "PT")?.bookID, "none")
        XCTAssertNil(Editions.best([], region: "PT"))
    }

    func testReviewsInYourLanguageComeFirst() {
        func review(_ id: String, _ text: String) -> GoodreadsBookPage.Review {
            .init(id: id, reviewerName: "", reviewerAvatarURL: nil, rating: nil, text: text, likeCount: nil)
        }
        let reviews = [review("en", "This is one of the best books I have read in a very long time."),
                       review("pt", "Este é um dos melhores livros que li nos últimos anos, uma maravilha."),
                       review("en2", "I could not put it down, and neither will you, I promise.")]
        XCTAssertEqual(GoodreadsBookPage.inOrder(reviews, language: "pt-PT").map(\.id), ["pt", "en", "en2"])
        XCTAssertEqual(GoodreadsBookPage.inOrder(reviews, language: "en").map(\.id), ["en", "en2", "pt"])
    }
}

final class ReadingLanguagesTests: XCTestCase {
    func testLanguagesYouReadIn() {
        let codes = ReadingLanguages.codes(of: Array(repeating: "portuguese", count: 21) + ["english", "english", "russian", "spanish; castilian"])
        XCTAssertEqual(codes, ["pt", "en"])
    }

    func testBooksInOtherLanguagesAreLeftOut() {
        let allowed: Set<String> = ["pt", "en"]
        XCTAssertFalse(ReadingLanguages.fits(title: "Унесенные ветром. Том 1", blurb: nil, allowed: allowed))
        XCTAssertFalse(ReadingLanguages.fits(title: "La Guerre et la Paix", blurb:
            "Le roman retrace l'histoire de plusieurs familles aristocratiques russes pendant les guerres napoléoniennes, entre la paix et la guerre.", allowed: allowed))
        XCTAssertTrue(ReadingLanguages.fits(title: "O Filho de Mil Homens", blurb:
            "Um pescador solitário decide que quer ter um filho e começa a construir uma família com pessoas que encontra pelo caminho.", allowed: allowed))
        XCTAssertTrue(ReadingLanguages.fits(title: "Sótão", blurb: nil, allowed: allowed), "unknown counts as yes")
    }
}
