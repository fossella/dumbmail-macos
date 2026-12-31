import SwiftUI
import Combine
import UniformTypeIdentifiers

/// Compose, filling the main window: header fields on top, attached files, a plain-text body
/// below. For a redirect, just the recipients: the message itself goes as it is.
struct ComposeView: View {
    @State var draft: Draft
    /// Takes the finished message. The main window sends it (after the Undo Send delay).
    let onSend: (Draft) -> Void
    /// Takes the finished message and when to send it (Send Later). Nil where Send Later isn't
    /// offered.
    let onSendLater: ((Draft, Date) -> Void)?
    @State private var accounts = Accounts.all
    /// Every account's identities, as the From menu lists them.
    @State private var fromChoices: [FromChoice] = ComposeView.makeFromChoices(in: Accounts.all)
    @State private var status = ""
    /// A check that stopped Send, waiting for "Send Anyway" or "Don't Send".
    @State private var warning: SendWarning?
    /// Checks already answered with "Send Anyway" for this send.
    @State private var skippedWarnings: Set<SendWarning> = []
    @State private var isDropTargeted = false
    /// The message as it was when the window opened, to tell whether anything has changed.
    @State private var openingKey = ""
    /// The message as it was last saved to Drafts (nil if not saved from this window).
    @State private var savedKey: String?
    /// The pending autosave, restarted with each change.
    @State private var autosave: Task<Void, Never>?
    @State private var isSaving = false
    /// Closing with unsaved changes: waiting on Save, Don't Save, or Cancel.
    @State private var isConfirmingClose = false
    /// Send Later: choosing a time, and the time chosen (while the send checks run).
    @State private var isPickingLater = false
    @State private var laterDate: Date?
    /// Whether to ask before sending a forward of a message that wasn't read to the end
    /// (turned off with "Send and Never Ask Me This Again"; back on in Settings).
    @AppStorage("warnWhenForwardingUnread") private var warnWhenForwardingUnread = true
    /// Edit ▸ Check Spelling Before Sending: list misspelled words at Send (off by default).
    @AppStorage(ComposeText.checkBeforeSendingKey) private var checkSpellingBeforeSending = false
    /// Edit ▸ Check Tone While Writing: the strip under the text while it reads as sharp or
    /// heated (on by default; ToneCheck.swift).
    @AppStorage(ToneCheck.settingKey) private var checkTone = true
    /// Settings ▸ Tone Check ▸ Warn before sending: the level at which Send asks (0: never, the default).
    @AppStorage(ToneCheck.warnKey) private var toneWarnLevel = 0
    @Environment(\.colorSchemeContrast) private var contrast
    /// Labs (Labs.swift).
    @AppStorage(LabsExperiment.sendAndArchive.key) private var sendAndArchive = false
    @AppStorage(LabsExperiment.cannedResponses.key) private var cannedResponsesOn = false
    @State private var inserter = ComposeTextInserter()
    /// Rich text (RichText.swift): the formatting commands, and the question before dropping it.
    @State private var richController = RichTextController()
    @State private var isConfirmingPlain = false
    /// Format ▸ Link… asks the formatting bar for its Link question.
    @State private var linkRequests = 0
    /// The toolbar shows icons only when the window is narrow.
    @State private var isNarrow = false
    /// The command bar's width, and how wide its rows are with their names (bottomBar).
    @State private var commandBarWidth: CGFloat = 0
    @State private var commandNamesWidth: CGFloat = 0
    /// View ▸ Show Command Bar, as in the mailbox.
    @AppStorage("showCommandBar") private var showCommandBar = true
    /// Signing and encrypting (S/MIME, SMIME.swift; PGP, PGPSend.swift): what From can sign
    /// with here, and the recipients there's nothing to encrypt to with the chosen method.
    @State private var canSMIME = false
    @State private var canPGP = false
    @State private var unencryptable: [String] = []
    /// PGP: recipients whose key was picked up automatically and never verified (the strip under the text says so).
    @State private var unverified: [String] = []
    /// PGP: a Web Key Directory lookup going on, and the addresses asked about in this window.
    @State private var isLookingUpKeys = false
    @State private var lookedUp: Set<String> = []
    @State private var canned = CannedResponses.all
    @State private var isNamingCanned = false
    @State private var cannedName = ""
    @State private var cannedText = ""
    /// Who to suggest in To and Cc (loaded when the window opens).
    @State private var addressBook = AddressBook.empty
    /// True while To's or Cc's suggestion list is showing, so Esc closes the list, not the window.
    @State private var toSuggesting = false
    @State private var ccSuggesting = false
    /// ⇧Tab in the body moves here (and on up through the fields, as usual).
    @FocusState private var subjectFocused: Bool
    /// Where the keyboard starts: in the body when there's someone to write to already (a
    /// reply, a draft reopened), otherwise in To (a new message, a forward, a redirect).
    private let startsInBody: Bool
    /// Whether the body takes the keyboard when it appears: at first as above, then always once
    /// you switch between plain and rich text (which puts a new body in place).
    @State private var bodyTakesFocus: Bool
    @Environment(\.dismiss) private var dismiss

    /// One entry in the From menu: an account and one of its identities.
    struct FromChoice: Identifiable, Hashable {
        let account: UUID
        let identity: Identity
        let label: String
        var id: String { ComposeView.fromKey(account: account, identity: identity.id) }
    }

    static func fromKey(account: UUID, identity: UUID) -> String {
        account.uuidString + "/" + identity.uuidString
    }

    /// Each account's identities in Settings order, the account's own first. With several
    /// accounts, an extra identity says which account sends it.
    static func makeFromChoices(in accounts: [AccountSettings]) -> [FromChoice] {
        accounts.flatMap { account in
            Identities.all(for: account).map { identity -> FromChoice in
                let via = accounts.count > 1 && identity.id != account.id
                    && identity.address.lowercased() != account.address.lowercased()
                return FromChoice(account: account.id, identity: identity,
                           label: via ? String(localized: "\(identity.fromLine)  (via \(account.label))") : identity.fromLine)
            }
        }
    }

    /// Things worth a second look before a message goes out.
    enum SendWarning: Hashable {
        case forwardingUnread
        case tooBig(Int)
        case forgottenAttachment
        case misspelled([String])
        case tone(ToneCheck.Result)

