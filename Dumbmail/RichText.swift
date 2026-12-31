import SwiftUI
import AppKit

/// Rich text composing (optional; plain text stays the default): bold, italic, underline, links,
/// bulleted and numbered lists, and quoted blocks. The editor keeps AppKit's attributed text; the
/// draft's `body` stays its plain-text version (so signatures, the send checks, and replies work
/// as before), and sending makes both an HTML part and that plain part (multipart/alternative).
///
/// The HTML is written here, not by AppKit's exporter (whose output is fonts and CSS for every
/// run): plain divs, <b>, <i>, <u>, <a>, <ul>/<ol>/<li>, and <blockquote>, which every mail app
/// shows the same way.

/// The rich text a draft holds. Immutable: the editor makes a new one on each change.
nonisolated final class RichText: @unchecked Sendable {
    let text: NSAttributedString
    init(_ text: NSAttributedString) { self.text = text.copy() as! NSAttributedString }

    /// Plain text styled as the editor writes, for switching a plain draft to rich.
    convenience init(plain: String) {
        self.init(NSAttributedString(string: plain, attributes: RichMail.baseAttributes))
    }
}

extension NSAttributedString.Key {
    /// A paragraph in a quoted block (<blockquote>): how deep (an Int, 1 for one level; a Bool
    /// true from before levels counts as 1).
    nonisolated static let dumbmailQuote = NSAttributedString.Key("DumbmailQuote")
}

