import SwiftUI

// How the app looks. New York, the Mac's own serif, is for what a book would
// print — titles, headings, figures, quotes; San Francisco is for controls.
// Content sits on the page, set apart by space and hairlines, and glass is
// left to the controls, which follow the Mac's own accent colour. The marks on
// the page have one colour of their own, `rubric`.

extension Color {
    /// The red of the first spine in the icon, and of the headings and initials
    /// old books printed in red. An accent colour chosen in System Settings
    /// takes its place.
    static let rubric = UserDefaults.standard.object(forKey: "AppleAccentColor") != nil ? Color.accentColor
        : Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0.83, green: 0.40, blue: 0.37, alpha: 1)
                : NSColor(srgbRed: 0.60, green: 0.18, blue: 0.17, alpha: 1)
        })
}

extension View {
    /// The heading of a part of a page.
    func heading(_ size: CGFloat = 15) -> some View {
        appFont(size: size, weight: .semibold, design: .serif)
    }

    /// A button that reads as a link in the text. (Links ignore `tint`.)
    func textLink() -> some View {
        buttonStyle(.link).foregroundStyle(Color.rubric)
    }

    /// A part of a long page: a hairline, then its content.
    func pagePart() -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Divider()
            self
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Cut and edged like a book's cover: nearly square corners, a hairline,
    /// and a little shadow once it's big enough to have one.
    fileprivate func bound(width: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: width < 60 ? 1.5 : 2.5)
        return clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
            .shadow(color: .black.opacity(width < 60 ? 0 : 0.2), radius: 3, y: 2)
    }
}

/// The binding colours of the icon's books, for pictures and Year in Books,
/// which look the same in light and dark.
enum Cloth {
    static let red = Color(red: 0.47, green: 0.13, blue: 0.13)
    static let navy = Color(red: 0.11, green: 0.20, blue: 0.36)
    static let green = Color(red: 0.11, green: 0.28, blue: 0.21)
    static let ochre = Color(red: 0.50, green: 0.33, blue: 0.10)
    static let lettering = Color(red: 0.97, green: 0.94, blue: 0.88)
}

extension View {
    /// Set on cloth like a book's front cover, with a thin frame.
    func clothCover(_ cloth: Color) -> some View {
        foregroundStyle(Cloth.lettering)
            .background(cloth)
            .overlay(Rectangle().strokeBorder(Cloth.lettering.opacity(0.4), lineWidth: 1).padding(14).allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

/// A rating, as five stars with the ones not given left faint.
struct Stars: View {
    let rating: Int
    var size: CGFloat = 10

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: String(repeating: "★", count: min(5, max(0, rating))))
            Text(verbatim: String(repeating: "★", count: 5 - min(5, max(0, rating)))).opacity(0.25)
        }
        .appFont(size: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(rating) stars"))
    }
}

/// How far through a book you are, as a thin line.
struct ProgressLine: View {
    let percent: Int

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(Color.rubric)
                    .frame(width: proxy.size.width * CGFloat(min(100, max(0, percent))) / 100)
            }
        }
        .frame(height: 3)
        .accessibilityElement()
        .accessibilityLabel(Text("Progress"))
        .accessibilityValue(Text(verbatim: "\(percent)%"))
    }
}

/// How many books got each rating, five stars first.
struct RatingBars: View {
    /// Index 0 is one star.
    let counts: [Int]
    var showsCounts = false

