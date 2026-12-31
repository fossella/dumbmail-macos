import SwiftUI

/// What the Cleaner asks the main window to do (its triage, so ⌘Z there takes it back).
struct CleanerActions {
    /// Why it can't be done now, or the server work, to wait for.
    enum Outcome {
        case refused(String)
        case started(Task<Void, Never>)
    }

    var delete: ([MessageRef]) -> Outcome
    var archive: ([MessageRef]) -> Outcome
    var open: (MessageRef) -> Void
}

/// Mailbox ▸ Clean Up Old Mail…: the Cleaner's proposals (Cleaner.swift), by group and sender,
/// each with a checkbox; Delete (the default) moves what's ticked to Trash, Archive to the
/// archive. Changes to ages, attachments, and kept senders are remembered.
struct CleanerView: View {
    let accounts: [AccountSettings]
    let actions: CleanerActions

    @Environment(\.dismiss) private var dismiss
    /// Nil: every account.
    @State private var accountID: UUID?
    @State private var settings = CleanerSettings.current
    @State private var proposals: [CleanerProposal] = []
    /// What's here to look through, per folder ("Inbox: 1,000 of 3,412").
    @State private var coverage: [String] = []
    /// Folders with older mail on the server than what's here.
    @State private var notAllHere: [CleanerSweep.Target] = []
    @State private var olderOnServer = 0
    @ObservedObject private var sweep = CleanerSweep.shared
    @State private var isLoading = true
    /// Proposed but unticked.
    @State private var unticked: Set<MessageRef> = []
    /// What's ticked, and the counts and sizes shown, worked out once whenever the proposals or
    /// ticks change (not on every redraw: there may be a hundred thousand).
    @State private var selection = CleanerSelection()
    /// Deleted or archived while the window is open (the cache keeps them until the server
    /// confirms, so they're left out here meanwhile).
    @State private var gone: Set<MessageRef> = []
    /// Their Message-IDs, so their other copies (Gmail: the same message in All Mail) don't
    /// take their place.
    @State private var goneMessageIDs: Set<String> = []
    @State private var openGroups: Set<CleanerGroup> = []
    @State private var openSenders: Set<String> = []
    @State private var confirming: Choice?
    @State private var status = ""
    @State private var load: Task<Void, Never>?
    /// Deletes and archives the server is still doing (there can be thousands), described.
    @State private var working: [UUID: String] = [:]

    enum Choice: Identifiable {
        case delete, archive
        var id: Self { self }
    }

