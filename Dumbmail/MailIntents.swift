import AppIntents
import Foundation

// Shortcuts, Siri, and Spotlight's actions (App Intents).
//
// Reading (unread counts, finding messages) goes straight to the caches, so it works with the
// window closed. Doing (checking mail, opening a folder, writing, archiving, flagging) goes
// through the main window (`ShortcutBridge`), so it behaves exactly as it does there: undo,
// office hours, the list updating. Nothing here sends mail or deletes it.

// MARK: - The main window's side

/// What the main window lets shortcuts do. Set when the window appears, cleared when it goes.
@MainActor
final class ShortcutBridge {
    static let shared = ShortcutBridge()

    var checkMail: (() -> String)?
    var compose: ((Draft) -> Void)?
    var openFolder: ((UUID, Folder) -> Void)?
    var openAllInboxes: (() -> Bool)?
    var openSavedSearch: ((UUID) -> Void)?
    var perform: ((TriageKind, [MessageRef]) -> Void)?

    var isReady: Bool { checkMail != nil }

    func clear() {
        checkMail = nil
        compose = nil
        openFolder = nil
        openAllInboxes = nil
        openSavedSearch = nil
        perform = nil
    }
}

extension ContentView {
    /// Hooks shortcuts up to this window (when it appears).
    func setUpShortcuts() {
        let bridge = ShortcutBridge.shared
        bridge.checkMail = { checkMailForShortcut() }
        bridge.compose = { draft in
            if self.draft == nil { self.draft = draft }
        }
        bridge.openFolder = { account, folder in
            searchText = ""
            if account == accountID && !isAllInboxes {
                Task { await go(to: folder) }
            } else {
                switchAccount(to: account, folder: folder)
            }
        }
        bridge.openAllInboxes = {
            guard accounts.count > 1 else { return false }
            showAllInboxes()
            return true
        }
        bridge.openSavedSearch = { id in openSavedSearch(id: id) }
        bridge.perform = { kind, refs in perform(kind, refs) }
    }

    /// Check Mail from a shortcut: every account office hours let check now (a planned check
    /// is used, as with g); the rest are left alone and the reason given. Never asks.
    func checkMailForShortcut() -> String {
        var closed: [String] = []
        var checking = 0
        let shared = OfficeHours.sameForAll
        for account in accounts {
            let request = OfficeHours.checkRequest(for: account.id)
            if request == .go {
                checking += 1
                if !OfficeHours.isOpen(account.id) {
                    OfficeHours.startCheck(for: account.id)
                    officeHoursOpen.insert(account.id)
                }
            } else if let reason = OfficeHours.question(request, label: shared ? String(localized: "your accounts") : account.label),
                      !closed.contains(reason) {
                closed.append(reason)
            }
        }
        officeHoursNow = .now
        refreshUnreadCounts()
        if checking > 0 { Task { await refresh() } }
        let checked = checking == 0 ? String(localized: "Didn't check: outside office hours.")
            : checking == accounts.count ? String(localized: "Checking mail.") : String(localized: "Checking mail where office hours allow.")
        return ([checked] + closed).joined(separator: " ")
    }
}

/// Why a shortcut couldn't do something.
nonisolated enum ShortcutError: Error, CustomLocalizedStringResourceConvertible {
    case noWindow
    case noAccount
    case notFound(String)
    case composing

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noWindow: return "Open dumbmail's main window first (File ▸ New Window), then run this again."
        case .noAccount: return "That account isn't in dumbmail any more."
        case .notFound(let what): return "Couldn't find \(what) in dumbmail."
        case .composing: return "Finish or close the message you're writing first."
        }
    }
}

@MainActor
private func bridge() throws -> ShortcutBridge {
    let bridge = ShortcutBridge.shared
    guard bridge.isReady else { throw ShortcutError.noWindow }
    return bridge
}

// MARK: - Entities

/// An account, as Shortcuts shows it.
nonisolated struct AccountEntity: AppEntity, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mail Account"
    static let defaultQuery = AccountQuery()

    let id: UUID
    let label: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(label)") }

    init(_ account: AccountSettings) {
        id = account.id
        label = account.label
    }
}

