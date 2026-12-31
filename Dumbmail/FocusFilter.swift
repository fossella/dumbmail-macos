import AppIntents
import Foundation

/// Focus filters: System Settings ▸ Focus ▸ (a Focus) ▸ Focus Filters ▸ dumbmail chooses which
/// accounts show while that Focus is on. The others leave the window, All Inboxes, the folder
/// list, notifications, the unread counts, and the Dock badge, and come back when it ends.
/// Their mail still arrives (unless "keep checking" is off); nothing about them changes.
nonisolated enum FocusFilter {
    /// What the Focus on now asks for. Saved, because the system may set it while the app
    /// isn't running.
    struct Settings: Codable, Equatable, Sendable {
        var accounts: [UUID]
        var keepChecking: Bool
    }

    static let key = "focusFilter"

    /// The filter in force, or nil when no Focus filters dumbmail (or it leaves no account to show).
    static var current: Settings? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let settings = try? JSONDecoder().decode(Settings.self, from: data) else { return nil }
        let all = Set(Accounts.all.map(\.id))
        // Accounts removed since don't count; if none of its accounts is left, nothing is hidden.
        return settings.accounts.contains(where: all.contains) ? settings : nil
    }

    static func set(_ settings: Settings?) {
        if let settings, !settings.accounts.isEmpty, let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        Task { @MainActor in
            NotificationCenter.default.post(name: .focusFilterDidChange, object: nil)
        }
    }

    /// Whether an account shows (always, with no filter).
    static func shows(_ account: UUID) -> Bool {
        current.map { $0.accounts.contains(account) } ?? true
    }

    /// The accounts that show, in their usual order.
    static func visible(_ accounts: [AccountSettings]) -> [AccountSettings] {
        guard let current else { return accounts }
        return accounts.filter { current.accounts.contains($0.id) }
    }

    /// Whether an account's mail is fetched: shown, or hidden with "keep checking" on.
    static func mayCheck(_ account: UUID) -> Bool {
        guard let current else { return true }
        return current.accounts.contains(account) || current.keepChecking
    }

    /// The location bar's note while a filter hides something: "Focus: only you@work.com".
    static func note(all: [AccountSettings]) -> String? {
        guard let current else { return nil }
        let shown = all.filter { current.accounts.contains($0.id) }
        guard shown.count < all.count else { return nil }
        let names = shown.map(\.label)
        let list = names.count <= 2 ? names.formatted(.list(type: .and)) : String(localized: "\(names.count) accounts")
        let hidden = all.count - shown.count
        return current.keepChecking ? String(localized: "Focus: only \(list) · \(hidden) hidden")
            : String(localized: "Focus: only \(list) · \(hidden) hidden (not checked)")
    }
}

extension Notification.Name {
    /// A Focus turned dumbmail's filter on, off, or changed it.
    static let focusFilterDidChange = Notification.Name("focusFilterDidChange")
}

/// The filter as System Settings shows and edits it. The system runs it when its Focus comes
/// on (with the chosen accounts) and when it ends (with none: everything shows again).
struct MailFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Show Mail Accounts"
    static let description: IntentDescription? = IntentDescription("Choose which accounts dumbmail shows while this Focus is on. The others are hidden from the window, notifications, and the Dock badge until it ends.")

    @Parameter(title: "Accounts", description: "The accounts to show during this Focus")
    var accounts: [AccountEntity]?

    @Parameter(title: "Keep checking hidden accounts", description: "Their mail keeps arriving quietly, ready when the Focus ends", default: true)
    var keepChecking: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$accounts)") {
            \.$keepChecking
        }
    }

    var displayRepresentation: DisplayRepresentation {
        let names = accounts?.map(\.label) ?? []
        return DisplayRepresentation(
            title: names.isEmpty ? "All accounts" : "\(names.joined(separator: ", "))",
            subtitle: keepChecking ? "Hidden accounts still checked" : "Hidden accounts not checked")
    }

    func perform() async throws -> some IntentResult {
        let ids = accounts?.map(\.id) ?? []
        FocusFilter.set(ids.isEmpty ? nil : FocusFilter.Settings(accounts: ids, keepChecking: keepChecking))
        return .result()
    }
}

extension ContentView {
    /// The accounts this window shows: all of them, or the Focus's.
    var shownAccounts: [AccountSettings] { FocusFilter.visible(Accounts.all) }

    /// A Focus came on or ended: the window shows its accounts (moving off an account that's now
    /// hidden), hidden ones stop or keep being checked, and the counts and badge follow.
    func focusFilterDidChange() {
        accounts = shownAccounts
        connectBackgroundAccounts()
        refreshUnreadCounts()
        if isAllInboxes && accounts.count < 2 {
            isAllInboxes = false
            Accounts.setCurrent(accounts.first?.id ?? accountID)
            Task { await start() }
        } else if !FocusFilter.shows(accountID), let first = accounts.first {
            Accounts.setCurrent(first.id)
            Task { await start() }
        } else if isAllInboxes {
            Task { await refresh() }
        }
    }

    /// At launch: the Focus may have changed while the app wasn't running and the system
    /// didn't say. Asks which filter is in force now.
    func syncFocusFilter() async {
        guard let filter = try? await MailFocusFilter.current else { return }
        let ids = filter.accounts?.map(\.id) ?? []
        let settings = ids.isEmpty ? nil : FocusFilter.Settings(accounts: ids, keepChecking: filter.keepChecking)
        if settings != FocusFilter.current { FocusFilter.set(settings) }
    }
}
