import Foundation
import UniformTypeIdentifiers
import Security

/// A file attached to a message being written.
nonisolated struct OutgoingAttachment: Identifiable, Sendable {
    let id = UUID()
    let filename: String
    let mimeType: String
    let data: Data

    /// Reads a file to attach. The type comes from its name ("application/octet-stream" if unknown).
    init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url)
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
        self.init(filename: url.lastPathComponent, mimeType: type ?? "application/octet-stream", data: data)
    }

    init(filename: String, mimeType: String, data: Data) {
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
    }
}

/// A received message being passed on unchanged (Redirect): it goes to new recipients still
/// from its original sender, with "Resent-" lines saying you sent it on.
nonisolated struct RedirectedMessage: Sendable {
    /// The message exactly as it came from the server.
    let raw: Data
    let from: String
    let subject: String
}

/// A reply's quote or a forward's message as it went into a draft: its plain version exactly
/// as it is in the body, and the HTML it came from, quoted `quoteLevel` deep in rich text.
nonisolated struct HTMLOriginal: Sendable {
    let plain: String
    let html: String
    let quoteLevel: Int
}

/// A message being written.
nonisolated struct Draft: Identifiable, Sendable {
    let id = UUID()
    /// The account it goes out from (its SMTP server and Sent folder).
    var accountID: UUID = Accounts.currentID
    /// Which of the account's identities it's from (its name and address in From:). Nil for
    /// the account's own, before Compose has chosen.
    var identityID: UUID?
    var to = ""
    var cc = ""
    var subject = ""
    var body = ""
    /// Threading headers, set when replying.
    var inReplyTo: String?
    var references: String?
    var attachments: [OutgoingAttachment] = []
    /// Fixed for the life of the draft: each save replaces the copy with this Message-ID in
    /// Drafts, and the sent message keeps it. Assigned when Compose opens.
    var messageID: String?
    /// Whether a copy may be in the Drafts mailbox (so closing without saving should delete it).
    var hasBeenSaved = false
    /// A forward of a message that hadn't been read to the end, so Send asks first.
    var forwardsUnreadMessage = false
    /// The signature as it was put in the body ("-- " line and all), so changing From can
    /// swap it for the new identity's. Nil if none was put in.
    var signatureBlock: String?
    /// Where typing starts when the window opens (in UTF-16 units, as the text view counts).
    var cursor: Int?
    /// Set for Redirect: the message going out unchanged. The body isn't used.
    var redirect: RedirectedMessage?
    /// A vacation reply (Vacation.swift): marked as automatic, so other autoresponders don't answer it.
    var isAutoReply = false
    /// Rich text (RichText.swift): the formatted text while it's on (`body` is then its plain
    /// version), and a count of its changes, so formatting-only edits are saved too.
    var rich: RichText?
    var richVersion = 0
    /// The original a reply quotes or a forward carries, when it has HTML, so going rich
    /// (Compose's `makeRich`) can put it in formatted rather than from its plain text.
    var original: HTMLOriginal?
    /// Sign it, encrypt it (to every recipient and to you), and with which: S/MIME
    /// (SMIME.swift) or PGP (PGPSend.swift).
    var sign = false
    var encrypt = false
    var secureWith: SecureMethod = .smime
    /// A reply to or forward of encrypted mail (or a draft that was saved encrypted), and how
    /// it was encrypted: it starts with Encrypt on, that way, whatever the identity's defaults,
    /// so what it carries of the original doesn't go out readable unless you turn it off.
    var carriesEncrypted: SecureMethod?
    /// A reply that leaves out the encrypted message it answers (`MessageComposer.mayQuote`).
    var leftOutQuote = false
    /// The message a reply answers, and whether sending archives it (Labs: Send & Archive).
    var replyingTo: MessageRef?
    var archivesOriginal = false

    /// What's been written, for telling whether anything changed. (Not the Message-ID or
    /// whether it's been saved, which change without any editing.)
    var contentKey: String {
        [accountID.uuidString, identityID?.uuidString ?? "", to, cc, subject, body, String(richVersion),
         attachments.map(\.id.uuidString).joined(separator: ",")]
            .joined(separator: "\u{0}")
    }

    var isRedirect: Bool { redirect != nil }
}

