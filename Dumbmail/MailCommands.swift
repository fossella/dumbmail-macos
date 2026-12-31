import SwiftUI
import Combine

/// The main window's commands, published so the menu bar can reach them.
struct MailCommands {
    /// An account as the menu shows it.
    struct AccountChoice: Identifiable {
        let id: UUID
        let label: String
    }

    /// A saved search as the menu shows it.
    struct SearchChoice: Identifiable {
        let id: UUID
        let label: String
    }

    var targetCount: Int = 0
    var canOpen: Bool = false
    var canReply: Bool = false
    var canForward: Bool = false
    var canRedirect: Bool = false
    /// The open message is from a mailing list that says how to unsubscribe.
    var canUnsubscribe: Bool = false
    var showsConversations: Bool = false
    /// "Junk", or "Not Junk" when everything targeted is in the junk folder.
    var junkLabel: String = ""
    /// Whether the Junk command marks as junk (false: Not Junk), for the menu's own wording.
    var junkMarks: Bool = true
    var accounts: [AccountChoice] = []
    /// The account on screen; nil while All Inboxes is.
    var currentAccountID: UUID? = nil
    var compose: () -> Void = {}
    var getMail: () -> Void = {}
    var goToFolder: () -> Void = {}
    var search: () -> Void = {}
    /// Mailbox ▸ Advanced Search… (AdvancedSearch.swift).
    var advancedSearch: () -> Void = {}
    /// The folder on screen has older mail on the server that isn't here yet.
    var canLoadOlder: Bool = false
    var loadOlder: () -> Void = {}
    /// Mailbox ▸ Scheduled and Snoozed.
    var showLater: (() -> Void)? = nil
    /// Mailbox ▸ Clean Up Old Mail… (CleanerView.swift).
    var showCleaner: (() -> Void)? = nil
    /// Saved searches (SavedSearch.swift), the one on screen, and saving or editing one.
    var savedSearches: [SearchChoice] = []
    var currentSavedSearchID: UUID? = nil
    var openSavedSearch: (UUID) -> Void = { _ in }
    var canSaveSearch: Bool = false
    var saveSearch: () -> Void = {}
    var canEditSavedSearch: Bool = false
    var editSavedSearch: () -> Void = {}
    var switchAccount: (UUID) -> Void = { _ in }
    var isAllInboxes: Bool = false
    var allInboxes: () -> Void = {}
    var open: () -> Void = {}
    /// Message ▸ Back to Mailbox (Esc): a message is filling the window.
    var canCloseMessage: Bool = false
    var closeMessage: () -> Void = {}
    var reply: () -> Void = {}
    /// Reply to List (⌥⌘R): the open message's list takes posts (List-Post).
    var canReplyToList: Bool = false
    var replyToList: () -> Void = {}
    var forward: () -> Void = {}
    var redirect: () -> Void = {}
    var unsubscribe: () -> Void = {}
    /// The open message has both versions (h); the menu item reads "Show HTML" or "Show Plain Text".
    var canToggleHTML: Bool = false
    var htmlLabel: String = ""
    var toggleHTML: () -> Void = {}
    /// The open message has remote images not loaded yet (m).
    var canLoadImages: Bool = false
    var loadImages: () -> Void = {}
    var junk: () -> Void = {}
    var archive: () -> Void = {}
    var delete: () -> Void = {}
    var move: () -> Void = {}
    /// Snooze… (z): the targets include something that can be snoozed.
    var canSnooze: Bool = false
    var snooze: () -> Void = {}
    /// Label… (t).
    var label: () -> Void = {}
    /// Bundle… (v).
    var bundle: () -> Void = {}
    var toggleRead: () -> Void = {}
    var toggleFlag: () -> Void = {}
    var next: () -> Void = {}
    var previous: () -> Void = {}
    var selectAll: () -> Void = {}
    var toggleConversations: () -> Void = {}
    var canExpandConversation: Bool = false
    var canCollapseConversation: Bool = false
    var expandConversation: () -> Void = {}
    var collapseConversation: () -> Void = {}
    var collapseAllConversations: () -> Void = {}
    /// Export (MailExport.swift): the folder on screen, or the selected messages.
    var canExportFolder: Bool = false
    var exportFolder: () -> Void = {}
    var canExportMessages: Bool = false
    var exportMessages: () -> Void = {}
    /// Message ▸ Add to Address Book…: the open message's people (AddressBookScreen.swift).
    var canAddToAddressBook: Bool = false
    var addToAddressBook: () -> Void = {}
    /// Message ▸ Make Nickname…: the same people (MakeNickname.swift).
    var canMakeNickname: Bool = false
    var makeNickname: () -> Void = {}
}

