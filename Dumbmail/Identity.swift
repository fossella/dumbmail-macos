import Foundation
import AppKit

/// One name and address an account sends as: the account's own (always first), or another one
/// added in Settings ▸ Identities (a Gmail "Send mail as" address, a work alias, a role address).
/// Each has its own signature and Reply-To.
nonisolated struct Identity: Identifiable, Codable, Equatable, Hashable, Sendable {
    /// The account's own identity has the account's id; others get their own.
    var id: UUID
    var name: String
    var address: String
    /// Where replies should go, if not to `address`. Empty for none.
    var replyTo: String
    /// Plain text, without the "-- " line (added when it's put in a message). Used in plain
    /// text messages, and in rich text ones when there's no rich signature.
    var signature: String
    var placement: SignaturePlacement
    /// S/MIME (SMIME.swift): sign, and encrypt when every recipient has a certificate, by
    /// default. Nil (off) in identities saved before.
    var smimeSign: Bool?
    var smimeEncrypt: Bool?
    /// PGP (PGPSend.swift): the same defaults with a PGP key; whether messages offer the key
    /// (Autocrypt: nil is on); and which to use when the address has both a certificate and a
    /// PGP key (nil: S/MIME).
    var pgpSign: Bool?
    var pgpEncrypt: Bool?
    var autocrypt: Bool?
    var prefersPGP: Bool?

    var sendsAutocrypt: Bool { autocrypt ?? true }
    /// New messages start in rich text (RichText.swift). Nil (plain) in identities saved before.
    var richByDefault: Bool?
    /// The signature for rich text messages (HTML written by RichMail), apart from the plain
    /// one. Nil: rich text messages use the plain one.
    var richSignature: String?

    /// Quotes to end the signature with, one per message, in a fortune file's format: separated
    /// by lines holding only "%". Nil or empty for none.
    var quotes: String?
    /// A line under the signature with your PGP key's fingerprint for this address (when you
    /// have one), so people can check the key they have. Nil (off) in identities saved before.
    var showsKeyInfo: Bool?

    /// The quotes, each trimmed, empty ones left out.
    var quoteList: [String] { Signatures.quotes(in: quotes ?? "") }

    /// What follows the signature's own text: the key line, then the quote for this message
    /// (picked by `seed`, the draft's id, so it stays the same however often it's asked for).
    func extras(seed: UUID) -> String {
        Self.extras(keyLine: keyLine, quote: Signatures.pick(from: quoteList, seed: seed))
    }

    private static func extras(keyLine: String?, quote: String?) -> String {
        [keyLine, quote].compactMap { $0 }.joined(separator: "\n\n")
    }

    /// "PGP key: ABCD 1234 …", when it's on and there's a key for this address.
    var keyLine: String? {
        guard showsKeyInfo == true, let key = PGPKeys.ownEntry(for: address) else { return nil }
        return String(localized: "PGP key: \(PGP.spaced(key.fingerprint))", comment: "A line in a signature: the sender's PGP key fingerprint")
    }

    /// The plain signature as it goes in this message ("-- " line and all). Nil for none.
    func plainBlock(seed: UUID) -> String? {
        Signatures.block(Signatures.joined(signature, extras(seed: seed)))
    }

    /// Every plain block this identity could have put in a message (one per quote), to find the
    /// one in a reopened draft.
    var possiblePlainBlocks: [String] {
        possibleExtras.compactMap { Signatures.block(Signatures.joined(signature, $0)) }
    }

    private var possibleExtras: [String] {
        let list = quoteList
        return list.isEmpty ? [Self.extras(keyLine: keyLine, quote: nil)] : list.map { Self.extras(keyLine: keyLine, quote: $0) }
    }

    /// The rich signature with its "-- " line, as it goes into rich text. Nil if there's none.
    func richSignatureBlock(seed: UUID) -> NSAttributedString? {
        richSignatureBlock(extras: extras(seed: seed))
    }

    private func richSignatureBlock(extras: String) -> NSAttributedString? {
        guard let html = richSignature, let text = RichMail.fromOurHTML(html), text.length > 0 else { return nil }
        let block = NSMutableAttributedString(string: "-- \n", attributes: RichMail.baseAttributes)
        block.append(text)
        if !extras.isEmpty {
            block.append(NSAttributedString(string: "\n\n" + extras, attributes: RichMail.baseAttributes))
        }
        return block
    }

    /// What goes into a rich text message: the rich signature, or the plain one if there's none.
    func richBlock(seed: UUID) -> NSAttributedString? {
        richSignatureBlock(seed: seed)
            ?? plainBlock(seed: seed).map { NSAttributedString(string: $0, attributes: RichMail.baseAttributes) }
    }

    /// Every rich block this identity could have put in a message, as text (see possiblePlainBlocks).
    var possibleRichBlocks: [String] {
        let rich = possibleExtras.compactMap { richSignatureBlock(extras: $0)?.string }
        return rich.isEmpty ? possiblePlainBlocks : rich
    }

    init(id: UUID = UUID(), name: String = "", address: String = "", replyTo: String = "",
         signature: String = "", placement: SignaturePlacement = .standard) {
        self.id = id
        self.name = name
        self.address = address
        self.replyTo = replyTo
        self.signature = signature
        self.placement = placement
    }

    /// "Name <address>", as in a From: line.
    var fromLine: String {
        name.isEmpty ? address : "\(name) <\(address)>"
    }
}

