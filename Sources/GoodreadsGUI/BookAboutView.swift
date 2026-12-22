import SwiftUI

/// Book Details' "About" part: Goodreads' rating, the synopsis, genres, and
/// the edition's facts — publisher, dates, pages, ISBN, awards.
struct BookAboutView: View {
    let about: GoodreadsBookPage.About?
    let genres: [String]
    /// Google Books' copy, for books whose Goodreads page has none.
    let book: Book
    let pages: Int?
    let language: String?
    /// Google Books comes first (there's a key): `book`'s details win over
    /// the Goodreads page's.
    var preferBook = false

    @State private var synopsisExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let about, let average = about.averageRating, average > 0 {
                ratingSummary(average: average, about: about)
            }
            if let synopsis {
                synopsisBlock(synopsis)
            }
            if !genres.isEmpty {
                genreLine
            }
            if !facts.isEmpty {
                factsGrid
            }
            if let awards = about?.awards, !awards.isEmpty {
                listBlock(String(localized: "Awards"), awards.prefix(8).map(awardLine))
            }
            if let characters = about?.characters, !characters.isEmpty {
                listBlock(String(localized: "Characters"), [characters.prefix(12).joined(separator: ", ")])
            }
            if let places = about?.places, !places.isEmpty {
                listBlock(String(localized: "Setting"), [places.prefix(8).joined(separator: ", ")])
            }
        }
    }

    // MARK: Rating

    private func ratingSummary(average: Double, about: GoodreadsBookPage.About) -> some View {
        HStack(alignment: .center, spacing: 40) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: average.formatted(.number.precision(.fractionLength(2))))
                    .appFont(size: 32, weight: .semibold, design: .serif)
                Text(countsLine(about))
                    .appFont(size: 11)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)

            if let byStars = about.ratingsByStars, byStars.contains(where: { $0 > 0 }) {
                RatingBars(counts: byStars).frame(maxWidth: 260)
            }
            Spacer(minLength: 0)
        }
    }

    private func countsLine(_ about: GoodreadsBookPage.About) -> String {
        var bits: [String] = []
        if let ratings = about.ratingsCount { bits.append(String(localized: "\(ratings) ratings")) }
        if let reviews = about.reviewsCount { bits.append(String(localized: "\(reviews) reviews")) }
        return bits.isEmpty ? String(localized: "Goodreads average") : bits.joined(separator: " · ")
    }

    // MARK: Synopsis

    private var synopsis: String? {
        let fromBook = book.description.flatMap { $0.isEmpty ? nil : GoodreadsBookPage.plainText(fromHTML: $0) }
        let fromPage = about?.synopsis.flatMap { $0.isEmpty ? nil : $0 }
        return preferBook ? (fromBook ?? fromPage) : (fromPage ?? fromBook)
    }

    private func synopsisBlock(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Synopsis").heading()
            Text(text)
                .appFont(size: 14, design: .serif)
                .lineSpacing(4)
                .lineLimit(synopsisExpanded ? nil : 6)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if text.count > 420 {
                Button(synopsisExpanded ? String(localized: "Show Less") : String(localized: "Show More")) {
                    withAnimation(.easeInOut(duration: 0.15)) { synopsisExpanded.toggle() }
                }
                .textLink()
                .appFont(size: 11)
            }
        }
    }

    // MARK: Genres

    private var genreLine: some View {
        let names = genres.prefix(10).map(GenreNames.display).joined(separator: ", ")
        return Text(names)
            .appFont(size: 12)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text("Genres: \(names)"))
    }

    // MARK: Facts

    private var facts: [(String, String)] {
        var rows: [(String, String)] = []
        let publisher = preferBook ? (book.publisher ?? about?.publisher) : (about?.publisher ?? book.publisher)
        if let publisher { rows.append((String(localized: "Publisher"), publisher)) }
        if preferBook, let date = book.publishedDate {
            rows.append((String(localized: "Published"), Self.readableDate(date)))
        } else if let published = about?.published {
            rows.append((String(localized: "Published"), published.formatted(date: .long, time: .omitted)))
        } else if let date = book.publishedDate {
            rows.append((String(localized: "Published"), Self.readableDate(date)))
        }
        if let first = about?.firstPublished {
            rows.append((String(localized: "First published"), first.formatted(.dateTime.year())))
        }
        if let pages = preferBook ? (book.pageCount ?? pages) : (pages ?? book.pageCount) {
            rows.append((String(localized: "Pages"), "\(pages)"))
        }
        if let format = about?.format { rows.append((String(localized: "Format"), format)) }
        if let language = preferBook ? (book.language ?? language) : (language ?? book.language) {
            rows.append((String(localized: "Language"), Self.languageName(language)))
        }
        if let isbn = about?.isbn13 ?? about?.isbn ?? book.isbn { rows.append((String(localized: "ISBN"), isbn)) }
        if let original = about?.originalTitle { rows.append((String(localized: "Original title"), original)) }
        for (role, people) in contributorsByRole {
            rows.append((role, people.joined(separator: ", ")))
        }
        return rows
    }

    /// Google gives "2002", "2002-08" or "2002-08-15".
    static func readableDate(_ text: String) -> String {
        let formats = ["yyyy-MM-dd": Date.FormatStyle(date: .long, time: .omitted),
                       "yyyy-MM": Date.FormatStyle().month(.wide).year()]
        for (pattern, style) in formats {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = pattern
            if text.count == pattern.count, let date = parser.date(from: text) { return date.formatted(style) }
        }
        return text
    }

    /// "pt" or "Portuguese" → the language's name in the app's language.
    static func languageName(_ code: String) -> String {
        if code.count <= 3, let name = Locale.current.localizedString(forLanguageCode: code) {
            return name.prefix(1).uppercased() + name.dropFirst()
        }
        return code.capitalized
    }

    /// "Illustrator: A, B" — Goodreads lists one edge per person.
    private var contributorsByRole: [(String, [String])] {
        var order: [String] = []
        var byRole: [String: [String]] = [:]
        for contributor in about?.contributors ?? [] {
            // Goodreads' role names are English; the common ones are translated.
            let role = contributor.role.isEmpty
                ? String(localized: "Contributor")
                : Bundle.main.localizedString(forKey: contributor.role, value: contributor.role, table: nil)
            if byRole[role] == nil { order.append(role) }
            byRole[role, default: []].append(contributor.name)
        }
        return order.map { ($0, byRole[$0] ?? []) }
    }

    private var factsGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Details").heading()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(facts, id: \.0) { label, value in
                    GridRow {
                        Text(label)
                            .appFont(size: 12)
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.leading)
                        Text(value)
                            .appFont(size: 12)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: Lists

    private func awardLine(_ award: GoodreadsBookPage.Award) -> String {
        var line = award.name
        if let year = award.year { line += " (\(year))" }
        if !award.won { line += String(localized: " — nominee") }
        return line
    }

    private func listBlock(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).heading()
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .appFont(size: 12)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