nonisolated enum RichMail {
    static let baseFont = NSFont.systemFont(ofSize: 14)

    static var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: baseFont, .foregroundColor: NSColor.textColor]
    }

    // MARK: Reading the text paragraph by paragraph

    struct Paragraph {
        /// The paragraph's text without its list marker and line break.
        let content: NSAttributedString
        let list: NSTextList?
        /// How deeply it's quoted (0: not).
        let quoteLevel: Int
        var isQuote: Bool { quoteLevel > 0 }
    }

    static func quoteLevel(_ value: Any?) -> Int {
        if let level = value as? Int { return max(0, level) }
        return (value as? Bool) == true ? 1 : 0
    }

    /// TextKit keeps a list item's marker as text at the paragraph's start ("\t•\t", "\t3.\t").
    static func markerLength(in string: NSString, paragraph: NSRange, list: NSTextList?) -> Int {
        guard list != nil, paragraph.length > 0, string.character(at: paragraph.location) == 0x09 else { return 0 }
        let second = string.range(of: "\t", options: [], range: NSRange(location: paragraph.location + 1, length: paragraph.length - 1))
        return second.location == NSNotFound ? 0 : second.location + 1 - paragraph.location
    }

    static func paragraphs(of text: NSAttributedString) -> [Paragraph] {
        let string = text.string as NSString
        var result: [Paragraph] = []
        var location = 0
        while location < string.length {
            let range = string.paragraphRange(for: NSRange(location: location, length: 0))
            let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let list = style?.textLists.last
            let level = quoteLevel(text.attribute(.dumbmailQuote, at: range.location, effectiveRange: nil))
            var content = range
            let marker = markerLength(in: string, paragraph: range, list: list)
            content.location += marker
            content.length -= marker
            // Not the line break at its end.
            while content.length > 0, [0x0A, 0x0D, 0x2028, 0x2029].contains(string.character(at: content.location + content.length - 1)) {
                content.length -= 1
            }
            result.append(Paragraph(content: text.attributedSubstring(from: content), list: list, quoteLevel: level))
            location = range.location + range.length
        }
        return result
    }

    static func isOrdered(_ list: NSTextList) -> Bool {
        list.markerFormat != .disc && list.markerFormat != .circle && list.markerFormat != .square
            && list.markerFormat != .hyphen && list.markerFormat != .diamond && list.markerFormat != .box && list.markerFormat != .check
    }

    // MARK: HTML

    /// Marks HTML written here, so a draft reopens exactly (`fromOurHTML`).
    static let generator = "<meta name=\"generator\" content=\"Dumbmail\">"
    static let blockquoteOpen = "<blockquote style=\"margin:0 0 0 0.8ex;border-left:2px solid #ccc;padding-left:1ex;color:#555\">\n"

    static func html(from text: NSAttributedString) -> String {
        var body = ""
        var openQuote = 0
        var openList: NSTextList?
        func closeList() {
            if let list = openList { body += isOrdered(list) ? "</ol>\n" : "</ul>\n" }
            openList = nil
        }
        for paragraph in paragraphs(of: text) {
            if paragraph.quoteLevel != openQuote {
                closeList()
                while openQuote < paragraph.quoteLevel { body += blockquoteOpen; openQuote += 1 }
                while openQuote > paragraph.quoteLevel { body += "</blockquote>\n"; openQuote -= 1 }
            }
            if paragraph.list !== openList {
                closeList()
                if let list = paragraph.list {
                    body += isOrdered(list) ? "<ol>\n" : "<ul>\n"
                    openList = list
                }
            }
            let inline = inlineHTML(paragraph.content)
            if paragraph.list != nil {
                body += "<li>\(inline)</li>\n"
            } else {
                body += "<div>\(inline.isEmpty ? "<br>" : inline)</div>\n"
            }
        }
        closeList()
        while openQuote > 0 { body += "</blockquote>\n"; openQuote -= 1 }
        return "<html><head><meta charset=\"utf-8\">\(generator)</head><body>"
            + "<div style=\"font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:14px\">\n"
            + body + "</div></body></html>\n"
    }

    static func inlineHTML(_ text: NSAttributedString) -> String {
        var out = ""
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            var piece = escape((text.string as NSString).substring(with: range))
            let traits = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
            if ((attributes[.underlineStyle] as? Int) ?? 0) != 0 { piece = "<u>\(piece)</u>" }
            if traits.contains(.italic) { piece = "<i>\(piece)</i>" }
            if traits.contains(.bold) { piece = "<b>\(piece)</b>" }
            if let link = linkString(attributes[.link]) {
                piece = "<a href=\"\(escape(link))\">\(piece)</a>"
            }
            out += piece
        }
        return out
    }

    static func linkString(_ value: Any?) -> String? {
        if let url = value as? URL { return url.absoluteString }
        if let string = value as? String, !string.isEmpty { return string }
        return nil
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\u{2028}", with: "<br>")
            .replacingOccurrences(of: "\t", with: "&emsp;")
    }

    // MARK: Plain text (the other half of multipart/alternative, and the draft's body)

    static func plainText(from text: NSAttributedString) -> String {
        var lines: [String] = []
        var number = 0
        var currentList: NSTextList?
        for paragraph in paragraphs(of: text) {
            var line = ""
            paragraph.content.enumerateAttributes(in: NSRange(location: 0, length: paragraph.content.length)) { attributes, range, _ in
                let piece = (paragraph.content.string as NSString).substring(with: range)
                if let link = linkString(attributes[.link]), link != piece, "mailto:" + piece != link {
                    line += "\(piece) <\(link.hasPrefix("mailto:") ? String(link.dropFirst(7)) : link)>"
                } else {
                    line += piece
                }
            }
            line = line.replacingOccurrences(of: "\u{2028}", with: "\n")
            if let list = paragraph.list {
                if list !== currentList { number = 0; currentList = list }
                number += 1
                line = (isOrdered(list) ? "\(number). " : "- ") + line
            } else {
                currentList = nil
            }
            if paragraph.isQuote {
                let marks = String(repeating: ">", count: paragraph.quoteLevel)
                line = line.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? marks : marks + " " + $0 }.joined(separator: "\n")
            }
            lines.append(line)
        }
        // A trailing line break in the text is an empty last line in the plain version.
        if text.string.hasSuffix("\n") { lines.append("") }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Into rich text

