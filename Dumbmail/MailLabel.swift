import SwiftUI
import AppKit   // NSColor, to read the color picker's choice as sRGB

/// A label (a tag on messages, several per message). On Gmail it's a real Gmail label (IMAP
/// `X-GM-LABELS`), so it's the same label as in Gmail itself; everywhere else it's an IMAP
/// keyword (a custom flag, as Thunderbird's tags are), which Sieve rules can set too.
///
/// The labels made in dumbmail (Settings ▸ Labels, or created in the label picker) are kept
/// app-wide with a color. On Gmail, labels made in Gmail show too, as gray tags, until given a
/// color here; keywords show only for labels made here (servers also use keywords for their own
/// bookkeeping, like `$Forwarded` or `NonJunk`).
nonisolated struct MailLabel: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    /// What's shown, and the Gmail label's name.
    var name: String
    var color: LabelColor
    /// The IMAP keyword on other servers. Fixed when the label is made, so renaming the label
    /// here doesn't lose it on messages already labeled.
    var keyword: String

    /// The key on a message in this account: the Gmail label's name, or the keyword.
    func key(gmail: Bool) -> String { gmail ? name : keyword }
}

/// A label's color: one of the named system colors (new labels get the next one, so they
/// adapt to Dark Mode), or any color chosen in the Mac's color picker (kept as sRGB).
/// Stored as a string: the name ("green", as labels saved before the color picker have it)
/// or "#RRGGBB".
nonisolated enum LabelColor: Codable, Hashable, Sendable {
    case named(AccountColor)
    case rgb(red: Double, green: Double, blue: Double)

    init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        self = LabelColor(text) ?? .named(.graphite)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    /// From "green" or "#1E90FF"; nil if neither.
    init?(_ text: String) {
        if let named = AccountColor(rawValue: text) {
            self = .named(named)
            return
        }
        guard text.hasPrefix("#"), text.count == 7, let value = UInt32(text.dropFirst(), radix: 16) else { return nil }
        self = .rgb(red: Double((value >> 16) & 0xFF) / 255,
                    green: Double((value >> 8) & 0xFF) / 255,
                    blue: Double(value & 0xFF) / 255)
    }

    var text: String {
        switch self {
        case .named(let color):
            return color.rawValue
        case .rgb(let red, let green, let blue):
            func byte(_ value: Double) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
            return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
        }
    }
}

extension LabelColor {
    var swiftUIColor: Color {
        switch self {
        case .named(let color): return color.swiftUIColor
        case .rgb(let red, let green, let blue): return Color(.sRGB, red: red, green: green, blue: blue)
        }
    }

    /// What the color picker chose, as sRGB.
    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        self = .rgb(red: Double(ns.redComponent), green: Double(ns.greenComponent), blue: Double(ns.blueComponent))
    }
}

/// A tag as a list row shows it.
struct LabelChip: Equatable, Hashable {
    let name: String
    /// Nil: a Gmail label not given a color here (shown in gray).
    let color: Color?
}

