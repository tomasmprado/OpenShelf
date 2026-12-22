import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// One line of text found on a photographed page.
struct PageLine: Identifiable, Equatable, Sendable {
    let id: Int
    let text: String
    /// Where it is in the picture (0–1, top-left origin).
    let box: CGRect
}

/// Reads the text on a page, on this Mac, with Vision.
enum PageReader {
    static func read(_ image: CGImage) async -> [PageLine] {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            let known = (try? request.supportedRecognitionLanguages()) ?? []
            request.recognitionLanguages = ["pt-BR", "en-US", "es-ES", "fr-FR", "it-IT", "de-DE"].filter(known.contains)
            request.automaticallyDetectsLanguage = true
            try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return ordered((request.results ?? []).compactMap { found in
                // Vision's box has its origin at the bottom left.
                let box = found.boundingBox
                return found.topCandidates(1).first.map {
                    ($0.string, CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
                }
            })
        }.value
    }

    /// The first read after installing takes macOS most of a minute, to get
    /// its models ready; later ones take a moment. Reading a line nobody asked
    /// for gets that done while you're still holding up the page.
    static func prepare() async {
        guard let context = CGContext(data: nil, width: 800, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 100))
        let line = NSAttributedString(string: "Era uma vez um livro aberto na estante.", attributes: [.font: NSFont.systemFont(ofSize: 32)])
        context.textPosition = CGPoint(x: 20, y: 40)
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
        if let image = context.makeImage() { _ = await read(image) }
    }

    /// Lines in reading order: top to bottom, and the left page before the
    /// right one when two are open.
    static func ordered(_ found: [(text: String, box: CGRect)]) -> [PageLine] {
        let left = found.filter { $0.box.maxX < 0.55 }, right = found.filter { $0.box.minX > 0.45 }
        let twoPages = left.count >= 3 && right.count >= 3 && left.count + right.count == found.count
        return (twoPages ? topDown(left) + topDown(right) : topDown(found)).enumerated()
            .map { PageLine(id: $0.offset, text: $0.element.text, box: $0.element.box) }
    }

    private static func topDown(_ found: [(text: String, box: CGRect)]) -> [(text: String, box: CGRect)] {
        var rows: [[(text: String, box: CGRect)]] = []
        for item in found.sorted(by: { $0.box.midY < $1.box.midY }) {
            // Vision can return one line in two pieces, side by side.
            if let last = rows.last?.last, item.box.midY - last.box.midY < last.box.height / 2 {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        return rows.flatMap { $0.sorted { $0.box.minX < $1.box.minX } }
    }

    /// Words that follow a hyphen in Portuguese ("disse-lhe"), so a hyphen
    /// before one of them at the end of a line belongs there.
    private static let afterHyphen: Set<String> = ["me", "te", "se", "lhe", "lhes", "nos", "vos", "o", "a", "os", "as",
                                                   "lo", "la", "los", "las", "no", "na", "nas", "ia", "ei", "emos"]

    /// Lines as running text, with words cut at the end of a line put back together.
    static func join(_ lines: [String]) -> String {
        lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.reduce(into: "") { text, line in
            guard let last = text.last else { text = line; return }
            let hyphens: Set<Character> = ["-", "‐", "\u{AD}", "¬"]
            guard hyphens.contains(last), text.dropLast().last?.isLetter == true, let first = line.first else {
                text += " " + line
                return
            }
            if hyphens.contains(first) {
                text += line.dropFirst()            // "disse-" / "-lhe"
            } else if first.isLowercase {
                let word = line.prefix { $0.isLetter }.lowercased()
                if last != "-" || !afterHyphen.contains(word) { text.removeLast() }
                text += line
            } else {
                text += line                        // "Trás-" / "Montes"
            }
        }
    }

    /// A picture file, the right way up.
    /// The number printed at the top or foot of the page — of the page the
    /// chosen lines are on, when two are open.
    static func pageNumber(in lines: [PageLine], near chosen: ClosedRange<Int>) -> String? {
        let numbers = lines.filter { $0.text.wholeMatch(of: /[\s\-–—|]*\d{1,4}[\s\-–—|]*/) != nil }
        let text = lines.filter { line in !numbers.contains(line) }
        guard let top = text.map(\.box.midY).min(), let foot = text.map(\.box.midY).max(),
              lines.indices.contains(chosen.lowerBound) else { return nil }
        let x = lines[chosen.lowerBound].box.midX
        return numbers.filter { $0.box.midY < top || $0.box.midY > foot }
            .min { abs($0.box.midX - x) < abs($1.box.midX - x) }
            .map { $0.text.filter(\.isNumber) }
    }

    static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4000,
        ] as CFDictionary)
    }

    static func rotated(_ image: CGImage) -> CGImage {
        let turned = CIImage(cgImage: image).oriented(.right)
        return CIContext().createCGImage(turned, from: turned.extent) ?? image
    }
}

