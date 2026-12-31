import SwiftUI

/// Bundles (Inbox by Google–style): automated mail in the inbox gathered into one row per kind,
/// placed at its newest message and opened out like a conversation, so mail from people stands
/// out. Five are built in (Receipts, Travel, Newsletters, Promotions, Notifications), sorted by guessing
/// from a message's headers and subject; any label can be a bundle too (Settings ▸ Bundles),
/// so a rule that labels mail files it into one. `v` (Bundle…) teaches a sender's bundle, or
/// keeps it out ("People"). Flagged mail and mail from people you've written to stay out.
nonisolated enum MailBundle: Hashable, Sendable {
    case receipts, travel, newsletters, promotions, notifications
    case label(UUID)

    static let builtIn: [MailBundle] = [.receipts, .travel, .newsletters, .promotions, .notifications]

    /// How it's stored ("receipts", "label:<uuid>").
    var key: String {
        switch self {
        case .receipts: return "receipts"
        case .travel: return "travel"
        case .newsletters: return "newsletters"
        case .promotions: return "promotions"
        case .notifications: return "notifications"
        case .label(let id): return "label:" + id.uuidString
        }
    }

    init?(key: String) {
        switch key {
        case "receipts": self = .receipts
        case "travel": self = .travel
        case "newsletters": self = .newsletters
        case "promotions": self = .promotions
        case "notifications": self = .notifications
        default:
            guard key.hasPrefix("label:"), let id = UUID(uuidString: String(key.dropFirst(6))) else { return nil }
            self = .label(id)
        }
    }

    /// A built-in bundle's name (a label bundle is named after its label).
    var builtInName: String {
        switch self {
        case .receipts: return String(localized: "Receipts")
        case .travel: return String(localized: "Travel")
        case .newsletters: return String(localized: "Newsletters")
        case .promotions: return String(localized: "Promotions")
        case .notifications: return String(localized: "Notifications")
        case .label: return String(localized: "Label")
        }
    }

    var symbol: String {
        switch self {
        case .receipts: return "cart"
        case .travel: return "airplane"
        case .newsletters: return "newspaper"
        case .promotions: return "tag.circle"
        case .notifications: return "bell"
        case .label: return "tag"
        }
    }

    /// What a built-in bundle collects, for Settings.
    var explanation: String {
        switch self {
        case .receipts: return String(localized: "Orders, receipts, invoices, payments, shipping and delivery.")
        case .travel: return String(localized: "Flights, hotels, trains, rental cars, and bookings.")
        case .newsletters: return String(localized: "Newsletters and digests: things you subscribed to read.")
        case .promotions: return String(localized: "Marketing: sales, offers, and other mail from businesses trying to sell you something.")
        case .notifications: return String(localized: "Automatic messages: alerts, matches, sign-ins, social networks, updates from apps and sites.")
        case .label: return ""
        }
    }

    var builtInColor: LabelColor {
        switch self {
        case .receipts: return .named(.green)
        case .travel: return .named(.blue)
        case .newsletters: return .named(.orange)
        case .promotions: return .named(.pink)
        case .notifications: return .named(.graphite)
        case .label: return .named(.graphite)
        }
    }
}

/// What a bundle's row shows.
nonisolated struct BundleInfo: Equatable, Sendable {
    let key: String
    let name: String
    let symbol: String
    let color: LabelColor
    /// The senders in it, newest first, without repeats ("Amazon, Apple, Uber").
    let senders: String
}