nonisolated struct AccountQuery: EntityQuery, Sendable {
    func entities(for identifiers: [UUID]) async throws -> [AccountEntity] {
        Accounts.all.filter { identifiers.contains($0.id) }.map(AccountEntity.init)
    }

    func suggestedEntities() async throws -> [AccountEntity] {
        Accounts.all.map(AccountEntity.init)
    }
}

/// A folder in one account. Its id is "account/folder name in hex", as in Spotlight's.
nonisolated struct FolderEntity: AppEntity, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mail Folder"
    static let defaultQuery = FolderQuery()

    let id: String
    let title: String
    let accountLabel: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(accountLabel)")
    }

    init(_ folder: Folder, in account: AccountSettings) {
        id = "\(account.id.uuidString)/\(MailSpotlight.hex(folder.id))"
        title = account.title(for: folder)
        accountLabel = account.label
    }

    /// The account and folder it stands for.
    var place: (account: UUID, folder: Folder)? {
        let parts = id.split(separator: "/")
        guard parts.count == 2, let account = UUID(uuidString: String(parts[0])),
              let bytes = MailSpotlight.bytes(fromHex: parts[1]) else { return nil }
        let known = MailStore.forAccount(account).cachedFolders().first { $0.id == bytes }
        return (account, known ?? Folder(id: bytes, displayName: String(decoding: bytes, as: UTF8.self)))
    }
}

nonisolated struct FolderQuery: EntityStringQuery, Sendable {
    /// Every account's folders, as last fetched.
    private func all() -> [FolderEntity] {
        Accounts.all.flatMap { account in
            let folders = MailStore.forAccount(account.id).cachedFolders()
            return (folders.isEmpty ? [.inbox] : folders).map { FolderEntity($0, in: account) }
        }
    }

    func entities(for identifiers: [String]) async throws -> [FolderEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [FolderEntity] {
        all().filter { $0.title.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [FolderEntity] {
        all()
    }
}

/// A saved search (Mailbox ▸ Saved Searches).
nonisolated struct SavedSearchEntity: AppEntity, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Saved Search"
    static let defaultQuery = SavedSearchQuery()

    let id: UUID
    let name: String
    let query: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(query)")
    }

    init(_ search: SavedSearch) {
        id = search.id
        name = search.name
        query = search.trimmedQuery
    }
}

nonisolated struct SavedSearchQuery: EntityQuery, Sendable {
    private func all() -> [SavedSearchEntity] {
        SavedSearches.visible(SavedSearches.all, accounts: Accounts.all.map(\.id)).map(SavedSearchEntity.init)
    }

    func entities(for identifiers: [UUID]) async throws -> [SavedSearchEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [SavedSearchEntity] {
        all()
    }
}

/// A message, as found by Find Messages. Its id is the same as its Spotlight item's.
nonisolated struct MessageEntity: AppEntity, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mail Message"
    static let defaultQuery = MessageQuery()

    let id: String

    @Property(title: "Sender")
    var sender: String
    @Property(title: "Sender Address")
    var senderAddress: String
    @Property(title: "Subject")
    var subject: String
    @Property(title: "Date")
    var date: Date?
    @Property(title: "Unread")
    var isUnread: Bool
    @Property(title: "Flagged")
    var isFlagged: Bool
    @Property(title: "Folder")
    var folder: String
    @Property(title: "Account")
    var account: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(subject.isEmpty ? "(no subject)" : subject)",
                              subtitle: "\(sender.isEmpty ? senderAddress : sender)")
    }

    init(_ message: MessageSummary, account settings: AccountSettings) {
        id = MailSpotlight.identifier(for: message.id)
        sender = message.from
        senderAddress = message.senderAddress
        subject = message.subject
        date = message.date
        isUnread = !message.isSeen
        isFlagged = message.isFlagged
        folder = settings.title(for: message.folder)
        account = settings.label
    }

    var ref: MessageRef? { MailSpotlight.ref(from: id) }
}

nonisolated struct MessageQuery: EntityQuery, Sendable {
    func entities(for identifiers: [String]) async throws -> [MessageEntity] {
        identifiers.compactMap { identifier in
            guard let ref = MailSpotlight.ref(from: identifier), let account = Accounts.account(ref.account),
                  let message = MailStore.forAccount(ref.account).message(uid: ref.uid, in: ref.folder) else { return nil }
            return MessageEntity(message, account: account)
        }
    }
}

