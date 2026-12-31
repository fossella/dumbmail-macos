import SwiftUI
import Combine
import WebKit
import CoreSpotlight

/// The main window, which shows one screen at a time: the mailbox, a message, or Compose
/// (Screens.swift). Its parts:
/// - this file: state, layout, toolbar, accounts, and loading mail;
/// - ContentView+Triage.swift: selection, archive/delete/move/flag, and confirmations;
/// - MessageViews.swift: the index rows and the reader;
/// - MailMenus.swift: the menu bar.
struct ContentView: View {
    /// The account on screen (in All Inboxes, the one new messages come from). Every account
    /// stays connected; the others watch their inboxes.
    @State var accountID = Accounts.currentID
    /// Showing every account's inbox together (⌘0, i).
    @State var isAllInboxes = false
    /// Unread messages in each account's inbox, for the account menus.
    @State var unreadCounts: [UUID: Int] = [:]
    /// Each account's connection, as last reported ("Connected" / "Offline", and why).
    @State var connectionStatuses: [UUID: String] = [:]
    @State var connectionDetails: [UUID: String] = [:]
    /// Every account, for the account menu and the window title.
    /// (Only the ones the Focus shows, when a Focus filter is on: FocusFilter.swift.)
    @State var accounts = FocusFilter.visible(Accounts.all)

    @State var currentFolder = Folder.inbox
    /// The rows of the message list: messages, or one per collapsed conversation.
    @State var messages: [MessageSummary] = []
    /// Every cached message in the folder shown, and your Sent mail (for conversations).
    @State var folderMessages: [MessageSummary] = []
    @State var sentMessages: [MessageSummary] = []
    /// Conversation details for rows that are part of one, the conversations by key, and
    /// which are expanded.
    @State var threadRows: [MessageRef: ThreadRow] = [:]
    @State var threadsByKey: [String: MessageThread] = [:]
    @State var expandedThreads: Set<String> = []
    /// The conversations as last worked out (MessageThread.swift's ThreadCache).
    @State var threadCache = ThreadCache()
    /// Where each expanded one is held in the list (MessageThread.swift's holdPlaces).
    @State var heldPlaces: [String: MessageSummary] = [:]
    /// Set while you're deleting, archiving or moving down the list: until you pause, every
    /// row keeps its place (`holdPlaces`), so the cursor's neighbours don't move under it.
    @State var settleTask: Task<Void, Never>?
    @AppStorage("showConversations") var showConversations = true
    /// The command bar's width, and how wide its two rows are with their names (ContentView's commandBar).
    @State var commandBarWidth: CGFloat = 0
    @State var commandNamesWidth: CGFloat = 0
    /// View ▸ Show Command Bar (⌘/): the two rows of single-key hints. Hidden, the keys still work.
    @AppStorage("showCommandBar") var showCommandBar = true
    /// View ▸ Bigger / Smaller List Text (ListText): the rows are drawn again at the new size.
    @AppStorage(ListText.sizeKey) var listTextSizeSetting = Double(ListText.standardSize)
    var listTextSize: CGFloat { CGFloat(listTextSizeSetting) }
    /// The list's columns (ListColumns.swift): sort, the adjustable widths, optional columns.
    @AppStorage("sortColumn") var sortColumnName = SortColumn.date.rawValue
    @AppStorage("sortAscending") var sortAscending = false
    /// Column order, dragged widths, and the Size column, as JSON (`ListLayout`); "" is standard.
    @AppStorage("listLayout") var listLayoutJSON = ""
    @AppStorage("showAccountColumn") var showAccountColumn = true
    /// Lets Space scroll the open message.
    @State var readerScroller = ReaderScroller()
    /// The cursor: the highlighted row. Moving it with the arrow keys doesn't open anything.
    @State var selectedID: MessageSummary.ID?
    /// Where a Shift-selection starts.
    @State var anchorID: MessageSummary.ID?
    /// Messages selected together (two or more), or empty.
    @State var selection: Set<MessageSummary.ID> = []
    /// The message shown in the reader.
    @State var openedID: MessageSummary.ID?
    @State var openMessage: ParsedMessage?
    @State var status = String(localized: "Starting…")
    /// VoiceOver's cursor in the list: kept on the highlighted row as n, p, and the arrows move
    /// it, and put back there on returning to the mailbox (`followCursorWithVoiceOver`).
    @AccessibilityFocusState var voiceOverRow: MessageSummary.ID?
    /// The list has the keyboard's focus: a Tab stop of its own (from the toolbar and back), so
    /// keyboard navigation and VoiceOver have somewhere in the window to come back to.
    @FocusState var listHasFocus: Bool
    /// A message to write: set it, and Compose opens (Screens.swift's startComposing).
    @State var draft: Draft?
    /// The message being written, filling the window; ones taken back with Undo Send meanwhile,
    /// waiting their turn; its subject.
    @State var composing: ComposeScreen?
    @State var waitingDrafts: [Draft] = []
    @State var composeTitle = ""
    /// Settings or the Address Book, over the message or mailbox (Screens.swift).
    @State var utility: UtilityScreen?
    @State var folderPicker: FolderPickerPurpose?
    /// The messages the folder picker will move, when it's open for moving.
    @State var moveTargets: [MessageSummary.ID] = []
    /// What's typed in the search field. While it isn't empty, the list shows search results
    /// from the whole account instead of the folder.
    @State var searchText = ""
    /// True while the keyboard is in the search field (single-key commands pause meanwhile).
    @State var searchFieldFocused = false
    /// Moves the keyboard into and out of the search field.
    @State var searchBox = SearchBoxController()
    /// The pending search, restarted with each keystroke.
    @State var searchTask: Task<Void, Never>?
    @State var isSearchingServer = false
    /// The height of the message list on screen, for Page Up and Page Down.
    @State var indexHeight: CGFloat = 0
    /// Its width, for whether the date column has room for the time.
    @State var indexWidth: CGFloat = 0
    /// Where the next cursor move should land in the list (top for Page Down, bottom for Page
    /// Up); nil for the usual "just bring it into view".
    @State var scrollAnchor: UnitPoint?
    @State var isRefreshing = false
    @State var refreshAgain = false
    /// A problem shown in the location bar until dismissed or settled (LocationBar.swift).
    @State var notice: Notice?
    /// The open message's view choices (h, m, and the reader's own buttons): plain text or
    /// HTML (nil: the default), and remote images loaded. Reset for each message.
    @State var readerHTMLChoice: Bool?
    @State var readerAllowsImages = false
    /// The message the two above are for (ViewChoices.swift), so a new one starts from its own.
    @State var readerChoiceFor: MessageRef?
    /// How many older messages in the folder shown are on the server but not cached (Load
    /// Older, `o`); nil if not known yet. (OlderMail.swift)
    @State var olderOnServer: Int?
    @State var isLoadingOlder = false
    /// A folder was just chosen and its saved mail is being read (the list is empty meanwhile).
    @State var isOpeningFolder = false
    /// Whether this is the key window (activeMenuCommands).
    @State var isMainWindowKey = true
    /// Goes up when an experiment is switched on or off (Settings ▸ Labs), so the window redraws.
    @State var labsVersion = 0
    /// Export (MailExport.swift): the sheet's request, and an export under way.
    @State var pendingExport: ExportRequest?
    /// Add to Address Book… for the open message's people (AddressBookScreen.swift).
    @State var addingPeople: AddingPeople?
    @State var makingNickname: MakingNickname?
    @State var exportProgress: ExportProgress?
    /// How far Load Older has got, while it runs.
    @State var olderProgress: OlderMail.Progress?
    /// A clicked link waiting for confirmation.
    @State var pendingLink: URL?
    /// A triage action on several messages waiting for confirmation.
    @State var pendingTriage: PendingTriage?
    /// Get Mail outside office hours, waiting for Check Now (OfficeHours.swift).
    @State var pendingEarlyCheck: EarlyCheck?
    /// Office hours: the time last looked at (redraws the location bar), and which accounts were open.
    @State var officeHoursNow = Date()
    @State var officeHoursOpen: Set<UUID> = []
    @State var officeHoursStarted = false
    /// The free trial, as last looked at (Trial.swift).
    @State var trialState = Trial.state()
    /// Messages waiting for a snooze time to be chosen (Snooze.swift).
    @State var pendingSnooze: PendingSnooze?
    /// Mailbox ▸ Scheduled and Snoozed is showing (LaterPicker.swift).
    @State var isShowingLater = false
    /// Mailbox ▸ Clean Up Old Mail… is showing (CleanerView.swift).
    @State var isShowingCleaner = false
    @State var isShowingAdvancedSearch = false
    /// Undo Snooze's target, and each snooze's server work (Undo waits for it).
    @State var snoozeUndo = SnoozeUndo()
    @State var snoozeWork: [String: Task<Void, Never>] = [:]
    /// Saved searches (SavedSearch.swift): all of them, the one last opened, one waiting for an
    /// account switch to finish, and one being made or edited in the sheet.
    @State var savedSearches = SavedSearches.all
    @State var savedSearchID: UUID?
    @State var pendingSavedSearch: SavedSearch?
    @State var editingSavedSearch: SavedSearchEdit?
    /// Labels (MailLabel.swift): every label made here, and messages waiting for the picker (t).
    @State var mailLabels = MailLabels.all
    /// Counts Gmail's answers about its categories, so rows show their tags again.
    @State var gmailCategoriesVersion = 0
    @State var pendingLabeling: PendingLabeling?
    /// Bundles (MailBundle.swift): the settings, and senders waiting for a bundle (v).
    @State var bundleSettings = BundleSettings.current
    @State var pendingBundling: PendingBundling?
    /// Updating rules on Sieve servers, a moment after they change (Rule.swift).
    @State var sieveSyncTask: Task<Void, Never>?
    /// An unsubscribe waiting for confirmation, and then the offer to archive the list's mail.
    @State var pendingUnsubscribe: PendingUnsubscribe?
    @State var pendingSenderArchive: PendingSenderArchive?
    /// Lists left with Unsubscribe, per account (from each account's cache).
    @State var leftListsByAccount: [UUID: [LeftList]] = [:]
    /// Senders marked Junk or Not Junk, per account.
    @State var markedSendersByAccount: [UUID: [MarkedSender]] = [:]
    /// Move new inbox mail from junk senders (and lists that ignored an unsubscribe) to Junk.
    @AppStorage("filterJunk") var filterJunk = true
    /// The junk filter learns from Junk / Not Junk and judges new mail by its words (JunkLearner.swift).
    @AppStorage("learnJunk") var learnsJunk = true
    /// Load Older by itself when the list is scrolled to its end (OlderMail.swift).
    @AppStorage(OlderMail.onScrollKey) var loadsOlderOnScroll = false
    /// Connects this window to its undo manager (Edit ▸ Undo / Redo).
    @State var undoCenter = UndoCenter()
    /// Messages put back by ⌘Z, which the junk filter leaves alone.
    @State var filterExempt: Set<MessageRef> = []
    /// Messages archived, deleted, or moved whose server work hasn't finished: hidden from the
    /// list, but still in the cache until the server confirms (TriageKind.swift).
    @State var pendingRemovals: Set<MessageRef> = []
    @AppStorage("askBeforeOpeningLinks") var askBeforeOpeningLinks = true
    /// Seconds to hold a message before sending it, so it can be taken back. 0 is off.
    @AppStorage("undoSendSeconds") var undoSendSeconds = 10
    /// A sent message still in its undo window.
    @State var pendingSend: PendingSend?
    @State var sendTask: Task<Void, Never>?
    /// Watches for ⇧↑ and ⇧↓ before the scroll view can use them for scrolling.
    @State var keyMonitor: Any?
    /// This window, so the key watcher ignores keys typed in other windows (Settings, say).
    @State var windowHolder = WindowHolder()

    init() {
        // macOS waits about a second before showing hover text (tooltips). This app setting,
        // in milliseconds, shortens the wait. It has to be set before the first tooltip appears.
        UserDefaults.standard.set(250, forKey: "NSInitialToolTipDelay")
    }

    /// The cache of the account on screen.
    var store: MailStore { MailStore.forAccount(accountID) }

    var currentAccount: AccountSettings? { accounts.first { $0.id == accountID } }

    /// The account a message belongs to.
    func account(of id: MessageSummary.ID) -> AccountSettings? {
        accounts.first { $0.id == id.account }
    }