/// The bundle settings, app-wide, as JSON under `bundles`.
nonisolated struct BundleSettings: Codable, Equatable, Sendable {
    /// Bundling in the inbox at all.
    var isOn = true
    /// Built-in bundles switched off (by key).
    var off: Set<String> = []
    /// Labels that are bundles, in the order chosen.
    var labelBundles: [UUID] = []
    /// What you've taught (`v`): sender address (lowercased) → a bundle's key, or "people"
    /// for never bundled.
    var senders: [String: String] = [:]
    /// Gmail's categories shown as labels (GmailCategories.swift), for accounts signed in with
    /// Google. Kept here, where it was when it chose bundles.
    var usesGmailCategories = true

    static let key = "bundles"
    static let people = "people"

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isOn = try container.decodeIfPresent(Bool.self, forKey: .isOn) ?? true
        off = try container.decodeIfPresent(Set<String>.self, forKey: .off) ?? []
        labelBundles = try container.decodeIfPresent([UUID].self, forKey: .labelBundles) ?? []
        senders = try container.decodeIfPresent([String: String].self, forKey: .senders) ?? [:]
        usesGmailCategories = try container.decodeIfPresent(Bool.self, forKey: .usesGmailCategories) ?? true
    }

    static var current: BundleSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let settings = try? JSONDecoder().decode(BundleSettings.self, from: data) else { return BundleSettings() }
        return settings
    }

    static func write(_ settings: BundleSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: key)
        }
        Task { @MainActor in NotificationCenter.default.post(name: .bundlesDidChange, object: nil) }
    }

    /// Whether a bundle can collect mail now: a built-in one that's on, or a label that's a
    /// bundle and still exists.
    func isUsable(_ bundle: MailBundle, labels: [MailLabel]) -> Bool {
        switch bundle {
        case .label(let id): return labelBundles.contains(id) && labels.contains { $0.id == id }
        default: return !off.contains(bundle.key)
        }
    }

    /// The bundles to offer (built-in ones that are on, then label bundles).
    func usable(labels: [MailLabel]) -> [MailBundle] {
        MailBundle.builtIn.filter { isUsable($0, labels: labels) }
            + labelBundles.filter { id in labels.contains { $0.id == id } }.map { .label($0) }
    }
}

extension Notification.Name {
    /// Bundles were switched on or off, or a sender was taught.
    static let bundlesDidChange = Notification.Name("bundlesDidChange")
}

/// What a message's headers say about where it came from (kept in the cache as a number;
/// NULL until asked). Read from the header fields fetched with References.
nonisolated struct MailSignals: OptionSet, Hashable, Sendable {
    let rawValue: Int
    init(rawValue: Int) { self.rawValue = rawValue }

    /// The headers were looked at (so no other bits means none of them were there).
    static let known = MailSignals(rawValue: 1)
    /// List-Id: mail from a mailing list.
    static let listID = MailSignals(rawValue: 2)
    /// List-Unsubscribe: something you could unsubscribe from.
    static let unsubscribe = MailSignals(rawValue: 4)
    /// Precedence: bulk, list, or junk.
    static let bulk = MailSignals(rawValue: 8)
    /// Auto-Submitted (other than "no"): sent by a program.
    static let autoSubmitted = MailSignals(rawValue: 16)
    /// Feedback-ID: sent through a bulk-mail service.
    static let feedbackID = MailSignals(rawValue: 32)

    /// The header fields asked for with each message (beside References, for conversations).
    static let headerNames = ["References", "List-Id", "List-Unsubscribe", "Precedence", "Auto-Submitted", "Feedback-ID"]

    /// From the fetched header fields.
    init(fields: [String: String]) {
        var signals: MailSignals = .known
        if fields["list-id"] != nil { signals.insert(.listID) }
        if fields["list-unsubscribe"] != nil { signals.insert(.unsubscribe) }
        if let precedence = fields["precedence"]?.lowercased(),
           ["bulk", "list", "junk"].contains(where: { precedence.contains($0) }) { signals.insert(.bulk) }
        if let auto = fields["auto-submitted"]?.lowercased().trimmingCharacters(in: .whitespaces),
           !auto.isEmpty, !auto.hasPrefix("no") { signals.insert(.autoSubmitted) }
        if fields["feedback-id"] != nil { signals.insert(.feedbackID) }
        self = signals
    }

    /// Whether any header says a program sent it.
    var isAutomated: Bool {
        !intersection([.listID, .unsubscribe, .bulk, .autoSubmitted, .feedbackID]).isEmpty
    }
}