extension FocusedValues {
    /// Set by the main window while it's in front and nothing (a sheet or alert) is covering it.
    @Entry var mailCommands: MailCommands?
    /// Set by Compose while it's on screen (not for a redirect, which has no text to format).
    @Entry var composeCommands: ComposeCommands?
}

/// What the menus can do in Compose: the same as its toolbar's buttons.
struct ComposeCommands {
    /// One of the formatting bar's buttons (RichFormatBar).
    enum Format {
        case bold, italic, underline, link, bulletedList, numberedList, quote, clear
    }

    var isRich: Bool
    /// Rich text on, or (after asking, since formatting is lost) off.
    var toggleRich: () -> Void
    var format: (Format) -> Void
    var attach: () -> Void
    /// Signing and encrypting, when From has a certificate or PGP key; both methods offered
    /// when it has both.
    var canSecure: Bool
    var sign: Bool
    var encrypt: Bool
    var toggleSign: () -> Void
    var toggleEncrypt: () -> Void
    var methods: [SecureMethod]
    var method: SecureMethod
    var setMethod: (SecureMethod) -> Void
    /// Canned responses (Labs): nil while the experiment is off.
    var canned: [CannedResponse]?
    var insertCanned: (CannedResponse) -> Void
    var saveCanned: () -> Void
}

/// The Mailbox and Message menus, with Apple Mail's shortcuts where Mail has one. These sit
/// alongside the single-key commands in the window; both run the same actions.
struct MailMenus: Commands {
    @FocusedValue(\.mailCommands) private var commands
    @FocusedValue(\.composeCommands) private var composeCommands

    /// A title with the single key that does the same in the window ("Archive  a"), so every
    /// key can be learned from the menus. (Not a menu shortcut: a single key there would also
    /// fire while typing in a text box.)
    private func keyed(_ title: String, _ key: String) -> String { title + "  " + key }
    @Environment(\.openWindow) private var openWindow
    /// Compose asks before sending a message with misspelled words (off unless turned on here).
    @AppStorage(ComposeText.checkBeforeSendingKey) private var checkSpellingBeforeSending = false
    /// Compose shows a strip under the text when the wording reads as sharp or heated (on
    /// unless turned off here; whether Send asks is Settings ▸ Tone Check ▸ Warn before sending).
    @AppStorage(ToneCheck.settingKey) private var checkTone = true
    /// The reader's text (every window) and the command bar, for the View menu.
    @AppStorage(ReaderText.sizeKey) private var readerTextSize = ReaderText.standardSize
    @AppStorage(ListText.sizeKey) private var listTextSize = Double(ListText.standardSize)
    @AppStorage(ReaderText.monospacedKey) private var plainTextMonospaced = true
    @AppStorage(ReaderText.allHeadersKey) private var showsAllHeaders = false
    @AppStorage("showCommandBar") private var showCommandBar = true

    private var count: Int { commands?.targetCount ?? 0 }
    private var many: Bool { count > 1 }
    private var accounts: [MailCommands.AccountChoice] { commands?.accounts ?? [] }
    private var savedSearches: [MailCommands.SearchChoice] { commands?.savedSearches ?? [] }