extension RichMail {
    /// The paragraph style and colour for a quote `level` deep.
    static func quoteAttributes(_ level: Int) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.headIndent = CGFloat(18 * level)
        style.firstLineHeadIndent = CGFloat(18 * level)
        return [.dumbmailQuote: level, .paragraphStyle: style, .foregroundColor: NSColor.secondaryLabelColor]
    }

    /// A plain-text draft as rich text: quoted lines ("> ", ">> ") become quoted blocks, as
    /// deep as they were. `cursor` (UTF-16, in the plain text) is moved to the same place.
    static func fromPlain(_ text: String, cursor: Int?) -> (text: NSAttributedString, cursor: Int?) {
        let out = NSMutableAttributedString()
        var plainOffset = 0
        var newCursor = cursor
        let lines = text.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            // "> text", ">> text", "> > text": one level per ">".
            var level = 0
            var rest = Substring(line)
            while rest.first == ">" {
                level += 1
                rest = rest.dropFirst()
                if rest.first == " ", rest.dropFirst().first == ">" { rest = rest.dropFirst() }
            }
            if level > 0, rest.first == " " { rest = rest.dropFirst() }
            let prefix = line.utf16.count - rest.utf16.count
            if let cursor, cursor >= plainOffset, cursor <= plainOffset + line.utf16.count {
                newCursor = out.length + max(0, cursor - plainOffset - prefix)
            }
            var attributes = baseAttributes
            if level > 0 { attributes.merge(quoteAttributes(level)) { $1 } }
            out.append(NSAttributedString(string: String(rest) + (index < lines.count - 1 ? "\n" : ""), attributes: attributes))
            plainOffset += line.utf16.count + 1
        }
        return (out, newCursor)
    }

    /// `fromPlain`, with one stretch of the text (a reply's quote, a forward's message) put in as
    /// `block` instead of being converted, if it's still there exactly as `plain`. The cursor
    /// goes to the same place, or the start of the block if it was inside it.
    static func fromPlain(_ text: String, cursor: Int?, replacing plain: String,
                          with block: NSAttributedString) -> (text: NSAttributedString, cursor: Int?) {
        let string = text as NSString
        let range = plain.isEmpty ? NSRange(location: NSNotFound, length: 0) : string.range(of: plain)
        guard range.location != NSNotFound else { return fromPlain(text, cursor: cursor) }
        let end = range.location + range.length
        let head = fromPlain(string.substring(to: range.location), cursor: cursor.flatMap { $0 <= range.location ? $0 : nil })
        let tail = fromPlain(string.substring(from: end), cursor: cursor.flatMap { $0 >= end ? $0 - end : nil })
        let out = NSMutableAttributedString(attributedString: head.text)
        let blockStart = out.length
        out.append(block)
        let tailStart = out.length
        out.append(tail.text)
        var newCursor = head.cursor
        if let cursor {
            if cursor >= end, let inTail = tail.cursor { newCursor = tailStart + inTail }
            else if cursor > range.location, cursor < end { newCursor = blockStart }
        }
        return (out, newCursor)
    }

    /// The editor's font, bold and italic as asked.
    static func font(bold: Bool, italic: Bool) -> NSFont {
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        guard !traits.isEmpty else { return baseFont }
        return NSFont(descriptor: baseFont.fontDescriptor.withSymbolicTraits(traits), size: baseFont.pointSize) ?? baseFont
    }

    /// The paragraph style of a list item `quote` levels deep.
    static func listStyle(_ list: NSTextList, quote: Int) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.textLists = [list]
        style.headIndent = CGFloat(36 + 18 * quote)
        style.firstLineHeadIndent = CGFloat(18 * quote)
        style.tabStops = [NSTextTab(textAlignment: .natural, location: CGFloat(11 + 18 * quote)),
                          NSTextTab(textAlignment: .natural, location: CGFloat(36 + 18 * quote))]
        return style
    }

    /// Anyone's HTML (HTMLText.swift) as rich text in the editor's own terms: paragraphs,
    /// bold, italic, underline, links, lists, and quoted blocks, `quoteLevel` levels deeper
    /// than the HTML has them (1 for a reply's quote). The rest of its look (fonts, colours,
    /// layout tables, images) is left behind, as it would be in any reply.
    static func fromHTML(_ html: String, quoteLevel extra: Int = 0) -> NSAttributedString {
        let lines = HTMLText.lines(fromHTML: html)
        let out = NSMutableAttributedString()
        var lists: [Int: NSTextList] = [:]
        for (index, line) in lines.enumerated() {
            let start = out.length
            let quote = line.quote + extra
            var paragraph: [NSAttributedString.Key: Any] = [:]
            if quote > 0 { paragraph = quoteAttributes(quote) }
            if let item = line.item {
                let list = lists[item.list] ?? NSTextList(markerFormat: item.ordered ? .decimal : .disc, options: 0)
                lists[item.list] = list
                var marker = baseAttributes
                marker.merge(paragraph) { $1 }
                out.append(NSAttributedString(string: "\t\(list.marker(forItemNumber: item.ordered ? item.number : 1))\t", attributes: marker))
            }
            for run in line.runs where !run.text.isEmpty {
                var attributes = baseAttributes
                attributes[.font] = font(bold: run.bold, italic: run.italic)
                if run.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link.flatMap(URL.init(string:)) { attributes[.link] = link }
                attributes.merge(paragraph) { $1 }
                out.append(NSAttributedString(string: run.text, attributes: attributes))
            }
            if index < lines.count - 1 {
                var attributes = baseAttributes
                attributes.merge(paragraph) { $1 }
                out.append(NSAttributedString(string: "\n", attributes: attributes))
            }
            if let item = line.item, let list = lists[item.list], out.length > start {
                out.addAttribute(.paragraphStyle, value: listStyle(list, quote: quote),
                                 range: NSRange(location: start, length: out.length - start))
            }
        }
        return out
    }

    /// Rich text from HTML written here (it carries `generator`): exact, quotes and lists as
    /// they were. Nil for anyone else's HTML.
    static func fromOurHTML(_ html: String) -> NSAttributedString? {
        guard html.contains(generator) else { return nil }
        let out = NSMutableAttributedString()
        var bold = false, italic = false, underline = false
        var link: URL?
        var quote = 0
        var lists: [(list: NSTextList, number: Int)] = []
        var paragraphStart: Int?
        var inBody = false

        func attributes() -> [NSAttributedString.Key: Any] {
            var attributes: [NSAttributedString.Key: Any] = [.font: font(bold: bold, italic: italic), .foregroundColor: NSColor.textColor]
            if underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if let link { attributes[.link] = link }
            if quote > 0 { attributes.merge(quoteAttributes(quote)) { $1 } }
            return attributes
        }
        func startParagraph(listItem: Bool) {
            paragraphStart = out.length
            if listItem, var top = lists.popLast() {
                top.number += 1
                lists.append(top)
                out.append(NSAttributedString(string: "\t\(top.list.marker(forItemNumber: top.number))\t", attributes: attributes()))
            }
        }
        func endParagraph() {
            guard let start = paragraphStart else { return }
            out.append(NSAttributedString(string: "\n", attributes: attributes()))
            let range = NSRange(location: start, length: out.length - start)
            if let list = lists.last?.list {
                out.addAttribute(.paragraphStyle, value: listStyle(list, quote: quote), range: range)
            } else if quote > 0 {
                out.addAttributes(quoteAttributes(quote), range: range)
            }
            paragraphStart = nil
        }
        func text(_ raw: Substring) {
            guard inBody, paragraphStart != nil else { return }
            let decoded = decodeEntities(String(raw).replacingOccurrences(of: "\n", with: ""))
            if !decoded.isEmpty { out.append(NSAttributedString(string: decoded, attributes: attributes())) }
        }

        var index = html.startIndex
        while index < html.endIndex {
            guard let open = html[index...].firstIndex(of: "<") else { text(html[index...]); break }
            text(html[index..<open])
            guard let close = html[open...].firstIndex(of: ">") else { break }
            let tag = html[html.index(after: open)..<close]
            let name = tag.split(whereSeparator: { $0 == " " || $0 == "/" }).first.map { String($0).lowercased() } ?? ""
            let closing = tag.hasPrefix("/")
            let closingName = closing ? String(tag.dropFirst()).lowercased() : ""
            switch closing ? closingName : name {
            case "body": inBody = !closing
            case "div":
                if !closing && !tag.contains("style=") { startParagraph(listItem: false) }
                else if closing { endParagraph() }
            case "li": closing ? endParagraph() : startParagraph(listItem: true)
            case "ul", "ol":
                if closing { _ = lists.popLast() }
                else { lists.append((NSTextList(markerFormat: name == "ol" ? .decimal : .disc, options: 0), 0)) }
            case "blockquote": quote += closing ? -1 : 1; quote = max(0, quote)
            case "b", "strong": bold = !closing
            case "i", "em": italic = !closing
            case "u": underline = !closing
            case "a":
                if closing { link = nil }
                else if let href = tag.range(of: "href=\"") {
                    let value = tag[href.upperBound...].prefix { $0 != "\"" }
                    link = URL(string: decodeEntities(String(value)))
                }
            case "br":
                // An empty paragraph's <br> is the paragraph itself; elsewhere a line break.
                if let start = paragraphStart, out.length > start { out.append(NSAttributedString(string: "\u{2028}", attributes: attributes())) }
            default: break
            }
            index = html.index(after: close)
        }
        // The last paragraph's line break isn't part of the text.
        if out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&emsp;", with: "\t")
            .replacingOccurrences(of: "&nbsp;", with: "\u{00A0}").replacingOccurrences(of: "&#39;", with: "'")
        out = out.replacingOccurrences(of: "&amp;", with: "&")
        return out
    }
}

