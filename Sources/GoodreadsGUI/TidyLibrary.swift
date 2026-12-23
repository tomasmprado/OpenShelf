import SwiftUI

/// Read books without a date, which the yearly stats leave out, or without stars.
enum TidyLibrary {
    static func missing(in read: [ShelfEntry]) -> [ShelfEntry] {
        read.filter { $0.readDateTexts.isEmpty || ($0.rating ?? 0) == 0 }
    }

    /// How much of the date you remember. Goodreads keeps all three.
    enum Precision: Int, CaseIterable, Identifiable {
        case day, month, year, unknown
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .day:     return String(localized: "Day")
            case .month:   return String(localized: "Month")
            case .year:    return String(localized: "Year")
            case .unknown: return String(localized: "Don’t remember")
            }
        }
    }

    /// `date` as Goodreads writes it, to that precision.
    static func text(_ date: Date, _ precision: Precision) -> String? {
        switch precision {
        case .day:     return ReadDates.goodreads(date)
        case .month:   return Suggestions.dateFormats[2].string(from: date)
        case .year:    return Suggestions.dateFormats[4].string(from: date)
        case .unknown: return nil
        }
    }
}

/// "Tidy Up" on Read and in Stats: the books with something missing, one at a
/// time. The date stays from one book to the next, for runs of the same year.
struct TidySheet: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var books: [ShelfEntry]
    @State private var index = 0
    @State private var done: Set<String> = []
    @State private var rating = 0
    @State private var precision = TidyLibrary.Precision.year
    @State private var date = Date()

    init(model: LibraryModel) {
        self.model = model
        let books = TidyLibrary.missing(in: ShelfCache.read(.read)?.entries ?? [])
        _books = State(initialValue: books)
        _rating = State(initialValue: books.first?.rating ?? 0)
    }

    private var book: ShelfEntry? { books.indices.contains(index) ? books[index] : nil }
    private func needsDate(_ book: ShelfEntry) -> Bool { book.readDateTexts.isEmpty }
    private var newDate: String? {
        guard let book, needsDate(book) else { return nil }
        return TidyLibrary.text(date, precision)
    }
    private var newRating: Int? { rating > 0 && rating != book?.rating ? rating : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text("Tidy Up").heading()
                Spacer()
                if book != nil { Text("\(index + 1) of \(books.count)").appFont(size: 11).monospacedDigit().foregroundStyle(.secondary) }
            }
            if let book {
                HStack(alignment: .top, spacing: 20) {
                    BookCover(url: book.coverURL, title: book.title, author: book.author, width: 110)
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.title).heading(17).lineLimit(2)
                            Text(book.author).appFont(size: 12).foregroundStyle(.secondary).lineLimit(1)
                        }
                        StarPicker(rating: $rating)
                        if needsDate(book) { datePart } else {
                            Text("read \(ReadDates.shown(book.readDateTexts[0]))").appFont(size: 12).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 170, alignment: .top)
                .background { starKeys }
            } else {
                Text(done.isEmpty && books.isEmpty ? String(localized: "Every book on Read has a date and a rating.")
                                                   : String(localized: "Tidied: \(done.count) of \(books.count)."))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 170)
            }
            HStack {
                if index > 0 { Button("Previous") { go(to: index - 1) } }
                Spacer()
                if book == nil {
                    Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Skip") { go(to: index + 1) }
                    Button("Save and Next", action: save).keyboardShortcut(.defaultAction)
                        .disabled(newRating == nil && newDate == nil)
                }
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private var datePart: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("When did you finish it?").appFont(size: 12).foregroundStyle(.secondary)
            Picker("", selection: $precision) {
                ForEach(TidyLibrary.Precision.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .accessibilityLabel(Text("When did you finish it?"))
            HStack {
                switch precision {
                case .day:
                    DatePicker("", selection: $date, in: ...Date(), displayedComponents: .date).labelsHidden()
                case .month, .year:
                    if precision == .month {
                        Picker("Month", selection: part(.month)) {
                            ForEach(1...12, id: \.self) { Text(Calendar.current.standaloneMonthSymbols[$0 - 1]).tag($0) }
                        }
                    }
                    Picker("Year", selection: part(.year)) {
                        let now = Calendar.current.component(.year, from: Date())
                        ForEach((now - 80...now).reversed(), id: \.self) { Text(verbatim: String($0)).tag($0) }
                    }
                case .unknown:
                    Text("Only the stars will be saved.").appFont(size: 11).foregroundStyle(.secondary)
                }
            }
            .labelsHidden().fixedSize().frame(height: 24)
        }
    }

    /// 1 to 5 give stars, except while digits are for typing a date.
    @ViewBuilder
    private var starKeys: some View {
        if !(book.map(needsDate) ?? false) || precision != .day {
            ForEach(1...5, id: \.self) { stars in
                Button("") { rating = stars }.keyboardShortcut(KeyEquivalent(Character("\(stars)")), modifiers: [])
            }
            .opacity(0).accessibilityHidden(true)
        }
    }

    private func part(_ component: Calendar.Component) -> Binding<Int> {
        let calendar = Calendar.current
        return Binding(get: { calendar.component(component, from: date) }, set: { value in
            // The 1st: a 31st would slip into the next month.
            var parts = calendar.dateComponents([.year, .month], from: date)
            parts.setValue(value, for: component)
            date = calendar.date(from: parts) ?? date
        })
    }

    private func go(to next: Int) {
        withAnimation(.easeInOut(duration: 0.2)) { index = next }
        rating = book?.rating ?? 0
    }

    private func save() {
        guard var book else { return }
        let (stars, date) = (newRating, newDate)
        guard stars != nil || date != nil else { return }
        if let stars { book.rating = stars }
        // Kept without the date it was given, so going back can correct it.
        books[index] = book
        done.insert(book.id)
        Task {
            if let stars { await model.rate(book, stars: stars) }
            if let date { await model.setDateRead(book, date) }
        }
        go(to: index + 1)
    }
}

extension LibraryModel {
    func setDateRead(_ entry: ShelfEntry, _ date: String) async {
        make(.dateRead(bookID: entry.bookID, title: entry.title, date: date))
        status = Status(text: "“\(entry.title)” · " + String(localized: "read \(ReadDates.shown(date))"), isError: false)
    }
}
