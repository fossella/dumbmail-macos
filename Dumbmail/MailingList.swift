import SwiftUI

/// Mailing lists beyond Unsubscribe: Reply to List (List-Post), the list's archive, help, and
/// owner (List-Archive, List-Help, List-Owner; RFC 2369), and digests read one message at a
/// time. A digest is either a MIME digest (multipart/digest, each part a message) or a plain-
/// text one in Mailman's form ("Message: 1", its headers, its text, then a line of dashes).
nonisolated enum MailingList {
    /// The addresses in an RFC 2369 header ("<mailto:list@x.org>, <https://x.org/list>"), in
    /// order. "NO" (posting not allowed) gives none.
    static func links(in header: String) -> [URL] {
        var urls: [URL] = []
        var rest = Substring(header)
        while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">") {
            let text = rest[rest.index(after: open)..<close].filter { !$0.isWhitespace }
            if let url = URL(string: String(text)), let scheme = url.scheme?.lowercased(),
               ["mailto", "http", "https"].contains(scheme) {
                urls.append(url)
            }
            rest = rest[rest.index(after: close)...]
        }
        return urls
    }

    /// The list's posting address (List-Post's mailto:), or nil if posting isn't open to you.
    static func postingAddress(_ header: String) -> String? {
        guard let mailto = links(in: header).first(where: { $0.scheme?.lowercased() == "mailto" }) else { return nil }
        let text = mailto.absoluteString.dropFirst("mailto:".count)
        let address = text.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
        let decoded = address.removingPercentEncoding ?? address
        return decoded.contains("@") ? decoded : nil
    }

    /// A web page from the header if there is one, else its first address (help, owner).
    static func bestLink(_ header: String) -> URL? {
        let all = links(in: header)
        return all.first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") } ?? all.first
    }

    // MARK: - Plain-text digests

    /// Whether a line is a digest's divider (a row of 30 or more dashes).
    static func isDivider(_ line: Substring) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= 30 && trimmed.allSatisfy { $0 == "-" }
    }

    /// The messages in a Mailman-style plain-text digest, or none if it isn't one (fewer than
    /// two "Message: N" sections). The table of contents and the footer are left out.
    static func plainDigest(_ text: String) -> [DigestEntry] {
        var sections: [[Substring]] = [[]]
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if isDivider(line) {
                sections.append([])
            } else {
                sections[sections.count - 1].append(line)
            }
        }
        var entries: [DigestEntry] = []
        for section in sections {
            var lines = section.drop { $0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard let first = lines.first,
                  first.range(of: #"^Message:\s*\d+\s*$"#, options: .regularExpression) != nil else { continue }
            lines = lines.dropFirst()
            let rest = lines.joined(separator: "\n")
            let (headers, body) = MessageParser.parseEntity(rest)
            func header(_ name: String) -> String { MessageParser.decodeEncodedWords(headers[name] ?? "") }
            entries.append(DigestEntry(
                id: entries.count + 1,
                from: header("from"), to: header("to"), cc: header("cc"), date: header("date"),
                subject: header("subject"), messageID: header("message-id"),
                inReplyTo: header("in-reply-to"), references: header("references"),
                body: body.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return entries.count >= 2 ? entries : []
    }
}

/// One message inside a digest.
nonisolated struct DigestEntry: Identifiable, Sendable, Equatable {
    let id: Int
    let from: String
    let to: String
    let cc: String
    let date: String
    let subject: String
    let messageID: String
    let inReplyTo: String
    let references: String
    let body: String

    /// The sender's name, or their address ("Alice <a@x>" → "Alice").
    var sender: String {
        let parts = AddressBookNames.split(from)
        return parts.name.isEmpty ? parts.address : parts.name
    }

    /// As a message of its own, for replying and quoting (the digest's list headers kept, so
    /// Reply to List works).
    func asMessage(in digest: ParsedMessage) -> ParsedMessage {
        var message = ParsedMessage(
            from: from, to: to.isEmpty ? digest.to : to, cc: cc, date: date, subject: subject, replyTo: "",
            messageID: messageID, inReplyTo: inReplyTo, references: references,
            listUnsubscribe: digest.listUnsubscribe, listUnsubscribePost: digest.listUnsubscribePost,
            listID: digest.listID, body: body, linkedBody: MessageParser.linkify(body), hasPlainText: true,
            html: nil, attachments: [])
        message.listPost = digest.listPost
        return message
    }
}

/// "Name <address>" split in two, without the quotes.
nonisolated enum AddressBookNames {
    static func split(_ text: String) -> (name: String, address: String) {
        if let open = text.lastIndex(of: "<"), let close = text.lastIndex(of: ">"), open < close {
            let name = text[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
            return (name, String(text[text.index(after: open)..<close]).trimmingCharacters(in: .whitespaces))
        }
        // "a@x (Alice)"
        if let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")"), open < close {
            return (String(text[text.index(after: open)..<close]), text[..<open].trimmingCharacters(in: .whitespaces))
        }
        return ("", text.trimmingCharacters(in: .whitespaces))
    }
}

extension MessageParser {
    /// The messages in a digest: the parts of a multipart/digest anywhere in the message (each
    /// a message/rfc822 unless it says otherwise), or, failing that, a plain-text digest in
    /// the text part when the subject says "digest".
    static func digestEntries(_ headers: [String: String], _ body: String, subject: String, plain: String?) -> [DigestEntry] {
        var entries: [DigestEntry] = []
        func visit(_ headers: [String: String], _ body: String, inDigest: Bool) {
            // Inside a digest, a part that doesn't say is a message.
            let declared = headers["content-type"]
            var type = "message/rfc822"
            var params: [String: String] = [:]
            if declared != nil || !inDigest {
                let parsed = parseContentType(declared)
                type = parsed.type
                params = parsed.params
            }
            if type.hasPrefix("multipart/") {
                guard let boundary = params["boundary"] else { return }
                for part in splitMultipart(body, boundary: boundary) {
                    let (partHeaders, partBody) = parseEntity(part)
                    visit(partHeaders, partBody, inDigest: type == "multipart/digest")
                }
                return
            }
            guard inDigest, type == "message/rfc822" else { return }
            let inner = String(data: decodeTransferEncoding(body, encoding: headers["content-transfer-encoding"]),
                               encoding: .isoLatin1) ?? ""
            let (innerHeaders, innerBody) = parseEntity(inner)
            func header(_ name: String) -> String {
                guard let value = innerHeaders[name] else { return "" }
                let utf8 = value.data(using: .isoLatin1).flatMap { String(data: $0, encoding: .utf8) } ?? value
                return decodeEncodedWords(utf8)
            }
            let text = findPart(innerHeaders, innerBody, wanting: "text/plain")
                ?? findPart(innerHeaders, innerBody, wanting: "text/html").map(plainText(fromHTML:))
                ?? ""
            entries.append(DigestEntry(
                id: entries.count + 1, from: header("from"), to: header("to"), cc: header("cc"), date: header("date"),
                subject: header("subject"), messageID: header("message-id"), inReplyTo: header("in-reply-to"),
                references: header("references"), body: text.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        visit(headers, body, inDigest: false)
        if !entries.isEmpty { return entries }
        guard subject.lowercased().contains("digest"), let plain else { return [] }
        return MailingList.plainDigest(plain)
    }
}

// MARK: - In the reader

/// A digest in the reader: its contents, then one message at a time (Contents, previous and
/// next), each with Reply (to its author) and Reply to List.
struct DigestView: View {
    let digest: ParsedMessage
    let fontSize: Double
    let monospaced: Bool
    let onOpenLink: (URL) -> Void
    /// Opens Compose with a reply (nil when replying isn't possible here).
    let onReply: ((ParsedMessage, Bool) -> Void)?
    @State private var shown: Int?

    init(digest: ParsedMessage, fontSize: Double, monospaced: Bool, onOpenLink: @escaping (URL) -> Void,
         onReply: ((ParsedMessage, Bool) -> Void)?) {
        self.digest = digest
        self.fontSize = fontSize
        self.monospaced = monospaced
        self.onOpenLink = onOpenLink
        self.onReply = onReply
    }

    private var entries: [DigestEntry] { digest.digest }

    var body: some View {
        if let shown, let entry = entries.first(where: { $0.id == shown }) {
            entryView(entry)
        } else {
            contents
        }
    }

    var contents: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text("This digest has \(entries.count) messages. Choose one to read it.")
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 8)
                ForEach(entries) { entry in
                    Button {
                        shown = entry.id
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(entry.id).")
                                .foregroundStyle(.secondary)
                                .frame(width: 28, alignment: .trailing)
                            Text(entry.subject.isEmpty ? String(localized: "(no subject)") : entry.subject)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(entry.sender)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(entry.subject), from \(entry.sender)")
                }
            }
            .font(monospaced ? Brand.mono(size: fontSize) : Brand.sans(size: fontSize))
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Brand.paper)
    }

    func entryView(_ entry: DigestEntry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    shown = nil
                } label: {
                    Label("Contents", systemImage: "list.bullet")
                }
                .help("Back to the digest's contents")
                Button {
                    shown = entry.id - 1
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(entry.id <= 1)
                .help("The previous message in the digest")
                .accessibilityLabel("Previous Message")
                Button {
                    shown = entry.id + 1
                } label: {
                    Image(systemName: "chevron.down")
                }
                .disabled(entry.id >= entries.count)
                .help("The next message in the digest")
                .accessibilityLabel("Next Message")
                Text("\(entry.id) of \(entries.count)")
                    .foregroundStyle(.secondary)
                Spacer()
                if let onReply {
                    Button("Reply") { onReply(entry.asMessage(in: digest), false) }
                        .help("Reply to \(entry.sender) about this message")
                    if !digest.listPost.isEmpty {
                        Button("Reply to List") { onReply(entry.asMessage(in: digest), true) }
                            .help("Reply to the whole list about this message")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.subject.isEmpty ? String(localized: "(no subject)") : entry.subject)
                        .font(Brand.sans(.title3, weight: .semibold))
                    Text(entry.from).foregroundStyle(.secondary)
                    if !entry.date.isEmpty { Text(entry.date).foregroundStyle(.secondary).font(Brand.sans(.caption)) }
                    Text(MessageParser.linkify(entry.body))
                        .font(monospaced ? Brand.mono(size: fontSize) : Brand.sans(size: fontSize))
                        .textSelection(.enabled)
                        .padding(.top, 10)
                        .environment(\.openURL, OpenURLAction { url in
                            onOpenLink(url)
                            return .handled
                        })
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Brand.paper)
        }
    }
}