    init(accounts: [AccountSettings], accountID: UUID?, actions: CleanerActions) {
        self.accounts = accounts
        self.actions = actions
        _accountID = State(initialValue: accounts.count > 1 ? nil : accountID ?? accounts.first?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            if isLoading {
                ProgressView("Looking through your mail\u{2026}")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if proposals.isEmpty {
                Text("Nothing to clean up with these settings.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // One flat lazy list, so opening a group or sender with thousands of messages
                // builds only the rows on screen.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { row in rowView(row) }
                    }
                    .padding(.trailing, 8)
                }
            }
            keptSenders
            Divider()
            footer
        }
        .padding(20)
        .frame(width: 820, height: 640)
        .onAppear { reload() }
        .onChange(of: accountID) { _, _ in reload() }
        .onChange(of: settings) { _, new in
            CleanerSettings.write(new)
            reload()
        }
        .onChange(of: sweep.generation) { _, _ in reload() }
        .onDisappear { load?.cancel() }
        .alert(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { choice in
            switch choice {
            case .delete:
                Button("Delete", role: .destructive) { run(.delete) }
                    .keyboardShortcut(.defaultAction)
            case .archive:
                Button("Archive") { run(.archive) }
                    .keyboardShortcut(.defaultAction)
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text(confirmMessage(choice))
        }
    }

    // MARK: Header and footer

    var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Clean Up Old Mail").font(.title3.bold())
                Spacer()
                if accounts.count > 1 {
                    Picker("", selection: $accountID) {
                        Text("Every account").tag(UUID?.none)
                        ForEach(accounts) { account in
                            Text(account.label).tag(UUID?.some(account.id))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            Text("Old automatic mail that\u{2019}s probably safe to let go. Flagged mail, mail from people you\u{2019}ve written to, snoozed mail, mail with your labels, and anything about taxes, insurance, contracts, or statements is left alone, and so is mail with attachments unless you include it. Untick what you want to keep.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            includesAttachmentsEverywhere
            if !coverage.isEmpty {
                Text("Looked through what\u{2019}s on this Mac: \(coverage.joined(separator: "; ")).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            lookThroughAll
        }
    }

    /// Look Through All of Them, or how far it's got (CleanerSweep.swift).
    @ViewBuilder
    var lookThroughAll: some View {
        if sweep.isRunning {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 3) {
                    Text(sweep.text).font(.caption).monospacedDigit()
                    if let fraction = sweep.fraction {
                        ProgressView(value: fraction).frame(maxWidth: 360)
                    }
                }
                Spacer()
                Button("Stop") { sweep.stop() }
                    .controlSize(.small)
                    .disabled(sweep.isStopping)
                    .help("Stop after the batch being fetched; what\u{2019}s fetched so far stays")
            }
        } else if olderOnServer > 0 || !sweep.text.isEmpty {
            HStack(spacing: 8) {
                if olderOnServer > 0 {
                    Button("Look Through All of Them") {
                        sweep.start(notAllHere)
                    }
                    .controlSize(.small)
                    .help("Fetch the summaries (not the messages) of the \(olderOnServer.formatted()) older messages from the server, in the background, so they\u{2019}re looked through too. It takes a while; you can close this window and keep working. Mail older than Settings \u{25B8} General \u{25B8} Mail on This Mac keeps stays a week, then goes from this Mac (not the server).")
                }
                if !sweep.text.isEmpty {
                    Text(olderOnServer > 0 ? CleanerSweep.estimate(olderOnServer).map { String(localized: "\(sweep.text) The rest takes \($0).") } ?? sweep.text
                         : sweep.text)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                } else if olderOnServer > 0 {
                    Text(CleanerSweep.estimate(olderOnServer).map { String(localized: "Takes \($0); you can keep working meanwhile.") }
                         ?? String(localized: "Can take a while (it\u{2019}ll say how long once it\u{2019}s started); you can keep working meanwhile."))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    var footer: some View {
        // (Worked out once per redraw: there may be tens of thousands.)
        let selected = selection.messages
        let archivable = selection.archivable
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selected.isEmpty ? String(localized: "Nothing ticked") : "\(count(selected.count)), \(selection.sizeText)")
                    .bold()
                if !working.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(working.values.sorted().joined(separator: " "))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .help("The server takes a while with thousands of messages. You can keep going here, or close this window; it carries on.")
                } else if !status.isEmpty {
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(archivable.isEmpty ? String(localized: "Archive") : String(localized: "Archive \(count(archivable.count))")) { confirming = .archive }
                .disabled(archivable.isEmpty)
                .help(archivable.count == selected.count
                      ? String(localized: "Move them out of the inbox into the archive, keeping them")
                      : "Move the ticked mail still in an inbox into the archive (the rest is archived already)")
            Button(selected.isEmpty ? String(localized: "Delete") : String(localized: "Delete \(count(selected.count))")) { confirming = .delete }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty)
                .help("Move them to Trash; Edit \u{25B8} Undo in the main window brings them back")
        }
    }

    // MARK: Groups, senders, messages

    /// A line of the list: a group, its attachments switch, a sender, or a message.
    enum Row: Identifiable {
        case group(CleanerProposal)
        case attachments(CleanerGroup)
        case sender(CleanerSender, CleanerGroup)
        case message(MessageSummary)

        var id: String {
            switch self {
            case .group(let proposal): return "g " + proposal.group.rawValue
            case .attachments(let group): return "a " + group.rawValue
            case .sender(let sender, let group): return "s " + group.rawValue + " " + sender.address
            case .message(let message): return "m \(message.id.account) \(message.id.folder.displayName) \(message.id.uid)"
            }
        }
    }

    /// What's showing, given which groups and senders are open.
    var rows: [Row] {
        var rows: [Row] = []
        for proposal in proposals {
            rows.append(.group(proposal))
            guard openGroups.contains(proposal.group) else { continue }
            rows.append(.attachments(proposal.group))
            for sender in proposal.senders {
                rows.append(.sender(sender, proposal.group))
                if openSenders.contains(senderKey(sender, proposal.group)) {
                    rows += sender.messages.map(Row.message)
                }
            }
        }
        return rows
    }

    func senderKey(_ sender: CleanerSender, _ group: CleanerGroup) -> String {
        group.rawValue + " " + sender.address
    }

    @ViewBuilder
    func rowView(_ row: Row) -> some View {
        switch row {
        case .group(let proposal): groupRow(proposal)
        case .attachments(let group):
            Toggle("Include mail with attachments", isOn: includesAttachments(group))
                .font(.callout)
                .padding(.leading, 56)
        case .sender(let sender, let group): senderRow(sender, in: group)
        case .message(let message): messageRow(message)
        }
    }

    func groupRow(_ proposal: CleanerProposal) -> some View {
        let isOpen = openGroups.contains(proposal.group)
        return VStack(alignment: .leading, spacing: 0) {
            if proposal.group != proposals.first?.group { Divider() }
            HStack(spacing: 8) {
                disclosure(isOpen) { toggle(&openGroups, proposal.group) }
                checkbox(ticked: selection.tickedInGroup[proposal.group] ?? 0,
                         of: selection.groupTotals[proposal.group]?.count ?? 0) { proposal.messages.map(\.id) }
                Image(systemName: proposal.group.symbol)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(proposal.group.name).bold()
                    Text(proposal.group.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                ageMenu(proposal.group)
                Text("\(count(selection.groupTotals[proposal.group]?.count ?? 0)) \u{00B7} \(ByteCount.text(selection.groupTotals[proposal.group]?.size ?? 0))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 170, alignment: .trailing)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
    }

    func senderRow(_ sender: CleanerSender, in group: CleanerGroup) -> some View {
        let key = senderKey(sender, group)
        let isOpen = openSenders.contains(key)
        return HStack(spacing: 8) {
            disclosure(isOpen) { toggle(&openSenders, key) }
            checkbox(ticked: selection.tickedBySender[key] ?? 0, of: sender.messages.count) { sender.messages.map(\.id) }
            VStack(alignment: .leading, spacing: 0) {
                Text(sender.name).lineLimit(1)
                if sender.name != sender.address {
                    Text(sender.address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Button("Keep") { keep(sender.address) }
                .controlSize(.small)
                .help("Never suggest mail from \(sender.address) (Kept senders, below, undoes it)")
            Text("\(count(sender.messages.count)) \u{00B7} \(ByteCount.text(selection.senderSizes[key] ?? 0))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 170, alignment: .trailing)
        }
        .padding(.leading, 24)
    }

    func messageRow(_ message: MessageSummary) -> some View {
        HStack(spacing: 8) {
            checkbox(ticked: unticked.contains(message.id) ? 0 : 1, of: 1) { [message.id] }
            Text(message.date.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 100, alignment: .leading)
            Text(message.subject.isEmpty ? "(no subject)" : message.subject)
                .lineLimit(1)
                .fontWeight(message.isSeen ? .regular : .semibold)
            if message.hasAttachments {
                Image(systemName: "paperclip").foregroundStyle(.secondary)
            }
            Spacer()
            Text(message.size.map(ByteCount.text) ?? "")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.leading, 72)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { actions.open(message.id) }
        .help("Double-click to open it")
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Open")) { actions.open(message.id) }
    }

    func disclosure(_ isOpen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "chevron.right")
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .frame(width: 14)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(isOpen ? "Collapse" : "Expand")
    }

    /// Ticked, unticked, or some of each.
    /// `ticked` of `total` ticked; `refs` (asked for only when clicked) are the messages it covers.
    func checkbox(ticked: Int, of total: Int, refs: @escaping () -> [MessageRef]) -> some View {
        let symbol = ticked == total ? "checkmark.square.fill" : ticked == 0 ? "square" : "minus.square.fill"
        return Button {
            if ticked == total { unticked.formUnion(refs()) } else { unticked.subtract(refs()) }
            updateSelection()
        } label: {
            Image(systemName: symbol)
                .foregroundStyle(ticked == 0 ? Color.secondary : Color.accentColor)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(ticked == total ? "Ticked" : ticked == 0 ? "Not ticked" : "Partly ticked")
    }

    /// Whether `group` takes mail with attachments.
    func includesAttachments(_ group: CleanerGroup) -> Binding<Bool> {
        Binding(
            get: { settings.includesAttachments(group) },
            set: { on in
                if on { settings.includesAttachments.insert(group.rawValue) }
                else { settings.includesAttachments.remove(group.rawValue) }
            })
    }

    /// The switch for every group at once (mixed when only some groups have it on).
    var includesAttachmentsEverywhere: some View {
        Toggle("Include mail with attachments", sources: CleanerGroup.allCases.map(includesAttachments), isOn: \.self)
            .help("Turn on or off for every group; each group\u{2019}s own switch is inside it")
    }

    func ageMenu(_ group: CleanerGroup) -> some View {
        Picker("Older than", selection: Binding(
            get: { settings.age(group) },
            set: { settings.ages[group.rawValue] = $0 })) {
            ForEach(CleanerGroup.ageChoices, id: \.self) { days in
                Text(days == 0 ? String(localized: "Any age") : String(localized: "Older than \(CleanerGroup.ageLabel(days))")).tag(days)
            }
        }
        .labelsHidden()
        .fixedSize()
        .help("How old mail must be to be suggested")
    }

    var keptSenders: some View {
        let kept = shownAccounts.flatMap { account in
            settings.kept(in: account.id).sorted().map { (account: account.id, address: $0) }
        }
        return Group {
            if !kept.isEmpty {
                DisclosureGroup("Kept senders (\(kept.count))") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(kept, id: \.address) { entry in
                                HStack {
                                    Text(entry.address)
                                    Spacer()
                                    Button("Remove") { unkeep(entry.address, account: entry.account) }
                                        .controlSize(.small)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 90)
                }
                .font(.callout)
            }
        }
    }

    // MARK: State

    var shownAccounts: [AccountSettings] {
        accountID.map { id in accounts.filter { $0.id == id } } ?? accounts
    }

    var selected: [MessageSummary] { selection.messages }
    /// Ticked mail not already in its account's archive.
    var archivable: [MessageSummary] { selection.archivable }

    func updateSelection() {
        let archives = Dictionary(accounts.map { ($0.id, $0.archiveFolder.id) }, uniquingKeysWith: { first, _ in first })
        selection = CleanerSelection(proposals: proposals, unticked: unticked, gone: gone, archives: archives)
    }

    func toggle<T: Hashable>(_ set: inout Set<T>, _ value: T) {
        if set.contains(value) { set.remove(value) } else { set.insert(value) }
    }

    func count(_ n: Int) -> String { String(localized: "\(n) messages") }

    func keep(_ address: String) {
        // The account(s) the sender's proposed mail is from.
        let ids = Set(proposals.flatMap(\.messages).filter { $0.senderAddress.lowercased() == address }.map(\.account))
        for id in ids {
            var list = settings.kept[id.uuidString] ?? []
            if !list.contains(address) { list.append(address) }
            settings.kept[id.uuidString] = list
        }
        status = String(localized: "Mail from \(address) won\u{2019}t be suggested again.")
    }

    func unkeep(_ address: String, account: UUID) {
        settings.kept[account.uuidString]?.removeAll { $0 == address }
        status = String(localized: "Mail from \(address) can be suggested again.")
    }

    var confirmTitle: String {
        switch confirming {
        case .archive: return String(localized: "Archive \(count(selection.archivable.count))?")
        default: return String(localized: "Delete \(count(selection.messages.count))?")
        }
    }

    func confirmMessage(_ choice: Choice) -> String {
        let accountsHere = selection.accounts
        let gmail = accountsHere.allSatisfy { id in accounts.first { $0.id == id }?.isGmail ?? false }
        switch choice {
        case .delete:
            let trash = accountsHere.count == 1 ? (accounts.first { $0.id == accountsHere.first }?.trashFolder.displayName ?? String(localized: "Trash")) : String(localized: "Trash")
            let size = selection.sizeText.prefix(1).uppercased() + selection.sizeText.dropFirst()   // it starts the sentence
            return gmail
                ? String(localized: "\(size) goes to \(trash), which Gmail empties after 30 days. Edit \u{25B8} Undo in the main window brings it back.",
                         comment: "The first part is how much mail, like “12 MB”")
                : String(localized: "\(size) goes to \(trash); your mail server may empty it on its own schedule. Edit \u{25B8} Undo in the main window brings it back.",
                         comment: "The first part is how much mail, like “12 MB”")
        case .archive:
            return String(localized: "They move out of the inbox into the archive, and stay there. Edit \u{25B8} Undo in the main window puts them back.")
        }
    }

    /// Hands the ticked mail to the main window's triage, takes it out of the list at once, and
    /// shows a spinner until the server has done it (a minute or more for thousands).
    func run(_ choice: Choice) {
        let messages = choice == .delete ? selected : archivable
        let refs = messages.map(\.id)
        guard !refs.isEmpty else { return }
        let outcome = choice == .delete ? actions.delete(refs) : actions.archive(refs)
        guard case .started(let work) = outcome else {
            if case .refused(let problem) = outcome { status = problem }
            return
        }
        let job = UUID()
        working[job] = (choice == .delete ? String(localized: "Moving \(count(refs.count)) to Trash\u{2026}") : String(localized: "Archiving \(count(refs.count))\u{2026}"))
        let messageIDs = Set(messages.map(\.messageID).filter { !$0.isEmpty })
        gone.formUnion(refs)
        goneMessageIDs.formUnion(messageIDs)
        unticked.subtract(refs)
        updateSelection()
        reload()
        Task {
            await work.value
            working[job] = nil
            // The cache drops them only once the server has; if the first of them is still
            // there, it didn't (the main window says why, and they're back in its list).
            let samples = groupedByFolder(refs).compactMap { group in group.uids.first.map { (group, $0) } }
            let failed = await Task.detached {
                samples.contains { MailStore.forAccount($0.0.account).message(uid: $0.1, in: $0.0.folder) != nil }
            }.value
            if failed {
                gone.subtract(refs)
                goneMessageIDs.subtract(messageIDs)
                status = choice == .delete ? String(localized: "Couldn\u{2019}t delete \(count(refs.count)); the main window says why.")
                    : String(localized: "Couldn\u{2019}t archive \(count(refs.count)); the main window says why.")
                reload()
            } else {
                status = choice == .delete
                    ? String(localized: "Moved \(count(refs.count)) to Trash. Edit \u{25B8} Undo in the main window takes it back.")
                    : String(localized: "Archived \(count(refs.count)). Edit \u{25B8} Undo in the main window takes it back.")
            }
        }
    }

    /// Reads the accounts' caches and sorts the mail, off the main thread.
    func reload() {
        load?.cancel()
        isLoading = proposals.isEmpty
        let shown = shownAccounts
        let settings = settings
        let gone = gone
        let goneMessageIDs = goneMessageIDs
        let inputs = shown.map { account in
            (account: account, context: CleanerView.context(for: account, settings: settings))
        }
        load = Task {
            let result = await Task.detached(priority: .userInitiated) { () -> ([CleanerProposal], [String], [CleanerSweep.Target], Int) in
                var messages: [MessageSummary] = []
                var contexts: [UUID: CleanerContext] = [:]
                var coverage: [String] = []
                var notAllHere: [CleanerSweep.Target] = []
                var olderOnServer = 0
                for input in inputs {
                    let store = MailStore.forAccount(input.account.id)
                    let folders = input.account.archiveFolder.id == Folder.inbox.id ? [Folder.inbox] : [Folder.inbox, input.account.archiveFolder]
                    for folder in folders {
                        let here = store.messages(in: folder).filter {
                            !gone.contains($0.id) && ($0.messageID.isEmpty || !goneMessageIDs.contains($0.messageID))
                        }
                        messages += here
                        let name = folder.id == Folder.inbox.id ? String(localized: "Inbox") : String(localized: "Archive")
                        let prefix = inputs.count > 1 ? input.account.label + " " : ""
                        // Look Through All of Them looks past what Mail on This Mac keeps, too.
                        let older = store.olderOnServer(in: folder, beyondKept: true) ?? 0
                        var keptPeriod: String?
                        if let cutoff = MailStorage.mailCutoff(for: input.account.id), folder.id != Folder.inbox.id,
                           let kept = store.keptSince(in: folder), kept <= cutoff {
                            let months = MailStorage.keepMailMonths(for: input.account.id)
                            keptPeriod = MailStorage.lastPeriod(months: months)
                        }
                        if older > 0 {
                            if let keptPeriod {
                                coverage.append(String(localized: "\(prefix)\(name) all \(here.count.formatted()) from \(keptPeriod), and \(older.formatted()) older on the server"))
                            } else {
                                coverage.append(String(localized: "\(prefix)\(name) \(here.count.formatted()) of \((here.count + older).formatted())"))
                            }
                            notAllHere.append(CleanerSweep.Target(account: input.account.id, folder: folder, label: prefix + name))
                            olderOnServer += older
                        } else if let keptPeriod {
                            coverage.append(String(localized: "\(prefix)\(name) all \(here.count.formatted()) from \(keptPeriod)"))
                        } else {
                            coverage.append(String(localized: "\(prefix)\(name) all \(here.count.formatted())"))
                        }
                    }
                    contexts[input.account.id] = input.context
                }
                // Each account's mail with its own context, then merged group by group.
                var merged: [CleanerGroup: CleanerProposal] = [:]
                for (id, context) in contexts {
                    for proposal in Cleaner.proposals(for: messages.filter { $0.account == id }, context: context, settings: settings) {
                        if var existing = merged[proposal.group] {
                            existing.senders += proposal.senders
                            existing.senders.sort { $0.messages.count > $1.messages.count }
                            merged[proposal.group] = existing
                        } else {
                            merged[proposal.group] = proposal
                        }
                    }
                }
                return (CleanerGroup.allCases.compactMap { merged[$0] }, coverage, notAllHere, olderOnServer)
            }.value
            guard !Task.isCancelled else { return }
            proposals = result.0
            defer { updateSelection() }
            coverage = result.1
            notAllHere = result.2
            olderOnServer = result.3
            isLoading = false
        }
    }

    /// What the rules need about an account (read on the main actor: bundle and label
    /// settings, people written to, lists left, snoozes).
    @MainActor
    static func context(for account: AccountSettings, settings: CleanerSettings) -> CleanerContext {
        let store = MailStore.forAccount(account.id)
        var context = CleanerContext()
        context.people = BundlePeople.people(for: account.id)
        context.kept = settings.kept(in: account.id)
        context.taught = BundleSettings.current.senders
        context.labelKeys = Set(MailLabels.all.map { $0.key(gmail: account.isGmail) })
        context.leftListSenders = Set(store.leftLists().map { $0.senderAddress.lowercased() })
        context.snoozed = Set(store.locallySnoozed().map { MessageRef(account: account.id, folder: $0.folder, uid: $0.uid) })
        return context
    }
}

/// "412 MB", as Finder writes sizes.
nonisolated enum ByteCount {
    static func text(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

extension ContentView {
    /// The Cleaner's Delete, Archive, and double-click (which closes the Cleaner to show the
    /// message), through the main window's triage.
    var cleanerActions: CleanerActions {
        CleanerActions(
            delete: { refs in
                guard specialFoldersKnown(for: refs) else { return .refused(String(localized: "Still looking up the server\u{2019}s folders, so nothing was deleted. Try again in a moment.")) }
                let work = perform(.delete, refs)
                return .started(Task { for task in work { _ = await task.value } })
            },
            archive: { refs in
                guard specialFoldersKnown(for: refs) else { return .refused(String(localized: "Still looking up the server\u{2019}s folders, so nothing was archived. Try again in a moment.")) }
                let work = perform(.archive, refs)
                return .started(Task { for task in work { _ = await task.value } })
            },
            open: { ref in
                isShowingCleaner = false
                Task { await showMessage(ref) }
            })
    }
}

/// What's ticked in the Cleaner, with the counts and sizes it shows, in one pass.
nonisolated struct CleanerSelection {
    var messages: [MessageSummary] = []
    /// Ticked mail not already in its account's archive.
    var archivable: [MessageSummary] = []
    var accounts: Set<UUID> = []
    var sizeText = ""
    var tickedInGroup: [CleanerGroup: Int] = [:]
    /// By `CleanerView.senderKey`.
    var tickedBySender: [String: Int] = [:]
    var groupTotals: [CleanerGroup: (count: Int, size: Int)] = [:]
    var senderSizes: [String: Int] = [:]

    init() {}

    init(proposals: [CleanerProposal], unticked: Set<MessageRef>, gone: Set<MessageRef>, archives: [UUID: [UInt8]]) {
        var size = 0
        var unknownSize = false
        for proposal in proposals {
            var groupCount = 0, groupSize = 0, groupTicked = 0
            for sender in proposal.senders {
                let key = proposal.group.rawValue + " " + sender.address
                var senderSize = 0, senderTicked = 0
                for message in sender.messages {
                    senderSize += message.size ?? 0
                    guard !unticked.contains(message.id), !gone.contains(message.id) else { continue }
                    senderTicked += 1
                    messages.append(message)
                    accounts.insert(message.account)
                    size += message.size ?? 0
                    if message.size == nil { unknownSize = true }
                    if let archive = archives[message.account], message.folder.id != archive { archivable.append(message) }
                }
                tickedBySender[key] = senderTicked
                senderSizes[key] = senderSize
                groupCount += sender.messages.count
                groupSize += senderSize
                groupTicked += senderTicked
            }
            tickedInGroup[proposal.group] = groupTicked
            groupTotals[proposal.group] = (groupCount, groupSize)
        }
        sizeText = unknownSize ? String(localized: "at least \(ByteCount.text(size))") : ByteCount.text(size)
    }
}