    /// True while a sheet or alert is up; window commands are paused meanwhile.
    var isBusy: Bool {
        folderPicker != nil || pendingLink != nil || pendingTriage != nil
            || pendingUnsubscribe != nil || pendingSenderArchive != nil || pendingEarlyCheck != nil
            || pendingSnooze != nil || isShowingLater || isShowingCleaner || isShowingAdvancedSearch || editingSavedSearch != nil || pendingLabeling != nil
            || pendingBundling != nil || pendingExport != nil
    }

    /// "INBOX", or "INBOX — you@work.com" when there's more than one account.
    var windowTitle: String {
        if utility == .settings { return String(localized: "Settings") }
        if utility == .addressBook { return String(localized: "Address Book") }
        if isComposing { return composeTitle.isEmpty ? String(localized: "New Message") : composeTitle }
        if let saved = shownSavedSearch { return saved.name }
        if isAllInboxes { return isSearching ? String(localized: "Search — All Inboxes") : String(localized: "All Inboxes") }
        let place = isSearching ? "Search" : currentAccount?.title(for: currentFolder) ?? currentFolder.displayName
        guard accounts.count > 1, let currentAccount else { return place }
        return "\(place) — \(currentAccount.label)"
    }

    // The body is split into stages (layout, notifications, dialogs, unsubscribe dialogs) because as one long
    // chain of modifiers it's more than Swift can type-check in reasonable time.
    var body: some View {
        withUnsubscribeDialogs(withLaterDialogs(withDialogs(withNotifications(layout))))
    }

    /// The open message, filling the window below its location bar.
    var readerPane: some View {
        ReaderView(message: openMessage, actions: readerActions, scroller: readerScroller,
                   htmlChoice: Binding(get: { readerHTMLChoice },
                                       set: { readerHTMLChoice = $0; rememberReaderChoice(senderToo: true) }),
                   allowRemoteContent: Binding(get: { readerAllowsImages },
                                               set: { readerAllowsImages = $0; rememberReaderChoice() }),
                   onOpenLink: openLink)
            .id(openedID)   // a fresh reader per message
            // Opaque, so nothing the split drew behind it can show through.
            .background(Brand.paper)
    }

    /// The window itself: the screen showing (mailbox, message, or Compose), the command bar,
    /// toolbar, and menu-bar hookup.
    var layout: some View {
        VStack(spacing: 0) {
            // Messages that didn't go out, on every screen until they do (FailedSends.swift).
            failedSendsBar
            // Compose in one place, under Settings or the Address Book when they're opened over it,
            // so the message being written keeps everything typed.
            ZStack {
                composeScreen
                switch screen {
                case .mailbox:
                    messageIndex
                case .message:
                    messageScreen
                case .compose:
                    EmptyView()
                case .settings:
                    SettingsView(onClose: closeUtility)
                case .addressBook:
                    AddressBookScreen(onClose: closeUtility)
                }
            }
            // Compose, Settings, and the Address Book have bars of their own.
            if !isAwayFromMail {
                commandBar
            }
        }
        .background { keyboardOnlyCommands }
        .background(WindowReader(holder: windowHolder) { isKey in isMainWindowKey = isKey })
        .onAppear {
            installKeyMonitor()
            setUpUndo()
            registerMainWindowLink()
            setUpNotifications()
            setUpShortcuts()
            startSieveOnce()
            NetworkWatcher.start()
            MailSpotlight.updateAll()   // anything cached before Spotlight was on, or while it was busy
        }
        // A Spotlight result chosen (AppDelegate passes it on): show that message here. One
        // that launched the app is waiting for the window.
        .onReceive(NotificationCenter.default.publisher(for: .openSpotlightResult)) { _ in openSpotlightResult() }
        .task { openSpotlightResult() }
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        .onDisappear {
            removeKeyMonitor()
            ShortcutBridge.shared.clear()
        }
        .onChange(of: openedID) { _, new in
            // (Unless the new message is already open with its own: openRow sets both at once.)
            guard readerChoiceFor != new else { return }
            readerHTMLChoice = nil
            readerAllowsImages = false
            readerChoiceFor = nil
        }
        // (Wide enough for the Address Book's three columns.)
        .sizedByWindow(minWidth: 820, minHeight: 500)
        .navigationTitle(windowTitle)
        .toolbar { toolbarContent }
        .focusedSceneValue(\.mailCommands, activeMenuCommands)
        .task { await startWhereLeftOff() }
        // VoiceOver: what an action did ("Archived 3 messages. ⌘Z brings them back.") is said
        // when the status line shows it; routine progress and the folder's own summary aren't.
        .onChange(of: status) { _, text in announceStatus(text) }
        .onChange(of: selectedID) { _, id in followCursorWithVoiceOver(id) }
        .onChange(of: screen) { _, now in if now == .mailbox { followCursorWithVoiceOver(selectedID) } }
        .task { await syncFocusFilter() }
        .task {
            // Office hours: hours begin and end, and checks run out, while the window is open.
            // Send Later and Snooze: scheduled messages go out, and snoozed ones come back.
            officeHoursTick()
            laterTick()
            vacationTick()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                officeHoursTick()
                laterTick()
                vacationTick()
                trialTick()
                // Keep Mail on This Mac Only, every folder: the folders not on screen, now and then.
                for account in Accounts.all { LocalMail.sweepIfDue(account) }
                // Mail on This Mac: old mail trimmed about once a day (from 30 s after launch).
                MailStorage.trimIfDue(Accounts.all)
                // Settings ▸ Backups: an automatic backup, when one is due.
                AutoBackup.runIfDue()
            }
        }
    }

    /// Reacts to news from Settings and from the mail server.
    func withNotifications<Content: View>(_ content: Content) -> some View {
        let center = NotificationCenter.default
        return content
            .onReceive(center.publisher(for: .accountDidChange)) { accountDidChange($0) }
            .onReceive(center.publisher(for: .accountListDidChange)) { _ in accountListDidChange() }
            .onReceive(center.publisher(for: .focusFilterDidChange)) { _ in focusFilterDidChange() }
            .onReceive(center.publisher(for: .labsDidChange)) { _ in labsVersion += 1 }
            .onReceive(center.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                // (Before WindowReader knows the window, at launch, it can't be told apart;
                // WindowReader reports it once it does.)
                guard windowHolder.window != nil else { return }
                isMainWindowKey = (note.object as? NSWindow) === windowHolder.window
            }
            .onReceive(center.publisher(for: .mailboxDidChange)) { mailboxDidChange($0) }
            .onReceive(center.publisher(for: .cachedMailDidChange)) { note in
                // The Cleaner brought in older mail, or old mail was trimmed (MailStorage.swift):
                // show it if it's this folder.
                guard let account = note.userInfo?["account"] as? UUID, !isAllInboxes, !isLoadingOlder,
                      isShowing(currentFolder, of: account) else { return }
                if let folderID = note.userInfo?["folder"] as? [UInt8], folderID != currentFolder.id { return }
                Task { await showCachedInBackground(currentFolder) }
            }
            .onReceive(center.publisher(for: .connectionStatusDidChange)) { connectionStatusDidChange($0) }
            .onReceive(center.publisher(for: .trialDidChange)) { _ in trialTick() }
            .onReceive(center.publisher(for: .officeHoursDidChange)) { _ in
                officeHoursTick()
                refreshUnreadCounts()
                laterTick()   // held sends may go now
            }
            .onChange(of: searchText) { _, _ in
                // Search results are a list: back to the mailbox to show them.
                if isSearching { closeMessage() }
                scheduleSearch()
            }
            .modifier(OrganizingNotifications(view: self))
            .onReceive(center.publisher(for: .junkListsDidChange)) { _ in
                reloadLeftLists()
                reloadMarkedSenders()
            }
            .onReceive(center.publisher(for: .serverSearchProgress)) { note in
                if isSearchingServer, let text = note.userInfo?["status"] as? String { status = text }
            }
            // Opened attachments' temporary copies don't outlast the app.
            .onReceive(center.publisher(for: NSApplication.willTerminateNotification)) { _ in
                AttachmentFiles.removeTemporaryCopies()
            }
    }
}

/// News about saved searches, rules, labels, bundles, and the junk filter's learning: split
/// from `withNotifications`, whose chain grew too long for the type checker.
struct OrganizingNotifications: ViewModifier {
    let view: ContentView

    func body(content: Content) -> some View {
        let center = NotificationCenter.default
        return content
            .onReceive(center.publisher(for: .savedSearchesDidChange)) { _ in
                view.savedSearches = SavedSearches.all
                WidgetFeed.update()
            }
            .onReceive(center.publisher(for: .rulesDidChange)) { _ in view.rulesDidChange() }
            .onReceive(center.publisher(for: .labelsDidChange)) { _ in
                view.mailLabels = MailLabels.all
                view.rulesDidChange()   // a labeling rule's keyword goes into Sieve scripts
                view.bundlesDidChange()   // a label bundle's name or color
            }
            .onReceive(center.publisher(for: .bundlesDidChange)) { _ in view.bundlesDidChange() }
            .onReceive(center.publisher(for: .gmailCategoriesDidChange)) { _ in view.gmailCategoriesVersion += 1 }
            .onReceive(center.publisher(for: .learnJunkNow)) { _ in view.learnJunkNow() }
            .onReceive(center.publisher(for: .labelRenamed)) { view.labelRenamed($0) }
            .onReceive(center.publisher(for: .applyRulesNow)) { view.applyRulesNow($0) }
            // Where you are, for next launch (LastPlace).
            .onChange(of: view.lastPlace) { _, place in LastPlace.save(place) }
    }
}

extension ContentView {

