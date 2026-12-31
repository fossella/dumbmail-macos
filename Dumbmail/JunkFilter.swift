import SwiftUI

/// dumbmail's own junk filter, on top of the server's. It moves new inbox mail to the junk
/// folder when it's from:
/// - a sender marked with Junk (j, ⇧⌘J), or
/// - a list unsubscribed from, arriving more than two days after unsubscribing,
/// or when it reads like junk to the learning filter (JunkLearner.swift).
/// A sender marked Not Junk is never moved.
nonisolated struct JunkFilter: Sendable {
    /// Lowercased address → true for Junk, false for Not Junk.
    var markedSenders: [String: Bool]
    /// Lists left, by lowercased sender address.
    var leftLists: [String: LeftList]

    enum Reason: Equatable, Sendable {
        case markedJunk
        case ignoredUnsubscribe(LeftList)
        /// The learning filter's score (0.9 to 1).
        case looksLikeJunk(Double)
    }

    init(markedSenders: [MarkedSender], leftLists: [String: LeftList]) {
        var marks: [String: Bool] = [:]
        for sender in markedSenders { marks[sender.address.lowercased()] = sender.isJunk }
        self.markedSenders = marks
        self.leftLists = leftLists
    }

    /// Why a message is junk by its sender, or nil if it isn't (as far as these rules know).
    func reason(for message: MessageSummary) -> Reason? {
        let address = message.senderAddress.lowercased()
        guard !address.isEmpty else { return nil }
        switch markedSenders[address] {
        case false?: return nil
        case true?: return .markedJunk
        case nil: break
        }
        if let list = leftLists[address], list.ignoredRequest(messageDate: message.date) {
            return .ignoredUnsubscribe(list)
        }
        return nil
    }

    /// Whether the sender is marked Not Junk (so the learning filter leaves it alone too).
    func isMarkedNotJunk(_ message: MessageSummary) -> Bool {
        markedSenders[message.senderAddress.lowercased()] == false
    }

    /// Which of `messages` to move, with UIDs above `afterUID` only (mail that just arrived;
    /// anything older stays where the person left it).
    func junk(in messages: [MessageSummary], afterUID: UInt32) -> [(MessageSummary, Reason)] {
        messages.compactMap { message in
            guard message.uid > afterUID, let reason = reason(for: message) else { return nil }
            return (message, reason)
        }
    }

    /// "Moved 3 new messages to Spam (1 from a sender you marked as junk, 1 from a list you
    /// unsubscribed from, 1 that reads like junk)."
    static func summary(_ caught: [(MessageSummary, Reason)], folder: String) -> String {
        var marked = 0, lists = 0, learned = 0
        for (_, reason) in caught {
            switch reason {
            case .markedJunk: marked += 1
            case .ignoredUnsubscribe: lists += 1
            case .looksLikeJunk: learned += 1
            }
        }
        let count = caught.count == 1 ? String(localized: "1 new message") : String(localized: "\(caught.count) new messages")
        var why: [String] = []
        if marked > 0 { why.append(marked == 1 ? String(localized: "1 from a sender you marked as junk") : String(localized: "\(marked) from senders you marked as junk")) }
        if lists > 0 { why.append(lists == 1 ? String(localized: "1 from a list you unsubscribed from") : String(localized: "\(lists) from lists you unsubscribed from")) }
        if learned > 0 { why.append(learned == 1 ? String(localized: "1 that reads like junk") : String(localized: "\(learned) that read like junk")) }
        return String(localized: "Moved \(count) to \(folder) (\(why.formatted(.list(type: .and)))).", comment: "Junk filter: how many, where, and why")
    }
}

/// A sender marked Junk or Not Junk, as kept in the account's cache (`junk_senders`).
nonisolated struct MarkedSender: Identifiable, Sendable, Equatable {
    let address: String
    let isJunk: Bool
    let date: Date

    var id: String { address }
}

extension Notification.Name {
    /// Settings changed the junk senders or lists left of an account (userInfo "account": UUID).
    static let junkListsDidChange = Notification.Name("junkListsDidChange")
}

// MARK: - In the main window

extension ContentView {
    /// Whether a message is in its account's junk folder.
    func isInJunk(_ id: MessageSummary.ID) -> Bool {
        account(of: id).map { $0.junkFolder.id == id.folder.id } ?? false
    }

