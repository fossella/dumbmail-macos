import Foundation

/// Telling people's addresses from robots': automated senders (noreply@…) and addresses a
/// mailing program made up for one message. Used by address suggestions and the Address Book
/// window. Also how an address is written out. (A file of its own so tests/address_book can
/// build it alone.)
nonisolated extension AddressBook {
    /// `Name <address>`, quoting the name when it has characters with a meaning in addresses.
    static func formatted(name: String, address: String) -> String {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.lowercased() != address.lowercased() else { return address }
        let special = CharacterSet(charactersIn: ",;:<>@()[]\\\".")
        if name.unicodeScalars.contains(where: special.contains) {
            let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\" <\(address)>"
        }
        return "\(name) <\(address)>"
    }

    /// Addresses that send but don't read replies.
    static func isAutomated(_ address: String) -> Bool {
        let local = address.split(separator: "@").first.map { $0.lowercased() } ?? ""
        let anywhere = ["noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "do_not_reply",
                        "mailer-daemon", "bounce"]
        if anywhere.contains(where: { local.contains($0) }) { return true }
        let roles: Set<String> = ["postmaster", "notification", "notifications", "alert", "alerts", "newsletter",
                                  "news", "info", "updates", "automated", "support", "hello", "team"]
        let first = local.split(whereSeparator: { "+.-_".contains($0) }).first.map(String.init) ?? local
        return roles.contains(first)
    }

    /// Addresses made by a mailing program for one message, never typed by anyone: bounce
    /// and tracking addresses with your own address folded in (VERP: "…-you=gmail.com@…"),
    /// sender-rewriting ones (SRS0=, prvs=), reply-routing tokens (reply+…), long random
    /// strings, and the bulk senders' own sending domains.
    static func isMachineMade(_ address: String) -> Bool {
        let lower = address.lowercased()
        let parts = lower.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = String(parts[0]), domain = String(parts[1])
        // Someone's address folded into this one: "…pat.lee=gmail.com".
        if local.range(of: #"=[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}"#, options: .regularExpression) != nil { return true }
        let prefixes = ["srs0=", "srs1=", "prvs=", "msprvs1=", "btv1=", "bounce", "bnc", "return-", "reply+", "reply-", "mailer-"]
        if prefixes.contains(where: local.hasPrefix) { return true }
        // A random token: long, flipping between letters and digits again and again.
        for token in local.split(whereSeparator: { ".-_+=".contains($0) }) where token.count >= 16 {
            var flips = 0
            var lastWasDigit: Bool?
            for character in token where character.isLetter || character.isNumber {
                let isDigit = character.isNumber
                if let last = lastWasDigit, last != isDigit { flips += 1 }
                lastWasDigit = isDigit
            }
            if flips >= 4 { return true }
        }
        if local.count > 48 { return true }
        let sendingDomains = ["hubspotemail.net", "mcsv.net", "rsgsv.net", "mcdlv.net", "list-manage.com", "sendgrid.net",
                              "amazonses.com", "mailgun.org", "mandrillapp.com", "sparkpostmail.com", "exacttarget.com",
                              "createsend.com", "mktomail.com", "ccsend.com", "mailjet.com", "sailthru.com", "bounces.google.com"]
        if sendingDomains.contains(where: { domain == $0 || domain.hasSuffix("." + $0) }) { return true }
        let labels = domain.split(separator: ".")
        if labels.count > 2, let first = labels.first, ["bounce", "bounces", "bnc", "rp", "return"].contains(String(first)) { return true }
        return false
    }
}