    /// The alerts and sheets the window can show.
    func withDialogs<Content: View>(_ content: Content) -> some View {
        content
            .alert("Open this link?", isPresented: isShowingLinkAlert, presenting: pendingLink) { url in
                Button("Open") { NSWorkspace.shared.open(url) }
                Button("Open, and Don't Ask Again") {
                    askBeforeOpeningLinks = false   // can be turned back on in Settings
                    NSWorkspace.shared.open(url)
                }
                Button("Cancel", role: .cancel) {}
            } message: { url in
                Text(LinkSafety.explanation(of: url))
            }
            .alert(pendingTriage?.question ?? "", isPresented: isShowingTriageAlert, presenting: pendingTriage) { triage in
                // Return confirms, Esc cancels.
                Button(triage.confirmLabel, role: triage.isDestructive ? .destructive : nil) {
                    perform(triage.kind, triage.ids)
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            }
            .alert("Check for mail early?", isPresented: isShowingEarlyCheck, presenting: pendingEarlyCheck) { check in
                Button("Check Now") { checkEarly(check) }
                    .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } message: { check in
                Text(check.message)
            }
            // Compose fills the window (Screens.swift).
            .onChange(of: draft?.id) { _, id in
                guard id != nil, let draft else { return }
                self.draft = nil
                startComposing(draft)
            }
            .sheet(item: $folderPicker) { purpose in
                folderPickerSheet(for: purpose)
            }
    }

    /// Snooze's time picker, and the list of scheduled and snoozed mail.
    func withLaterDialogs<Content: View>(_ content: Content) -> some View {
        content
            .sheet(item: $pendingSnooze) { pending in
                LaterPicker(title: snoozeTitle(pending), confirmLabel: "Snooze") { date in
                    snooze(pending.ids, until: date)
                }
            }
            .sheet(isPresented: $isShowingLater) {
                LaterListView(accounts: accounts, actions: laterListActions)
            }
            .sheet(isPresented: $isShowingCleaner) {
                CleanerView(accounts: accounts, accountID: isAllInboxes ? nil : accountID, actions: cleanerActions)
            }
            .sheet(item: $pendingLabeling) { pending in
                LabelPicker(title: pending.ids.count == 1 ? String(localized: "Label this message:") : String(localized: "Label \(pending.ids.count) messages:"),
                            labels: mailLabels, total: pending.ids.count,
                            count: { labelCount($0, on: pending.ids) },
                            onSet: { setLabel($0, on: $1, ids: pending.ids) },
                            onCreate: { createLabel($0, on: pending.ids) })
            }
            .sheet(item: $pendingBundling) { pending in
                BundlePicker(senders: pending.senders,
                             choices: bundleSettings.usable(labels: mailLabels).map { bundle in
                                 let shown = bundleInfo(bundle)
                                 return BundleChoice(bundle: bundle, name: shown.name, symbol: shown.symbol, color: shown.color)
                             },
                             current: currentBundle(of: pending),
                             isOn: bundleSettings.isOn,
                             onChoose: { teachBundle($0, senders: pending.senders) })
            }
            .sheet(isPresented: $isShowingAdvancedSearch) {
                AdvancedSearchView(text: searchText) { text in
                    searchText = text
                    leaveSearchField()
                }
            }
            .sheet(item: $editingSavedSearch) { edit in
                SaveSearchView(edit: edit, accounts: accounts,
                               onSave: { savedSearchSaved($0) }, onDelete: { savedSearchDeleted($0) })
            }
            .sheet(item: $pendingExport) { request in
                ExportSheet(request: request) { format, everything in
                    startExport(request, format: format, everything: everything)
                }
            }
            .sheet(item: $addingPeople) { adding in
                AddToAddressBookSheet(adding: adding) { result in
                    addingPeople = nil
                    if let result { status = result }
                }
            }
            .sheet(item: $makingNickname) { making in
                MakeNicknameSheet(making: making) { result in
                    makingNickname = nil
                    if let result { status = result }
                }
            }
    }

    var moveTitle: String {
        moveTargets.count > 1 ? String(localized: "Move \(moveTargets.count) messages to folder:") : String(localized: "Move message to folder:")
    }

    var isShowingLinkAlert: Binding<Bool> {
        Binding(get: { pendingLink != nil }, set: { if !$0 { pendingLink = nil } })
    }

    var isShowingEarlyCheck: Binding<Bool> {
        Binding(get: { pendingEarlyCheck != nil }, set: { if !$0 { pendingEarlyCheck = nil } })
    }

    var isShowingTriageAlert: Binding<Bool> {
        Binding(get: { pendingTriage != nil }, set: { if !$0 { pendingTriage = nil } })
    }

    @ViewBuilder
    func folderPickerSheet(for purpose: FolderPickerPurpose) -> some View {
        switch purpose {
        case .open:
            // Lists every account's folders; choosing one in another account switches to it.
            FolderPicker(title: String(localized: "Go to folder:"), accountID: accountID, includeOtherAccounts: true,
                         savedSearches: visibleSavedSearches.map { FolderPicker.SavedSearchRow(id: $0.id, name: $0.name, place: accounts.count > 1 ? savedSearchPlace($0) : "") },
                         onSavedSearch: { openSavedSearch(id: $0) },
                         labels: mailLabels, onLabel: { showLabel($0) }) { account, folder in
                switchAccount(to: account, folder: folder)
            }
        case .move:
            // Moving stays within the messages' own account.
            FolderPicker(title: moveTitle, accountID: moveTargets.first?.account ?? accountID) { _, folder in
                request(.move(folder), moveTargets)
            }
        }
    }

    // MARK: - Notifications

    /// An account was edited in Settings: it reconnects with its new settings, and if it's on
    /// screen (or in All Inboxes) the list starts again.
    func accountDidChange(_ note: Notification) {
        guard let changed = note.userInfo?["account"] as? UUID else { return }
        accounts = shownAccounts
        MailSession.forAccount(changed).restart()
        if changed == accountID && !isAllInboxes {
            Task { await start() }
        } else {
            Task { await syncInboxInBackground(changed, showing: isAllInboxes) }
        }
    }

    /// Accounts were added, removed, or renamed. Removed accounts' connections close; new ones
    /// connect. If the one on screen was removed, the first remaining account takes its place.
    func accountListDidChange() {
        accounts = shownAccounts
        MailSession.closeRemovedAccounts()
        connectBackgroundAccounts()
        if Accounts.currentID != accountID {
            Task { await start() }
        } else if isAllInboxes {
            Task { await refresh() }
        }
    }

    /// The server announced new mail or other changes in a folder of one of the accounts.
    func mailboxDidChange(_ note: Notification) {
        guard let folderID = note.userInfo?["folder"] as? [UInt8] else { return }
        let account = note.userInfo?["account"] as? UUID ?? accountID
        if isAllInboxes {
            if folderID == Folder.inbox.id { Task { await syncInboxInBackground(account, showing: true) } }
        } else if account == accountID {
            if folderID == currentFolder.id { Task { await refresh() } }
        } else if folderID == Folder.inbox.id {
            // Another account's inbox: keep its cache (and unread count) up to date quietly.
            Task { await syncInboxInBackground(account) }
        }
    }

    func connectionStatusDidChange(_ note: Notification) {
        let account = note.userInfo?["account"] as? UUID ?? accountID
        let status = note.userInfo?["status"] as? String ?? ""
        let wasConnected = connectionStatuses[account] == "Connected"
        connectionStatuses[account] = status
        let detail = note.userInfo?["detail"] as? String ?? ""
        connectionDetails[account] = detail
        if detail.contains("sign in again"), notice?.text != detail {
            postNotice(detail, account: account)
        }
        // Back online: catch up on anything missed, which also clears old error messages
        // (and notices about being offline).
        guard status == "Connected", !wasConnected else { return }
        if let notice, notice.account == account, notice.clearsWhenConnected { self.notice = nil }
        if account == accountID && !isAllInboxes {
            Task { await refresh() }
        } else {
            Task { await syncInboxInBackground(account, showing: isAllInboxes) }
        }
    }

    /// The connection status shown at the right of the status line: the account on screen's,
    /// or in All Inboxes, "Connected" if every account is, else how many are offline.
    var connectionStatus: String {
        guard isAllInboxes else { return connectionStatuses[accountID] ?? "" }
        let offline = accounts.filter { connectionStatuses[$0.id] == "Offline" }
        if offline.isEmpty { return accounts.allSatisfy { connectionStatuses[$0.id] == "Connected" } ? "Connected" : "" }
        return offline.count == accounts.count ? "Offline" : String(localized: "\(offline.count) offline")
    }

    /// The status as shown: "Connected" and "Offline" are kept in English, since code compares
    /// them, and translated only here.
    static func shownConnectionStatus(_ status: String) -> String {
        switch status {
        case "Connected": String(localized: "Connected", comment: "Connection to the mail server")
        case "Offline": String(localized: "Offline", comment: "Connection to the mail server")
        default: status
        }
    }

    var connectionDetail: String {
        guard isAllInboxes else { return connectionDetails[accountID] ?? "" }
        return accounts.compactMap { account in
            connectionDetails[account.id].map { "\(account.label): \($0)" }
        }.joined(separator: "\n")
    }

    // MARK: - Index

    var messageIndex: some View {
        VStack(spacing: 0) {
            // Where you are: folder, account, its color (LocationBar.swift).
            LocationBar(place: locationPlace, officeHours: officeHoursLine, trial: trialState, notice: notice,
                        noticeAccount: noticeAccountLabel, onDismissNotice: { notice = nil })
            Brand.rule.frame(height: 1)
            columnHeader
            Brand.rule.frame(height: 1)
            messageList
                // Load Older at work, wherever the list is scrolled to (OlderMail.swift).
                .overlay(alignment: .bottom) {
                    if exportProgress != nil {
                        exportBanner
                    } else if isLoadingOlder {
                        loadingOlderBanner
                    }
                }
        }
    }

    var messageList: some View {
        messageListRows
            // Labs: an empty inbox says so (Labs.swift).
            .overlay { if showsInboxZero { inboxZeroView } }
            .overlay { if isOpeningFolder && messages.isEmpty { FolderLoadingNote(name: isAllInboxes ? String(localized: "All Inboxes") : currentAccount?.title(for: currentFolder) ?? currentFolder.displayName) } }
    }

    var messageListRows: some View {
        // Drawn by hand (rather than with a List) so the cursor, selection, and open message
        // can have their own colors, and the keys are ours to define.
        // Worked out once per redraw, not once per row.
        let columns = shownColumns
        let widths = columnWidths
        let date = dateColumn
        // Each row's right-click menu and accessibility actions, shared by every row (RowCommands).
        let commands = RowCommands(view: self)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(messages) { message in
                        IndexRow(message: message, style: rowStyle(for: message.id),
                                 folderName: isSearching ? folderTitle(message.folder, account: message.account) : nil,
                                 leftListDate: leftListDate(for: message),
                                 thread: threadRows[message.id],
                                 onToggleThread: { toggleThread($0) },
                                 accountBadge: accountBadge(for: message),
                                 recipients: shownRecipients(for: message),
                                 columns: columns,
                                 widths: widths,
                                 dateColumn: date,
                                 labels: labelChips(for: message),
                                 textSize: listTextSize)
                            .contentShape(Rectangle())
                            .onTapGesture { click(message.id) }
                            .contextMenu { commands.menu(for: message) }
                            .modifier(RowAccessibilityActions(commands: commands, message: message, thread: threadRows[message.id]))
                            .accessibilityFocused($voiceOverRow, equals: message.id)
                            .id(message.id)
                    }
                    // Older mail still on the server (OlderMail.swift).
                    if showsLoadOlderRow {
                        loadOlderRow
                    }
                }
            }
            // A Tab stop: the cursor row shows where the keyboard is, so no focus ring around it all.
            .focusable()
            .focused($listHasFocus)
            .focusEffectDisabled()
            .onChange(of: listHasFocus) { _, now in if now { followCursorWithVoiceOver(selectedID) } }
            // Keep the cursor on screen as it moves.
            .onChange(of: selectedID) { _, id in
                if let id { proxy.scrollTo(id, anchor: scrollAnchor) }
                scrollAnchor = nil
            }
        }
        // (The list's own height, without the location bar, for Page Up and Page Down.)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            indexHeight = size.height
            indexWidth = size.width
        }
        .background(Brand.paper)
    }

    /// What the right-click menu says when it acts on a selection of several messages.
    struct RowMenuState {
        let ids: [MessageSummary.ID]
        let markRead: Bool
        let flag: Bool
        let allDrafts: Bool

        /// One pass over the rows (selected rows are always rows of the list).
        init(selection view: ContentView) {
            let rows = view.messages.filter { view.selection.contains($0.id) }
            ids = rows.map(\.id)
            markRead = rows.contains { !$0.isSeen }
            flag = rows.contains { !$0.isFlagged }
            allDrafts = rows.allSatisfy { view.isDraft($0.id) }
        }

        /// A single row, from its own summary.
        init(row message: MessageSummary, view: ContentView) {
            ids = [message.id]
            markRead = !message.isSeen
            flag = !message.isFlagged
            allDrafts = view.isDraft(message.id)
        }
    }

    // MARK: - Commands

    /// Pine-style: a status line, then two rows of single-key commands.
    /// The command bar's two rows as keys and names only (CommandBarMeasure), for measuring how
    /// wide they are with their names.
    var commandBarMeasure: some View {
        CommandBarMeasure(isReading: isReading, selectedIsDraft: selectedIsDraft, manyAccounts: accounts.count > 1,
                          isAllInboxes: isAllInboxes, canUnsubscribe: canUnsubscribe, junkLabel: junkCommandLabel)
    }

    /// The command bar shows its commands' names when they fit beside their keys.
    var showsCommandNames: Bool {
        commandBarWidth == 0 || commandNamesWidth <= commandBarWidth - 24
    }

    var commandBar: some View {
        let noTargets = targets.isEmpty
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let pendingSend {
                    // Undo Send countdown.
                    Text("Sending \u{201C}\(pendingSend.subject)\u{201D} in \(pendingSend.secondsLeft)s")
                        .lineLimit(1)
                    Button("Undo (⌘Z)") { undoSend() }
                        .buttonStyle(.bordered)
                        .help("Don't send; reopen the message for editing (⌘Z)")
                } else {
                    Text(selection.count > 1 ? String(localized: "\(selection.count) messages selected  ·  Esc to clear") : status)
                        .lineLimit(1)
                    if isSearching && selection.count < 2 {
                        Button(isSearchingServer ? "Searching the server…" : "Search the Server (⇧⏎)") {
                            Task { await searchServer() }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isSearchingServer)
                        .help("Ask the mail server for matches that aren't saved on this Mac yet, such as older mail (⇧Return)")
                        Button(shownSavedSearch == nil ? "Save Search…" : "Edit Saved Search…") { saveSearch() }
                            .buttonStyle(.bordered)
                            .disabled(!canSaveSearch)
                            .help(shownSavedSearch == nil
                                  ? "Keep this search, so it's in the folder list (l) and the Mailbox menu (⌥⌘S)"
                                  : "Rename this saved search, change what it looks for, or delete it")
                    }
                }
                Spacer()
                // Hover for the reason.
                Text(Self.shownConnectionStatus(connectionStatus))
                    .foregroundStyle(connectionStatus.hasSuffix("ffline") ? Brand.danger : Color.secondary)
                    .help(connectionDetail.isEmpty ? String(localized: "Connection to the mail server") : connectionDetail)
            }
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 2) {
                GridRow {
                    CommandButton(key: "p", String(localized: "Prev")) { step(by: -1) }
                        .keyboardShortcut("p", modifiers: [])
                        .help(isReading ? "Open the previous message (p, ⌘[)" : "Move to the previous message (p, ⌘[)")
                    CommandButton(key: "n", String(localized: "Next")) { step(by: 1) }
                        .keyboardShortcut("n", modifiers: [])
                        .help(isReading ? "Open the next message (n, ⌘])" : "Move to the next message (n, ⌘])")
                    if isReading {
                        // (Esc itself is one of the keyboard-only commands.)
                        CommandButton(key: "Esc", String(localized: "Mailbox")) { closeMessage() }
                            .help("Back to the message list (Esc)")
                    } else {
                        CommandButton(key: "⏎", selectedIsDraft ? "Edit" : "Open") { openHighlighted() }
                            .keyboardShortcut(.return, modifiers: [])
                            .help(selectedIsDraft
                                  ? "Open the highlighted draft in a compose window (Return, e, ⌘O)"
                                  : "Open the highlighted message (Return, ⌘O)")
                            .disabled(selectedID == nil)
                    }
                    CommandButton(key: "r", "Reply") { reply() }
                        .keyboardShortcut("r", modifiers: [])
                        .help("Reply to the open or highlighted message (r, ⌘R)")
                        .disabled(openMessage == nil && selectedID == nil)
                    CommandButton(key: "f", "Forward") { forward() }
                        .keyboardShortcut("f", modifiers: [])
                        .help("Forward the open or highlighted message, with its attachments (f, ⇧⌘F)")
                        .disabled(!canForward)
                    CommandButton(key: "b", "Redirect") { redirect() }
                        .keyboardShortcut("b", modifiers: [])
                        .help("Redirect: pass the message on unchanged, still from its sender (b, ⇧⌘E)")
                        .disabled(!canRedirect)
                    CommandButton(key: "c", "Compose") { compose() }
                        .keyboardShortcut("c", modifiers: [])
                        .help("Write a new message (c, ⌘N)")
                    CommandButton(key: "g", "Get Mail") { getMail() }
                        .keyboardShortcut("g", modifiers: [])
                        .help("Check for new mail now (g, ⇧⌘N)")
                    CommandButton(key: "q", String(localized: "Address Book")) { showAddressBook() }
                        .keyboardShortcut("q", modifiers: [])
                        .help("Everyone you write to, and your own address book (q, ⌥⌘A)")
                    CommandButton(key: "w", String(localized: "Settings")) { showUtility(.settings) }
                        .keyboardShortcut("w", modifiers: [])
                        .help("Accounts, identities, rules, and everything else (w, ⌘,)")
                    if accounts.count > 1 {
                        CommandButton(key: "i", isAllInboxes ? String(localized: "One Inbox") : String(localized: "All Inboxes")) { toggleAllInboxes() }
                            .keyboardShortcut("i", modifiers: [])
                            .help(isAllInboxes
                                  ? String(localized: "Back to \(currentAccount?.label ?? String(localized: "the account"))\u{2019}s inbox (i, ⌘\(accountShortcutNumber))")
                                  : "Every account's inbox in one list (i, ⌘0)")
                    }
                    // Only while the open message comes from a list that can be left.
                    if canUnsubscribe {
                        CommandButton(key: "k", String(localized: "Unsubscribe")) { requestUnsubscribe() }
                            .keyboardShortcut("k", modifiers: [])
                            .help("Unsubscribe from this message's list; asks first (k, ⇧⌘K)")
                    }
                }
                GridRow {
                    // These act on the selection, or on the highlighted message.
                    CommandButton(key: "a", "Archive") { request(.archive, targets) }
                        .keyboardShortcut("a", modifiers: [])
                        .help("Archive the selected messages (a, ⌃⌘A)")
                        .disabled(noTargets)
                    CommandButton(key: "d", "Delete") { request(.delete, targets) }
                        .keyboardShortcut("d", modifiers: [])
                        .help("Move the selected messages to Trash (d, ⌘⌫)")
                        .disabled(noTargets)
                    CommandButton(key: "s", "Save") {
                        moveTargets = targets
                        folderPicker = .move
                    }
                    .keyboardShortcut("s", modifiers: [])
                    .help("Move the selected messages to a folder (s, ⇧⌘M)")
                    .disabled(noTargets)
                    CommandButton(key: "u", "Read/Unread") { requestToggle(.seen, targets) }
                        .keyboardShortcut("u", modifiers: [])
                        .help("Mark the selected messages read or unread (u, ⇧⌘U)")
                        .disabled(noTargets)
                    CommandButton(key: "*", "Flag") { requestToggle(.flagged, targets) }
                        .keyboardShortcut("*", modifiers: [])
                        .help("Flag or unflag the selected messages (*, ⇧⌘L)")
                        .disabled(noTargets)
                    CommandButton(key: "z", "Snooze") { requestSnooze(targets) }
                        .keyboardShortcut("z", modifiers: [])
                        .help("Hide the selected messages until a time you choose, then bring them back unread (z)")
                        .disabled(!canSnooze)
                    CommandButton(key: "t", "Label") { requestLabels(targets) }
                        .keyboardShortcut("t", modifiers: [])
                        .help("Add or remove labels on the selected messages (t)")
                        .disabled(noTargets)
                    CommandButton(key: "v", String(localized: "Bundle")) { requestBundling(targets) }
                        .keyboardShortcut("v", modifiers: [])
                        .help("Choose the bundle for these senders' mail from now on, or keep it out of bundles (v)")
                        .disabled(noTargets)
                    CommandButton(key: "j", junkCommandLabel) { requestJunk(targets) }
                        .keyboardShortcut("j", modifiers: [])
                        .help(junkCommandMarksJunk(targets)
                              ? "Move the selected messages to Junk, and their senders' future mail too (j, ⇧⌘J)"
                              : "Move the selected messages back to the inbox, and don't treat their senders as junk (j, ⇧⌘J)")
                        .disabled(noTargets)
                    CommandButton(key: "l", "Folders") { folderPicker = .open }
                        .keyboardShortcut("l", modifiers: [])
                        .help(accounts.count > 1
                              ? "Go to another folder or account (l, ⌃⌘O)"
                              : "Go to another folder (l, ⌃⌘O)")
                    CommandButton(key: "o", String(localized: "Older")) { Task { await loadOlder() } }
                        .keyboardShortcut("o", modifiers: [])
                        .help(canLoadOlder
                              ? String(localized: "Load the next \(min(olderOnServer ?? 0, OlderMail.batchSize).formatted()) older messages from the server (o)")
                              : "Load older messages from the server (o); everything in this folder is already here")
                        .disabled(!canLoadOlder)
                }
            }
            // In a window narrower than the rows with their names, only the keys show (their
            // tooltips still say). The rows are measured by a hidden copy, at their natural width.
            .environment(\.commandHintShowsName, showsCommandNames)
            .background(alignment: .leading) {
                commandBarMeasure
                    .fixedSize()
                    .hidden()
                    .accessibilityHidden(true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { commandNamesWidth = $0 }
            }
            // Letters typed in the search field go into the field, not to these commands.
            .disabled(searchFieldFocused)
            // View ▸ Show Command Bar: hidden, the rows take no room but their keys still work.
            .frame(height: showCommandBar ? nil : 0)
            .opacity(showCommandBar ? 1 : 0)
            .clipped()
            .accessibilityHidden(!showCommandBar)
        }
        // Keep single-key commands from firing while a sheet or alert is up.
        .disabled(isBusy)
        .buttonStyle(.plain)
        .font(Brand.mono(.body))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { commandBarWidth = $0 }
        .background(Brand.paperSunken)
        .overlay(alignment: .top) { Brand.rule.frame(height: 1) }
    }

    /// Keys with no button of their own: arrows, ⌘A, and Esc. (⇧↑ and ⇧↓ are handled by
    /// the key watcher below, since the scroll view would otherwise take them.)
    /// (Invisible buttons, so the keys work wherever the focus is.)
    var keyboardOnlyCommands: some View {
        Group {
            // ↑ and ↓ move the cursor without opening anything (Return opens). Reading a
            // message, they scroll it instead (the key watcher, handleListKey), and ⌘A selects its text.
            Group {
                Button("") { moveCursor(by: -1) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                Button("") { moveCursor(by: 1) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                Button("") { selectAll() }
                    .keyboardShortcut("a", modifiers: .command)
            }
            .disabled(isReading)
            Button("") { escape() }
                .keyboardShortcut(.escape, modifiers: [])
            Button("") { searchBox.focus() }
                .keyboardShortcut("/", modifiers: [])
            Button("") { Task { await searchServer() } }
                .keyboardShortcut(.return, modifiers: .shift)
                .disabled(!isSearching || isSearchingServer)
            Button("") { editDraft(selectedID) }
                .keyboardShortcut("e", modifiers: [])
                .disabled(!selectedIsDraft)
            // The open message's bars: HTML / plain text, images, unsubscribe.
            Button("") { toggleReaderHTML() }
                .keyboardShortcut("h", modifiers: [])
                .disabled(!canToggleReaderHTML)
            Button("") { loadReaderImages() }
                .keyboardShortcut("m", modifiers: [])
                .disabled(!canLoadReaderImages)
        }
        .opacity(0)
        // Paused while typing in the search field, and on screens with keys of their own.
        .disabled(isBusy || searchFieldFocused || isAwayFromMail)
    }

    @ToolbarContentBuilder
    var toolbarContent: some ToolbarContent {
        // Every screen but the mailbox: a way back with the mouse, at the left as in Finder.
        if screen != .mailbox {
            ToolbarItem(placement: .navigation) {
                Button { goBack() } label: {
                    Label(backTitle, systemImage: "chevron.backward")
                }
                .help(backHelp)
            }
        }
        // Compose, Settings, and the Address Book have their own; the mailbox's would act on
        // the list behind them.
        if !isAwayFromMail {
            mailboxToolbar
        }
    }

    /// The toolbar's back button: what Esc does on each screen (Compose asks about the draft
    /// first), so Settings or the Address Book opened over a message go back to that message.
    func goBack() {
        if utility != nil {
            closeUtility()
        } else if let composing {
            composing.model.closeRequests += 1
        } else {
            closeMessage()
        }
    }

    /// Where the back button goes: the open message, from a screen shown over it, else the mailbox.
    private var backGoesToMessage: Bool { isAwayFromMail && openedID != nil }

    var backTitle: String {
        if isComposingBehind { return composeTitle.isEmpty ? String(localized: "New Message") : composeTitle }
        return backGoesToMessage ? String(localized: "Message") : String(localized: "Mailbox")
    }

    var backHelp: String {
        if isComposingBehind { return String(localized: "Back to the message you're writing (Esc)") }
        if isComposing { return String(localized: "Close this message and go back (Esc)") }
        return backGoesToMessage
            ? String(localized: "Back to the message (Esc)")
            : String(localized: "Back to the mailbox (Esc)")
    }

    @ToolbarContentBuilder
    var mailboxToolbar: some ToolbarContent {
        // Which account is on screen, and a quick way to switch (also ⌘1…⌘9).
        if accounts.count > 1 {
            ToolbarItem(placement: .navigation) {
                accountMenu
            }
        }
        ToolbarItem(placement: .primaryAction) {
            searchField
        }
        ToolbarItem(placement: .primaryAction) {
            Button { isShowingAdvancedSearch = true } label: {
                Label("Advanced Search", systemImage: "line.3.horizontal.decrease.circle")
            }
            .help("Search by sender, dates, attachments, and more (⇧⌥⌘F)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { getMail() } label: {
                Label("Get Mail", systemImage: "tray.and.arrow.down")
            }
            .help("Get new mail (g, ⇧⌘N)")
            Button { compose() } label: {
                Label("Compose", systemImage: "square.and.pencil")
            }
            .help("New message (c, ⌘N)")
            Button { folderPicker = .open } label: {
                Label("Folders", systemImage: "tray.2")
            }
            .help("Go to a folder (l, ⌃⌘O)")
            Button { showAddressBook() } label: {
                Label("Address Book", systemImage: "person.crop.rectangle.stack")
            }
            .help("Open the Address Book (q, ⌥⌘A)")
            Button { showUtility(.settings) } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Open Settings (w, ⌘,)")
        }
    }

    /// The menu bar's commands, or none while a sheet or alert is up.
    /// The menu bar acts on this window only while it's the key window (not Backup, say), and
    /// not in Compose, Settings, or the Address Book: ⌘⌫ and the rest are theirs then, not the list's.
    var activeMenuCommands: MailCommands? {
        isBusy || isAwayFromMail || !isMainWindowKey ? nil : menuCommands
    }

    /// What the menu bar can do in this window.
    var menuCommands: MailCommands {
        MailCommands(
            targetCount: targets.count,
            canOpen: selectedID != nil,
            canReply: openMessage != nil || selectedID != nil,
            canForward: canForward,
            canRedirect: canRedirect,
            canUnsubscribe: canUnsubscribe,
            showsConversations: showConversations,
            junkLabel: junkCommandLabel,
            junkMarks: junkCommandMarksJunk(targets),
            accounts: accounts.map { MailCommands.AccountChoice(id: $0.id, label: menuLabel(for: $0)) },
            currentAccountID: isAllInboxes ? nil : accountID,
            compose: { compose() },
            getMail: { getMail() },
            goToFolder: { folderPicker = .open },
            search: { searchBox.focus() },
            advancedSearch: { isShowingAdvancedSearch = true },
            canLoadOlder: canLoadOlder,
            loadOlder: { Task { await loadOlder() } },
            showLater: { isShowingLater = true },
            showCleaner: { isShowingCleaner = true },
            savedSearches: visibleSavedSearches.map { MailCommands.SearchChoice(id: $0.id, label: $0.name) },
            currentSavedSearchID: shownSavedSearch?.id,
            openSavedSearch: { openSavedSearch(id: $0) },
            canSaveSearch: canSaveSearch,
            saveSearch: { saveSearch() },
            canEditSavedSearch: shownSavedSearch != nil,
            editSavedSearch: { editShownSavedSearch() },
            switchAccount: { switchAccount(to: $0) },
            isAllInboxes: isAllInboxes,
            allInboxes: { showAllInboxes() },
            open: { openHighlighted() },
            canCloseMessage: isReading,
            closeMessage: { closeMessage() },
            reply: { reply() },
            canReplyToList: openMessage.flatMap { MailingList.postingAddress($0.listPost) } != nil,
            replyToList: { replyToList() },
            forward: { forward() },
            redirect: { redirect() },
            unsubscribe: { requestUnsubscribe() },
            canToggleHTML: canToggleReaderHTML,
            htmlLabel: readerShowsHTML ? "Show Plain Text" : "Show HTML",
            toggleHTML: { toggleReaderHTML() },
            canLoadImages: canLoadReaderImages,
            loadImages: { loadReaderImages() },
            junk: { requestJunk(targets) },
            archive: { request(.archive, targets) },
            delete: { request(.delete, targets) },
            move: {
                moveTargets = targets
                folderPicker = .move
            },
            canSnooze: canSnooze,
            snooze: { requestSnooze(targets) },
            label: { requestLabels(targets) },
            bundle: { requestBundling(targets) },
            toggleRead: { requestToggle(.seen, targets) },
            toggleFlag: { requestToggle(.flagged, targets) },
            next: { step(by: 1) },
            previous: { step(by: -1) },
            selectAll: { selectAll() },
            toggleConversations: { toggleConversations() },
            canExpandConversation: groupsRows && selectedID.flatMap { threadRows[$0] }?.isCollapsed == true,
            canCollapseConversation: groupsRows && selectedID.flatMap { threadRows[$0] }.map { !$0.isCollapsed && !$0.isLone } == true,
            expandConversation: { expandThread() },
            collapseConversation: { collapseThread() },
            collapseAllConversations: { collapseAllThreads() },
            canExportFolder: !isAllInboxes && !isSearching && exportProgress == nil,
            exportFolder: { requestExportFolder() },
            canExportMessages: !targets.isEmpty && exportProgress == nil,
            exportMessages: { requestExportMessages() },
            canAddToAddressBook: openMessage != nil,
            addToAddressBook: { addPeopleFromOpenMessage() },
            canMakeNickname: openMessage != nil,
            makeNickname: { makeNicknameFromOpenMessage() }
        )
    }

    /// The buttons on the open message act on that message.
    var readerActions: ReaderActions {
        let summary = self.summary(openedID)
        let ids = openedID.map { [$0] } ?? []
        return ReaderActions(
            isSeen: summary?.isSeen ?? true,
            isFlagged: summary?.isFlagged ?? false,
            isDraft: openedID.map(isDraft) ?? false,
            isOwnMail: openedID.map { isOwnMail($0.folder, account: $0.account) } ?? false,
            editDraft: { editDraft(openedID) },
            listStatus: listStatus,
            unsubscribe: { requestUnsubscribe() },
            archiveFromSender: { archiveFromOpenSender() },
            forgetLeftList: { forgetLeftList() },
            isInJunk: openedID.map(isInJunk) ?? false,
            junk: { request(.junk(junkCommandMarksJunk(ids)), ids, wholeThreads: false) },
            reachedEnd: { markReadToEnd() },
            reply: { reply() },
            forward: { forward() },
            // The open message only, even if its conversation is collapsed.
            archive: { request(.archive, ids, wholeThreads: false) },
            delete: { request(.delete, ids, wholeThreads: false) },
            toggleRead: { requestToggle(.seen, ids, wholeThreads: false) },
            toggleFlag: { requestToggle(.flagged, ids, wholeThreads: false) },
            move: {
                moveTargets = ids
                folderPicker = .move
            },
            snooze: { requestSnooze(ids, wholeThreads: false) },
            canSnooze: openedID.map { !isDraft($0) } ?? false,
            label: { requestLabels(ids) },
            accountID: openedID?.account,
            startDraft: { draft = $0 },
            writeTo: { address in draft = Draft(accountID: openedID?.account ?? accountID, to: address) },
            findMailFrom: { address in findMail(from: address) },
            addPeople: { addPeopleFromOpenMessage() },
            makeNickname: { makeNicknameFromOpenMessage() },
            tags: openMessageTags,
            account: openMessageAccount
        )
    }

    /// Sender details' Find Their Mail: a search for mail from the address, where the window
    /// is looking (this account, or every account in All Inboxes).
    func findMail(from address: String) {
        closeMessage()
        searchText = "from:" + address
        leaveSearchField()
        windowHolder.window?.makeKeyAndOrderFront(nil)
    }

    /// Message ▸ Add to Address Book…: the open message's sender and recipients to choose from.
    func addPeopleFromOpenMessage() {
        guard let openMessage else { return }
        addingPeople = AddingPeople(message: openMessage)
    }

    /// Message ▸ Make Nickname…: the open message's sender (ticked) and recipients.
    func makeNicknameFromOpenMessage() {
        guard let openMessage else { return }
        makingNickname = MakingNickname(message: openMessage)
    }

    /// A new message, from the account on screen (changeable in Compose). In All
    /// Inboxes, from the account of the highlighted message.
    func compose() {
        draft = Draft(accountID: isAllInboxes ? (selectedID?.account ?? accountID) : accountID)
    }

    // MARK: - Undo Send

    /// Holds a message for the Undo Send delay, counting down in the status line, then sends it
    /// (or, if office hours holds sends and the account is closed, keeps it for the next check).
    func queueSend(_ message: Draft) {
        // Sent now, so it's no longer on any schedule (a scheduled draft reopened and sent).
        if let id = message.messageID { SendLater.remove(SendLater.key(id)) }
        // Labs, Send & Archive: the message it answers is archived now, undoably, as with a.
        if message.archivesOriginal, let original = message.replyingTo, specialFoldersKnown(for: [original]) {
            perform(.archive, [original])
        }
        // Into Drafts first, so quitting during the countdown (or a failed send) loses nothing.
        // The copy is deleted once the message has gone out.
        var message = message
        message.hasBeenSaved = true
        let toSave = message
        let saving = Task { try? await DraftKeeper.shared.save(toSave) }

        // Only one message waits at a time: one already waiting goes out now.
        if let waiting = pendingSend {
            sendTask?.cancel()
            pendingSend = nil
            removeUndoSend()
            Task { await sendOrHold(waiting.draft) }
        }
        guard undoSendSeconds > 0 else {
            // The copy goes into Drafts before the message goes out, as with a countdown, not
            // at the same time: Gmail mixes up a draft and a sent message with one Message-ID.
            Task {
                await saving.value
                await sendOrHold(message)
            }
            return
        }
        pendingSend = PendingSend(draft: message, secondsLeft: undoSendSeconds)
        registerUndoSend()   // Edit ▸ Undo Send, ⌘Z
        sendTask = Task {
            while let waiting = pendingSend, waiting.secondsLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                pendingSend?.secondsLeft -= 1
            }
            guard !Task.isCancelled, let waiting = pendingSend else { return }
            pendingSend = nil
            removeUndoSend()
            await sendOrHold(waiting.draft)
        }
    }

    /// Takes back the waiting message and reopens it for editing.
    func undoSend() {
        guard let waiting = pendingSend else { return }
        sendTask?.cancel()
        sendTask = nil
        pendingSend = nil
        removeUndoSend()   // (when the status-line button was used rather than ⌘Z)
        // Always back in Compose: after the message being written, if there is one.
        startComposing(waiting.draft, waitIfBusy: true)
        if !isComposing || composing?.draft.id == waiting.draft.id {
            status = String(localized: "Not sent. The message is open again.")
        }
    }

    /// Actually sends, from the draft's own account. If sending fails, the message is kept and
    /// the bar at the top of the window says so until it goes (FailedSends.swift); it doesn't
    /// reopen in Compose.
    func deliver(_ message: Draft) async {
        status = String(localized: "Sending…")
        do {
            try await Outbox.send(message)
            FailedSends.shared.remove(message)
            noteRecipients(of: message)
            discardDraftCopy(of: message)
            if accounts.count > 1, let account = accounts.first(where: { $0.id == message.accountID }) {
                status = String(localized: "Sent from \(account.label).")
            } else {
                status = String(localized: "Sent.")
            }
            await refresh()
        } catch let error as OutboxError {
            if case .sentButNotSaved = error {
                FailedSends.shared.remove(message)
                discardDraftCopy(of: message)
                status = error.description   // it did go out; only the Sent copy failed
            } else {
                sendFailed(message, reason: error.description)
            }
        } catch {
            sendFailed(message, reason: friendlyDescription(of: error))
        }
    }

    /// Remembers whom a message went to (with the names as typed), so they're suggested next
    /// time straight away. (Counting happens when the copy in Sent syncs.)
    func noteRecipients(of message: Draft) {
        let now = Date.now.timeIntervalSince1970
        let people = MessageComposer.splitAddressList(message.to + "," + message.cc).map(MessageComposer.parseAddress)
        let entries: [(address: String, name: String, sent: Int, received: Int, date: Double)] = people
            .filter { $0.address.contains("@") }
            .map { (address: $0.address.lowercased(), name: $0.name, sent: 0, received: 0, date: now) }
        MailStore.forAccount(message.accountID).noteCorrespondents(entries)
    }

    /// Deletes a sent message's copy in Drafts. (If that fails, the copy stays, which is the
    /// safe way round; it can be deleted from Drafts like any message.)
    func discardDraftCopy(of message: Draft) {
        Task {
            do {
                try await DraftKeeper.shared.delete(message, sent: true)
            } catch {
                print("Couldn't remove the sent message from Drafts: \(error)")
            }
            await refresh()
        }
    }

    // MARK: - Drafts folder

    /// Whether a message is in its account's Drafts folder.
    func isDraft(_ id: MessageSummary.ID) -> Bool {
        account(of: id).map { $0.draftsFolder.id == id.folder.id } ?? false
    }

    var selectedIsDraft: Bool {
        selectedID.map(isDraft) ?? false
    }

    /// Return and ⌘O: a highlighted draft opens in Compose; any other message opens in the reader.
    func openHighlighted() {
        if selectedIsDraft {
            editDraft(selectedID)
        } else {
            openRow(selectedID)
        }
    }

    /// Opens a draft in Compose, to keep writing it: the one in the reader if that's it,
    /// otherwise from the cache (or downloaded). A scheduled draft comes off the schedule.
    func editDraft(_ id: MessageSummary.ID?) {
        guard let id, isDraft(id) else { return }
        if id == openedID, let openMessage {
            let opened = MessageComposer.draft(from: openMessage, accountID: id.account)
            unscheduleForEditing(opened)
            draft = opened
            return
        }
        let account = id.account
        Task {
            guard let raw = await loadRaw(id, account: account) else { return }
            let opened = MessageComposer.draft(from: MessageParser.parse(raw), accountID: account)
            unscheduleForEditing(opened)
            draft = opened
        }
    }

    // MARK: - Read to the end

    /// Forward acts on the open message, or the highlighted one if none is open.
    var canForward: Bool {
        openMessage != nil || selectedID != nil
    }

    /// Redirect acts on the open message, or the highlighted one; not on drafts.
    var canRedirect: Bool {
        guard let id = openedID ?? selectedID else { return false }
        return !isDraft(id)
    }

    /// The reader says the end of the open message has been on screen. Saved in the account's
    /// cache by Message-ID, so it holds if the message moves to another folder, and across launches.
    func markReadToEnd() {
        guard let openMessage, let openedID else { return }
        MailStore.forAccount(openedID.account).markReadToEnd(messageID: openMessage.messageID)
    }

    func hasReadToEnd(_ message: ParsedMessage, account: UUID) -> Bool {
        MailStore.forAccount(account).hasReadToEnd(messageID: message.messageID)
    }

    // MARK: - Shift-arrow selection

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Key events arrive on the main thread.
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated { handleListKey(event) }
            return handled ? nil : event   // nil: used up, the scroll view never sees it
        }
    }

    func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// ⇧↑ and ⇧↓ in this window grow or shrink the selection, unless you're selecting text
    /// in a message (where Shift-arrows should extend the text selection, as usual).
    ///
    /// Page Down and Page Up (Fn+↓ and Fn+↑ on a Mac keyboard) move the cursor a screenful,
    /// and with Shift grow the selection a screenful. They're handled here too, because the
    /// scroll view would otherwise use them to scroll without moving the cursor. Typing in the
    /// search field, or in a message's text (where they scroll the message), is left alone.
    ///
    /// Space reads on (mutt / Thunderbird): it scrolls the open message, and at its end opens the
    /// next unread one; ⇧Space scrolls back. → and ← expand and collapse the conversation under
    /// the cursor, and \ collapses them all. These work wherever the keyboard is in the window,
    /// except while typing.
    ///
    /// Reading a message (it fills the window), ↑ and ↓ scroll it a line, Page Up and Page Down a
    /// page, and Home and End to its top and bottom.
    func handleListKey(_ event: NSEvent) -> Bool {
        guard let window = event.window, window === windowHolder.window, !isBusy, !isAwayFromMail,
              !searchFieldFocused, !isEditableText(window.firstResponder) else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        let shift = modifiers == .shift
        reclaimKeyboard(for: event, in: window)
        if event.keyCode == 49 {  // Space / ⇧Space
            readOn(backward: shift)
            return true
        }
        if isReading {
            guard !shift else { return false }   // (extends a text selection in the message)
            let amount: ReaderScroller.Amount
            switch event.keyCode {
            case 126: amount = .line(-1)   // ↑
            case 125: amount = .line(1)    // ↓
            case 116: amount = .page(-1)   // Page Up (Fn+↑)
            case 121: amount = .page(1)    // Page Down (Fn+↓)
            case 115: amount = .end(-1)    // Home (Fn+←)
            case 119: amount = .end(1)     // End (Fn+→)
            default: return false
            }
            let scroller = readerScroller
            Task { _ = await scroller.scroll?(amount) }
            return true
        }
        switch event.keyCode {
        case 124 where !shift:  // →
            guard groupsRows else { return false }
            expandThread()
            return true
        case 123 where !shift:  // ←
            guard groupsRows else { return false }
            collapseThread()
            return true
        case 42 where !shift:   // \
            guard groupsRows else { return false }
            collapseAllThreads()
            return true
        default:
            break
        }
        // The rest move through the list, so not when the keyboard is in a message's text.
        guard !isInMessageText(window.firstResponder) else { return false }
        switch event.keyCode {
        case 126 where shift:   // ⇧↑
            extendSelection(by: -1)
        case 125 where shift:   // ⇧↓
            extendSelection(by: 1)
        case 121:               // Page Down (Fn+↓)
            page(by: 1, extending: shift)
        case 116:               // Page Up (Fn+↑)
            page(by: -1, extending: shift)
        case 115:               // Home (Fn+←)
            jump(toEnd: false, extending: shift)
        case 119:               // End (Fn+→)
            jump(toEnd: true, extending: shift)
        default:
            return false
        }
        return true
    }

    /// A single key pressed while the keyboard is somewhere that has no use for it (a message's
    /// text, or nowhere, as it can be after coming back from another app): it goes back to the
    /// window's holder first, so the command-bar keys reach their buttons. (Arrows and the
    /// paging keys stay with a message's text, which scrolls with them; Tab and ⇧Tab move the
    /// keyboard on from wherever it is, or it would go back to the holder and Tab from there
    /// would only ever reach the first control again.)
    func reclaimKeyboard(for event: NSEvent, in window: NSWindow) {
        guard !listHasFocus, let holder = windowHolder.focusView, holder.window === window,
              window.firstResponder !== holder, !isEditableText(window.firstResponder) else { return }
        let navigationKeys: Set<UInt16> = [123, 124, 125, 126, 115, 116, 119, 121, 48]
        guard !navigationKeys.contains(event.keyCode) else { return }
        window.makeFirstResponder(holder)
    }

    /// Whether the keyboard is somewhere you type (the search field, a text box).
    func isEditableText(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextView)?.isEditable == true
    }

    /// Whether the keyboard is in a message's text (plain text, or the HTML view), where
    /// paging keys should scroll the message rather than move through the list.
    func isInMessageText(_ responder: NSResponder?) -> Bool {
        if responder is NSTextView { return true }
        var view = responder as? NSView
        while let current = view {
            if current is WKWebView { return true }
            view = current.superview
        }
        return false
    }

    /// How many rows Page Down moves: a screenful less one, so the last row stays in view.
    var pageSize: Int {
        let font = Brand.nsMono(size: NSFont.systemFontSize, weight: .regular)
        let rowHeight = NSLayoutManager().defaultLineHeight(for: font) + 6   // IndexRow's 3 pt padding above and below
        return max(1, Int(indexHeight / rowHeight) - 1)
    }

    /// Moves the cursor (or, with Shift, the selection's end) a screenful, showing the new page:
    /// after Page Down the cursor sits at the top of the list, after Page Up at the bottom.
    func page(by direction: Int, extending: Bool) {
        let before = selectedID
        scrollAnchor = direction > 0 ? .top : .bottom
        if extending {
            extendSelection(by: direction * pageSize)
        } else {
            moveCursor(by: direction * pageSize)
        }
        if selectedID == before { scrollAnchor = nil }   // already at the end: nothing moved
    }

    /// Home and End: the cursor to the first or last row (with Shift, the selection grows to it).
    func jump(toEnd: Bool, extending: Bool) {
        guard !messages.isEmpty else { return }
        let before = selectedID
        scrollAnchor = toEnd ? .bottom : .top
        let distance = toEnd ? messages.count : -messages.count
        if extending {
            extendSelection(by: distance)
        } else {
            moveCursor(by: distance)
        }
        if selectedID == before { scrollAnchor = nil }
    }

    /// VoiceOver goes where the list's cursor is, so moving with n, p, or the arrows reads the
    /// new row. (A moment later: the row may only now be scrolled into view and drawn.)
    func followCursorWithVoiceOver(_ id: MessageSummary.ID?) {
        guard NSWorkspace.shared.isVoiceOverEnabled, let id, screen == .mailbox else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard selectedID == id, screen == .mailbox else { return }
            voiceOverRow = id
        }
    }

    func announceStatus(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled, !text.isEmpty, !text.hasSuffix("\u{2026}"),
              !text.hasPrefix(folderSummary), notice?.text != text else { return }
        AccessibilityNotification.Announcement(text).post()
    }

    var folderSummary: String {
        let unread = folderMessages.filter { !$0.isSeen }.count
        let place = isAllInboxes ? String(localized: "All Inboxes") : currentAccount?.title(for: currentFolder) ?? currentFolder.displayName
        let total = folderMessages.count
        if isThreaded && messages.count != folderMessages.count {
            let conversations = threadsByKey.count
            return String(localized: "\(place)  \(total) messages in \(conversations) conversations, \(unread) unread",
                          comment: "The status line: folder, messages, conversations, unread")
        }
        return String(localized: "\(place)  \(total) messages, \(unread) unread", comment: "The status line: folder, messages, unread")
    }

    /// Opens a link from a message, asking first unless that's been turned off in Settings.
    func openLink(_ url: URL) {
        if askBeforeOpeningLinks {
            pendingLink = url
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Accounts

    /// Shows another account (its inbox, or `folder`). Every account stays connected: the one
    /// left goes back to watching its inbox. Choosing the account already on screen just goes
    /// to the folder (and leaves All Inboxes).
    func switchAccount(to id: UUID, folder: Folder = .inbox) {
        guard id != accountID || isAllInboxes else {
            if folder != currentFolder { Task { await go(to: folder) } }
            return
        }
        guard accounts.contains(where: { $0.id == id }) else { return }
        MailSession.forAccount(accountID).watch(.inbox)
        Accounts.setCurrent(id)
        accountID = id   // at once, so nothing still running for the old account updates the window
        isAllInboxes = false
        Task { await start(in: folder) }
    }

    // MARK: - Loading

    /// Opens the current account at `folder` (the inbox, usually): the cached list appears at
    /// once, then it syncs. Meanwhile, the server's special folders (Sent, Trash, Archive) are
    /// looked up.
    func start(in folder: Folder = .inbox) async {
        searchTask?.cancel()
        searchText = ""
        // An account a Focus hides isn't shown, even if it was the last one on screen.
        if !FocusFilter.shows(Accounts.currentID), let first = shownAccounts.first {
            Accounts.setCurrent(first.id)
        }
        accountID = Accounts.currentID
        accounts = shownAccounts
        currentFolder = folder
        // A saved search opened in another account: shown once the account is.
        if let pending = pendingSavedSearch {
            pendingSavedSearch = nil
            savedSearchID = pending.id
            searchText = pending.trimmedQuery
        }
        MailSession.forAccount(accountID).watch(isAllInboxes ? .inbox : folder)
        connectBackgroundAccounts()
        selectedID = nil
        anchorID = nil
        selection = []
        openedID = nil
        openMessage = nil
        clearListForNewFolder()
        expandedThreads = []
        olderOnServer = nil
        reloadLeftLists()
        reloadMarkedSenders()
        refreshUnreadCounts()
        let account = accountID
        Task {
            let started = ContinuousClock.now
            // If this fails (offline, say), the folders found last time are still used.
            try? await MailClient.discoverSpecialFolders(for: account)
            print("Looking up special folders took \(ContinuousClock.now - started)")
        }
        await refresh()
    }

    /// Shows the cache immediately, then syncs. If asked again while a sync is running (new
    /// mail arriving, say), it runs once more afterwards rather than twice at the same time.
    func refresh() async {
        if isRefreshing {
            refreshAgain = true
            // Another folder's sync may still be running: show this one's saved mail now
            // rather than once that's done.
            if !isSearching {
                let folder = currentFolder
                Task {
                    await showCachedInBackground(folder)
                    if isShowing(folder, of: accountID) { status = String(localized: "\(folderSummary)  ·  checking for new mail…") }
                }
            }
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            refreshAgain = false
            await refreshOnce()
        } while refreshAgain
    }

    /// True if the window still shows this account and folder (the user may have moved on
    /// while something was loading).
    func isShowing(_ folder: Folder, of account: UUID) -> Bool {
        if isAllInboxes { return folder.id == Folder.inbox.id && !isSearching }
        return folder == currentFolder && account == accountID && !isSearching
    }

    /// One pass: cached list, then sync, then download recent messages in the background.
    func refreshOnce() async {
        if isSearching {
            isOpeningFolder = false
            runSearch()
            return
        }
        if isAllInboxes {
            await refreshAllInboxes()
            return
        }
        let folder = currentFolder
        let account = accountID
        await showCachedInBackground(folder)
        guard isShowing(folder, of: account) else { return }
        // Office hours: while the account is closed, only what's here.
        if let settings = currentAccount, !OfficeHours.mayFetch(folder, account: settings) {
            status = String(localized: "\(folderSummary)  ·  office hours: not checking for mail now")
            return
        }
        status = String(localized: "\(folderSummary)  ·  checking for new mail…")
        do {
            // Timings go to Xcode's console, to see where any slowness comes from.
            var started = ContinuousClock.now
            let lastUID = MailStore.forAccount(account).folderState(folder).highestUID
            try await MailClient.sync(folder, account: account)
            print("Syncing \(folder.displayName) took \(ContinuousClock.now - started)")
            guard isShowing(folder, of: account) else { return }
            // New mail from junk senders goes to Junk, then rules run, before the list shows it.
            let junkNote = await processNewMail(in: folder, account: account, afterUID: lastUID)
            guard isShowing(folder, of: account) else { return }
            // Read off the main thread: a big folder takes a moment, and this runs after every sync.
            await showCachedInBackground(folder)
            guard isShowing(folder, of: account) else { return }
            refreshUnreadCounts()
            status = junkNote.isEmpty ? folderSummary : "\(folderSummary)  ·  \(junkNote)"
            if folder.id == Folder.inbox.id {
                await refreshGmailCategories(account, afterUID: lastUID)
                announceNewMail(account: account, afterUID: lastUID)
            }
            // Labs, Keep Mail on This Mac Only: what's arrived goes to On This Mac (LocalMail.swift).
            if let settings = currentAccount, await LocalMail.moveNewMail(in: folder, account: settings) > 0 {
                guard isShowing(folder, of: account) else { return }
                await showCachedInBackground(folder)
                refreshUnreadCounts()
            }

            // Your replies, for conversations: Sent catches up too (quick after the first time).
            if let sent = sentContextFolder, isShowing(folder, of: account) {
                try? await MailClient.sync(sent, account: account)
                guard isShowing(folder, of: account) else { return }
                await showCachedInBackground(folder)
            }

            // Download recent messages in the background for instant, offline reading, while
            // the folder's still on screen (moving on shouldn't wait for this).
            guard isShowing(folder, of: account) else { return }
            started = ContinuousClock.now
            try? await MailClient.prefetchBodies(folder, account: account,
                                                 while: { isShowing(folder, of: account) })
            print("Downloading recent messages in \(folder.displayName) took \(ContinuousClock.now - started)")
            // Then older messages' text, a little at a time, for search (BackgroundText.swift).
            if let settings = currentAccount { BackgroundText.start(settings, first: folder) }

            // Messages downloaded before search existed get their text indexed, off the main thread.
            let indexing = MailStore.forAccount(account)
            Task.detached(priority: .utility) {
                while indexing.indexDownloadedBodies() > 0 {}
                indexing.optimizeSearchIndexOnce()
            }
        } catch {
            guard isShowing(folder, of: account) else { return }
            status = String(localized: "\(folderSummary)  ·  offline, showing saved mail")
        }
    }

    /// Loads the folder's list from the cache. If the cursor isn't on one of its messages,
    /// moves it to the newest unread message (or the newest message), without opening it.
    /// Selected messages that are no longer in the folder drop out of the selection.
    func showCached(_ folder: Folder) {
        if isAllInboxes {
            loadAllInboxes()
            olderOnServer = nil
        } else {
            folderMessages = store.messages(in: folder)
            sentMessages = sentContextFolder.map { store.messages(in: $0) } ?? []
            olderOnServer = store.olderOnServer(in: folder)
        }
        showLoadedList()
    }

    /// The same, but read off the main thread, so the window keeps drawing (the cache may be
    /// busy with a sync, and a big folder takes a moment). Nothing changes if the window has
    /// moved on by the time it's read.
    func showCachedInBackground(_ folder: Folder) async {
        defer { if isShowing(folder, of: accountID) || isAllInboxes { isOpeningFolder = false } }
        guard !isAllInboxes else {
            showCached(folder)
            return
        }
        let account = accountID
        let store = self.store
        let sent = sentContextFolder
        let read = await Task.detached(priority: .userInitiated) {
            (messages: store.messages(in: folder), sent: sent.map { store.messages(in: $0) } ?? [],
             older: store.olderOnServer(in: folder))
        }.value
        guard isShowing(folder, of: account), !isAllInboxes else { return }
        folderMessages = read.messages
        sentMessages = read.sent
        olderOnServer = read.older
        showLoadedList()
    }

    /// Empties the list at once when another folder is chosen, so the old folder's messages
    /// never sit under the new one's name while it loads.
    func clearListForNewFolder() {
        folderMessages = []
        sentMessages = []
        messages = []
        threadRows = [:]
        isOpeningFolder = true
    }

    /// Lays out the rows from `folderMessages` and `sentMessages`, keeping the cursor and
    /// selection sensible.
    func showLoadedList() {
        if !pendingRemovals.isEmpty {
            folderMessages.removeAll { pendingRemovals.contains($0.id) }
            sentMessages.removeAll { pendingRemovals.contains($0.id) }
        }
        rebuildRows()
        selection.formIntersection(Set(messages.map(\.id)))
        collapseSelectionIfSingle()
        // The open message is gone (a draft that was edited and saved again, or deleted elsewhere).
        let present = Set(folderMessages.map(\.id)).union(sentMessages.map(\.id))
        if let openedID, !present.contains(openedID) {
            self.openedID = nil
            openMessage = nil
        }
        if !messages.contains(where: { $0.id == selectedID }) {
            // The cursor's message may now be inside a collapsed conversation: land on its row.
            if let selectedID, let thread = threadsByKey.values.first(where: { thread in thread.members.contains { $0.message.id == selectedID } }) {
                self.selectedID = thread.newest.id
            } else {
                selectedID = messages.first(where: { !$0.isSeen || threadRows[$0.id]?.hasUnread == true })?.id ?? messages.first?.id
            }
            anchorID = selectedID
        }
    }

    func go(to folder: Folder) async {
        searchTask?.cancel()
        searchText = ""
        currentFolder = folder
        isAllInboxes = false
        MailSession.forAccount(accountID).watch(folder)   // listen for new mail here
        selectedID = nil
        anchorID = nil
        selection = []
        openedID = nil
        openMessage = nil
        olderOnServer = nil
        clearListForNewFolder()
        await refresh()
    }

    /// Shows a message, filling the window, from the cache if possible, and marks it read.
    func open(_ id: MessageSummary.ID?) async {
        guard let id else { return }
        selectedID = id
        openedID = id

        let raw = await loadRaw(id, account: id.account)
        // The user may have moved on while it downloaded.
        guard openedID == id, let raw else { return }
        let parsed = MessageParser.parse(raw)
        openMessage = parsed
        // As it was last seen: HTML or plain, images or not.
        let choice = ViewChoice.load(parsed, ref: id)
        readerHTMLChoice = choice.html
        readerAllowsImages = choice.images
        readerChoiceFor = id
        if let message = summary(id), !message.isSeen {
            setFlag(.seen, to: true, ids: [id])
        }
    }

    /// A message's source, from the cache or else downloaded (and then cached). Nil if it
    /// couldn't be downloaded; the status line says why.
    func loadRaw(_ id: MessageSummary.ID, account: UUID) async -> Data? {
        let store = MailStore.forAccount(account)
        if let raw = store.raw(uid: id.uid, in: id.folder) { return raw }
        status = String(localized: "Downloading message…")
        do {
            let fetched = try await MailClient.fetchRaw(uid: id.uid, in: id.folder, account: account)
            store.saveRaw(fetched, uid: id.uid, in: id.folder)
            status = isSearching ? searchSummary : folderSummary
            return fetched
        } catch {
            postNotice(String(localized: "Couldn't download the message. \(friendlyDescription(of: error))"), account: account)
            return nil
        }
    }
}

// MARK: - Search

extension ContentView {
    var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Esc: from a message, back to the mailbox. In the mailbox, clears a selection first, then
    /// leaves search results, then clears the cursor's anchor.
    func escape() {
        if isReading {
            closeMessage()
        } else if selection.count > 1 {
            clearSelection()
        } else if isSearching {
            endSearch()
        } else if notice != nil {
            notice = nil
        } else {
            clearSelection()
        }
    }

    /// Searches shortly after typing pauses, so each keystroke doesn't start a search of its own.
    func scheduleSearch() {
        searchTask?.cancel()
        guard isSearching else {
            showFolderAgain()
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            runSearch()
        }
    }

    /// Searches this account's saved mail and shows the results in the list, newest first.
    /// (Messages snoozed on this Mac stay hidden until they wake.)
    func runSearch() {
        let query = SearchQuery.parse(searchText)
        guard !query.isEmpty else {
            messages = []
            status = String(localized: "Type a word to look for, or an operator like from:, has:attachment, is:unread.")
            return
        }
        let found = withoutLocalSnoozes(isAllInboxes ? searchAllAccounts(query) : store.search(query))
        messages = sortedRows(found.filter { !pendingRemovals.contains($0.id) }, group: { _ in nil }, message: { $0 })
        threadRows = [:]   // search results are a plain list
        let present = Set(messages.map(\.id))
        selection.formIntersection(present)
        collapseSelectionIfSingle()
        if !messages.contains(where: { $0.id == selectedID }) {
            selectedID = messages.first?.id
            anchorID = selectedID
        }
        status = searchSummary
    }

    var searchSummary: String {
        let count = messages.count
        let found: String
        switch count {
        case 0: found = String(localized: "Nothing found")
        case 1: found = String(localized: "1 message")
        case 500...: found = String(localized: "The newest 500 matches")
        default: found = String(localized: "\(count) messages")
        }
        return isAllInboxes
            ? String(localized: "\(found) in every account\u{2019}s saved mail  ·  Esc to go back", comment: "Search results summary; the first part is how many were found")
            : String(localized: "\(found) in this account\u{2019}s saved mail  ·  Esc to go back", comment: "Search results summary; the first part is how many were found")
    }

    /// A label chosen in the folder list (l): its mail, searched where the window looks (this
    /// account, or every account in All Inboxes), as typing label: in the search box does.
    func showLabel(_ label: MailLabel) {
        savedSearchID = nil
        searchText = "label:" + AdvancedSearch.quoted(AdvancedSearch.clean(label.name))
        leaveSearchField()
    }

    /// Takes the keyboard out of the search field, so single-key commands work on the results.
    func leaveSearchField() {
        searchBox.leave()
        searchFieldFocused = false
    }

    /// Esc in the field or the list: back to the folder.
    func endSearch() {
        searchTask?.cancel()
        leaveSearchField()
        if searchText.isEmpty {
            showFolderAgain()
        } else {
            searchText = ""   // scheduleSearch then shows the folder
        }
    }

    func showFolderAgain() {
        showCached(currentFolder)
        status = folderSummary
    }

    /// ⇧Return or the button: asks the server for matches not saved here (older mail, or text
    /// in messages never downloaded), adds them to the cache, and searches again.
    func searchServer() async {
        let query = SearchQuery.parse(searchText)
        guard isSearching, !query.isEmpty, !isSearchingServer else { return }
        isSearchingServer = true
        defer { isSearchingServer = false }
        let account = accountID
        status = String(localized: "Searching the server…")
        do {
            var added: Int? = nil
            for searched in (isAllInboxes ? accounts.map(\.id) : [account]) {
                if let count = try await MailClient.searchServer(query, account: searched) {
                    added = (added ?? 0) + count
                }
            }
            guard account == accountID, isSearching else { return }
            runSearch()
            switch added {
            case nil:
                status = String(localized: "The server can\u{2019}t search for that on its own; add a word or another operator.  ·  \(searchSummary)")
            case 0?:
                status = String(localized: "Nothing more on the server.  ·  \(searchSummary)")
            case let count?:
                status = String(localized: "Found \(count) more on the server.  ·  \(searchSummary)")
            }
        } catch {
            guard account == accountID else { return }
            postNotice(String(localized: "Couldn't search the server. \(friendlyDescription(of: error))"), account: account)
        }
    }

    /// The search box in the toolbar.
    var searchField: some View {
        SearchBox(
            text: $searchText,
            isEditing: $searchFieldFocused,
            controller: searchBox,
            prompt: String(localized: "Search  /"),
            onReturn: { leaveSearchField() },
            onShiftReturn: { Task { await searchServer() } },
            onEscape: { endSearch() }
        )
        .frame(width: 220)
        .help("Search this account: words, \"phrases\", from:, to:, subject:, has:attachment, is:unread, is:flagged, in:folder, before:2026-10-01, after:2026-09-01, -word to leave out. Return or ↓ goes to the results, ⇧Return searches the server too, Esc goes back. (/ or ⌥⌘F)")
    }
}

/// Holds a reference to the window a view is in.
final class WindowHolder {
    weak var window: NSWindow?
    /// WindowReader's view, which holds the keyboard when nothing else in the window does.
    weak var focusView: NSView?
}

/// An invisible view that tells a WindowHolder which window it's in, and `onAttach` whether
/// that window is key as it arrives. (At launch the window becomes key before this view is in
/// it, so the window's key notification can't be matched to it; without this the Mailbox and
/// Message menus stayed off until another window had been key.)
///
/// It also takes the keyboard whenever nothing else in the window has it (at launch, or once
/// the reader that had it is replaced by the next message's). The menu bar reaches the window's
/// commands through SwiftUI's focus (`focusedSceneValue`), which only reports a window that
/// has something focused; without this the Mailbox and Message menus stayed dimmed until you
/// clicked into the message. Keys still go to the window's key watcher, as before.
struct WindowReader: NSViewRepresentable {
    let holder: WindowHolder
    var onAttach: (_ isKey: Bool) -> Void = { _ in }

    final class FocusHolder: NSView {
        var holder: WindowHolder?
        var onAttach: (Bool) -> Void = { _ in }

        private var keyObserver: NSObjectProtocol?
        private var responderObservation: NSKeyValueObservation?

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            holder?.window = window
            if let window { onAttach(window.isKeyWindow) }
            watchForBecomingKey()
            eraseOldFocusRings()
            takeFocusIfNobodyHasIt()
        }

        /// When the keyboard moves on, the view it left has its focus ring's area drawn again.
        /// Some views don't ask for that themselves (SwiftUI's selectable text, such as the
        /// reader's header), so their outline stayed after Tab took the keyboard into the
        /// message, as if it were still there.
        private func eraseOldFocusRings() {
            responderObservation = window?.observe(\.firstResponder, options: [.old]) { _, change in
                nonisolated(unsafe) let old = change.oldValue ?? nil
                MainActor.assumeIsolated {
                    guard let view = old as? NSView else { return }
                    view.setKeyboardFocusRingNeedsDisplay(view.bounds)
                    view.needsDisplay = true
                    // The ring is drawn just outside the view, over its superview.
                    view.superview?.setNeedsDisplay(view.frame.insetBy(dx: -6, dy: -6))
                }
            }
        }

        /// Coming back from another app, the window can come back with nothing focused; reading a
        /// message (no list to take it), nothing else would claim the keyboard, and the single-key
        /// commands stayed dead until you clicked.
        private func watchForBecomingKey() {
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
            keyObserver = nil
            guard let window else { return }
            keyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.takeFocusIfNobodyHasIt() }
            }
        }

        /// Becomes first responder if the window itself is (nothing else in it is focused).
        func takeFocusIfNobodyHasIt() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window,
                      window.firstResponder == nil || window.firstResponder === window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    func makeNSView(context: Context) -> NSView {
        let view = FocusHolder()
        view.holder = holder
        holder.focusView = view
        view.onAttach = onAttach
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        holder.window = view.window
        (view as? FocusHolder)?.takeFocusIfNobodyHasIt()
    }
}

