import SwiftUI

/// Vacation replies (Settings ▸ Vacation): an automatic answer to mail while you're away.
///
/// Where the server takes Sieve with its "vacation" extension, the reply goes into dumbmail's
/// script (Sieve.swift), so the server answers even when this Mac is off. Everywhere else
/// (Gmail, Outlook, iCloud: they only let their own web settings or APIs do it) dumbmail answers
/// new inbox mail itself, while it's open and checking.
///
/// Either way it follows RFC 3834: no answers to mailing lists, bulk mail, other automatic mail,
/// "noreply" senders, mail you're only Bcc'd on, or your own addresses; each sender once per
/// so many days; and replies marked "Auto-Submitted: auto-replied" so other autoresponders
/// leave them alone.
nonisolated enum Vacation {
    struct Settings: Codable, Equatable, Sendable {
        var isOn = false
        /// Replies start on this day (its start) ...
        var start = Calendar.current.startOfDay(for: .now)
        /// ... and stop after this one (its end), if set.
        var end: Date?
        /// Empty: "Auto: " and their subject.
        var subject = ""
        var message = String(localized: "I\u{2019}m away and will reply when I\u{2019}m back.")
        /// Each sender gets at most one reply in this many days.
        var days = 4
        /// When it was last turned on: who's been answered is counted from here.
        var turnedOnAt: Date?

        /// Whether replies go out at `now`.
        func isActive(at now: Date = .now, calendar: Calendar = .current) -> Bool {
            guard isOn, now >= calendar.startOfDay(for: start) else { return false }
            guard let end else { return true }
            let after = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) ?? end
            return now < after
        }

        /// Turned on but not yet started (a start date ahead).
        func isWaiting(at now: Date = .now, calendar: Calendar = .current) -> Bool {
            isOn && now < calendar.startOfDay(for: start)
        }
    }

    // MARK: Saved per account

    private static func key(_ account: UUID) -> String { "vacation.\(account.uuidString)" }
    private static func repliedKey(_ account: UUID) -> String { "vacationReplied.\(account.uuidString)" }
    private static func logKey(_ account: UUID) -> String { "vacationLog.\(account.uuidString)" }

    static func settings(for account: UUID) -> Settings {
        guard let data = UserDefaults.standard.data(forKey: key(account)),
              let settings = try? JSONDecoder().decode(Settings.self, from: data) else { return Settings() }
        return settings
    }

    static func save(_ new: Settings, for account: UUID) {
        var new = new
        let old = settings(for: account)
        if new.isOn && !old.isOn {
            new.turnedOnAt = .now
            UserDefaults.standard.removeObject(forKey: repliedKey(account))   // a new time away
            UserDefaults.standard.removeObject(forKey: logKey(account))
        }
        if let data = try? JSONEncoder().encode(new) {
            UserDefaults.standard.set(data, forKey: key(account))
        }
        Task { @MainActor in NotificationCenter.default.post(name: .vacationDidChange, object: account) }
    }

    /// Whether the server is answering for this account (dumbmail's Sieve script has the reply).
    static func isOnServer(_ account: UUID) -> Bool {
        let status = Sieve.status(for: account)
        return status.state == .installed && status.vacation == true
    }

    // MARK: Who gets an answer

    /// Local parts that are never people.
    static let robotNames = ["noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "do_not_reply",
                             "mailer-daemon", "postmaster", "bounce", "bounces", "notifications", "notification",
                             "listserv", "majordomo", "owner-", "-request", "-bounces", "-owner"]

    static func isRobot(_ address: String) -> Bool {
        let local = address.lowercased().split(separator: "@").first.map(String.init) ?? ""
        return robotNames.contains { name in
            if name.hasPrefix("-") { return local.hasSuffix(name) }
            if name.hasSuffix("-") { return local.hasPrefix(name) }
            return local == name || local.hasPrefix(name + "+") || local.hasPrefix(name + ".")
        }
    }

    /// Why a message gets no answer, or nil to answer it. `own`: this account's addresses
    /// (identities included), lowercased.
    static func reasonNotToAnswer(_ message: MessageSummary, own: Set<String>, settings: Settings,
                                  repliedAt: Date?, now: Date = .now) -> String? {
        let sender = message.senderAddress.lowercased()
        if sender.isEmpty { return String(localized: "no sender") }
        if own.contains(sender) { return String(localized: "from you") }
        if isRobot(sender) { return String(localized: "not a person") }
        guard message.signals.contains(.known) else { return String(localized: "headers not known yet") }
        if !message.signals.isDisjoint(with: [.listID, .bulk, .autoSubmitted, .feedbackID, .unsubscribe]) {
            return String(localized: "list or automatic mail")
        }
        // Sent to you, not just Bcc'd or via a list (when the recipients are known).
        let recipients = Set(MessageComposer.addresses(in: message.recipients).map { $0.lowercased() })
        if !recipients.isEmpty && recipients.isDisjoint(with: own) { return String(localized: "not addressed to you") }
        // Only mail that came while away, not the backlog.
        let since = max(settings.turnedOnAt ?? settings.start, settings.start)
        if let date = message.date, date < since { return String(localized: "older than the vacation") }
        if let repliedAt, now.timeIntervalSince(repliedAt) < Double(settings.days) * 86_400 { return String(localized: "answered recently") }
        return nil
    }

    /// The reply to `message`.
    static func reply(to message: MessageSummary, settings: Settings, account: UUID) -> Draft {
        var draft = Draft(accountID: account)
        // From the identity it was sent to, so the answer comes from the address they wrote to.
        draft.identityID = Accounts.account(account).flatMap {
            Identities.exactMatch(for: message.recipients, in: Identities.all(for: $0))
        }?.id
        draft.to = message.senderAddress
        let subject = settings.subject.trimmingCharacters(in: .whitespaces)
        draft.subject = subject.isEmpty ? "Auto: " + message.subject : subject
        draft.body = settings.message
        draft.isAutoReply = true
        if !message.messageID.isEmpty {
            draft.inReplyTo = message.messageID
            draft.references = (message.parentIDs + [message.messageID]).joined(separator: " ")
        }
        return draft
    }

    // MARK: Who's been answered (this time away)

    static func repliedAt(_ address: String, account: UUID) -> Date? {
        let all = UserDefaults.standard.dictionary(forKey: repliedKey(account)) as? [String: Double] ?? [:]
        return all[address.lowercased()].map(Date.init(timeIntervalSince1970:))
    }

    static func noteReplied(to address: String, subject: String, account: UUID, at now: Date = .now) {
        var all = UserDefaults.standard.dictionary(forKey: repliedKey(account)) as? [String: Double] ?? [:]
        all[address.lowercased()] = now.timeIntervalSince1970
        UserDefaults.standard.set(all, forKey: repliedKey(account))
        var log = self.log(for: account)
        log.insert(LogEntry(address: address, subject: subject, date: now), at: 0)
        if let data = try? JSONEncoder().encode(Array(log.prefix(50))) {
            UserDefaults.standard.set(data, forKey: logKey(account))
        }
    }

    struct LogEntry: Codable, Equatable, Sendable, Hashable {
        let address: String
        let subject: String
        let date: Date
    }

    /// Replies sent from this Mac this time away, newest first.
    static func log(for account: UUID) -> [LogEntry] {
        guard let data = UserDefaults.standard.data(forKey: logKey(account)),
              let log = try? JSONDecoder().decode([LogEntry].self, from: data) else { return [] }
        return log
    }

    // MARK: On the server

    /// The Sieve for the reply, if the server can do it: the extensions it needs and the block
    /// (first in the script). Dates use "date" and "relational" where offered; without them the
    /// reply is in the script only while it's active, and dumbmail updates the script when the
    /// dates come and go (it must be running then).
    static func sieve(_ settings: Settings, addresses: [String], extensions: Set<String>,
                      now: Date = .now) -> (requires: Set<String>, block: String)? {
        guard settings.isOn, extensions.contains("vacation") else { return nil }
        let datesOnServer = extensions.contains("date") && extensions.contains("relational")
        if !datesOnServer && !settings.isActive(at: now) { return nil }
        var requires: Set<String> = ["vacation"]
        var options = ":days \(max(1, settings.days))"
        let subject = settings.subject.trimmingCharacters(in: .whitespaces)
        if !subject.isEmpty { options += " :subject " + Sieve.quote(subject) }
        if !addresses.isEmpty { options += " :addresses [" + addresses.map(Sieve.quote).joined(separator: ", ") + "]" }
        let action = "vacation \(options) \(Sieve.quote(settings.message));"
        guard datesOnServer else {
            return (requires, "# Vacation reply (Settings > Vacation)\n\(action)")
        }
        requires.formUnion(["date", "relational"])
        let day = DateFormatter()
        day.calendar = Calendar(identifier: .gregorian)
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        var tests = ["currentdate :value \"ge\" \"date\" \(Sieve.quote(day.string(from: settings.start)))"]
        if let end = settings.end {
            tests.append("currentdate :value \"le\" \"date\" \(Sieve.quote(day.string(from: end)))")
        }
        let test = tests.count == 1 ? tests[0] : "allof(" + tests.joined(separator: ", ") + ")"
        return (requires, "# Vacation reply (Settings > Vacation)\nif \(test) {\n    \(action)\n}")
    }

    /// Accounts whose server script needs redoing because a vacation started or ended (only
    /// matters where the server can't check dates itself). Remembers what it last saw.
    @MainActor static var lastActive: [UUID: Bool] = [:]
}