// MARK: - The editor

/// Formatting commands for the rich editor (the formatting bar and ⌘B, ⌘I, ⌘U, ⌘K).
@MainActor
final class RichTextController {
    weak var textView: NSTextView?

    private var selection: NSRange { textView?.selectedRange() ?? NSRange(location: 0, length: 0) }

    /// Runs an edit as one undoable change, and tells the delegate the text changed.
    private func edit(_ range: NSRange, _ change: (NSTextStorage) -> Void) {
        guard let textView, let storage = textView.textStorage, textView.shouldChangeText(in: range, replacementString: nil) else { return }
        storage.beginEditing()
        change(storage)
        storage.endEditing()
        textView.didChangeText()
    }

    // Bold and italic: on if any of the selection lacks it, else off.
    func toggleBold() { toggleTrait(.boldFontMask) }
    func toggleItalic() { toggleTrait(.italicFontMask) }

    private func toggleTrait(_ trait: NSFontTraitMask) {
        guard let textView else { return }
        let manager = NSFontManager.shared
        let range = selection
        if range.length == 0 {
            let font = (textView.typingAttributes[.font] as? NSFont) ?? RichMail.baseFont
            let has = manager.traits(of: font).contains(trait)
            textView.typingAttributes[.font] = has ? manager.convert(font, toNotHaveTrait: trait) : manager.convert(font, toHaveTrait: trait)
            return
        }
        guard let storage = textView.textStorage else { return }
        var allHave = true
        storage.enumerateAttribute(.font, in: range) { value, _, _ in
            if !manager.traits(of: (value as? NSFont) ?? RichMail.baseFont).contains(trait) { allHave = false }
        }
        edit(range) { storage in
            storage.enumerateAttribute(.font, in: range) { value, run, _ in
                let font = (value as? NSFont) ?? RichMail.baseFont
                storage.addAttribute(.font, value: allHave ? manager.convert(font, toNotHaveTrait: trait) : manager.convert(font, toHaveTrait: trait), range: run)
            }
        }
    }

