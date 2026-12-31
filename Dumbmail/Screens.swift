import AppKit
import SwiftUI

/// Everything happens in the one window, a screen at a time, as in a terminal mail program:
/// the mailbox (the message list), a message (the reader, filling the window), a message
/// being written (Compose, filling the window), Settings, or the Address Book. Esc goes back:
/// from a message to the mailbox, from Settings or the Address Book to the message being
/// written, read, or the mailbox, and from Compose (after asking about the draft) to wherever
/// you were.
enum Screen: Equatable {
    case mailbox
    case message
    case compose
    case settings
    case addressBook
}

/// Settings and the Address Book: shown over the message being written, the message, or the
/// mailbox they were opened from.
enum UtilityScreen {
    case settings
    case addressBook
}

/// A message being written in the window, and the link between it and its ComposeView (which
/// asks about the draft before it closes).
final class ComposeScreen: Identifiable {
    let id = UUID()
    let draft: Draft
    let model = ComposeScreenModel()
    /// Where the typing was when Settings or the Address Book was opened over it, to go back to.
    weak var firstResponder: NSResponder?

    init(draft: Draft) { self.draft = draft }
}

/// What the menus, the Address Book, and sender details ask of the main window: a new message
/// to someone, a search for their mail, Settings, the Address Book (at one of your contacts).
/// The main window fills these in when it appears.
@MainActor
final class MainWindowLink {
    static let shared = MainWindowLink()
    var writeTo: ((String) -> Void)?
    var findMailFrom: ((String) -> Void)?
    var showSettings: (() -> Void)?
    var showAddressBook: ((UUID?) -> Void)?
}

extension ContentView {
    /// The screen showing: Settings or the Address Book over everything, then Compose, then the
    /// open message, else the mailbox.
    var screen: Screen {
        switch utility {
        case .settings: return .settings
        case .addressBook: return .addressBook
        case nil: break
        }
        if composing != nil { return .compose }
        if openedID != nil { return .message }
        return .mailbox
    }

    var isComposing: Bool { composing != nil }
    /// Settings or the Address Book open over a message being written, which waits behind it.
    var isComposingBehind: Bool { composing != nil && utility != nil }
    var isReading: Bool { composing == nil && utility == nil && openedID != nil }
    /// Compose, Settings, or the Address Book: screens with their own command bar and keys, so
    /// the mailbox's (and its menus) are off.
    var isAwayFromMail: Bool { composing != nil || utility != nil }

    /// q, ⌥⌘A, or the toolbar: the Address Book, as it was left (no one picked out).
    func showAddressBook() {
        AddressBookScreen.pendingSelection = nil
        showUtility(.addressBook)
    }

    /// ⌘, and ⌥⌘A (and Show in Address Book). Over Compose too: the message waits behind it,
    /// as it was, until Esc goes back to it.
    func showUtility(_ which: UtilityScreen) {
        if searchFieldFocused { leaveSearchField() }
        if let composing, utility == nil, let window = windowHolder.window {
            // The hidden draft keeps its views, so take the keyboard from them.
            composing.firstResponder = window.firstResponder
            window.makeFirstResponder(nil)
        }
        utility = which
    }

    /// Esc from Settings or the Address Book: back to the message being written (where the
    /// typing was), the message, or the mailbox.
    func closeUtility() {
        utility = nil
        guard let composing, let responder = composing.firstResponder else { return }
        composing.firstResponder = nil
        DispatchQueue.main.async { windowHolder.window?.makeFirstResponder(responder) }
    }