extension Notification.Name {
    /// Vacation settings were saved; `object` is the account's UUID.
    static let vacationDidChange = Notification.Name("vacationDidChange")
}

// MARK: - Answering from this Mac

extension ContentView {
    /// After new inbox mail is in (and the junk filter and rules have run): answers it, if the
    /// account's vacation is on and neither the server nor Gmail / Outlook is answering
    /// (ProviderVacation.swift). Returns what to say.
    func answerWhileAway(account: UUID, afterUID: UInt32) async -> String {
        let settings = Vacation.settings(for: account)
        guard afterUID > 0, settings.isActive(), !Vacation.isOnServer(account),
              !ProviderVacation.isWithProvider(account),
              let accountSettings = Accounts.account(account) else { return "" }
        let own = Set(([accountSettings.address] + Identities.all(for: accountSettings).map(\.address))
            .map { $0.lowercased() }.filter { !$0.isEmpty })
        let fresh = MailStore.forAccount(account).messages(in: .inbox)
            .filter { $0.uid > afterUID && !pendingRemovals.contains($0.id) }
        var sent = 0
        var answered: Set<String> = []
        for message in fresh.prefix(25) {   // a burst is answered over a few checks, never all at once
            let sender = message.senderAddress.lowercased()
            guard !answered.contains(sender),
                  Vacation.reasonNotToAnswer(message, own: own, settings: settings,
                                             repliedAt: Vacation.repliedAt(sender, account: account)) == nil
            else { continue }
            answered.insert(sender)
            let reply = Vacation.reply(to: message, settings: settings, account: account)
            do {
                try await Outbox.send(reply)
                Vacation.noteReplied(to: sender, subject: message.subject, account: account)
                sent += 1
            } catch OutboxError.sentButNotSaved {
                Vacation.noteReplied(to: sender, subject: message.subject, account: account)
                sent += 1
            } catch {
                postNotice(String(localized: "Couldn't send a vacation reply to \(sender). \(friendlyDescription(of: error))"), account: account)
                break
            }
        }
        guard sent > 0 else { return "" }
        return sent == 1 ? String(localized: "sent 1 vacation reply") : String(localized: "sent \(sent) vacation replies")
    }