    func toggleUnderline() {
        guard let textView else { return }
        let range = selection
        if range.length == 0 {
            let on = ((textView.typingAttributes[.underlineStyle] as? Int) ?? 0) != 0
            textView.typingAttributes[.underlineStyle] = on ? 0 : NSUnderlineStyle.single.rawValue
            return
        }
        var allOn = true
        textView.textStorage?.enumerateAttribute(.underlineStyle, in: range) { value, _, _ in
            if ((value as? Int) ?? 0) == 0 { allOn = false }
        }
        edit(range) { storage in
            if allOn { storage.removeAttribute(.underlineStyle, range: range) }
            else { storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
        }
    }

    /// The link on the selection, if there is one (for the Link sheet).
    var currentLink: String {
        guard let storage = textView?.textStorage, selection.location < storage.length else { return "" }
        return RichMail.linkString(storage.attribute(.link, at: selection.location, effectiveRange: nil)) ?? ""
    }

    /// Makes the selection a link to `address` (or, with nothing selected, puts the address in
    /// as a link). An empty address takes the link off.
    func setLink(_ address: String) {
        guard let textView else { return }
        var target = address.trimmingCharacters(in: .whitespaces)
        if !target.isEmpty, !target.contains(":") {
            target = target.contains("@") && !target.contains("/") ? "mailto:" + target : "https://" + target
        }
        let range = selection
        if range.length == 0 {
            guard !target.isEmpty, let url = URL(string: target) else { return }
            var attributes = textView.typingAttributes
            attributes[.link] = url
            let shown = target.hasPrefix("mailto:") ? String(target.dropFirst(7)) : address
            let inserted = NSAttributedString(string: shown, attributes: attributes)
            if textView.shouldChangeText(in: range, replacementString: shown) {
                textView.textStorage?.replaceCharacters(in: range, with: inserted)
                textView.didChangeText()
            }
            return
        }
        edit(range) { storage in
            if let url = URL(string: target), !target.isEmpty { storage.addAttribute(.link, value: url, range: range) }
            else { storage.removeAttribute(.link, range: range) }
        }
    }

    /// The paragraphs the selection touches.
    private var paragraphsRange: NSRange {
        guard let textView else { return NSRange(location: 0, length: 0) }
        return (textView.string as NSString).paragraphRange(for: selection)
    }

    /// Bulleted or numbered list: on for the selected paragraphs, or off if they're all in one
    /// of that kind already.
    func toggleList(ordered: Bool) {
        guard let textView, let storage = textView.textStorage else { return }
        let range = paragraphsRange
        let string = storage.string as NSString
        var paragraphRanges: [NSRange] = []
        var location = range.location
        repeat {
            let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
            paragraphRanges.append(paragraph)
            location = paragraph.location + paragraph.length
        } while location < range.location + range.length
        let lists = paragraphRanges.map { paragraph -> NSTextList? in
            guard paragraph.location < storage.length else { return nil }
            return (storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle)?.textLists.last
        }
        let removing = lists.allSatisfy { list in list.map { RichMail.isOrdered($0) == ordered } ?? false }
        let list = NSTextList(markerFormat: ordered ? .decimal : .disc, options: 0)
        edit(range) { storage in
            // From the end, so earlier ranges stay put as markers come and go.
            for (index, paragraph) in paragraphRanges.enumerated().reversed() {
                let style = ((paragraph.location < storage.length
                    ? storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
                    : nil) ?? NSParagraphStyle.default).mutableCopy() as! NSMutableParagraphStyle
                let oldMarker = RichMail.markerLength(in: storage.string as NSString, paragraph: paragraph, list: lists[index])
                if oldMarker > 0 { storage.deleteCharacters(in: NSRange(location: paragraph.location, length: oldMarker)) }
                if removing {
                    style.textLists = []
                    style.headIndent = 0
                    style.firstLineHeadIndent = 0
                } else {
                    style.textLists = [list]
                    style.headIndent = 36
                    style.firstLineHeadIndent = 0
                    style.tabStops = [NSTextTab(textAlignment: .natural, location: 11), NSTextTab(textAlignment: .natural, location: 36)]
                    let marker = "\t\(list.marker(forItemNumber: index + 1))\t"
                    let attributes = paragraph.location < storage.length
                        ? storage.attributes(at: paragraph.location, effectiveRange: nil) : textView.typingAttributes
                    storage.insert(NSAttributedString(string: marker, attributes: attributes), at: paragraph.location)
                }
                // The paragraph as it is now (its marker added or taken away).
                let now = (storage.string as NSString).paragraphRange(for: NSRange(location: paragraph.location, length: 0))
                if now.length > 0 { storage.addAttribute(.paragraphStyle, value: style.copy(), range: now) }
            }
        }
        var typing = textView.typingAttributes
        if let style = (storage.length > 0 ? storage.attribute(.paragraphStyle, at: min(textView.selectedRange().location, storage.length - 1), effectiveRange: nil) : nil) {
            typing[.paragraphStyle] = style
            textView.typingAttributes = typing
        }
    }

    /// Quoted block: on for the selected paragraphs, or off if they're all quoted already.
    func toggleQuote() {
        guard let textView, let storage = textView.textStorage else { return }
        let range = paragraphsRange
        var allQuoted = range.length > 0
        if range.length > 0 {
            storage.enumerateAttribute(.dumbmailQuote, in: range) { value, _, _ in
                if RichMail.quoteLevel(value) == 0 { allQuoted = false }
            }
        }
        edit(range) { storage in
            guard range.length > 0 else { return }
            storage.enumerateAttribute(.paragraphStyle, in: range) { value, run, _ in
                let style = ((value as? NSParagraphStyle) ?? .default).mutableCopy() as! NSMutableParagraphStyle
                style.headIndent = allQuoted ? (style.textLists.isEmpty ? 0 : 36) : style.headIndent + 18
                style.firstLineHeadIndent = allQuoted ? 0 : style.firstLineHeadIndent + 18
                storage.addAttribute(.paragraphStyle, value: style.copy(), range: run)
            }
            if allQuoted {
                storage.removeAttribute(.dumbmailQuote, range: range)
                storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: range)
            } else {
                storage.addAttribute(.dumbmailQuote, value: 1, range: range)
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
            }
        }
        textView.typingAttributes[.dumbmailQuote] = allQuoted ? nil : 1
    }

