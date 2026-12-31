import SwiftUI

/// Window ▸ Address Book (⌥⌘A), a screen of the main window like the others: everyone address
/// suggestions draw on, searchable, with dumbmail's own address book editable beside it. The
/// others (Contacts, Google / Microsoft, your mail) are read only here; Add to Address Book
/// copies one into yours. Esc goes back.
struct AddressBookScreen: View {
    /// Back to where you were (the mailbox, or the open message).
    var onClose: () -> Void = {}

    /// The contact of yours to select when the screen opens (Show in Address Book).
    @MainActor static var pendingSelection: UUID?

    /// The list's sort: by a column, either way.
    enum Sort { case name, address, mail }

    /// The groups in the sidebar.
    enum Scope: String, CaseIterable, Identifiable {
        case mine = "Address Book"
        case writtenTo = "People I\u{2019}ve Written To"
        case otherBooks = "Contacts, Google & Outlook"
        case allMail = "Everyone in My Mail"
        case hidden = "Hidden from Suggestions"
        var id: String { rawValue }

        /// Its name in the sidebar (the raw value, translated).
        var title: String {
            switch self {
            case .mine: String(localized: "Address Book")
            case .writtenTo: String(localized: "People I\u{2019}ve Written To")
            case .otherBooks: String(localized: "Contacts, Google & Outlook")
            case .allMail: String(localized: "Everyone in My Mail")
            case .hidden: String(localized: "Hidden from Suggestions")
            }
        }

        var symbol: String {
            switch self {
            case .mine: "person.crop.rectangle.stack"
            case .writtenTo: "paperplane"
            case .otherBooks: "book.closed"
            case .allMail: "tray.full"
            case .hidden: "eye.slash"
            }
        }

        /// What's in it, in a sentence, shown over the list.
        var explanation: String {
            switch self {
            case .mine: String(localized: "People you\u{2019}ve added yourself. Kept only on this Mac, never sent anywhere.")
            case .writtenTo: String(localized: "Everyone you\u{2019}ve sent mail to, from any account.")
            case .otherBooks: String(localized: "People in the Mac\u{2019}s Contacts app, and in the Google or Outlook contacts of accounts you signed in with. Read only here: Add to Address Book copies someone into yours.")
            case .allMail: String(localized: "Everyone in your mail, including people who\u{2019}ve only ever written to you: shops, newsletters, and the like (dimmed: Compose suggests only people you\u{2019}ve written to or who are in an address book). Senders you marked as junk aren\u{2019}t listed.")
            case .hidden: String(localized: "Addresses you asked Compose not to suggest. Choose one and click Suggest Again to bring it back.")
            }
        }

        func includes(_ entry: AddressBookEntry) -> Bool {
            switch self {
            case .mine: entry.privateID != nil
            case .writtenTo: entry.sent > 0 && !entry.forgotten
            case .otherBooks: entry.books.contains { $0 != .mine } && !entry.forgotten
            case .allMail: !entry.forgotten
            case .hidden: entry.forgotten
            }
        }
    }

    /// What's read from elsewhere, once per opening (and when Google / Microsoft contacts arrive).
    struct Sources {
        var macContacts: [EmailAddress] = []
        var providers: [AddressBookDirectory.ProviderBook] = []
        var correspondents: [Correspondent] = []
        var own: Set<String> = []
        /// Senders marked Junk in any account.
        var junk: Set<String> = []
    }

    @AppStorage(PrivateContacts.key) private var privateData = Data()
    @State private var forgotten = ForgottenAddresses.all
    @State private var sources = Sources()
    @State private var entries: [AddressBookEntry] = []
    @State private var isLoading = true
    @State private var query = ""
    @State private var scope: Scope = .mine
    @State private var selection: AddressBookEntry.ID?
    @State private var sort = Sort.name
    @State private var ascending = true
    @State private var makingNickname: MakingNickname?
    @FocusState private var listFocused: Bool
    @FocusState private var searchFocused: Bool
    @FocusState private var groupsFocused: Bool

    /// Where Tab goes: the search, the list, the chosen contact's fields (one of yours), the groups.
    enum Area { case search, list, editor, groups }
    /// e and d, passed to the contact editor: into its name, and its Remove question.
    @State private var editRequests = 0
    @State private var removeRequests = 0
    /// The single keys (keyDown), and this screen's window, whose keys they are.
    @State private var keyMonitor: Any?
    @State private var window: NSWindow?
    @Environment(\.colorSchemeContrast) private var contrast

