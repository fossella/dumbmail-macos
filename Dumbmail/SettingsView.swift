import SwiftUI
import Contacts

/// Settings (⌘,), a screen of the main window like the others: the panes listed down the left,
/// grouped (mail, reading and writing, organizing, time, Labs, the purchase), and the chosen pane beside it.
/// It always opens at Accounts. Everything takes effect as it's changed; Esc goes back.
struct SettingsView: View {
    /// Back to where you were (the mailbox, or the open message).
    var onClose: () -> Void = {}

    @State private var chosen = SettingsPane.accounts
    /// The keyboard's cursor, from setting to setting (RetroForm.swift).
    @State private var focus = RetroFocus()
    /// The pane's scrolling: where it is, and what's showing (so the cursor is kept in view).
    @State private var scroll = ScrollPosition(edge: .top)
    @State private var visible = CGRect.zero

    var body: some View {
        VStack(spacing: 0) {
            LocationBar(place: LocationBar.Place(title: String(localized: "Settings"), detail: chosen.title,
                                                 tint: nil, systemImage: "gearshape.fill"))
            Brand.rule.frame(height: 1)
            HStack(spacing: 0) {
                RetroSidebar(groups: SettingsPane.Group.allCases.map { group in
                                 RetroSidebar.Group(id: "\(group)", title: group.title,
                                                    items: SettingsPane.allCases.filter { $0.group == group })
                             },
                             chosen: $chosen, title: \.title, symbol: \.symbol)
                pane(for: chosen)
            }
            .coordinateSpace(.named(RetroFocus.space))
            // Whether changes are kept: "✓ Saved" after each, or in Accounts and Vacation (which
            // have Save), that some aren't yet.
            ScreenCommandBar(status: focus.unsavedNote ?? focus.confirmation ?? String(localized: "Changes take effect as you make them."),
                             statusColor: focus.unsavedNote != nil ? Brand.amberInk : focus.confirmation != nil ? Brand.success : Brand.inkMuted) {
                GridRow {
                    CommandButton(key: "Esc", String(localized: "Back")) { onClose() }
                        .keyboardShortcut(.cancelAction)
                        .help("Leave Settings (Esc)")
                    // (Their keys are handled by RetroFocus, ahead of anything else.)
                    CommandButton(key: "⌘[", String(localized: "Prev Section")) { step(by: -1) }
                    CommandButton(key: "⌘]", String(localized: "Next Section")) { step(by: 1) }
                }
            }
        }
        .font(Brand.mono(.body))
        .fontDesign(.monospaced)
        .environment(focus)
        .background(RetroWindowReader(focus: focus))
        .onAppear {
            focus.start()
            focus.current = RetroFocus.sectionsID
            focus.stepSection = { step(by: $0) }
        }
        .onDisappear { focus.stop() }
    }

    /// Scrolls the pane so `frame` (in its content) is in view, with a little room round it.
    private func reveal(_ frame: CGRect) {
        let margin: CGFloat = 48
        if frame.minY < visible.minY + margin {
            scroll.scrollTo(y: max(0, frame.minY - margin))
        } else if frame.maxY > visible.maxY - margin {
            scroll.scrollTo(y: max(0, min(frame.minY - margin, frame.maxY + margin - visible.height)))
        }
    }

    /// ⌘[ and ⌘]: the pane before or after, in the list's order.
    private func step(by offset: Int) {
        let all = SettingsPane.allCases
        guard let index = all.firstIndex(of: chosen) else { return }
        chosen = all[min(max(index + offset, 0), all.count - 1)]
    }

    @ViewBuilder
    private func pane(for pane: SettingsPane) -> some View {
        switch pane {
        case .accounts: self.pane(AccountsSettingsView())
        case .identities: self.pane(IdentitiesSettingsView())
        case .nicknames: self.pane(NicknamesSettingsView())
        case .privacy: self.pane(PrivacySettingsView())
        case .backups: self.pane(BackupsSettingsView())
        case .general: self.pane(GeneralSettingsView())
        case .tone: self.pane(ToneSettingsView())
        case .labels: self.pane(LabelsSettingsView())
        case .bundles: self.pane(BundlesSettingsView())
        case .rules: self.pane(RulesSettingsView())
        case .junk: self.pane(JunkSettingsView())
        case .officeHours: self.pane(OfficeHoursSettingsView())
        case .snooze: self.pane(SnoozeSettingsView())
        case .vacation: self.pane(VacationSettingsView())
        case .notifications: self.pane(NotificationsSettingsView())
        case .labs: self.pane(LabsSettingsView())
        case .purchase: self.pane(PurchaseSettingsView())
        }
    }

    /// A pane, filling the rest of the window: it sits centered at the top, and scrolls if it's
    /// taller than the window.
    func pane<Content: View>(_ content: Content) -> some View {
        ScrollView(.vertical) {
            content
                .padding(.vertical, Brand.Space.s4)
                .frame(maxWidth: .infinity, alignment: .top)
                .coordinateSpace(.named(RetroFocus.paneSpace))
        }
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in visible = rect }
        // The cursor stays in view as it moves, with a little room around it.
        .onChange(of: focus.current) { _, id in
            guard let id, let frame = focus.paneFrame(id) else { return }
            reveal(frame)
        }
        // A row chosen in a list with ↑ ↓, likewise.
        .onChange(of: focus.reveal) { _, frame in
            guard let frame else { return }
            reveal(frame)
        }
        .onChange(of: chosen) { _, _ in
            scroll.scrollTo(edge: .top)
            // A new section (clicked, or ⌘[ ⌘]): the keyboard leaves whatever it was typing in
            // and goes to the section list.
            focus.window?.makeFirstResponder(nil)
            focus.current = RetroFocus.sectionsID
            focus.unsavedNote = nil
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Brand.paper)
        .id(chosen)   // each pane starts fresh, as a tab did
    }
}

/// The panes of Settings, in sidebar order.
enum SettingsPane: String, CaseIterable, Identifiable {
    case accounts, identities, nicknames, privacy, backups
    case general, tone
    case labels, bundles, rules, junk
    case officeHours, snooze, vacation, notifications
    case labs
    case purchase

    enum Group: CaseIterable {
        case mail, readingWriting, organizing, time, labs, app

        var title: String {
            switch self {
            case .mail: return "Mail"
            case .readingWriting: return String(localized: "Reading & Writing")
            case .organizing: return String(localized: "Organizing")
            case .time: return String(localized: "Time")
            case .labs: return String(localized: "Try Out")
            case .app: return "dumbmail"
            }
        }
    }

    var id: String { rawValue }

    var group: Group {
        switch self {
        case .accounts, .identities, .nicknames, .privacy, .backups: return .mail
        case .general, .tone: return .readingWriting
        case .labels, .bundles, .rules, .junk: return .organizing
        case .officeHours, .snooze, .vacation, .notifications: return .time
        case .labs: return .labs
        case .purchase: return .app
        }
    }