nonisolated enum MailBundles {
    // MARK: - Headers

    /// Header fields as fetched (`Name: value`, continuation lines folded in), by lowercased
    /// name; the first of each wins.
    static func headerFields(_ text: String) -> [String: String] {
        var fields: [String: String] = [:]
        var name: String?
        var value = ""
        func finish() {
            if let name, fields[name] == nil { fields[name] = value.trimmingCharacters(in: .whitespaces) }
            name = nil
            value = ""
        }
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if let first = line.first, first == " " || first == "\t" {
                if name != nil { value += " " + line.trimmingCharacters(in: .whitespaces) }
                continue
            }
            finish()
            guard let colon = line.firstIndex(of: ":") else { continue }
            let field = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard !field.isEmpty, !field.contains(" ") else { continue }
            name = field
            value = String(line[line.index(after: colon)...])
        }
        finish()
        return fields
    }

    // MARK: - Guessing

    // The lists as they came; `BundleWords` has them as edited (Settings ▸ Bundles ▸ Advanced).

    /// Sender names that only programs use: anywhere in the part before the @…
    static let automatedParts = ["noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "do_not_reply",
                                 "notification", "notify", "alert", "mailer", "newsletter", "digest", "bounce",
                                 "automated", "auto-confirm"]
    /// …or the whole of it.
    static let automatedNames: Set<String> = ["info", "news", "updates", "update", "receipts", "receipt", "orders",
                                              "order", "billing", "invoice", "invoices", "store", "shop", "marketing",
                                              "offers", "deals", "promotions", "promo", "account", "accounts",
                                              "security", "service", "travel", "reservations", "reservation",
                                              "booking", "bookings", "confirmation", "confirmations", "statements",
                                              "payments", "rewards", "membership"]
    /// Sender names of notifications (rather than newsletters, even with an unsubscribe link).
    static let notificationParts = ["notif", "alert", "security", "account", "noreply-notify"]
    /// Sender names of newsletters.
    static let newsletterParts = ["newsletter", "news", "digest", "weekly", "daily"]
    /// Services that mostly send newsletters people chose to read.
    static let newsletterDomains = ["substack.com", "beehiiv.com", "buttondown.email", "buttondown.com", "ghost.io",
                                    "convertkit.com", "ck.page", "kit.com", "mailchimpapp.com", "revue.email",
                                    "medium.com", "patreon.com", "tinyletter.com", "letterdrop.com"]
    /// Subjects of newsletters.
    static let newsletterPhrases = ["newsletter", "digest", "issue", "edition", "roundup", "round up", "this week in",
                                    "weekly", "the week", "vol", "volume", "dispatch", "briefing", "bulletin"]
    /// Social networks: their mail is notifications (someone posted, liked, followed…), never a newsletter.
    static let socialDomains = ["instagram.com", "mail.instagram.com", "facebookmail.com", "facebook.com",
                                "x.com", "twitter.com", "tiktok.com", "pinterest.com", "reddit.com", "redditmail.com",
                                "threads.net", "snapchat.com", "discord.com", "nextdoor.com", "youtube.com",
                                "quora.com", "tumblr.com", "bsky.app", "strava.com", "meetup.com", "goodreads.com",
                                "letterboxd.com", "twitch.tv", "whatsapp.com"]
    /// Subjects of alerts you set up (job matches, price and stock watches, new releases…).
    static let alertPhrases = ["alert", "alerts", "match", "matches", "matched", "new jobs", "jobs for", "job for",
                               "recommended for you", "price drop", "price alert", "back in stock", "in stock",
                               "watchlist", "watch list", "wishlist", "wish list", "pull list", "new release",
                               "new releases", "now available", "released", "is live", "followed", "following",
                               "mentioned you", "tagged you", "commented", "liked", "new follower", "new message",
                               "you missed", "posted", "shared", "new activity"]
    /// Subjects of marketing.
    static let promotionPhrases = ["sale", "sales", "off", "deal", "deals", "offer", "offers", "save", "savings",
                                   "discount", "coupon", "promo", "promotion", "free shipping", "limited time",
                                   "last chance", "ends today", "ends tonight", "ends soon", "exclusive", "special",
                                   "specials", "new arrivals", "shop", "just for you", "event", "trade in", "lease",
                                   "financing", "test drive", "upgrade", "black friday", "cyber monday", "clearance",
                                   "reward", "rewards", "points", "bonus", "gift", "win", "giveaway", "don t miss",
                                   "hurry", "flash", "members only", "early access"]
    /// Sender names of marketing.
    static let promotionParts = ["marketing", "offers", "offer", "deals", "promo", "sales", "shop", "store", "specials"]

    static let travelDomains = ["united.com", "delta.com", "aa.com", "southwest.com", "jetblue.com", "alaskaair.com",
                                "britishairways.com", "ba.com", "lufthansa.com", "airfrance.fr", "airfrance.com", "klm.com",
                                "aircanada.ca", "aircanada.com", "emirates.com", "qatarairways.com", "ryanair.com",
                                "easyjet.com", "flyfrontier.com", "spirit.com", "hawaiianairlines.com", "virginatlantic.com",
                                "turkishairlines.com", "singaporeair.com", "cathaypacific.com", "qantas.com", "airbnb.com",
                                "booking.com", "expedia.com", "hotels.com", "marriott.com", "hilton.com", "hyatt.com",
                                "ihg.com", "amtrak.com", "kayak.com", "tripit.com", "vrbo.com", "priceline.com",
                                "hertz.com", "avis.com", "enterprise.com", "nationalcar.com", "sixt.com", "trainline.com",
                                "eurostar.com", "agoda.com", "hopper.com"]
    static let travelPhrases = ["itinerary", "boarding pass", "flight", "check in", "checkin", "reservation", "booking",
                                "your trip", "trip to", "e ticket", "eticket", "hotel", "car rental", "rental car",
                                "seat assignment", "gate change", "your stay", "upcoming stay"]
    static let receiptPhrases = ["receipt", "order", "invoice", "payment", "purchase", "shipped", "shipping", "delivered",
                                 "delivery", "refund", "subscription", "renewal", "your bill", "billing", "statement",
                                 "paid", "transaction", "donation", "tracking number", "bill", "ebill", "e bill",
                                 "amount due", "payment due", "due date", "past due", "autopay", "auto pay",
                                 "minimum payment", "balance due"]
    /// Subjects of notices about you (applications, accounts, appointments): Notifications,
    /// even from a list sender, rather than Newsletters.
    static let noticePhrases = ["application", "applied", "applying", "candidate", "interview", "position",
                                "your account", "account", "password", "verify", "verification", "sign in",
                                "signed in", "login", "log in", "security", "appointment", "reminder", "confirm",
                                "confirmed", "confirmation", "approved", "declined", "status", "update on",
                                "action required", "your request", "your claim", "your policy", "document",
                                "documents", "tax", "notice", "has been received", "was received", "thank you for"]
    /// Hiring systems and similar programs that send notices, not newsletters.
    static let noticeDomains = ["myworkday.com", "workday.com", "greenhouse.io", "greenhouse-mail.io", "lever.co",
                                "hire.lever.co", "smartrecruiters.com", "icims.com", "ashbyhq.com", "jobvite.com",
                                "taleo.net", "successfactors.com", "bamboohr.com", "breezy.hr", "workable.com",
                                "recruitee.com", "jazzhr.com", "applytojob.com", "paylocity.com", "ultipro.com",
                                "indeed.com", "indeedemail.com", "linkedin.com"]

    /// The subject as words, with a space at each end, so phrases match whole words
    /// (" order " is in "Your order has shipped", not in "Border crossing").
    static func words(_ text: String) -> String {
        if let quick = asciiWords(text) { return quick }
        let pieces = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return " " + pieces.joined(separator: " ") + " "
    }

    /// `words` for plain-ASCII text (nearly every subject), on bytes: the same result, much
    /// quicker. Nil for anything else.
    static func asciiWords(_ text: String) -> String? {
        var out: [UInt8] = [0x20]
        out.reserveCapacity(text.utf8.count + 2)
        for byte in text.utf8 {
            guard byte < 0x80 else { return nil }
            switch byte {
            case 0x41...0x5A: out.append(byte + 0x20)
            case 0x61...0x7A, 0x30...0x39: out.append(byte)
            default: if out.last != 0x20 { out.append(0x20) }
            }
        }
        if out.count == 1 { out.append(0x20) } else if out.last != 0x20 { out.append(0x20) }
        return String(decoding: out, as: UTF8.self)
    }

    /// Whether `words` (from `words`) has any of the phrases as whole words. Searches the bytes
    /// in place, without making a padded copy of every phrase for every message.
    static func contains(_ words: String, anyOf phrases: [String]) -> Bool {
        var words = words
        return words.withUTF8 { haystack in
            phrases.contains { phrase in
                var phrase = phrase
                return phrase.withUTF8 { needle in occurs(needle, in: haystack, asWord: true) }
            }
        }
    }

    /// Whether `part` occurs anywhere in `text` (a byte search; for addresses' parts).
    static func has(_ text: String, part: String) -> Bool {
        var text = text, part = part
        return text.withUTF8 { haystack in part.withUTF8 { needle in occurs(needle, in: haystack, asWord: false) } }
    }

    /// A byte search; `asWord`: only where there's a space just before and just after.
    private static func occurs(_ needle: UnsafeBufferPointer<UInt8>, in haystack: UnsafeBufferPointer<UInt8>, asWord: Bool) -> Bool {
        guard let base = haystack.baseAddress else { return needle.isEmpty }
        guard let first = needle.baseAddress else { return !asWord }
        var offset = 0
        while haystack.count - offset >= needle.count,
              let found = memmem(base + offset, haystack.count - offset, first, needle.count) {
            let at = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
            if !asWord { return true }
            if at > 0, at + needle.count < haystack.count, haystack[at - 1] == 0x20, haystack[at + needle.count] == 0x20 {
                return true
            }
            offset = at + 1
        }
        return false
    }

    /// The built-in bundle a message looks like it belongs in, or nil for a person (or for a
    /// message whose headers haven't been looked at yet and whose sender looks like a person).
    static func guess(signals: MailSignals, address: String, subject: String,
                      lists: BundleWords = .current) -> MailBundle? {
        let address = address.lowercased()
        let parts = address.split(separator: "@", maxSplits: 1).map(String.init)
        let local = parts.first ?? ""
        let domain = parts.count == 2 ? parts[1] : ""
        let automatedSender = lists.automatedParts.contains { has(local, part: $0) } || lists.automatedNames.contains(local)
        guard signals.isAutomated || automatedSender else { return nil }

        let subjectWords = words(subject)
        func from(_ domains: [String]) -> Bool { domains.contains { domain == $0 || domain.hasSuffix("." + $0) } }
        if from(lists.travelDomains) || contains(subjectWords, anyOf: lists.travelPhrases) { return .travel }
        if contains(subjectWords, anyOf: lists.receiptPhrases) { return .receipts }
        // Notifications: social networks, hiring sites, alerts you set up, notices about you.
        if from(lists.socialDomains) || from(lists.noticeDomains) { return .notifications }
        if lists.notificationParts.contains(where: { has(local, part: $0) }) || signals.contains(.autoSubmitted) { return .notifications }
        if contains(subjectWords, anyOf: lists.noticePhrases) || contains(subjectWords, anyOf: lists.alertPhrases) { return .notifications }
        // Newsletters only with something that says so: the service, the sender's name, the subject.
        if from(lists.newsletterDomains) || lists.newsletterParts.contains(where: { has(local, part: $0) })
            || contains(subjectWords, anyOf: lists.newsletterPhrases) { return .newsletters }
        // Other list mail is a business selling something.
        if lists.promotionParts.contains(where: { has(local, part: $0) }) || contains(subjectWords, anyOf: lists.promotionPhrases)
            || !signals.intersection([.listID, .unsubscribe, .bulk]).isEmpty { return .promotions }
        return .notifications
    }

    /// Which bundle a message goes in, if any. In order: flagged mail stays out; what you've
    /// taught for its sender; the first label bundle it has; mail from people you've written
    /// to stays out; then the guess. (Gmail's categories are labels, not bundles: GmailCategories.swift.)
    static func bundle(for message: MessageSummary, settings: BundleSettings, labels: [MailLabel],
                       gmail: Bool, people: Set<String>) -> MailBundle? {
        guard settings.isOn, !message.isFlagged else { return nil }
        let address = message.senderAddress.lowercased()
        if !address.isEmpty, let taught = settings.senders[address] {
            guard taught != BundleSettings.people, let bundle = MailBundle(key: taught),
                  settings.isUsable(bundle, labels: labels) else { return nil }
            return bundle
        }
        if !message.labels.isEmpty {
            for id in settings.labelBundles {
                guard let label = labels.first(where: { $0.id == id }) else { continue }
                let key = label.key(gmail: gmail)
                if message.labels.contains(where: { gmail ? $0 == key : $0.lowercased() == key.lowercased() }) {
                    return .label(id)
                }
            }
        }
        if !address.isEmpty, people.contains(address) { return nil }
        guard let guessed = guess(signals: message.signals, address: address, subject: message.subject),
              settings.isUsable(guessed, labels: labels) else { return nil }
        return guessed
    }

    // MARK: - Rows

    /// Gathers bundled mail: a conversation goes into a bundle when every one of its messages
    /// here belongs to that bundle (a conversation with a person in it stays a conversation).
    /// Each bundle becomes one thread, keyed "bundle:<key>", its messages newest first.
    static func group(_ threads: [MessageThread],
                      bundleOf: (MessageSummary) -> MailBundle?,
                      info: (MailBundle) -> (name: String, symbol: String, color: LabelColor)) -> [MessageThread] {
        var kept: [MessageThread] = []
        var buckets: [MailBundle: [MessageSummary]] = [:]
        var order: [MailBundle] = []
        for thread in threads {
            let here = thread.inFolder
            let bundles = Set(here.map { bundleOf($0) })
            if bundles.count == 1, let only = bundles.first, let bundle = only {
                if buckets[bundle] == nil { order.append(bundle) }
                buckets[bundle, default: []] += here
            } else {
                kept.append(thread)
            }
        }
        let newer = Threading.newerFirst
        for bundle in order {
            let messages = (buckets[bundle] ?? []).sorted(by: newer)
            guard let newest = messages.first else { continue }
            var senders: [String] = []
            for message in messages {
                let name = message.from.isEmpty ? message.senderAddress : message.from
                if !name.isEmpty, !senders.contains(name) { senders.append(name) }
            }
            let shown = info(bundle)
            kept.append(MessageThread(
                key: "bundle:" + bundle.key,
                members: messages.map { ThreadMember(message: $0, depth: 0, isElsewhere: false) },
                newest: newest,
                bundle: BundleInfo(key: bundle.key, name: shown.name, symbol: shown.symbol, color: shown.color,
                                   senders: senders.joined(separator: ", "))))
        }
        return kept.sorted { newer($0.newest, $1.newest) }
    }
}