        var title: String {
            switch self {
            case .forwardingUnread: return String(localized: "Forward a message you haven't read?")
            case .tooBig(let size): return String(localized: "Send a \(formattedSize(size)) message?")
            case .forgottenAttachment: return String(localized: "Send without an attachment?")
            case .misspelled(let words):
                return words.count == 1 ? String(localized: "Send with a misspelled word?") : String(localized: "Send with \(words.count) misspelled words?")
            case .tone(let tone):
                return tone.level == .heated ? String(localized: "Send a heated message?")
                                             : String(localized: "Send a message that may read as sharp?")
            }
        }

        var explanation: String {
            switch self {
            case .forwardingUnread:
                return String(localized: "You haven't opened this message or scrolled to the end of it, so it may say more than you mean to pass on.")
            case .tooBig:
                return String(localized: "Many mail servers, including Gmail and Outlook, turn away messages over about 25 MB. A link to a shared file may work better.")
            case .forgottenAttachment:
                return String(localized: "The message mentions an attachment, but nothing is attached.")
            case .misspelled(let words):
                return String(localized: "\(ComposeText.listed(words)). Quoted text isn't checked. (Turn this check off in Edit ▸ Check Spelling Before Sending.)")
            case .tone(let tone):
                return String(localized: "It has \(ToneCheck.listed(tone.findings)). Written words often land harder than they sound; it may be worth a second read. (Change when this asks, or see what it looks for, in Settings ▸ Tone Check.)")
            }
        }

        /// Whether two warnings are the same check (sizes and words may differ).
        var kind: Int {
            switch self {
            case .tooBig: return 0
            case .forgottenAttachment: return 1
            case .forwardingUnread: return 2
            case .misspelled: return 3
            case .tone: return 4
            }
        }
    }

    /// Above this (as sent, after encoding), ask before sending.
    static let sizeWarningLimit = 25_000_000

    /// How long after the last change the draft saves itself.
    static let autosaveDelay = Duration.seconds(5)

    /// Spelled out (rather than left to Swift) so the main window can always call
    /// `ComposeView(draft:onSend:)`, whatever private state is added here later.
    /// Its screen in the main window (Screens.swift), when it's there rather than in a sheet.
    let screen: ComposeScreenModel?

    init(draft: Draft, onSend: @escaping (Draft) -> Void, onSendLater: ((Draft, Date) -> Void)? = nil,
         screen: ComposeScreenModel? = nil) {
        _draft = State(initialValue: draft)
        startsInBody = !draft.isRedirect && !draft.to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        _bodyTakesFocus = State(initialValue: startsInBody)
        self.onSend = onSend
        self.onSendLater = onSendLater
        self.screen = screen
    }

    /// Closes Compose (back to the mailbox or message, or the sheet closes), the question about
    /// the draft already answered.
    func finish() {
        if let screen { screen.closeScreen() } else { dismiss() }
    }

    // The body is split (layout, then dialogs and reactions) so Swift can type-check it quickly.
    var body: some View {
        withDialogs(layout)
    }