    private var shown: [AddressBookEntry] {
        let order: SortOrder = ascending ? .forward : .reverse
        let found = entries.filter { scope.includes($0) && $0.matches(query) }
        switch sort {
        case .name: return found.sorted(using: KeyPathComparator(\AddressBookEntry.sortName, order: order))
        case .address: return found.sorted(using: KeyPathComparator(\AddressBookEntry.mainAddress, order: order))
        case .mail: return found.sorted(using: KeyPathComparator(\AddressBookEntry.mailCount, order: order))
        }
    }

    private var selected: AddressBookEntry? {
        selection.flatMap { id in entries.first { $0.id == id } }
    }

    var body: some View {
        VStack(spacing: 0) {
            LocationBar(place: LocationBar.Place(title: String(localized: "Address Book"),
                                                 detail: scope == .mine ? "" : scope.title,
                                                 tint: nil, systemImage: "person.crop.rectangle.stack.fill"))
            Brand.rule.frame(height: 1)
            HStack(spacing: 0) {
                RetroSidebar(groups: [RetroSidebar.Group(id: "scopes", title: nil, items: Scope.allCases)],
                             chosen: $scope, title: \.title, symbol: \.symbol, help: \.explanation, width: 200,
                             focus: $groupsFocused)
                VStack(spacing: 0) {
                    Text(scope.explanation)
                        .font(Brand.mono(.callout))
                        .foregroundStyle(Brand.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Brand.Space.s2 + 4)
                        .padding(.vertical, Brand.Space.s2)
                        .background(Brand.paperSunken)
                    Brand.rule.frame(height: 1)
                    searchRow
                    Brand.rule.frame(height: 1)
                    columnHeader
                    Brand.rule.frame(height: 1)
                    list
                }
                .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
                .background(Brand.paper)
                Brand.rule.frame(width: 1)
                detail
                    .frame(width: 360)
                    .frame(maxHeight: .infinity)
                    .background(Brand.paper)
            }
            commandBar
        }
        .font(Brand.mono(.body))
        .fontDesign(.monospaced)
        .background(WindowFinder { window = $0 })
        .onAppear { installKeys() }
        .onDisappear { removeKeys() }
        .task { await load() }
        .onAppear {
            // Ready to type a name (or, shown at someone, on them in the list).
            let showingSomeone = Self.pendingSelection != nil
            takePendingSelection()
            DispatchQueue.main.async {
                if showingSomeone { listFocused = true } else { searchFocused = true }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showInAddressBook)) { _ in takePendingSelection() }
        .onReceive(NotificationCenter.default.publisher(for: .providerContactsDidChange)) { _ in
            Task { await load() }
        }
        .sheet(item: $makingNickname) { making in
            MakeNicknameSheet(making: making) { _ in makingNickname = nil }
        }
        .onChange(of: privateData) { _, _ in rebuild() }
        .onChange(of: forgotten) { _, _ in rebuild() }
        .onChange(of: selection) { old, _ in pruneEmpty(leaving: old) }
    }

    /// Esc, New Contact, and the selected person's two errands, with their keys.
    var commandBar: some View {
        let address = selected?.mainAddress ?? ""
        let entry = selected
        let isMine = entry?.privateID != nil
        // (The letters are handled by the key watcher, `handleKey`, so they're paused while typing.)
        return ScreenCommandBar(status: statusText) {
            GridRow {
                CommandButton(key: "Esc", String(localized: "Back")) { escape() }
                    .keyboardShortcut(.cancelAction)
                    .help("Clear the search, or leave the Address Book (Esc)")
                CommandButton(key: "/", String(localized: "Search")) { searchFocused = true }
                    .help("Find someone by name or address (/)")
                CommandButton(key: "a", String(localized: "Add")) { newContact() }
                    .help("Add someone to your address book (a)")
                CommandButton(key: "e", String(localized: "Edit")) { editRequests += 1 }
                    .help("Edit this contact: their name, addresses, and notes (e)")
                    .disabled(!isMine)
                CommandButton(key: "d", String(localized: "Delete")) { removeRequests += 1 }
                    .help("Remove this contact from your address book; asks first (d)")
                    .disabled(!isMine)
            }
            GridRow {
                CommandButton(key: "c", String(localized: "Compose To")) { MainWindowLink.shared.writeTo?(address) }
                    .help("Write a new message to them (c)")
                    .disabled(address.isEmpty)
                CommandButton(key: "f", String(localized: "Find Mail")) { MainWindowLink.shared.findMailFrom?(address) }
                    .help("Search for mail from them (f)")
                    .disabled(address.isEmpty)
                CommandButton(key: "g", String(localized: "Group")) { if let entry { makeNickname(entry) } }
                    .help("Make a group: a short name for them to type in To or Cc (g)")
                    .disabled(address.isEmpty)
                CommandButton(key: "m", String(localized: "Add to Mine")) { if let entry { addToMine(entry) } }
                    .help("Copy them into your own address book, to keep and edit (m)")
                    .disabled(entry == nil || isMine)
            }
        }
    }

