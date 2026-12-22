import AppKit
import UniformTypeIdentifiers

/// Your quotes laid out as a small book (A5, one PDF page per page): a cloth
/// cover, then each book's quotes with their pages, to print or give away.
enum QuoteBookPDF {
    static let page = CGRect(x: 0, y: 0, width: 419.5, height: 595.3)
    /// Where the text goes.
    static let area = CGRect(x: 54, y: 62, width: page.width - 108, height: page.height - 124)

    private struct Block {
        let text: NSAttributedString
        /// Space above, except at the top of a page.
        let before: CGFloat
        /// A heading: never the last thing on a page.
        var leads = false
    }

    static func data(_ books: [QuoteBook], theme: String?, owner: String) -> Data {
        let data = NSMutableData()
        var box = page
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box,
                                      [kCGPDFContextTitle: String(localized: "Quotes"), kCGPDFContextAuthor: owner] as CFDictionary)
        else { return Data() }
        cover(context, theme: theme, owner: owner)

        var number = 0, y = CGFloat(0)       // what's left on the page, from the foot of `area`
        func turnPage() {
            if number > 0 { context.endPDFPage() }
            number += 1
            context.beginPDFPage(nil)
            draw(line("\(number)", 9, .regular, 0.45, centred: true), in: CGRect(x: area.minX, y: 30, width: area.width, height: 14), context)
            y = area.height
        }
        turnPage()
        let blocks = blocks(books)
        for (index, block) in blocks.enumerated() {
            var rest = block.text
            let height = self.height(rest)
            let before = y == area.height ? 0 : block.before
            // A heading takes at least the start of its quote along.
            let needed = block.leads && index + 1 < blocks.count
                ? height + blocks[index + 1].before + min(self.height(blocks[index + 1].text), 60) : height
            if before + needed > y, y < area.height, needed < area.height * 0.6 || y - before < 90 {
                turnPage()
            } else {
                y -= before
            }
            while rest.length > 0 {
                let frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: y)
                let drawn = draw(rest, in: frame, context)
                if drawn >= rest.length || drawn == 0 {
                    y -= self.height(rest)
                    break
                }
                rest = rest.attributedSubstring(from: NSRange(location: drawn, length: rest.length - drawn))
                turnPage()
            }
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    private static func blocks(_ books: [QuoteBook]) -> [Block] {
        books.filter { !$0.quotes.isEmpty }.flatMap { book -> [Block] in
            let heading = NSMutableAttributedString(attributedString: line(book.title, 15, .semibold, 0))
            if !book.author.isEmpty { heading.append(line("\n" + book.author, 10.5, .regular, 0.4)) }
            return [Block(text: heading, before: 34, leads: true)] + book.quotes.map { quote in
                let text = NSMutableAttributedString(attributedString: line(quote.text, 11.5, .regular, 0, spacing: 4))
                if let page = quote.detail.pageLabel { text.append(line("\n" + page, 9, .regular, 0.45, right: true)) }
                return Block(text: text, before: 18)
            }
        }
    }

    private static func cover(_ context: CGContext, theme: String?, owner: String) {
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(srgbRed: 0.47, green: 0.13, blue: 0.13, alpha: 1))
        context.fill(page)
        context.setStrokeColor(CGColor(srgbRed: 0.97, green: 0.94, blue: 0.88, alpha: 0.5))
        context.stroke(page.insetBy(dx: 24, dy: 24), width: 0.75)
        func text(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, y: CGFloat) {
            draw(line(text, size, weight, nil, centred: true), in: CGRect(x: 48, y: y, width: page.width - 96, height: size * 2.8), context)
        }
        text(String(localized: "Quotes"), 34, .semibold, y: page.height * 0.56)
        if let theme { text(theme, 16, .regular, y: page.height * 0.52) }
        text(owner, 12, .regular, y: 48)
        context.endPDFPage()
    }

    /// `grey` from 0 (ink) to 1; nil is the cover's lettering.
    private static func line(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ grey: CGFloat?, spacing: CGFloat = 1.5,
                             centred: Bool = false, right: Bool = false) -> NSAttributedString {
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        let font = system.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? system
        let style = NSMutableParagraphStyle()
        style.lineSpacing = spacing
        style.alignment = centred ? .center : right ? .right : .natural
        style.hyphenationFactor = 0.9
        return NSAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: style,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                grey.map { CGColor(gray: $0, alpha: 1) } ?? CGColor(srgbRed: 0.97, green: 0.94, blue: 0.88, alpha: 1)])
    }

    private static func height(_ text: NSAttributedString) -> CGFloat {
        let setter = CTFramesetterCreateWithAttributedString(text)
        return CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: area.width, height: .greatestFiniteMagnitude), nil)
            .height.rounded(.up) + 1
    }

    /// Draws from the top of `rect` and returns how many characters fitted.
    @discardableResult
    private static func draw(_ text: NSAttributedString, in rect: CGRect, _ context: CGContext) -> Int {
        let setter = CTFramesetterCreateWithAttributedString(text)
        let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: rect, transform: nil), nil)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        return CTFrameGetVisibleStringRange(frame).length
    }
}

extension LibraryModel {
    /// Asks where to save the book of quotes, then opens it.
    func saveQuoteBook(_ books: [QuoteBook], theme: String?) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ([String(localized: "Quotes"), theme].compactMap { $0 }.joined(separator: " - ")) + ".pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try QuoteBookPDF.data(books, theme: theme, owner: NSFullUserName()).write(to: url, options: .atomic)
            NSWorkspace.shared.open(url)
        } catch {
            status = Status(text: String(localized: "Couldn’t save the export: \(error.localizedDescription)"), isError: true)
        }
    }
}