    var layout: some View {
        VStack(alignment: .leading, spacing: 0) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("From:").gridColumnAlignment(.trailing)
                    fromField
                }
                GridRow(alignment: .firstTextBaseline) {
                    Text("To:")
                    AddressField(text: $draft.to, fromAccount: draft.accountID, book: addressBook,
                                 isSuggesting: $toSuggesting, startsFocused: !startsInBody)
                }
                GridRow(alignment: .firstTextBaseline) {
                    Text("Cc:")
                    AddressField(text: $draft.cc, fromAccount: draft.accountID, book: addressBook,
                                 isSuggesting: $ccSuggesting)
                }
                GridRow {
                    Text("Subject:")
                    if draft.isRedirect {
                        Text(draft.subject)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        TextField("", text: $draft.subject)
                            .focused($subjectFocused)
                    }
                }
                if !draft.attachments.isEmpty {
                    GridRow(alignment: .top) {
                        Text("Attached:")
                        attachmentList
                    }
                }
            }
            .textFieldStyle(.plain)
            .padding(12)
            // Where you type is the page (Brand.paper); the bars are bar-coloured.
            .background(Brand.paper)

            Divider()

            if let redirect = draft.redirect {
                redirectNote(redirect)
            } else {
                composeToolbar
                Divider()
                Group {
                    if draft.rich != nil {
                        // Rich text (RichText.swift).
                        RichComposeTextView(draft: $draft, controller: richController, inserter: inserter,
                                            onBacktab: { focusSubject() }, takesFocus: bodyTakesFocus)
                    } else {
                        // Spelling and grammar checked as you type, quoted text left alone (ComposeText.swift).
                        ComposeTextView(text: $draft.body, startAt: draft.cursor, inserter: inserter,
                                        onBacktab: { focusSubject() }, takesFocus: bodyTakesFocus)
                    }
                }
                .background(Brand.paper)
                unverifiedStrip
                toneStrip
            }

            Divider()

            bottomBar
        }
        .font(Brand.mono(.body))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The toolbar's buttons in the menus: Format, File ▸ Attach Files…, Edit ▸ Canned
        // Responses, Message ▸ Sign and Encrypt.
        .focusedSceneValue(\.composeCommands, menuCommands)
        // ⌘W asks, as Close does.
        .onReceive(screen?.$closeRequests.dropFirst().eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { _ in close() }
        .onChange(of: draft.subject) { _, subject in screen?.setTitle(subject) }
        .onChange(of: toneLevelShown) { old, new in announceTone(from: old, to: new) }
        .onAppear { screen?.setTitle(draft.subject) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            isNarrow = width < 820
        }
    }

    /// Above the text: Rich Text and its formatting on the left; Canned, Sign, Encrypt, and
    /// Attach on the right. Icons only when the window is narrow (each button's tooltip says what it is).
    var composeToolbar: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { draft.rich != nil }, set: { setRich($0) })) {
                Label("Rich Text", systemImage: "textformat")
            }
            .toggleStyle(.button)
            .help(draft.rich != nil ? "Back to plain text (formatting is removed)" : "Write with bold, italic, links, lists, and quotes")
            .alert("Remove the formatting?", isPresented: $isConfirmingPlain) {
                Button("Plain Text", role: .destructive) { makePlain() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Bold, italic, and links go; lists and quotes stay as text (- , 1. , > ).")
            }
            if draft.rich != nil {
                RichFormatBar(controller: richController, linkRequests: linkRequests)
            }
            Spacer(minLength: 8)
            if cannedResponsesOn {
                cannedMenu
            }
            if canSMIME || canPGP {
                securityControls
            }
            Button { chooseFiles() } label: { Label("Attach\u{2026}", systemImage: "paperclip") }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .help("Attach files (⇧⌘A), or drop them on this window")
        }
        .labelStyle(AdaptiveLabelStyle(iconOnly: isNarrow))
        .font(.body)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }

    /// What happens to a redirected message, and where the account's server won't allow it.
    func redirectNote(_ redirect: RedirectedMessage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Redirecting a message from \(redirect.from)")
                .bold()
            Text("It goes to the people above exactly as it is, still from its sender, so their replies go to the sender rather than to you. A Resent-From line shows that you passed it on.")
            if let caveat = redirectCaveat {
                Text(caveat)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Big mail services don't let you send a message that's from someone else.
    var redirectCaveat: String? {
        guard let account = accounts.first(where: { $0.id == draft.accountID }) else { return nil }
        let host = account.smtpHost.lowercased()
        if host.hasSuffix("gmail.com") || host.hasSuffix("googlemail.com") {
            return String(localized: "Gmail changes From to your own address when a message goes out through it (unless the sender's address is one of your \u{201C}Send mail as\u{201D} addresses), so this will arrive as from you. Forward may suit better.")
        }
        if host.contains("office365") || host.contains("outlook") {
            return String(localized: "Outlook and Microsoft 365 refuse to send a message that's from someone else, so this will most likely come back with an error. Forward works instead.")
        }
        return String(localized: "Some mail servers don't allow sending a message that's from someone else. If this one doesn't, you'll be told, and Forward works instead.")
    }

    /// The command bar, as in the mailbox (Pine's composer has one too): a status line, then
    /// two rows of commands with their keys. Sending on the first row, writing on the second.
    /// Compose's keys all have ⌘ (or are Esc), since plain letters are for typing.
    var bottomBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(status.isEmpty ? shownDefaultStatus : status)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .help(status.isEmpty ? shownDefaultStatus : status)
                Spacer(minLength: 0)
            }
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 2) {
                GridRow {
                    CommandButton(key: "⌘↩", draft.isRedirect ? String(localized: "Redirect") : String(localized: "Send")) {
                        draft.archivesOriginal = false
                        send()
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .help(draft.isRedirect ? "Redirect the message (⌘Return)" : "Send this message (⌘Return)")
                    if onSendLater != nil {
                        CommandButton(key: "⌥⌘↩", String(localized: "Later")) { isPickingLater = true }
                            .keyboardShortcut(.return, modifiers: [.command, .option])
                            .help("Choose when this goes out (⌥⌘Return). It waits in Drafts until then.")
                    }
                    if offersSendAndArchive {
                        CommandButton(key: "⌥⌘D", String(localized: "Send & Archive")) {
                            draft.archivesOriginal = true
                            send()
                        }
                        .keyboardShortcut("d", modifiers: [.command, .option])
                        .help("Send this reply and archive the message it answers (⌥⌘D). ⌘Z in the main window brings the message back.")
                    }
                    if !draft.isRedirect {
                        CommandButton(key: "⌘S", String(localized: "Save Draft")) { Task { await saveDraft() } }
                            .keyboardShortcut("s", modifiers: .command)
                            .help("Save to the Drafts folder now (⌘S). Drafts also save by themselves as you write.")
                            .disabled(isSaving)
                    }
                    CommandButton(key: "Esc", String(localized: "Close")) { close() }
                        .keyboardShortcut(toSuggesting || ccSuggesting ? nil : .cancelAction)
                        .help(draft.isRedirect
                              ? "Close without redirecting (Esc)"
                              : "Close this message (Esc). You'll be asked whether to keep it as a draft.")
                }
                if !draft.isRedirect {
                    // (Their keys belong to the toolbar's buttons and the menus; these show them.)
                    GridRow {
                        CommandButton(key: "⇧⌘A", String(localized: "Attach")) { chooseFiles() }
                            .help("Attach files (⇧⌘A), or drop them on this window")
                        CommandButton(key: "⇧⌘T", draft.rich == nil ? String(localized: "Rich Text") : String(localized: "Plain Text")) {
                            setRich(draft.rich == nil)
                        }
                        .help(draft.rich != nil ? "Back to plain text (formatting is removed)" : "Write with bold, italic, links, lists, and quotes")
                        Group {
                            CommandButton(key: "⌘B", String(localized: "Bold")) { format(.bold) }
                            CommandButton(key: "⌘I", String(localized: "Italic")) { format(.italic) }
                            CommandButton(key: "⌘K", String(localized: "Link")) { format(.link) }
                        }
                        .disabled(draft.rich == nil)
                    }
                }
            }
            // Too narrow for the names: only the keys (their tooltips still say). Measured by a
            // hidden copy, at its natural width, as in the mailbox's command bar.
            .environment(\.commandHintShowsName, commandBarWidth == 0 || commandNamesWidth <= commandBarWidth - 24)
            .background(alignment: .leading) {
                commandBarMeasure
                    .fixedSize()
                    .hidden()
                    .accessibilityHidden(true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { commandNamesWidth = $0 }
            }
            // View ▸ Show Command Bar: hidden, the rows take no room but their keys still work.
            .frame(height: showCommandBar ? nil : 0)
            .opacity(showCommandBar ? 1 : 0)
            .clipped()
            .accessibilityHidden(!showCommandBar)
        }
        .buttonStyle(.plain)
        .font(Brand.mono(.body))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { commandBarWidth = $0 }
        .background(Brand.paperSunken)
    }

    /// The command bar's rows as keys and names only, for measuring. Keep in step with the rows.
    var commandBarMeasure: some View {
        var first = [("⌘↩", draft.isRedirect ? String(localized: "Redirect") : String(localized: "Send"))]
        if onSendLater != nil { first.append(("⌥⌘↩", String(localized: "Later"))) }
        if offersSendAndArchive { first.append(("⌥⌘D", String(localized: "Send & Archive"))) }
        if !draft.isRedirect { first.append(("⌘S", String(localized: "Save Draft"))) }
        first.append(("Esc", String(localized: "Close")))
        let second = draft.isRedirect ? [] : [("⇧⌘A", String(localized: "Attach")),
                                              ("⇧⌘T", draft.rich == nil ? String(localized: "Rich Text") : String(localized: "Plain Text")),
                                              ("⌘B", String(localized: "Bold")), ("⌘I", String(localized: "Italic")), ("⌘K", String(localized: "Link"))]
        let rows = [first, second].filter { !$0.isEmpty }
        return Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 2) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(Array(rows[row].enumerated()), id: \.offset) { _, hint in
                        CommandHint(key: hint.0, name: hint.1)
                    }
                }
            }
        }
        .environment(\.commandHintShowsName, true)
        .font(Brand.mono(.body))
    }

    /// The status line when there's nothing to report.
    var shownDefaultStatus: String {
        draft.isRedirect ? "" : String(localized: "Drafts save by themselves as you write.")
    }

    func withDialogs<Content: View>(_ content: Content) -> some View {
        content
            // Files dropped anywhere on the window are attached (the text view leaves them to it).
            .dropDestination(for: URL.self) { urls, _ in
                guard !draft.isRedirect else { return false }
                attach(urls)
                return true
            } isTargeted: { isDropTargeted = $0 && !draft.isRedirect }
            .overlay { dropHighlight }
            .alert(warning?.title ?? "", isPresented: isShowingWarning, presenting: warning) { shown in
                warningButtons(for: shown)
            } message: { shown in
                Text(shown.explanation)
            }
            .alert("Keep this message as a draft?", isPresented: $isConfirmingClose) {
                Button("Save") { Task { await saveAndClose() } }
                Button("Don't Save", role: .destructive) { discardAndClose() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(draft.hasBeenSaved
                     ? "Save keeps your changes in Drafts. Don't Save deletes the draft."
                     : "Save puts it in your Drafts folder, so you can finish it later.")
            }
            .sheet(isPresented: $isPickingLater) {
                LaterPicker(title: draft.isRedirect ? String(localized: "Redirect this message:") : String(localized: "Send this message:"),
                            confirmLabel: String(localized: "Schedule"),
                            note: String(localized: "It waits in Drafts, and goes out then if dumbmail is open (or as soon as it opens).")) { date in
                    laterDate = date
                    // After the sheet has closed, so a send check (if any) can show.
                    Task { @MainActor in send() }
                }
            }
            .onAppear { prepare() }
            .onChange(of: draft.to) { _, _ in if canSMIME || canPGP { refreshUnencryptable() } }
            .onChange(of: draft.cc) { _, _ in if canSMIME || canPGP { refreshUnencryptable() } }
            .onChange(of: draft.secureWith) { _, _ in refreshUnencryptable(); lookUpKeys() }
            // A key found (Web Key Directory) or verified in Settings meanwhile.
            .onReceive(NotificationCenter.default.publisher(for: .pgpKeysDidChange)) { _ in if canPGP { refreshUnencryptable() } }
            .onChange(of: draft.encrypt) { _, on in if on { lookUpKeys() } }
            .task { addressBook = await AddressBook.current() }
            .onReceive(NotificationCenter.default.publisher(for: .providerContactsDidChange)) { _ in
                Task { addressBook = await AddressBook.current() }
            }
            .onChange(of: draft.contentKey) { _, _ in scheduleAutosave() }
            .onDisappear { autosave?.cancel() }
    }

    @ViewBuilder
    var dropHighlight: some View {
        if isDropTargeted {
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.accentColor, lineWidth: 3)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    func warningButtons(for shown: SendWarning) -> some View {
        if shown == .forwardingUnread {
            Button("Send") { sendAnyway(skipping: shown) }
            Button("Send and Never Ask Me This Again") {
                warnWhenForwardingUnread = false   // can be turned back on in Settings
                sendAnyway(skipping: shown)
            }
        } else {
            Button("Send Anyway") { sendAnyway(skipping: shown) }
        }
        Button("Don't Send", role: .cancel) {
            skippedWarnings = []
            laterDate = nil
            draft.archivesOriginal = false
        }
    }

    // MARK: - Labs

    /// Send & Archive: a reply to a message in an inbox, sent now (not later).
    var offersSendAndArchive: Bool {
        sendAndArchive && !draft.isRedirect && draft.replyingTo?.folder.isInbox == true
    }

    /// Canned responses: put one in at the insertion point, or save one.
    var cannedMenu: some View {
        Menu {
            ForEach(canned) { response in
                Button(response.name) { inserter.insert(response.text) }
            }
            if !canned.isEmpty { Divider() }
            Button("Save as Canned Response\u{2026}") { startSavingCanned() }
        } label: {
            Label("Canned", systemImage: "text.badge.plus")
        }
        .fixedSize()
        .help("Put in text you've saved, or save what's selected (or your message) for next time")
        .onAppear { canned = CannedResponses.all }
        .alert("Save as Canned Response", isPresented: $isNamingCanned) {
            TextField("Name", text: $cannedName)
            Button("Save") {
                let name = cannedName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                CannedResponses.save(name: name, text: cannedText)
                canned = CannedResponses.all
                status = String(localized: "Saved \u{201C}\(name)\u{201D}. It's in the Canned menu.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A name for it in the Canned menu. The same name replaces the one saved before.")
        }
    }

    func sendAnyway(skipping shown: SendWarning) {
        skippedWarnings.insert(shown)
        // Answered once for this forward, even if it's taken back with Undo Send and sent again.
        if shown == .forwardingUnread { draft.forwardsUnreadMessage = false }
        // After this alert has closed, so a second warning (if any) can show.
        Task { @MainActor in send() }
    }

    var isShowingWarning: Binding<Bool> {
        Binding(get: { warning != nil }, set: { if !$0 { warning = nil } })
    }

    func prepare() {
        // The draft's account may have been removed since (a failed send reopening, say).
        if !accounts.contains(where: { $0.id == draft.accountID }) {
            draft.accountID = Accounts.currentID
            draft.identityID = nil
        }
        // A new message gets the account's own identity and its signature.
        MessageComposer.signNew(&draft)
        refreshSecurity(applyingDefaults: true)
        if draft.leftOutQuote, !draft.hasBeenSaved {
            status = String(localized: "The encrypted message isn\u{2019}t quoted: it isn\u{2019}t signed by its sender, or this reply goes somewhere else, so quoting it could hand it to someone it wasn\u{2019}t for. Copy from it if you\u{2019}re sure.")
        } else if draft.carriesEncrypted != nil, draft.encrypt, !draft.hasBeenSaved {
            status = String(localized: "Encrypt is on: this carries mail that came to you encrypted.")
        }
        // New messages, replies, and forwards start in rich text if the identity says so:
        // quoted text becomes quoted blocks, the signature its formatted version.
        if draft.rich == nil, !draft.isRedirect, !draft.hasBeenSaved, currentChoice?.identity.richByDefault == true {
            makeRich(keepingCursor: true)
        }
        if draft.messageID == nil {
            let address = currentChoice?.identity.address ?? accounts.first { $0.id == draft.accountID }?.address ?? ""
            draft.messageID = MessageComposer.makeMessageID(for: address)
        }
        openingKey = draft.contentKey
        if draft.hasBeenSaved { savedKey = draft.contentKey }
    }

    /// A menu of every account's identities when there's more than one; otherwise just the address.
    @ViewBuilder
    var fromField: some View {
        if fromChoices.count > 1 {
            Picker("From", selection: fromSelection) {
                ForEach(fromChoices) { choice in
                    Text(choice.label).tag(choice.id)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Who this message is from. Each identity has its own signature (Settings ▸ Identities).")
        } else {
            Text(fromChoices.first?.label ?? accounts.first?.fromLine ?? "")
                .foregroundStyle(.secondary)
        }
    }

    /// The From menu's choice for the draft as it is.
    var currentChoice: FromChoice? {
        let key = ComposeView.fromKey(account: draft.accountID, identity: draft.identityID ?? draft.accountID)
        return fromChoices.first { $0.id == key }
            ?? fromChoices.first { $0.account == draft.accountID }
    }

    var fromSelection: Binding<String> {
        Binding(
            get: { currentChoice?.id ?? "" },
            set: { key in
                if let choice = fromChoices.first(where: { $0.id == key }) { changeFrom(to: choice) }
            }
        )
    }

    /// Switches account and identity, swapping in the new identity's signature (unless you've
    /// edited the old one, which is then yours to keep or change).
    func changeFrom(to choice: FromChoice) {
        let newSignature = choice.identity.plainBlock(seed: draft.id)
        if draft.rich != nil {
            // Rich text: the new identity's rich signature (or its plain one), swapped in the
            // editor, so the formatting around it stays.
            let new = choice.identity.richBlock(seed: draft.id)
            if new?.string != draft.signatureBlock {
                if let old = draft.signatureBlock, let new, richController.replace(old, with: new) {
                    draft.signatureBlock = new.string
                } else {
                    status = String(localized: "The signature wasn't changed: swap it by hand in rich text.")
                }
            }
        } else if !draft.isRedirect, newSignature != draft.signatureBlock {
            if let swapped = Signatures.swap(draft.signatureBlock, for: newSignature, in: draft.body,
                                             placement: choice.identity.placement) {
                draft.body = swapped
                draft.signatureBlock = newSignature
            } else {
                status = String(localized: "You've edited the signature, so it's been left as it is.")
            }
        }
        draft.accountID = choice.account
        draft.identityID = choice.identity.id
        refreshSecurity(applyingDefaults: true)
    }

    /// ⇧Tab from the body: up to Subject. (SwiftUI may not have noticed the keyboard going into
    /// the body, an AppKit view, and still think Subject has it; then it's set off and on again.)
    func focusSubject() {
        guard subjectFocused else {
            subjectFocused = true
            return
        }
        subjectFocused = false
        DispatchQueue.main.async { subjectFocused = true }
    }

    /// Save as Canned Response…: what's selected, or the message, waiting for a name.
    func startSavingCanned() {
        cannedText = CannedResponses.textToSave(selection: inserter.selectedText, body: draft.body,
                                                signature: draft.signatureBlock)
        cannedName = String(cannedText.split(separator: "\n").first?.prefix(30) ?? "")
        isNamingCanned = !cannedText.isEmpty
        if cannedText.isEmpty { status = String(localized: "Write something (or select it) to save as a canned response.") }
    }

    // MARK: - Menus

    /// What the menus can do here (nil for a redirect, which has none of the toolbar's buttons).
    var menuCommands: ComposeCommands? {
        guard !draft.isRedirect else { return nil }
        return ComposeCommands(
            isRich: draft.rich != nil,
            toggleRich: { setRich(draft.rich == nil) },
            format: { format($0) },
            attach: { chooseFiles() },
            canSecure: canSMIME || canPGP,
            sign: draft.sign,
            encrypt: draft.encrypt,
            toggleSign: { draft.sign.toggle() },
            toggleEncrypt: { draft.encrypt.toggle() },
            methods: canSMIME && canPGP ? SecureMethod.allCases : [],
            method: draft.secureWith,
            setMethod: { draft.secureWith = $0 },
            canned: cannedResponsesOn ? canned : nil,
            insertCanned: { inserter.insert($0.text) },
            saveCanned: { startSavingCanned() })
    }

    /// Format menu: the formatting bar's buttons.
    func format(_ command: ComposeCommands.Format) {
        guard draft.rich != nil else { return }
        switch command {
        case .bold: richController.toggleBold()
        case .italic: richController.toggleItalic()
        case .underline: richController.toggleUnderline()
        case .link: linkRequests += 1
        case .bulletedList: richController.toggleList(ordered: false)
        case .numberedList: richController.toggleList(ordered: true)
        case .quote: richController.toggleQuote()
        case .clear: richController.clearFormatting()
        }
    }

    // MARK: - Rich text

    /// The Rich Text button: on keeps the text as it is, now formattable; off asks first.
    func setRich(_ on: Bool) {
        bodyTakesFocus = true
        if on, draft.rich == nil {
            makeRich(keepingCursor: false)
        } else if !on, draft.rich != nil {
            isConfirmingPlain = true
        }
    }

    /// The plain draft as rich text: "> " lines as quoted blocks (an HTML original quoted or
    /// forwarded from its HTML, formatting and all, if it's still as it went in), the
    /// identity's rich signature (if it has one) in place of the plain one.
    func makeRich(keepingCursor: Bool) {
        let cursor = keepingCursor ? draft.cursor : nil
        let converted = draft.original.map {
            RichMail.fromPlain(draft.body, cursor: cursor, replacing: $0.plain,
                               with: RichMail.fromHTML($0.html, quoteLevel: $0.quoteLevel))
        } ?? RichMail.fromPlain(draft.body, cursor: cursor)
        let text = NSMutableAttributedString(attributedString: converted.text)
        if let block = draft.signatureBlock, let formatted = currentChoice?.identity.richSignatureBlock(seed: draft.id) {
            let range = (text.string as NSString).range(of: block)
            if range.location != NSNotFound {
                text.replaceCharacters(in: range, with: formatted)
                draft.signatureBlock = formatted.string
            }
        }
        draft.rich = RichText(text)
        if keepingCursor { draft.cursor = converted.cursor }
        draft.richVersion += 1
    }

    /// Back to plain text (the body is already the plain version): the rich signature, if
    /// it's still as it went in, becomes the plain one.
    func makePlain() {
        let identity = currentChoice?.identity
        let plainBlock = identity?.plainBlock(seed: draft.id)
        if let old = draft.signatureBlock, let formatted = identity?.richSignatureBlock(seed: draft.id),
           old == formatted.string, old != plainBlock {
            let oldPlain = RichMail.plainText(from: formatted)
            if let swapped = Signatures.swap(oldPlain, for: plainBlock, in: draft.body,
                                             placement: identity?.placement ?? .standard) {
                draft.body = swapped
                draft.signatureBlock = plainBlock
            } else {
                draft.signatureBlock = nil
            }
        }
        draft.rich = nil
        draft.richVersion += 1
    }

    // MARK: - Signing and encrypting

    /// What From can sign with here (an S/MIME certificate, a PGP key, or both), and, when
    /// `applyingDefaults`, the identity's choice of method and its Sign and Encrypt defaults.
    func refreshSecurity(applyingDefaults: Bool) {
        guard let identity = currentChoice?.identity, !draft.isRedirect else {
            canSMIME = false
            canPGP = false
            return
        }
        canSMIME = SMIME.signingIdentity(for: identity.address) != nil
        canPGP = PGPKeys.privateKey(for: identity.address) != nil
        if !canSMIME && !canPGP {
            draft.sign = false
            draft.encrypt = false
        } else {
            if !canPGP { draft.secureWith = .smime }
            else if !canSMIME { draft.secureWith = .pgp }
            else if applyingDefaults { draft.secureWith = draft.carriesEncrypted ?? (identity.prefersPGP == true ? .pgp : .smime) }
            if applyingDefaults {
                let pgp = draft.secureWith == .pgp
                draft.sign = (pgp ? identity.pgpSign : identity.smimeSign) ?? false
                // Carrying encrypted mail: encrypted unless you turn it off.
                draft.encrypt = draft.carriesEncrypted != nil || ((pgp ? identity.pgpEncrypt : identity.smimeEncrypt) ?? false)
            }
        }
        refreshUnencryptable()
    }

    /// Who there's nothing to encrypt to (Encrypt says so). Encrypting with both available,
    /// it switches to the method everyone here can receive.
    func refreshUnencryptable() {
        guard canSMIME || canPGP else { unencryptable = []; unverified = []; return }
        let recipients = Set((MessageComposer.addresses(in: draft.to) + MessageComposer.addresses(in: draft.cc)).map { $0.lowercased() }).sorted()
        unencryptable = missing(recipients, with: draft.secureWith)
        if draft.encrypt, canSMIME, canPGP, !recipients.isEmpty, !unencryptable.isEmpty {
            let other: SecureMethod = draft.secureWith == .pgp ? .smime : .pgp
            if missing(recipients, with: other).isEmpty {
                draft.secureWith = other
                unencryptable = []
                status = other == .pgp ? String(localized: "Switched to \(other.label): everyone here has a PGP key.")
                    : String(localized: "Switched to \(other.label): everyone here has a certificate.")
            }
        }
        unverified = draft.secureWith == .pgp ? PGPKeys.unverifiedKeys(recipients) : []
    }

    func missing(_ addresses: [String], with method: SecureMethod) -> [String] {
        method == .pgp ? PGPKeys.missingKeys(addresses) : SMIME.missingCertificates(addresses)
    }

    /// PGP: asks the domains of recipients with no key here for one (Web Key Directory, WKD.swift
    /// in PGPSend.swift), once per address in this window; then `then`. False if there was
    /// nothing to ask.
    @discardableResult
    func lookUpKeys(then: (@MainActor () -> Void)? = nil) -> Bool {
        guard draft.encrypt, draft.secureWith == .pgp, canPGP, !isLookingUpKeys else { return false }
        let wanted = unencryptable.filter { !lookedUp.contains($0) && WKD.shouldLookUp($0) }
        guard !wanted.isEmpty else { return false }
        lookedUp.formUnion(wanted)
        isLookingUpKeys = true
        status = String(localized: "Looking up PGP keys for \(wanted.formatted(.list(type: .and)))\u{2026}")
        Task { @MainActor in
            var found: [String] = []
            for address in wanted {
                if await WKD.lookUp(address) { found.append(address) }
            }
            isLookingUpKeys = false
            refreshUnencryptable()
            let none = wanted.filter { !found.contains($0) }
            status = [found.isEmpty ? nil : String(localized: "Found a PGP key for \(found.formatted(.list(type: .and))) (Web Key Directory)."),
                      none.isEmpty ? nil : String(localized: "No PGP key published for \(none.formatted(.list(type: .and))).")]
                .compactMap { $0 }.joined(separator: " ")
            then?()
        }
        return true
    }

    @ViewBuilder
    var securityControls: some View {
        let pgp = draft.secureWith == .pgp
        if canSMIME && canPGP {
            Picker("", selection: $draft.secureWith) {
                ForEach(SecureMethod.allCases, id: \.self) { method in
                    Text(method.label).tag(method)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Sign and encrypt with S/MIME (your certificate) or PGP (your PGP key)")
        }
        Toggle(isOn: $draft.sign) { Label("Sign", systemImage: draft.sign ? "checkmark.seal.fill" : "checkmark.seal") }
            .toggleStyle(.button)
            .help(draft.sign
                  ? (pgp ? String(localized: "Signed with your PGP key: recipients can tell it\u{2019}s from you and unchanged")
                         : String(localized: "Signed with your certificate: recipients can tell it\u{2019}s from you and unchanged"))
                  : (pgp ? String(localized: "Sign with your PGP key") : String(localized: "Sign with your S/MIME certificate")))
        Toggle(isOn: $draft.encrypt) { Label("Encrypt", systemImage: draft.encrypt ? "lock.fill" : "lock.open") }
            .toggleStyle(.button)
            .help(unencryptable.isEmpty
                  ? (canSMIME && canPGP ? String(localized: "Encrypt so only the recipients (and you) can read it (\(draft.secureWith.label))")
                                        : String(localized: "Encrypt so only the recipients (and you) can read it"))
                  : pgp
                  ? String(localized: "No PGP key yet for \(unencryptable.formatted(.list(type: .and))): dumbmail asks their domain for one (Web Key Directory), or they can send you mail with their key")
                  : String(localized: "No certificate yet for \(unencryptable.formatted(.list(type: .and))): they need to send you a signed message first"))
            .foregroundStyle(draft.encrypt && !unencryptable.isEmpty ? Brand.amberInk : Color.primary)
    }

    /// Each attached file with its size and a button to take it off again, then the total.
    var attachmentList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(draft.attachments) { attachment in
                HStack(spacing: 8) {
                    Image(systemName: "paperclip")
                        .accessibilityHidden(true)
                    Text(attachment.filename)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(formattedSize(attachment.data.count))
                        .foregroundStyle(.secondary)
                    Button {
                        draft.attachments.removeAll { $0.id == attachment.id }
                    } label: {
                        Label("Remove \(attachment.filename)", systemImage: "xmark.circle.fill")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this attachment")
                }
            }
            if draft.attachments.count > 1 {
                Text("\(draft.attachments.count) files, \(formattedSize(draft.attachments.reduce(0) { $0 + $1.data.count }))")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Attaching

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = String(localized: "Attach")
        guard panel.runModal() == .OK else { return }
        attach(panel.urls)
    }

    /// Reads each file and adds it. Folders are skipped, since mail can only carry files.
    func attach(_ urls: [URL]) {
        var skipped: [String] = []
        for url in urls {
            // Files dragged in from elsewhere may need permission to be read.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
                skipped.append(String(localized: "\(url.lastPathComponent) (a folder; compress it first)"))
                continue
            }
            do {
                draft.attachments.append(try OutgoingAttachment(contentsOf: url))
            } catch {
                skipped.append(url.lastPathComponent)
            }
        }
        if !skipped.isEmpty {
            status = String(localized: "Couldn\u{2019}t attach \(skipped.formatted(.list(type: .and))).")
        }
    }

    // MARK: - Sending

    /// Send, or Send Later once a time is chosen (`laterDate`): the same checks either way.
    func send() {
        // Nicknames still typed out become their addresses.
        let nicknames = Nicknames.all
        draft.to = Nicknames.expand(draft.to, using: nicknames)
        draft.cc = Nicknames.expand(draft.cc, using: nicknames)
        let recipients = MessageComposer.addresses(in: draft.to) + MessageComposer.addresses(in: draft.cc)
        guard !recipients.isEmpty else {
            status = String(localized: "Add at least one recipient.")
            laterDate = nil
            return
        }
        if draft.encrypt {
            refreshUnencryptable()
            if isLookingUpKeys {
                status = String(localized: "Still looking up PGP keys\u{2026}")
                return
            }
            // PGP: ask their domains for keys first, then try again.
            if !unencryptable.isEmpty, lookUpKeys(then: { send() }) { return }
            guard unencryptable.isEmpty else {
                let who = unencryptable.formatted(.list(type: .and))
                status = draft.secureWith == .pgp
                    ? String(localized: "Can\u{2019}t encrypt to \(who): no PGP key for them here or on their domain. Turn Encrypt off, or remove them.")
                    : String(localized: "Can\u{2019}t encrypt to \(who): no certificate yet. Turn Encrypt off, or remove them.")
                laterDate = nil
                draft.archivesOriginal = false
                return
            }
        }
        if let next = nextWarning() {
            warning = next
            return
        }
        skippedWarnings = []
        autosave?.cancel()
        if let laterDate, let onSendLater {
            // The main window saves it to Drafts and puts it on the schedule.
            onSendLater(draft, laterDate)
        } else {
            // The main window saves it to Drafts before the Undo Send countdown, and deletes that
            // copy once it's gone out.
            onSend(draft)
        }
        finish()
    }

    /// The first check that applies and hasn't been answered with "Send Anyway".
    func nextWarning() -> SendWarning? {
        guard !draft.isRedirect else { return nil }
        let skippedKinds = Set(skippedWarnings.map(\.kind))
        if draft.forwardsUnreadMessage, warnWhenForwardingUnread, !skippedKinds.contains(2) {
            return .forwardingUnread
        }
        let size = MessageComposer.estimatedSize(of: draft)
        if size > Self.sizeWarningLimit, !skippedKinds.contains(0) {
            return .tooBig(size)
        }
        if draft.attachments.isEmpty, MessageComposer.mentionsAttachment(Signatures.removing(draft.signatureBlock, from: draft.body)), !skippedKinds.contains(1) {
            return .forgottenAttachment
        }
        if checkSpellingBeforeSending, !skippedKinds.contains(3) {
            let words = ComposeText.misspelledWords(subject: draft.subject, body: draft.body)
            if !words.isEmpty { return .misspelled(words) }
        }
        // Only when Settings ▸ Tone Check says to, at the level it says (off by default).
        if let warnAt = ToneCheck.Level(rawValue: toneWarnLevel), warnAt > .calm, !skippedKinds.contains(4) {
            let tone = tone
            if tone.level >= warnAt { return .tone(tone) }
        }
        return nil
    }

    // MARK: - Tone

    /// How your own words read (not quoted text, not the signature).
    var tone: ToneCheck.Result {
        let own = ComposeText.ownText(Signatures.removing(draft.signatureBlock, from: draft.body))
        return ToneCheck.check(subject: draft.subject, ownText: own)
    }

    /// Under the text, the width of the window, while the message reads as sharp (amber, one
    /// flame) or heated (red, two): what was found, so it's plain what to look at again. Below
    /// the text rather than above it, so the words don't jump down when it appears.
    @ViewBuilder
    var toneStrip: some View {
        if checkTone, !draft.isRedirect {
            let result = tone
            if result.level > .calm {
                let heated = result.level == .heated
                let color = heated ? Brand.danger : Brand.amber
                VStack(spacing: 0) {
                    Divider()
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        HStack(spacing: 1) {
                            Image(systemName: "flame.fill")
                            if heated { Image(systemName: "flame.fill") }
                        }
                        .font(.title3)
                        .foregroundStyle(heated ? Brand.danger : Brand.amberInk)
                        .accessibilityHidden(true)
                        (Text(heated ? String(localized: "Reads as heated: ") : String(localized: "May read as sharp: "))
                            .font(Brand.mono(.body, weight: .semibold))
                         + Text(ToneCheck.listed(result.findings)))
                            .lineLimit(2)
                            .help(heated ? String(localized: "Written words often land harder than they sound. These are what make this read as heated.")
                                         : String(localized: "Written words often land harder than they sound. These are what make this read as sharp."))
                        Spacer(minLength: 8)
                    }
                    .font(Brand.mono(.body))
                    .padding(.leading, 14)
                    .padding(.trailing, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(color.opacity(contrast == .increased ? 0.3 : 0.16))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(color).frame(width: contrast == .increased ? 6 : 4)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    /// Under the text while encrypting with PGP to a key that was picked up automatically:
    /// a forged message can carry a key with anyone's address on it, so mail encrypted to it
    /// may be readable by whoever sent that, and not by the person you mean.
    @ViewBuilder
    var unverifiedStrip: some View {
        if draft.encrypt, !unverified.isEmpty, !draft.isRedirect {
            VStack(spacing: 0) {
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(Brand.amberInk)
                        .accessibilityHidden(true)
                    (Text("Key not verified: ").font(Brand.mono(.body, weight: .semibold))
                     + Text("the PGP key for \(unverified.formatted(.list(type: .and))) was picked up from mail, so it may not be theirs. Compare its fingerprint with them, then mark it verified in Settings \u{25B8} Privacy."))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                }
                .font(Brand.mono(.body))
                .padding(.leading, 14)
                .padding(.trailing, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.amber.opacity(contrast == .increased ? 0.3 : 0.16))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Brand.amber).frame(width: contrast == .increased ? 6 : 4)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// The level the strip shows (calm when it's off or hidden).
    var toneLevelShown: ToneCheck.Level {
        checkTone && !draft.isRedirect ? tone.level : .calm
    }

    /// VoiceOver says so when the strip appears or gets hotter, since it's away from where you type.
    func announceTone(from old: ToneCheck.Level, to new: ToneCheck.Level) {
        guard new > old else { return }
        AccessibilityNotification.Announcement(new == .heated ? String(localized: "Tone: reads as heated")
                                                              : String(localized: "Tone: may read as sharp")).post()
    }

    // MARK: - Drafts

    /// Saves a few seconds after the last change, once there's something worth keeping.
    func scheduleAutosave() {
        autosave?.cancel()
        guard !draft.isRedirect, draft.contentKey != openingKey || draft.hasBeenSaved else { return }
        autosave = Task {
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled else { return }
            await saveDraft()
        }
    }

    /// Saves to the Drafts folder now. Returns whether it worked.
    @discardableResult
    func saveDraft() async -> Bool {
        autosave?.cancel()
        let snapshot = draft
        guard snapshot.contentKey != savedKey else { return true }   // nothing new to save
        isSaving = true
        defer { isSaving = false }
        status = String(localized: "Saving draft…")
        do {
            try await DraftKeeper.shared.save(snapshot)
            savedKey = snapshot.contentKey
            draft.hasBeenSaved = true
            status = String(localized: "Draft saved at \(Date().formatted(date: .omitted, time: .shortened)).")
            return true
        } catch {
            status = String(localized: "Couldn't save the draft. \(friendlyDescription(of: error))")
            return false
        }
    }

    /// Esc or Close: closes right away if nothing changed in this window; otherwise asks whether
    /// to keep it as a draft, even if it has autosaved, so Don't Save is always a choice.
    func close() {
        if draft.isRedirect {   // nothing of yours to keep
            finish()
            return
        }
        // (Changed, autosaved, then changed back also asks: Drafts holds the in-between version.)
        if draft.contentKey == openingKey && (savedKey == nil || savedKey == draft.contentKey) {
            autosave?.cancel()
            finish()
        } else {
            isConfirmingClose = true
        }
    }

    func saveAndClose() async {
        if await saveDraft() {
            finish()
        }
        // If saving failed, the window stays open with the reason in the status line.
    }

    /// Don't Save: closes and deletes any copy in Drafts. A message that failed to send is given
    /// up on, so the bar about it goes too (FailedSends.swift).
    func discardAndClose() {
        autosave?.cancel()
        FailedSends.shared.remove(draft)
        if draft.hasBeenSaved {
            let discarded = draft
            Task { try? await DraftKeeper.shared.delete(discarded) }
        }
        finish()
    }
}

/// Title and icon, or the icon alone (Compose's toolbar, in a narrow window).
struct AdaptiveLabelStyle: LabelStyle {
    let iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            // The system's icon-only style, which still gives VoiceOver the title.
            Label(configuration).labelStyle(.iconOnly)
        } else {
            HStack(spacing: 4) {
                configuration.icon
                configuration.title
            }
        }
    }
}

/// The link between Compose's screen and its view: ⌘W asks the view (which may ask about the
/// draft), and the view closes the screen once that's settled.
@MainActor
final class ComposeScreenModel: ObservableObject {
    @Published var closeRequests = 0
    var closeScreen: () -> Void = {}
    var setTitle: (String) -> Void = { _ in }
}