    var statusText: String {
        if isLoading && entries.isEmpty { return String(localized: "Reading address books…") }
        let count = shown.count
        return count == 1 ? String(localized: "1 person") : String(localized: "\(count) people")
    }

    // MARK: Keys

    func installKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated { handleKey(event) }
            return handled ? nil : event
        }
    }

    func removeKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Single keys, Pine's address book style: c compose to, f find their mail, a add, e edit,
    /// d delete, g group, m add to mine, / search. Not while typing (the search, a contact's
    /// fields), when the letters are the text's.
    func handleKey(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, window.attachedSheet == nil,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        if event.keyCode == 48 { return tab(backward: event.modifierFlags.contains(.shift), in: window) }
        if let text = window.firstResponder as? NSTextView, text.isEditable { return false }
        let entry = selected
        let address = entry?.mainAddress ?? ""
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "/":
            searchFocused = true
        case "a":
            newContact()
        case "c":
            guard !address.isEmpty else { return false }
            MainWindowLink.shared.writeTo?(address)
        case "f":
            guard !address.isEmpty else { return false }
            MainWindowLink.shared.findMailFrom?(address)
        case "e":
            guard entry?.privateID != nil else { return false }
            editRequests += 1
        case "d":
            guard entry?.privateID != nil else { return false }
            removeRequests += 1
        case "g":
            guard let entry, !address.isEmpty else { return false }
            makeNickname(entry)
        case "m":
            guard let entry, entry.privateID == nil else { return false }
            addToMine(entry)
        default:
            return false
        }
        return true
    }

    /// Tab and ⇧Tab, round the screen: search, list, the contact's fields (yours only), groups.
    /// (With the Mac's usual keyboard setting, Tab would otherwise reach only text fields.)
    /// Within a contact's fields, Tab moves among them as usual, and from Notes on to the groups.
    func tab(backward: Bool, in window: NSWindow) -> Bool {
        if !searchFocused, let text = window.firstResponder as? NSTextView, text.isEditable {
            guard !backward, !text.isFieldEditor else { return false }   // Notes, several lines
            groupsFocused = true
            return true
        }
        let order: [Area] = selected?.privateID != nil ? [.search, .list, .editor, .groups] : [.search, .list, .groups]
        let here: Area? = searchFocused ? .search : listFocused ? .list : groupsFocused ? .groups : nil
        let index = here.flatMap { order.firstIndex(of: $0) } ?? (backward ? 0 : order.count - 1)
        // Past either end, with keyboard navigation on: out to the toolbar (Back), as AppKit's
        // own Tab does; Tab from there comes back in here (`here` is nil then).
        let next = index + (backward ? -1 : 1)
        if here != nil, !order.indices.contains(next), NSApp.isFullKeyboardAccessEnabled {
            searchFocused = false; listFocused = false; groupsFocused = false
            // After SwiftUI has let go of the keyboard (it does so a moment later, and would
            // otherwise take it back from Back).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focusToolbarBack(in: window) }
            return true
        }
        switch order[(next + order.count) % order.count] {
        case .search: searchFocused = true
        case .list: listFocused = true
        case .editor: editRequests += 1
        case .groups: groupsFocused = true
        }
        return true
    }

    /// Esc: a search is cleared first; then back to the mailbox.
    func escape() {
        if !query.isEmpty {
            query = ""
        } else {
            onClose()
        }
    }

    // MARK: List

    /// The search, above the list. ↓ or Return goes down into the list.
    var searchRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Brand.inkMuted)
                .accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("Name or address"))
                .textFieldStyle(.plain)
                .focused($searchFocused)
                // Return, like ↓, goes to the results, where the single keys work.
                .onSubmit { listFocused = true }
                .onKeyPress(.downArrow) {
                    listFocused = true
                    return .handled
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    /// Click a column's name to sort by it; again to reverse.
    var columnHeader: some View {
        HStack(spacing: 12) {
            headerButton("Name", .name).frame(width: 170, alignment: .leading)
            headerButton("Address", .address).frame(maxWidth: .infinity, alignment: .leading)
            Text("Where").frame(width: 130, alignment: .leading)
            headerButton("Mail", .mail).frame(width: 60, alignment: .trailing)
        }
        .font(Brand.mono(.callout, weight: .semibold))
        .foregroundStyle(Brand.inkMuted)
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .background(Brand.paperSunken)
    }

    func headerButton(_ title: LocalizedStringKey, _ column: Sort) -> some View {
        Button {
            if sort == column {
                ascending.toggle()
            } else {
                sort = column
                ascending = column != .mail   // most mail first
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if sort == column {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
            }
        }
    }

    var list: some View {
        let rows = shown
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { entry in
                        row(entry)
                    }
                }
            }
            .onChange(of: selection) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        // With the keyboard, the list is outlined in amber (as Settings' lists are), and someone
        // in it is always chosen: the first, if the chosen one isn't among these results.
        .overlay {
            if listFocused { Rectangle().stroke(Brand.amberInk, lineWidth: 2).allowsHitTesting(false) }
        }
        .onChange(of: listFocused) { _, focused in
            if focused { chooseShownIfNeeded() }
        }
        .onChange(of: query) { _, _ in
            if listFocused { chooseShownIfNeeded() }
        }
        .onKeyPress(.upArrow) { move(by: -1) }
        .onKeyPress(.downArrow) { move(by: 1) }
        .overlay {
            if isLoading && entries.isEmpty {
                ProgressView().controlSize(.small)
            } else if rows.isEmpty {
                Text(!query.isEmpty ? String(localized: "Nobody matches \u{201C}\(query)\u{201D}.")
                     : scope == .mine ? String(localized: "Nobody yet. Press a to add someone, or Add to Address Book from a message\u{2019}s sender.")
                     : String(localized: "Nobody here."))
                    .multilineTextAlignment(.center)
                    .padding()
                    .foregroundStyle(Brand.inkMuted)
            }
        }
    }

    /// One person, drawn like a mailbox row: the chosen one filled amber.
    func row(_ entry: AddressBookEntry) -> some View {
        let isChosen = entry.id == selection
        let onFill = contrast == .increased ? Color.white : Brand.onAmber
        let quiet = isChosen ? onFill : Brand.inkMuted
        return HStack(spacing: 12) {
            Text(entry.name.isEmpty ? (entry.privateID != nil && entry.addresses.isEmpty ? String(localized: "New contact") : "") : entry.name)
                .foregroundStyle(isChosen ? onFill : entry.notSuggested ? Brand.inkMuted : Brand.ink)
                .frame(width: 170, alignment: .leading)
            Text(entry.mainAddress + (entry.addresses.count > 1 ? "  +\(entry.addresses.count - 1)" : ""))
                .foregroundStyle(quiet)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(entry.addresses.joined(separator: "\n"))
            Text(Self.whereText(entry))
                .foregroundStyle(quiet)
                .frame(width: 130, alignment: .leading)
            Text(entry.mailCount == 0 ? "" : "\(entry.sent) / \(entry.received)")
                .foregroundStyle(quiet)
                .frame(width: 60, alignment: .trailing)
                .help("\(entry.sent) to them, \(entry.received) from them")
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .background(isChosen ? (contrast == .increased ? Color.accentColor : Brand.amber) : .clear)
        .overlay(alignment: .leading) {
            if isChosen && listFocused {
                Rectangle().fill(contrast == .increased ? Color.white : Brand.amberInk).frame(width: 3)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            selection = entry.id
            listFocused = true
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            selection = entry.id
            listFocused = true
        }
        .contextMenu { rowMenu(entry) }
        .id(entry.id)
    }

    /// The list has the keyboard: if no one shown is chosen, the first is.
    func chooseShownIfNeeded() {
        let rows = shown
        if !rows.contains(where: { $0.id == selection }) { selection = rows.first?.id }
    }

    /// ↑ and ↓ in the list.
    func move(by offset: Int) -> KeyPress.Result {
        let rows = shown
        guard !rows.isEmpty else { return .ignored }
        let index = rows.firstIndex { $0.id == selection } ?? (offset > 0 ? -1 : rows.count)
        selection = rows[min(max(index + offset, 0), rows.count - 1)].id
        return .handled
    }

    @ViewBuilder
    func rowMenu(_ entry: AddressBookEntry) -> some View {
        if !entry.mainAddress.isEmpty {
            Button("New Message") { MainWindowLink.shared.writeTo?(entry.mainAddress) }
            Button("Find Their Mail") { MainWindowLink.shared.findMailFrom?(entry.mainAddress) }
            Button("Copy Address") { copy(entry.mainAddress) }
            Button("Make Group\u{2026}") { makeNickname(entry) }
        }
        Divider()
        if entry.privateID == nil {
            Button("Add to Address Book") { addToMine(entry) }
        }
        if entry.privateID == nil {
            if entry.forgotten {
                Button("Suggest Again") { suggestAgain(entry) }
            } else if !entry.unanswered {
                Button("Don\u{2019}t Suggest") { dontSuggest(entry) }
            }
        }
    }

    /// "Yours, Contacts, Google, Mail".
    static func whereText(_ entry: AddressBookEntry) -> String {
        var parts: [String] = []
        for book in entry.books {
            let part = switch book {
            case .mine: String(localized: "Yours")
            case .macContacts: String(localized: "Contacts")
            case .provider(_, .google, true): String(localized: "Google")
            case .provider(_, .google, false): String(localized: "Google (other)")
            case .provider(_, .microsoft, _): String(localized: "Outlook")
            case .nickname: ""
            }
            if !part.isEmpty, !parts.contains(part) { parts.append(part) }
        }
        if entry.fromMail { parts.append("Mail") }
        return parts.joined(separator: ", ")
    }

    // MARK: Detail

    @ViewBuilder
    var detail: some View {
        if let entry = selected {
            ScrollView {
                VStack(alignment: .leading, spacing: Brand.Space.s4) {
                    if let id = entry.privateID {
                        PrivateContactEditor(contactID: id, editRequests: editRequests, removeRequests: removeRequests)
                            .id(id)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            if !entry.name.isEmpty {
                                Text(entry.name).font(Brand.mono(.title3, weight: .semibold))
                            }
                            ForEach(entry.addresses, id: \.self) { Text($0).foregroundStyle(.secondary) }
                        }
                        .textSelection(.enabled)
                    }
                    info(entry)
                    actions(entry)
                }
                .padding(Brand.Space.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text("Choose someone to see more, or press a to add someone.")
                .foregroundStyle(Brand.inkMuted)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    func info(_ entry: AddressBookEntry) -> some View {
        let elsewhere = entry.books.filter { $0 != .mine }
        if !elsewhere.isEmpty || entry.privateID == nil {
            section(entry.privateID == nil ? String(localized: "Address books") : String(localized: "Also in")) {
                if elsewhere.isEmpty {
                    Text("None. Known only from your mail.").foregroundStyle(.secondary)
                }
                ForEach(elsewhere, id: \.self) { book in
                    Text(SenderDetails.describe(book, accountLabel: { id in Accounts.all.first { $0.id == id }?.label }))
                }
            }
        }
        if entry.mailCount > 0 {
            section("Mail") {
                Text(entry.lastUsed.map { String(localized: "\(entry.received) from them, \(entry.sent) from you, the latest \($0.formatted(date: .abbreviated, time: .omitted)).") }
                     ?? String(localized: "\(entry.received) from them, \(entry.sent) from you."))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if entry.notSuggested {
            Text(entry.forgotten
                 ? "Not suggested in Compose: you asked to forget this address."
                 : "Not suggested in Compose: you've never written to them and they aren't in an address book.")
                .foregroundStyle(Brand.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    func actions(_ entry: AddressBookEntry) -> some View {
        // One to a line, each with its key, so none is squeezed.
        VStack(alignment: .leading, spacing: 4) {
            if !entry.mainAddress.isEmpty {
                RetroButton("New Message") { MainWindowLink.shared.writeTo?(entry.mainAddress) }
                    .help("Write to \(entry.mainAddress) from the main window")
                RetroButton("Find Their Mail") { MainWindowLink.shared.findMailFrom?(entry.mainAddress) }
                    .help("Search the main window for mail from \(entry.mainAddress)")
                RetroButton("Make Group\u{2026}") { makeNickname(entry) }
                    .help("A short name to type in To or Cc for \(entry.mainAddress)")
            }
            if entry.privateID == nil {
                RetroButton("Add to Address Book") { addToMine(entry) }
                    .help("Copy them into dumbmail's own address book, to keep and edit")
                if entry.forgotten {
                    RetroButton("Suggest Again") { suggestAgain(entry) }
                } else if !entry.unanswered {
                    RetroButton("Don\u{2019}t Suggest") { dontSuggest(entry) }
                        .help("Leave \(entry.mainAddress) out of Compose's suggestions")
                }
            }
        }
    }

    /// Make Nickname… for someone here: each of their addresses offered, the first ticked.
    func makeNickname(_ entry: AddressBookEntry) {
        let addresses = PrivateContacts.clean(entry.addresses)
        guard !addresses.isEmpty else { return }
        makingNickname = MakingNickname(name: entry.name, addresses: addresses)
    }

    func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Brand.mono(.callout, weight: .semibold))
                .foregroundStyle(Brand.inkMuted)
            content()
        }
        .textSelection(.enabled)
    }

    // MARK: Doing

    func load() async {
        let accounts = Accounts.all
        var own = Set(accounts.map { $0.address.lowercased() })
        for account in accounts {
            own.formUnion(Identities.all(for: account).map { $0.address.lowercased() })
        }
        let mac = await MacContacts.shared.load()
        let useProviders = ProviderContacts.isEnabled
        let places = accounts.map { (id: $0.id, provider: $0.oauthProvider) }
        let read = await Task.detached(priority: .userInitiated) { () -> Sources in
            var found = Sources(macContacts: mac, own: own)
            for place in places {
                let store = MailStore.forAccount(place.id)
                found.correspondents += store.correspondents()
                found.junk.formUnion(store.markedSenders().filter(\.isJunk).map { $0.address.lowercased() })
                if useProviders, let provider = place.provider {
                    found.providers.append(.init(account: place.id, provider: provider, contacts: store.providerContacts()))
                }
            }
            return found
        }.value
        sources = read
        isLoading = false
        rebuild()
    }

    func rebuild() {
        entries = AddressBookDirectory.entries(
            privates: PrivateContacts.decode(privateData), macContacts: sources.macContacts,
            providers: sources.providers, correspondents: sources.correspondents,
            ownAddresses: sources.own, forgotten: forgotten, junkSenders: sources.junk)
        if let selection, !entries.contains(where: { $0.id == selection }) { self.selection = nil }
    }

    func takePendingSelection() {
        guard let id = Self.pendingSelection else { return }
        Self.pendingSelection = nil
        scope = .mine
        query = ""
        rebuild()
        selection = "mine:" + id.uuidString
        listFocused = true
    }

    func newContact() {
        var list = PrivateContacts.decode(privateData)
        let contact = PrivateContact(name: "", addresses: [])
        list.append(contact)
        privateData = PrivateContacts.encode(list)
        scope = .mine
        query = ""
        rebuild()
        selection = "mine:" + contact.id.uuidString
    }

    /// A new contact left with no name and no address goes when you move on.
    func pruneEmpty(leaving old: AddressBookEntry.ID?) {
        guard let old, old.hasPrefix("mine:"), let id = UUID(uuidString: String(old.dropFirst(5))) else { return }
        var list = PrivateContacts.decode(privateData)
        guard let index = list.firstIndex(where: { $0.id == id }),
              list[index].name.trimmingCharacters(in: .whitespaces).isEmpty,
              PrivateContacts.clean(list[index].addresses).isEmpty, list[index].notes.isEmpty else { return }
        list.remove(at: index)
        privateData = PrivateContacts.encode(list)
    }

    func addToMine(_ entry: AddressBookEntry) {
        let people = entry.addresses.map { EmailAddress(name: entry.name, address: $0) }
        guard let first = people.first else { return }
        var list = PrivateContacts.decode(privateData)
        // One contact with all of the row's addresses (a row is one address, so usually one).
        let added = PrivateContacts.adding([first], to: list)
        list = added.list
        if let id = added.ids.first, let index = list.firstIndex(where: { $0.id == id }) {
            list[index].addresses = PrivateContacts.clean(list[index].addresses + people.map(\.address))
        }
        privateData = PrivateContacts.encode(list)
        for person in people { ForgottenAddresses.remember(person.address) }
        forgotten = ForgottenAddresses.all
        rebuild()
        if let id = added.ids.first { selection = "mine:" + id.uuidString }
    }

    func dontSuggest(_ entry: AddressBookEntry) {
        ForgottenAddresses.forget(entry.mainAddress)
        forgotten = ForgottenAddresses.all
    }

    func suggestAgain(_ entry: AddressBookEntry) {
        ForgottenAddresses.remember(entry.mainAddress)
        forgotten = ForgottenAddresses.all
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Editing one of your contacts: name, addresses, notes. Every change is kept as it's made
/// (addresses once they look like addresses).
struct PrivateContactEditor: View {
    let contactID: UUID
    /// Bumped by the Address Book's e (into the name) and d (the Remove question).
    var editRequests = 0
    var removeRequests = 0

    @AppStorage(PrivateContacts.key) private var privateData = Data()
    @State private var name = ""
    @State private var addresses: [String] = []
    @State private var notes = ""
    @State private var loaded = false
    @State private var confirmingRemove = false
    @FocusState private var focusedField: Int?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s2 + 4) {
            field("Name") {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($nameFocused)
            }
            field(String(localized: "Addresses")) {
                ForEach(addresses.indices, id: \.self) { index in
                    HStack(spacing: 4) {
                        TextField("name@example.com", text: binding(index))
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: index)
                        if !addresses[index].isEmpty && !PrivateContacts.isAddress(addresses[index].trimmingCharacters(in: .whitespaces)) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(Brand.amberInk)
                                .help("Not an address yet, so it isn't kept")
                                .accessibilityLabel("Not an address yet")
                        }
                        Button { addresses.remove(at: index) } label: { Image(systemName: "minus") }
                            .buttonStyle(.borderless)
                            .help("Remove this address")
                            .accessibilityLabel("Remove address")
                    }
                }
                RetroButton("Add Address") {
                    addresses.append("")
                    focusedField = addresses.count - 1
                }
            }
            field(String(localized: "Notes")) {
                TextEditor(text: $notes)
                    .font(Brand.mono(.body))
                    .frame(minHeight: 70)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: Brand.Radius.sm).stroke(Brand.rule))
            }
            RetroButton("Remove from Address Book…", role: .destructive) { confirmingRemove = true }
        }
        .onAppear(perform: load)
        .onChange(of: editRequests) { _, _ in nameFocused = true }
        .onChange(of: removeRequests) { _, _ in confirmingRemove = true }
        .onChange(of: name) { _, _ in save() }
        .onChange(of: addresses) { _, _ in save() }
        .onChange(of: notes) { _, _ in save() }
        .confirmationDialog(name.isEmpty ? String(localized: "Remove this contact from your address book?") : String(localized: "Remove \(name) from your address book?"),
                            isPresented: $confirmingRemove) {
            Button("Remove", role: .destructive) { remove() }
        } message: {
            Text("Contacts, Google, Outlook, and your mail aren't changed.")
        }
    }

    func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(Brand.mono(.callout, weight: .semibold))
                .foregroundStyle(Brand.inkMuted)
            content()
        }
    }

    func binding(_ index: Int) -> Binding<String> {
        Binding(get: { addresses.indices.contains(index) ? addresses[index] : "" },
                set: { if addresses.indices.contains(index) { addresses[index] = $0 } })
    }

    func load() {
        guard let contact = PrivateContacts.decode(privateData).first(where: { $0.id == contactID }) else { return }
        name = contact.name
        addresses = contact.addresses.isEmpty ? [""] : contact.addresses
        notes = contact.notes
        loaded = true
        // A new contact: its name first.
        if contact.name.isEmpty && contact.addresses.isEmpty {
            DispatchQueue.main.async { nameFocused = true }
        } else if contact.addresses.isEmpty {
            focusedField = 0
        }
    }

    func save() {
        guard loaded else { return }
        var list = PrivateContacts.decode(privateData)
        guard let index = list.firstIndex(where: { $0.id == contactID }) else { return }
        list[index].name = name.trimmingCharacters(in: .whitespaces)
        list[index].addresses = PrivateContacts.clean(addresses)
        list[index].notes = notes
        guard list[index] != PrivateContacts.decode(privateData).first(where: { $0.id == contactID }) else { return }
        privateData = PrivateContacts.encode(list)
    }

    func remove() {
        var list = PrivateContacts.decode(privateData)
        list.removeAll { $0.id == contactID }
        loaded = false
        privateData = PrivateContacts.encode(list)
    }
}