/// A message waiting out its Undo Send delay.
struct PendingSend {
    let draft: Draft
    var secondsLeft: Int

    var subject: String {
        draft.subject.isEmpty ? String(localized: "(no subject)") : draft.subject
    }
}

// MARK: - Reader keys (h, m, k)

extension ContentView {
    /// The open message is showing its HTML version (same rule as the reader: HTML only when
    /// there's no plain text, unless switched).
    var readerShowsHTML: Bool {
        guard let openMessage, openMessage.html != nil else { return false }
        return readerHTMLChoice ?? !openMessage.hasPlainText
    }

    /// h: the open message has both a plain-text and an HTML version to switch between.
    var canToggleReaderHTML: Bool {
        guard let openMessage else { return false }
        return openMessage.hasPlainText && openMessage.html != nil
    }

    func toggleReaderHTML() {
        guard canToggleReaderHTML else { return }
        readerHTMLChoice = !readerShowsHTML
        rememberReaderChoice(senderToo: true)
    }

    /// Keeps the open message's HTML and images choice for next time (ViewChoices.swift).
    /// `senderToo`: HTML or plain text was chosen (h, or the reader's button), so the sender's
    /// next messages open that way too, when Settings says to remember it (SenderHTML).
    func rememberReaderChoice(senderToo: Bool = false) {
        guard let openMessage, let ref = openedID, readerChoiceFor == ref else { return }
        ViewChoice.save(ViewChoice(html: readerHTMLChoice, images: readerAllowsImages), for: openMessage, ref: ref)
        if senderToo, let html = readerHTMLChoice {
            SenderHTML.remember(html, for: openMessage.senderAddress)
        }
    }