/// The lists `MailBundles.guess` uses, editable in Settings ▸ Bundles ▸ Advanced.
nonisolated enum BundleList: String, CaseIterable, Sendable {
    case automatedParts, automatedNames, travelDomains, travelPhrases, receiptPhrases, socialDomains, noticeDomains,
         notificationParts, noticePhrases, alertPhrases, newsletterDomains, newsletterParts, newsletterPhrases,
         promotionParts, promotionPhrases

    /// What a list's terms are matched against: a subject's words, the sender's name before
    /// the @ (or part of it), or the sender's domain (or one it's under).
    enum Kind { case subject, senderName, domain }

    var kind: Kind {
        switch self {
        case .travelDomains, .socialDomains, .noticeDomains, .newsletterDomains: return .domain
        case .automatedParts, .automatedNames, .notificationParts, .newsletterParts, .promotionParts: return .senderName
        case .travelPhrases, .receiptPhrases, .noticePhrases, .alertPhrases, .newsletterPhrases, .promotionPhrases: return .subject
        }
    }

    /// The list as it came.
    var defaults: [String] {
        switch self {
        case .automatedParts: return MailBundles.automatedParts
        case .automatedNames: return MailBundles.automatedNames.sorted()
        case .travelDomains: return MailBundles.travelDomains
        case .travelPhrases: return MailBundles.travelPhrases
        case .receiptPhrases: return MailBundles.receiptPhrases
        case .socialDomains: return MailBundles.socialDomains
        case .noticeDomains: return MailBundles.noticeDomains
        case .notificationParts: return MailBundles.notificationParts
        case .noticePhrases: return MailBundles.noticePhrases
        case .alertPhrases: return MailBundles.alertPhrases
        case .newsletterDomains: return MailBundles.newsletterDomains
        case .newsletterParts: return MailBundles.newsletterParts
        case .newsletterPhrases: return MailBundles.newsletterPhrases
        case .promotionParts: return MailBundles.promotionParts
        case .promotionPhrases: return MailBundles.promotionPhrases
        }
    }

    /// A term as typed, as it's matched: a phrase as `MailBundles.words` makes a subject
    /// ("Don't miss" is "don t miss"), a name or domain lowercased (a domain without "@").
    func normalize(_ term: String) -> String {
        switch kind {
        case .subject: return MailBundles.words(term).trimmingCharacters(in: .whitespaces)
        case .senderName: return term.lowercased().filter { !$0.isWhitespace }
        case .domain:
            let plain = term.lowercased().filter { !$0.isWhitespace }
            return String(plain.drop(while: { $0 == "@" || $0 == "." }))
        }
    }

    /// The list now (as edited, or as it came).
    var terms: [String] { BundleWords.store.edited[rawValue] ?? defaults }

    var isEdited: Bool { BundleWords.store.edited[rawValue] != nil }
}