    var body: some View {
        let most = max(1, counts.max() ?? 1)
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: showsCounts ? 8 : 5) {
            ForEach(Array(counts.enumerated().reversed()), id: \.offset) { index, count in
                GridRow {
                    Text(verbatim: "\(index + 1)").appFont(size: 11, design: .serif).foregroundStyle(.secondary)
                    GeometryReader { proxy in
                        Rectangle().fill(Color.primary.opacity(0.55))
                            .frame(width: max(count > 0 ? 2 : 0, proxy.size.width * CGFloat(count) / CGFloat(most)))
                    }
                    .frame(height: 5)
                    if showsCounts {
                        Text(verbatim: "\(count)").appFont(size: 11).monospacedDigit().foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("How many books got each rating"))
        .accessibilityValue(Text(verbatim: counts.enumerated().reversed().map { "\($0.offset + 1)★ \($0.element)" }.joined(separator: ", ")))
    }
}

/// A book's cover. One without a picture gets a cloth cover with its title
/// and author set on it, instead of a grey box.
struct BookCover: View {
    let url: URL?
    let title: String
    var author = ""
    let width: CGFloat
    /// The whole cover, whatever its shape, instead of filling the frame.
    var whole = false
    /// Where a whole cover sits in the frame.
    var alignment: Alignment = .topLeading

    var body: some View {
        let height = width * 1.5
        CachedAsyncImage(url: url) { phase in
            if case .success(let image) = phase {
                if whole {
                    image.resizable().aspectRatio(contentMode: .fit).bound(width: width)
                } else {
                    image.resizable().aspectRatio(contentMode: .fill).frame(width: width, height: height).bound(width: width)
                }
            } else if url != nil, case .empty = phase {
                Color.primary.opacity(0.07).frame(width: width, height: height).bound(width: width)      // on its way
            } else {
                cloth.frame(width: width, height: height).bound(width: width)
            }
        }
        .frame(width: width, height: height, alignment: alignment)
        .accessibilityHidden(true)
    }

    private var cloth: some View {
        let style = Bookshelf.style(title)
        return ZStack {
            style.background
            if width >= 60 {
                VStack(spacing: 4) {
                    Text(title).font(.system(size: width * 0.115, weight: .semibold, design: .serif)).lineLimit(5)
                    Spacer(minLength: 0)
                    Text(author).font(.system(size: width * 0.085, design: .serif)).lineLimit(2)
                }
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.center)
                .padding(.horizontal, width * 0.11).padding(.vertical, width * 0.17)
                Rectangle().strokeBorder(style.foreground.opacity(0.45), lineWidth: 0.75).padding(width * 0.055)
            } else {
                // Too small for words: the bands of the binding.
                VStack {
                    Rectangle().frame(height: 1)
                    Spacer()
                    Rectangle().frame(height: 1)
                }
                .opacity(0.5).padding(.vertical, width * 0.16)
            }
        }
        .foregroundStyle(style.foreground)
    }
}

/// A person's picture, round; their initial when there's none.
struct Avatar: View {
    let url: URL?
    let name: String
    let size: CGFloat