    /// m: the open message's HTML has remote images that aren't loading yet.
    var canLoadReaderImages: Bool {
        guard let openMessage, let html = openMessage.html, HTMLPage.hasRemoteContent(html),
              openMessage.security?.neverLoadsRemoteContent != true else { return false }
        let trusted = openMessage.security?.loadsRemoteContentOnlyWhenAsked != true
            && TrustedSenders.decode(UserDefaults.standard.string(forKey: TrustedSenders.storageKey) ?? "[]")
                .contains(openMessage.senderAddress)
        return !(readerShowsHTML && (readerAllowsImages || trusted))
    }

    /// Loads the open message's images, switching to its HTML version first if needed.
    func loadReaderImages() {
        guard canLoadReaderImages else { return }
        if !readerShowsHTML { readerHTMLChoice = true }
        readerAllowsImages = true
        rememberReaderChoice()
    }
}

/// "Loading Archive…" in the empty list while a folder's saved mail is read. It waits a moment
/// before appearing, so a quick switch doesn't flash it.
struct FolderLoadingNote: View {
    let name: String
    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Loading \(name)…")
        }
        .foregroundStyle(.secondary)
        .opacity(isShown ? 1 : 0)
        .animation(reduceMotion ? nil : .easeIn(duration: 0.15), value: isShown)
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            isShown = true
        }
    }
}