    /// Clear Formatting: the selection (or everything) back to plain text, links and lists too.
    func clearFormatting() {
        guard let textView, let storage = textView.textStorage else { return }
        let range = selection.length > 0 ? paragraphsRange : NSRange(location: 0, length: storage.length)
        guard range.length > 0 else { return }
        // Lists and quotes come back as text ("- ", "1. ", "> "), so nothing's lost.
        let plain = RichMail.plainText(from: storage.attributedSubstring(from: range))
        let replacement = NSAttributedString(string: plain + (range.location + range.length < storage.length ? "\n" : ""),
                                             attributes: RichMail.baseAttributes)
        if textView.shouldChangeText(in: range, replacementString: replacement.string) {
            storage.replaceCharacters(in: range, with: replacement)
            textView.didChangeText()
        }
        textView.typingAttributes = RichMail.baseAttributes
    }

    /// Swaps one bit of text for another (a signature, when From changes), keeping the rest.
    func replace(_ old: String, with new: NSAttributedString) -> Bool {
        guard let textView, let storage = textView.textStorage else { return false }
        let range = (storage.string as NSString).range(of: old)
        guard range.location != NSNotFound, textView.shouldChangeText(in: range, replacementString: new.string) else { return false }
        storage.replaceCharacters(in: range, with: new)
        textView.didChangeText()
        return true
    }
}