/// The labels, app-wide, as JSON under `labels`.
nonisolated enum MailLabels {
    static let key = "labels"

    static var all: [MailLabel] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([MailLabel].self, from: data) else { return [] }
        return list
    }

    static func write(_ list: [MailLabel]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
        Task { @MainActor in NotificationCenter.default.post(name: .labelsDidChange, object: nil) }
    }

    /// Makes a label (or returns the one already called that, in any capitalization).
    @discardableResult
    static func make(_ name: String) -> MailLabel? {
        let clean = cleanName(name)
        guard !clean.isEmpty else { return nil }
        var list = all
        if let existing = list.first(where: { $0.name.lowercased() == clean.lowercased() }) { return existing }
        let label = MailLabel(name: clean, color: .named(AccountColor.automatic(forIndex: list.count)),
                              keyword: keyword(for: clean, taken: Set(list.map { $0.keyword.lowercased() })))
        list.append(label)
        write(list)
        return label
    }

    /// A label name as kept: trimmed, no line breaks, no leading "\" (Gmail's system labels).
    static func cleanName(_ name: String) -> String {
        var clean = name.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespaces)
        while clean.hasPrefix("\\") { clean.removeFirst() }
        return clean
    }

    /// An IMAP keyword for a name: an atom (letters, digits, and _ - . $ only), accents folded,
    /// spaces as underscores ("Travel plans" → "Travel_plans"), unique among `taken`
    /// (lowercased), and never one of the system keywords.
    static func keyword(for name: String, taken: Set<String> = []) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var word = ""
        for scalar in folded.unicodeScalars {
            if scalar == " " { word.append("_") }
            else if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) || "_-.$".unicodeScalars.contains(scalar) {
                word.unicodeScalars.append(scalar)
            }
        }
        while word.hasPrefix("_") { word.removeFirst() }
        let reserved: Set<String> = ["$forwarded", "$junk", "$notjunk", "junk", "nonjunk", "notjunk", "$mdnsent",
                                     "$phishing", "forwarded", "redirected", "$submitpending", "$submitted"]
        if word.isEmpty || reserved.contains(word.lowercased()) { word = "label_" + (word.isEmpty ? "" : word) }
        if word == "label_" { word += String(UUID().uuidString.prefix(6)).lowercased() }
        var candidate = String(word.prefix(60))
        var number = 2
        while taken.contains(candidate.lowercased()) {
            candidate = String(word.prefix(56)) + "_\(number)"
            number += 1
        }
        return candidate
    }

    // MARK: - On messages

    /// How a message's labels are kept in the cache: one per line, with a line break at each
    /// end ("\nWork\nTravel\n"), so a search can look for "\nWork\n" exactly. Nil for none.
    static func encode(_ keys: [String]) -> String? {
        let clean = keys.filter { !$0.isEmpty && !$0.contains("\n") }
        return clean.isEmpty ? nil : "\n" + clean.joined(separator: "\n") + "\n"
    }

    static func decode(_ text: String) -> [String] {
        text.split(separator: "\n").map(String.init)
    }

    /// The keys a `label:` search looks for: the label's name and keyword (a label made here),
    /// or just what was typed (a Gmail label made elsewhere). Lowercased.
    static func searchKeys(for typed: String, in list: [MailLabel] = all) -> [String] {
        if let label = list.first(where: { $0.name.lowercased() == typed.lowercased() || $0.keyword.lowercased() == typed.lowercased() }) {
            return Array(Set([label.name.lowercased(), label.keyword.lowercased()])).sorted()
        }
        return [typed.lowercased()]
    }

    /// The tags for a message's label keys, in the order of the labels list (Gmail labels not
    /// made here last, in gray; keywords not made here not shown). `hiding`: a Gmail label
    /// that's the folder on screen, which would be on every row.
    @MainActor
    static func chips(for keys: [String], gmail: Bool, in list: [MailLabel], hiding: String? = nil) -> [LabelChip] {
        guard !keys.isEmpty else { return [] }
        var chips: [LabelChip] = []
        var matched: Set<String> = []
        for label in list {
            let key = label.key(gmail: gmail)
            if let found = keys.first(where: { gmail ? $0 == key : $0.lowercased() == key.lowercased() }) {
                matched.insert(found)
                if gmail, found == hiding { continue }
                chips.append(LabelChip(name: label.name, color: label.color.swiftUIColor))
            }
        }
        if gmail {
            for key in keys where !matched.contains(key) && key != hiding && !key.hasPrefix("\\") {
                chips.append(LabelChip(name: key, color: nil))
            }
        }
        return chips
    }

    // MARK: - Names on the wire

    /// A name in IMAP's modified UTF-7 (RFC 3501 §5.1.3), as Gmail labels are sent: printable
    /// ASCII as itself ("&" as "&-"), anything else as "&" + base64 of UTF-16 (with "," for "/",
    /// no padding) + "-". ("Entwürfe" → "Entw&APw-rfe".)
    static func modifiedUTF7(_ text: String) -> [UInt8] {
        var output: [UInt8] = []
        var pending: [UInt16] = []
        func flush() {
            guard !pending.isEmpty else { return }
            var bytes = Data()
            for unit in pending {
                bytes.append(UInt8(unit >> 8))
                bytes.append(UInt8(unit & 0xFF))
            }
            let base64 = bytes.base64EncodedString()
                .replacingOccurrences(of: "/", with: ",")
                .replacingOccurrences(of: "=", with: "")
            output.append(UInt8(ascii: "&"))
            output.append(contentsOf: Array(base64.utf8))
            output.append(UInt8(ascii: "-"))
            pending.removeAll()
        }
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x20 && scalar.value <= 0x7E {
                flush()
                if scalar == "&" {
                    output.append(contentsOf: [UInt8(ascii: "&"), UInt8(ascii: "-")])
                } else {
                    output.append(UInt8(scalar.value))
                }
            } else {
                pending.append(contentsOf: String(scalar).utf16)
            }
        }
        flush()
        return output
    }
}

extension AccountSettings {
    /// Gmail (labels are Gmail labels, fetched and set with X-GM-LABELS).
    nonisolated var isGmail: Bool {
        let host = imapHost.lowercased()
        return host.hasSuffix("gmail.com") || host.hasSuffix("googlemail.com")
    }
}

extension Notification.Name {
    /// Labels were made, renamed, recolored, or deleted.
    static let labelsDidChange = Notification.Name("labelsDidChange")
    /// A label was renamed in Settings. `userInfo["from"]`, `["to"]`: the old and new names.
    static let labelRenamed = Notification.Name("labelRenamed")
}

/// Messages waiting for labels to be chosen (t).
struct PendingLabeling: Identifiable {
    let id = UUID()
    let ids: [MessageSummary.ID]
}

