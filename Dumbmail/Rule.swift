import SwiftUI

/// A rule (Eudora-style filtering): when new inbox mail matches a search (the same language as
/// the search field and saved searches), do one thing to it. Rules run in order; one that moves
/// a message (to a folder, Archive, Trash, or Junk) is the last to see it, while marking read,
/// flagging, and labeling let later rules look too.
///
/// Where they run: on servers that offer ManageSieve, dumbmail installs the rules it can
/// translate as a Sieve script (Sieve.swift), so they work even when dumbmail isn't open. The
/// rest, and every rule on other servers (Gmail, Outlook, iCloud), run in dumbmail as mail
/// arrives, right after the junk filter.
nonisolated struct Rule: Codable, Identifiable, Equatable, Sendable {
    enum Action: String, Codable, CaseIterable, Sendable {
        case moveToFolder, archive, delete, junk, markRead, flag, applyLabel

        var label: String {
            switch self {
            case .moveToFolder: return String(localized: "Move to folder")
            case .archive: return String(localized: "Archive")
            case .delete: return String(localized: "Move to Trash")
            case .junk: return String(localized: "Move to Junk")
            case .markRead: return String(localized: "Mark as read")
            case .flag: return String(localized: "Flag")
            case .applyLabel: return String(localized: "Label")
            }
        }

        /// Whether the message leaves the inbox (so later rules don't see it).
        var moves: Bool { self != .markRead && self != .flag && self != .applyLabel }
    }

    var id = UUID()
    var name: String
    var query: String
    var action: Action
    /// The folder for `.moveToFolder` (one of `account`'s).
    var folder: Folder?
    /// The account whose mail it looks at; nil for every account (not with `.moveToFolder`).
    var account: UUID?
    var isOn = true
    /// The label for `.applyLabel` (MailLabel.swift).
    var label: UUID?

    enum CodingKeys: String, CodingKey {
        case id, name, query, action, folder, account, isOn, label
    }

    /// Complete enough to run: a search to match, and a folder (in one account) when moving to one.
    var isUsable: Bool {
        guard !SearchQuery.parse(query).isEmpty else { return false }
        if action == .moveToFolder { return folder != nil && account != nil }
        if action == .applyLabel { return label != nil }
        return true
    }

    /// Whether it looks at this account's mail.
    func applies(to accountID: UUID) -> Bool {
        account.map { $0 == accountID } ?? true
    }
}

extension Rule {
    /// Rules saved by a version with fewer fields still load.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        query = try container.decodeIfPresent(String.self, forKey: .query) ?? ""
        action = try container.decodeIfPresent(Action.self, forKey: .action) ?? .markRead
        folder = try container.decodeIfPresent(Folder.self, forKey: .folder)
        account = try container.decodeIfPresent(UUID.self, forKey: .account)
        isOn = try container.decodeIfPresent(Bool.self, forKey: .isOn) ?? true
        label = try container.decodeIfPresent(UUID.self, forKey: .label)
    }
}

/// The rules, in order, app-wide, as JSON under `rules`.
nonisolated enum Rules {
    static let key = "rules"

    static var all: [Rule] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([Rule].self, from: data) else { return [] }
        return list
    }

    static func write(_ list: [Rule]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
        Task { @MainActor in NotificationCenter.default.post(name: .rulesDidChange, object: nil) }
    }

    /// The rules that look at an account's mail and can run, in order.
    static func applying(to account: UUID, in list: [Rule] = all) -> [Rule] {
        list.filter { $0.isOn && $0.isUsable && $0.applies(to: account) }
    }

    /// Those dumbmail runs itself for an account: the ones not installed on its server.
    static func runHere(for account: UUID, in list: [Rule] = all, installed: Set<UUID>) -> [Rule] {
        applying(to: account, in: list).filter { !installed.contains($0.id) }
    }

    /// A new rule's name: its search, shortened if long.
    static func defaultName(for query: String) -> String {
        SavedSearches.defaultName(for: query)
    }
}

