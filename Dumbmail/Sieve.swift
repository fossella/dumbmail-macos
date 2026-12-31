import Foundation

/// Rules on the server (RFC 5228 Sieve, installed with ManageSieve, RFC 5804), so they run as
/// mail is delivered, even when dumbmail isn't open.
///
/// dumbmail keeps one script on the server, "dumbmail", made from the rules that translate:
/// searches of `from:`, `to:`, `subject:` and plain words (words need the server's "body"
/// extension), each possibly left out with `-`; and actions it can name a folder for (moving
/// needs "fileinto", marking read, flagging, or labeling needs "imap4flags"). Anything else (`has:`,
/// `is:flagged`, dates, a folder name that isn't plain ASCII) stays a rule dumbmail runs itself.
///
/// A server that already has another script active (one made in webmail, say) is left alone:
/// activating dumbmail's would switch that one off, so there every rule runs in dumbmail.
nonisolated enum Sieve {
    static let scriptName = "dumbmail"
    static let port: UInt16 = 4190

    // MARK: - Where each account stands

    struct Status: Codable, Equatable, Sendable {
        enum State: String, Codable, Sendable {
            /// Not looked into yet this time.
            case unknown
            /// No ManageSieve here (or it can't be used): every rule runs in dumbmail.
            case unavailable
            /// The server has another script active; left alone.
            case otherScript
            /// dumbmail's script is installed and active.
            case installed
            /// The last update failed; the script from the last success (if any) is still there.
            case failed
        }

        var state: State = .unknown
        /// A word of explanation for Settings ▸ Rules.
        var detail = ""
        /// The rules in the script on the server now.
        var installed: [UUID] = []
        var date: Date?
        /// The script holds the vacation reply (Vacation.swift). Nil in statuses saved before.
        var vacation: Bool?
    }

    private static func statusKey(_ account: UUID) -> String { "sieve.\(account.uuidString)" }

    static func status(for account: UUID) -> Status {
        guard let data = UserDefaults.standard.data(forKey: statusKey(account)),
              let status = try? JSONDecoder().decode(Status.self, from: data) else { return Status() }
        return status
    }

    static func save(_ status: Status, for account: UUID) {
        if let data = try? JSONEncoder().encode(status) {
            UserDefaults.standard.set(data, forKey: statusKey(account))
        }
        Task { @MainActor in NotificationCenter.default.post(name: .sieveStatusDidChange, object: nil) }
    }

    @MainActor static var startedThisLaunch = false

    // MARK: - Translating rules

    /// A string in Sieve's quoted form.
    static func quote(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// A mailbox name as Sieve wants it, from the server's own name: plain ASCII only (other
    /// names are in IMAP's modified UTF-7, which Sieve doesn't use).
    static func mailboxName(_ folder: Folder) -> String? {
        guard !folder.id.isEmpty, folder.id.allSatisfy({ $0 >= 32 && $0 < 127 }), !folder.id.contains(UInt8(ascii: "&")) else { return nil }
        return String(decoding: folder.id, as: UTF8.self)
    }

    /// One rule in Sieve: its test, its action, and the extensions they need; nil if it can't be
    /// said in Sieve with what the server offers. `destination`: where a moving rule files mail.
    /// `labels`: the labels, for a labeling rule's keyword.
    static func translate(_ rule: Rule, destination: Folder?, extensions: Set<String>,
                          labels: [MailLabel] = MailLabels.all)
        -> (test: String, action: String, requires: Set<String>)? {
        let query = SearchQuery.parse(rule.query)
        // New mail is unread and in the inbox, so `is:unread` and `in:inbox` say nothing; anything
        // else of that kind can't be tested at delivery.
        guard query.hasAttachment == nil, query.isFlagged == nil, query.before == nil, query.after == nil,
              query.isUnread != false else { return nil }
        if let folder = query.folder, folder.lowercased() != "inbox" { return nil }

        var requires: Set<String> = []
        var tests: [String] = []
        for term in query.terms where SearchQuery.hasWords(term.text) {
            let text = quote(term.text)
            let test: String
            switch term.field {
            case .from: test = "header :contains \"from\" \(text)"
            case .to: test = "header :contains [\"to\", \"cc\"] \(text)"
            case .subject: test = "header :contains \"subject\" \(text)"
            case .anywhere:
                guard extensions.contains("body") else { return nil }
                requires.insert("body")
                test = "anyof(header :contains [\"from\", \"to\", \"cc\", \"subject\"] \(text), body :text :contains \(text))"
            }
            tests.append(term.isExcluded ? "not " + test : test)
        }
        let condition: String
        switch tests.count {
        case 0: condition = "true"
        case 1: condition = tests[0]
        default: condition = "allof(" + tests.joined(separator: ", ") + ")"
        }

        let action: String
        switch rule.action {
        case .markRead, .flag:
            guard extensions.contains("imap4flags") else { return nil }
            requires.insert("imap4flags")
            action = rule.action == .markRead ? "addflag \"\\\\Seen\";" : "addflag \"\\\\Flagged\";"
        case .applyLabel:
            // A keyword (Sieve servers aren't Gmail), set as the message is delivered.
            guard extensions.contains("imap4flags"),
                  let label = rule.label.flatMap({ id in labels.first { $0.id == id } }),
                  !label.keyword.isEmpty else { return nil }
            requires.insert("imap4flags")
            action = "addflag \(quote(label.keyword));"
        case .moveToFolder, .archive, .delete, .junk:
            guard extensions.contains("fileinto"), let destination, let name = mailboxName(destination) else { return nil }
            requires.insert("fileinto")
            action = "fileinto \(quote(name));\n    stop;"
        }
        return (condition, action, requires)
    }

    /// The whole script for an account, and which rules are in it. `destination` gives each
    /// moving rule's folder in that account.
    /// `vacation`: the vacation reply's block, first in the script (Vacation.sieve).
    static func script(for rules: [Rule], extensions: Set<String>, labels: [MailLabel] = MailLabels.all,
                       vacation: (requires: Set<String>, block: String)? = nil,
                       destination: (Rule) -> Folder?) -> (text: String, installed: [UUID]) {
        var requires: Set<String> = vacation?.requires ?? []
        var blocks: [String] = vacation.map { [$0.block] } ?? []
        var installed: [UUID] = []
        for rule in rules {
            guard let translated = translate(rule, destination: destination(rule), extensions: extensions,
                                             labels: labels) else { continue }
            requires.formUnion(translated.requires)
            installed.append(rule.id)
            let comment = rule.name.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            blocks.append("# \(comment)\nif \(translated.test) {\n    \(translated.action)\n}")
        }
        var text = "# Made by dumbmail from its rules (Settings > Rules). Changes made here are replaced.\n"
        if !requires.isEmpty {
            text += "require [" + requires.sorted().map(quote).joined(separator: ", ") + "];\n"
        }
        if !blocks.isEmpty { text += "\n" + blocks.joined(separator: "\n\n") + "\n" }
        return (text, installed)
    }

    // MARK: - Putting it on the server

    /// Brings every account's server up to date with the rules (one at a time).
    static func syncAll(_ accounts: [AccountSettings]) async {
        let rules = Rules.all
        for account in accounts {
            await sync(account, rules: rules)
        }
    }

    /// Installs (or updates) an account's script, if its server takes Sieve.
    static func sync(_ account: AccountSettings, rules: [Rule]) async {
        var current = status(for: account.id)
        if let reason = unavailableReason(account) {
            save(Status(state: .unavailable, detail: reason), for: account.id)
            return
        }
        let mine = Rules.applying(to: account.id, in: rules)
        let session: ManageSieve
        do {
            session = try await ManageSieve.connect(host: account.imapHost, port: port, user: account.username,
                                                    password: account.password, allowsPlain: account.isTestServer)
        } catch {
            // Never reached: most servers simply have no ManageSieve. Once installed, though, it's
            // a failure to update (the old script is still on the server).
            if current.state == .installed || (current.state == .failed && !current.installed.isEmpty) {
                current.state = .failed
                current.detail = "Couldn't update the rules on the server: \(friendlyDescription(of: error))"
                save(current, for: account.id)
            } else {
                save(Status(state: .unavailable, detail: "This server doesn't offer Sieve."), for: account.id)
            }
            return
        }
        defer { session.close() }
        do {
            let scripts = try await session.listScripts()
            if let active = scripts.first(where: { $0.active }), active.name != scriptName {
                save(Status(state: .otherScript,
                            detail: "The server already runs its own filters (\u{201C}\(active.name)\u{201D}), so dumbmail runs rules itself."),
                     for: account.id)
                return
            }
            let away = Vacation.settings(for: account.id)
            let own = ([account.address] + Identities.all(for: account).map(\.address)).filter { !$0.isEmpty }
            let vacation = Vacation.sieve(away, addresses: own, extensions: session.extensions)
            let made = script(for: mine, extensions: session.extensions, vacation: vacation) { rule in
                switch rule.action {
                case .moveToFolder: return rule.folder
                case .archive: return account.specialFolder(.archive)
                case .delete: return account.specialFolder(.trash)
                case .junk: return account.specialFolder(.junk)
                case .markRead, .flag, .applyLabel: return nil
                }
            }
            try await session.putScript(scriptName, text: made.text)
            try await session.setActive(scriptName)
            await session.logout()
            save(Status(state: .installed, detail: "", installed: made.installed, date: .now,
                        vacation: vacation != nil), for: account.id)
        } catch {
            current.state = .failed
            current.detail = "Couldn't update the rules on the server: \(friendlyDescription(of: error))"
            save(current, for: account.id)
        }
    }

    /// Why an account's server won't be asked about Sieve, or nil to try.
    static func unavailableReason(_ account: AccountSettings) -> String? {
        let host = account.imapHost.lowercased()
        if host.isEmpty { return "No server set up yet." }
        if account.usesOAuth { return "Rules run in dumbmail for accounts signed in with Google or Microsoft." }
        let known = ["gmail.com", "googlemail.com", "office365.com", "outlook.com", "icloud.com", "me.com", "yahoo.com", "aol.com"]
        if known.contains(where: { host.hasSuffix($0) }) { return "This server doesn't offer Sieve." }
        if account.isTestServer { return "The test server doesn't offer Sieve." }
        return nil
    }
}

extension Notification.Name {
    /// An account's Sieve status changed (Settings ▸ Rules shows it).
    static let sieveStatusDidChange = Notification.Name("sieveStatusDidChange")
}

nonisolated enum SieveError: Error, CustomStringConvertible {
    case refused(String)
    case insecure
    case unexpected(String)

    var description: String {
        switch self {
        case .refused(let text): return text.isEmpty ? "the server said no" : text
        case .insecure: return "the server doesn't offer encryption"
        case .unexpected(let text): return "unexpected answer: \(text)"
        }
    }
}

/// A ManageSieve session (RFC 5804): enough to list scripts, put one, and make it active.
nonisolated final class ManageSieve: @unchecked Sendable {
    private let connection: LineConnection
    /// The Sieve extensions the server supports ("fileinto", "imap4flags", "body", …).
    private(set) var extensions: Set<String> = []

    private init(connection: LineConnection) {
        self.connection = connection
    }

    /// Connects, encrypts (STARTTLS, required except on the local test server), and logs in.
    static func connect(host: String, port: UInt16, user: String, password: String,
                        allowsPlain: Bool) async throws -> ManageSieve {
        let connection = try await LineConnection.open(host: host, port: port, tls: false, timeout: 15)
        let session = ManageSieve(connection: connection)
        do {
            var capabilities = try await session.readCapabilities()
            if capabilities["STARTTLS"] != nil {
                _ = try await session.command("STARTTLS")
                try await connection.startTLS()
                // The server says its capabilities again once encrypted (RFC 5804 §2.2).
                capabilities = try await session.readCapabilities()
            } else if !allowsPlain {
                throw SieveError.insecure
            }
            session.extensions = Set((capabilities["SIEVE"] ?? "").lowercased().split(separator: " ").map(String.init))
            let token = Data("\0\(user)\0\(password)".utf8).base64EncodedString()
            _ = try await session.command("AUTHENTICATE \"PLAIN\" \"\(token)\"")
            return session
        } catch {
            connection.close()
            throw error
        }
    }

    func close() { connection.close() }

    func logout() async {
        _ = try? await command("LOGOUT")
    }

    /// Every script on the server, and whether it's the active one.
    func listScripts() async throws -> [(name: String, active: Bool)] {
        try await command("LISTSCRIPTS").compactMap { line in
            let words = Self.words(in: line)
            guard let name = words.first else { return nil }
            return (name, words.dropFirst().contains { $0.uppercased() == "ACTIVE" })
        }
    }

    func putScript(_ name: String, text: String) async throws {
        let bytes = Data(text.utf8)
        try await connection.write(Data("PUTSCRIPT \(Sieve.quote(name)) {\(bytes.count)+}\r\n".utf8) + bytes + Data("\r\n".utf8))
        _ = try await readResponse()
    }

    func setActive(_ name: String) async throws {
        _ = try await command("SETACTIVE \(Sieve.quote(name))")
    }

    /// Sends a command; returns the lines before OK, or throws on NO or BYE.
    func command(_ text: String) async throws -> [String] {
        try await connection.write(Data((text + "\r\n").utf8))
        return try await readResponse()
    }

    /// The capability lines the server sends on connecting, as name → value.
    func readCapabilities() async throws -> [String: String] {
        var capabilities: [String: String] = [:]
        for line in try await readResponse() {
            let words = Self.words(in: line)
            guard let name = words.first else { continue }
            capabilities[name.uppercased()] = words.count > 1 ? words[1] : ""
        }
        return capabilities
    }

    /// Lines up to the final OK / NO / BYE. A line ending in a literal ({12} or {12+}) carries
    /// on with that many bytes and the rest of the next line.
    func readResponse() async throws -> [String] {
        var lines: [String] = []
        while true {
            var line = try await connection.readLine()
            while let count = Self.literalLength(at: line) {
                let bytes = try await connection.readBytes(count)
                let rest = try await connection.readLine()
                line = String(line[..<line.lastIndex(of: "{")!]) + Sieve.quote(String(decoding: bytes, as: UTF8.self)) + rest
            }
            switch Self.status(of: line) {
            case "OK"?: return lines
            case "NO"?, "BYE"?: throw SieveError.refused(Self.words(in: String(line.drop { $0 != " " })).last ?? "")
            default: lines.append(line)
            }
        }
    }

    /// "OK", "NO", or "BYE" if the line is a final response.
    static func status(of line: String) -> String? {
        let word = line.prefix { $0.isLetter }.uppercased()
        guard ["OK", "NO", "BYE"].contains(word) else { return nil }
        let after = line.dropFirst(word.count).first
        return after == nil || after == " " || after == "(" ? word : nil
    }

    /// The byte count of a literal at the end of a line, if there is one.
    static func literalLength(at line: String) -> Int? {
        guard line.hasSuffix("}"), let open = line.lastIndex(of: "{") else { return nil }
        var inside = line[line.index(after: open)..<line.index(before: line.endIndex)]
        if inside.hasSuffix("+") { inside = inside.dropLast() }
        return Int(inside)
    }

    /// The quoted strings and bare words in a line: `"SIEVE" "fileinto body"` → [SIEVE, fileinto body].
    static func words(in line: String) -> [String] {
        var words: [String] = []
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character == " " {
                index = line.index(after: index)
            } else if character == "\"" {
                var word = ""
                index = line.index(after: index)
                while index < line.endIndex, line[index] != "\"" {
                    if line[index] == "\\", line.index(after: index) < line.endIndex { index = line.index(after: index) }
                    word.append(line[index])
                    index = line.index(after: index)
                }
                words.append(word)
                if index < line.endIndex { index = line.index(after: index) }
            } else {
                var word = ""
                while index < line.endIndex, line[index] != " " {
                    word.append(line[index])
                    index = line.index(after: index)
                }
                words.append(word)
            }
        }
        return words
    }
}
