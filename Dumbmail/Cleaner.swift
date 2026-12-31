import Foundation

/// The Cleaner (Pass 12): goes through old mail on this Mac and proposes what to delete, in
/// groups (past travel, shipping notices, old receipts, newsletters never opened, codes and
/// reminders, old notifications, lists you've left), each by sender with counts and sizes.
/// Nothing goes until you confirm; Delete moves to Trash and Archive to the archive, both
/// through the main window's triage, so ⌘Z brings them back. This file: the groups and the
/// rules. The window is CleanerView.swift.
nonisolated enum CleanerGroup: String, CaseIterable, Codable, Sendable, Identifiable {
    // In the order a message is sorted: the first that fits is its group.
    case leftLists, codes, shipping, travel, receipts, unopened, notifications

    var id: String { rawValue }

    var name: String {
        switch self {
        case .leftLists: return String(localized: "Lists you\u{2019}ve left")
        case .codes: return String(localized: "Codes and reminders")
        case .shipping: return String(localized: "Shipping and delivery")
        case .travel: return String(localized: "Past travel")
        case .receipts: return String(localized: "Old receipts")
        case .unopened: return String(localized: "Newsletters and promotions you never opened")
        case .notifications: return String(localized: "Old notifications")
        }
    }

    var explanation: String {
        switch self {
        case .leftLists: return String(localized: "Mail from lists you\u{2019}ve unsubscribed from.")
        case .codes: return String(localized: "Sign-in and verification codes, password resets, \u{201C}confirm your email\u{201D}, appointment and event reminders.")
        case .shipping: return String(localized: "Shipped, out for delivery, delivered, and tracking notices.")
        case .travel: return String(localized: "Boarding passes, bookings, check-in and trip mail.")
        case .receipts: return String(localized: "Order confirmations, receipts, invoices, and bills.")
        case .unopened: return String(localized: "Newsletters and promotions still unread.")
        case .notifications: return String(localized: "Social networks, alerts you set up, and other automatic notices.")
        }
    }

    var symbol: String {
        switch self {
        case .leftLists: return "hand.raised"
        case .codes: return "number.square"
        case .shipping: return "shippingbox"
        case .travel: return "airplane"
        case .receipts: return "cart"
        case .unopened: return "newspaper"
        case .notifications: return "bell"
        }
    }

    /// How old mail must be before it's proposed, in days, unless changed.
    var defaultAge: Int {
        switch self {
        case .leftLists: return 0
        case .codes: return 14
        case .shipping: return 90
        case .travel: return 60
        case .receipts: return 3 * 365
        case .unopened: return 30
        case .notifications: return 180
        }
    }

    /// The ages offered (days; 0 is any age).
    static let ageChoices = [0, 7, 14, 30, 60, 90, 180, 365, 2 * 365, 3 * 365, 5 * 365]

    static func ageLabel(_ days: Int) -> String {
        switch days {
        case 0: return String(localized: "any age")
        case 7: return String(localized: "1 week")
        case 14: return String(localized: "2 weeks")
        case 30: return String(localized: "1 month")
        case 60: return String(localized: "2 months")
        case 90: return String(localized: "3 months")
        case 180: return String(localized: "6 months")
        case 365: return String(localized: "1 year")
        default: return days % 365 == 0 ? String(localized: "\(days / 365) years") : String(localized: "\(days) days")
        }
    }
}

/// The Cleaner's choices, kept between uses: each group's age and whether it takes mail with
/// attachments; and, per account, senders never to propose.
nonisolated struct CleanerSettings: Codable, Equatable, Sendable {
    var ages: [String: Int] = [:]
    var includesAttachments: Set<String> = []
    /// Account id → senders (lowercased) to leave alone.
    var kept: [String: [String]] = [:]

    func age(_ group: CleanerGroup) -> Int { ages[group.rawValue] ?? group.defaultAge }
    func includesAttachments(_ group: CleanerGroup) -> Bool { includesAttachments.contains(group.rawValue) }
    func kept(in account: UUID) -> Set<String> { Set(kept[account.uuidString] ?? []) }

    static let key = "cleaner"

    static var current: CleanerSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let settings = try? JSONDecoder().decode(CleanerSettings.self, from: data) else { return CleanerSettings() }
        return settings
    }

    static func write(_ settings: CleanerSettings) {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: key) }
    }
}

