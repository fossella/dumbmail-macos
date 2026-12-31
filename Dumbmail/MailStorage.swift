import Foundation

/// Mail on This Mac (Settings ▸ General): how much of each account's mail its cache keeps.
///
/// - Keep mail from the last…: summaries (sender, subject, date, flags) older than this are
///   dropped from this Mac, outside the inbox and Drafts, and Load Older (and the Cleaner's
///   Look Through All of Them) stops there. The mail stays on the server; searching the
///   server finds it. Everything, by default.
/// - Keep downloaded messages for…: older messages' downloads are dropped; opening one
///   downloads it again, and its words stay in the search index. A year, by default.
///
/// Flagged and snoozed mail and Drafts are always kept, and so is anything downloaded in the
/// last month (an old message you just opened). Trimming runs soon after launch, then about
/// once a day, and right away when a setting is shortened. Each runs in batches, so the cache
/// is never held for long. The free space it leaves inside the file is used again before the
/// file grows; Compact gives it back to the disk.
nonisolated enum MailStorage {
    static let keepMailKey = "keepMailMonths"
    static let keepDownloadsKey = "keepDownloadsMonths"
    private static let lastTrimKey = "mailStorageLastTrim"

    /// Months, 0 for everything.
    static let mailChoices = [6, 12, 24, 60, 0]
    static let downloadChoices = [1, 3, 12, 0]
    static let defaultMailMonths = 0
    static let defaultDownloadMonths = 12

    /// Mail the Cleaner's Look Through All of Them brings in from beyond the oldest date kept
    /// stays this long, so it can be cleaned up, before trimming takes what's left of it.
    static let holdForCleaning: TimeInterval = 7 * 24 * 60 * 60

    /// Anything downloaded this lately is kept, however old the message.
    static let recentlyDownloaded: TimeInterval = 30 * 24 * 60 * 60

    // MARK: Settings, per account

    static func keepMailMonths(for account: UUID) -> Int {
        months(keepMailKey, account) ?? defaultMailMonths
    }

    static func keepDownloadMonths(for account: UUID) -> Int {
        months(keepDownloadsKey, account) ?? defaultDownloadMonths
    }

    static func setKeepMailMonths(_ months: Int, for account: UUID) {
        set(keepMailKey, account, months)
    }

    static func setKeepDownloadMonths(_ months: Int, for account: UUID) {
        set(keepDownloadsKey, account, months)
    }

    private static func months(_ key: String, _ account: UUID) -> Int? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Int])?[account.uuidString]
    }

    private static func set(_ key: String, _ account: UUID, _ months: Int) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        all[account.uuidString] = months
        UserDefaults.standard.set(all, forKey: key)
    }

    /// The oldest date whose summaries are kept, or nil for everything.
    static func mailCutoff(for account: UUID, now: Date = .now) -> Date? {
        cutoff(months: keepMailMonths(for: account), now: now)
    }

    /// The oldest date whose downloads are kept, or nil for always.
    static func downloadCutoff(for account: UUID, now: Date = .now) -> Date? {
        cutoff(months: keepDownloadMonths(for: account), now: now)
    }

    static func cutoff(months: Int, now: Date = .now) -> Date? {
        months > 0 ? Calendar.current.date(byAdding: .month, value: -months, to: now) : nil
    }

    /// "6 months", "1 year", "5 years", "1 month".
    static func label(months: Int) -> String {
        if months % 12 == 0 {
            let years = months / 12
            return years == 1 ? String(localized: "1 year") : String(localized: "\(years) years")
        }
        return months == 1 ? String(localized: "1 month") : String(localized: "\(months) months")
    }

    /// "the last year", "the last 6 months": how far back mail is kept, as it goes into "… all 1,234
    /// from %@". A whole phrase per count, so each language can give it the case its sentence needs.
    static func lastPeriod(months: Int) -> String {
        if months == 12 { return String(localized: "the last year") }
        if months % 12 == 0 { return String(localized: "the last \(months / 12) years") }
        return String(localized: "the last \(months) months")
    }

    /// Whether Load Older keeps mail dated `date` in `folder` (the inbox and Drafts keep all).
    static func keeps(_ message: MessageSummary, in folder: Folder, account: AccountSettings?, cutoff: Date?) -> Bool {
        guard let cutoff, folder.id != Folder.inbox.id, folder.id != account?.draftsFolder.id,
              let date = message.date else { return true }
        return date >= cutoff || message.isFlagged
    }

    // MARK: Usage

    struct Usage: Sendable, Equatable {
        /// The cache's files.
        var file: Int
        /// Downloaded messages, and how many.
        var downloads: Int
        var downloaded: Int
        /// Free space inside the file.
        var free: Int

        /// "Using 627 MB: 243 MB of downloaded messages (3,120); 350 MB is free space…"
        var text: String {
            var parts = [String(localized: "Using \(ByteCount.text(file))"), String(localized: "\(ByteCount.text(downloads)) of it downloaded messages (\(downloaded.formatted()))")]
            if free > 0 { parts.append(String(localized: "\(ByteCount.text(free)) free space inside, used again before the file grows")) }
            return parts.joined(separator: "; ") + "."
        }

        /// Worth compacting: a good share of the file is free space.
        var isWorthCompacting: Bool { free > 20_000_000 && free * 5 > file }
    }

    // MARK: Trimming

    /// What one trim removed.
    struct Trimmed: Sendable {
        var messages = 0
        var downloads = 0
    }

    /// Trims one account's cache to its settings, off the main thread.
    static func trim(_ account: AccountSettings) async -> Trimmed {
        let id = account.id
        let drafts = account.draftsFolder
        let result = await Task.detached(priority: .utility) { () -> Trimmed in
            let store = MailStore.forAccount(id)
            var trimmed = Trimmed()
            if let cutoff = mailCutoff(for: id) {
                trimmed.messages = store.trimMessages(before: cutoff, drafts: drafts)
            }
            if let cutoff = downloadCutoff(for: id) {
                trimmed.downloads = store.trimBodies(before: cutoff, storedBefore: Date().addingTimeInterval(-recentlyDownloaded),
                                                     drafts: drafts)
            }
            return trimmed
        }.value
        if result.messages > 0 {
            MailSpotlight.update(id)   // the removed summaries leave Spotlight too
            await MainActor.run {
                NotificationCenter.default.post(name: .cachedMailDidChange, object: nil, userInfo: ["account": id])
            }
        }
        if result.messages + result.downloads > 0 {
            print("Mail on This Mac: \(account.label): removed \(result.messages) old summaries and \(result.downloads) old downloads")
        }
        return result
    }

    /// Every account, if a day has passed since the last time (or never).
    @MainActor
    static func trimIfDue(_ accounts: [AccountSettings]) {
        let last = UserDefaults.standard.object(forKey: lastTrimKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 20 * 60 * 60 else { return }
        UserDefaults.standard.set(Date(), forKey: lastTrimKey)
        Task {
            for account in accounts { _ = await trim(account) }
        }
    }

    /// Drops every download in an account's cache (not Drafts'); the summaries stay.
    static func clearDownloads(_ account: AccountSettings) async -> Int {
        let id = account.id
        let drafts = account.draftsFolder
        return await Task.detached(priority: .userInitiated) {
            let future = Date.distantFuture
            return MailStore.forAccount(id).trimBodies(before: future, storedBefore: future, drafts: drafts)
        }.value
    }
}

extension Notification.Name {
    /// Mail was added to or removed from a cache from elsewhere (the Cleaner's Look Through All
    /// of Them, Mail on This Mac's trimming); userInfo "account" (UUID), and "folder" (the
    /// folder's id) if it was just one folder.
    static let cachedMailDidChange = Notification.Name("cachedMailDidChange")
}