    var title: String {
        switch self {
        case .accounts: return "Accounts"
        case .identities: return String(localized: "Identities")
        case .nicknames: return String(localized: "Groups")
        case .privacy: return String(localized: "Privacy")
        case .backups: return String(localized: "Backups")
        case .general: return String(localized: "General")
        case .tone: return String(localized: "Tone Check")
        case .labels: return String(localized: "Labels")
        case .bundles: return String(localized: "Bundles")
        case .rules: return String(localized: "Rules")
        case .junk: return String(localized: "Junk")
        case .officeHours: return String(localized: "Office Hours")
        case .snooze: return String(localized: "Snooze")
        case .vacation: return String(localized: "Vacation")
        case .notifications: return String(localized: "Notifications")
        case .labs: return String(localized: "Labs")
        case .purchase: return String(localized: "Purchase")
        }
    }

    var symbol: String {
        switch self {
        case .accounts: return "at"
        case .identities: return "person.text.rectangle"
        case .nicknames: return "person.2"
        case .privacy: return "lock.shield"
        case .backups: return "externaldrive.badge.timemachine"
        case .general: return "gearshape"
        case .tone: return "flame"
        case .labels: return "tag"
        case .bundles: return "tray.2"
        case .rules: return "line.3.horizontal.decrease.circle"
        case .junk: return "xmark.bin"
        case .officeHours: return "moon.zzz"
        case .snooze: return "clock"
        case .vacation: return "airplane"
        case .notifications: return "bell"
        case .labs: return "flask"
        case .purchase: return "bag"
        }
    }
}

// MARK: - Accounts

/// A list of accounts on the left (+ to add, − to remove) and the selected account's details
/// on the right. Changes are kept only when saved with Save & Test.
struct AccountsSettingsView: View {
    @State private var accounts = Accounts.all
    /// The account being edited, as edited so far.
    @State private var settings = Accounts.current
    /// The same account as last saved, to tell whether anything has changed.
    @State private var savedSettings = Accounts.current
    @State private var password = ""
    @State private var savedPassword = ""
    @State private var status = ""
    @State private var isTesting = false
    /// An account chosen in the list while there were unsaved changes, waiting on Save or Don't Save.
    @State private var pendingSelection: UUID?
    @State private var isConfirmingRemoval = false
    /// + ▸ Microsoft Account… asks for the mailbox's address first (see `startSignIn`).
    @State private var isAskingMicrosoftAddress = false
    @State private var microsoftAddress = ""
    /// A Google sign-in waiting on the notice of what Google will be asked for (its
    /// `asNewAccount`); only Continue goes on to the browser (see `startSignIn`).
    @State private var pendingGoogleSignIn: Bool?
    /// A sign-in waiting on the browser (Cancel stops it).
    @State private var signInTask: Task<Void, Never>?
    /// A Microsoft account just signed out or removed: Microsoft can't be asked to revoke its
    /// token, so its owner is offered the page where they can.
    @State private var endedMicrosoftSignIn: AccountSettings?
    /// Archive, Trash, and Spam folders chosen for the account being edited (none: automatic),
    /// as edited and as last saved.
    @State private var folderChoices: [FolderRole: Folder] = [:]
    @State private var savedFolderChoices: [FolderRole: Folder] = [:]
    /// The account's folders, to choose from.
    @State private var serverFolders: [Folder] = []
    /// Add Account: its choices shown under the list.
    @State private var isChoosingNew = false
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    /// The Name field, where the cursor goes for a new account.
    static let nameFieldID = "account.name"

    private let fieldWidth: CGFloat = 300
    /// The form's label column.
    static let labelWidth: CGFloat = 130