/// Messages matching a search in the caches of `account` (or every account), newest first.
nonisolated private func findMessages(_ text: String, account: AccountEntity?, limit: Int) throws -> [MessageEntity] {
    let accounts: [AccountSettings]
    if let account {
        guard let settings = Accounts.account(account.id) else { throw ShortcutError.noAccount }
        accounts = [settings]
    } else {
        accounts = Accounts.all
    }
    let query = SearchQuery.parse(text)
    let limit = max(1, min(limit, 500))
    let found = accounts.flatMap { settings in
        MailStore.forAccount(settings.id).search(query, limit: limit).map { (message: $0, account: settings) }
    }
    return found
        .sorted { ($0.message.date ?? .distantPast) > ($1.message.date ?? .distantPast) }
        .prefix(limit)
        .map { MessageEntity($0.message, account: $0.account) }
}

// MARK: - Getting things out

struct GetUnreadCountIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Unread Count"
    static let description = IntentDescription("How many unread messages are in your inboxes, for one account or all of them. Counts what's been downloaded to this Mac.")

    @Parameter(title: "Account", description: "Leave empty for every account")
    var account: AccountEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Get unread count for \(\.$account)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let accounts: [AccountSettings]
        if let account {
            guard let settings = Accounts.account(account.id) else { throw ShortcutError.noAccount }
            accounts = [settings]
        } else {
            accounts = Accounts.all
        }
        let count = accounts.reduce(0) { $0 + MailStore.forAccount($1.id).unreadCount(in: .inbox) }
        let place = account.map { " in \($0.label)" } ?? ""
        let dialog: IntentDialog = count == 0 ? "No unread mail\(place)." :
            count == 1 ? "1 unread message\(place)." : "\(count) unread messages\(place)."
        return .result(value: count, dialog: dialog)
    }
}

struct FindMessagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Messages"
    static let description = IntentDescription("Searches the mail downloaded to this Mac, using the same words as dumbmail's search box: from:, to:, subject:, is:unread, is:flagged, has:attachment, label:, in:, before:, after:, and \"phrases\".")

    @Parameter(title: "Search", inputOptions: String.IntentInputOptions(capitalizationType: .none, autocorrect: false))
    var query: String

    @Parameter(title: "Account", description: "Leave empty for every account")
    var account: AccountEntity?

    @Parameter(title: "Limit", default: 20, inclusiveRange: (1, 500))
    var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Find messages matching \(\.$query)") {
            \.$account
            \.$limit
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[MessageEntity]> {
        .result(value: try findMessages(query, account: account, limit: limit))
    }
}

struct GetFlaggedMessagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Flagged Messages"
    static let description = IntentDescription("Your flagged messages, newest first.")

    @Parameter(title: "Account", description: "Leave empty for every account")
    var account: AccountEntity?

    @Parameter(title: "Limit", default: 20, inclusiveRange: (1, 500))
    var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Get flagged messages") {
            \.$account
            \.$limit
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[MessageEntity]> {
        .result(value: try findMessages("is:flagged", account: account, limit: limit))
    }
}

// MARK: - Doing things

struct CheckMailIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Mail"
    static let description = IntentDescription("Gets new mail, like Get Mail (g). Office hours still decide: outside your mail hours it says so instead of checking.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = try bridge().checkMail?() ?? ""
        return .result(dialog: "\(result)")
    }
}

struct NewMessageIntent: AppIntent {
    static let title: LocalizedStringResource = "New Message"
    static let description = IntentDescription("Opens a new message in dumbmail, filled in, for you to finish and send. It never sends by itself.")
    static let openAppWhenRun = true

    @Parameter(title: "To", description: "Addresses, separated by commas")
    var to: String?

    @Parameter(title: "Subject")
    var subject: String?

    @Parameter(title: "Body", inputOptions: String.IntentInputOptions(multiline: true))
    var body: String?

    @Parameter(title: "From Account", description: "Leave empty for the account on screen")
    var account: AccountEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("New message to \(\.$to)") {
            \.$subject
            \.$body
            \.$account
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let bridge = try bridge()
        let accountID = account?.id ?? Accounts.currentID
        guard Accounts.account(accountID) != nil else { throw ShortcutError.noAccount }
        var draft = MessageComposer.newMessage(accountID: accountID)
        draft.to = to ?? ""
        draft.subject = subject ?? ""
        if let body, !body.isEmpty {
            // Where the writing goes: above the signature.
            let offset = min(draft.cursor ?? 0, draft.body.count)
            let at = draft.body.index(draft.body.startIndex, offsetBy: offset)
            draft.body.insert(contentsOf: body, at: at)
            draft.cursor = offset + body.count
        }
        bridge.compose?(draft)
        return .result()
    }
}