/// What rules decided for a set of messages: which to mark and label, and where to move the rest.
nonisolated struct RulePlan: Sendable {
    var markRead: [UInt32] = []
    var flag: [UInt32] = []
    /// Labels to add, in the order first used.
    var labels: [(label: MailLabel, uids: [UInt32])] = []
    /// By destination, in the order first used.
    var moves: [(folder: Folder, uids: [UInt32])] = []
    /// One phrase per rule that did something ("2 to Receipts").
    var notes: [String] = []

    var isEmpty: Bool { markRead.isEmpty && flag.isEmpty && labels.isEmpty && moves.isEmpty }

    /// Runs `rules` in order over `candidates` (inbox UIDs). `matches` gives the UIDs a rule's
    /// search finds; `destination` the folder a moving rule sends mail to (nil: can't now);
    /// `label` a labeling rule's label (nil: it's been removed).
    static func make(rules: [Rule], candidates: Set<UInt32>, matches: (Rule) -> Set<UInt32>,
                     destination: (Rule) -> Folder?,
                     label: (Rule) -> MailLabel? = { _ in nil }) -> RulePlan {
        var plan = RulePlan()
        var remaining = candidates
        for rule in rules {
            guard !remaining.isEmpty else { break }
            let hits = matches(rule).intersection(remaining).sorted()
            guard !hits.isEmpty else { continue }
            let count = hits.count
            switch rule.action {
            case .markRead:
                plan.markRead += hits.filter { !plan.markRead.contains($0) }
                plan.notes.append(String(localized: "\(count) marked read"))
            case .flag:
                plan.flag += hits.filter { !plan.flag.contains($0) }
                plan.notes.append("\(count) flagged")
            case .applyLabel:
                guard let found = label(rule) else { continue }
                if let index = plan.labels.firstIndex(where: { $0.label.id == found.id }) {
                    plan.labels[index].uids += hits.filter { !plan.labels[index].uids.contains($0) }
                } else {
                    plan.labels.append((found, hits))
                }
                plan.notes.append(String(localized: "\(count) labeled \u{201C}\(found.name)\u{201D}"))
            case .moveToFolder, .archive, .delete, .junk:
                guard let folder = destination(rule) else { continue }
                if let index = plan.moves.firstIndex(where: { $0.folder.id == folder.id }) {
                    plan.moves[index].uids += hits
                } else {
                    plan.moves.append((folder, hits))
                }
                remaining.subtract(hits)
                switch rule.action {
                case .archive: plan.notes.append("\(count) archived")
                case .delete: plan.notes.append(String(localized: "\(count) to Trash"))
                case .junk: plan.notes.append(String(localized: "\(count) to Junk"))
                default: plan.notes.append("\(count) to \(folder.displayName)")
                }
            }
        }
        return plan
    }
}

extension Notification.Name {
    /// Rules were added, changed, reordered, or deleted.
    static let rulesDidChange = Notification.Name("rulesDidChange")
    /// Settings ▸ Rules ▸ Apply to Inbox Now. `userInfo["rule"]`: one rule's id, or none for all.
    static let applyRulesNow = Notification.Name("applyRulesNow")
}

extension ContentView {
    // MARK: - Rules