/// Photograph a page, pick the lines, keep them as a quote.
struct QuoteCaptureSheet: View {
    @ObservedObject var model: LibraryModel
    /// Set when it's for one book, whose notes are open; otherwise you pick the book.
    var bookTitle: String?
    var onQuote: ((String, QuoteDetail) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = BarcodeCamera()
    @State private var image: CGImage?
    @State private var lines: [PageLine] = []
    @State private var isReading = false
    @State private var selected: ClosedRange<Int>?
    @State private var text = ""
    @State private var pageNumber = ""
    @State private var themes = ""
    @State private var bookID = ""
    @State private var added = 0

    private var books: [ShelfEntry] {
        let read = (ShelfCache.read(.read)?.entries ?? [])
            .sorted { ($0.datesRead.first ?? .distantPast) > ($1.datesRead.first ?? .distantPast) }
        return (ShelfCache.read(.currentlyReading)?.entries ?? []) + read.prefix(30)
    }

    private var hasCamera: Bool { camera.allowed && !camera.devices.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            GlassHeader {
                Text("Photograph a Quote").appFont(size: 13, weight: .semibold)
                Spacer()
                if image == nil, camera.devices.count > 1 {
                    Picker("Camera", selection: $camera.deviceID) {
                        ForEach(camera.devices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).glassButton()
            }

            page
                .frame(height: 400)
                .clipped()
                .dropDestination(for: URL.self) { urls, _ in
                    guard let picture = urls.first.flatMap(PageReader.image) else { return false }
                    show(picture)
                    return true
                }

            VStack(alignment: .leading, spacing: 10) {
                if image == nil {
                    cameraControls
                } else {
                    quoteControls
                }
            }
            .padding(14)
        }
        .frame(width: 640)
        .task {
            if bookID.isEmpty { bookID = books.first?.bookID ?? "" }
            await camera.start()
        }
        .task { await PageReader.prepare() }
        .onDisappear { camera.stop() }
        .onChange(of: selected) { range in
            guard let range else { return }
            text = PageReader.join(lines[range].map(\.text))
            pageNumber = PageReader.pageNumber(in: lines, near: range) ?? pageNumber
        }
    }

    @ViewBuilder
    private var page: some View {
        ZStack {
            Color.black
            if let image {
                PageImage(image: image, lines: lines, selected: $selected)
                if isReading { ProgressView().controlSize(.large) }
            } else if hasCamera {
                CameraPreview(session: camera.session)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "text.viewfinder").appFont(size: 30).foregroundStyle(.secondary)
                    Text(camera.allowed ? String(localized: "No camera found. With an iPhone nearby on the same Apple Account, Continuity Camera shows up here.")
                                        : String(localized: "The app isn’t allowed to use the camera. Allow it in System Settings → Privacy & Security → Camera."))
                        .appFont(size: 12).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
            }
        }
    }

    @ViewBuilder
    private var cameraControls: some View {
        Text("Hold the page flat and well lit, filling the picture. You can also drop a photo here.")
            .appFont(size: 12).foregroundStyle(.secondary)
        HStack {
            Button("Choose a Photo…", action: choosePhoto)
            Spacer()
            Button("Take Photo") { camera.capture { show($0) } }
                .keyboardShortcut(.defaultAction)
                .disabled(!hasCamera)
        }
    }

    @ViewBuilder
    private var quoteControls: some View {
        Text(isReading ? String(localized: "Reading the page… The first time can take a minute.")
             : lines.isEmpty ? String(localized: "No text found. If the page is sideways, turn it; otherwise try a closer, sharper photo.")
             : String(localized: "Drag over the lines you want, then fix anything that was read wrong."))
            .appFont(size: 12).foregroundStyle(.secondary)
        TextEditor(text: $text)
            .appFont(size: 13)
            .frame(height: 90)
            .scrollContentBackground(.hidden)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
            .accessibilityLabel(Text("Quote"))
        QuoteDetailFields(page: $pageNumber, themes: $themes)
        HStack {
            Button("New Photo") { image = nil; lines = []; selected = nil; text = ""; pageNumber = "" }
            Button { if let image { show(PageReader.rotated(image)) } } label: {
                Label("Turn", systemImage: "rotate.right")
            }
            .disabled(isReading)
            Spacer()
            if added > 0 {
                Label("\(added) added", systemImage: "checkmark.circle.fill").appFont(size: 12).foregroundStyle(.green)
            }
            if let bookTitle {
                Text(bookTitle).appFont(size: 12).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 200)
            } else {
                Picker("Book", selection: $bookID) {
                    ForEach(books) { Text($0.title).tag($0.bookID) }
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }
            Button("Add Quote", action: addQuote)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (onQuote == nil && bookID.isEmpty))
        }
    }