/// Compose's rich editor: an NSTextView with rich text on, writing to the draft's `rich` and,
/// as plain text, its `body`.
struct RichComposeTextView: NSViewRepresentable {
    @Binding var draft: Draft
    var controller: RichTextController
    var inserter: ComposeTextInserter?
    /// ⇧Tab: back up to the fields above (a text view would otherwise ignore it).
    var onBacktab: () -> Void = {}
    /// Takes the keyboard when it appears: in a reply, or on switching to rich text. Not when a
    /// new message starts in To.
    var takesFocus = true

    func makeCoordinator() -> Coordinator { Coordinator(draft: $draft) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        let textView = NSTextView(frame: .zero)
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.usesFontPanel = false
        textView.textContainerInset = NSSize(width: 10, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = true
        textView.isContinuousSpellCheckingEnabled = UserDefaults.standard.object(forKey: ComposeText.spellingWhileTypingKey) as? Bool ?? true
        textView.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                       .cursor: NSCursor.pointingHand]
        textView.typingAttributes = RichMail.baseAttributes
        let rich = draft.rich ?? RichText(plain: draft.body)
        textView.textStorage?.setAttributedString(rich.text)
        context.coordinator.shown = rich
        textView.delegate = context.coordinator
        context.coordinator.onBacktab = onBacktab
        controller.textView = textView
        inserter?.textView = textView
        scrollView.documentView = textView
        let start = min(max(draft.cursor ?? 0, 0), (rich.text.string as NSString).length)
        textView.setSelectedRange(NSRange(location: start, length: 0))
        if takesFocus { DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) } }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        // Changed from outside (switched to rich, say): show it.
        guard let textView = scrollView.documentView as? NSTextView, let rich = draft.rich,
              rich !== context.coordinator.shown else { return }
        let selection = textView.selectedRange()
        textView.textStorage?.setAttributedString(rich.text)
        context.coordinator.shown = rich
        textView.setSelectedRange(NSRange(location: min(selection.location, rich.text.length), length: 0))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var draft: Binding<Draft>
        /// The rich text last put in or taken out of the view.
        var shown: RichText?
        var onBacktab: () -> Void = {}
        init(draft: Binding<Draft>) { self.draft = draft }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertBacktab(_:)) else { return false }
            onBacktab()
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView, let storage = textView.textStorage else { return }
            let rich = RichText(storage)
            shown = rich
            draft.wrappedValue.rich = rich
            draft.wrappedValue.body = RichMail.plainText(from: storage)
            draft.wrappedValue.richVersion += 1
        }
    }
}

