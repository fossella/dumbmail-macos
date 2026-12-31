import Foundation
import UniformTypeIdentifiers

/// A message decoded for display: the main headers, a plain-text body, the HTML version if
/// there is one, and any attached files.
nonisolated struct ParsedMessage: Sendable {
    let from: String
    let to: String
    let cc: String
    let date: String
    let subject: String
    let replyTo: String
    let messageID: String
    let inReplyTo: String
    let references: String
    /// Mailing-list headers (RFC 2369, RFC 8058, RFC 2919), for the Unsubscribe button.
    let listUnsubscribe: String
    let listUnsubscribePost: String
    let listID: String
    /// Readable text: the plain-text part, or text extracted from the HTML if there's no plain part.
    /// Also what replies quote.
    var body: String
    /// `body` with web addresses and email addresses made into clickable links.
    var linkedBody: AttributedString
    /// Whether `body` came from a real plain-text part (rather than from the HTML).
    let hasPlainText: Bool
    /// The HTML part, with pictures embedded in the message (cid: links) turned into data: URLs
    /// so they show without contacting anyone. Nil for plain-text-only messages.
    let html: String?
    /// Files attached to the message, in the order they appear. Pictures the HTML shows in
    /// place aren't included.
    let attachments: [Attachment]
    /// More list headers (RFC 2369): where to post (Reply to List), the archive, help, and the
    /// list's owner, as the header has them ("<mailto:…>, <https://…>"). MailingList.swift.
    var listPost: String = ""
    var listArchive: String = ""
    var listHelp: String = ""
    var listOwner: String = ""
    /// The messages inside, when this is a digest (MIME or Mailman plain text); empty otherwise.
    var digest: [DigestEntry] = []
    /// S/MIME: signed, encrypted, and how that checked out (SMIME.swift). Nil for ordinary mail.
    var security: MessageSecurity?
    /// The calendar invitation it carries (CalendarInvite.swift), shown as a card; its .ics
    /// files are then left out of `attachments`. Nil for ordinary mail.
    var invite: CalendarInvite?
    /// Every header as it arrived (the outermost ones, before any S/MIME or PGP layer is
    /// undone), for View ▸ Show All Headers; "" when there's no source to show.
    var allHeaders: String = ""
}

/// A file attached to a received message, already decoded.
nonisolated struct Attachment: Identifiable, Sendable {
    /// Its position in the message, starting at 1.
    let id: Int
    /// A name that's safe to save under: no folders, no leading dots, never empty.
    let filename: String
    /// The MIME type as the sender gave it, such as "application/pdf".
    let mimeType: String
    let data: Data

    var size: Int { data.count }
}