    /// j and ⇧⌘J: Not Junk when everything it acts on is in the junk folder, otherwise Junk.
    func junkCommandMarksJunk(_ ids: [MessageSummary.ID]) -> Bool {
        ids.isEmpty || !ids.allSatisfy(isInJunk)
    }

    var junkCommandLabel: String {
        junkCommandMarksJunk(targets) ? String(localized: "Junk") : String(localized: "Not Junk")
    }

    func requestJunk(_ ids: [MessageSummary.ID]) {
        request(.junk(junkCommandMarksJunk(ids)), ids)   // a collapsed conversation: all of it
    }

    /// An account's filter as it stands.
    func junkFilter(for account: UUID) -> JunkFilter {
        JunkFilter(markedSenders: markedSendersByAccount[account] ?? [], leftLists: leftListsBySender(for: account))
    }

    /// Reads every account's Junk and Not Junk senders from its cache.
    func reloadMarkedSenders() {
        var marks: [UUID: [MarkedSender]] = [:]
        for account in accounts {
            marks[account.id] = MailStore.forAccount(account.id).markedSenders()
        }
        markedSendersByAccount = marks
    }

    /// Junk: remembers the senders, teaches the learning filter, and moves the messages to the
    /// junk folder. Not Junk: remembers the senders (forgetting any unsubscribes from them,
    /// since their mail is wanted after all), teaches the filter, and moves any messages in the
    /// junk folder back to the inbox. Messages from several accounts (All Inboxes) are handled
    /// one account at a time.
    func markJunk(_ ids: [MessageSummary.ID], isJunk: Bool) {
        for (accountID, refs) in groupedByAccount(ids) {
            guard let account = accounts.first(where: { $0.id == accountID }) else { continue }
            markJunk(refs, isJunk: isJunk, in: account)
        }
    }

    func markJunk(_ ids: [MessageSummary.ID], isJunk: Bool, in account: AccountSettings) {
        let accountID = account.id
        let junkFolder = account.junkFolder
        Task {
            let addresses = await senderAddresses(of: ids, account: accountID)
            let store = MailStore.forAccount(accountID)
            // Learned before they move, while their UIDs still hold.
            await teachJunkFilter(ids, isJunk: isJunk)
            // What ⌘Z puts back: the marks as they were, and any unsubscribes Not Junk forgets.
            // (What the filter learned stays: marking it the other way teaches it again.)
            var undo = UndoTemplate(name: isJunk ? "Junk" : "Not Junk")
            let before = Dictionary((markedSendersByAccount[accountID] ?? []).map { ($0.address, $0.isJunk) },
                                    uniquingKeysWith: { first, _ in first })
            for address in addresses {
                undo.marksBefore[address] = .some(before[address])
                undo.marksAfter[address] = .some(isJunk)
            }
            store.markSenders(addresses, junk: isJunk)
            if !isJunk {
                undo.forgottenLists = (leftListsByAccount[accountID] ?? []).filter { addresses.contains($0.senderAddress) }
                for address in addresses { store.forgetLeftLists(from: address) }
                reloadLeftLists()
            }
            reloadMarkedSenders()

            // Sentence by sentence: what moved, then what happens to the senders' mail from now on.
            func joined(_ sentences: String?...) -> String { sentences.compactMap { $0 }.joined(separator: " ") }
            if isJunk {
                let later: String? = addresses.isEmpty ? nil : addresses.count == 1
                    ? String(localized: "New mail from \(addresses[0]) will go there too.")
                    : String(localized: "New mail from these \(addresses.count) senders will go there too.")
                let moved = ids.count == 1 ? String(localized: "Moved to \(junkFolder.displayName).")
                    : String(localized: "Moved \(ids.count) messages to \(junkFolder.displayName).")
                move(ids, to: junkFolder, done: joined(moved, later), undo: undo)
            } else {
                let inJunk = ids.filter(isInJunk)
                let note: String? = addresses.isEmpty ? nil : addresses.count == 1
                    ? String(localized: "Mail from \(addresses[0]) won\u{2019}t be treated as junk.")
                    : String(localized: "Mail from these \(addresses.count) senders won\u{2019}t be treated as junk.")
                if inJunk.isEmpty {
                    status = joined(String(localized: "Marked as not junk."), note)
                    if !addresses.isEmpty { registerUndo(undo.step(accountID: accountID, moves: Task { [] })) }
                } else {
                    let moved = inJunk.count == 1 ? String(localized: "Moved to the inbox.")
                        : String(localized: "Moved \(inJunk.count) messages to the inbox.")
                    move(inJunk, to: .inbox, done: joined(moved, note), undo: undo)
                }
            }
        }
    }

