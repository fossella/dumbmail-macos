import Foundation
import WidgetKit

/// Keeps the widgets' summary (Shared/WidgetSnapshot.swift) current: each account's unread
/// count, the newest flagged messages, and each saved search's newest matches, as the window
/// would show them (accounts office hours have closed have no count; accounts a Focus hides are left
/// out). Asked after every sync, flag change, and settings change; a burst of asks makes one
/// update a moment later. Widgets are only told to redraw when something changed.
nonisolated enum WidgetFeed {
    /// Messages per list (the large widget shows about this many).
    static let listLength = 8

    static func update() {
        Task.detached(priority: .utility) { await WidgetFeedQueue.shared.ask() }
    }

    static func snapshot() -> WidgetSnapshot {
        let all = Accounts.all
        let shown = FocusFilter.visible(all)
        func color(_ account: AccountSettings) -> String { account.displayColor(in: all).rawValue }

        var snapshot = WidgetSnapshot()
        snapshot.focusNote = FocusFilter.note(all: all)
        snapshot.accounts = shown.map { account in
            let open = OfficeHours.isOpen(account.id)
            return WidgetSnapshot.Account(
                id: account.id, label: account.label, color: color(account),
                unread: open ? MailStore.forAccount(account.id).unreadCount(in: .inbox) : nil,
                note: open ? nil : OfficeHours.summary(for: account.id))
        }

        func messages(_ query: String, in accounts: [AccountSettings]) -> [WidgetSnapshot.Message] {
            let parsed = SearchQuery.parse(query)
            return accounts
                .flatMap { account in
                    MailStore.forAccount(account.id).search(parsed, limit: listLength).map { ($0, account) }
                }
                .sorted { ($0.0.date ?? .distantPast) > ($1.0.date ?? .distantPast) }
                .prefix(listLength)
                .map { message, account in
                    WidgetSnapshot.Message(
                        id: MailSpotlight.identifier(for: message.id), sender: message.from,
                        subject: message.subject, date: message.date, isUnread: !message.isSeen,
                        accountLabel: account.label, color: color(account))
                }
        }

        // Closed accounts' mail isn't listed either: the widget shouldn't call you back.
        let open = shown.filter { OfficeHours.isOpen($0.id) }
        snapshot.flagged = messages("is:flagged", in: open)
        snapshot.savedSearches = SavedSearches.visible(SavedSearches.all, accounts: shown.map(\.id)).map { search in
            let where_ = search.account.map { id in open.filter { $0.id == id } } ?? open
            return WidgetSnapshot.SearchResult(id: search.id, name: search.name, query: search.trimmedQuery,
                                               messages: messages(search.trimmedQuery, in: where_))
        }
        return snapshot
    }
}

/// One update at a time; asks during one become a single update after it.
actor WidgetFeedQueue {
    static let shared = WidgetFeedQueue()

    private var running = false
    private var again = false

    func ask() async {
        if running {
            again = true
            return
        }
        running = true
        repeat {
            again = false
            try? await Task.sleep(for: .seconds(1))   // let a burst of changes settle
            if WidgetFeed.snapshot().save() {
                WidgetCenter.shared.reloadAllTimelines()
            }
        } while again
        running = false
    }
}
