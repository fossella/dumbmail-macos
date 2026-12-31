import SwiftUI

/// All Inboxes: every account's inbox in one list, newest first, each message marked with its
/// account's color and address. ⌘0, the account menu, or `i` (which also goes back).
///
/// Every account keeps its own connection open (`MailSession.forAccount`), idling on its inbox
/// unless it's the account on screen looking at another folder, so new mail anywhere shows up
/// at once: in All Inboxes, and in the account menus' unread counts.
enum AllInboxes {
    static let title = String(localized: "All Inboxes")

    /// Accounts whose folders have been looked up and inbox synced once this launch.
    @MainActor static var started: Set<UUID> = []
}

/// Which account a row's message is in, as All Inboxes shows it.
nonisolated struct AccountBadge: Equatable, Sendable {
    /// The account's full address ("jason@gmail.com"), so accounts with the same name at
    /// different domains can't be confused.
    let label: String
    let color: AccountColor
}

extension AccountColor {
    var swiftUIColor: Color {
        switch self {
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .teal: return .teal
        case .graphite: return .gray
        }
    }
}

extension ContentView {
    // MARK: - Showing it

    /// i: All Inboxes, or back to the account on screen's inbox.
    func toggleAllInboxes() {
        if isAllInboxes {
            switchAccount(to: accountID)
        } else {
            showAllInboxes()
        }
    }

    /// ⌘0, the account menu, i.
    func showAllInboxes() {
        guard accounts.count > 1, !isAllInboxes else { return }
        searchTask?.cancel()
        searchText = ""
        isAllInboxes = true
        currentFolder = .inbox
        MailSession.forAccount(accountID).watch(.inbox)
        selectedID = nil
        anchorID = nil
        selection = []
        openedID = nil
        openMessage = nil
        expandedThreads = []
        connectBackgroundAccounts()
        Task { await refresh() }
    }

    /// Every account's cached inbox (and Sent, for conversations).
    func loadAllInboxes() {
        // Each inbox, and any mail from it kept on this Mac only (On This Mac, LocalMail.swift).
        folderMessages = accounts.flatMap { account in
            let store = MailStore.forAccount(account.id)
            return store.messages(in: .inbox) + store.messages(in: .localInbox)
        }
        sentMessages = isThreaded
            ? accounts.flatMap { account in
                sentFolderIfKnown(of: account).map { MailStore.forAccount(account.id).messages(in: $0) } ?? []
            }
            : []
    }

    /// Syncs every inbox at once (each account on its own connection), files any junk and runs
    /// rules, then shows the result; then Sent (for conversations) and recent messages, account
    /// by account.
    func refreshAllInboxes() async {
        showCached(.inbox)
        status = String(localized: "\(folderSummary)  ·  checking for new mail…")
        let syncs = accounts.map { account in
            Task { () -> String in
                // Office hours: a closed account stays as it is.
                guard OfficeHours.mayFetch(.inbox, account: account) else { return "" }
                let lastUID = MailStore.forAccount(account.id).folderState(.inbox).highestUID
                do {
                    try await MailClient.sync(.inbox, account: account.id)
                } catch {
                    return String(localized: "\(account.label) is offline")
                }
                let note = await processNewMail(in: .inbox, account: account.id, afterUID: lastUID)
                await refreshGmailCategories(account.id, afterUID: lastUID)
                announceNewMail(account: account.id, afterUID: lastUID)
                await LocalMail.moveNewMail(in: .inbox, account: account)
                return note
            }
        }
        var notes: [String] = []
        for sync in syncs {
            let note = await sync.value
            if !note.isEmpty { notes.append(note) }
        }
        guard isAllInboxes, !isSearching else { return }
        showCached(.inbox)
        refreshUnreadCounts()
        status = ([folderSummary] + notes).joined(separator: "  ·  ")

        if isThreaded {
            for account in accounts {
                guard OfficeHours.isOpen(account.id), let sent = sentFolderIfKnown(of: account) else { continue }
                try? await MailClient.sync(sent, account: account.id)
            }
            guard isAllInboxes, !isSearching else { return }
            showCached(.inbox)
        }
        for account in accounts where OfficeHours.isOpen(account.id) {
            try? await MailClient.prefetchBodies(.inbox, account: account.id)
            BackgroundText.start(account, first: .inbox)
        }
    }

    /// Another account's inbox changed (or came back online): sync it quietly, file junk, run
    /// rules, and update the counts; if All Inboxes is on screen (`showing`), show the result.
    func syncInboxInBackground(_ account: UUID, showing: Bool = false) async {
        // Office hours: nothing comes in while the account is closed. A Focus can stop it too.
        guard OfficeHours.isOpen(account), FocusFilter.mayCheck(account) else { return }
        let lastUID = MailStore.forAccount(account).folderState(.inbox).highestUID
        do {
            try await MailClient.sync(.inbox, account: account)
        } catch {
            return   // offline: the connection status says so
        }
        let note = await processNewMail(in: .inbox, account: account, afterUID: lastUID)
        await refreshGmailCategories(account, afterUID: lastUID)
        announceNewMail(account: account, afterUID: lastUID)
        if let settings = Accounts.account(account) { await LocalMail.moveNewMail(in: .inbox, account: settings) }
        refreshUnreadCounts()
        guard showing, isAllInboxes, !isSearching else { return }
        showCached(.inbox)
        status = note.isEmpty ? folderSummary : "\(folderSummary)  ·  \(note)"
    }