extension ContentView {
    // MARK: - Labels

    /// Whether an account's labels are Gmail labels.
    func usesGmailLabels(_ account: UUID) -> Bool {
        accounts.first { $0.id == account }?.isGmail ?? false
    }

    /// A row's tags: its labels, then Gmail's categories for it.
    func labelChips(for message: MessageSummary) -> [LabelChip] {
        let categories = gmailCategoryChips(for: message)
        guard !message.labels.isEmpty else { return categories }
        let gmail = usesGmailLabels(message.account)
        let hiding = gmail && !isSearching && !isAllInboxes ? currentFolder.displayName : nil
        return MailLabels.chips(for: message.labels, gmail: gmail, in: mailLabels, hiding: hiding) + categories
    }

    /// t, Message ▸ Label…: the label picker for the selection (whole conversations for
    /// collapsed rows).
    func requestLabels(_ rows: [MessageSummary.ID]) {
        let ids = expandingThreads(rows)
        guard !ids.isEmpty else { return }
        pendingLabeling = PendingLabeling(ids: ids)
    }

    /// How many of these messages have a label (for the picker's checkboxes).
    func labelCount(_ label: MailLabel, on ids: [MessageSummary.ID]) -> Int {
        let known = ids.count == 1 ? [ids[0]: knownMessage(ids[0])].compactMapValues { $0 } : knownMessages(ids)
        return ids.filter { id in
            let gmail = usesGmailLabels(id.account)
            let key = label.key(gmail: gmail)
            let keys = known[id]?.labels ?? []
            return keys.contains { gmail ? $0 == key : $0.lowercased() == key.lowercased() }
        }.count
    }

    /// Adds or removes a label: in the list and the cache at once, then on the server (Gmail
    /// label or keyword, per account).
    func setLabel(_ label: MailLabel, on isOn: Bool, ids: [MessageSummary.ID]) {
        // Worked out for all of them first, then one pass over each list and one transaction
        // per account, however many there are.
        let known = knownMessages(ids)
        var newKeys: [MessageSummary.ID: [String]] = [:]
        for id in ids {
            let gmail = usesGmailLabels(id.account)
            let key = label.key(gmail: gmail)
            var keys = known[id]?.labels ?? []
            keys.removeAll { gmail ? $0 == key : $0.lowercased() == key.lowercased() }
            if isOn { keys.append(key) }
            newKeys[id] = keys
        }
        func update(_ list: inout [MessageSummary]) {
            for index in list.indices { if let keys = newKeys[list[index].id] { list[index].labels = keys } }
        }
        update(&messages)
        update(&folderMessages)
        update(&sentMessages)
        for (account, refs) in groupedByAccount(ids) {
            MailStore.forAccount(account).setLabels(refs.map { (uid: $0.uid, folder: $0.folder, labels: newKeys[$0] ?? []) })
        }
        if groupsRows { rebuildRows() }   // a label can be a bundle
        let one = ids.count == 1
        let name = label.name
        status = isOn
            ? (one ? String(localized: "Labeled \u{201C}\(name)\u{201D}.") : String(localized: "Labeled \(ids.count) messages \u{201C}\(name)\u{201D}."))
            : (one ? String(localized: "Removed \u{201C}\(name)\u{201D}.") : String(localized: "Removed \u{201C}\(name)\u{201D} from \(ids.count) messages."))
        Task {
            do {
                for group in groupedByFolder(ids) {
                    let gmail = usesGmailLabels(group.account)
                    try await MailClient.setLabel(label.key(gmail: gmail), gmail: gmail, to: isOn,
                                                  uids: group.uids, in: group.folder, account: group.account)
                }
            } catch {
                postNotice(String(localized: "Couldn't update the label on the server, so it shows here only until the next sync. \(friendlyDescription(of: error))"),
                           account: ids.first?.account)
            }
        }
    }

    /// The picker's "Create “…”": a new label, put on the messages.
    func createLabel(_ name: String, on ids: [MessageSummary.ID]) {
        guard let label = MailLabels.make(name) else { return }
        mailLabels = MailLabels.all
        setLabel(label, on: true, ids: ids)
    }

    /// Settings renamed a label: on Gmail, the Gmail label is renamed too (it's a folder there).
    func labelRenamed(_ note: Notification) {
        guard let from = note.userInfo?["from"] as? String, let to = note.userInfo?["to"] as? String, from != to else { return }
        for account in accounts where account.isGmail {
            let id = account.id
            Task {
                do {
                    try await MailClient.renameGmailLabel(from: from, to: to, account: id)
                    try? await MailClient.discoverSpecialFolders(for: id)
                    await refresh()
                } catch {
                    postNotice(String(localized: "Couldn't rename the label in Gmail. \(friendlyDescription(of: error))"), account: id)
                }
            }
        }
    }
}
