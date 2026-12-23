import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// The text on one spine of a photographed shelf.
struct SpineText: Identifiable, Equatable, Sendable {
    let id: Int
    var lines: [String]
    /// Where it is in the picture (0–1, top-left origin).
    var box: CGRect
    var text: String { lines.joined(separator: " ") }
}

/// Reads the spines on a shelf with Vision, on this Mac, and finds the books on Goodreads.
enum SpineReader {
    typealias Found = (text: String, box: CGRect, sure: Float)

    static func read(_ image: CGImage) async -> [SpineText] {
        await Task.detached(priority: .userInitiated) {
            // Vision reads sideways text, but not all of it: each way round it
            // sees some the others miss.
            let found = [CGImagePropertyOrientation.up, .right, .left].flatMap { way in
                look(image, way).map { (text: $0.text, box: upright($0.box, from: way), sure: $0.sure) }
            }
            return spines(from: found, aspect: CGFloat(image.width) / CGFloat(image.height))
        }.value
    }

    private static func look(_ image: CGImage, _ way: CGImagePropertyOrientation) -> [Found] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let known = (try? request.supportedRecognitionLanguages()) ?? []
        request.recognitionLanguages = ["pt-BR", "en-US", "es-ES", "fr-FR", "it-IT", "de-DE"].filter(known.contains)
        request.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: image, orientation: way, options: [:]).perform([request])
        return (request.results ?? []).compactMap { line in
            let box = line.boundingBox          // from the bottom left
            return line.topCandidates(1).first.map {
                ($0.string, CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height), $0.confidence)
            }
        }
    }

    /// A box in the turned picture, back in the picture as it was taken.
    static func upright(_ box: CGRect, from way: CGImagePropertyOrientation) -> CGRect {
        switch way {
        case .right: CGRect(x: box.minY, y: 1 - box.maxX, width: box.height, height: box.width)
        case .left:  CGRect(x: 1 - box.maxY, y: box.minX, width: box.height, height: box.width)
        default:     box
        }
    }

    /// One reading of each piece of text, and the pieces one above the other on
    /// the same spine together, from left to right.
    static func spines(from found: [Found], aspect: CGFloat = 1) -> [SpineText] {
        var kept: [Found] = []
        for line in found.filter({ $0.sure >= 0.5 && $0.text.filter(\.isLetter).count >= 3 })
            .sorted(by: { ($0.sure, $0.text.count) > ($1.sure, $1.text.count) }) {
            if !kept.contains(where: { share($0.box.intersection(line.box), of: line.box, or: $0.box) > 0.4 }) { kept.append(line) }
        }
        var spines: [SpineText] = []
        for line in kept.sorted(by: { $0.box.minY < $1.box.minY }) {
            let index = spines.firstIndex { spine in
                let across = min(spine.box.maxX, line.box.maxX) - max(spine.box.minX, line.box.minX)
                return across > 0.6 * min(spine.box.width, line.box.width) && line.box.minY - spine.box.maxY < 0.12
                    && line.box.minY > spine.box.midY
            }
            if let index {
                spines[index].lines.append(line.text)
                spines[index].box = spines[index].box.union(line.box)
            } else {
                spines.append(SpineText(id: spines.count, lines: [line.text], box: line.box))
            }
        }
        return spines.sorted { $0.box.midX < $1.box.midX }
    }

    private static func share(_ common: CGRect, of a: CGRect, or b: CGRect) -> CGFloat {
        common.isNull ? 0 : common.width * common.height / max(0.000001, min(a.width * a.height, b.width * b.height))
    }

    // MARK: Finding the book

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// How sure it is that `book` is the one with `text` on its spine, 0 to 1:
    /// how much of its title is there, and whether its author is.
    static func match(_ book: Book, _ text: String) -> Double {
        let there = words(text)
        func has(_ word: String) -> Bool { there.contains { $0 == word || (word.count >= 5 && isNearly($0, word)) } }
        // Without the subtitle and "(Series, #1)", which spines leave out.
        let bare = String(book.title.prefix { !":(".contains($0) })
        let title = words(bare).filter { $0.count > 2 }.isEmpty ? words(bare) : words(bare).filter { $0.count > 2 }
        guard !title.isEmpty else { return 0 }
        let titled = Double(title.filter(has).count) / Double(title.count)
        let author = words(book.author).filter { $0.count > 2 }.last.map(has) ?? false
        return titled * (author ? 1 : 0.6)
    }

    /// The same word with a letter in five or so read wrong, missing or too many.
    static func isNearly(_ a: String, _ b: String) -> Bool {
        let most = max(1, b.count / 5)
        guard abs(a.count - b.count) <= most else { return false }
        let b = Array(b)
        var row = Array(0...b.count)
        for (i, letter) in a.enumerated() {
            var corner = row[0]
            row[0] = i + 1
            for j in b.indices {
                (corner, row[j + 1]) = (row[j + 1], min(row[j + 1] + 1, row[j] + 1, corner + (letter == b[j] ? 0 : 1)))
            }
        }
        return row[b.count] <= most
    }

    /// Whether `text` is only another line of a title that was found beside it.
    static func isPart(_ text: String, of books: [Book]) -> Bool {
        books.contains { book in Set(words(text)).isSubset(of: words(book.title + " " + book.author)) }
    }

    /// The book on Goodreads, and how sure it is.
    static func find(_ spine: SpineText) async -> (book: Book, sure: Double)? {
        var best: (book: Book, sure: Double)?
        // All of it first; publishers and misread bits can get in the way, so then line by line.
        // Last, only the long words: one short one read wrong and Goodreads finds nothing.
        let long = words(spine.text).filter { $0.count > 4 }.joined(separator: " ")
        let queries = ([spine.text] + spine.lines.sorted { $0.count > $1.count }.prefix(2) + [long]).filter { !$0.isEmpty }.reduce(into: [String]()) { list, query in
            if !list.contains(query) { list.append(query) }
        }
        for query in queries {
            for book in (try? await SearchClient.search(query)) ?? [] {
                let sure = match(book, spine.text)
                if sure > best?.sure ?? 0 { best = (book, sure) }
            }
            if best?.sure ?? 0 >= 0.8 { break }
        }
        return best.flatMap { $0.sure >= 0.4 ? $0 : nil }
    }
}