    /// Makes sure every account is connected and watching its inbox (the account on screen
    /// watches its own folder, set elsewhere). The first time each launch, an account's special
    /// folders are looked up and its inbox synced.
    /// Accounts a Focus hides are included while it lets them be checked (quietly: they aren't in
    /// `accounts`, so nothing is announced or counted).
    func connectBackgroundAccounts() {
        for account in Accounts.all where (account.id != accountID || isAllInboxes) && !account.imapHost.isEmpty
            && FocusFilter.mayCheck(account.id) {
            MailSession.forAccount(account.id).watch(.inbox)
            guard !AllInboxes.started.contains(account.id) else { continue }
            AllInboxes.started.insert(account.id)
            let id = account.id
            Task {
                try? await MailClient.discoverSpecialFolders(for: id)
                await syncInboxInBackground(id, showing: isAllInboxes)
            }
        }
        AllInboxes.started.insert(accountID)   // start() looks its folders up
    }

    /// Unread messages in each account's inbox, from the caches. None for an account that office
    /// hours have closed, so the menus, location bar, and Dock don't call you back.
    func refreshUnreadCounts() {
        var counts: [UUID: Int] = [:]
        for account in accounts {
            // (With what's kept on this Mac only from the inbox: On This Mac.)
            let store = MailStore.forAccount(account.id)
            counts[account.id] = OfficeHours.isOpen(account.id)
                ? store.unreadCount(in: .inbox) + store.unreadCount(in: .localInbox) : 0
        }
        unreadCounts = counts
        MailNotifications.shared.setBadge(counts.values.reduce(0, +))
        WidgetFeed.update()
    }

    /// Search in All Inboxes covers every account, newest first.
    func searchAllAccounts(_ query: SearchQuery) -> [MessageSummary] {
        let found = accounts.flatMap { MailStore.forAccount($0.id).search(query) }
        return Array(found.sorted(by: Threading.newerFirst).prefix(500))
    }

    // MARK: - Labels and menus

    /// In All Inboxes, each row's account (dot and full address).
    func accountBadge(for message: MessageSummary) -> AccountBadge? {
        guard isAllInboxes, showAccountColumn, let account = accounts.first(where: { $0.id == message.account }) else { return nil }
        return AccountBadge(label: account.label, color: account.displayColor(in: accounts))
    }

    /// "you@gmail.com (3)": the account and its unread count, for menus.
    func menuLabel(for account: AccountSettings) -> String {
        let unread = unreadCounts[account.id] ?? 0
        return unread > 0 ? "\(account.label) (\(unread))" : account.label
    }

    var allInboxesMenuLabel: String {
        let unread = unreadCounts.values.reduce(0, +)
        return unread > 0 ? "\(AllInboxes.title) (\(unread))" : AllInboxes.title
    }

    /// The account on screen's ⌘ number (⌘1 for the first).
    var accountShortcutNumber: Int {
        (accounts.firstIndex { $0.id == accountID } ?? 0) + 1
    }

    /// The toolbar's account menu: All Inboxes, then each account, with unread counts.
    var accountMenu: some View {
        Menu {
            Button { showAllInboxes() } label: {
                if isAllInboxes {
                    Label(allInboxesMenuLabel, systemImage: "checkmark")
                } else {
                    Text(allInboxesMenuLabel)
                }
            }
            Divider()
            ForEach(accounts) { account in
                Button { switchAccount(to: account.id) } label: {
                    if !isAllInboxes && account.id == accountID {
                        Label(menuLabel(for: account), systemImage: "checkmark")
                    } else {
                        Text(menuLabel(for: account))
                    }
                }
            }
        } label: {
            Label(isAllInboxes ? AllInboxes.title : (currentAccount?.label ?? "Account"),
                  systemImage: isAllInboxes ? "tray.2.fill" : "person.crop.circle")
                .labelStyle(.titleAndIcon)
        }
        .help("See every inbox together (⌘0, i), or switch accounts (⌘1, ⌘2, …)")
        .disabled(isBusy)
    }
}

/// The mailbox on screen (a folder of an account, or All Inboxes), kept so the app opens there
/// next time.
nonisolated struct LastPlace: Codable, Equatable, Sendable {
    var allInboxes: Bool
    var account: UUID
    var folder: Folder

    static let key = "lastPlace"

    static var saved: LastPlace? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(LastPlace.self, from: $0) }
    }

    static func save(_ place: LastPlace) {
        if let data = try? JSONEncoder().encode(place) { UserDefaults.standard.set(data, forKey: key) }
    }
}

extension ContentView {
    var lastPlace: LastPlace {
        LastPlace(allInboxes: isAllInboxes, account: accountID, folder: currentFolder)
    }

    /// At launch: All Inboxes or the folder last open (in the account last open, which
    /// Accounts remembers). A folder that's gone, or All Inboxes with one account left, opens
    /// the inbox instead.
    func startWhereLeftOff() async {
        guard let place = LastPlace.saved else {
            await start()
            return
        }
        if place.allInboxes {
            isAllInboxes = FocusFilter.visible(Accounts.all).count > 1
            await start()
            return
        }
        guard place.account == Accounts.currentID,
              MailStore.forAccount(place.account).cachedFolders().contains(place.folder) else {
            await start()
            return
        }
        await start(in: place.folder)
    }
}