    /// The message screen: where the message is, then the message itself.
    var messageScreen: some View {
        VStack(spacing: 0) {
            // No account bar (the account is a tag under the sender); only a notice, when there is one.
            if notice != nil {
                LocationBar(place: locationPlace, showsPlace: false, notice: notice, noticeAccount: noticeAccountLabel,
                            onDismissNotice: { notice = nil })
                Brand.rule.frame(height: 1)
            }
            if openMessage == nil {
                // Still reading it from the cache, or downloading it.
                FolderLoadingNote(name: summary(openedID)?.subject ?? String(localized: "the message"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Brand.paper)
            } else {
                readerPane
            }
        }
    }

    /// The Compose screen. Its own bar has Send, Save Draft, and Close (Esc). Behind Settings or
    /// the Address Book it stays (hidden, its keys off), so the message is just as it was.
    @ViewBuilder
    var composeScreen: some View {
        if let composing {
            ComposeView(draft: composing.draft, onSend: queueSend, onSendLater: { scheduleSend($0, at: $1) },
                        screen: composing.model)
                .id(composing.id)
                // ⌘W closes the message as Close does (asking about the draft), not the window.
                .background {
                    Button("") { composing.model.closeRequests += 1 }
                        .keyboardShortcut("w", modifiers: .command)
                        .opacity(0)
                }
                .disabled(isComposingBehind)
                .opacity(isComposingBehind ? 0 : 1)
                .allowsHitTesting(!isComposingBehind)
        }
    }

    /// Esc from a message, or Message ▸ Back to Mailbox: the list again, the cursor on the
    /// message that was open.
    func closeMessage() {
        guard let openedID else { return }
        selectedID = openedID
        anchorID = openedID
        self.openedID = nil
        openMessage = nil
    }

    /// Opens Compose with a message. One is written at a time, as in Pine: while another is
    /// being written, this one isn't opened, except a message taken back with Undo Send
    /// (`waitIfBusy`), which opens once that one is sent or closed.
    func startComposing(_ draft: Draft, waitIfBusy: Bool = false) {
        if composing == nil {
            show(draft)
        } else if waitIfBusy {
            waitingDrafts.append(draft)
            status = String(localized: "Another message is waiting; it opens when you finish this one.")
        } else {
            status = String(localized: "Finish or close the message you're writing first.")
        }
    }

    private func show(_ draft: Draft) {
        utility = nil   // out of Settings or the Address Book, into the new message
        let screen = ComposeScreen(draft: draft)
        screen.model.closeScreen = { finishComposing() }
        screen.model.setTitle = { subject in
            let trimmed = subject.trimmingCharacters(in: .whitespaces)
            composeTitle = trimmed.isEmpty ? String(localized: "New Message") : trimmed
        }
        composeTitle = ""
        composing = screen
    }

    /// Compose closed (sent, saved, or discarded): the next waiting message, or back to the
    /// message or mailbox it was opened from.
    func finishComposing() {
        composing = nil
        composeTitle = ""
        if !waitingDrafts.isEmpty {
            show(waitingDrafts.removeFirst())
        }
        Task { await refresh() }
    }

    /// The open message's labels and bundle, under its subject (the list, which shows them,
    /// is off screen while reading).
    /// The open message's account as a tag under its sender, when there's more than one account.
    var openMessageAccount: LabelChip? {
        guard accounts.count > 1, let openedID, let account = account(of: openedID) else { return nil }
        return LabelChip(name: account.label, color: account.displayColor(in: accounts).swiftUIColor)
    }

    var openMessageTags: [LabelChip] {
        guard let ref = openedID, let message = knownMessage(ref) else { return [] }
        var tags: [LabelChip] = []
        // Its bundle, where bundles gather (an inbox).
        if bundleSettings.isOn, ref.folder.isInbox, let bundle = bundleOf(message) {
            let info = bundleInfo(bundle)
            tags.append(LabelChip(name: info.name, color: info.color.swiftUIColor))
        }
        let gmail = usesGmailLabels(ref.account)
        tags += MailLabels.chips(for: message.labels, gmail: gmail, in: mailLabels, hiding: gmail ? ref.folder.displayName : nil)
        tags += gmailCategoryChips(for: message)
        return tags
    }

    /// Lets the menus, the Address Book, and sender details reach this window.
    func registerMainWindowLink() {
        let link = MainWindowLink.shared
        link.findMailFrom = { address in
            utility = nil
            findMail(from: address)
        }
        link.showSettings = {
            showUtility(.settings)
            windowHolder.window?.makeKeyAndOrderFront(nil)
        }
        link.showAddressBook = { contact in
            AddressBookScreen.pendingSelection = contact
            showUtility(.addressBook)
            NotificationCenter.default.post(name: .showInAddressBook, object: nil)
            windowHolder.window?.makeKeyAndOrderFront(nil)
        }
        link.writeTo = { address in
            draft = Draft(accountID: isAllInboxes ? (selectedID?.account ?? accountID) : accountID, to: address)
            windowHolder.window?.makeKeyAndOrderFront(nil)
        }
    }
}