/// Photograph a shelf, check the list, and they're all at home.
struct ShelfPhotoSheet: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = BarcodeCamera()
    @State private var image: CGImage?
    @State private var rows: [Row] = []
    @State private var isReading = false
    @State private var place = ""
    @State private var added = 0

    struct Row: Identifiable {
        let id: Int
        let picture: CGImage?
        /// What was read, to put right when no book was found.
        var text: String
        var book: Book?
        var ticked = false
        var looking = true
    }

    private var hasCamera: Bool { camera.allowed && !camera.devices.isEmpty }
    private var chosen: [Book] { rows.filter(\.ticked).compactMap(\.book) }

    var body: some View {
        VStack(spacing: 0) {
            GlassHeader {
                Text("Photograph a Shelf").heading(13)
                Spacer()
                if image == nil, camera.devices.count > 1 {
                    Picker("Camera", selection: $camera.deviceID) {
                        ForEach(camera.devices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    }
                    .labelsHidden().frame(width: 210)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).glassButton()
            }
            Group {
                if image == nil { viewfinder } else { list }
            }
            .frame(height: 400)
            .clipped()
            .dropDestination(for: URL.self) { urls, _ in
                guard let picture = urls.first.flatMap(PageReader.image) else { return false }
                show(picture)
                return true
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(hint).appFont(size: 12).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if image == nil {
                        Button("Choose a Photo…", action: choosePhoto)
                        Spacer()
                        Button("Take Photo") { camera.capture { show($0) } }.keyboardShortcut(.defaultAction).disabled(!hasCamera)
                    } else {
                        Button("New Photo") { image = nil; rows = [] }
                        Spacer()
                        TextField("Where? “Living room, top shelf”", text: $place).textFieldStyle(.roundedBorder).frame(width: 220)
                        Button("Add \(chosen.count) to At Home", action: add).keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
                    }
                }
            }
            .padding(14)
        }
        .frame(width: 640)
        .task { await camera.start() }
        .task { await PageReader.prepare() }
        .onDisappear { camera.stop() }
    }

    private var hint: String {
        if image == nil {
            let tip = String(localized: "One shelf at a time, close enough to read the spines. A photo from your phone reads best: drop it here.")
            return added > 0 ? String(localized: "\(added) added.") + " " + tip : tip
        }
        if isReading { return String(localized: "Reading the spines… The first time can take a minute.") }
        if rows.isEmpty { return String(localized: "No spines could be read. Try a closer, sharper photo, with the light from the side.") }
        return String(localized: "Tick the ones that are right. For the others, put the title right and press Return.")
    }

    private var viewfinder: some View {
        ZStack {
            Color.black
            if hasCamera {
                CameraPreview(session: camera.session)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "books.vertical").appFont(size: 30).foregroundStyle(.secondary)
                    Text(camera.allowed ? String(localized: "No camera found. With an iPhone nearby on the same Apple Account, Continuity Camera shows up here.")
                                        : String(localized: "The app isn’t allowed to use the camera. Allow it in System Settings → Privacy & Security → Camera."))
                        .appFont(size: 12).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
                }
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        if isReading {
            EmptyPane(text: String(localized: "Reading the spines…"), isLoading: true)
        } else {
            List { ForEach($rows) { row($0) } }.listStyle(.inset)
        }
    }

    private func row(_ row: Binding<Row>) -> some View {
        let item = row.wrappedValue
        return HStack(spacing: 12) {
            Toggle("", isOn: row.ticked).labelsHidden().toggleStyle(.checkbox).disabled(item.book == nil)
                .accessibilityLabel(Text(item.book?.title ?? item.text))
            BookCover(url: item.book?.coverURL, title: item.book?.title ?? "", author: item.book?.author ?? "", width: 30)
            VStack(alignment: .leading, spacing: 2) {
                if let book = item.book {
                    Text(book.title).appFont(size: 14, weight: .medium, design: .serif).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(book.author).lineLimit(1)
                        if model.ownedCopy(book.goodreadsID ?? book.id, book.title, book.author) != nil { Text("· you have it at home") }
                    }
                    .appFont(size: 12).foregroundStyle(.secondary)
                } else if item.looking {
                    Text(item.text).appFont(size: 13, design: .serif).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    TextField("Title and author", text: row.text).textFieldStyle(.roundedBorder).onSubmit { Task { await look(for: item.id, typed: true) } }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.looking { ProgressView().controlSize(.small) }
            // The spine itself, to tell at a glance.
            if let picture = item.picture {
                Image(decorative: picture, scale: 1).resizable().scaledToFit().frame(width: 190, height: 30, alignment: .trailing)
            }
            Menu {
                Button("It’s Another Book") { row.wrappedValue.book = nil; row.wrappedValue.ticked = false }.disabled(item.book == nil)
                Button("Take Off the List") { rows.removeAll { $0.id == item.id } }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().opacity(0.4)
                .accessibilityLabel(Text("More actions for \(item.book?.title ?? item.text)"))
        }
        .padding(.vertical, 3)
    }

    private func show(_ picture: CGImage) {
        image = picture
        rows = []
        isReading = true
        Task {
            let spines = await SpineReader.read(picture)
            guard image === picture else { return }     // another photo since
            rows = spines.map { Row(id: $0.id, picture: Self.cut($0.box, from: picture), text: $0.text) }
            isReading = false
            for spine in spines {
                guard image === picture else { return }
                await look(for: spine)
            }
            // What's left of a title found on the line beside it.
            let found = rows.compactMap(\.book)
            rows.removeAll { $0.book == nil && SpineReader.isPart($0.text, of: found) }
        }
    }

    /// Looks a spine up; the same book twice is one spine read in two pieces.
    private func look(for spine: SpineText) async {
        let hit = await SpineReader.find(spine)
        guard let index = rows.firstIndex(where: { $0.id == spine.id }) else { return }
        rows[index].looking = false
        guard let hit else { return }
        if rows.contains(where: { $0.book?.id == hit.book.id }) { rows.remove(at: index); return }
        rows[index].book = hit.book
        rows[index].ticked = hit.sure >= 0.8 && model.ownedCopy(hit.book.id, hit.book.title, hit.book.author) == nil
    }

    /// The first result for what you typed.
    private func look(for id: Int, typed: Bool) async {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].looking = true
        let found = try? await SearchClient.search(rows[index].text).first
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].looking = false
        rows[index].book = found
        rows[index].ticked = found != nil
    }

    private func add() {
        let books = chosen, blank = place.trimmingCharacters(in: .whitespaces).isEmpty
        added += books.count
        rows.removeAll { row in row.book.map { book in books.contains { $0.id == book.id } } ?? false }
        if rows.isEmpty { image = nil }
        // With nothing written, a book that has a place already keeps it.
        Task { await model.setAtHome(blank ? books.filter { model.ownedCopy($0.id, $0.title, $0.author) == nil } : books, place: place) }
    }

    private func choosePhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let picture = panel.url.flatMap(PageReader.image) else { return }
        show(picture)
    }

    /// A spine out of the photo, lying on its side when it's written that way.
    private static func cut(_ box: CGRect, from image: CGImage) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        let area = CGRect(x: box.minX * size.width, y: box.minY * size.height, width: box.width * size.width, height: box.height * size.height)
        guard let piece = image.cropping(to: area.insetBy(dx: -6, dy: -6).intersection(CGRect(origin: .zero, size: size))) else { return nil }
        guard piece.height > piece.width else { return piece }
        let turned = CIImage(cgImage: piece).oriented(.left)
        return CIContext().createCGImage(turned, from: turned.extent)
    }
}