// MARK: - Adding a message's people

/// The people a message names, for Add to Address Book…: the sender, then To and Cc.
struct AddingPeople: Identifiable {
    let id = UUID()
    let people: [EmailAddress]

    init(message: ParsedMessage) {
        var found: [EmailAddress] = []
        var seen: Set<String> = []
        func add(_ name: String, _ address: String) {
            let lower = address.trimmingCharacters(in: .whitespaces).lowercased()
            guard PrivateContacts.isAddress(lower), seen.insert(lower).inserted else { return }
            found.append(EmailAddress(name: PrivateContacts.cleanName(name, address: lower), address: lower))
        }
        add(ReaderView.senderName(from: message.from, address: message.senderAddress), message.senderAddress)
        for field in [message.to, message.cc] {
            for entry in MessageComposer.splitAddressList(field) {
                let parsed = MessageComposer.parseAddress(entry)
                add(parsed.name, parsed.address)
            }
        }
        people = found
    }
}

/// Message ▸ Add to Address Book…: a checkbox for each person the message names (the sender
/// checked; people already in your address book, and you, shown but not offered).
struct AddToAddressBookSheet: View {
    let adding: AddingPeople
    let done: (String?) -> Void

    @AppStorage(PrivateContacts.key) private var privateData = Data()
    @State private var chosen: Set<String> = []
    @State private var names: [String: String] = [:]
    @State private var own: Set<String> = []