    /// Moving mail from the junk folder to the inbox by hand counts as Not Junk for its
    /// senders, so the filter doesn't move it straight back (and teaches the learning filter).
    func noteRescuedFromJunk(_ ids: [MessageSummary.ID], to destination: Folder) {
        guard destination.id == Folder.inbox.id else { return }
        let rescued = ids.filter(isInJunk)
        guard let accountID = rescued.first?.account else { return }
        Task {
            let addresses = await senderAddresses(of: rescued, account: accountID)
            MailStore.forAccount(accountID).markSenders(addresses, junk: false)
            reloadMarkedSenders()
            await teachJunkFilter(rescued, isJunk: false)
        }
    }

    /// The senders of some messages, lowercased, without repeats: from the list if it knows,
    /// otherwise from the downloaded message, otherwise from the server (messages cached by
    /// versions before sender addresses were kept).
    func senderAddresses(of ids: [MessageSummary.ID], account: UUID) async -> [String] {
        let store = MailStore.forAccount(account)
        var found: [String] = []
        var missing: [MessageSummary.ID] = []
        let listed = summaries(ids)
        for id in ids {
            if let known = listed[id]?.senderAddress, !known.isEmpty {
                found.append(known)
            } else if id == openedID, let openMessage, !openMessage.senderAddress.isEmpty {
                found.append(openMessage.senderAddress)
            } else if let raw = store.raw(uid: id.uid, in: id.folder) {
                found.append(MessageParser.parse(raw).senderAddress)
            } else {
                missing.append(id)
            }
        }
        for group in groupedByFolder(missing) {
            if let summaries = try? await MailClient.summaries(uids: group.uids, in: group.folder, account: group.account) {
                found.append(contentsOf: summaries.map(\.senderAddress))
            }
        }
        var seen: Set<String> = []
        return found.map { $0.lowercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// After the inbox syncs: moves mail that just arrived from junk senders, from lists that
    /// ignored an unsubscribe, or that reads like junk to the learning filter, to the junk
    /// folder. Done before the list is shown, so it never flashes up. Returns what to say in
    /// the status line ("" if nothing moved).
    func filterNewMail(in folder: Folder, account: UUID, afterUID: UInt32) async -> String {
        guard filterJunk, afterUID > 0, folder.id == Folder.inbox.id,
              let settings = accounts.first(where: { $0.id == account }),
              settings.isTestServer || settings.specialFolder(.trash) != nil
        else { return "" }
        let store = MailStore.forAccount(account)
        let exempt = filterExempt
        let filter = junkFilter(for: account)
        let arrived = store.messages(in: folder).filter { $0.uid > afterUID && !exempt.contains($0.id) }
        var caught = filter.junk(in: arrived, afterUID: afterUID)
        let byRule = Set(caught.map { $0.0.id })
        caught += await learnedJunk(arrived.filter { !byRule.contains($0.id) && !filter.isMarkedNotJunk($0) },
                                    in: folder, account: account)
        guard !caught.isEmpty else { return "" }
        let junkFolder = settings.junkFolder
        let uids = caught.map { $0.0.uid }
        do {
            let newUIDs = try await MailClient.move(uids: uids, from: folder, to: junkFolder, account: account)
            // Moved on the server: now out of the inbox's cache too.
            for uid in uids { store.deleteMessage(uid: uid, in: folder) }
            // ⌘Z puts them back (without changing any junk marks).
            if let move = UndoMove(account: account, from: folder, to: junkFolder, newUIDs: newUIDs) {
                registerUndo(UndoAction(name: "Junk Filter", accountID: account, moves: Task { [move] }))
                return String(localized: "\(JunkFilter.summary(caught, folder: junkFolder.displayName)) ⌘Z to undo.")
            }
            return JunkFilter.summary(caught, folder: junkFolder.displayName)
        } catch {
            // Still in the inbox's cache, so they stay in view (never wipe the cache here: offline,
            // nothing would come back). The next sync settles anything that did move.
            let problem = String(localized: "Couldn't move junk to \(junkFolder.displayName). \(friendlyDescription(of: error))")
            postNotice(problem, account: account)
            return problem
        }
    }
}