/// The guesses' lists as edited, stored under `bundleWords` (only the ones changed).
nonisolated struct BundleWords: Sendable {
    let automatedParts: [String]
    let automatedNames: Set<String>
    let travelDomains, travelPhrases, receiptPhrases, socialDomains, noticeDomains, notificationParts,
        noticePhrases, alertPhrases, newsletterDomains, newsletterParts, newsletterPhrases, promotionParts,
        promotionPhrases: [String]

    init(edited: [String: [String]]) {
        func list(_ list: BundleList) -> [String] { edited[list.rawValue] ?? list.defaults }
        automatedParts = list(.automatedParts)
        automatedNames = Set(list(.automatedNames))
        travelDomains = list(.travelDomains)
        travelPhrases = list(.travelPhrases)
        receiptPhrases = list(.receiptPhrases)
        socialDomains = list(.socialDomains)
        noticeDomains = list(.noticeDomains)
        notificationParts = list(.notificationParts)
        noticePhrases = list(.noticePhrases)
        alertPhrases = list(.alertPhrases)
        newsletterDomains = list(.newsletterDomains)
        newsletterParts = list(.newsletterParts)
        newsletterPhrases = list(.newsletterPhrases)
        promotionParts = list(.promotionParts)
        promotionPhrases = list(.promotionPhrases)
    }

    static let store = EditedWordLists(key: "bundleWords") { BundleWords(edited: $0) }

    static var current: BundleWords { store.value }
}