/// A command bar entry, Pine-style: the key in reverse video, then the command's name.
struct CommandHint: View {
    let key: String
    let name: String
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.commandHintShowsName) private var showsName

    var body: some View {
        HStack(spacing: 5) {
            KeyCap(key, enabled: isEnabled)
            if showsName {
                Text(name)
                    .foregroundStyle(Brand.inkMuted)
                    .opacity(isEnabled ? 1 : 0.5)
            }
        }
        // VoiceOver says the name, whether or not it's on screen (the key is in the tooltip).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityHint(String(localized: "Key \(key)", comment: "VoiceOver hint on a command bar entry: its single-key command"))
    }
}

extension EnvironmentValues {
    /// False in a window too narrow for the command bar's names: only the keys show.
    @Entry var commandHintShowsName = true
}

/// `CommandButton(key: "a", "Archive") { … }`: a command bar entry. It never takes the
/// keyboard's focus (each has its own key, and Space must not press whichever one Tab reached);
/// VoiceOver still reaches it.
struct CommandButton: View {
    let key: String
    let name: String
    let action: () -> Void

    init(key: String, _ name: String, action: @escaping () -> Void) {
        self.key = key
        self.name = name
        self.action = action
    }

    var body: some View {
        Button(action: action) { CommandHint(key: key, name: name) }
            .focusable(false)
    }
}