/// Turns drafts into standard internet messages.
///
/// Everything it produces is plain 7-bit ASCII: the body is UTF-8 in quoted-printable, and any
/// non-ASCII header text uses RFC 2047 encoded words. That's accepted by every server.
nonisolated enum MessageComposer {

    // MARK: - Who it's from

    /// An account's identities (its own first).
    static func identities(of accountID: UUID) -> [Identity] {
        Accounts.account(accountID).map(Identities.all(for:)) ?? []
    }

    /// A new, empty message, from the account's own identity with its signature under the
    /// space for writing.
    static func newMessage(accountID: UUID) -> Draft {
        var draft = Draft(accountID: accountID)
        signNew(&draft)
        return draft
    }

    /// Gives a brand-new empty draft its identity and signature (does nothing to one that has
    /// an identity already, or any text).
    static func signNew(_ draft: inout Draft) {
        guard draft.identityID == nil, draft.body.isEmpty, !draft.hasBeenSaved, !draft.isRedirect,
              let identity = identities(of: draft.accountID).first else { return }
        let signature = identity.plainBlock(seed: draft.id)
        let layout = Signatures.newMessage(signature: signature)
        draft.identityID = identity.id
        draft.signatureBlock = signature
        draft.body = layout.body
        draft.cursor = layout.cursor
    }

    /// The account and identity a reply, forward, or redirect of `message` goes out as:
    /// the address it was sent or delivered to, when that's one of yours (Identities.replying).
    static func answeringAs(_ message: ParsedMessage, accountID: UUID) -> (accountID: UUID, identity: Identity?) {
        Identities.replying(to: message.to + ", " + message.cc,
                            deliveredTo: Identities.deliveredTo(in: message.allHeaders), accountID: accountID)
    }

    // MARK: - Replies

    /// A reply with the original quoted Pine-style, ready to edit, sent as the identity it was
    /// addressed or delivered to (from whichever account has it), else as the own identity of
    /// the account it arrived in, to
    /// `address` if given (a list's), else its Reply-To or From. Encrypted mail is quoted only
    /// when `mayQuote` says so.
    static func reply(to message: ParsedMessage, accountID: UUID, sendingTo address: String? = nil) -> Draft {
        let subject = message.subject.lowercased().hasPrefix("re:")
            ? message.subject
            : "Re: " + message.subject

        let quoted = message.body
            .trimmingCharacters(in: .newlines)
            .components(separatedBy: "\n")
            .map { line in
                if line.isEmpty { return ">" }
                return line.hasPrefix(">") ? ">" + line : "> " + line
            }
            .joined(separator: "\n")

        let references = [message.references, message.messageID]
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let (fromAccount, identity) = answeringAs(message, accountID: accountID)
        var draft = Draft(accountID: fromAccount)
        let signature = identity?.plainBlock(seed: draft.id)
        let to = address ?? (message.replyTo.isEmpty ? message.from : message.replyTo)
        let quotes = mayQuote(message, sendingTo: to)
        let layout = quotes
            ? Signatures.reply(quote: String(localized: "On \(message.date), \(message.from) wrote:", comment: "The line above a quoted reply") + "\n\(quoted)",
                               signature: signature, placement: identity?.placement ?? .standard)
            : (body: signature.map { "\n\n" + $0 + "\n" } ?? "", cursor: 0)

        draft.identityID = identity?.id
        draft.to = to
        draft.leftOutQuote = !quotes
        draft.subject = subject
        draft.body = layout.body
        draft.cursor = layout.cursor
        draft.signatureBlock = signature
        draft.inReplyTo = message.messageID.isEmpty ? nil : message.messageID
        draft.references = references.isEmpty ? nil : references
        if quotes, let html = message.html { draft.original = HTMLOriginal(plain: quoted, html: html, quoteLevel: 1) }
        draft.carriesEncrypted = message.encryptedWith
        return draft
    }

    /// Whether a reply going to `address` may quote the message (`MessageSecurity.allowsQuoting`).
    static func mayQuote(_ message: ParsedMessage, sendingTo address: String) -> Bool {
        message.security?.allowsQuoting(from: message.from, to: addresses(in: address)) ?? true
    }

    // MARK: - Forwarding

    /// The line that starts the forwarded part of a message.
    static let forwardMarker = "---------- Forwarded message ----------"

    /// A forward, Pine-style: room for your note on top (and your signature), then the
    /// original's main headers and text, with its attachments carried along. Sent as the
    /// identity it was addressed to, like a reply.
    static func forward(_ message: ParsedMessage, accountID: UUID) -> Draft {
        let lowered = message.subject.lowercased()
        let subject = (lowered.hasPrefix("fwd:") || lowered.hasPrefix("fw:"))
            ? message.subject
            : "Fwd: " + message.subject

        var header = [
            forwardMarker,
            "From: \(message.from)",
            "Date: \(message.date)",
            "Subject: \(message.subject)",
            "To: \(message.to)",
        ]
        if !message.cc.isEmpty { header.append("Cc: \(message.cc)") }

        let (fromAccount, identity) = answeringAs(message, accountID: accountID)
        var draft = Draft(accountID: fromAccount)
        let signature = identity?.plainBlock(seed: draft.id)
        let text = message.body.trimmingCharacters(in: .newlines)
        let forwarded = header.joined(separator: "\n") + "\n\n" + text + "\n"
        let layout = Signatures.forward(forwarded, signature: signature)

        draft.identityID = identity?.id
        draft.subject = subject
        draft.body = layout.body
        draft.cursor = layout.cursor
        draft.signatureBlock = signature
        draft.attachments = message.attachments.map {
            OutgoingAttachment(filename: $0.filename, mimeType: $0.mimeType, data: $0.data)
        }
        if let html = message.html { draft.original = HTMLOriginal(plain: text, html: html, quoteLevel: 0) }
        draft.carriesEncrypted = message.encryptedWith
        return draft
    }

    // MARK: - Redirecting

    /// Redirect (Eudora's name; Pine's Bounce): the message goes to new recipients exactly as
    /// it is, still from its original sender, so their replies go to that sender, not to you.
    static func redirect(_ raw: Data, accountID: UUID) -> Draft {
        let message = MessageParser.parse(raw)
        let (fromAccount, identity) = answeringAs(message, accountID: accountID)
        var draft = Draft(accountID: fromAccount)
        draft.identityID = identity?.id
        draft.subject = message.subject
        draft.redirect = RedirectedMessage(raw: raw, from: message.from, subject: message.subject)
        return draft
    }

    /// The original message with "Resent-" lines on top (RFC 5322 §3.6.6), ready for SMTP.
    /// Its own Bcc and Return-Path lines are left off (the receiving server adds its own
    /// Return-Path), and its line endings made CRLF.
    static func renderRedirect(_ original: Data, to: String, cc: String, as identity: Identity,
                               messageID: String, date: Date = Date()) -> Data {
        var headers: [String] = []
        headers.append("Resent-Date: " + rfc5322Date(date))
        headers.append("Resent-From: " + encodeAddress(name: identity.name, address: identity.address))
        if !addresses(in: to).isEmpty { headers.append("Resent-To: " + encodeAddressList(to)) }
        if !addresses(in: cc).isEmpty { headers.append("Resent-Cc: " + encodeAddressList(cc)) }
        headers.append("Resent-Message-ID: " + messageID)
        let top = Data((headers.joined(separator: "\r\n") + "\r\n").utf8)
        return top + withoutHeaders(["bcc", "return-path"], in: crlfLineEndings(original))
    }

    /// Bare line feeds made CRLF (servers send CRLF already; this is for any that don't).
    static func crlfLineEndings(_ data: Data) -> Data {
        var result = Data()
        result.reserveCapacity(data.count + data.count / 40)
        var previous: UInt8 = 0
        for byte in data {
            if byte == 0x0A && previous != 0x0D { result.append(0x0D) }
            result.append(byte)
            previous = byte
        }
        if !result.isEmpty && !(result.count >= 2 && result[result.count - 2] == 0x0D && result.last == 0x0A) {
            result.append(contentsOf: [0x0D, 0x0A])
        }
        return result
    }

    /// The message with the named header fields (lowercased, continuation lines and all)
    /// taken out of its header. The body is untouched.
    static func withoutHeaders(_ names: Set<String>, in message: Data) -> Data {
        let separator = Data("\r\n\r\n".utf8)
        let headerEnd = message.range(of: separator)?.lowerBound ?? message.endIndex
        // Latin-1 maps each byte to one character, so nothing is lost.
        let header = String(data: message[message.startIndex..<headerEnd], encoding: .isoLatin1) ?? ""
        var kept: [String] = []
        var skipping = false
        for line in header.components(separatedBy: "\r\n") {
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                if !skipping { kept.append(line) }
                continue
            }
            let name = line.split(separator: ":", maxSplits: 1).first.map { $0.lowercased() } ?? ""
            skipping = names.contains(name.trimmingCharacters(in: .whitespaces))
            if !skipping { kept.append(line) }
        }
        let newHeader = kept.joined(separator: "\r\n").data(using: .isoLatin1) ?? Data()
        return newHeader + message[headerEnd...]
    }

    // MARK: - Reopening drafts

    /// A saved draft, opened for editing again. Keeps its Message-ID, so saving replaces it,
    /// and its identity (by its From address).
    static func draft(from message: ParsedMessage, accountID: UUID) -> Draft {
        var draft = Draft(accountID: accountID)
        let identity = Identities.matching(from: message.from, in: identities(of: accountID))
        draft.identityID = identity?.id
        draft.to = message.to
        draft.cc = message.cc
        draft.subject = message.subject
        // Trailing line breaks are dropped, so saving and reopening never grows the message.
        draft.body = message.body.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        draft.inReplyTo = message.inReplyTo.isEmpty ? nil : message.inReplyTo
        draft.references = message.references.isEmpty ? nil : message.references
        draft.messageID = message.messageID.isEmpty ? nil : message.messageID
        draft.attachments = message.attachments.map {
            OutgoingAttachment(filename: $0.filename, mimeType: $0.mimeType, data: $0.data)
        }
        // Written here in rich text: reopens formatted, quotes and lists as they were.
        if let html = message.html, let rich = RichMail.fromOurHTML(html) {
            draft.rich = RichText(rich)
        }
        // The signature that's in it, so changing From can swap it: the rich one in rich text
        // (or the plain one, which rich text uses when there's no rich one), else the plain one.
        if let identity {
            if let rich = draft.rich {
                if let block = identity.possibleRichBlocks.first(where: { rich.text.string.contains($0) }) { draft.signatureBlock = block }
            } else if let block = identity.possiblePlainBlocks.first(where: { draft.body.contains($0) }) {
                draft.signatureBlock = block
            }
        }
        draft.carriesEncrypted = message.encryptedWith
        draft.hasBeenSaved = true
        return draft
    }

    // MARK: - Rendering

    /// The complete message, from `account` as the draft's identity, with CRLF line endings,
    /// ready for SMTP and IMAP. (A redirect: the original with Resent- lines.)
    static func render(_ draft: Draft, from account: AccountSettings, date: Date = Date()) -> Data {
        let identity = Identities.identity(draft.identityID, in: account)
        let messageID = draft.messageID ?? makeMessageID(for: identity.address)
        if let redirect = draft.redirect {
            return renderRedirect(redirect.raw, to: draft.to, cc: draft.cc, as: identity, messageID: messageID, date: date)
        }

        var headers: [String] = []
        headers.append("Date: " + rfc5322Date(date))
        headers.append("From: " + encodeAddress(name: identity.name, address: identity.address))
        if !addresses(in: identity.replyTo).isEmpty {
            headers.append("Reply-To: " + encodeAddressList(identity.replyTo))
        }
        headers.append("To: " + encodeAddressList(draft.to))
        if !addresses(in: draft.cc).isEmpty {
            headers.append("Cc: " + encodeAddressList(draft.cc))
        }
        headers.append("Subject: " + encodeHeaderText(draft.subject))
        headers.append("Message-ID: " + messageID)
        if let inReplyTo = draft.inReplyTo {
            headers.append("In-Reply-To: " + inReplyTo)
        }
        if let references = draft.references {
            headers.append("References: " + references)
        }
        if draft.isAutoReply {
            headers.append("Auto-Submitted: auto-replied")   // RFC 3834
        } else if identity.sendsAutocrypt, let autocrypt = Autocrypt.header(for: identity.address) {
            // Your PGP key, offered to the people you write to (PGPSend.swift).
            headers.append(autocrypt)
        }
        headers.append("MIME-Version: 1.0")

        var textPart = "Content-Type: text/plain; charset=utf-8\r\n"
            + "Content-Transfer-Encoding: quoted-printable\r\n\r\n"
            + quotedPrintable(draft.body) + "\r\n"
        // Rich text: the HTML beside the plain text, for mail apps to choose (RichText.swift).
        if let rich = draft.rich {
            let alternative = "=_dumbmail_alt_" + UUID().uuidString
            textPart = "Content-Type: multipart/alternative; boundary=\"\(alternative)\"\r\n\r\n"
                + "--\(alternative)\r\n" + textPart
                + "--\(alternative)\r\n"
                + "Content-Type: text/html; charset=utf-8\r\n"
                + "Content-Transfer-Encoding: quoted-printable\r\n\r\n"
                + quotedPrintable(RichMail.html(from: rich.text)) + "\r\n"
                + "--\(alternative)--\r\n"
        }

        guard !draft.attachments.isEmpty else {
            // Just text: the text part's headers go straight into the message headers.
            return Data((headers.joined(separator: "\r\n") + "\r\n" + textPart).utf8)
        }

        // Text plus files: multipart/mixed, the text first, then each file in base64.
        let boundary = "=_dumbmail_" + UUID().uuidString
        headers.append("Content-Type: multipart/mixed; boundary=\"\(boundary)\"")
        var message = headers.joined(separator: "\r\n") + "\r\n\r\n"
            + "This is a multi-part message in MIME format.\r\n"
            + "--\(boundary)\r\n" + textPart
        for attachment in draft.attachments {
            message += "--\(boundary)\r\n" + attachmentPart(attachment)
        }
        message += "--\(boundary)--\r\n"
        return Data(message.utf8)
    }

    /// One attached file as a MIME part: its headers, then its contents.
    ///
    /// Files go in base64. The exception is a forwarded email (message/rfc822), which the MIME
    /// rules say mustn't be base64-encoded: it goes as plain 7-bit text when it's plain ASCII with
    /// ordinary line lengths (the usual case), and otherwise as an ordinary file.
    static func attachmentPart(_ attachment: OutgoingAttachment) -> String {
        let disposition = "Content-Disposition: attachment;\r\n \(filenameParameter(attachment.filename))\r\n"
        let name = nameParameter(attachment.filename)
        let type = attachment.mimeType.lowercased()

        if type == "message/rfc822", attachment.data.allSatisfy({ $0 < 128 }) {
            let text = String(decoding: attachment.data, as: UTF8.self)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\n", with: "\r\n")
            let longestLine = text.components(separatedBy: "\r\n").map(\.utf8.count).max() ?? 0
            if longestLine <= 998 {
                return "Content-Type: message/rfc822; name=\(name)\r\n" + disposition
                    + "Content-Transfer-Encoding: 7bit\r\n\r\n"
                    + text + (text.hasSuffix("\r\n") ? "" : "\r\n")
            }
        }

        let sentType = type.hasPrefix("message/") ? "application/octet-stream" : attachment.mimeType
        return "Content-Type: \(sentType); name=\(name)\r\n" + disposition
            + "Content-Transfer-Encoding: base64\r\n\r\n"
            + attachment.data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
            + "\r\n"
    }

    /// Roughly how big the sent message will be: base64 makes files about a third larger.
    static func estimatedSize(of draft: Draft) -> Int {
        if let redirect = draft.redirect { return redirect.raw.count }
        return draft.body.utf8.count + draft.attachments.reduce(0) { $0 + $1.data.count * 137 / 100 + 300 }
    }

    // MARK: - Attachment names

    /// `filename=` for Content-Disposition. Plain ASCII names are quoted; others use RFC 2231
    /// (`filename*=utf-8''Caf%C3%A9.pdf`), split into numbered pieces when long so no line
    /// gets too long. Every current mail app reads both.
    static func filenameParameter(_ name: String) -> String {
        if isASCII(name) && !name.contains(where: { $0.isNewline }) {
            return "filename=" + quoted(name)
        }
        let encoded = percentEncode(name)
        if encoded.count <= 60 {
            return "filename*=utf-8''" + encoded
        }
        return splitPercentEncoded(encoded, pieceLength: 50)
            .enumerated()
            .map { index, piece in "filename*\(index)*=" + (index == 0 ? "utf-8''" : "") + piece }
            .joined(separator: ";\r\n ")
    }

    /// `name=` for Content-Type, for older mail apps that only look there: quoted ASCII, or
    /// RFC 2047 encoded words (what Outlook and Apple Mail send).
    static func nameParameter(_ name: String) -> String {
        isASCII(name) ? quoted(name) : "\"" + encodeHeaderText(name) + "\""
    }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// RFC 2231 percent-encoding of UTF-8: letters, digits, and a few safe marks stay as they are.
    static func percentEncode(_ text: String) -> String {
        let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$&+-.^_`|~".utf8)
        return text.utf8.map { safe.contains($0) ? String(UnicodeScalar($0)) : String(format: "%%%02X", $0) }.joined()
    }

    /// Splits percent-encoded text into pieces of about `pieceLength`, never inside a "%XX".
    static func splitPercentEncoded(_ text: String, pieceLength: Int) -> [String] {
        var pieces: [String] = []
        var current = ""
        var index = text.startIndex
        while index < text.endIndex {
            let unitEnd = text[index] == "%" ? text.index(index, offsetBy: 3, limitedBy: text.endIndex) ?? text.endIndex
                                             : text.index(after: index)
            let unit = text[index..<unitEnd]
            if current.count + unit.count > pieceLength {
                pieces.append(current)
                current = ""
            }
            current += unit
            index = unitEnd
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    // MARK: - Addresses

    /// The bare addresses in a field like `Alice <alice@example.com>, bob@example.com`.
    static func addresses(in field: String) -> [String] {
        splitAddressList(field).map { parseAddress($0).address }.filter { !$0.isEmpty }
    }

    /// Splits on commas that aren't inside quotes, so `"Doe, Jane" <jane@x>` stays whole.
    static func splitAddressList(_ field: String) -> [String] {
        var entries: [String] = []
        var current = ""
        var inQuotes = false
        for character in field {
            if character == "\"" { inQuotes.toggle() }
            if character == "," && !inQuotes {
                entries.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        entries.append(current)
        return entries
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Splits `Name <address>` into its parts. A bare address has no name.
    static func parseAddress(_ entry: String) -> (name: String, address: String) {
        if let open = entry.lastIndex(of: "<"),
           let close = entry.lastIndex(of: ">"),
           open < close {
            let address = String(entry[entry.index(after: open)..<close])
                .trimmingCharacters(in: .whitespaces)
            var name = String(entry[..<open]).trimmingCharacters(in: .whitespaces)
            if name.count >= 2, name.hasPrefix("\""), name.hasSuffix("\"") {
                name = String(name.dropFirst().dropLast())
            }
            return (name, address)
        }
        return ("", entry.trimmingCharacters(in: .whitespaces))
    }

    static func encodeAddressList(_ field: String) -> String {
        splitAddressList(field)
            .map { entry in
                let (name, address) = parseAddress(entry)
                return encodeAddress(name: name, address: address)
            }
            .joined(separator: ",\r\n ")   // one address per line keeps long lists in bounds
    }

    static func encodeAddress(name: String, address: String) -> String {
        if name.isEmpty { return address }
        if isASCII(name) {
            let escaped = name
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\" <\(address)>"
        }
        return encodeHeaderText(name) + " <\(address)>"
    }

    // MARK: - Encoding

    static func isASCII(_ text: String) -> Bool {
        text.utf8.allSatisfy { $0 < 128 }
    }

    /// Leaves ASCII alone; otherwise encodes as one or more `=?utf-8?B?...?=` words,
    /// each short enough to keep header lines under the 78-character limit.
    static func encodeHeaderText(_ text: String) -> String {
        if isASCII(text) { return text }
        var words: [String] = []
        var chunk = ""
        for character in text {
            // 39 bytes of UTF-8 become 52 base64 characters: 64 with the wrapper, leaving
            // room for a header name like "Subject: " on the same line.
            if chunk.utf8.count + String(character).utf8.count > 39 {
                words.append(chunk)
                chunk = ""
            }
            chunk.append(character)
        }
        if !chunk.isEmpty { words.append(chunk) }
        return words
            .map { "=?utf-8?B?" + Data($0.utf8).base64EncodedString() + "?=" }
            .joined(separator: "\r\n ")
    }

    /// Encodes text as quoted-printable with CRLF line endings and lines of at most 76 characters.
    static func quotedPrintable(_ text: String) -> String {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        var output: [String] = []
        for line in lines {
            var encodedLine = ""
            var current = ""
            let bytes = Array(line.utf8)
            for (index, byte) in bytes.enumerated() {
                let isLast = index == bytes.count - 1
                let isPrintable = (byte >= 33 && byte <= 126 && byte != UInt8(ascii: "="))
                let isSpace = byte == 32 || byte == 9
                let piece: String
                if isPrintable || (isSpace && !isLast) {
                    piece = String(Character(Unicode.Scalar(byte)))
                } else {
                    // Non-ASCII, "=", control characters, and trailing spaces must be encoded.
                    piece = String(format: "=%02X", byte)
                }
                if current.count + piece.count > 75 {
                    encodedLine += current + "=\r\n"   // soft line break
                    current = ""
                }
                current += piece
            }
            encodedLine += current
            output.append(encodedLine)
        }
        return output.joined(separator: "\r\n")
    }

    static func rfc5322Date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }

    /// A unique Message-ID in the sending address's domain.
    static func makeMessageID(for address: String) -> String {
        let domain = address.split(separator: "@").last.map { String($0) } ?? "localhost"
        return "<\(UUID().uuidString)@\(domain)>"
    }
}

// MARK: - Forgotten attachments

extension MessageComposer {
    /// Whether the text you wrote (not the quoted original, nor a message you're forwarding)
    /// talks about attaching something, for the "you mentioned an attachment" reminder.
    /// (Compose passes the body without its signature.)
    nonisolated static func mentionsAttachment(_ body: String) -> Bool {
        let ownText = (body.components(separatedBy: forwardMarker).first ?? body)
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix(">") }
            .joined(separator: "\n")
        return ownText.range(of: #"\b(attach(ed|ment|ments|ing)?|enclosed)\b"#,
                             options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// Saves and deletes drafts in the Drafts mailbox. Work for one draft runs one step at a time,
/// in the order asked, so a delete after sending waits for any save still under way, and a late
/// save can't bring a sent message back. If the From: account changed since the last save, the
/// copy in the old account's Drafts is removed once the new one is saved. (A redirect is never
/// saved: there's nothing of yours in it to keep.)
nonisolated final class DraftKeeper: @unchecked Sendable {
    static let shared = DraftKeeper()

    private let lock = NSLock()
    /// The last step queued for each draft (by Message-ID).
    private var lastStep: [String: Task<Void, Never>] = [:]
    /// The account each draft was last saved in.
    private var savedIn: [String: UUID] = [:]

    /// Saves the draft as it is now. Throws if this save fails.
    func save(_ draft: Draft) async throws {
        guard !draft.isRedirect, let messageID = draft.messageID, let account = Accounts.account(draft.accountID) else { return }
        var message = MessageComposer.render(draft, from: account)
        if draft.encrypt { message = try Outbox.encryptDraft(message, draft: draft, account: account) }
        try await queue(messageID) { [self] in
            try await MailClient.saveDraft(message, messageID: messageID, account: account)
            let previous = swapSavedAccount(messageID, to: account.id)
            if let previous, previous != account.id, let old = Accounts.account(previous) {
                try? await MailClient.deleteDraft(messageID: messageID, account: old)
            }
        }
    }

    /// Deletes every saved copy of the draft (`sent`: it's just been sent from its account).
    func delete(_ draft: Draft, sent: Bool = false) async throws {
        guard !draft.isRedirect, let messageID = draft.messageID else { return }
        try await queue(messageID) { [self] in
            let previous = swapSavedAccount(messageID, to: nil)
            var accounts = [draft.accountID]
            if let previous, previous != draft.accountID { accounts.append(previous) }
            for id in accounts {
                if let account = Accounts.account(id) {
                    try await MailClient.deleteDraft(messageID: messageID, account: account, afterSending: sent && id == draft.accountID)
                }
            }
        }
    }

    private func swapSavedAccount(_ messageID: String, to account: UUID?) -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        let previous = savedIn[messageID]
        savedIn[messageID] = account
        return previous
    }

    /// Runs `step` after every step already queued for this draft, and returns its outcome.
    private func queue(_ messageID: String, _ step: @escaping @Sendable () async throws -> Void) async throws {
        lock.lock()
        let previous = lastStep[messageID]
        let run = Task<Result<Void, any Error>, Never> {
            await previous?.value
            do {
                try await step()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        lastStep[messageID] = Task { _ = await run.value }
        lock.unlock()
        try await run.value.get()
    }
}

nonisolated enum OutboxError: Error, CustomStringConvertible {
    case noRecipients
    /// The account the draft was going out from has been removed in Settings.
    case accountRemoved
    case sentButNotSaved(folder: String, reason: String)
    /// Signing or encrypting failed; nothing was sent.
    case securing(String)
    /// A draft to be encrypted couldn't be encrypted to you, so it wasn't saved.
    case draftNotEncrypted(String)

    var description: String {
        switch self {
        case .draftNotEncrypted(let reason):
            return String(localized: "Not saved: it\u{2019}s to be encrypted, so the draft is too, but \(reason)")
        case .noRecipients:
            return String(localized: "Add at least one recipient.")
        case .accountRemoved:
            return String(localized: "The account this was going out from has been removed. Choose another in From:.")
        case .sentButNotSaved(let folder, let reason):
            return String(localized: "Sent, but a copy couldn't be saved to \(folder): \(reason)")
        case .securing(let reason):
            return String(localized: "Not sent. \(reason)")
        }
    }
}

/// Sends a draft from its account and files a copy in that account's Sent mailbox (unless the
/// server does that itself).
///
/// The SMTP envelope is always from the account's own address (the one it logs in as), whatever
/// identity is in From:, since that's the address servers accept mail from; bounces come back
/// to it.
nonisolated enum Outbox {
    static func send(_ draft: Draft) async throws {
        let recipients = MessageComposer.addresses(in: draft.to) + MessageComposer.addresses(in: draft.cc)
        guard !recipients.isEmpty else { throw OutboxError.noRecipients }
        guard let account = Accounts.account(draft.accountID) else { throw OutboxError.accountRemoved }

        var message = MessageComposer.render(draft, from: account)
        if draft.sign || draft.encrypt {
            message = try secure(message, draft: draft, account: account, recipients: recipients)
        }
        try await SMTPClient.send(message, from: account.address, to: recipients, using: account.smtp)

        // Gmail already files everything sent through it; a second copy would be a duplicate.
        guard !account.serverSavesSentMail else { return }
        do {
            try await MailClient.saveToSent(message, account: account)
        } catch {
            throw OutboxError.sentButNotSaved(folder: account.sentFolder.displayName, reason: friendlyDescription(of: error))
        }
    }
}

extension Outbox {
    /// Signs and/or encrypts the rendered message (SMIME.swift, or PGPSend.swift), or throws:
    /// it's never sent unsigned or unencrypted when that was asked for. Encrypted mail is
    /// encrypted to you too, so the Sent copy can be read.
    static func secure(_ message: Data, draft: Draft, account: AccountSettings, recipients: [String]) throws -> Data {
        let address = Identities.identity(draft.identityID, in: account).address
        if draft.secureWith == .pgp {
            return try securePGP(message, draft: draft, address: address, recipients: recipients,
                                 protectingSubject: account.protectsSubject)
        }
        guard let signer = SMIME.signingIdentity(for: address) else {
            throw OutboxError.securing(SMIMEError.noIdentity(address).description)
        }
        var certificates: [SecCertificate] = []
        if draft.encrypt {
            let unique = Array(Set(recipients.map { $0.lowercased() })).sorted()
            let missing = SMIME.missingCertificates(unique)
            guard missing.isEmpty else { throw OutboxError.securing(SMIMEError.missingCertificates(missing).description) }
            certificates = unique.compactMap(SMIME.encryptionCertificate)
            if let own = SMIME.certificate(of: signer) { certificates.append(own) }
        }
        do {
            return try SMIME.secure(message, signWith: draft.sign ? signer : nil, encryptTo: certificates,
                                    protectingSubject: account.protectsSubject)
        } catch {
            throw OutboxError.securing(friendlyDescription(of: error))
        }
    }
}

extension Outbox {
    /// A draft that's to be encrypted is saved encrypted to you alone (unsigned), so what it
    /// says, a reply's quote of encrypted mail included, never sits readable in Drafts on the
    /// server. It reopens like any encrypted mail. Throws rather than save it readable.
    static func encryptDraft(_ message: Data, draft: Draft, account: AccountSettings) throws -> Data {
        let address = Identities.identity(draft.identityID, in: account).address
        do {
            if draft.secureWith == .pgp {
                guard let own = PGPKeys.privateKey(for: address).flatMap({ try? PGP.publicKey($0) }) else {
                    throw OutboxError.draftNotEncrypted(String(localized: "there\u{2019}s no PGP key for \(address) here (Settings \u{25B8} Privacy)."))
                }
                return try PGP.secure(message, signWith: nil, encryptTo: [own], protectingSubject: account.protectsSubject)
            }
            guard let identity = SMIME.signingIdentity(for: address), let own = SMIME.certificate(of: identity) else {
                throw OutboxError.draftNotEncrypted(String(localized: "there\u{2019}s no S/MIME certificate with its private key for \(address) in your Keychain."))
            }
            return try SMIME.secure(message, signWith: nil, encryptTo: [own], protectingSubject: account.protectsSubject)
        } catch let error as OutboxError {
            throw error
        } catch {
            throw OutboxError.draftNotEncrypted(friendlyDescription(of: error))
        }
    }
}

extension Outbox {
    /// PGP/MIME: signed with your key for From's address, encrypted to each recipient's keys
    /// and yours.
    static func securePGP(_ message: Data, draft: Draft, address: String, recipients: [String],
                          protectingSubject: Bool) throws -> Data {
        guard let signer = PGPKeys.privateKey(for: address) else {
            throw OutboxError.securing(String(localized: "There\u{2019}s no PGP key for \(address) here (Settings \u{25B8} Privacy)."))
        }
        var keys: [String] = []
        if draft.encrypt {
            let unique = Array(Set(recipients.map { $0.lowercased() })).sorted()
            let missing = PGPKeys.missingKeys(unique)
            guard missing.isEmpty else {
                throw OutboxError.securing(String(localized: "No PGP key for \(missing.formatted(.list(type: .and))), so it can\u{2019}t be encrypted to them."))
            }
            keys = unique.flatMap(PGPKeys.encryptionKeys(for:))
            if let own = try? PGP.publicKey(signer) { keys.append(own) }
        }
        do {
            return try PGP.secure(message, signWith: draft.sign ? signer : nil, encryptTo: keys, protectingSubject: protectingSubject)
        } catch {
            throw OutboxError.securing(friendlyDescription(of: error))
        }
    }
}

extension ParsedMessage {
    /// How it was encrypted, if it was (and opened here).
    var encryptedWith: SecureMethod? {
        guard let security, security.encrypted, security.problem == nil else { return nil }
        return security.kind == .pgp ? .pgp : .smime
    }

    /// The sender's bare address, lowercased ("alice@example.com"), for per-sender settings.
    var senderAddress: String {
        MessageComposer.addresses(in: from).first?.lowercased() ?? ""
    }
}