    /// Every half minute: where the server holds the reply but can't check dates, a vacation
    /// starting or ending means its script must change.
    func vacationTick() {
        var changed: [AccountSettings] = []
        for account in Accounts.all {
            let active = Vacation.settings(for: account.id).isActive()
            if let last = Vacation.lastActive[account.id], last != active { changed.append(account) }
            Vacation.lastActive[account.id] = active
        }
        guard !changed.isEmpty else { return }
        let rules = Rules.all
        Task { for account in changed { await Sieve.sync(account, rules: rules) } }
    }

    /// The location bar's note: "Vacation replies on until Oct 20".
    var vacationNote: String? {
        let notes = accountsOnScreen.compactMap { account -> String? in
            let settings = Vacation.settings(for: account.id)
            guard settings.isActive() || settings.isWaiting() else { return nil }
            let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
            let start = settings.start.formatted(day)
            let what: String
            switch (settings.isWaiting(), settings.end.map { $0.formatted(day) }) {
            case (true, let end?): what = String(localized: "Vacation replies from \(start) until \(end)")
            case (true, nil): what = String(localized: "Vacation replies from \(start)")
            case (false, let end?): what = String(localized: "Vacation replies on until \(end)")
            case (false, nil): what = String(localized: "Vacation replies on")
            }
            return isAllInboxes ? String(localized: "\(account.label): \(what)", comment: "An account, then what's on for it") : what
        }
        return notes.isEmpty ? nil : notes.joined(separator: "   ")
    }
}