/// What the rules need to know about one account besides its messages.
nonisolated struct CleanerContext: Sendable {
    /// People you've written to (lowercased): their mail is never proposed.
    var people: Set<String> = []
    /// Senders you've told the Cleaner to keep.
    var kept: Set<String> = []
    /// Senders whose bundle you've taught (v): their key ("receipts", …, or "people").
    var taught: [String: String] = [:]
    /// Your labels, as they're written on messages: mail with one is left alone.
    var labelKeys: Set<String> = []
    /// Senders of lists you've left (lowercased).
    var leftListSenders: Set<String> = []
    /// Messages snoozed on this Mac.
    var snoozed: Set<MessageRef> = []
}

/// One sender's proposed messages in a group.
nonisolated struct CleanerSender: Identifiable, Sendable {
    let address: String
    let name: String
    var messages: [MessageSummary]
    var id: String { address }
    var size: Int { messages.reduce(0) { $0 + ($1.size ?? 0) } }
}

nonisolated struct CleanerProposal: Identifiable, Sendable {
    let group: CleanerGroup
    /// Biggest first (by count).
    var senders: [CleanerSender]
    var id: CleanerGroup { group }
    var messages: [MessageSummary] { senders.flatMap(\.messages) }
    var count: Int { senders.reduce(0) { $0 + $1.messages.count } }
    var size: Int { senders.reduce(0) { $0 + $1.size } }
}