    var body: some View {
        CachedAsyncImage(url: url) { phase in
            if case .success(let image) = phase {
                image.resizable().aspectRatio(contentMode: .fill)
            } else {
                Circle().fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(Circle().fill(Color.primary.opacity(0.12)))
                    .overlay(Text(verbatim: String(name.prefix(1))).font(.system(size: size * 0.45, weight: .medium, design: .serif))
                        .foregroundStyle(.secondary))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// A book's spine: cloth in its cover's colour, two bands, and the title
/// when it's wide enough to read.
struct Spine: View {
    let title: String
    let author: String
    let style: Bookshelf.Style
    let width: CGFloat
    let height: CGFloat
    var showsTitle = true
    /// Only the outline and the title: a book still to be read.
    var outlined = false

    var body: some View {
        ZStack {
            if outlined {
                RoundedRectangle(cornerRadius: 2).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1).contentShape(Rectangle())
            } else {
                cloth
            }
            if showsTitle, width >= 14, !title.isEmpty {
                // Read top to bottom, as spines are printed here.
                // The author too when both fit; a long title takes a second line.
                ViewThatFits(in: .horizontal) {
                    if height >= 140 {
                        HStack(spacing: 10) {
                            Text(title).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(Bookshelf.surname(author)).font(.system(size: 9, design: .serif)).lineLimit(1).opacity(0.85)
                        }
                    }
                    Text(title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(title).lineLimit(width >= 26 ? 2 : 1).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: width < 20 ? 8.5 : width < 28 ? 9.5 : 10.5, weight: .semibold, design: .serif))
                .foregroundStyle(style.foreground)
                .padding(.horizontal, height * 0.06 + 5)
                .frame(width: height, height: width)
                .rotationEffect(.degrees(90))
                .frame(width: width, height: height)
            }
        }
        .frame(width: width, height: height)
    }

    private var cloth: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2).fill(style.background)
            // A little roundness, like cloth catching the light.
            LinearGradient(stops: [.init(color: .black.opacity(0.14), location: 0),
                                   .init(color: .white.opacity(0.08), location: 0.3),
                                   .init(color: .black.opacity(0.16), location: 1)],
                           startPoint: .leading, endPoint: .trailing)
                .clipShape(RoundedRectangle(cornerRadius: 2))
            VStack {
                Rectangle().frame(height: 1.5)
                Spacer()
                Rectangle().frame(height: 1.5)
            }
            .foregroundStyle(style.foreground.opacity(0.5))
            .padding(.vertical, height * 0.06)
        }
    }
}

/// The board books stand on, as in the icon.
struct ShelfBoard: View {
    var height: CGFloat = 4
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.4 : 0.8))
            .frame(height: height)
    }
}

// MARK: - The year's shelf

