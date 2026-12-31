import Foundation
import os

/// Gmail's categories (the Social, Updates, Forums and Promotions tabs, and Purchases and
/// Reservations), shown as gray labels on inbox mail. They're Gmail's, per message, as labels
/// are; they don't choose bundles (those follow senders and dumbmail's guesses). IMAP doesn't
/// show them (they aren't among X-GM-LABELS, and the IMAP library has no X-GM-RAW search), so
/// they come from the Gmail API, which an account signed in with Google may use (its
/// https://mail.google.com/ scope covers it). Accounts using an app password don't have them.
///
/// The API's `messages.list` answers with each message's `threadId`, which is X-GM-THRID in
/// hex, and every cached Gmail message already carries that as `serverThread` ("gm:<decimal>").
/// So the categories are kept per conversation, as Gmail's tabs show them: no new fetch over
/// IMAP, nothing new in the messages table.
@MainActor
enum GmailCategories {
    /// Per account: conversation ("gm:<X-GM-THRID>") → its categories, and when it was last asked.
    private static var maps: [UUID: [String: Set<GmailCategory>]] = [:]
    private static var lastAsked: [UUID: Date] = [:]
    private static var asking: Set<UUID> = []

    /// How far back each refresh looks, and how often it's asked without new mail.
    static let days = 60
    static let interval: TimeInterval = 10 * 60
    static let pageSize = 500
    static let pagesPerCategory = 2

    /// Whether this account can have them: Gmail, signed in with Google, and the setting on.
    static func applies(to account: AccountSettings?) -> Bool {
        guard let account, account.isGmail, account.oauthProvider == .google else { return false }
        return BundleSettings.current.usesGmailCategories
    }

    /// The categories of a message's conversation, as Gmail last told us, in a fixed order.
    static func categories(of message: MessageSummary) -> [GmailCategory] {
        guard !message.serverThread.isEmpty, let found = map(for: message.account)[message.serverThread] else { return [] }
        return GmailCategory.allCases.filter { found.contains($0) }
    }

    private static func map(for account: UUID) -> [String: Set<GmailCategory>] {
        if let map = maps[account] { return map }
        let map = load(account)
        maps[account] = map
        return map
    }

    /// After the inbox has synced: asks Gmail again when there's new mail (`newMail`), after
    /// Get Mail (`askAgain`), or when it's been a while, then tells the list to show them.
    /// Quiet on failure; a refused token waits for the next interval like anything else.
    static func refresh(_ accountID: UUID, newMail: Bool) async {
        guard let account = Accounts.account(accountID), applies(to: account), !asking.contains(accountID) else { return }
        if !newMail, let last = lastAsked[accountID], Date.now.timeIntervalSince(last) < interval { return }
        asking.insert(accountID)
        defer { asking.remove(accountID) }
        lastAsked[accountID] = .now
        do {
            var found: [String: Set<GmailCategory>] = [:]
            var complete = true
            for category in GmailCategory.allCases {
                let answer = try await threads(in: category, account: account)
                complete = complete && answer.complete
                for thread in answer.threads { found[thread, default: []].insert(category) }
            }
            var map = self.map(for: accountID)
            // A conversation in the window that Gmail no longer lists anywhere (moved out of
            // Promotions, say) loses what it had. Not when a category had more than was asked
            // for: it may be among the rest. What's older than the window keeps what it was told.
            if complete {
                let since = Date.now.addingTimeInterval(-Double(days) * 24 * 60 * 60)
                for thread in MailStore.forAccount(accountID).serverThreads(in: .inbox, since: since) where found[thread] == nil {
                    map[thread] = nil
                }
            }
            for (thread, categories) in found { map[thread] = categories }
            guard map != self.map(for: accountID) else { return }
            maps[accountID] = map
            save(map, for: accountID)
            NotificationCenter.default.post(name: .gmailCategoriesDidChange, object: nil)
        } catch {
            print("Gmail categories for \(account.label): \(error)")
        }
    }

    /// Get Mail: the sync it starts asks Gmail again, new mail or not.
    static func askAgain(_ accountID: UUID) {
        lastAsked[accountID] = nil
    }

    /// Forgets an account's (signed out, removed, or the setting turned off).
    static func forget(_ accountID: UUID) {
        maps[accountID] = nil
        lastAsked[accountID] = nil
        try? FileManager.default.removeItem(at: file(for: accountID))
    }

    // MARK: Asking Gmail

    private struct ListAnswer: Decodable {
        struct Message: Decodable { var threadId: String? }
        var messages: [Message]?
        var nextPageToken: String?
    }