/// A small MIME decoder: enough to read real-world mail as plain text.
///
/// Approach: the raw message is read as Latin-1, which maps every byte to exactly one
/// character, so the MIME structure can be split with ordinary string operations without
/// losing anything. Each text part is then turned back into bytes, its transfer encoding
/// (base64 / quoted-printable) is undone, and its charset is applied.
nonisolated enum MessageParser {

    /// Signed and encrypted mail (S/MIME) is first verified or decrypted (SMIME.swift); what's
    /// parsed is the message as it was meant to be read.
    static func parse(_ raw: Data) -> ParsedMessage {
        let unwrapped = SMIME.unwrap(raw, other: PGP.unwrapLayer)   // S/MIME, and PGP (PGP.swift)
        var message = parseEntityMessage(unwrapped.raw)
        message.security = unwrapped.security
        message.allHeaders = headerBlock(of: raw)
        if let problem = unwrapped.security?.problem {
            message.body = problem
            message.linkedBody = AttributedString(problem)
        }
        return message
    }

    /// The raw header section: everything before the first blank line, folded lines kept.
    /// Read as UTF-8 when it is (some senders put raw UTF-8 in headers), else Latin-1.
    static func headerBlock(of raw: Data) -> String {
        let end = raw.firstRange(of: Data("\r\n\r\n".utf8))?.lowerBound
            ?? raw.firstRange(of: Data("\n\n".utf8))?.lowerBound
            ?? raw.endIndex
        let bytes = raw[raw.startIndex..<end]
        let text = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) ?? ""
        return text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    private static func parseEntityMessage(_ raw: Data) -> ParsedMessage {
        let text = (String(data: raw, encoding: .isoLatin1) ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n")
        let (headers, body) = parseEntity(text)

        func header(_ name: String) -> String {
            guard let value = headers[name] else { return "" }
            // Some senders put raw UTF-8 in headers; try that before falling back.
            let utf8 = value.data(using: .isoLatin1).flatMap { String(data: $0, encoding: .utf8) } ?? value
            return decodeEncodedWords(utf8)
        }

        let plain = findPart(headers, body, wanting: "text/plain")
        let htmlSource = findPart(headers, body, wanting: "text/html")
        let content = plain
            ?? htmlSource.map(plainText(fromHTML:))
            ?? String(localized: "(This message has no readable text.)")
        let html = htmlSource.map { embedInlineImages(in: $0, images: inlineImages(headers, body)) }
        let invite = invitation(headers, body)
        var files = attachments(headers, body, html: htmlSource)
        if invite != nil {
            files.removeAll { isCalendar(type: $0.mimeType, filename: $0.filename) }
        }

        var message = ParsedMessage(
            from: header("from"),
            to: header("to"),
            cc: header("cc"),
            date: header("date"),
            subject: header("subject"),
            replyTo: header("reply-to"),
            messageID: header("message-id"),
            inReplyTo: header("in-reply-to"),
            references: header("references"),
            listUnsubscribe: header("list-unsubscribe"),
            listUnsubscribePost: header("list-unsubscribe-post"),
            listID: header("list-id"),
            body: content,
            linkedBody: linkify(content),
            hasPlainText: plain != nil,
            html: html,
            attachments: files
        )
        message.invite = invite
        message.listPost = header("list-post")
        message.listArchive = header("list-archive")
        message.listHelp = header("list-help")
        message.listOwner = header("list-owner")
        message.digest = digestEntries(headers, body, subject: header("subject"), plain: plain)
        return message
    }

    /// The words a downloaded message adds to the search index: its text (the plain-text part,
    /// or the HTML's text if there's none) plus the names of attached files; and To and Cc.
    static func searchText(_ raw: Data) -> (body: String, recipients: String) {
        let text = (String(data: raw, encoding: .isoLatin1) ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n")
        let (headers, body) = parseEntity(text)

        func header(_ name: String) -> String {
            guard let value = headers[name] else { return "" }
            let utf8 = value.data(using: .isoLatin1).flatMap { String(data: $0, encoding: .utf8) } ?? value
            return decodeEncodedWords(utf8)
        }

        // Encrypted mail (S/MIME) stays out of the index: its words are only for reading.
        let type = (headers["content-type"] ?? "").lowercased()
        if type.contains("pkcs7-mime") || type.contains("pgp-encrypted") || body.contains("-----BEGIN PGP MESSAGE-----") {
            return (" ", [header("to"), header("cc")].filter { !$0.isEmpty }.joined(separator: ", "))
        }
        let html = findPart(headers, body, wanting: "text/html")
        let content = findPart(headers, body, wanting: "text/plain") ?? html.map(plainText(fromHTML:)) ?? ""
        let names = attachments(headers, body, html: html).map(\.filename).filter { !$0.lowercased().hasSuffix(".p7s") }
        let words = names.isEmpty ? content : content + "\n" + names.joined(separator: " ")
        return (words, [header("to"), header("cc")].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    // MARK: - MIME structure

    /// Splits an entity into its headers (lowercased names, first occurrence wins) and body.
    static func parseEntity(_ text: String) -> (headers: [String: String], body: String) {
        if text.hasPrefix("\n") {
            return ([:], String(text.dropFirst()))
        }
        let headerBlock: String
        let body: String
        if let blankLine = text.range(of: "\n\n") {
            headerBlock = String(text[..<blankLine.lowerBound])
            body = String(text[blankLine.upperBound...])
        } else {
            headerBlock = text
            body = ""
        }

        // Unfold continuation lines (lines starting with a space or tab).
        let unfolded = headerBlock
            .replacingOccurrences(of: "\n ", with: " ")
            .replacingOccurrences(of: "\n\t", with: " ")

        var headers: [String: String] = [:]
        for line in unfolded.components(separatedBy: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if headers[name] == nil {
                headers[name] = value
            }
        }
        return (headers, body)
    }

    /// Parses `type/subtype; key=value; ...`. A missing Content-Type means text/plain.
    /// (Also used for Content-Disposition, which has the same shape: `attachment; filename=...`.)
    static func parseContentType(_ value: String?) -> (type: String, params: [String: String]) {
        guard let value else { return ("text/plain", [:]) }

        // Split on semicolons, except inside quoted values (a file name may contain one).
        var pieces: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for character in value {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            if character == "\\" && inQuotes {
                current.append(character)
                escaped = true
                continue
            }
            if character == "\"" { inQuotes.toggle() }
            if character == ";" && !inQuotes {
                pieces.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        pieces.append(current)

        let type = pieces[0].trimmingCharacters(in: .whitespaces).lowercased()
        var params: [String: String] = [:]
        for piece in pieces.dropFirst() {
            guard let equals = piece.firstIndex(of: "=") else { continue }
            let key = piece[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            var paramValue = piece[piece.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if paramValue.count >= 2, paramValue.hasPrefix("\""), paramValue.hasSuffix("\"") {
                paramValue = unescapeQuoted(String(paramValue.dropFirst().dropLast()))
            }
            params[key] = paramValue
        }
        return (type.isEmpty ? "text/plain" : type, params)
    }

    /// Inside a quoted value, a backslash makes the next character literal: `photo \"1\".png`
    /// means `photo "1".png`.
    static func unescapeQuoted(_ text: String) -> String {
        var result = ""
        var escaped = false
        for character in text {
            if escaped {
                result.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        return result
    }

    /// Finds the first non-attachment part of the wanted type, descending into multiparts,
    /// and returns its decoded text.
    static func findPart(_ headers: [String: String], _ body: String, wanting: String) -> String? {
        let (type, params) = parseContentType(headers["content-type"])

        if type.hasPrefix("multipart/") {
            guard let boundary = params["boundary"] else { return nil }
            for part in splitMultipart(body, boundary: boundary) {
                let (partHeaders, partBody) = parseEntity(part)
                if let found = findPart(partHeaders, partBody, wanting: wanting) {
                    return found
                }
            }
            return nil
        }

        guard type == wanting else { return nil }
        if isAttachmentDisposition(headers) {
            return nil
        }
        let bytes = decodeTransferEncoding(body, encoding: headers["content-transfer-encoding"])
        return decodeCharset(bytes, charset: params["charset"])
    }

    static func isAttachmentDisposition(_ headers: [String: String]) -> Bool {
        guard let disposition = headers["content-disposition"] else { return false }
        return parseContentType(disposition).type == "attachment"
    }

    /// Finds web and email addresses in plain text and turns them into links.
    static func linkify(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return result
        }
        let whole = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, range: whole) {
            guard let url = match.url,
                  let range = Range(match.range, in: text),
                  let linkRange = Range(range, in: result) else { continue }
            result[linkRange].link = url
        }
        return result
    }

    /// Every image part with a Content-ID, keyed by that ID (without the angle brackets),
    /// as a data: URL. HTML refers to these as "cid:<ID>".
    static func inlineImages(_ headers: [String: String], _ body: String) -> [String: String] {
        var images: [String: String] = [:]
        func visit(_ headers: [String: String], _ body: String) {
            let (type, params) = parseContentType(headers["content-type"])
            if type.hasPrefix("multipart/") {
                guard let boundary = params["boundary"] else { return }
                for part in splitMultipart(body, boundary: boundary) {
                    let (partHeaders, partBody) = parseEntity(part)
                    visit(partHeaders, partBody)
                }
                return
            }
            guard type.hasPrefix("image/"), let contentID = headers["content-id"] else { return }
            let id = contentID.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))
            let data = decodeTransferEncoding(body, encoding: headers["content-transfer-encoding"])
            images[id] = "data:\(type);base64,\(data.base64EncodedString())"
        }
        visit(headers, body)
        return images
    }

    /// Replaces "cid:" references in HTML with the matching embedded pictures.
    static func embedInlineImages(in html: String, images: [String: String]) -> String {
        var result = html
        for (id, dataURL) in images {
            result = result.replacingOccurrences(of: "cid:" + id, with: dataURL, options: .caseInsensitive)
        }
        return result
    }

    /// Returns the raw text of each part between `--boundary` delimiters.
    static func splitMultipart(_ body: String, boundary: String) -> [String] {
        let sections = ("\n" + body).components(separatedBy: "\n--" + boundary)
        var parts: [String] = []
        for section in sections.dropFirst() {          // index 0 is the preamble
            if section.hasPrefix("--") { break }      // closing delimiter
            if let newline = section.firstIndex(of: "\n") {
                parts.append(String(section[section.index(after: newline)...]))
            }
        }
        return parts
    }

    // MARK: - Attachments

    /// Digital signatures travel as parts of their own; they aren't files anyone wants.
    static let signatureTypes: Set<String> = [
        "application/pkcs7-signature", "application/x-pkcs7-signature", "application/pgp-signature",
    ]

    /// Every attached file, in order. What isn't an attachment: the first plain-text and first
    /// HTML part (the message itself), other unnamed text parts (more of the message), pictures
    /// the HTML shows in place (by Content-ID), and signatures. Anything marked as an attachment
    /// counts, whatever its type.
    static func attachments(_ headers: [String: String], _ body: String, html: String?) -> [Attachment] {
        var found: [Attachment] = []
        var sawPlain = false
        var sawHTML = false

        func visit(_ headers: [String: String], _ body: String) {
            let (type, params) = parseContentType(headers["content-type"])
            if type.hasPrefix("multipart/") {
                guard let boundary = params["boundary"] else { return }
                for part in splitMultipart(body, boundary: boundary) {
                    let (partHeaders, partBody) = parseEntity(part)
                    visit(partHeaders, partBody)
                }
                return
            }

            let markedAttachment = isAttachmentDisposition(headers)
            let dispositionParams = parseContentType(headers["content-disposition"] ?? "inline").params
            let name = parameter("filename", in: dispositionParams) ?? parameter("name", in: params)

            if !markedAttachment {
                // The same parts findPart picks as the message text.
                if type == "text/plain" && !sawPlain { sawPlain = true; return }
                if type == "text/html" && !sawHTML { sawHTML = true; return }
                if type.hasPrefix("text/") && name == nil { return }
                if type.hasPrefix("image/"), let contentID = headers["content-id"], let html {
                    let id = contentID.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))
                    if !id.isEmpty && html.range(of: "cid:" + id, options: .caseInsensitive) != nil { return }
                }
                if signatureTypes.contains(type) { return }
            }

            let data = decodeTransferEncoding(body, encoding: headers["content-transfer-encoding"])
            var suggested = name
            if suggested == nil && type == "message/rfc822" {
                // A forwarded message: name it after its subject.
                let inner = parseEntity(String(data: data, encoding: .isoLatin1) ?? "").headers
                let subject = decodeEncodedWords(inner["subject"] ?? "")
                suggested = (subject.isEmpty ? String(localized: "Forwarded message") : subject) + ".eml"
            }
            found.append(Attachment(
                id: found.count + 1,
                filename: safeFilename(suggested, mimeType: type, number: found.count + 1),
                mimeType: type,
                data: data
            ))
        }

        visit(headers, body)
        return found
    }

    /// A MIME parameter, decoding every way names arrive in practice:
    /// - `filename*=utf-8''Caf%C3%A9.pdf` (RFC 2231),
    /// - long names split as `filename*0*=…; filename*1*=…` (RFC 2231 continuations),
    /// - `name="=?utf-8?B?…?="` (RFC 2047 encoded words, technically wrong but very common),
    /// - plain quoted names, including raw UTF-8.
    static func parameter(_ name: String, in params: [String: String]) -> String? {
        if let value = params[name + "*"] {
            return decodeExtendedValue(value)
        }

        var pieces: [(value: String, isEncoded: Bool)] = []
        var index = 0
        while true {
            if let value = params["\(name)*\(index)*"] {
                pieces.append((value, true))
            } else if let value = params["\(name)*\(index)"] {
                pieces.append((value, false))
            } else {
                break
            }
            index += 1
        }
        if !pieces.isEmpty {
            var charset = "utf-8"
            var bytes: [UInt8] = []
            for (position, piece) in pieces.enumerated() {
                if piece.isEncoded {
                    var value = piece.value
                    if position == 0 {
                        // The first encoded piece starts with charset'language'.
                        let parts = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                        if parts.count == 3 {
                            if !parts[0].isEmpty { charset = String(parts[0]) }
                            value = String(parts[2])
                        }
                    }
                    bytes += percentDecode(value)
                } else {
                    bytes += Array(piece.value.data(using: .isoLatin1) ?? Data())
                }
            }
            return decodeCharset(Data(bytes), charset: charset)
        }

        if let value = params[name] {
            let utf8 = value.data(using: .isoLatin1).flatMap { String(data: $0, encoding: .utf8) } ?? value
            return decodeEncodedWords(utf8)
        }
        return nil
    }

    /// Decodes an RFC 2231 value: `charset'language'percent-encoded-text`.
    static func decodeExtendedValue(_ value: String) -> String {
        let parts = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return value }
        let charset = parts[0].isEmpty ? "us-ascii" : String(parts[0])
        return decodeCharset(Data(percentDecode(String(parts[2]))), charset: charset)
    }

    /// Turns "%XX" into bytes; everything else is taken as it is (one Latin-1 character per byte).
    static func percentDecode(_ text: String) -> [UInt8] {
        let scalars = Array(text.unicodeScalars)
        var output: [UInt8] = []
        var i = 0
        while i < scalars.count {
            if scalars[i] == "%", i + 2 < scalars.count,
               let byte = UInt8(String(Character(scalars[i + 1])) + String(Character(scalars[i + 2])), radix: 16) {
                output.append(byte)
                i += 3
            } else {
                output.append(UInt8(truncatingIfNeeded: scalars[i].value))
                i += 1
            }
        }
        return output
    }

    /// A file name that's safe to save under: no folder separators or control characters,
    /// no leading dots (which would hide the file), at most 200 characters, and never empty
    /// ("Attachment 2.pdf", from the type, if the sender gave no name).
    static func safeFilename(_ name: String?, mimeType: String, number: Int) -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        var cleaned = (name ?? "")
            .components(separatedBy: unsafe)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.count > 200 {
            // Keep the extension when shortening.
            let ext = (cleaned as NSString).pathExtension
            let keep = 200 - (ext.isEmpty ? 0 : ext.count + 1)
            cleaned = String(cleaned.prefix(keep)) + (ext.isEmpty ? "" : "." + ext)
        }
        if cleaned.isEmpty {
            let ext = UTType(mimeType: mimeType)?.preferredFilenameExtension
            cleaned = "Attachment \(number)" + (ext.map { "." + $0 } ?? "")
        }
        return cleaned
    }

    // MARK: - Decoding

    static func decodeTransferEncoding(_ text: String, encoding: String?) -> Data {
        let name = (encoding ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        switch name {
        case "base64":
            return Data(base64Encoded: text, options: .ignoreUnknownCharacters) ?? Data()
        case "quoted-printable":
            return Data(decodeQuotedPrintable(text))
        default:
            return text.data(using: .isoLatin1) ?? Data()
        }
    }

    static func decodeQuotedPrintable(_ text: String) -> [UInt8] {
        let scalars = Array(text.unicodeScalars)
        var output: [UInt8] = []
        output.reserveCapacity(scalars.count)
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if scalar == "=" {
                // "=" at the end of a line is a soft line break.
                if i + 1 < scalars.count, scalars[i + 1] == "\n" {
                    i += 2
                    continue
                }
                // "=XX" is a hex-encoded byte.
                if i + 2 < scalars.count {
                    let hex = String(Character(scalars[i + 1])) + String(Character(scalars[i + 2]))
                    if let byte = UInt8(hex, radix: 16) {
                        output.append(byte)
                        i += 3
                        continue
                    }
                }
            }
            output.append(UInt8(truncatingIfNeeded: scalar.value))
            i += 1
        }
        return output
    }

    static func decodeCharset(_ data: Data, charset: String?) -> String {
        let name = (charset ?? "utf-8").trimmingCharacters(in: .whitespaces).lowercased()
        var encoding = String.Encoding.utf8
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        if cfEncoding != kCFStringEncodingInvalidId {
            encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
        }
        return String(data: data, encoding: encoding)
            ?? String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
    }

    /// Decodes RFC 2047 "encoded words" such as `=?utf-8?q?Caf=C3=A9?=` in headers.
    static func decodeEncodedWords(_ text: String) -> String {
        guard text.contains("=?"),
              let regex = try? NSRegularExpression(pattern: "=\\?([^?]+)\\?([bBqQ])\\?([^?]*)\\?=")
        else { return text }

        // Whitespace between two adjacent encoded words is not part of the text.
        let collapsed = text.replacingOccurrences(
            of: "\\?=\\s+=\\?", with: "?==?", options: .regularExpression)
        let ns = collapsed as NSString
        var result = ""
        var last = 0
        for match in regex.matches(in: collapsed, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let charset = ns.substring(with: match.range(at: 1))
            let mode = ns.substring(with: match.range(at: 2)).lowercased()
            let payload = ns.substring(with: match.range(at: 3))
            let bytes: Data
            if mode == "b" {
                bytes = Data(base64Encoded: payload, options: .ignoreUnknownCharacters) ?? Data()
            } else {
                bytes = Data(decodeQuotedPrintable(payload.replacingOccurrences(of: "_", with: " ")))
            }
            result += decodeCharset(bytes, charset: charset)
            last = match.range.location + match.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    /// The text of a message that has only HTML (HTMLText.swift: laid out as a browser would,
    /// without rendering or loading anything, so remote images and scripts can't run).
    static func plainText(fromHTML html: String) -> String {
        HTMLText.plainText(fromHTML: html)
    }
}