/// VoiceOver's actions on a row of the list (VO-Space opens it; VO-Command-Space lists the
/// rest), doing what its right-click menu does.
extension View {
    /// The window's content, as big as the window and at least this big. AppKit asks a window
    /// for its smallest and ideal size on every layout pass; inside a GeometryReader the answer
    /// comes from these numbers alone, rather than from laying out the whole window (the list,
    /// the reader, the command bar) a second time at another size.
    func sizedByWindow(minWidth: CGFloat, minHeight: CGFloat) -> some View {
        GeometryReader { proxy in
            self.frame(width: proxy.size.width, height: proxy.size.height)
        }
        .frame(minWidth: minWidth, minHeight: minHeight)
    }
}

/// The command bar's two rows as keys and names only (no buttons, so no second set of
/// shortcuts), for measuring how wide they are with their names. Keep in step with the rows.
/// A view of its own, so SwiftUI skips it while these inputs stay the same, rather than
/// building it again whenever anything in the window changes.
struct CommandBarMeasure: View {
    let isReading: Bool
    let selectedIsDraft: Bool
    let manyAccounts: Bool
    let isAllInboxes: Bool
    let canUnsubscribe: Bool
    let junkLabel: String

    var body: some View {
        let open = isReading ? ("Esc", String(localized: "Mailbox")) : ("⏎", selectedIsDraft ? String(localized: "Edit") : String(localized: "Open"))
        var first = [("p", String(localized: "Prev")), ("n", String(localized: "Next")), open, ("r", String(localized: "Reply")),
                     ("f", String(localized: "Forward")), ("b", String(localized: "Redirect")), ("c", String(localized: "Compose")), ("g", String(localized: "Get Mail")),
                     ("q", String(localized: "Address Book")), ("w", String(localized: "Settings"))]
        if manyAccounts { first.append(("i", isAllInboxes ? String(localized: "One Inbox") : String(localized: "All Inboxes"))) }
        if canUnsubscribe { first.append(("k", String(localized: "Unsubscribe"))) }
        let second = [("a", String(localized: "Archive")), ("d", String(localized: "Delete")), ("s", String(localized: "Save")), ("u", String(localized: "Read/Unread")), ("*", String(localized: "Flag")),
                      ("z", String(localized: "Snooze")), ("t", String(localized: "Label")), ("v", String(localized: "Bundle")), ("j", junkLabel),
                      ("l", String(localized: "Folders")), ("o", String(localized: "Older"))]
        return Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 2) {
            ForEach([first, second].indices, id: \.self) { row in
                GridRow {
                    ForEach(Array([first, second][row].enumerated()), id: \.offset) { _, hint in
                        CommandHint(key: hint.0, name: hint.1)
                    }
                }
            }
        }
        .environment(\.commandHintShowsName, true)
        .font(Brand.mono(.body))
    }
}