    /// After an inbox syncs: the junk filter, then rules, on what just arrived. Returns what to
    /// say in the status line.
    func processNewMail(in folder: Folder, account: UUID, afterUID: UInt32) async -> String {
        let junk = await filterNewMail(in: folder, account: account, afterUID: afterUID)
        guard folder.id == Folder.inbox.id, afterUID > 0 else { return junk }
        let rules = await runRules(account: account, afterUID: afterUID)
        let away = await answerWhileAway(account: account, afterUID: afterUID)   // Vacation.swift
        return [junk, rules, away].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    /// Runs rules on an account's inbox: on mail above `afterUID` (new mail: only the rules not
    /// installed on the server, which has already run those), or on everything here (`nil`:
    /// Apply to Inbox Now, every rule, or just `only`). Returns what to say ("" if nothing).
    func runRules(account: UUID, afterUID: UInt32?, only: UUID? = nil) async -> String {
        guard let settings = accounts.first(where: { $0.id == account }) else { return "" }
        let all = Rules.all
        var rules = afterUID == nil
            ? Rules.applying(to: account, in: all)
            : Rules.runHere(for: account, in: all, installed: Set(Sieve.status(for: account).installed))
        if let only { rules = rules.filter { $0.id == only } }
        guard !rules.isEmpty else { return "" }

        let store = MailStore.forAccount(account)
        let inbox = store.messages(in: .inbox).filter { !pendingRemovals.contains($0.id) }
        var candidates = Set(inbox.filter { message in afterUID.map { message.uid > $0 } ?? true }.map(\.uid))
        if afterUID != nil {
            // Put back by hand (⌘Z): left alone, as the junk filter does.
            candidates.subtract(filterExempt.filter { $0.account == account && $0.folder.id == Folder.inbox.id }.map(\.uid))
        }
        guard !candidates.isEmpty else { return "" }

        // Archive, Trash, and Junk wait until the server's folders are known, as triage does.
        let foldersKnown = specialFoldersKnown(for: settings)
        let labels = MailLabels.all
        let gmail = settings.isGmail
        let plan = RulePlan.make(
            rules: rules, candidates: candidates,
            matches: { rule in
                Set(store.search(SearchQuery.parse(rule.query), limit: 10_000)
                    .filter { $0.folder.id == Folder.inbox.id }.map(\.uid))
            },
            destination: { rule in
                switch rule.action {
                case .moveToFolder: return rule.folder
                case .archive: return foldersKnown ? settings.archiveFolder : nil
                case .delete: return foldersKnown ? settings.trashFolder : nil
                case .junk: return foldersKnown ? settings.junkFolder : nil
                case .markRead, .flag, .applyLabel: return nil
                }
            },
            label: { rule in rule.label.flatMap { id in labels.first { $0.id == id } } })
        guard !plan.isEmpty else { return "" }

        do {
            // Flags first, while the messages are still in the inbox.
            if !plan.markRead.isEmpty {
                try await MailClient.setFlag(.seen, to: true, uids: plan.markRead, in: .inbox, account: account)
                for uid in plan.markRead { store.setFlag(.seen, to: true, uid: uid, in: .inbox) }
                MailNotifications.shared.withdraw(plan.markRead.map { MessageRef(account: account, folder: .inbox, uid: $0) })
            }
            if !plan.flag.isEmpty {
                try await MailClient.setFlag(.flagged, to: true, uids: plan.flag, in: .inbox, account: account)
                for uid in plan.flag { store.setFlag(.flagged, to: true, uid: uid, in: .inbox) }
            }
            for (label, uids) in plan.labels {
                let key = label.key(gmail: gmail)
                try await MailClient.setLabel(key, gmail: gmail, to: true, uids: uids, in: .inbox, account: account)
                for uid in uids {
                    var keys = inbox.first { $0.uid == uid }?.labels ?? []
                    if !keys.contains(where: { gmail ? $0 == key : $0.lowercased() == key.lowercased() }) { keys.append(key) }
                    store.setLabels(keys, uid: uid, in: .inbox)
                }
            }
            var undoMoves: [UndoMove] = []
            for move in plan.moves {
                let newUIDs = try await MailClient.move(uids: move.uids, from: .inbox, to: move.folder, account: account)
                for uid in move.uids { store.deleteMessage(uid: uid, in: .inbox) }
                MailNotifications.shared.withdraw(move.uids.map { MessageRef(account: account, folder: .inbox, uid: $0) })
                if let undo = UndoMove(account: account, from: .inbox, to: move.folder, newUIDs: newUIDs) { undoMoves.append(undo) }
            }
            if !undoMoves.isEmpty {
                let moves = undoMoves
                registerUndo(UndoAction(name: "Rules", accountID: account, moves: Task { moves }))
            }
        } catch {
            // Nothing is wiped: what moved has moved; the next sync settles the cache.
            let problem = String(localized: "Couldn't finish running rules. \(friendlyDescription(of: error))")
            postNotice(problem, account: account)
            return problem
        }
        let notes = plan.notes.formatted(.list(type: .and))
        return plan.moves.isEmpty ? String(localized: "Rules: \(notes).") : String(localized: "Rules: \(notes). ⌘Z to undo.")
    }

    /// Settings ▸ Rules ▸ Apply to Inbox Now: every account's inbox (or the rule's account's).
    func applyRulesNow(_ note: Notification) {
        let only = note.userInfo?["rule"] as? UUID
        Task {
            var said: [String] = []
            for account in accounts {
                let text = await runRules(account: account.id, afterUID: nil, only: only)
                if !text.isEmpty { said.append(accounts.count > 1 ? "\(account.label): \(text)" : text) }
            }
            refreshUnreadCounts()
            await refresh()
            status = said.isEmpty ? String(localized: "No messages in the inbox match.") : said.joined(separator: "  ·  ")
        }
    }

    /// Rules changed: their copies on Sieve servers are brought up to date, a moment later
    /// (so a run of edits makes one upload).
    func rulesDidChange() {
        sieveSyncTask?.cancel()
        let accounts = self.accounts
        sieveSyncTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await Sieve.syncAll(accounts)
        }
    }

    /// Once per launch: finds out which servers take Sieve rules, and installs them there.
    func startSieveOnce() {
        guard !Sieve.startedThisLaunch else { return }
        Sieve.startedThisLaunch = true
        let accounts = self.accounts
        Task { await Sieve.syncAll(accounts) }
    }
}