/// People you've written to (per account, from its `correspondents`), looked up at most once a
/// minute while the list is laid out.
@MainActor
enum BundlePeople {
    private static var cache: [UUID: (at: Date, people: Set<String>)] = [:]

    static func people(for account: UUID) -> Set<String> {
        if let cached = cache[account], Date.now.timeIntervalSince(cached.at) < 60 { return cached.people }
        let people = MailStore.forAccount(account).writtenTo()
        cache[account] = (.now, people)
        return people
    }
}

/// Messages waiting for a bundle to be chosen for their senders (v).
struct PendingBundling: Identifiable {
    let id = UUID()
    let ids: [MessageSummary.ID]
    /// Their senders' addresses (lowercased, no repeats).
    let senders: [String]
}

extension ContentView {
    // MARK: - Bundles

    /// Bundling happens in an inbox (or All Inboxes), not in search results.
    var isBundling: Bool {
        bundleSettings.isOn && !isSearching && (isAllInboxes || currentFolder.isInbox)
    }

    /// The list has rows that stand for several messages (conversations or bundles).
    var groupsRows: Bool { isThreaded || isBundling }

    /// A bundle's name, symbol, and color (a label bundle's are its label's).
    func bundleInfo(_ bundle: MailBundle) -> (name: String, symbol: String, color: LabelColor) {
        if case .label(let id) = bundle, let label = mailLabels.first(where: { $0.id == id }) {
            return (label.name, bundle.symbol, label.color)
        }
        return (bundle.builtInName, bundle.symbol, bundle.builtInColor)
    }

