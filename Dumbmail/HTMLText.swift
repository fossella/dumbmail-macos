import Foundation

/// Anyone's HTML mail as lines of text, the way a browser would lay it out, in the few terms
/// Dumbmail writes in: paragraphs, bold, italic, underline, links, list items, and quoted
/// blocks. Used for the plain version of mail that has only HTML (reading it as text, search,
/// plain replies and forwards) and, through `RichMail.fromHTML`, for quoting it in rich text.
///
/// Nothing is rendered or loaded (no WebKit, no images), so remote content and scripts can't
/// run. What a browser wouldn't show isn't kept: scripts, styles, the head, comments (Outlook's
/// conditional ones too), and elements hidden by `hidden` or their style (newsletters' preview
/// text). Whitespace is collapsed as a browser does, entities are decoded, and invisible
/// padding characters are dropped.
nonisolated enum HTMLText {
    struct Run: Equatable {
        var text: String
        var bold = false
        var italic = false
        var underline = false
        /// http, https, or mailto only.
        var link: String?

        func sameStyle(as other: Run) -> Bool {
            bold == other.bold && italic == other.italic && underline == other.underline && link == other.link
        }
    }

    /// A list item's first line: which list (lines with the same `list` belong together),
    /// whether it's numbered, and its number.
    struct Item: Equatable {
        let list: Int
        let ordered: Bool
        let number: Int
    }

    struct Line {
        var runs: [Run] = []
        /// How deeply it's quoted (blockquote), 0 for not.
        var quote = 0
        var item: Item?
        var text: String { runs.map(\.text).joined() }
        var isEmpty: Bool { runs.allSatisfy { $0.text.isEmpty } }
    }

    // MARK: Plain text

    /// The HTML as plain text: list items as "- " and "1. ", quoted blocks as "> ", one empty
    /// line between paragraphs. Links' addresses are left out (newsletters' tracking links
    /// would bury the text) unless `links`, which writes them after the text as "text <url>".
    static func plainText(fromHTML html: String, links: Bool = false) -> String {
        plainText(lines(fromHTML: html), links: links)
    }

    static func plainText(_ lines: [Line], links: Bool = false) -> String {
        var out: [String] = []
        for line in lines {
            var text = ""
            for run in line.runs {
                text += run.text
                if links, let link = run.link {
                    let shown = link.hasPrefix("mailto:") ? String(link.dropFirst(7)) : link
                    if shown != run.text.trimmingCharacters(in: .whitespaces) { text += " <\(shown)>" }
                }
            }
            var parts = text.components(separatedBy: "\u{2028}")
            if let item = line.item {
                let marker = item.ordered ? "\(item.number). " : "- "
                parts[0] = marker + parts[0]
                for index in parts.indices.dropFirst() { parts[index] = String(repeating: " ", count: marker.count) + parts[index] }
            }
            if line.quote > 0 {
                let marks = String(repeating: ">", count: line.quote)
                parts = parts.map { $0.isEmpty ? marks : marks + " " + $0 }
            }
            out.append(contentsOf: parts)
        }
        return out.joined(separator: "\n")
    }

    // MARK: Reading the HTML

    private struct Element {
        let name: String
        var hidden = false
        var bold = false
        var italic = false
        var underline = false
        /// The link before this one (restored when it closes); nil if this isn't a link.
        var outerLink: String??
        var quote = false
        var pre = false
        var list = false
        var item = false
        /// The line break it leaves behind when it closes (0, 1, or 2 for an empty line).
        var breakAfter = 0
    }

    private struct ListState {
        let id: Int
        let ordered: Bool
        var count: Int
    }

    /// What's being written: the finished lines, the one in progress, and the break owed
    /// before the next text (so breaks never pile up, start the text, or end it).
    private struct Builder {
        var lines: [Line] = []
        var current: Line?
        /// 0: none; 1: a new line; 2: an empty line between.
        var pending = 0
        /// Whitespace since the last character, owed as one space if more text follows on the line.
        var space = false

        mutating func breakLine(_ kind: Int) {
            guard current != nil || !lines.isEmpty else { return }
            pending = max(pending, kind)
        }

        /// A <br>: a new line, or an empty line if one was already owed.
        mutating func lineBreak() {
            guard current != nil || !lines.isEmpty else { return }
            pending = pending >= 1 ? 2 : 1
        }

        mutating func startLine(quote: Int, item: inout Item?) {
            if let current { lines.append(current) }
            if pending == 2, let last = lines.last, !last.isEmpty {
                lines.append(Line(quote: min(last.quote, quote)))
            }
            current = Line(quote: quote, item: item)
            item = nil
            pending = 0
            space = false
        }

        mutating func append(_ character: Character, style: Run, quote: Int, item: inout Item?) {
            if current == nil || pending > 0 || current!.quote != quote {
                startLine(quote: quote, item: &item)
            } else if space, !current!.isEmpty, let last = current!.runs.last {
                // The space carries only what's on both sides of it (no bold space before a
                // bold word, no link spilling onto it).
                var between = Run(text: "")
                between.bold = last.bold && style.bold
                between.italic = last.italic && style.italic
                between.underline = last.underline && style.underline
                between.link = last.link == style.link ? style.link : nil
                add(" ", style: between)
            }
            space = false
            add(character, style: style)
        }

        private mutating func add(_ character: Character, style: Run) {
            if let last = current!.runs.last, last.sameStyle(as: style) {
                current!.runs[current!.runs.count - 1].text.append(character)
            } else {
                var run = style
                run.text = String(character)
                current!.runs.append(run)
            }
        }

        mutating func finish() -> [Line] {
            if let current { lines.append(current) }
            current = nil
            while let last = lines.last, last.isEmpty { lines.removeLast() }
            return lines
        }
    }

    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
        "source", "track", "wbr", "basefont", "frame", "keygen",
    ]
    /// Their content is never text on the page.
    private static let rawTextElements: Set<String> = ["script", "style", "title", "textarea", "xmp", "noscript", "iframe", "noembed", "noframes"]
    /// Never shown, contents and all.
    private static let invisibleElements: Set<String> = [
        "head", "template", "svg", "math", "object", "xml", "select", "map", "audio", "video", "canvas", "datalist",
    ]
    /// An empty line before and after.
    private static let paragraphElements: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "dl", "pre", "figure", "hr",
    ]
    /// A new line before and after.
    private static let lineElements: Set<String> = [
        "div", "tr", "li", "dt", "dd", "table", "section", "article", "header", "footer", "center",
        "address", "nav", "main", "aside", "form", "caption", "fieldset", "details", "summary",
        "blockquote", "legend", "figcaption", "body", "html",
    ]
    /// Opening one of these closes an open one of the same name, back to its container.
    private static let implicitlyClosed: [String: Set<String>] = [
        "li": ["ul", "ol"], "dt": ["dl"], "dd": ["dl"], "tr": ["table", "tbody", "thead", "tfoot"],
        "td": ["tr", "table"], "th": ["tr", "table"], "p": ["div", "td", "th", "li", "blockquote", "body", "table"],
        "option": ["select"],
    ]

    static func lines(fromHTML html: String) -> [Line] {
        let bytes = Array(html.utf8)
        let count = bytes.count
        var builder = Builder()
        var stack: [Element] = []
        var lists: [ListState] = []
        var nextListID = 0
        var pendingItem: Item?
        var hidden = 0, bold = 0, italic = 0, underline = 0, quote = 0, pre = 0
        var link: String?

        func style() -> Run {
            Run(text: "", bold: bold > 0, italic: italic > 0, underline: underline > 0, link: link)
        }

        func text(_ raw: String) {
            guard hidden == 0, !raw.isEmpty else { return }
            // Invisible characters go first, as scalars: a zero-width joiner is part of the
            // letter before it as a Character.
            let decoded = String(String.UnicodeScalarView(decodeEntities(raw).unicodeScalars.filter { !isInvisible($0) }))
            let run = style()
            for character in decoded {
                if pre > 0 {
                    if character == "\n" || character == "\r\n" { builder.lineBreak(); continue }
                    if character == "\r" { continue }
                    if character == " " || character == "\t" {
                        // Kept as it is, even at the start of a line.
                        builder.space = false
                        builder.append(character == "\t" ? " " : character, style: run, quote: quote, item: &pendingItem)
                        continue
                    }
                } else if isWhitespace(character) {
                    builder.space = true
                    continue
                }
                builder.append(character, style: run, quote: quote, item: &pendingItem)
            }
        }

        func undo(_ element: Element) {
            if element.hidden { hidden -= 1 }
            if element.bold { bold -= 1 }
            if element.italic { italic -= 1 }
            if element.underline { underline -= 1 }
            if let outer = element.outerLink { link = outer }
            if element.quote { quote -= 1 }
            if element.pre { pre -= 1 }
            if element.list { _ = lists.popLast() }
            if element.item { pendingItem = nil }
            if element.breakAfter > 0 { builder.breakLine(element.breakAfter) }
        }

        /// Closes the latest open element named `name` and everything opened inside it.
        @discardableResult
        func close(_ name: String, within boundary: Set<String>? = nil) -> Bool {
            var index = stack.count - 1
            while index >= 0 {
                if stack[index].name == name { break }
                if let boundary, boundary.contains(stack[index].name) { return false }
                index -= 1
            }
            guard index >= 0 else { return false }
            while stack.count > index { undo(stack.removeLast()) }
            return true
        }

        func open(_ name: String, attributes: [String: String], selfClosing: Bool) {
            if name == "body" { close("head") }
            if let boundary = implicitlyClosed[name] { close(name, within: boundary) }
            let inList = !lists.isEmpty
            let blockBreak = paragraphElements.contains(name) ? (inList || name == "hr" ? 1 : 2)
                : lineElements.contains(name) ? 1 : 0
            switch name {
            case "br":
                if hidden == 0 {
                    // Inside a list item, a line break stays in the item.
                    if stack.contains(where: \.item), builder.current?.isEmpty == false, builder.pending == 0 {
                        builder.space = false
                        builder.append("\u{2028}", style: style(), quote: quote, item: &pendingItem)
                    } else {
                        builder.lineBreak()
                    }
                }
                return
            case "td", "th":
                if builder.current?.isEmpty == false { builder.space = true }
            default:
                break
            }
            if blockBreak > 0, hidden == 0 { builder.breakLine(blockBreak) }
            if voidElements.contains(name) || selfClosing { return }

            var element = Element(name: name, breakAfter: blockBreak)
            if invisibleElements.contains(name) || isHidden(attributes) {
                element.hidden = true
                hidden += 1
            }
            switch name {
            case "b", "strong", "h1", "h2", "h3", "h4", "h5", "h6", "th":
                element.bold = true; bold += 1
            case "i", "em", "cite", "var", "dfn":
                element.italic = true; italic += 1
            case "u", "ins":
                element.underline = true; underline += 1
            case "a":
                if let href = attributes["href"].map({ decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) }),
                   let scheme = href.split(separator: ":", maxSplits: 1).first?.lowercased(),
                   ["http", "https", "mailto"].contains(scheme) {
                    element.outerLink = .some(link)
                    link = href
                }
            case "blockquote":
                element.quote = true; quote += 1
            case "pre":
                element.pre = true; pre += 1
            case "ul", "ol":
                element.list = true
                let start = name == "ol" ? (attributes["start"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 1) : 1
                lists.append(ListState(id: nextListID, ordered: name == "ol", count: start - 1))
                nextListID += 1
            case "li":
                element.item = true
                if lists.isEmpty {
                    // An item outside any list: a list of its own.
                    lists.append(ListState(id: nextListID, ordered: false, count: 0))
                    nextListID += 1
                    element.list = true
                }
                lists[lists.count - 1].count += 1
                let list = lists[lists.count - 1]
                pendingItem = Item(list: list.id, ordered: list.ordered, number: list.count)
            default:
                break
            }
            stack.append(element)
        }

        var index = 0
        var textStart = 0
        func flushText(upTo end: Int) {
            if end > textStart { text(String(decoding: bytes[textStart..<end], as: UTF8.self)) }
        }

        while index < count {
            guard bytes[index] == UInt8(ascii: "<"), index + 1 < count else { index += 1; continue }
            let next = bytes[index + 1]
            // Comments, including Outlook's <!--[if mso]> … <![endif]-->.
            if next == UInt8(ascii: "!"), matches(bytes, at: index, "<!--") {
                flushText(upTo: index)
                index = find(bytes, "-->", from: index + 4).map { $0 + 3 } ?? count
                textStart = index
                continue
            }
            // <!DOCTYPE …>, <![CDATA[…]]>, <![endif]>, <?xml …?>.
            if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") {
                flushText(upTo: index)
                index = find(bytes, ">", from: index + 2).map { $0 + 1 } ?? count
                textStart = index
                continue
            }
            let closing = next == UInt8(ascii: "/")
            var nameEnd = index + (closing ? 2 : 1)
            let nameStart = nameEnd
            while nameEnd < count, isNameByte(bytes[nameEnd]) { nameEnd += 1 }
            // Not a tag ("a < b"): it's text.
            guard nameEnd > nameStart, isLetter(bytes[nameStart]) else { index += 1; continue }
            flushText(upTo: index)
            let name = String(decoding: bytes[nameStart..<nameEnd], as: UTF8.self).lowercased()
            let tagEnd = endOfTag(bytes, from: nameEnd)
            let inside = bytes[nameEnd..<min(tagEnd, count)]
            index = min(tagEnd + 1, count)
            textStart = index
            if closing {
                if name == "br" { open("br", attributes: [:], selfClosing: true) }
                else if name == "p", !stack.contains(where: { $0.name == "p" }) { builder.breakLine(2) }
                else { close(name) }
                continue
            }
            let selfClosing = inside.last == UInt8(ascii: "/")
            if rawTextElements.contains(name) {
                // Everything up to its end tag is skipped.
                index = endOfRawText(bytes, name: name, from: index)
                textStart = index
                continue
            }
            open(name, attributes: parseAttributes(inside), selfClosing: selfClosing)
        }
        flushText(upTo: count)
        return builder.finish()
    }

    // MARK: Pieces

    private static func isLetter(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        isLetter(byte) || (byte >= 0x30 && byte <= 0x39) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "_")
    }

    private static func matches(_ bytes: [UInt8], at index: Int, _ text: String) -> Bool {
        let pattern = Array(text.utf8)
        guard index + pattern.count <= bytes.count else { return false }
        for offset in pattern.indices where bytes[index + offset] != pattern[offset] { return false }
        return true
    }

    private static func find(_ bytes: [UInt8], _ text: String, from start: Int) -> Int? {
        let pattern = Array(text.utf8)
        guard let first = pattern.first else { return nil }
        var index = start
        while index + pattern.count <= bytes.count {
            if bytes[index] == first, matches(bytes, at: index, text) { return index }
            index += 1
        }
        return nil
    }

    /// The ">" that ends a tag, skipping any inside quoted attribute values.
    private static func endOfTag(_ bytes: [UInt8], from start: Int) -> Int {
        var index = start
        var quote: UInt8?
        while index < bytes.count {
            let byte = bytes[index]
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                // Only a quote that starts a value (after "="), so a stray one can't swallow the page.
                var before = index - 1
                while before >= start, bytes[before] == 0x20 || bytes[before] == 0x09 || bytes[before] == 0x0A || bytes[before] == 0x0D { before -= 1 }
                if before >= start, bytes[before] == UInt8(ascii: "=") { quote = byte }
            } else if byte == UInt8(ascii: ">") {
                return index
            }
            index += 1
        }
        return bytes.count
    }

    /// Just past `</name …>`, or the end if it never comes.
    private static func endOfRawText(_ bytes: [UInt8], name: String, from start: Int) -> Int {
        let pattern = Array(("</" + name).utf8)
        var index = start
        while index + pattern.count <= bytes.count {
            if bytes[index] == UInt8(ascii: "<"), bytes[index + 1] == UInt8(ascii: "/") {
                var same = true
                for offset in 2..<pattern.count where bytes[index + offset] | 0x20 != pattern[offset] { same = false; break }
                if same {
                    return find(bytes, ">", from: index + pattern.count).map { $0 + 1 } ?? bytes.count
                }
            }
            index += 1
        }
        return bytes.count
    }

    /// Attribute names (lowercased) and values (as written; entities still in).
    static func parseAttributes(_ bytes: ArraySlice<UInt8>) -> [String: String] {
        var result: [String: String] = [:]
        var index = bytes.startIndex
        let end = bytes.endIndex
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C || byte == UInt8(ascii: "/") }
        while index < end {
            while index < end, isSpace(bytes[index]) { index += 1 }
            let nameStart = index
            while index < end, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: "=") { index += 1 }
            guard index > nameStart else { index += 1; continue }
            let name = String(decoding: bytes[nameStart..<index], as: UTF8.self).lowercased()
            while index < end, bytes[index] == 0x20 || bytes[index] == 0x09 || bytes[index] == 0x0A || bytes[index] == 0x0D { index += 1 }
            var value = ""
            if index < end, bytes[index] == UInt8(ascii: "=") {
                index += 1
                while index < end, bytes[index] == 0x20 || bytes[index] == 0x09 || bytes[index] == 0x0A || bytes[index] == 0x0D { index += 1 }
                if index < end, bytes[index] == UInt8(ascii: "\"") || bytes[index] == UInt8(ascii: "'") {
                    let quote = bytes[index]
                    index += 1
                    let valueStart = index
                    while index < end, bytes[index] != quote { index += 1 }
                    value = String(decoding: bytes[valueStart..<index], as: UTF8.self)
                    if index < end { index += 1 }
                } else {
                    let valueStart = index
                    while index < end, !(bytes[index] == 0x20 || bytes[index] == 0x09 || bytes[index] == 0x0A || bytes[index] == 0x0D) { index += 1 }
                    value = String(decoding: bytes[valueStart..<index], as: UTF8.self)
                }
            }
            if result[name] == nil { result[name] = value }
        }
        return result
    }

    /// Hidden by the `hidden` attribute or its style (`display:none`, `visibility:hidden`,
    /// Outlook's `mso-hide:all`, or a zero height with the overflow hidden: newsletters'
    /// preview text).
    static func isHidden(_ attributes: [String: String]) -> Bool {
        if attributes["hidden"] != nil { return true }
        guard let raw = attributes["style"] else { return false }
        let style = squeezed(raw)
        return style.contains("display:none") || style.contains("visibility:hidden") || style.contains("mso-hide:all")
            || ((style.contains("max-height:0;") || style.contains("max-height:0px") || style.hasSuffix("max-height:0"))
                && style.contains("overflow:hidden"))
    }

    private static func squeezed(_ style: String) -> String {
        String(style.lowercased().unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
            .replacingOccurrences(of: "!important", with: "")
    }

    /// Collapsed like a space (no-break spaces too: in mail they're padding, not layout).
    static func isWhitespace(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else {
            return character == "\r\n"
        }
        switch scalar.value {
        case 0x20, 0x09, 0x0A, 0x0D, 0x0C, 0xA0, 0x2000...0x200A, 0x202F, 0x205F, 0x3000, 0x2800: return true
        default: return false
        }
    }

    /// Zero-width and other invisible characters, which newsletters pad their preview text with.
    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200B...0x200F, 0x2060...0x2064, 0xFEFF, 0x00AD, 0x034F, 0x061C, 0x180E: return true
        default: return false
        }
    }

    // MARK: Entities

    /// `&amp;`, `&#8217;`, `&#x2019;`, and the named ones mail uses.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        out.reserveCapacity(text.utf8.count)
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            guard character == "&" else { out.append(character); index = text.index(after: index); continue }
            // At most 32 characters to the ";".
            var end = text.index(after: index)
            var length = 0
            while end < text.endIndex, text[end] != ";", text[end] != "&", length < 32, !text[end].isWhitespace {
                end = text.index(after: end)
                length += 1
            }
            if end < text.endIndex, text[end] == ";", let decoded = entity(String(text[text.index(after: index)..<end])) {
                out += decoded
                index = text.index(after: end)
            } else {
                out.append("&")
                index = text.index(after: index)
            }
        }
        return out
    }

    private static func entity(_ name: String) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
            guard let value else { return nil }
            // Windows-1252's 0x80–0x9F, which old mail writes as if they were Unicode.
            if let mapped = windows1252[value] { return String(mapped) }
            guard value != 0, let scalar = Unicode.Scalar(value) else { return "\u{FFFD}" }
            return String(Character(scalar))
        }
        return namedEntities[name].map(String.init)
    }

    private static let windows1252: [UInt32: Character] = [
        0x80: "€", 0x82: "‚", 0x83: "ƒ", 0x84: "„", 0x85: "…", 0x86: "†", 0x87: "‡", 0x88: "ˆ", 0x89: "‰",
        0x8A: "Š", 0x8B: "‹", 0x8C: "Œ", 0x8E: "Ž", 0x91: "‘", 0x92: "’", 0x93: "“", 0x94: "”", 0x95: "•",
        0x96: "–", 0x97: "—", 0x98: "˜", 0x99: "™", 0x9A: "š", 0x9B: "›", 0x9C: "œ", 0x9E: "ž", 0x9F: "Ÿ",
    ]

    private static let namedEntities: [String: Character] = {
        var table: [String: Character] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
            "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwnj": "\u{200C}", "zwj": "\u{200D}",
            "lrm": "\u{200E}", "rlm": "\u{200F}", "shy": "\u{00AD}",
            "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–", "minus": "−",
            "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”", "bdquo": "„",
            "laquo": "«", "raquo": "»", "lsaquo": "‹", "rsaquo": "›", "bull": "•", "middot": "·",
            "deg": "°", "plusmn": "±", "times": "×", "divide": "÷", "frac12": "½", "frac14": "¼", "frac34": "¾",
            "sup1": "¹", "sup2": "²", "sup3": "³", "micro": "µ", "permil": "‰",
            "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "curren": "¤", "sect": "§", "para": "¶",
            "dagger": "†", "Dagger": "‡", "prime": "′", "Prime": "″", "iexcl": "¡", "iquest": "¿",
            "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓", "harr": "↔", "rArr": "⇒", "lArr": "⇐",
            "hearts": "♥", "spades": "♠", "clubs": "♣", "diams": "♦", "star": "☆", "check": "✓",
            "ordf": "ª", "ordm": "º", "not": "¬", "macr": "¯", "acute": "´", "cedil": "¸", "uml": "¨",
            "szlig": "ß", "aelig": "æ", "AElig": "Æ", "oelig": "œ", "OElig": "Œ", "oslash": "ø", "Oslash": "Ø",
            "aring": "å", "Aring": "Å", "ccedil": "ç", "Ccedil": "Ç", "eth": "ð", "ETH": "Ð",
            "thorn": "þ", "THORN": "Þ", "yuml": "ÿ", "Yuml": "Ÿ", "scaron": "š", "Scaron": "Š",
            "zcaron": "ž", "Zcaron": "Ž", "fnof": "ƒ", "circ": "ˆ", "tilde": "˜", "infin": "∞",
            "ne": "≠", "le": "≤", "ge": "≥", "asymp": "≈", "alpha": "α", "beta": "β", "pi": "π", "mu": "μ",
        ]
        // Accented letters: &eacute; &Agrave; &ouml; &acirc; &ntilde; …
        let accents: [(String, String, String)] = [
            ("grave", "aeiouAEIOU", "àèìòùÀÈÌÒÙ"),
            ("acute", "aeiouyAEIOUY", "áéíóúýÁÉÍÓÚÝ"),
            ("circ", "aeiouAEIOU", "âêîôûÂÊÎÔÛ"),
            ("uml", "aeiouAEIOU", "äëïöüÄËÏÖÜ"),
            ("tilde", "anoANO", "ãñõÃÑÕ"),
        ]
        for (suffix, letters, accented) in accents {
            for (letter, character) in zip(letters, accented) { table["\(letter)\(suffix)"] = character }
        }
        return table
    }()
}