/// What every row's right-click menu and accessibility actions do, made once per redraw and
/// shared by the rows. Each row holds this reference rather than its own copies of the window's
/// whole view (one per menu button, which was most of what a row cost as it scrolled into view).
@MainActor
final class RowCommands {
    let view: ContentView
    /// What the menu says when it acts on a selection of several (worked out once).
    private let selectionMenu: ContentView.RowMenuState?

    init(view: ContentView) {
        self.view = view
        selectionMenu = view.selection.count > 1 ? ContentView.RowMenuState(selection: view) : nil
    }

    // The single-message titles, looked up once rather than for every row.
    private static let archive = String(localized: "Archive")
    private static let delete = String(localized: "Delete")
    private static let move = String(localized: "Move to Folder\u{2026}")
    private static let snooze = String(localized: "Snooze\u{2026}")
    private static let label = String(localized: "Label\u{2026}")
    private static let markRead = String(localized: "Mark as Read")
    private static let markUnread = String(localized: "Mark as Unread")
    private static let flag = String(localized: "Flag")
    private static let unflag = String(localized: "Unflag")

    /// Right-click: acts on the whole selection if the row is part of it, otherwise on that row.
    /// Built for every row that scrolls into view, so it looks nothing up in the folder.
    @ViewBuilder
    func menu(for message: MessageSummary) -> some View {
        let state = selectionMenu.flatMap { view.selection.contains(message.id) ? $0 : nil }
            ?? ContentView.RowMenuState(row: message, view: view)
        let ids = state.ids
        let many = ids.count > 1
        Button(many ? String(localized: "Archive \(ids.count) Messages") : Self.archive) { self.view.request(.archive, ids) }
        Button(many ? String(localized: "Delete \(ids.count) Messages") : Self.delete) { self.view.request(.delete, ids) }
        Button(many ? String(localized: "Move \(ids.count) Messages to Folder\u{2026}") : Self.move) {
            self.view.moveTargets = ids
            self.view.folderPicker = .move
        }
        Button(many ? String(localized: "Snooze \(ids.count) Messages\u{2026}") : Self.snooze) { self.view.requestSnooze(ids) }
            .disabled(state.allDrafts)
        Button(many ? String(localized: "Label \(ids.count) Messages\u{2026}") : Self.label) { self.view.requestLabels(ids) }
        Button("Bundle\u{2026}") { self.view.requestBundling(ids) }
        Divider()
        Button(state.markRead ? Self.markRead : Self.markUnread) { self.view.requestToggle(.seen, ids) }
        Button(state.flag ? Self.flag : Self.unflag) { self.view.requestToggle(.flagged, ids) }
    }
}

struct RowAccessibilityActions: ViewModifier {
    let commands: RowCommands
    let message: MessageSummary
    let thread: ThreadRow?

    func body(content: Content) -> some View {
        let ids = [message.id]
        return content
            .accessibilityAction { commands.view.click(message.id) }
            .accessibilityAction(named: Text("Archive")) { commands.view.request(.archive, ids) }
            .accessibilityAction(named: Text("Delete")) { commands.view.request(.delete, ids) }
            .accessibilityAction(named: Text(message.isSeen ? "Mark as Unread" : "Mark as Read")) { commands.view.requestToggle(.seen, ids) }
            .accessibilityAction(named: Text(message.isFlagged ? "Unflag" : "Flag")) { commands.view.requestToggle(.flagged, ids) }
            .accessibilityAction(named: Text(thread?.isCollapsed == true ? "Show All Messages" : "Fold Up")) {
                if let thread, !thread.isLone { commands.view.toggleThread(thread.key) }
            }
    }
}
