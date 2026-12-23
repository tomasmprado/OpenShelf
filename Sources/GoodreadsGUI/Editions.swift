import Foundation

/// A work's edition in a language you read. For anything translated, Goodreads'
/// "Readers also enjoyed" gives editions in other languages, which can't be
/// suggested as they are: "The Great Gatsby" for "O Grande Gatsby".
enum Editions {
    struct Found: Codable, Sendable, Equatable {
        let bookID: String
        let title: String
        let coverURL: URL?
        let isbn: String?
    }

    private static let namespace = "own-editions"

    /// Nil when it was never looked up; a hit holding nil when there's none.
    static func saved(work: String, language: String) async -> DataCache.Hit<Found?>? {
        await DataCache.shared.read(Found?.self, namespace, "\(work)-\(language)", ttl: .infinity)
    }

    /// Looks it up and saves the answer. False when Goodreads couldn't be asked.
    @MainActor static func find(work: String, language: String) async -> Bool {
        let session = WebSession.shared
        guard let code = Locale.LanguageCode(language).identifier(.alpha3),
              let name = Locale(identifier: "en").localizedString(forLanguageCode: language),
              (try? await session.ensureResident()) != nil,
              // Without holding the session: a slow answer here mustn't keep your own changes waiting.
              let raw = try? await session.evaluate(script, arguments: ["work": work, "language": code, "name": name],
                                                    label: "editions of \(work)"),
              let rows = try? JSONDecoder().decode([Row].self, from: Data(raw.utf8)) else { return false }
        let editions = rows.map { row in
            Found(bookID: row.bookId,
                  // "O Grande Gatsby (Paperback)"
                  title: row.title.replacingOccurrences(of: #"\s*\([^()]*\)\s*$"#, with: "", options: .regularExpression),
                  coverURL: row.cover.contains("nophoto") ? nil : URL(string: row.cover), isbn: row.isbn)
        }
        await DataCache.shared.write(best(editions, region: Locale.current.region?.identifier), namespace, "\(work)-\(language)")
        return true
    }

    /// The most read, which come first; Portuguese ones from your own side of the Atlantic if there are any.
    static func best(_ editions: [Found], region: String?) -> Found? {
        let prefixes = ["PT": ["978972", "978989"], "BR": ["97885", "97865"]][region ?? ""] ?? []
        return editions.first { edition in prefixes.contains { edition.isbn?.hasPrefix($0) == true } } ?? editions.first
    }

    private struct Row: Decodable { let bookId: String, title: String, cover: String, isbn: String? }

    private static let script = WebScripts.dom + """
    const doc = await getDoc('/work/editions/' + encodeURIComponent(work) + '?filter_by_language=' + language + '&sort=num_ratings&per_page=10');
    if (!doc.querySelector('.workEditions, .elementList, .mediumText')) throw new Error('not an editions page');
    // With none in the language, Goodreads shows them all.
    const own = [...doc.querySelectorAll('.elementList')].filter(row => (row.textContent || '').includes(name));
    return JSON.stringify(own.map(row => {
        const link = row.querySelector('a.bookTitle'), image = row.querySelector('img');
        const isbn = (row.textContent || '').match(/\\b97[89]\\d{10}\\b/);
        return { bookId: bookIdFrom(link && link.getAttribute('href')), title: link ? link.textContent.trim() : '',
                 cover: image ? image.src.replace(/\\._S[XY]\\d+_/, '._SY400_') : '', isbn: isbn ? isbn[0] : null };
    }).filter(row => row.bookId));
    """
}