    var body: some View {
        let list = PrivateContacts.decode(privateData)
        VStack(alignment: .leading, spacing: Brand.Space.s4) {
            Text("Add to Address Book")
                .font(Brand.mono(.title3, weight: .semibold))
            Text("Kept in dumbmail\u{2019}s own address book, on this Mac only.")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(adding.people, id: \.address) { person in
                        let already = PrivateContacts.contact(for: person.address, in: list) != nil
                        let isYou = own.contains(person.address)
                        HStack(spacing: Brand.Space.s2) {
                            Toggle("", isOn: Binding(
                                get: { already || chosen.contains(person.address) },
                                set: { isOn in if isOn { chosen.insert(person.address) } else { chosen.remove(person.address) } }))
                                .labelsHidden()
                                .disabled(already || isYou)
                            TextField("Name", text: Binding(get: { names[person.address] ?? person.name },
                                                            set: { names[person.address] = $0 }))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 170)
                                .disabled(already || isYou)
                            Text(person.address)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if already || isYou {
                                Text(isYou ? "(you)" : "(already in)")
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 320)
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(chosen.count > 1 ? String(localized: "Add \(chosen.count) People") : String(localized: "Add")) { add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
            }
        }
        .font(Brand.mono(.body))
        .padding(Brand.Space.s6)
        .frame(width: 560)
        .onAppear {
            let accounts = Accounts.all
            var mine = Set(accounts.map { $0.address.lowercased() })
            for account in accounts { mine.formUnion(Identities.all(for: account).map { $0.address.lowercased() }) }
            own = mine
            // The sender is checked to start with, unless already in or you.
            if let first = adding.people.first, !mine.contains(first.address),
               PrivateContacts.contact(for: first.address, in: list) == nil {
                chosen = [first.address]
            }
        }
    }

    func add() {
        let people = adding.people.filter { chosen.contains($0.address) }
            .map { EmailAddress(name: names[$0.address] ?? $0.name, address: $0.address) }
        let added = PrivateContacts.adding(people, to: PrivateContacts.decode(privateData))
        privateData = PrivateContacts.encode(added.list)
        for person in people { ForgottenAddresses.remember(person.address) }
        done(people.count == 1 ? String(localized: "Added \(people[0].address) to your address book.") : String(localized: "Added \(people.count) people to your address book."))
    }
}

/// Tells a view which window it's in.
struct WindowFinder: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in found(view?.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