struct OpenFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Folder"
    static let description = IntentDescription("Shows a folder in dumbmail's main window.")
    static let openAppWhenRun = true

    @Parameter(title: "Folder")
    var folder: FolderEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$folder)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let bridge = try bridge()
        guard let place = folder.place, Accounts.account(place.account) != nil else { throw ShortcutError.noAccount }
        bridge.openFolder?(place.account, place.folder)
        return .result()
    }
}

struct OpenAllInboxesIntent: AppIntent {
    static let title: LocalizedStringResource = "Open All Inboxes"
    static let description = IntentDescription("Shows every account's inbox together.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let shown = try bridge().openAllInboxes?() ?? false
        return .result(dialog: shown ? "" : "There's only one account, so its inbox is All Inboxes.")
    }
}

struct OpenSavedSearchIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Saved Search"
    static let description = IntentDescription("Runs a saved search in dumbmail's main window.")
    static let openAppWhenRun = true

    @Parameter(title: "Saved Search")
    var search: SavedSearchEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$search)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try bridge().openSavedSearch?(search.id)
        return .result()
    }
}

/// Archive, mark as read, and flag: the messages a Find Messages step gave.
@MainActor
private func triage(_ kind: TriageKind, _ messages: [MessageEntity], verb: String) throws -> IntentDialog {
    let bridge = try bridge()
    let refs = messages.compactMap(\.ref)
    guard !refs.isEmpty else { throw ShortcutError.notFound(String(localized: "those messages")) }
    bridge.perform?(kind, refs)
    return refs.count == 1 ? "\(verb) 1 message." : "\(verb) \(refs.count) messages."
}

struct ArchiveMessagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Archive Messages"
    static let description = IntentDescription("Archives messages (from Find Messages or Get Flagged Messages). Edit ▸ Undo in dumbmail takes it back.")

    @Parameter(title: "Messages")
    var messages: [MessageEntity]

    static var parameterSummary: some ParameterSummary {
        Summary("Archive \(\.$messages)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: try triage(.archive, messages, verb: String(localized: "Archived")))
    }
}

struct MarkMessagesReadIntent: AppIntent {
    static let title: LocalizedStringResource = "Mark Messages as Read"
    static let description = IntentDescription("Marks messages as read or unread.")

    @Parameter(title: "Messages")
    var messages: [MessageEntity]

    @Parameter(title: "Read", default: true, displayName: Bool.IntentDisplayName(true: "read", false: "unread"))
    var isRead: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Mark \(\.$messages) as \(\.$isRead)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: try triage(.markRead(isRead), messages, verb: isRead ? String(localized: "Marked as read:") : String(localized: "Marked as unread:")))
    }
}

struct FlagMessagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Flag Messages"
    static let description = IntentDescription("Flags or unflags messages.")

    @Parameter(title: "Messages")
    var messages: [MessageEntity]

    @Parameter(title: "Flagged", default: true, displayName: Bool.IntentDisplayName(true: "flag", false: "unflag"))
    var isFlagged: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$isFlagged) \(\.$messages)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: try triage(.flag(isFlagged), messages, verb: isFlagged ? String(localized: "Flagged") : String(localized: "Unflagged")))
    }
}

// MARK: - Ready-made shortcuts

struct MailShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CheckMailIntent(),
                    phrases: ["Check mail in \(.applicationName)", "Get new mail in \(.applicationName)"],
                    shortTitle: "Check Mail", systemImageName: "envelope.arrow.triangle.branch")
        AppShortcut(intent: NewMessageIntent(),
                    phrases: ["New message in \(.applicationName)", "Write an email in \(.applicationName)"],
                    shortTitle: "New Message", systemImageName: "square.and.pencil")
        AppShortcut(intent: GetUnreadCountIntent(),
                    phrases: ["How much unread mail in \(.applicationName)", "Unread count in \(.applicationName)"],
                    shortTitle: "Unread Count", systemImageName: "envelope.badge")
    }
}