/// The formatting buttons, in Compose's toolbar while the text is rich.
struct RichFormatBar: View {
    let controller: RichTextController
    /// Goes up for Format ▸ Link… (⌘K from the menu), which asks as the button does.
    var linkRequests = 0
    @State private var isLinking = false
    @State private var link = ""

    var body: some View {
        HStack(spacing: 4) {
            Button { controller.toggleBold() } label: { Image(systemName: "bold") }
                .keyboardShortcut("b").help("Bold (⌘B)").accessibilityLabel("Bold")
            Button { controller.toggleItalic() } label: { Image(systemName: "italic") }
                .keyboardShortcut("i").help("Italic (⌘I)").accessibilityLabel("Italic")
            Button { controller.toggleUnderline() } label: { Image(systemName: "underline") }
                .keyboardShortcut("u").help("Underline (⌘U)").accessibilityLabel("Underline")
            Divider().frame(height: 16)
            Button {
                link = controller.currentLink
                isLinking = true
            } label: { Image(systemName: "link") }
                .keyboardShortcut("k").help("Link (⌘K): make the selection a link, or put in an address").accessibilityLabel("Link")
            Divider().frame(height: 16)
            Button { controller.toggleList(ordered: false) } label: { Image(systemName: "list.bullet") }
                .help("Bulleted list").accessibilityLabel("Bulleted List")
            Button { controller.toggleList(ordered: true) } label: { Image(systemName: "list.number") }
                .help("Numbered list").accessibilityLabel("Numbered List")
            Button { controller.toggleQuote() } label: { Image(systemName: "text.quote") }
                .keyboardShortcut("'", modifiers: .command).help("Quoted block (⌘')").accessibilityLabel("Quoted Block")
            Divider().frame(height: 16)
            Button { controller.clearFormatting() } label: { Image(systemName: "eraser") }
                .help("Clear formatting from the selection (or everything)").accessibilityLabel("Clear Formatting")
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .onChange(of: linkRequests) { _, _ in
            link = controller.currentLink
            isLinking = true
        }
        .alert("Link", isPresented: $isLinking) {
            TextField("https://example.com or name@example.com", text: $link)
            Button("Link") { controller.setLink(link) }
            Button("Remove Link") { controller.setLink("") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Where the selected text links to. With nothing selected, the address goes in as a link.")
        }
    }
}

// MARK: - A small rich editor (Settings ▸ Identities: the rich signature)

/// A rich text field: the formatting bar's commands work in it as in Compose.
struct RichEditorView: NSViewRepresentable {
    @Binding var text: NSAttributedString
    var controller: RichTextController

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        let textView = scrollView.documentView as! NSTextView
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFontPanel = false
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.typingAttributes = RichMail.baseAttributes
        textView.textStorage?.setAttributedString(text)
        textView.delegate = context.coordinator
        controller.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {}

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<NSAttributedString>
        init(text: Binding<NSAttributedString>) { self.text = text }
        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView, let storage = textView.textStorage else { return }
            text.wrappedValue = storage.copy() as! NSAttributedString
        }
    }
}