    var body: some Commands {
        // Edit ▸ Find, Spelling and Grammar, Substitutions, Transformations, Speech: the standard
        // text menus, which Compose's text view answers.
        TextEditingCommands()
        CommandGroup(after: .textEditing) {
            Toggle("Check Spelling Before Sending", isOn: $checkSpellingBeforeSending)
            Toggle("Check Tone While Writing", isOn: $checkTone)
            // Labs: canned responses, as in Compose's Canned menu.
            if let compose = composeCommands, let canned = compose.canned {
                Divider()
                Menu("Canned Responses") {
                    ForEach(canned) { response in
                        Button(response.name) { compose.insertCanned(response) }
                    }
                    if !canned.isEmpty { Divider() }
                    Button("Save as Canned Response\u{2026}") { compose.saveCanned() }
                }
            }
        }

        // View: the message's text size and font, and the command bar.
        CommandGroup(after: .toolbar) {
            Divider()
            Button("Bigger Text") { readerTextSize = ReaderText.bigger(than: readerTextSize) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(readerTextSize >= ReaderText.sizes.last ?? 0)
            Button("Smaller Text") { readerTextSize = ReaderText.smaller(than: readerTextSize) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(readerTextSize <= ReaderText.sizes.first ?? 0)
            // (⌘0 is All Inboxes, so no shortcut here.)
            Button("Actual Size") { readerTextSize = ReaderText.standardSize }
                .disabled(readerTextSize == ReaderText.standardSize)
            Toggle("Plain Text in Monospaced Font", isOn: $plainTextMonospaced)
            Toggle("Show All Headers", isOn: $showsAllHeaders)
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Divider()
            // The message list's own size (ListText), apart from the message's.
            Button("Bigger List Text") { listTextSize = ListText.bigger(than: listTextSize) }
                .keyboardShortcut("+", modifiers: [.command, .option])
                .disabled(CGFloat(listTextSize) >= ListText.sizes.last ?? 0)
            Button("Smaller List Text") { listTextSize = ListText.smaller(than: listTextSize) }
                .keyboardShortcut("-", modifiers: [.command, .option])
                .disabled(CGFloat(listTextSize) <= ListText.sizes.first ?? 0)
            Button("Actual List Size") { listTextSize = Double(ListText.standardSize) }
                .disabled(CGFloat(listTextSize) == ListText.standardSize)
            Divider()
            Toggle("Show Command Bar", isOn: $showCommandBar)
                .keyboardShortcut("/", modifiers: .command)
        }

        // Settings… (⌘,) is a screen of the main window, not a window of its own.
        CommandGroup(replacing: .appSettings) {
            Button(keyed(String(localized: "Settings\u{2026}"), "w")) { MainWindowLink.shared.showSettings?() }
                .keyboardShortcut(",")
        }

        // ⌘N makes a new message rather than a new window.
        CommandGroup(replacing: .newItem) {
            Button(keyed("New Message", "c")) { commands?.compose() }
                .keyboardShortcut("n")
                .disabled(commands == nil)
        }

        // File ▸ Attach Files… (⇧⌘A), as in Apple Mail.
        CommandGroup(after: .saveItem) {
            Button("Attach Files\u{2026}") { composeCommands?.attach() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(composeCommands == nil)
        }

        // File ▸ Back Up Everything… (Backup.swift).
        CommandGroup(after: .importExport) {
            Button("Back Up Everything\u{2026}") { openWindow(id: BackupWindow.id) }
            Button("Restore from Backup\u{2026}") { openWindow(id: RestoreWindow.id) }
        }

        // Window ▸ Address Book, as in Apple Mail.
        CommandGroup(before: .windowList) {
            Button(keyed(String(localized: "Address Book"), "q")) { MainWindowLink.shared.showAddressBook?(nil) }
                .keyboardShortcut("a", modifiers: [.command, .option])
            // What "checking for new mail…" is actually doing (ConnectionsWindow.swift).
            Button("Connections") { openWindow(id: ConnectionsWindow.id) }
            Divider()
        }

        // Format: Compose's rich text, as in Apple Mail and TextEdit (⇧⌘T).
        CommandMenu("Format") {
            Button(composeCommands?.isRich == true ? String(localized: "Make Plain Text") : String(localized: "Make Rich Text")) {
                composeCommands?.toggleRich()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(composeCommands == nil)
            Divider()
            // The formatting bar's buttons, while the text is rich (RichText.swift).
            Group {
                Button("Bold") { composeCommands?.format(.bold) }
                    .keyboardShortcut("b")
                Button("Italic") { composeCommands?.format(.italic) }
                    .keyboardShortcut("i")
                Button("Underline") { composeCommands?.format(.underline) }
                    .keyboardShortcut("u")
                Divider()
                Button("Link\u{2026}") { composeCommands?.format(.link) }
                    .keyboardShortcut("k")
                Divider()
                Button("Bulleted List") { composeCommands?.format(.bulletedList) }
                Button("Numbered List") { composeCommands?.format(.numberedList) }
                Button("Quoted Block") { composeCommands?.format(.quote) }
                    .keyboardShortcut("'", modifiers: .command)
                Divider()
                Button("Clear Formatting") { composeCommands?.format(.clear) }
            }
            .disabled(composeCommands?.isRich != true)
        }

        CommandMenu("Mailbox") {
            // Disabled when there's nothing to act on, e.g. while a sheet is open.
            Group {
                Group {
                    Button(keyed(String(localized: "Get New Mail"), "g")) { commands?.getMail() }
                        .keyboardShortcut("n", modifiers: [.command, .shift])
                    Button(keyed(String(localized: "Load Older Messages"), "o")) { commands?.loadOlder() }
                        .disabled(!(commands?.canLoadOlder ?? false))
                    Button(keyed(String(localized: "Go to Folder…"), "l")) { commands?.goToFolder() }
                        .keyboardShortcut("o", modifiers: [.command, .control])
                    Button(keyed(String(localized: "Search…"), "/")) { commands?.search() }
                        .keyboardShortcut("f", modifiers: [.command, .option])
                    Button("Advanced Search…") { commands?.advancedSearch() }
                        .keyboardShortcut("f", modifiers: [.command, .option, .shift])
                    Button("Save Search…") { commands?.saveSearch() }
                        .keyboardShortcut("s", modifiers: [.command, .option])
                        .disabled(!(commands?.canSaveSearch ?? false) || (commands?.canEditSavedSearch ?? false))
                    Button("Edit Saved Search…") { commands?.editSavedSearch() }
                        .disabled(!(commands?.canEditSavedSearch ?? false))
                    Button("Scheduled and Snoozed…") { commands?.showLater?() }
                        .disabled(commands?.showLater == nil)
                    Button("Clean Up Old Mail…") { commands?.showCleaner?() }
                        .disabled(commands?.showCleaner == nil)
                    Button("Export Folder…") { commands?.exportFolder() }
                        .disabled(!(commands?.canExportFolder ?? false))
                }
                Divider()
                Button(keyed(String(localized: "Next Message"), "n")) { commands?.next() }
                    .keyboardShortcut("]")
                Button(keyed(String(localized: "Previous Message"), "p")) { commands?.previous() }
                    .keyboardShortcut("[")
                Button("Select All Messages") { commands?.selectAll() }
                Divider()
                Group {
                    Toggle("Show Conversations", isOn: Binding(
                        get: { commands?.showsConversations ?? true },
                        set: { _ in commands?.toggleConversations() }
                    ))
                    Button(keyed(String(localized: "Expand Conversation"), "\u{2192}")) { commands?.expandConversation() }
                        .disabled(!(commands?.canExpandConversation ?? false))
                    Button(keyed(String(localized: "Collapse Conversation"), "\u{2190}")) { commands?.collapseConversation() }
                        .disabled(!(commands?.canCollapseConversation ?? false))
                    Button(keyed(String(localized: "Collapse All Conversations"), "\\")) { commands?.collapseAllConversations() }
                        .disabled(!(commands?.showsConversations ?? false))
                }
            }
            .disabled(commands == nil)

            // Saved searches, checked for the one on screen: ⌥⌘1 for the first, and so on.
            if !savedSearches.isEmpty {
                Divider()
                ForEach(Array(savedSearches.enumerated()), id: \.element.id) { index, search in
                    savedSearchItem(search, number: index + 1)
                }
                .disabled(commands == nil)
            }

            // All Inboxes (⌘0), then one item per account, checked for the one on screen:
            // ⌘1 for the first, and so on.
            if accounts.count > 1 {
                Divider()
                Group {
                    Toggle(keyed(String(localized: "All Inboxes"), "i"), isOn: Binding(
                        get: { commands?.isAllInboxes ?? false },
                        set: { isOn in if isOn { commands?.allInboxes() } }
                    ))
                    .keyboardShortcut("0", modifiers: .command)
                    ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                        accountItem(account, number: index + 1)
                    }
                }
            }
        }

        CommandMenu("Message") {
            Button(keyed("Open", "\u{23CE}")) { commands?.open() }
                .keyboardShortcut("o")
                .disabled(!(commands?.canOpen ?? false))
            Button(keyed(String(localized: "Back to Mailbox"), "Esc")) { commands?.closeMessage() }
                .disabled(!(commands?.canCloseMessage ?? false))
            Button(keyed("Reply", "r")) { commands?.reply() }
                .keyboardShortcut("r")
                .disabled(!(commands?.canReply ?? false))
            Button("Reply to List") { commands?.replyToList() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(!(commands?.canReplyToList ?? false))
            Button(keyed("Forward", "f")) { commands?.forward() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(!(commands?.canForward ?? false))
            Button(keyed("Redirect", "b")) { commands?.redirect() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!(commands?.canRedirect ?? false))
            Button(keyed("Unsubscribe…", "k")) { commands?.unsubscribe() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(!(commands?.canUnsubscribe ?? false))
            Button(keyed(commands?.htmlLabel ?? "Show HTML", "h")) { commands?.toggleHTML() }
                .disabled(!(commands?.canToggleHTML ?? false))
            Button(keyed("Load Images", "m")) { commands?.loadImages() }
                .disabled(!(commands?.canLoadImages ?? false))
            Button("Add to Address Book…") { commands?.addToAddressBook() }
                .disabled(!(commands?.canAddToAddressBook ?? false))
            Button("Make Group…") { commands?.makeNickname() }
                .disabled(!(commands?.canMakeNickname ?? false))
            Divider()
            Group {
                Button(keyed(many ? String(localized: "Archive \(count) Messages") : String(localized: "Archive"), "a")) { commands?.archive() }
                    .keyboardShortcut("a", modifiers: [.command, .control])
                Button(keyed(many ? String(localized: "Delete \(count) Messages") : String(localized: "Delete"), "d")) { commands?.delete() }
                    .keyboardShortcut(.delete, modifiers: .command)
                Button(keyed(many ? String(localized: "Move \(count) Messages to Folder…") : String(localized: "Move to Folder…"), "s")) { commands?.move() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Button(keyed(commands?.junkMarks == false ? String(localized: "Mark as Not Junk") : String(localized: "Mark as Junk"), "j")) { commands?.junk() }
                    .keyboardShortcut("j", modifiers: [.command, .shift])
                Button(keyed(many ? String(localized: "Snooze \(count) Messages…") : String(localized: "Snooze…"), "z")) { commands?.snooze() }
                    .disabled(!(commands?.canSnooze ?? false))
                Button(keyed(many ? String(localized: "Label \(count) Messages…") : String(localized: "Label…"), "t")) { commands?.label() }
                Button(keyed(String(localized: "Bundle…"), "v")) { commands?.bundle() }
                Button(many ? String(localized: "Export \(count) Messages…") : String(localized: "Export…")) { commands?.exportMessages() }
                    .disabled(!(commands?.canExportMessages ?? false))
                Divider()
                Button(keyed(String(localized: "Mark as Read/Unread"), "u")) { commands?.toggleRead() }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                Button(keyed("Flag/Unflag", "*")) { commands?.toggleFlag() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
            }
            .disabled(count == 0)
            // Compose's Sign and Encrypt (and which method, when both are set up).
            Divider()
            Group {
                Toggle("Sign", isOn: Binding(get: { composeCommands?.sign ?? false },
                                             set: { _ in composeCommands?.toggleSign() }))
                Toggle("Encrypt", isOn: Binding(get: { composeCommands?.encrypt ?? false },
                                                set: { _ in composeCommands?.toggleEncrypt() }))
                if let compose = composeCommands, compose.methods.count > 1 {
                    Picker("Sign and Encrypt With", selection: Binding(get: { compose.method },
                                                                       set: { compose.setMethod($0) })) {
                        ForEach(compose.methods, id: \.self) { method in
                            Text(method.label).tag(method)
                        }
                    }
                }
            }
            .disabled(composeCommands?.canSecure != true)
        }
    }

    /// A checkable menu item for one saved search, with ⌥⌘1 to ⌥⌘9 for the first nine.
    @ViewBuilder
    private func savedSearchItem(_ search: MailCommands.SearchChoice, number: Int) -> some View {
        let toggle = Toggle(search.label, isOn: Binding(
            get: { commands?.currentSavedSearchID == search.id },
            set: { isOn in if isOn { commands?.openSavedSearch(search.id) } }
        ))
        if number <= 9 {
            toggle.keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: [.command, .option])
        } else {
            toggle
        }
    }

    /// A checkable menu item for one account, with ⌘1 to ⌘9 for the first nine.
    @ViewBuilder
    private func accountItem(_ account: MailCommands.AccountChoice, number: Int) -> some View {
        let toggle = Toggle(account.label, isOn: Binding(
            get: { commands?.currentAccountID == account.id },
            set: { isOn in if isOn { commands?.switchAccount(account.id) } }
        ))
        if number <= 9 {
            toggle.keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
        } else {
            toggle
        }
    }
}
