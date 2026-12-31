import Foundation

/// Pass 14, step 4: a message switched to HTML or back to plain text (h, Show HTML), or with
/// its remote images loaded (m, Load Images), opens that way again. Kept in the account's cache (`view_choices`), by Message-ID so it follows
/// the message from folder to folder, or by folder and UID for mail without one.
nonisolated struct ViewChoice: Equatable, Sendable {
    /// HTML (true) or plain text (false); nil is the usual: HTML only when there's no plain text.
    var html: Bool?
    /// Remote images loaded.
    var images = false

    var isUsual: Bool { html == nil && !images }

    /// What it's kept under: "id:<Message-ID>", or "uid:<folder name in hex>:<UID>".
    static func key(messageID: String, ref: MessageRef) -> String {
        let id = messageID.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
        if !id.isEmpty { return "id:" + id }
        return "uid:" + ref.folder.id.map { String(format: "%02x", $0) }.joined() + ":\(ref.uid)"
    }

    /// How the message was last seen; if it was never changed, as its sender's mail is
    /// remembered (SenderHTML, when that's on); else the usual.
    static func load(_ message: ParsedMessage, ref: MessageRef) -> ViewChoice {
        if let own = MailStore.forAccount(ref.account).viewChoice(for: key(messageID: message.messageID, ref: ref)) {
            return own
        }
        return ViewChoice(html: SenderHTML.choice(for: message.senderAddress))
    }

    /// Remembers it (the usual is forgotten rather than kept).
    static func save(_ choice: ViewChoice, for message: ParsedMessage, ref: MessageRef) {
        MailStore.forAccount(ref.account).setViewChoice(choice, for: key(messageID: message.messageID, ref: ref))
    }
}

/// Settings ▸ General ▸ Remember HTML or plain text for each sender (off unless turned on):
/// switching a message to HTML or plain text (h, or the reader's button) also remembers it for
/// the sender, so their next messages open the same way. Kept in preferences, by address,
/// for every account.
nonisolated enum SenderHTML {
    static let settingKey = "rememberHTMLPerSender"
    static let storageKey = "htmlBySender"

    static var isOn: Bool { UserDefaults.standard.bool(forKey: settingKey) }

    private static var all: [String: Bool] {
        UserDefaults.standard.dictionary(forKey: storageKey) as? [String: Bool] ?? [:]
    }

    static var count: Int { all.count }

    /// HTML (true) or plain text (false) for mail from `address`, if remembered and turned on.
    static func choice(for address: String) -> Bool? {
        guard isOn, !address.isEmpty else { return nil }
        return all[address.lowercased()]
    }

    /// The choice just made on one of their messages.
    static func remember(_ html: Bool, for address: String) {
        guard isOn, !address.isEmpty else { return }
        var list = all
        list[address.lowercased()] = html
        UserDefaults.standard.set(list, forKey: storageKey)
    }

    static func forgetAll() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }
}
