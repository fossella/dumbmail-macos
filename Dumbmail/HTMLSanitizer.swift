import Foundation

/// Takes out of a message's HTML everything that could run code or act on its own, before it's
/// shown (`HTMLPage.make`). One layer of several: the page's JavaScript is also off in WebKit,
/// its Content-Security-Policy allows no scripts, frames or forms, and it can't navigate. What
/// goes:
/// - script, frames, object, embed, applet, base, meta, and everything inside them;
/// - form controls (form, input, button, select, textarea), keeping their text;
/// - every event-handler attribute (on…), and srcdoc;
/// - a link or source whose scheme is javascript:, vbscript: or livescript:, or data: other
///   than a picture, however it's spelled (entities, hidden characters, capitals);
/// - inline styles with expression() or a script URL.
/// Every tag left is rebuilt from what was read, so what WebKit reads is what was checked.
/// Repeated until nothing changes, so a tag split by another can't rejoin.
///
/// Self-contained (Foundation only), so tests can build it on its own (tests/htmlsanitizer).
nonisolated enum HTMLSanitizer {
    /// Removed with everything inside them.
    static let removedWithContent = ["script", "iframe", "frame", "frameset", "object", "embed", "applet", "noembed", "noframes"]
    /// Removed, keeping what's inside (void elements have nothing inside).
    static let removedTags: Set<String> = ["form", "input", "button", "select", "option", "optgroup", "textarea",
                                           "base", "meta", "isindex", "keygen", "portal"]
    /// Attributes holding an address.
    static let urlAttributes: Set<String> = ["href", "src", "xlink:href", "action", "formaction", "background", "poster",
                                             "data", "cite", "lowsrc", "dynsrc", "longdesc", "usemap", "ping", "manifest",
                                             "codebase", "archive", "profile", "srcset"]

    /// The last few results: SwiftUI asks for the same message's page many times, and a big
    /// newsletter takes a noticeable moment to clean. NSCache is safe to share between threads.
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 16
        return cache
    }()

    static func clean(_ html: String) -> String {
        if let done = cache.object(forKey: html as NSString) { return done as String }
        let cleaned = uncachedClean(html)
        cache.setObject(cleaned as NSString, forKey: html as NSString)
        return cleaned
    }

    private static func uncachedClean(_ html: String) -> String {
        var current = html
        for _ in 0..<8 {
            let next = pass(current)
            if next == current { return next }
            current = next
        }
        // Still changing after eight passes: something is built to defeat this. Show it as text.
        return escapeAll(current)
    }

    private static func pass(_ html: String) -> String {
        var out = html
        for name in removedWithContent {
            // <script …>…</script>, or to the end when it's never closed; and any stray closing tag.
            out = out.replacingOccurrences(of: "(?is)<\(name)\\b[^>]*>.*?(</\(name)\\s*>|$)", with: "", options: .regularExpression)
            out = out.replacingOccurrences(of: "(?i)</?\(name)\\b[^>]*>", with: "", options: .regularExpression)
        }
        return rebuildTags(out)
    }

    /// Each start or end tag, read as the HTML standard's tokenizer reads one (quoted values may
    /// hold ">", "/" separates like a space, an unfinished tag at the end is dropped), and
    /// written again with only what's allowed. Linear: no backtracking for a crafted tag.
    private static func rebuildTags(_ html: String) -> String {
        let s = Array(html.unicodeScalars)
        var out = String.UnicodeScalarView()
        func isLetter(_ c: Unicode.Scalar) -> Bool { (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") }
        func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}" }
        var i = 0
        while i < s.count {
            guard s[i] == "<", i + 1 < s.count else { out.append(s[i]); i += 1; continue }
            var j = i + 1
            let closing = s[j] == "/"
            if closing { j += 1 }
            guard j < s.count, isLetter(s[j]) else { out.append(s[i]); i += 1; continue }
            var name = String.UnicodeScalarView()
            while j < s.count, !isSpace(s[j]), s[j] != "/", s[j] != ">" { name.append(s[j]); j += 1 }
            var attributes: [(name: String, value: String?)] = []
            var selfClosing = false
            var ended = false
            while j < s.count {
                if isSpace(s[j]) { j += 1; continue }
                if s[j] == ">" { ended = true; j += 1; break }
                if s[j] == "/" { selfClosing = j + 1 < s.count && s[j + 1] == ">"; j += 1; continue }
                var attributeName = String.UnicodeScalarView()
                repeat { attributeName.append(s[j]); j += 1 } while j < s.count && !isSpace(s[j]) && s[j] != "/" && s[j] != ">" && s[j] != "="
                while j < s.count, isSpace(s[j]) { j += 1 }
                var value: String?
                if j < s.count, s[j] == "=" {
                    j += 1
                    while j < s.count, isSpace(s[j]) { j += 1 }
                    var text = String.UnicodeScalarView()
                    if j < s.count, s[j] == "\"" || s[j] == "'" {
                        let quote = s[j]
                        j += 1
                        while j < s.count, s[j] != quote { text.append(s[j]); j += 1 }
                        j += 1
                    } else {
                        while j < s.count, !isSpace(s[j]), s[j] != ">" { text.append(s[j]); j += 1 }
                    }
                    value = String(text)
                }
                attributes.append((String(attributeName), value))
            }
            i = j
            guard ended else { break }   // the end came inside a tag: browsers drop it, and so does this
            let tagName = String(name).lowercased()
            if removedTags.contains(tagName) || removedWithContent.contains(tagName) { continue }
            if closing { out.append(contentsOf: "</\(tagName)>".unicodeScalars); continue }
            out.append(contentsOf: ("<" + tagName + cleanAttributes(attributes) + (selfClosing ? " />" : ">")).unicodeScalars)
        }
        return String(out)
    }

    private static func cleanAttributes(_ attributes: [(name: String, value: String?)]) -> String {
        var out = ""
        var seen: Set<String> = []
        for attribute in attributes {
            let name = attribute.name.lowercased()
            // The first of a repeated attribute is what browsers use; the rest go.
            guard seen.insert(name).inserted else { continue }
            guard !name.hasPrefix("on"), name != "srcdoc",
                  name.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_:.".unicodeScalars.contains($0)) })
            else { continue }
            if let value = attribute.value {
                let decoded = decodeEntities(value)
                if urlAttributes.contains(name), !isSafeAddress(decoded, in: name) { continue }
                if name == "style", isDangerousStyle(decoded) { continue }
                out += " \(name)=\"\(value.replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;"))\""
            } else {
                out += " \(name)"
            }
        }
        return out
    }

    /// No script scheme, and data: only for a picture. Checked as a browser reads it: entities
    /// decoded, control characters and spaces ignored, any capitals.
    static func isSafeAddress(_ value: String, in attribute: String) -> Bool {
        let squeezed = String(value.unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F }).lowercased()
        // srcset is a list: check every address in it.
        let addresses = attribute == "srcset"
            ? value.split(separator: ",").map { String($0.trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "").lowercased() }
            : [squeezed]
        for address in addresses {
            let bare = String(address.unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F })
            for scheme in ["javascript:", "vbscript:", "livescript:", "mocha:"] where bare.hasPrefix(scheme) { return false }
            if bare.hasPrefix("data:") && !bare.hasPrefix("data:image/") { return false }
            if bare.hasPrefix("data:image/svg") && attribute != "src" { return false }
        }
        return true
    }

    static func isDangerousStyle(_ value: String) -> Bool {
        let bare = String(value.unicodeScalars.filter { $0.value > 0x20 }).lowercased()
            .replacingOccurrences(of: "\\", with: "")
            .replacingOccurrences(of: "/**/", with: "")
        return bare.contains("expression(") || bare.contains("javascript:") || bare.contains("vbscript:")
            || bare.contains("-moz-binding") || bare.contains("behavior:")
    }

    /// &#106; &#x6A; &colon; &Tab; &NewLine; and the usual named ones, as a browser reads them.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named: [String: String] = ["colon": ":", "tab": "\t", "newline": "\n", "lpar": "(", "rpar": ")",
                                       "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "sol": "/", "nbsp": " "]
        var out = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            rest = rest[rest.index(after: amp)...]
            // As a browser reads it: a numeric reference is only its digits (hex after #x), so
            // "&#0000058alert" is ":" then "alert"; a named one, letters and digits.
            let body: Substring
            var replacement: String?
            if rest.hasPrefix("#x") || rest.hasPrefix("#X") {
                let digits = rest.dropFirst(2).prefix { $0.isHexDigit }
                body = rest[..<digits.endIndex]
                replacement = digits.isEmpty ? nil : UInt32(digits.prefix(8), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) } ?? "\u{FFFD}"
            } else if rest.hasPrefix("#") {
                let digits = rest.dropFirst().prefix { $0.isASCII && $0.isNumber }
                body = rest[..<digits.endIndex]
                replacement = digits.isEmpty ? nil : UInt32(digits.prefix(10)).flatMap(Unicode.Scalar.init).map { String($0) } ?? "\u{FFFD}"
            } else {
                body = rest.prefix { $0.isLetter || $0.isNumber }
                replacement = named[body.lowercased()]
            }
            if let replacement {
                out += replacement
                rest = rest[body.endIndex...]
                if rest.first == ";" { rest = rest.dropFirst() }
            } else {
                out += "&"
            }
        }
        return out + rest
    }

    private static func escapeAll(_ text: String) -> String {
        "<pre>" + text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;") + "</pre>"
    }
}
