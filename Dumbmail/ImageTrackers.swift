import Foundation

/// The middle setting for remote images (Settings ▸ General ▸ Remote images): load a message's
/// pictures, but leave out the ones that are probably there to report that you opened it.
/// A best guess: senders can track through ordinary-looking pictures too, so the reader says
/// what it skipped and offers Load Everything.
///
/// An image is skipped when it's
/// - hidden or tiny (1×1 or 2×2, zero-sized, `display:none`, `visibility:hidden`, `opacity:0`),
/// - from a service that exists to track opens (`trackerHosts`), or a host whose name says so
///   (track., tracking., open., pixel., trk.),
/// - at an address shaped like an open-tracking one (`/track/open`, `open.php`, `/wf/open`,
///   `pixel.gif`, `/beacon`…), or
/// - at an address with your own email address in it (plain, %-encoded, or base64): one made
///   for you alone, so loading it tells the sender who opened it.
///
/// Done twice. The HTML is rewritten before it's shown (`filter`): `<img>` tags left out, CSS
/// `url(…)` and `background=` turned off, `srcset` removed, which catches hidden pictures and
/// says what was skipped. Then WebKit itself refuses any address that looks like a tracker's
/// (`contentRules`), however the HTML asks for it, since a rewrite by regular expression never
/// reads HTML quite as WebKit does. The page's content policy allows pictures but no remote
/// stylesheets or fonts.
nonisolated enum ImageTrackers {
    /// Settings ▸ General: "ask" (block until Load Images, the default) or "skipTrackers".
    static let settingKey = "remoteImages"
    static let ask = "ask"
    static let skipTrackers = "skipTrackers"

    /// Why an image was left out.
    enum Reason: Equatable, Sendable {
        case hidden
        case knownTracker
        case trackingAddress
        case personalized
    }

    struct Skipped: Equatable, Sendable {
        let host: String
        let reason: Reason
    }

    /// Services whose only job (at these addresses) is counting opens.
    static let trackerHosts = ["mailtrack.io", "getnotify.com", "bananatag.com", "emltrk.com", "mailfoogae.appspot.com",
                               "ct.sendgrid.net", "awstrack.me", "mandrillapp.com", "pixel.app.returnpath.net",
                               "google-analytics.com", "doubleclick.net", "pixel.wp.com", "r.superhuman.com",
                               "track.hubspot.com", "mailstat.us", "t.yesware.com", "track.mixmax.com",
                               "trk.klclick.com", "trk.klclick1.com", "trk.klclick2.com", "cirrusinsight.com",
                               "eotrx.substackcdn.com", "open.convertkit-mail.com", "open.convertkit-mail2.com",
                               "pixel.mathtag.com", "bat.bing.com", "linkedin.com/emimp"]
    /// Host names that say what they're for.
    static let trackerHostPrefixes = ["track.", "tracking.", "open.", "pixel.", "trk.", "opens."]
    /// Address shapes of open-tracking pixels (path and query, lowercased). Written so WebKit's
    /// content blockers read them too (`contentRules`): no alternatives (`|`) or counts (`{n}`),
    /// so each alternative is spelled out.
    static let trackerPathPatterns: [String] =
        ["", #"\.php"#, #"\.aspx"#, #"\.gif"#, #"\.png"#, #"\.jpg"#].flatMap { ext in ["/", #"\?"#, "$"].map { "/open" + ext + $0 } }
        + [#"\.gif"#, #"\.png"#, "/", #"\?"#, "$"].map { "/pixel" + $0 }
        + ["open", "track", "trk", "tracking"].map { "[?&]" + $0 + "=1" }
        + [#"/track/open"#, #"/wf/open"#, #"/e/o/"#, #"/trk[/?.]"#, #"/.*pixel\.gif"#, #"/beacon"#, #"/imp(ression)?[/?]"#,
           #"/1x1\."#, #"/emimp/"#, #"/i0/"#, "/o/" + String(repeating: "[a-z0-9_=-]", count: 16), #"/track\?"#, #"/oo/"#]

    // MARK: - One image

    /// Why the image at `url` (with these attributes) looks like a tracker, or nil.
    static func reason(url: String, width: String?, height: String?, style: String?, recipients: [String]) -> Reason? {
        if isHidden(width: width, height: height, style: style) { return .hidden }
        let lower = url.lowercased().replacingOccurrences(of: "&amp;", with: "&")
        let host = self.host(of: lower)
        let path = pathAndQuery(of: lower)
        if trackerHosts.contains(where: { known in
            if known.contains("/") { return (host + path).hasPrefix(known) || (host + path).contains("." + known) }
            return host == known || host.hasSuffix("." + known)
        }) { return .knownTracker }
        if trackerHostPrefixes.contains(where: { host.hasPrefix($0) }) { return .trackingAddress }
        if trackerPathPatterns.contains(where: { path.range(of: $0, options: .regularExpression) != nil }) {
            return .trackingAddress
        }
        if mentions(lower, recipients: recipients) { return .personalized }
        return nil
    }

    /// 1×1 and the like, zero-sized, or hidden by its style.
    static func isHidden(width: String?, height: String?, style: String?) -> Bool {
        func number(_ text: String?) -> Double? {
            guard let text else { return nil }
            let digits = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "px", with: "")
            return Double(digits)
        }
        let w = number(width), h = number(height)
        if w == 0 || h == 0 { return true }
        if let w, let h, w <= 2, h <= 2 { return true }
        guard let style else { return false }
        let css = style.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\n", with: "")
        if css.contains("display:none") || css.contains("visibility:hidden") { return true }
        if css.range(of: #"(^|;)opacity:0(\.0+)?(;|$|!)"#, options: .regularExpression) != nil { return true }
        if css.range(of: #"(^|;)(max-)?(width|height):0(px)?(;|$|!)"#, options: .regularExpression) != nil { return true }
        let tinyWidth = css.range(of: #"(^|;)width:[0-2](px)?(;|$|!)"#, options: .regularExpression) != nil
        let tinyHeight = css.range(of: #"(^|;)height:[0-2](px)?(;|$|!)"#, options: .regularExpression) != nil
        return tinyWidth && tinyHeight
    }

    /// Whether an address carries one of your own email addresses (as typed, %-encoded, or in
    /// base64, as some services hide it).
    static func mentions(_ url: String, recipients: [String]) -> Bool {
        recipients.flatMap(addressForms).contains { url.contains($0) }
    }

    /// An address as it may appear in someone's tracking address, lowercased (`url` is): as
    /// typed, %-encoded, and in base64, standard or URL-safe, without padding.
    static func addressForms(_ address: String) -> [String] {
        let address = address.lowercased()
        guard address.contains("@") else { return [] }
        let base64 = Data(address.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let urlSafe = base64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        return [address, address.replacingOccurrences(of: "@", with: "%40"), address.replacingOccurrences(of: "@", with: "%2540")]
            + (base64.count >= 8 ? [base64.lowercased(), urlSafe.lowercased()] : [])
    }

    static func host(of url: String) -> String {
        var rest = Substring(url)
        if let scheme = rest.range(of: "//") { rest = rest[scheme.upperBound...] }
        if let end = rest.firstIndex(where: { "/?#".contains($0) }) { rest = rest[..<end] }
        if let at = rest.lastIndex(of: "@") { rest = rest[rest.index(after: at)...] }
        if let colon = rest.firstIndex(of: ":") { rest = rest[..<colon] }
        return String(rest)
    }

    static func pathAndQuery(of url: String) -> String {
        var rest = Substring(url)
        if let scheme = rest.range(of: "//") { rest = rest[scheme.upperBound...] }
        guard let start = rest.firstIndex(where: { "/?".contains($0) }) else { return "" }
        return String(rest[start...])
    }

    // MARK: - Blocking in WebKit

    /// The same checks as WebKit content-blocking rules (JSON), so the page itself refuses a
    /// tracker's address however the HTML asks for it: `<input type=image>`, `<video poster>`,
    /// SVG, `image-set()`, a `<base>` with a relative address, markup the rewrite in `filter`
    /// reads differently from WebKit. (Hidden 1×1 pictures can't be told by address; those are
    /// left to `filter`.)
    static func contentRules(recipients: [String]) -> String {
        let scheme = "^https?://"
        var filters = trackerHosts.map { known in
            scheme + "([^/]*[.@])?" + literal(known) + (known.contains("/") ? "" : "[:/]")
        }
        filters += trackerHostPrefixes.map { scheme + "([^/]*@)?" + literal($0) }
        filters += trackerPathPatterns.map { scheme + ".*" + $0 }
        filters += recipients.flatMap(addressForms).map { scheme + ".*" + literal($0) }
        let rules = filters.map { ["trigger": ["url-filter": $0], "action": ["type": "block"]] }
        let data = (try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Text matched as it is, in a content-blocking regular expression.
    static func literal(_ text: String) -> String {
        text.map { #"\.+*?()[]{}^$|"#.contains($0) ? "\\" + String($0) : String($0) }.joined()
    }

    // MARK: - A whole message

    /// The HTML with likely trackers taken out, and what was taken out.
    static func filter(_ html: String, recipients: [String]) -> (html: String, skipped: [Skipped]) {
        var skipped: [Skipped] = []
        var result = html

        // <img …> tags: left out if they look like trackers; srcset removed from the rest.
        result = replacing(#"<img\b[^>]*>"#, in: result) { tag in
            let src = attribute("src", in: tag) ?? ""
            if isRemote(src), let why = reason(url: src, width: attribute("width", in: tag), height: attribute("height", in: tag),
                                              style: attribute("style", in: tag), recipients: recipients) {
                skipped.append(Skipped(host: host(of: src.lowercased()), reason: why))
                return ""
            }
            return tag.replacingOccurrences(of: #"\s(srcset|data-srcset)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#,
                                            with: "", options: [.regularExpression, .caseInsensitive])
        }
        // background="…" on tables and cells.
        result = replacing(#"\sbackground\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, in: result) { match in
            let url = unquoted(String(match.split(separator: "=", maxSplits: 1).last ?? ""))
            guard isRemote(url), let why = reason(url: url, width: nil, height: nil, style: nil, recipients: recipients) else { return match }
            skipped.append(Skipped(host: host(of: url.lowercased()), reason: why))
            return ""
        }
        // CSS url(…) in style attributes and <style> blocks.
        result = replacing(#"url\(\s*("[^"]*"|'[^']*'|[^)\s]*)\s*\)"#, in: result) { match in
            let inner = match.dropFirst(4).dropLast().trimmingCharacters(in: .whitespaces)
            let url = unquoted(inner)
            guard isRemote(url), let why = reason(url: url, width: nil, height: nil, style: nil, recipients: recipients) else { return match }
            skipped.append(Skipped(host: host(of: url.lowercased()), reason: why))
            return "none"
        }
        return (result, skipped)
    }

    /// "2 likely trackers (sendgrid.net, a hidden image)".
    static func summary(_ skipped: [Skipped]) -> String {
        var names: [String] = []
        for item in skipped {
            let name = item.reason == .hidden ? String(localized: "a hidden image") : (item.reason == .personalized ? String(localized: "an address made for you") : organization(item.host))
            if !names.contains(name) { names.append(name) }
        }
        let count = skipped.count == 1 ? String(localized: "1 likely tracker") : String(localized: "\(skipped.count) likely trackers")
        let shown = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? ", …" : "")
        return "\(count) (\(shown))"
    }

    static func organization(_ host: String) -> String {
        let parts = host.split(separator: ".")
        return parts.count <= 2 ? host : parts.suffix(2).joined(separator: ".")
    }

    static func isRemote(_ url: String) -> Bool {
        let lower = url.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("//")
    }

    /// An attribute's value in a tag (quoted or not), with &amp; decoded.
    static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = #"\s"# + name + #"\s*=\s*("([^"]*)"|'([^']*)'|([^\s>]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for group in 2...4 {
            if let range = Range(match.range(at: group), in: tag) {
                return String(tag[range]).replacingOccurrences(of: "&amp;", with: "&")
            }
        }
        return nil
    }

    static func unquoted(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespaces)
        if let first = value.first, first == "\"" || first == "'", value.count >= 2, value.last == first {
            value = String(value.dropFirst().dropLast())
        }
        return value.replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Replaces each match of `pattern` (case-insensitive) with what `transform` returns.
    static func replacing(_ pattern: String, in text: String, _ transform: (String) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return text }
        var result = ""
        var last = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            result += text[last..<range.lowerBound]
            result += transform(String(text[range]))
            last = range.upperBound
        }
        result += text[last...]
        return result
    }
}
