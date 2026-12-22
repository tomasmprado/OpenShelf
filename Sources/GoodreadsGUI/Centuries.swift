import SwiftUI

/// The books you've read by the century they were written in.
struct Century: Identifiable, Equatable {
    /// 19 for the 1800s; -8 for the 8th century BC.
    let number: Int
    let books: [Dated]
    var id: Int { number }

    struct Dated: Equatable {
        let entry: ShelfEntry
        let year: Int
    }

    static func number(of year: Int) -> Int { year > 0 ? (year - 1) / 100 + 1 : -((max(1, -year) - 1) / 100 + 1) }

    /// The year in the calendar, negative before Christ.
    static func year(of date: Date) -> Int {
        let parts = Calendar(identifier: .gregorian).dateComponents([.era, .year], from: date)
        return parts.era == 0 ? -(parts.year ?? 1) : parts.year ?? 1
    }

    /// Oldest first, each century's books in order.
    static func group(_ entries: [ShelfEntry], years: [String: Int]) -> [Century] {
        let dated = entries.compactMap { entry in years[entry.bookID].map { Dated(entry: entry, year: $0) } }
        return Dictionary(grouping: dated) { number(of: $0.year) }
            .map { Century(number: $0.key, books: $0.value.sorted { ($0.year, $0.entry.title) < ($1.year, $1.entry.title) }) }
            .sorted { $0.number < $1.number }
    }

    static func roman(_ number: Int) -> String {
        var rest = number, text = ""
        for (value, letters) in [(100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
            while rest >= value { text += letters; rest -= value }
        }
        return text
    }

    var title: String {
        let portuguese = Bundle.main.preferredLocalizations.first?.hasPrefix("pt") ?? false
        let ordinal = NumberFormatter()
        ordinal.numberStyle = .ordinal
        ordinal.locale = Locale(identifier: "en")
        let name = portuguese ? Self.roman(abs(number)) : ordinal.string(from: abs(number) as NSNumber) ?? "\(abs(number))"
        return number < 0 ? String(localized: "\(name) century BC") : String(localized: "\(name) century")
    }

    static func yearText(_ year: Int) -> String { year < 0 ? String(localized: "\(String(-year)) BC") : String(year) }
}

extension LibraryModel {
    /// The year each read book first came out, from the pages already fetched
    /// for books saved before the app kept it.
    func loadCenturies() async {
        let read = ShelfCache.read(.read)?.entries ?? []
        let extras = await BookExtras.all()
        var years = extras.compactMapValues(\.year)
        var found: [String: Int] = [:]
        for entry in read where years[entry.bookID] == nil {
            guard let about = await DataCache.shared.read(GoodreadsBookPage.Detail.self, "book-page", entry.bookID, ttl: .infinity)?.value.about,
                  let date = about.firstPublished ?? about.published else { continue }
            found[entry.bookID] = Century.year(of: date)
        }
        if !found.isEmpty { await BookExtras.saveYears(found) }
        years.merge(found) { _, new in new }
        centuries = Century.group(read, years: years)
        await SpineColours.shared.load(centuries.flatMap { $0.books.map(\.entry) })
    }
}

/// Stats: a shelf per century.
struct CenturiesCard: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject private var spineColours = SpineColours.shared
    let totalRead: Int
    private let height: CGFloat = 38

    var body: some View {
        let books = model.centuries.flatMap(\.books)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("When They Were Written").heading()
                Text("Known for \(books.count) of \(totalRead) books read.").appFont(size: 11).foregroundStyle(.secondary)
                Spacer()
                if model.isFillingExtras {
                    ProgressView().controlSize(.small)
                } else if books.count < totalRead {
                    Button("Fill In") { Task { await model.fillBookExtras(); await model.loadCenturies() } }
                        .controlSize(.small).glassButton()
                        .help("Fetch the Goodreads page of each read book for the year it first came out")
                }
            }
            if let first = books.first, let last = books.last, books.count > 1 {
                Text("From \(first.entry.title), \(Century.yearText(first.year)), to \(last.entry.title), \(Century.yearText(last.year)).")
                    .appFont(size: 14, design: .serif).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .bottomLeading, horizontalSpacing: 16, verticalSpacing: 14) {
                ForEach(model.centuries) { century in
                    GridRow {
                        Text(century.title).appFont(size: 13, design: .serif).fixedSize()
                        shelf(century)
                        Text(verbatim: "\(century.books.count)").appFont(size: 13, design: .serif).monospacedDigit()
                            .foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    }
                }
            }
        }
        .task(id: totalRead) { await model.loadCenturies() }
    }

    /// Every century to the same scale, so the longest shelf is the most read.
    private func shelf(_ century: Century) -> some View {
        GeometryReader { proxy in
            let most = model.centuries.map(\.books.count).max() ?? 1
            let gap = YearShelf.gap(most)
            let width = min(16, max(1, (proxy.size.width - gap * CGFloat(most - 1)) / CGFloat(most)))
            ZStack(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: gap) {
                    ForEach(century.books, id: \.entry.id) { book in
                        Button { model.showBookDetail(book.entry.asBook) } label: {
                            Spine(title: book.entry.title, author: book.entry.author,
                                  style: Bookshelf.style(book.entry.title, cover: spineColours.colour(book.entry.bookID)),
                                  width: width, height: (height - 2) * (0.8 + 0.2 * CGFloat(Bookshelf.hash(book.entry.bookID) % 36) / 35), showsTitle: false)
                        }
                        .buttonStyle(.plain)
                        .help("\(book.entry.title) — \(book.entry.author), \(Century.yearText(book.year))")
                        .accessibilityLabel(Text("\(book.entry.title), \(book.entry.author)"))
                    }
                }
                .padding(.bottom, 2)
                ShelfBoard(height: 2)
            }
            .frame(height: height, alignment: .bottom)
        }
        .frame(height: height)
    }
}