    /// Which bundle a message is in.
    func bundleOf(_ message: MessageSummary) -> MailBundle? {
        MailBundles.bundle(for: message, settings: bundleSettings, labels: mailLabels,
                           gmail: usesGmailLabels(message.account), people: BundlePeople.people(for: message.account))
    }

    /// The list's conversations with bundled mail gathered (rebuildRows).
    func bundled(_ threads: [MessageThread]) -> [MessageThread] {
        MailBundles.group(threads, bundleOf: { bundleOf($0) }, info: { bundleInfo($0) })
    }

    /// v, Message ▸ Bundle…: choose a bundle for the senders of the selected messages.
    func requestBundling(_ rows: [MessageSummary.ID]) {
        let ids = expandingThreads(rows)
        let found = summaries(ids)
        var senders: [String] = []
        var seen: Set<String> = []
        for id in ids {
            let address = (found[id]?.senderAddress ?? "").lowercased()
            if !address.isEmpty, seen.insert(address).inserted { senders.append(address) }
        }
        guard !senders.isEmpty else {
            status = ids.isEmpty ? "Nothing selected." : "Couldn't tell who sent that, so there's nothing to teach."
            return
        }
        pendingBundling = PendingBundling(ids: ids, senders: senders)
    }

    /// The bundle the senders are in now, when they're all in the same one (nil: People, or mixed).
    func currentBundle(of pending: PendingBundling) -> MailBundle?? {
        let bundles = Set(summaries(pending.ids).values.map { bundleOf($0) })
        return bundles.count == 1 ? bundles.first : nil
    }

    /// Puts the senders in a bundle from now on (nil: People, never bundled).
    func teachBundle(_ bundle: MailBundle?, senders: [String]) {
        var settings = bundleSettings
        for sender in senders {
            settings.senders[sender] = bundle?.key ?? BundleSettings.people
        }
        bundleSettings = settings
        BundleSettings.write(settings)
        rebuildRows()
        let one = senders.count == 1 ? senders[0] : nil
        if let bundle {
            let name = bundleInfo(bundle).name
            status = one.map { String(localized: "Mail from \($0) goes in \(name) from now on.") }
                ?? String(localized: "Mail from these \(senders.count) senders goes in \(name) from now on.")
        } else {
            status = one.map { String(localized: "Mail from \($0) stays out of bundles from now on.") }
                ?? String(localized: "Mail from these \(senders.count) senders stays out of bundles from now on.")
        }
    }

    /// Settings changed bundles (or labels changed): lay the list out again.
    func bundlesDidChange() {
        bundleSettings = BundleSettings.current
        rebuildRows()
    }
}