/// Where a reply's text and signature go.
nonisolated enum SignaturePlacement: String, Codable, Sendable, CaseIterable {
    /// Under the quoted message, Pine-style.
    case belowQuote
    /// Above it, as most mail apps do.
    case aboveQuote

    /// For an identity that hasn't been set: replies are written above the quote.
    static let standard = SignaturePlacement.aboveQuote

    var label: String {
        switch self {
        case .belowQuote: return String(localized: "Below the quoted message")
        case .aboveQuote: return String(localized: "Above the quoted message")
        }
    }
}

/// Each account's identities, saved in preferences under the account's id (apart from the
/// account itself, so editing an account in Settings never overwrites them, or the reverse).
/// The account's own name and address always come from the account; only its signature,
/// Reply-To, and placement are saved here.
nonisolated enum Identities {
    private static func key(for id: UUID) -> String { "identities.\(id.uuidString)" }

    /// The account's own identity first, then the others in the order they were added.
    static func all(for account: AccountSettings) -> [Identity] {
        let saved = load(account.id)
        var own = saved.first { $0.id == account.id } ?? Identity(id: account.id)
        own.name = account.displayName
        own.address = account.address
        return [own] + saved.filter { $0.id != account.id }
    }

    /// The identity with this id, or the account's own if there's none (or it was removed).
    static func identity(_ id: UUID?, in account: AccountSettings) -> Identity {
        let list = all(for: account)
        return list.first { $0.id == id } ?? list[0]
    }

    static func save(_ identities: [Identity], for accountID: UUID) {
        if let data = try? JSONEncoder().encode(identities) {
            UserDefaults.standard.set(data, forKey: key(for: accountID))
        }
    }

    static func clear(for accountID: UUID) {
        UserDefaults.standard.removeObject(forKey: key(for: accountID))
    }

    private static func load(_ accountID: UUID) -> [Identity] {
        guard let data = UserDefaults.standard.data(forKey: key(for: accountID)),
              let list = try? JSONDecoder().decode([Identity].self, from: data) else { return [] }
        return list
    }

    /// The first identity (in Settings order) whose address is in `recipients`, or nil.
    static func exactMatch(for recipients: String, in identities: [Identity]) -> Identity? {
        let sentTo = Set(MessageComposer.addresses(in: recipients).map { $0.lowercased() })
        return identities.first { !$0.address.isEmpty && sentTo.contains($0.address.lowercased()) }
    }

    /// Who to answer a message as: the identity it was addressed to (To and Cc), else the one
    /// it was delivered to (Delivered-To and the like, for mail that came Bcc or forwarded
    /// from another address). The account it arrived in is looked through first, then the
    /// others, so mail forwarded from one account's address into another is answered from
    /// the address it was sent to. Nothing matching: the arriving account's own identity.
    static func replying(to recipients: String, deliveredTo: String,
                         accountID: UUID) -> (accountID: UUID, identity: Identity?) {
        let accounts = Accounts.all
        let arriving = accounts.filter { $0.id == accountID }
        let ordered = arriving + accounts.filter { $0.id != accountID }
        for addresses in [recipients, deliveredTo] where !addresses.isEmpty {
            for account in ordered {
                if let identity = exactMatch(for: addresses, in: all(for: account)) {
                    return (account.id, identity)
                }
            }
        }
        return (accountID, arriving.first.map(all(for:))?.first)
    }

    /// The addresses in a message's delivery headers (Delivered-To, X-Original-To,
    /// Envelope-To), which receiving servers add with the address the mail was really for.
    static func deliveredTo(in headerBlock: String) -> String {
        let names: Set<String> = ["delivered-to", "x-original-to", "envelope-to"]
        var found: [String] = []
        // Folded lines joined first, so each field is one line.
        let unfolded = headerBlock.replacingOccurrences(of: "\n[ \t]+", with: " ", options: .regularExpression)
        for line in unfolded.components(separatedBy: "\n") {
            guard let colon = line.firstIndex(of: ":"),
                  names.contains(line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()) else { continue }
            found.append(String(line[line.index(after: colon)...]))
        }
        return found.joined(separator: ", ")
    }

    /// The identity a saved draft was written as, by its From address.
    static func matching(from field: String, in identities: [Identity]) -> Identity? {
        guard let address = MessageComposer.addresses(in: field).first?.lowercased() else { return identities.first }
        return identities.first { $0.address.lowercased() == address } ?? identities.first
    }
}