    private func show(_ picture: CGImage) {
        image = picture
        lines = []
        selected = nil
        text = ""
        isReading = true
        Task {
            let found = await PageReader.read(picture)
            guard image === picture else { return }     // another photo since
            lines = found
            isReading = false
        }
    }

    private func choosePhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let picture = panel.url.flatMap(PageReader.image) else { return }
        show(picture)
    }

    private func addQuote() {
        let quote = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = QuoteDetail(page: pageNumber.trimmingCharacters(in: .whitespaces), themes: QuoteDetail.themes(from: themes))
        if let onQuote {
            onQuote(quote, detail)
        } else {
            let bookID = bookID
            Task { await BookNotes.add(quote, detail, to: bookID) }
        }
        added += 1
        selected = nil
        text = ""
    }
}

/// The photo with its lines marked; dragging over them selects, like text.
private struct PageImage: View {
    let image: CGImage
    let lines: [PageLine]
    @Binding var selected: ClosedRange<Int>?
    @State private var anchor: Int?

    var body: some View {
        GeometryReader { proxy in
            let fit = AVMakeRect(aspectRatio: CGSize(width: image.width, height: image.height),
                                 insideRect: CGRect(origin: .zero, size: proxy.size))
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable()
                    .frame(width: fit.width, height: fit.height)
                    .offset(x: fit.minX, y: fit.minY)
                ForEach(lines) { line in
                    let isOn = selected?.contains(line.id) == true
                    RoundedRectangle(cornerRadius: 2)
                        .fill(isOn ? Color.yellow.opacity(0.45) : Color.rubric.opacity(0.12))
                        .frame(width: line.box.width * fit.width, height: line.box.height * fit.height)
                        .offset(x: fit.minX + line.box.minX * fit.width, y: fit.minY + line.box.minY * fit.height)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard let start = anchor ?? nearest(drag.startLocation, in: fit),
                          let end = nearest(drag.location, in: fit) else { return }
                    anchor = start
                    selected = min(start, end)...max(start, end)
                }
                .onEnded { _ in anchor = nil })
        }
    }

    private func nearest(_ location: CGPoint, in fit: CGRect) -> Int? {
        let point = CGPoint(x: (location.x - fit.minX) / fit.width, y: (location.y - fit.minY) / fit.height)
        func distance(_ box: CGRect) -> CGFloat {
            hypot(max(box.minX - point.x, 0, point.x - box.maxX), max(box.minY - point.y, 0, point.y - box.maxY))
        }
        return lines.min { distance($0.box) < distance($1.box) }?.id
    }
}