    /// The conversations (as "gm:<decimal>") with inbox mail of the last `days` in a category,
    /// and whether that's all of them (not when there were more pages than `pagesPerCategory`).
    private static func threads(in category: GmailCategory, account: AccountSettings) async throws -> (threads: Set<String>, complete: Bool) {
        var threads: Set<String> = []
        var pageToken: String?
        for _ in 0..<pagesPerCategory {
            var parts = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages")!
            parts.queryItems = [
                URLQueryItem(name: "q", value: "in:inbox category:\(category.rawValue) newer_than:\(days)d"),
                URLQueryItem(name: "maxResults", value: String(pageSize)),
                URLQueryItem(name: "fields", value: "messages/threadId,nextPageToken"),
            ] + (pageToken.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            let data = try await get(parts.url!, account: account)
            // Nothing in the category: Gmail can answer with an empty body rather than {}.
            guard !data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D }) else { return (threads, true) }
            let answer = try JSONDecoder().decode(ListAnswer.self, from: data)
            for message in answer.messages ?? [] {
                if let hex = message.threadId, let thread = serverThread(fromHex: hex) { threads.insert(thread) }
            }
            guard let next = answer.nextPageToken else { return (threads, true) }
            pageToken = next
        }
        return (threads, pageToken == nil)
    }

    /// The API's thread id (X-GM-THRID in hex) as the cache keeps it: "gm:<decimal>".
    nonisolated static func serverThread(fromHex hex: String) -> String? {
        UInt64(hex, radix: 16).map { "gm:\($0)" }
    }

    private enum Failure: Error { case refused(Int, String) }

    private static func get(_ url: URL, account: AccountSettings) async throws -> Data {
        let token = try await OAuthTokens.shared.accessToken(for: account)
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return data }
        // Only a 2xx is success; every other answer is thrown.
        AuthLog.log.error("\(url.host ?? "", privacy: .public) answered \(status) for Gmail categories")
        if status == 401 { await OAuthTokens.shared.invalidate(account) }
        throw Failure.refused(status, ProviderVacation.errorMessage(data))
    }

    // MARK: Kept on disk

    /// In Caches: it can all be asked for again.
    private static func file(for account: UUID) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("gmail-categories-\(account.uuidString).json")
    }

    /// (A file from when each conversation had one category doesn't read: it's asked for again.)
    private static func load(_ account: UUID) -> [String: Set<GmailCategory>] {
        guard let data = try? Data(contentsOf: file(for: account)),
              let map = try? JSONDecoder().decode([String: Set<GmailCategory>].self, from: data) else { return [:] }
        return map
    }

    private static func save(_ map: [String: Set<GmailCategory>], for account: UUID) {
        if let data = try? JSONEncoder().encode(map) { try? data.write(to: file(for: account), options: .atomic) }
    }
}

/// One of Gmail's categories, as its search names it (`category:promotions`). Primary isn't
/// one here: it's what's left, and gets no label.
nonisolated enum GmailCategory: String, Codable, CaseIterable, Sendable {
    case promotions, social, updates, forums, purchases, reservations

    /// The label's name, as Gmail shows it.
    var name: String {
        switch self {
        case .promotions: return String(localized: "Promotions")
        case .social: return String(localized: "Social")
        case .updates: return String(localized: "Updates")
        case .forums: return String(localized: "Forums")
        case .purchases: return String(localized: "Purchases")
        case .reservations: return String(localized: "Reservations")
        }
    }
}

extension Notification.Name {
    /// Gmail's categories for some conversations changed (GmailCategories.swift).
    static let gmailCategoriesDidChange = Notification.Name("gmailCategoriesDidChange")
}

extension ContentView {
    /// A message's Gmail categories as tags (gray, like labels made in Gmail).
    func gmailCategoryChips(for message: MessageSummary) -> [LabelChip] {
        _ = gmailCategoriesVersion   // drawn again when Gmail's answer changes
        guard bundleSettings.usesGmailCategories, usesGmailLabels(message.account) else { return [] }
        return GmailCategories.categories(of: message).map { LabelChip(name: $0.name, color: nil) }
    }

    /// After an inbox sync: Gmail's categories for it.
    func refreshGmailCategories(_ account: UUID, afterUID: UInt32) async {
        let newMail = MailStore.forAccount(account).folderState(.inbox).highestUID > afterUID
        await GmailCategories.refresh(account, newMail: newMail && afterUID > 0)
    }
}
