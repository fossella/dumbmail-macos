import Foundation

/// Plain-words descriptions of where a link goes, plus warnings about tricks phishing links use.
nonisolated enum LinkSafety {

    static func summary(of url: URL) -> String {
        switch url.scheme?.lowercased() {
        case "mailto":
            let address = url.absoluteString
                .dropFirst("mailto:".count)
                .split(separator: "?").first.map { String($0) } ?? ""
            return String(localized: "This starts an email to \(address.removingPercentEncoding ?? address) in your mail app.")
        case "http", "https":
            return url.host.map { String(localized: "This opens \($0) in your browser.") } ?? String(localized: "This opens a website in your browser.")
        default:
            return url.scheme.map { String(localized: "This opens a \($0) link in another app.") } ?? String(localized: "This opens a link in another app.")
        }
    }

    static func warnings(for url: URL) -> [String] {
        var warnings: [String] = []
        if url.scheme?.lowercased() == "http" {
            warnings.append(String(localized: "The connection isn't encrypted (http, not https)."))
        }
        // https://paypal.com@evil.example/ goes to evil.example: everything before "@" is decoration.
        if url.user != nil {
            warnings.append(String(localized: "The start of this address is a disguise. It actually goes to \(url.host ?? String(localized: "another site"))."))
        }
        if let host = url.host?.lowercased() {
            // "xn--" marks international characters, which can imitate familiar names (раураl.com).
            if host.split(separator: ".").contains(where: { $0.hasPrefix("xn--") }) {
                warnings.append(String(localized: "The site name uses international characters that can look like a familiar name (\(host))."))
            }
            if host.allSatisfy({ $0.isNumber || $0 == "." }) || host.contains(":") {
                warnings.append(String(localized: "It goes to a numeric address rather than a named website."))
            }
        }
        return warnings
    }

    /// The text for the "Open this link?" dialog.
    static func explanation(of url: URL) -> String {
        let lines = [summary(of: url)] + warnings(for: url).map { "⚠︎ " + $0 } + ["", url.absoluteString]
        return lines.joined(separator: "\n")
    }
}