// MARK: - Settings ▸ Vacation

struct VacationSettingsView: View {
    @State private var accounts = Accounts.all
    @State private var accountID = Accounts.currentID
    @State private var settings = Vacation.Settings()
    @State private var saved = Vacation.Settings()
    @State private var hasEnd = false
    @State private var log: [Vacation.LogEntry] = []
    @State private var sieveStatus = Sieve.Status()
    /// Gmail or Outlook keeps the reply for this account (signed in with Google or Microsoft).
    @State private var providerNote = ""
    @State private var isTalkingToProvider = false
    /// Another account clicked while this one has unsaved changes.
    @State private var pendingSelection: UUID?
    /// Bumped when any account's settings change, so the list's statuses are read again.
    @State private var statusVersion = 0
    @Environment(RetroFocus.self) private var focus: RetroFocus?

    private let fieldWidth: CGFloat = 400
    private var account: AccountSettings? { accounts.first { $0.id == accountID } }

    // Every account at once, each with its status (as the Accounts tab lists them); the one
    // chosen is edited beside the list.
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            accountList
            editor
                .environment(\.retroSection, 1)
                .environment(\.retroAutosaves, false)
        }
        // Kept only with Save: the status line says so while there are changes.
        .onChange(of: settings != saved, initial: true) { _, unsaved in
            focus?.unsavedNote = unsaved ? String(localized: "Not saved yet: press Return (Save) to keep these changes.") : nil
        }
        .onDisappear { focus?.unsavedNote = nil }
        .padding(28)
        .frame(width: 820, alignment: .topLeading)
        .onAppear {
            load()
            refreshAllFromProviders()
        }
        .onChange(of: hasEnd) { _, on in settings.end = on ? (settings.end ?? settings.start) : nil }
        .onReceive(NotificationCenter.default.publisher(for: .sieveStatusDidChange)) { _ in
            sieveStatus = Sieve.status(for: accountID)
            statusVersion += 1
        }
        .alert(String(localized: "Save changes to \(account?.label ?? String(localized: "this account"))\u{2019}s vacation replies?"),
               isPresented: Binding(get: { pendingSelection != nil }, set: { if !$0 { pendingSelection = nil } }),
               presenting: pendingSelection) { next in
            Button("Save") {
                save()
                select(next)
            }
            Button("Don\u{2019}t Save", role: .destructive) { select(next) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You\u{2019}ve changed them without saving.")
        }
    }

    // MARK: The list

    var accountList: some View {
        let _ = statusVersion
        return AccountStatusList(accounts: accounts, selected: accountID, status: { account in
            // The account being edited shows what's in effect (as saved), not the edits.
            let status = statusLine(account.id == accountID ? saved : Vacation.settings(for: account.id), account: account)
            return .init(text: status.text, color: status.color)
        }, onSelect: { requestSelection($0) })
    }

    /// "Off", "On until Oct 24 · by Gmail", "From Oct 20 · from this Mac".
    func statusLine(_ settings: Vacation.Settings, account: AccountSettings) -> (text: String, color: Color?) {
        let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
        guard settings.isOn else { return (String(localized: "Off"), nil) }
        if let end = settings.end, !settings.isActive(), !settings.isWaiting() {
            return (String(localized: "Ended \(end.formatted(day))"), nil)
        }
        let start = settings.start.formatted(day)
        let when: String
        switch (settings.isWaiting(), settings.end.map { $0.formatted(day) }) {
        case (true, let end?): when = String(localized: "From \(start) until \(end)")
        case (true, nil): when = String(localized: "From \(start)")
        case (false, let end?): when = String(localized: "On until \(end)")
        case (false, nil): when = String(localized: "On")
        }
        let who: String
        if let kind = ProviderVacation.kind(for: account), ProviderVacation.isWithProvider(account.id) {
            who = String(localized: "by \(kind.name)", comment: "Who sends vacation replies: Gmail or Outlook")
        } else if Vacation.isOnServer(account.id) {
            who = String(localized: "by the server")
        } else {
            who = String(localized: "from this Mac")
        }
        return ("\(when) \u{00B7} \(who)", settings.isWaiting() ? Brand.amber : Brand.success)
    }

    func requestSelection(_ id: UUID) {
        guard id != accountID else { return }
        if settings != saved {
            pendingSelection = id
        } else {
            select(id)
        }
    }

    func select(_ id: UUID) {
        accountID = id
        load()
    }

    // MARK: The chosen account

    var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            RetroToggle("Send automatic replies while I\u{2019}m away", isOn: $settings.isOn)
                .font(Brand.mono(.headline, weight: .semibold))

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 14) {
                GridRow {
                    Text("From:").gridColumnAlignment(.trailing)
                    RetroDateField(date: $settings.start, id: "vacation.from")
                        .accessibilityLabel("Away from")
                }
                GridRow {
                    Text("Until:")
                    HStack {
                        RetroCheckbox(isOn: $hasEnd, id: "vacation.hasEnd") { EmptyView() }
                            .accessibilityLabel("Until a day")
                        if hasEnd {
                            RetroDateField(date: Binding(get: { settings.end ?? settings.start },
                                                         set: { settings.end = max($0, settings.start) }),
                                           id: "vacation.until")
                                .accessibilityLabel("Away until")
                            Text("(the whole day)").foregroundStyle(.secondary)
                        } else {
                            Text("until I turn it off").foregroundStyle(.secondary)
                        }
                    }
                }
                GridRow {
                    Text("Subject:")
                    RetroTextField(text: $settings.subject,
                                   prompt: providerKind == .outlook ? "Outlook uses \u{201C}Automatic reply:\u{201D} and their subject" : "Auto: and their subject")
                        .frame(width: fieldWidth)
                        .disabled(providerKind == .outlook)
                }
                GridRow(alignment: .top) {
                    Text("Message:")
                    RetroTextEditor(text: $settings.message, id: "vacation.message")
                        .frame(width: fieldWidth, height: 140)
                }
                GridRow {
                    Text("")
                    switch providerKind {
                    case .gmail:
                        Text("Gmail answers each sender at most once every 4 days.").foregroundStyle(.secondary)
                    case .outlook:
                        Text("Outlook answers each sender once while replies are on.").foregroundStyle(.secondary)
                    case nil:
                        RetroPicker("Answer each sender at most once every", selection: $settings.days,
                                    options: (1...30).map { ($0, $0 == 1 ? String(localized: "1 day") : String(localized: "\($0) days")) })
                    }
                }
            }
            .disabled(!settings.isOn)

            Text(providerNote.isEmpty ? howItWorks : providerNote)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: fieldWidth + 70, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                RetroButton("Revert") { load() }
                    .disabled(settings == saved)
                if isTalkingToProvider { ProgressView().controlSize(.small) }
                RetroButton(verbatim: settings.isOn && !saved.isOn ? String(localized: "Turn On") : String(localized: "Save"), id: "vacation.save") { save() }
                    .disabled(isTalkingToProvider || settings == saved || (settings.isOn && settings.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    // Return in a field saves, as before.
                    .background {
                        Button("") { save() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(isTalkingToProvider || settings == saved || (settings.isOn && settings.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                            .opacity(0)
                            .accessibilityHidden(true)
                    }
            }
            .frame(width: fieldWidth + 70)

            if !log.isEmpty {
                Divider()
                RetroHeading(Text("Answered from this Mac (\(log.count))"))
                ForEach(log.prefix(8), id: \.self) { entry in
                    HStack {
                        Text(entry.address).lineLimit(1)
                        Text(entry.subject).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Text(entry.date.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .frame(width: fieldWidth + 70)
                }
            }
        }
    }

    private var providerKind: ProviderVacation.Kind? { account.flatMap(ProviderVacation.kind(for:)) }

    /// Which way the reply is sent for this account, in plain words.
    var howItWorks: String {
        if let kind = providerKind {
            let base = String(localized: "\(kind.name) sends these replies itself, even when this Mac is off, following its own rules for lists and automatic mail.")
            return ProviderVacation.isWithProvider(accountID) || !settings.isOn
                ? base
                : base + String(localized: " (It doesn\u{2019}t have them yet: until it does, dumbmail answers from this Mac while it\u{2019}s open.)")
        }
        let isGmail = account?.isGmail ?? false
        let server = sieveStatus.state == .installed
        let base = String(localized: "Lists, bulk mail, other automatic replies, \u{201C}noreply\u{201D} senders, and mail you\u{2019}re only Bcc\u{2019}d on get no answer.")
        if server && Vacation.isOnServer(accountID) {
            return String(localized: "The server sends these replies, even when this Mac is off. ") + base
        }
        if server {
            return String(localized: "The server takes dumbmail\u{2019}s filters, so once saved it sends these replies itself, even when this Mac is off. ") + base
        }
        let who = isGmail ? String(localized: "Gmail only lets apps signed in with Google set its own replies (this account uses an app password)")
            : (account?.imapHost.contains("outlook") == true || account?.imapHost.contains("office365") == true)
            ? String(localized: "Outlook only lets apps signed in with Microsoft set its own replies")
            : String(localized: "This server doesn\u{2019}t take filters from apps")
        return String(localized: "\(who), so dumbmail sends them from this Mac, as new mail arrives, only while it\u{2019}s open and checking (closed times in office hours included). ") + base
    }

    /// Shows the account's settings; `askProvider`: and then Gmail's or Outlook's own.
    func load(askProvider: Bool = true) {
        accounts = Accounts.all
        settings = Vacation.settings(for: accountID)
        saved = settings
        hasEnd = settings.end != nil
        log = Vacation.log(for: accountID)
        sieveStatus = Sieve.status(for: accountID)
        providerNote = ""
        statusVersion += 1
        if askProvider { refreshFromProvider() }
    }

    /// The other signed-in accounts' statuses, from Gmail and Outlook (changed on the web, say);
    /// the account shown is read by `refreshFromProvider`.
    func refreshAllFromProviders() {
        for other in accounts where other.id != accountID && ProviderVacation.kind(for: other) != nil {
            Task {
                guard let current = try? await ProviderVacation.fetch(other, over: Vacation.settings(for: other.id)),
                      current != Vacation.settings(for: other.id), other.id != accountID else { return }
                Vacation.save(current, for: other.id)
                ProviderVacation.setWithProvider(true, for: other.id)
                statusVersion += 1
            }
        }
    }

    /// Gmail's or Outlook's own settings may have changed there: show what it has now.
    func refreshFromProvider() {
        guard let account, let kind = providerKind else { return }
        let id = account.id
        isTalkingToProvider = true
        Task {
            defer { isTalkingToProvider = false }
            do {
                let current = try await ProviderVacation.fetch(account, over: Vacation.settings(for: id))
                guard id == accountID, settings == saved else { return }   // moved on, or editing
                if current != saved {
                    Vacation.save(current, for: id)
                    ProviderVacation.setWithProvider(true, for: id)
                    settings = current
                    saved = current
                    hasEnd = current.end != nil
                    statusVersion += 1
                }
            } catch {
                guard id == accountID else { return }
                providerNote = String(localized: "Couldn\u{2019}t read \(kind.name)\u{2019}s vacation replies: \(friendlyDescription(of: error)) dumbmail answers from this Mac while it\u{2019}s open until \(kind.name) has them.")
            }
        }
    }

    func save() {
        Vacation.save(settings, for: accountID)
        focus?.confirm(String(localized: "\u{2713} Saved \(account?.label ?? String(localized: "this account"))\u{2019}s vacation replies."))
        let toGive = settings
        // (Not asking Gmail / Outlook here: it could answer with the settings being replaced.)
        load(askProvider: false)
        guard let account else { return }
        if let kind = providerKind {
            // Gmail or Outlook answers: give it the settings (on or off).
            let id = account.id
            isTalkingToProvider = true
            Task {
                defer { isTalkingToProvider = false }
                do {
                    try await ProviderVacation.push(toGive, to: account)
                    statusVersion += 1
                    if id == accountID {
                        providerNote = toGive.isOn ? String(localized: "Saved in \(kind.name): it sends these replies itself, even when this Mac is off.")
                                                   : String(localized: "Turned off in \(kind.name).")
                    }
                } catch {
                    if id == accountID {
                        providerNote = String(localized: "Couldn\u{2019}t save this in \(kind.name): \(friendlyDescription(of: error)) Until it\u{2019}s saved there, dumbmail answers from this Mac while it\u{2019}s open.")
                    }
                }
            }
        } else {
            let rules = Rules.all
            Task { await Sieve.sync(account, rules: rules) }
        }
    }
}