/// This year's goal as a shelf: a spine for each book read, in its cover's
/// colour and as thick as it is long; an outline for each one to go; and a
/// mark where an even pace would be today.
struct YearShelf: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject private var spineColours = SpineColours.shared
    let goal: Int
    /// The height of the tallest spine.
    let height: CGFloat
    @State private var books: [ShelfEntry] = []

    var body: some View {
        let read = max(model.readThisYear, books.count)
        let expected = ReadingStats.expectedByToday(goal: goal)
        let year = String(Calendar.current.component(.year, from: Date()))
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(verbatim: "\(read)").appFont(size: 32, weight: .semibold, design: .serif)
                Text("of \(goal) books in \(year)").appFont(size: 16, design: .serif).foregroundStyle(.secondary)
                Spacer()
                Text(read >= goal ? String(localized: "Goal reached")
                     : read >= expected ? String(localized: "\(read - expected) ahead of schedule")
                     : String(localized: "\(expected - read) behind schedule"))
                    .appFont(size: 12).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            shelf(read: read, expected: min(expected, max(goal, read)))
        }
        .task(id: "\(model.readThisYear)-\(model.readingStats?.totalRead ?? 0)") {
            books = Self.books(in: ShelfCache.read(.read)?.entries ?? [])
            await spineColours.load(books)
        }
    }

    private func shelf(read: Int, expected: Int) -> some View {
        GeometryReader { proxy in
            // Books Goodreads counts that aren't on the shelf stand here too, untitled.
            let pages = (0..<read).map { $0 < books.count ? model.bookExtras[books[$0].bookID]?.pages : nil }
            let gap = Self.gap(max(goal, read))
            let widths = Self.widths(pages: pages, toGo: max(0, goal - read), available: proxy.size.width - 8, gap: gap)
            let next = Array(model.booksToCome.prefix(max(0, goal - read)))
            let today = 4 + widths.prefix(expected).reduce(0) { $0 + $1 + gap } - gap / 2
            ZStack(alignment: .topLeading) {
                HStack(alignment: .bottom, spacing: gap) {
                    ForEach(Array(widths.enumerated()), id: \.offset) { index, width in
                        spine(index, read: read, width: width, next: next)
                    }
                }
                .padding(.leading, 4)
                .frame(height: height, alignment: .bottom)
                ShelfBoard().offset(y: height)
                if goal > 0, read < goal {
                    // Where an even pace would be.
                    let nearEnd = today > proxy.size.width - 60
                    HStack(alignment: .bottom, spacing: 4) {
                        if nearEnd { todayLabel }
                        Rectangle().fill(Color.rubric).frame(width: 1.5, height: 12)
                        if !nearEnd { todayLabel }
                    }
                    .fixedSize()
                    .frame(width: 0, alignment: nearEnd ? .trailing : .leading)
                    .offset(x: today, y: height + 4)
                }
            }
        }
        .frame(height: height + 20)
        .accessibilityElement(children: .contain)
    }

    private var todayLabel: some View {
        Text("today").appFont(size: 10, design: .serif).foregroundStyle(Color.rubric)
            .help("Where an even pace would be today")
    }

    @ViewBuilder
    private func spine(_ index: Int, read: Int, width: CGFloat, next: [ShelfEntry]) -> some View {
        // Each keeps its own height, between four fifths and all of the shelf's.
        let id = index < books.count ? books[index].bookID : "slot \(index)"
        let tall = height * (0.8 + 0.2 * CGFloat(Bookshelf.hash(id) % 36) / 35)
        if index < books.count {
            let book = books[index]
            Button { model.showBookDetail(book.asBook) } label: {
                Spine(title: book.title, author: book.author,
                      style: Bookshelf.style(book.title, cover: spineColours.colour(book.bookID)), width: width, height: tall,
                      showsTitle: height >= 90)
            }
            .buttonStyle(.plain)
            .help("\(book.title) — \(book.author)")
            .accessibilityLabel(Text("\(book.title), \(book.author)"))
        } else if index < read {
            Spine(title: "", author: "", style: Bookshelf.style(id), width: width, height: tall)
                .accessibilityHidden(true)
        } else if next.indices.contains(index - read) {
            // One to go, with the name of the book that would fill it.
            let book = next[index - read]
            let done = model.queueDates[book.bookID] ?? model.finishEstimate(for: book)
            Button { model.showBookDetail(book.asBook) } label: {
                Spine(title: book.title, author: book.author, style: .init(background: .clear, foreground: .secondary),
                      width: width, height: tall, showsTitle: height >= 90, outlined: true)
            }
            .buttonStyle(.plain)
            .help(done.map { String(localized: "\(book.title), done around \(LibraryModel.shortDate($0))") } ?? "\(book.title) — \(book.author)")
            .accessibilityLabel(Text("To go: \(book.title), \(book.author)"))
        } else {
            RoundedRectangle(cornerRadius: 2).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                .frame(width: width, height: tall)
                .accessibilityHidden(true)
        }
    }

    // MARK: Sums

    /// What was read this year, oldest first — twice if it was read twice.
    nonisolated static func books(in read: [ShelfEntry], now: Date = Date(), calendar: Calendar = .current) -> [ShelfEntry] {
        let year = calendar.component(.year, from: now)
        return read.flatMap { entry in
            entry.datesRead.filter { calendar.component(.year, from: $0) == year }.map { (date: $0, entry: entry) }
        }
        .sorted { ($0.date, $0.entry.title) < ($1.date, $1.entry.title) }
        .map(\.entry)
    }

    nonisolated static func gap(_ count: Int) -> CGFloat { count > 120 ? 0.5 : count > 60 ? 1 : 2 }

    /// Everything on one shelf, however big the goal: spines keep their
    /// proportions and get thinner together when there isn't room.
    nonisolated static func widths(pages: [Int?], toGo: Int, available: CGFloat, gap: CGFloat) -> [CGFloat] {
        let natural = pages.map { Bookshelf.spineWidth(pages: $0) } + Array(repeating: 28, count: toGo)
        guard !natural.isEmpty else { return [] }
        let room = max(0, available - gap * CGFloat(natural.count - 1))
        let scale = min(1.3, room / natural.reduce(0, +))
        return natural.map { $0 * scale }
    }
}