nonisolated enum Cleaner {
    // MARK: Subjects

    static let codePhrases = ["verification code", "security code", "your code", "one time code", "one time passcode",
                              "one time password", "login code", "log in code", "sign in code", "signin code",
                              "confirmation code", "access code", "authentication code", "passcode", "otp", "2fa",
                              "verify your email", "verify your email address", "confirm your email",
                              "confirm your email address", "verify your account", "activate your account",
                              "password reset", "reset your password", "reset password", "magic link", "sign in link",
                              "login link", "log in link", "sign in to", "log in to"]
    static let reminderPhrases = ["reminder", "appointment reminder", "your appointment", "upcoming appointment",
                                  "don t forget", "starts soon", "starting soon", "is tomorrow", "event reminder",
                                  "is today", "in 1 hour", "in one hour", "rsvp", "webinar"]
    /// Specific enough not to catch sales ("$79 Furniture Delivery!" isn't a delivery notice).
    static let shippingPhrases = ["shipped", "has shipped", "have shipped", "on its way", "out for delivery",
                                  "delivered", "was delivered", "has been delivered", "been delivered", "delivered today",
                                  "delivery update", "delivery confirmation", "delivery attempt", "estimated delivery",
                                  "scheduled delivery", "delivery date", "tracking number", "track your order",
                                  "track your package", "track your shipment", "in transit", "arriving today",
                                  "arriving tomorrow", "arrives today", "arrives tomorrow", "shipment", "dispatched",
                                  "your package", "package delivered", "your parcel", "shipping confirmation",
                                  "shipping update", "order is on the way", "shipment status"]
    /// Mail about something you may need to keep (taxes, insurance, contracts, statements):
    /// never proposed, whatever else it looks like (except from a list you've left).
    static let keepPhrases = ["tax", "taxes", "1099", "w 2", "w2", "1098", "policy", "your claim", "contract", "lease",
                              "warranty", "statement", "statements", "document", "documents", "insurance", "medical",
                              "prescription", "license", "licence", "passport", "visa", "deed", "mortgage", "loan",
                              "pension", "retirement", "benefits", "payslip", "pay stub", "paystub", "salary", "court",
                              "legal", "lawsuit"]

    /// Word pairs anywhere in the subject ("Reset your Dropbox password", "Confirm your new
    /// Slack account"): one of each list.
    static let codePairs: [([String], [String])] = [
        (["reset", "forgot", "forgotten", "change", "changed", "new"], ["password", "passcode", "pin"]),
        (["verify", "confirm", "activate", "validate"], ["email", "address", "account", "identity", "device", "login", "sign"]),
    ]

    static func hasCodePair(_ words: String) -> Bool {
        codePairs.contains { first, second in
            MailBundles.contains(words, anyOf: first) && MailBundles.contains(words, anyOf: second)
        }
    }

    /// "123456 is your code", "Your PIN: 4821": a 4–8 digit number with a code word.
    static func looksLikeCode(_ subject: String) -> Bool {
        let words = MailBundles.words(subject)
        guard MailBundles.contains(words, anyOf: ["code", "pin", "otp", "passcode", "password", "token"]) else { return false }
        return words.split(separator: " ").contains { $0.count >= 4 && $0.count <= 8 && $0.allSatisfy(\.isNumber) }
    }

    // MARK: Sorting

    /// The group a message would be in at any age, or nil if it's never proposed.
    static func group(for message: MessageSummary, context: CleanerContext,
                      includesAttachments: (CleanerGroup) -> Bool = { _ in false }) -> CleanerGroup? {
        let address = message.senderAddress.lowercased()
        guard !message.isFlagged, !context.snoozed.contains(message.id),
              !address.isEmpty, !context.people.contains(address), !context.kept.contains(address) else { return nil }
        if !context.labelKeys.isEmpty, message.labels.contains(where: { context.labelKeys.contains($0) || context.labelKeys.contains($0.lowercased()) }) {
            return nil
        }
        let group = kind(of: message, address: address, context: context)
        guard let group else { return nil }
        if message.hasAttachments, !includesAttachments(group) { return nil }
        return group
    }

    private static func kind(of message: MessageSummary, address: String, context: CleanerContext) -> CleanerGroup? {
        if context.leftListSenders.contains(address) { return .leftLists }
        let taught = context.taught[address]
        if taught == BundleSettings.people { return nil }
        let words = MailBundles.words(message.subject)
        if MailBundles.contains(words, anyOf: keepPhrases) { return nil }

        // Taught bundles win over the guess; label bundles are your own sorting, left alone.
        let bundle: MailBundle?
        if let taught {
            guard let taughtBundle = MailBundle(key: taught) else { return nil }
            if case .label = taughtBundle { return nil }
            bundle = taughtBundle
        } else {
            bundle = MailBundles.guess(signals: message.signals, address: address, subject: message.subject)
        }
        // Only automated mail: a guess of nil means it looks like it's from a person.
        guard let bundle else { return nil }

        if looksLikeCode(message.subject) || hasCodePair(words) || MailBundles.contains(words, anyOf: codePhrases)
            || MailBundles.contains(words, anyOf: reminderPhrases) {
            return .codes
        }
        // A sale that mentions orders or delivery is a promotion, not a receipt.
        let promotional = message.subject.contains("%") || MailBundles.contains(words, anyOf: BundleWords.current.promotionPhrases)
        let shipping = !promotional && MailBundles.contains(words, anyOf: shippingPhrases)
        switch bundle {
        case .travel:
            return .travel
        case .receipts:
            if shipping { return .shipping }
            if promotional { return message.isSeen ? nil : .unopened }
            return .receipts
        case .newsletters, .promotions:
            return message.isSeen ? nil : .unopened
        case .notifications:
            return shipping ? .shipping : .notifications
        case .label:
            return nil
        }
    }

    /// The proposals: each group's messages old enough for it, by sender. Mail in more than one
    /// of the folders looked at (Gmail's inbox and All Mail) is counted once, by its first copy.
    static func proposals(for messages: [MessageSummary], context: CleanerContext,
                          settings: CleanerSettings, now: Date = .now) -> [CleanerProposal] {
        var seen: Set<String> = []
        var byGroup: [CleanerGroup: [String: CleanerSender]] = [:]
        for message in messages {
            if !message.messageID.isEmpty {
                guard seen.insert(message.messageID).inserted else { continue }
            }
            guard let group = group(for: message, context: context, includesAttachments: settings.includesAttachments) else { continue }
            let age = settings.age(group)
            if age > 0 {
                guard let date = message.date, now.timeIntervalSince(date) >= Double(age) * 86_400 else { continue }
            }
            let address = message.senderAddress.lowercased()
            var sender = byGroup[group]?[address] ?? CleanerSender(address: address, name: displayName(message.from, address: address), messages: [])
            sender.messages.append(message)
            byGroup[group, default: [:]][address] = sender
        }
        return CleanerGroup.allCases.compactMap { group in
            guard let senders = byGroup[group], !senders.isEmpty else { return nil }
            let sorted = senders.values.map { sender -> CleanerSender in
                var sender = sender
                sender.messages.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
                return sender
            }.sorted { $0.messages.count != $1.messages.count ? $0.messages.count > $1.messages.count : $0.address < $1.address }
            return CleanerProposal(group: group, senders: sorted)
        }
    }

    /// "Ann Lee" from "Ann Lee <ann@x.com>", or the address.
    static func displayName(_ from: String, address: String) -> String {
        var name = from
        if let bracket = name.firstIndex(of: "<") { name = String(name[..<bracket]) }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        return name.isEmpty ? address : name
    }
}