    var hasUnsavedChanges: Bool {
        settings != savedSettings || password != savedPassword || folderChoices != savedFolderChoices
    }

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            accountList
            accountForm
                .environment(\.retroSection, 1)
                .environment(\.retroAutosaves, false)
        }
        // Kept only with Save & Test: the status line says so while there are changes.
        .onChange(of: hasUnsavedChanges, initial: true) { _, unsaved in
            focus?.unsavedNote = unsaved ? String(localized: "Not saved yet: press Return (Save & Test) to keep these changes.") : nil
        }
        .onDisappear { focus?.unsavedNote = nil }
        .padding(28)
        // (Left-aligned and a set width, so nothing moves when another account is chosen.)
        .frame(width: 820, alignment: .topLeading)
        .onAppear { load(settings.id) }
        .task(id: savedSettings) { await refreshServerFolders() }
        .onChange(of: settings.address) { _, address in
            // Gmail's username is always the full address. (Not Outlook's: a Microsoft account
            // signs in with its own name, which can be another address, see AccountSettings.microsoft.)
            if settings.imapHost == "imap.gmail.com" { settings.username = address }
        }
        .alert("Save changes to \(settings.label)?",
               isPresented: Binding(get: { pendingSelection != nil }, set: { if !$0 { pendingSelection = nil } }),
               presenting: pendingSelection) { next in
            Button("Save") {
                Task {
                    guard await ownerConfirmsLoginChange() else { return }
                    save()
                    load(next)
                }
            }
            Button("Don't Save", role: .destructive) { load(next) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You've changed this account's settings without saving them.")
        }
        .alert("Add a Microsoft Account", isPresented: $isAskingMicrosoftAddress) {
            TextField("name@outlook.com", text: $microsoftAddress)
            Button("Sign In…") { startSignIn(.microsoft, asNewAccount: true, address: microsoftAddress) }
                .disabled(!microsoftAddress.contains("@"))
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The mailbox's email address. Then sign in to Microsoft in your browser.")
        }
        // Google's user data policy: say what's asked for, in the app, before its consent screen.
        .alert("Sign In with Google",
               isPresented: Binding(get: { pendingGoogleSignIn != nil }, set: { if !$0 { pendingGoogleSignIn = nil } }),
               presenting: pendingGoogleSignIn) { asNewAccount in
            Button("Continue to Google…") { startSignIn(.google, asNewAccount: asNewAccount, disclosed: true) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("In your browser, Google will ask you to let dumbmail:\n\n• read, send, organize, and delete your Gmail\n• see and change your vacation responder\n• see your contacts\u{2019} names and email addresses, to suggest them when you write\n\ndumbmail uses these only to show you your own mail, settings, and contacts. They go straight from Google to this Mac and stay here: nothing is sent to us or anyone else, used for ads, or used to train AI.")
        }
        .alert("End dumbmail\u{2019}s access at Microsoft too?",
               isPresented: Binding(get: { endedMicrosoftSignIn != nil }, set: { if !$0 { endedMicrosoftSignIn = nil } }),
               presenting: endedMicrosoftSignIn) { account in
            Button("Open Microsoft Account") { NSWorkspace.shared.open(OAuthProvider.microsoftAccessPage(for: account)) }
            Button("Not Now", role: .cancel) {}
        } message: { account in
            Text(account.smtpHost == "smtp-mail.outlook.com"
                 ? String(localized: "dumbmail has deleted its sign-in for \(account.username) from this Mac. Microsoft doesn\u{2019}t let apps cancel their own access, so its sign-in stays valid at Microsoft until it expires. To end it now, remove dumbmail from the apps that can access your account.")
                 : String(localized: "dumbmail has deleted its sign-in for \(account.username) from this Mac. Microsoft doesn\u{2019}t let apps cancel their own access, so its sign-in stays valid at Microsoft until it expires. To end it now, choose Sign out everywhere in your Microsoft account."))
        }
        .alert("Remove \(settings.label)?", isPresented: $isConfirmingRemoval) {
            Button("Remove", role: .destructive) {
                let label = settings.label
                Task {
                    guard await OwnerCheck.confirm("remove an account", reason: String(localized: "remove the account \(label)")) else { return }
                    remove()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let local = MailStore.forAccount(settings.id).localMessageCount()
            Text(local > 0
                 ? String(localized: "Its downloaded mail and saved password are removed from this Mac, and so are \(local.formatted()) messages kept on this Mac only, which aren\u{2019}t on the server any more. Back them up first (File \u{25B8} Back Up Everything).")
                 : String(localized: "Its downloaded mail and saved password are removed from this Mac. Nothing changes on the mail server."))
        }
    }

    // MARK: List

    var accountList: some View {
        VStack(alignment: .leading, spacing: 8) {
            RetroList(id: "accounts", items: accounts, chosen: settings.id,
                      choose: { requestSelection($0) }, minHeight: isChoosingNew ? 200 : 380) { account in
                // The account being edited shows its edits as they're typed.
                let shown = account.id == settings.id ? settings : account
                VStack(alignment: .leading, spacing: 2) {
                    Text(shown.label)
                        .lineLimit(1)
                    Text(shown.imapHost.isEmpty ? String(localized: "No server yet") : shown.imapHost)
                        .font(Brand.mono(.caption))
                        .opacity(0.75)
                        .lineLimit(1)
                }
            }
            if isChoosingNew {
                // Add Account's choices, in place (Space or Return on one; Cancel to close).
                VStack(alignment: .leading, spacing: 2) {
                    if OAuthProvider.google.isOffered {
                        GoogleSignInButton(id: "add.google") { isChoosingNew = false; startSignIn(.google, asNewAccount: true) }
                            .disabled(!OAuthProvider.google.isConfigured)
                            .padding(.vertical, 2)
                    }
                    RetroButton("Microsoft Account…", id: "add.microsoft") {
                        isChoosingNew = false
                        microsoftAddress = ""
                        isAskingMicrosoftAddress = true
                    }
                    .disabled(!OAuthProvider.microsoft.isConfigured)
                    RetroButton("Gmail with an App Password", id: "add.gmail") { isChoosingNew = false; addAccount(.gmail(name: "", address: "")) }
                    RetroButton("Proton Mail Bridge", id: "add.proton") { isChoosingNew = false; addAccount(.protonBridge(name: "", address: "")) }
                    RetroButton("Other Mail Account", id: "add.other") { isChoosingNew = false; addAccount(.blank()) }
                    RetroButton("Local Test Server", id: "add.test") { isChoosingNew = false; addAccount(.testServer()) }
                    RetroButton("Cancel", id: "add.cancel") { isChoosingNew = false }
                }
            }
            HStack(spacing: 8) {
                RetroButton("Add Account…", id: "account.add") {
                    // A sign-in still waiting on the browser (its tab closed, say) is given up.
                    signInTask?.cancel()
                    isChoosingNew.toggle()
                    let first = OAuthProvider.google.isOffered ? "add.google" : "add.microsoft"
                    if isChoosingNew { DispatchQueue.main.async { focus?.current = first } }
                }
                .help(OAuthProvider.google.isOffered
                      ? "Add an account: sign in with Google or Microsoft, or set one up with a password"
                      : "Add an account: sign in with Microsoft, or set one up with a password")
                RetroButton("Remove…", id: "account.remove") { isConfirmingRemoval = true }
                    .help(accounts.count > 1 ? "Remove the selected account" : "The last account can't be removed")
                    .disabled(accounts.count < 2)
            }
            // Only an account that isn't set up yet offers the ways to set it up (for one in
            // use, these would replace it). Here rather than over the form, so the form's
            // fields stay put from account to account.
            if isUnsetUp {
                setUpChoices
            }
        }
        .frame(width: 240)
    }

    // MARK: Form

    /// The form's width, and its value column's (beside the labels).
    static let formWidth: CGFloat = 504
    static var valueWidth: CGFloat { formWidth - labelWidth - 10 }

    /// One line of the form: the label in its column, the value in its own, both a set width,
    /// so nothing an account holds (a long folder name, a sign-in) can move the others.
    func formRow<Value: View>(_ label: LocalizedStringKey, alignment: VerticalAlignment = .firstTextBaseline,
                              @ViewBuilder value: () -> Value) -> some View {
        HStack(alignment: alignment, spacing: 10) {
            Text(label)
                .lineLimit(1)
                .frame(width: Self.labelWidth, alignment: .trailing)
            value()
                .frame(width: Self.valueWidth, alignment: .leading)
        }
    }

    var accountForm: some View {
        // A classic Mac preferences layout: labels right-aligned in one column, the values
        // left-aligned in the next.
        VStack(alignment: .leading, spacing: 14) {
            RetroHeading(Text("You"))
            formRow("Name:") {
                RetroTextField(text: $settings.displayName, prompt: "Your Name", id: Self.nameFieldID)
                    .frame(width: fieldWidth)
            }
            formRow("Email address:") {
                RetroTextField(text: $settings.address, prompt: "you@gmail.com")
                    .frame(width: fieldWidth)
            }
            if accounts.count > 1 {
                formRow("Color:") {
                    HStack(spacing: 6) {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(accountColor.wrappedValue.swiftUIColor)
                            .accessibilityHidden(true)
                        RetroPicker(selection: accountColor, options: AccountColor.allCases.map { ($0, $0.name) })
                    }
                    .help("The dot that marks this account's messages in All Inboxes")
                }
            }

            RetroHeading(Text("Incoming mail (IMAP)"))
            formRow("Server:") {
                RetroTextField(text: $settings.imapHost, prompt: "imap.example.com")
                    .frame(width: fieldWidth)
            }
            formRow("Port:") {
                HStack(spacing: 16) {
                    RetroTextField(text: portText(\.imapPort))
                        .frame(width: 70)
                    RetroToggle("Use TLS", isOn: $settings.imapUseTLS)
                        .help("Off only for a server on this Mac, like Proton Mail Bridge: without TLS, dumbmail won’t send your password anywhere else")
                }
            }
            formRow("Username:") {
                RetroTextField(text: $settings.username, prompt: "Usually your email address")
                    .frame(width: fieldWidth)
            }
            formRow(settings.usesOAuth ? "Sign-in:" : "Password:", alignment: .top) {
                Group {
                    if let provider = settings.oauthProvider {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("With \(provider.name)")
                            // Google's own button for anything that starts its sign-in (its branding rules).
                            if provider == .google {
                                // Without this the button reads as if the account weren't signed in.
                                Text("If this account's sign-in stops working, sign in again:")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(width: fieldWidth, alignment: .leading)
                                GoogleSignInButton { startSignIn(provider) }
                                    .help("Sign in again in your browser, if this account's sign-in stopped working")
                                    .disabled(signInTask != nil)
                            } else {
                                RetroButton("Sign In Again…") { startSignIn(provider) }
                                    .help("Sign in again in your browser, if this account's sign-in stopped working")
                                    .disabled(signInTask != nil)
                            }
                            RetroButton("Use a Password Instead") { settings.oauthProvider = nil }
                                .help("Log in with a password (for Gmail, an app password) instead of \(provider.name) sign-in")
                            RetroButton("Sign Out") { signOut() }
                                .help("End this account's sign-in (and, for Google, cancel the app's access) until you sign in again; its saved mail stays")
                                .disabled(signInTask != nil || !savedSettings.usesOAuth)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            RetroTextField(text: $password, prompt: "App password", isSecure: true)
                                .frame(width: fieldWidth)
                            if settings.imapHost == "imap.gmail.com", !isUnsetUp, OAuthProvider.google.isOffered,
                               OAuthProvider.google.isConfigured {
                                // Otherwise the button reads as if this account weren't signed in at all.
                                Text("This account logs in with an app password. To stop using one, sign in with Google instead:")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(width: fieldWidth, alignment: .leading)
                                    .padding(.top, 4)
                                GoogleSignInButton { startSignIn(.google) }
                                    .help("Sign in to this Gmail account in your browser instead of using an app password")
                                    .disabled(signInTask != nil)
                            }
                        }
                    }
                }
                // About the same height either way (a password, or a sign-in and its two buttons),
                // so the fields below don't move from account to account; never cut short, since
                // Google's button and the notes above it can wrap taller.
                .frame(minHeight: 132, alignment: .topLeading)
            }

            RetroHeading(Text("Outgoing mail (SMTP)"))
            formRow("Server:") {
                RetroTextField(text: $settings.smtpHost, prompt: "smtp.example.com")
                    .frame(width: fieldWidth)
            }
            formRow("Port:") {
                RetroTextField(text: portText(\.smtpPort))
                    .frame(width: 70)
            }
            formRow("Security:") {
                RetroPicker(selection: smtpSecurity, options: [
                    (SMTPSecurity.tls, String(localized: "TLS (usually port 465)")),
                    (SMTPSecurity.startTLS, String(localized: "STARTTLS (usually port 587)")),
                    (SMTPSecurity.none, String(localized: "None (only for a server on this Mac)")),
                ])
            }
            formRow("") {
                RetroToggle("Server saves a copy of sent mail itself (Gmail does)", isOn: $settings.serverSavesSentMail)
            }
            formRow("") {
                RetroToggle("Encrypt the subject of encrypted mail",
                            isOn: Binding(get: { settings.protectsSubject }, set: { settings.hidesEncryptedSubject = $0 }))
                    .help("The subject goes inside the encryption, and \u{201C}...\u{201D} outside. Thunderbird and dumbmail show the real one; apps that don\u{2019}t know this (Apple Mail, Outlook) show \u{201C}...\u{201D}.")
            }

            RetroHeading(Text("Folders"))
            ForEach(FolderRole.choosable, id: \.self) { role in
                formRow("\(role.title):") {
                    folderPicker(role)
                }
            }
            formRow("") {
                Text("Where Archive, Delete, and Junk move messages. Automatic uses the folder the server marks for it, or the provider's usual name (Gmail's archive is All Mail).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Brand.rule.frame(height: 1)

            HStack(alignment: .firstTextBaseline) {
                Text(status)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if signInTask != nil {
                    RetroButton("Cancel Sign-In") {
                        signInTask?.cancel()
                    }
                }
                RetroButton("Save & Test") { Task { await saveAndTest() } }
                    .help("Save this account, then check that both mail servers accept the login (Return)")
                    .disabled(isTesting || signInTask != nil)
                    // Return in a field saves, as before.
                    .background {
                        Button("") { Task { await saveAndTest() } }
                            .keyboardShortcut(.defaultAction)
                            .disabled(isTesting || signInTask != nil)
                            .opacity(0)
                            .accessibilityHidden(true)
                    }
            }
        }
        .frame(width: Self.formWidth, alignment: .topLeading)
    }

    /// An account added with + ▸ Other Mail Account, or one never saved with a server.
    var isUnsetUp: Bool { savedSettings.imapHost.isEmpty }

    /// The ways to set up an account that has no server yet.
    var setUpChoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            RetroHeading(Text("Set Up"))
            VStack(alignment: .leading, spacing: 4) {
                if OAuthProvider.google.isOffered {
                    GoogleSignInButton { startSignIn(.google) }
                        .disabled(!OAuthProvider.google.isConfigured)
                        .help(OAuthProvider.google.isConfigured
                              ? "Sign in to Gmail in your browser; no app password needed"
                              : "Not set up in this build yet (Config/Secrets.xcconfig)")
                }
                RetroButton("Sign In with Microsoft…") { startSignIn(.microsoft) }
                    .disabled(!OAuthProvider.microsoft.isConfigured)
                    .help(OAuthProvider.microsoft.isConfigured
                          ? "Sign in to Outlook.com, Hotmail, or Microsoft 365 in your browser"
                          : "Not set up in this build yet (Config/Secrets.xcconfig)")
                RetroButton("Gmail with an App Password") {
                    applyPreset(.gmail(id: settings.id, name: settings.displayName, address: settings.address))
                }
                .help("Fill in Gmail's servers; you type an app password below")
                RetroButton("Proton Mail Bridge") {
                    applyPreset(.protonBridge(id: settings.id, name: settings.displayName, address: settings.address))
                }
                .help("Fill in Proton Mail Bridge's servers on this Mac; you type the username and password Bridge shows")
            }
            .disabled(signInTask != nil)
            Text(signInTask != nil
                 ? "Finish signing in in your browser. This waits up to five minutes."
                 : OAuthProvider.google.isOffered
                 ? "Gmail and Outlook: sign in with the buttons above. Gmail can also use an app password (needs 2-Step Verification, made at myaccount.google.com/apppasswords). Other providers: fill in the servers and password below."
                 : "Outlook: sign in with the button above. Gmail: use an app password (needs 2-Step Verification, made at myaccount.google.com/apppasswords). Other providers: fill in the servers and password below.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A menu of the account's folders for `role`, with Automatic (the one found on the server) first.
    func folderPicker(_ role: FolderRole) -> some View {
        var choices = serverFolders
        // A chosen folder stays listed even when the list can't be fetched (offline, say).
        if let chosen = folderChoices[role], !choices.contains(chosen) { choices.append(chosen) }
        let found = SpecialFolders.discovered(for: settings.id)[role]
        let automatic = found.map { String(localized: "Automatic (\($0.displayName))") } ?? String(localized: "Automatic")
        return RetroPicker(selection: Binding(get: { folderChoices[role] }, set: { folderChoices[role] = $0 }),
                           options: [(Folder?.none, automatic)] + choices.map { (Optional($0), $0.displayName) },
                           id: "folder.\(role)")
        .help(serverFolders.isEmpty
              ? "The account's folders appear here once it has connected"
              : String(localized: "The folder \(role.title) uses for this account"))
    }

    /// The account's folders: the saved list at once, then the server's, when it can be reached.
    func refreshServerFolders() async {
        let id = savedSettings.id
        let store = MailStore.forAccount(id)
        serverFolders = store.cachedFolders().filter { !$0.isLocal }
        guard !savedSettings.imapHost.isEmpty,
              let live = try? await MailClient.listFolders(account: id),
              id == settings.id else { return }
        store.saveFolders(live)
        serverFolders = live
    }

    /// The account's All Inboxes color: the chosen one, or the one it gets by its place.
    /// A port, as text in its field (digits only are kept).
    func portText(_ port: WritableKeyPath<AccountSettings, Int>) -> Binding<String> {
        Binding(get: { String(settings[keyPath: port]) },
                set: { text in if let number = Int(text.filter(\.isNumber)) { settings[keyPath: port] = number } })
    }

    var accountColor: Binding<AccountColor> {
        Binding(get: { settings.displayColor(in: accounts) }, set: { settings.color = $0 })
    }

    /// Fills in a preset's servers, keeping the account's color.
    func applyPreset(_ preset: AccountSettings) {
        let color = settings.color
        settings = preset
        settings.color = color
    }

    /// The outgoing server's encryption, kept in the two saved settings.
    var smtpSecurity: Binding<SMTPSecurity> {
        Binding(get: { settings.smtpSecurity }, set: { security in
            settings.smtpUseTLS = security == .tls
            settings.smtpStartTLS = security == .startTLS
        })
    }

    // MARK: Actions

    /// "Sign In with Google/Microsoft": the browser does the sign-in; an account then gets
    /// that provider's servers, the address it signed in as, and the saved sign-in. From the
    /// + menu (`asNewAccount`) that's always a new account; from the form's button, always the
    /// account shown. Other accounts are never looked at: the same address can belong to
    /// several accounts (a Microsoft account can be named with a Gmail address, say).
    ///
    /// The address: the one typed (`address`, asked for by + ▸ Microsoft Account…), else for
    /// Microsoft the account's own, else the one the provider signed in. Microsoft only says
    /// the sign-in name, which can be a different address from the mailbox's (a Gmail address
    /// for an outlook.com mailbox), so it never replaces an address already given.
    ///
    /// Google first shows what it will be asked for (`pendingGoogleSignIn`); its Continue comes
    /// back here with `disclosed`.
    func startSignIn(_ provider: OAuthProvider, asNewAccount: Bool = false, address typed: String = "", disclosed: Bool = false) {
        guard signInTask == nil else { return }
        guard provider.isConfigured else {
            status = OAuthError.notConfigured(provider).description
            return
        }
        // Switching to the new account would drop these edits.
        if asNewAccount && hasUnsavedChanges {
            status = String(localized: "Save or undo your changes to \(settings.label) first.")
            return
        }
        if provider == .google && !disclosed {
            pendingGoogleSignIn = asNewAccount
            return
        }
        let typed = typed.trimmingCharacters(in: .whitespaces)
        let hint = !typed.isEmpty ? typed : asNewAccount ? "" : settings.address
        status = String(localized: "Waiting for you to sign in to \(provider.name) in your browser…")
        signInTask = Task {
            defer { signInTask = nil }
            do {
                let result = try await OAuthSignIn.run(provider, loginHint: hint)
                let given = !typed.isEmpty ? typed
                    : provider == .microsoft && !asNewAccount ? settings.address : ""
                let address = !given.isEmpty ? given : result.email ?? (asNewAccount ? "" : settings.address)
                var note: String?
                if asNewAccount {
                    let shown = settings.label
                    let id = UUID()
                    Accounts.save(.blank(id: id))
                    accounts = Accounts.all
                    load(id)
                    note = address.isEmpty ? String(localized: "Added a new account; \(shown) is unchanged.")
                    : String(localized: "Added \(address); \(shown) is unchanged.")
                } else if !hint.isEmpty, address.lowercased() != hint.lowercased() {
                    note = String(localized: "Signed in as \(address) (not \(hint)); the account now uses \(address).")
                }
                let name = settings.displayName.isEmpty ? (result.name ?? "") : settings.displayName
                switch provider {
                case .google: applyPreset(.gmail(id: settings.id, name: name, address: address, signIn: true))
                // The login is the name Microsoft signed in, even when mail goes out from another address.
                case .microsoft: applyPreset(.microsoft(id: settings.id, name: name, address: address,
                                                        username: result.email ?? address))
                }
                password = ""
                await OAuthTokens.shared.store(result, for: settings)
                // Signing in to the provider just now was the check.
                await saveAndTest(ownerConfirmed: true)
                if ProviderContacts.isEnabled {
                    let account = settings
                    Task.detached(priority: .utility) { try? await ProviderContactsSync.shared.sync(account) }
                }
                if let note { status = "\(note) \(status)" }
            } catch let error as OAuthError {
                status = error.description
            } catch {
                status = String(localized: "Couldn't sign in: \(friendlyDescription(of: error))")
            }
        }
    }

    /// Shows an account in the form, as saved.
    func load(_ id: UUID) {
        accounts = Accounts.all
        guard let account = Accounts.account(id) ?? accounts.first else { return }
        settings = account
        savedSettings = account
        password = Keychain.password(for: account.keychainKey) ?? ""
        savedPassword = password
        folderChoices = SpecialFolders.choices(for: account.id)
        savedFolderChoices = folderChoices
        serverFolders = MailStore.forAccount(account.id).cachedFolders().filter { !$0.isLocal }
        status = ""
        pendingSelection = nil
    }

    /// Clicking another account in the list: ask first if this one has unsaved changes.
    func requestSelection(_ id: UUID?) {
        guard let id, id != settings.id else { return }
        if hasUnsavedChanges {
            pendingSelection = id
        } else {
            load(id)
        }
    }

    /// + ▸ an account kind with a password: saved with its preset servers (or none), then shown.
    func addAccount(_ account: AccountSettings) {
        Accounts.save(account)
        accounts = Accounts.all
        NotificationCenter.default.post(name: .accountListDidChange, object: nil)
        requestSelection(account.id)
        // Straight to its name.
        DispatchQueue.main.async { focus?.current = Self.nameFieldID }
    }

    /// Ends the saved account's sign-in: its tokens are forgotten, and revoked at Google, until
    /// Sign In Again. The account and its mail stay (Remove Account deletes those).
    func signOut() {
        let account = savedSettings
        Task {
            await OAuthTokens.shared.signOut(account)
            NotificationCenter.default.post(name: .accountDidChange, object: nil, userInfo: ["account": account.id])
            status = String(localized: "Signed out of \(account.label). Sign in again to use it.")
            if account.oauthProvider == .microsoft { endedMicrosoftSignIn = account }
        }
    }

    func remove() {
        let id = settings.id
        let removed = Accounts.account(id)
        Accounts.remove(id)
        NotificationCenter.default.post(name: .accountListDidChange, object: nil)
        load(Accounts.currentID)
        // Only when it was the last account with this sign-in: otherwise it's still in use.
        if let removed, removed.oauthProvider == .microsoft,
           !Accounts.all.contains(where: { $0.keychainKey == removed.keychainKey }) {
            endedMicrosoftSignIn = removed
        }
    }

    /// Saves the form: settings to preferences, password to the Keychain.
    func save() {
        let previous = Accounts.account(settings.id)
        Accounts.save(settings)
        // Off a sign-in (to a password, or to another login): end the old one, unless another
        // account still uses it.
        if let previous, previous.usesOAuth,
           !settings.usesOAuth || previous.keychainKey != settings.keychainKey,
           !Accounts.all.contains(where: { $0.usesOAuth && $0.keychainKey == previous.keychainKey }) {
            Task { await OAuthTokens.shared.signOut(previous) }
        }
        // A signed-in account has no password to save (its sign-in is kept separately).
        if !settings.usesOAuth {
            // Google shows app passwords in groups of four ("abcd efgh ..."); the spaces aren't part of it.
            let cleanPassword = settings.imapHost.hasSuffix("gmail.com")
                ? password.replacingOccurrences(of: " ", with: "")
                : password
            Keychain.setPassword(cleanPassword, for: settings.keychainKey)
            password = cleanPassword
        }

        // A different server or user means the cached mail belongs to someone else, and the
        // folders chosen for it don't apply.
        if let previous, previous.imapHost != settings.imapHost || previous.username != settings.username {
            MailStore.forAccount(settings.id).removeEverything()
            SpecialFolders.clear(for: settings.id)
            folderChoices = [:]
            serverFolders = []
        }
        SpecialFolders.saveChoices(folderChoices, for: settings.id)
        savedSettings = settings
        savedPassword = password
        savedFolderChoices = folderChoices
        accounts = Accounts.all

        NotificationCenter.default.post(name: .accountListDidChange, object: nil)
        NotificationCenter.default.post(name: .accountDidChange, object: nil, userInfo: ["account": settings.id])
        focus?.confirm(String(localized: "\u{2713} Saved \(settings.label)."))
    }

    /// Whether saving would change a saved account's login or how securely it connects.
    var changesLoginOrSecurity: Bool {
        guard !isUnsetUp, Accounts.account(settings.id) != nil else { return false }
        let new = settings, old = savedSettings
        return password != savedPassword || new.username != old.username || new.oauthProvider != old.oauthProvider
            || new.imapHost != old.imapHost || new.imapPort != old.imapPort || new.imapUseTLS != old.imapUseTLS
            || new.smtpHost != old.smtpHost || new.smtpPort != old.smtpPort || new.smtpUseTLS != old.smtpUseTLS
            || new.smtpStartTLS != old.smtpStartTLS
    }

    /// Such a change needs the Mac's owner (OwnerCheck); anything else saves as it is.
    func ownerConfirmsLoginChange() async -> Bool {
        guard changesLoginOrSecurity else { return true }
        if await OwnerCheck.confirm("change an account's login or server", reason: String(localized: "change the login or server of \(settings.label)")) {
            return true
        }
        status = String(localized: "Not saved: changing an account\u{2019}s login or server needs your Mac\u{2019}s password or Touch ID.")
        return false
    }

    func saveAndTest(ownerConfirmed: Bool = false) async {
        if !ownerConfirmed {
            guard await ownerConfirmsLoginChange() else { return }
        }
        isTesting = true
        defer { isTesting = false }
        save()

        // The account as saved: the form may show another one by the time the checks finish.
        let account = settings
        status = String(localized: "Checking incoming mail for \(account.label)…")
        do {
            try await MailClient.testLogin(account)
        } catch {
            status = String(localized: "\(account.label), incoming mail: \(friendlyDescription(of: ConnectionProblem.tagging(error, with: account)))")
            return
        }
        status = String(localized: "Checking outgoing mail for \(account.label)…")
        do {
            try await SMTPClient.verify(using: account.smtp)
        } catch {
            status = String(localized: "\(account.label), outgoing mail: \(friendlyDescription(of: error))")
            return
        }
        status = String(localized: "Saved \(account.label). Both servers accepted the login.")
        focus?.confirm(String(localized: "\u{2713} Saved \(account.label). Both servers accepted the login."))
    }
}

// MARK: - General

/// Settings that apply to every account. They take effect right away.
struct GeneralSettingsView: View {
    @AppStorage("askBeforeOpeningLinks") private var askBeforeOpeningLinks = true
    @AppStorage(SenderHTML.settingKey) private var remembersHTMLPerSender = false
    @State private var sendersRemembered = SenderHTML.count
    @AppStorage(TrustedSenders.storageKey) private var trustedSendersJSON = "[]"
    @AppStorage(ImageTrackers.settingKey) private var remoteImages = ImageTrackers.ask
    @AppStorage(BackgroundText.settingKey) private var backgroundText = BackgroundText.lastYear
    @AppStorage(OlderMail.onScrollKey) private var loadsOlderOnScroll = false
    @AppStorage(MailSpotlight.enabledKey) private var inSpotlight = true
    @AppStorage(MailSpotlight.textKey) private var spotlightText = true
    @AppStorage("undoSendSeconds") private var undoSendSeconds = 10
    @AppStorage("warnWhenForwardingUnread") private var warnWhenForwardingUnread = true
    @AppStorage("suggestFromContacts") private var suggestFromContacts = true
    @AppStorage(ProviderContacts.enabledKey) private var suggestFromProviders = true
    @State private var forgottenCount = ForgottenAddresses.all.count

    private let fieldWidth: CGFloat = 300

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 14) {
            RetroHeading(Text("Reading"))
            GridRow {
                Text("").gridColumnAlignment(.trailing)
                RetroToggle("Ask before opening links in messages", isOn: $askBeforeOpeningLinks)
            }
            GridRow(alignment: .top) {
                Text("")
                VStack(alignment: .leading, spacing: 4) {
                    RetroToggle("Remember HTML or plain text for each sender", isOn: $remembersHTMLPerSender)
                    Text("Switching a message to HTML or plain text (h) opens that sender\u{2019}s next messages the same way.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: fieldWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if remembersHTMLPerSender || sendersRemembered > 0 {
                        HStack(spacing: 8) {
                            Text(sendersRemembered == 1 ? String(localized: "1 sender remembered.")
                                 : String(localized: "\(sendersRemembered) senders remembered."))
                                .foregroundStyle(.secondary)
                            RetroButton("Forget All") {
                                SenderHTML.forgetAll()
                                sendersRemembered = 0
                            }
                            .disabled(sendersRemembered == 0)
                            .help("Every sender\u{2019}s mail opens the usual way again: HTML only when there\u{2019}s no plain text")
                        }
                    }
                }
            }
            GridRow(alignment: .top) {
                Text("Remote images:")
                VStack(alignment: .leading, spacing: 4) {
                    RetroPicker(selection: $remoteImages, options: [
                        (ImageTrackers.ask, String(localized: "Don\u{2019}t load until I ask")),
                        (ImageTrackers.skipTrackers, String(localized: "Load, but leave out likely trackers")),
                    ])
                    Text(remoteImages == ImageTrackers.ask
                         ? String(localized: "Senders can\u{2019}t tell you opened a message until you press Load Images (m).")
                         : String(localized: "Hidden and 1\u{00D7}1 pictures, known tracking services, and addresses made just for you are left out. A best guess: ordinary-looking pictures can track too."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: fieldWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            GridRow(alignment: .top) {
                Text("Load everything from:")
                trustedSendersList
            }

            RetroHeading(Text("Mail on This Mac"))
            ForEach(Accounts.all) { account in
                GridRow(alignment: .firstTextBaseline) {
                    Text(Accounts.all.count > 1 ? account.label + ":" : "")
                    MailStorageAccountSettings(account: account, width: fieldWidth)
                }
            }
            GridRow {
                Text("")
                RetroToggle("Load older messages when scrolling to the end of the list", isOn: $loadsOlderOnScroll)
                    .help("Instead of clicking the Load Older row (or pressing o), it loads by itself when it scrolls into view")
            }

            RetroHeading(Text("Search"))
            GridRow(alignment: .top) {
                Text("Download text of:")
                VStack(alignment: .leading, spacing: 4) {
                    RetroPicker(selection: $backgroundText, options: [
                        (BackgroundText.lastYear, String(localized: "The last year\u{2019}s mail")),
                        (BackgroundText.everything, String(localized: "All mail here")),
                        (BackgroundText.off, String(localized: "Only what I open (and the newest)")),
                    ])
                    .onChange(of: backgroundText) { _, new in
                        if new == BackgroundText.off { BackgroundText.stopAll() }
                    }
                    Text("Messages are downloaded a few at a time in the background, so search finds words inside them, not just senders and subjects. Ones over 1 MB wait until you open them.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: fieldWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            GridRow {
                Text("Spotlight:")
                RetroToggle("Show mail in Spotlight", isOn: $inSpotlight)
                    .help("Find messages from the Spotlight menu (⌘Space); choosing one opens it here")
                    .onChange(of: inSpotlight) { _, _ in MailSpotlight.rebuild() }
            }
            GridRow(alignment: .top) {
                Text("")
                VStack(alignment: .leading, spacing: 4) {
                    RetroToggle("Include message text", isOn: $spotlightText)
                        .disabled(!inSpotlight)
                        .onChange(of: spotlightText) { _, _ in MailSpotlight.rebuild() }
                    Text(spotlightText
                         ? "Spotlight can find words inside downloaded messages (the text above sets which). Trash and junk are left out."
                         : "Spotlight finds messages by sender, recipients, and subject only. Trash and junk are left out.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: fieldWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            RetroHeading(Text("Sending"))
            GridRow {
                Text("Undo Send:")
                RetroPicker(selection: $undoSendSeconds, options: [
                    (0, String(localized: "Off")), (5, String(localized: "5 seconds")), (10, String(localized: "10 seconds")),
                    (20, String(localized: "20 seconds")), (30, String(localized: "30 seconds")),
                ])
                .help("How long a sent message waits before it goes out, so you can take it back with ⌘Z")
            }
            GridRow {
                Text("")
                RetroToggle("Ask before forwarding a message I haven't read to the end", isOn: $warnWhenForwardingUnread)
                    .help("When you forward a message you haven't opened or scrolled to the bottom of, Send asks first")
            }
            RetroHeading(Text("Address suggestions"))
            GridRow {
                Text("")
                RetroToggle("Also suggest people from Contacts", isOn: $suggestFromContacts)
                    .help("Contacts includes the Google, Outlook, Exchange, and iCloud address books turned on in System Settings → Internet Accounts")
            }
            GridRow {
                Text("")
                contactsAccessNote
            }
            GridRow {
                Text("")
                RetroToggle("Also suggest people from Google and Microsoft accounts you\u{2019}ve signed in to", isOn: $suggestFromProviders)
                    .help("Downloads the contacts of accounts signed in with Google or Microsoft (and Google\u{2019}s \u{201C}other contacts\u{201D}) to this Mac, read only. Turning this off deletes the downloaded copies.")
                    .onChange(of: suggestFromProviders) { _, on in
                        if !on { ProviderContacts.forgetAll() }
                    }
            }
            if suggestFromProviders {
                GridRow {
                    Text("")
                    ProviderContactsStatusList()
                }
            }
            GridRow {
                Text("")
                HStack {
                    Text(forgottenCount == 0 ? "No forgotten suggestions."
                         : forgottenCount == 1 ? String(localized: "1 address is never suggested.") : String(localized: "\(forgottenCount) addresses are never suggested."))
                        .foregroundStyle(.secondary)
                    RetroButton("Suggest Them Again") {
                        ForgottenAddresses.clear()
                        forgottenCount = 0
                    }
                    .disabled(forgottenCount == 0)
                    .help("Bring back every address you told Compose not to suggest (⇧⌫ or ⓧ in the list)")
                }
            }
        }
        .padding(28)
        .frame(width: 620, alignment: .leading)
    }

    /// Whether Contacts can be read, and how to change it if not.
    @ViewBuilder
    var contactsAccessNote: some View {
        if suggestFromContacts {
            switch MacContacts.status {
            case .authorized:
                Text("Contacts is allowed. Suggestions also come from everyone you've written to or heard from.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .notDetermined:
                Text("dumbmail will ask to read Contacts the next time you write a message.")
                    .font(.callout).foregroundStyle(.secondary)
            default:
                HStack {
                    Text("Contacts access is turned off for dumbmail.")
                        .font(.callout).foregroundStyle(.secondary)
                    RetroButton("Open Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }

    /// Senders whose images load automatically, each with a Remove button.
    var trustedSendersList: some View {
        let senders = TrustedSenders.decode(trustedSendersJSON)
        return VStack(alignment: .leading, spacing: 4) {
            if senders.isEmpty {
                Text("No one yet. Use \u{201C}Always Load from…\u{201D} on a message with blocked images.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                // All of them (the pane scrolls, and keeps the cursor in view).
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(senders, id: \.self) { sender in
                        HStack {
                            Text(sender)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            RetroButton("Remove", id: "trusted:" + sender) {
                                trustedSendersJSON = TrustedSenders.encode(senders.filter { $0 != sender })
                            }
                            .help(String(localized: "Stop loading images automatically from \(sender)"))
                        }
                    }
                }
            }
        }
        .frame(width: fieldWidth, alignment: .leading)
    }
}

// MARK: - Junk

/// The junk filter: on or off, and per account, the senders marked Junk or Not Junk and the
/// lists unsubscribed from, each with Remove.
/// Settings ▸ General: each signed-in account's downloaded contacts (how many, how old, or
/// why not), with Update Now.
struct ProviderContactsStatusList: View {
    @State private var rows: [Row] = []
    @State private var updating: Set<UUID> = []

    struct Row: Identifiable {
        let id: UUID
        let label: String
        let count: Int
        let syncedAt: Date?
        let error: String?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if rows.isEmpty {
                Text("No account is signed in with Google or Microsoft.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline) {
                    Text(summary(row))
                        .font(.callout)
                        .foregroundStyle(row.error == nil ? Color.secondary : Brand.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    RetroButton(verbatim: updating.contains(row.id) ? String(localized: "Updating\u{2026}") : String(localized: "Update Now"),
                                id: "providers.update.\(row.id)") { update(row.id) }
                        .disabled(updating.contains(row.id))
                }
            }
        }
        .onAppear(perform: load)
        .onReceive(NotificationCenter.default.publisher(for: .providerContactsDidChange)) { _ in load() }
    }

    func summary(_ row: Row) -> String {
        if let error = row.error { return "\(row.label): \(error)" }
        guard let synced = row.syncedAt else {
            return String(localized: "\(row.label): not downloaded yet (next time you write a message).")
        }
        let count = row.count == 1 ? String(localized: "1 address") : String(localized: "\(row.count) addresses")
        let when = synced.formatted(.relative(presentation: .named))
        return String(localized: "\(row.label): \(count), updated \(when).")
    }

    func load() {
        rows = Accounts.all.filter(ProviderContacts.canSync).map { account in
            let status = MailStore.forAccount(account.id).providerContactsStatus()
            return Row(id: account.id, label: account.label, count: status.count, syncedAt: status.syncedAt,
                       error: ProviderContacts.lastError(for: account.id))
        }
    }

    func update(_ id: UUID) {
        guard let account = Accounts.account(id) else { return }
        updating.insert(id)
        Task {
            defer { updating.remove(id) }
            _ = try? await ProviderContactsSync.shared.sync(account)
            load()
        }
    }
}

struct JunkSettingsView: View {
    @AppStorage("filterJunk") private var filterJunk = true
    @AppStorage("learnJunk") private var learnsJunk = true
    @State private var accountID = Accounts.currentID
    @State private var marked: [MarkedSender] = []
    @State private var left: [LeftList] = []
    @State private var learned = (junk: 0, good: 0)
    @State private var isConfirmingForget = false

    init() {}

    private var accounts: [AccountSettings] { Accounts.all }
    private var store: MailStore { MailStore.forAccount(accountID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RetroToggle("Move new inbox mail from junk senders to Junk", isOn: $filterJunk)
                .help("Mail from senders marked Junk, and from lists still mailing two days after you unsubscribed, goes to the junk folder as it arrives. Senders marked Not Junk are never moved.")
            RetroToggle("Also learn what junk looks like, and move new mail that reads like it", isOn: $learnsJunk)
                .disabled(!filterJunk)
                .help("Junk and Not Junk teach it, and so does new mail from people you've written to (as good). Mail from people you've written to and senders marked Not Junk is never moved.")
            if accounts.count > 1 {
                RetroPicker("Account", selection: $accountID, options: accounts.map { ($0.id, $0.label) }, usesUpDown: true)
            }
            if learnsJunk && filterJunk {
                learning
            }
            section(String(localized: "Marked as junk"), empty: String(localized: "None yet. Use Junk (j) on a message."),
                    items: marked.filter(\.isJunk).map { JunkSettingsItem(id: $0.address, text: $0.address, date: $0.date) }) { address in
                store.forgetSender(address)
            }
            section(String(localized: "Marked as not junk"), empty: String(localized: "None yet. Not Junk (j in the junk folder) adds senders here."),
                    items: marked.filter { !$0.isJunk }.map { JunkSettingsItem(id: $0.address, text: $0.address, date: $0.date) }) { address in
                store.forgetSender(address)
            }
            section(String(localized: "Lists you unsubscribed from"), empty: String(localized: "None yet."),
                    items: left.map { JunkSettingsItem(id: $0.key, text: "\($0.name) (\($0.senderAddress), \($0.method))", date: $0.date) }) { key in
                store.forgetLeftList(key: key)
            }
        }
        .padding(28)
        .frame(width: 620, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { reload() }
        .onChange(of: accountID) { _, _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .junkLearningDidChange)) { _ in reload() }
        .alert("Forget what the junk filter learned for this account?", isPresented: $isConfirmingForget) {
            Button("Forget", role: .destructive) {
                store.forgetJunkLearning()
                reload()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It starts again from nothing. Senders marked Junk and Not Junk are kept.")
        }
    }

    /// What the learning filter knows for the account, and its two buttons.
    var learning: some View {
        VStack(alignment: .leading, spacing: 6) {
            RetroHeading(Text("What it has learned"))
            Text(isReady ? String(localized: "From \(learned.junk) junk and \(learned.good) good messages. It\u{2019}s judging new mail.")
                 : String(localized: "From \(learned.junk) junk and \(learned.good) good messages. It starts judging new mail after \(JunkLearner.minimum) of each."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                RetroButton("Learn from My Mail Now") {
                    NotificationCenter.default.post(name: .learnJunkNow, object: nil)
                }
                .help("Reads the newest 200 messages in each account's junk folder as junk, and the newest 300 inbox messages from people you've written to as good")
                RetroButton("Forget What It Learned…") { isConfirmingForget = true }
                    .disabled(learned.junk == 0 && learned.good == 0)
            }
        }
    }

    private var isReady: Bool { learned.junk >= JunkLearner.minimum && learned.good >= JunkLearner.minimum }

    func reload() {
        marked = store.markedSenders()
        left = store.leftLists()
        learned = store.junkTrainingCounts()
    }

    /// One list with a Remove button per line. `remove` gets the item's key.
    func section(_ title: String, empty: String, items: [JunkSettingsItem],
                 remove: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RetroHeading(Text(title))
            if items.isEmpty {
                Text(empty)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                // (All of them: the pane scrolls, and keeps the cursor in view.)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { item in
                        HStack {
                            Text(item.text)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(item.date.formatted(date: .abbreviated, time: .omitted))
                                .foregroundStyle(.secondary)
                            RetroButton("Remove", id: "junk.\(title).\(item.id)") {
                                remove(item.id)
                                reload()
                                NotificationCenter.default.post(name: .junkListsDidChange, object: nil,
                                                                userInfo: ["account": accountID])
                            }
                        }
                    }
                }
            }
        }
    }
}

/// One line in a Junk settings list.
struct JunkSettingsItem: Identifiable {
    /// What Remove forgets: the sender address, or the list's key.
    let id: String
    let text: String
    let date: Date
}