/// Putting signatures into messages and swapping them when From changes.
///
/// A signature goes in after the standard "-- " line, so mail apps can tell it apart (and
/// leave it out of quotes). New messages and forwards have it under the space for your text;
/// replies have it below or above the quote, by the identity's placement.
nonisolated enum Signatures {
    /// The standard signature separator: two dashes and a space, on a line of its own.
    static let separator = "-- "

    /// The signature's text and what follows it (the key line, a quote), a blank line apart.
    static func joined(_ signature: String, _ extras: String) -> String {
        let text = signature.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        if extras.isEmpty { return text }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? extras : text + "\n\n" + extras
    }

    /// A fortune file's quotes: separated by lines holding only "%", each trimmed of blank
    /// lines around it, empty ones left out.
    static func quotes(in text: String) -> [String] {
        var quotes: [String] = []
        var lines: [String] = []
        func finish() {
            let quote = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !quote.isEmpty { quotes.append(quote) }
            lines = []
        }
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces) == "%" { finish() } else { lines.append(line) }
        }
        finish()
        return quotes
    }

    /// One of `quotes` for a message, chosen by its draft's id: the same draft always gets the
    /// same one, different drafts land all over the list.
    static func pick(from quotes: [String], seed: UUID) -> String? {
        guard !quotes.isEmpty else { return nil }
        let bytes = withUnsafeBytes(of: seed.uuid) { Array($0) }
        let value = bytes.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }   // FNV-1a
        return quotes[Int(value % UInt64(quotes.count))]
    }

    /// The signature as it goes in a message, starting with the "-- " line. Nil for none.
    static func block(_ signature: String) -> String? {
        var lines = signature.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        guard !lines.isEmpty else { return nil }
        // Already written with its own "--" line: keep one, in the standard form.
        if lines[0].trimmingCharacters(in: .whitespaces) == "--" { lines.removeFirst() }
        guard !lines.isEmpty else { return nil }
        return ([separator] + lines).joined(separator: "\n")
    }

    /// A new message: room to write, then the signature. Typing starts at the top.
    static func newMessage(signature: String?) -> (body: String, cursor: Int) {
        guard let signature else { return ("", 0) }
        return ("\n\n" + signature, 0)
    }

    /// A reply, given the attribution line and quote. Below: the quote, room to write, then the
    /// signature. Above: room to write, the signature, then the quote.
    static func reply(quote: String, signature: String?, placement: SignaturePlacement) -> (body: String, cursor: Int) {
        switch placement {
        case .belowQuote:
            let start = quote + "\n\n"
            let cursor = (start as NSString).length
            guard let signature else { return (start, cursor) }
            return (start + "\n\n" + signature + "\n", cursor)
        case .aboveQuote:
            let top = signature.map { "\n\n" + $0 + "\n\n" } ?? "\n\n"
            return (top + quote + "\n", 0)
        }
    }

    /// A forward: room for a note, the signature, then the forwarded message (`forwarded`
    /// starts with the forwarded-message line).
    static func forward(_ forwarded: String, signature: String?) -> (body: String, cursor: Int) {
        let top = signature.map { "\n\n" + $0 + "\n\n" } ?? "\n\n"
        return (top + forwarded, 0)
    }

    /// The body with signature `old` (as put in by `block`) swapped for `new`.
    ///
    /// - The old one is still there exactly as it went in: replaced (or taken out, with the
    ///   line breaks around it, if `new` is nil).
    /// - There was no old one: the new one goes where it would have gone (above the quote or
    ///   forwarded message if there is one and the placement says so, otherwise at the end).
    /// - The old one has been edited: left alone, since it's yours now. Returns nil.
    static func swap(_ old: String?, for new: String?, in body: String,
                     placement: SignaturePlacement) -> String? {
        if let old {
            guard let range = body.range(of: old) else { return nil }
            if let new { return body.replacingCharacters(in: range, with: new) }
            // Taken out along with the line breaks around it, leaving the usual spacing.
            var start = range.lowerBound
            var end = range.upperBound
            while start > body.startIndex, body[body.index(before: start)] == "\n" { start = body.index(before: start) }
            while end < body.endIndex, body[end] == "\n" { end = body.index(after: end) }
            let before = String(body[..<start])
            let after = String(body[end...])
            let gap: String
            switch (before.isEmpty, after.isEmpty) {
            case (true, true): gap = ""
            case (false, true): gap = "\n"
            default: gap = "\n\n"   // room to write above what follows
            }
            return before + gap + after
        }
        guard let new else { return body }
        if let quoteStart = startOfQuote(in: body), placement == .aboveQuote || isForward(body) {
            let before = String(body[..<quoteStart]).replacingOccurrences(of: "\\n+$", with: "", options: .regularExpression)
            return before + "\n\n" + new + "\n\n" + String(body[quoteStart...])
        }
        let trimmed = body.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return trimmed + "\n\n" + new + "\n"
    }

    static func isForward(_ body: String) -> Bool {
        body.contains(MessageComposer.forwardMarker)
    }

    /// Where the quoted or forwarded part starts: the forwarded-message line, or the
    /// "On …, … wrote:" line before the first quoted line (or the quoted line itself).
    static func startOfQuote(in body: String) -> String.Index? {
        if let marker = body.range(of: MessageComposer.forwardMarker) {
            return body[..<marker.lowerBound].lastIndex(of: "\n").map { body.index(after: $0) } ?? body.startIndex
        }
        var lineStart = body.startIndex
        var previousLineStart: String.Index?
        while lineStart < body.endIndex {
            let lineEnd = body[lineStart...].firstIndex(of: "\n") ?? body.endIndex
            if body[lineStart...].hasPrefix(">") {
                if let previousLineStart, body[previousLineStart..<body.index(before: lineStart)].hasSuffix("wrote:") {
                    return previousLineStart
                }
                return lineStart
            }
            previousLineStart = lineStart
            lineStart = lineEnd < body.endIndex ? body.index(after: lineEnd) : body.endIndex
        }
        return nil
    }

    /// The body without the signature, for checks on what you wrote (the attachment reminder).
    static func removing(_ signature: String?, from body: String) -> String {
        guard let signature, let range = body.range(of: signature) else { return body }
        return body.replacingCharacters(in: range, with: "")
    }
}
