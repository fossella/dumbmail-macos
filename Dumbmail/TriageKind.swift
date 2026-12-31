import SwiftUI

/// Something to do to one or more messages.
enum TriageKind {
    case archive
    case delete
    case markRead(Bool)    // true: mark read, false: mark unread
    case flag(Bool)        // true: flag, false: unflag
    case move(Folder)
    case junk(Bool)        // true: Junk, false: Not Junk
}

/// A triage action on several messages, waiting for the person to confirm it.
struct PendingTriage: Identifiable {
    let id = UUID()
    let kind: TriageKind
    let ids: [MessageSummary.ID]
    /// How many of a delete's messages are already in Trash, and so go for good.
    var permanentCount = 0

    var question: String {
        let n = ids.count
        let one = n == 1
        switch kind {
        case .archive: return one ? String(localized: "Archive this message?") : String(localized: "Archive \(n) messages?")
        case .delete where permanentCount == n:
            return one ? String(localized: "Delete this message permanently?") : String(localized: "Delete \(n) messages permanently?")
        case .delete where permanentCount > 0:
            return String(localized: "Delete \(n) messages? \(permanentCount) already in Trash will be deleted permanently.")
        case .delete: return one ? String(localized: "Delete this message?") : String(localized: "Delete \(n) messages?")
        case .markRead(true): return one ? String(localized: "Mark this message as read?") : String(localized: "Mark \(n) messages as read?")
        case .markRead(false): return one ? String(localized: "Mark this message as unread?") : String(localized: "Mark \(n) messages as unread?")
        case .flag(true): return one ? String(localized: "Flag this message?") : String(localized: "Flag \(n) messages?")
        case .flag(false): return one ? String(localized: "Unflag this message?") : String(localized: "Unflag \(n) messages?")
        case .move(let folder):
            return one ? String(localized: "Move this message to \(folder.displayName)?") : String(localized: "Move \(n) messages to \(folder.displayName)?")
        case .junk(true): return one ? String(localized: "Mark this message as junk?") : String(localized: "Mark \(n) messages as junk?")
        case .junk(false): return one ? String(localized: "Mark this message as not junk?") : String(localized: "Mark \(n) messages as not junk?")
        }
    }

    var confirmLabel: String {
        switch kind {
        case .archive: return String(localized: "Archive")
        case .delete where permanentCount > 0: return String(localized: "Delete Permanently")
        case .delete: return String(localized: "Delete")
        case .markRead(true): return String(localized: "Mark as Read")
        case .markRead(false): return String(localized: "Mark as Unread")
        case .flag(true): return String(localized: "Flag")
        case .flag(false): return String(localized: "Unflag")
        case .move: return String(localized: "Move")
        case .junk(true): return String(localized: "Junk")
        case .junk(false): return String(localized: "Not Junk")
        }
    }

    var isDestructive: Bool {
        if case .delete = kind { return true }
        return false
    }
}

extension ContentView {

    // MARK: - Selection

    /// The messages a command acts on: the selection if several are selected, otherwise the
    /// message under the cursor. Always in list order.
    var targets: [MessageSummary.ID] {
        if selection.count > 1 { return orderedSelection }
        return selectedID.map { [$0] } ?? []
    }

    var orderedSelection: [MessageSummary.ID] {
        messages.map(\.id).filter { selection.contains($0) }
    }

    func index(of id: MessageSummary.ID?) -> Int? {
        guard let id else { return nil }
        return messages.firstIndex { $0.id == id }
    }

    /// A click puts the cursor on the message; a double-click opens it, filling the window (a
    /// draft opens in Compose). ⌘-click adds or removes it from the selection; ⇧-click selects
    /// everything between the last plain or ⌘-clicked message and this one.
    func click(_ id: MessageSummary.ID) {
        // Clicking the list takes the keyboard out of the search field.
        if searchFieldFocused { leaveSearchField() }
        let modifiers = NSEvent.modifierFlags
        // (The second click of a double-click: the first already put the cursor there.)
        if NSApp.currentEvent?.clickCount == 2, modifiers.isDisjoint(with: [.command, .shift]) {
            selection = []
            anchorID = id
            if isDraft(id) { editDraft(id) } else { openRow(id) }
            return
        }
        if modifiers.contains(.command) {
            if selection.isEmpty, let cursor = selectedID { selection = [cursor] }
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            selectedID = id
            anchorID = id
            collapseSelectionIfSingle()
        } else if modifiers.contains(.shift) {
            selectRange(to: id)
        } else {
            selection = []
            anchorID = id
            selectedID = id
        }
    }

    /// Selects everything from the anchor to `id`, and moves the cursor there.
    func selectRange(to id: MessageSummary.ID) {
        let anchor = anchorID ?? selectedID ?? id
        guard let start = index(of: anchor), let end = index(of: id) else { return }
        let ids = messages[min(start, end)...max(start, end)].map(\.id)
        selection = ids.count > 1 ? Set(ids) : []
        selectedID = id
        anchorID = anchor
    }

    /// The message `offset` rows from the cursor, stopping at the top and bottom.
    func messageID(movedBy offset: Int) -> MessageSummary.ID? {
        guard !messages.isEmpty else { return nil }
        let current = index(of: selectedID) ?? -1
        let next = min(max(current + offset, 0), messages.count - 1)
        return messages[next].id
    }

    /// ↑ and ↓, Page Up / Down, Home / End, and n, p in the mailbox: move the cursor, clear any
    /// selection, and close the open message.
    func moveCursor(by offset: Int) {
        guard let id = messageID(movedBy: offset) else { return }
        selectedID = id
        anchorID = id
        selection = []
        openedID = nil
        openMessage = nil
    }

    /// ⇧↑ and ⇧↓: grow or shrink the selection from the anchor.
    func extendSelection(by offset: Int) {
        guard let id = messageID(movedBy: offset) else { return }
        if anchorID == nil { anchorID = selectedID }
        selectRange(to: id)
    }

    /// n and p: reading a message, open the next or previous one, for reading straight through;
    /// in the mailbox, move the cursor (Return opens).
    func step(by offset: Int) {
        guard isReading else {
            moveCursor(by: offset)
            return
        }
        guard let id = messageID(movedBy: offset) else { return }
        selection = []
        anchorID = id
        openRow(id)
    }

    func selectAll() {
        guard messages.count > 1 else { return }
        selection = Set(messages.map(\.id))
        anchorID = messages.first?.id
    }

    /// A "selection" of one isn't a selection: put the cursor on that message instead.
    func collapseSelectionIfSingle() {
        guard selection.count < 2 else { return }
        if let survivor = selection.first {
            selectedID = survivor
            anchorID = survivor
        }
        selection = []
    }

    func clearSelection() {
        selection = []
        anchorID = selectedID
    }

    func rowStyle(for id: MessageSummary.ID) -> IndexRow.Style {
        if id == openedID { return .open }
        if selection.contains(id) { return .selected }
        if id == selectedID { return .cursor }
        return .plain
    }

    // MARK: - Asking

    /// On a real server, archive and delete must wait until its special folders are known;
    /// otherwise they'd create stand-in "Archive" and "Trash" folders (labels, in Gmail).
    var specialFoldersKnown: Bool {
        guard let account = currentAccount else { return false }
        return specialFoldersKnown(for: account)
    }

    func specialFoldersKnown(for account: AccountSettings) -> Bool {
        account.isTestServer || account.specialFolder(.trash) != nil
    }

    /// The same, for every account these messages belong to.
    func specialFoldersKnown(for ids: [MessageSummary.ID]) -> Bool {
        Set(ids.map(\.account)).allSatisfy { id in
            accounts.first { $0.id == id }.map { specialFoldersKnown(for: $0) } ?? false
        }
    }

    /// Runs a triage action, asking first if it affects more than one row. A collapsed
    /// conversation's row means its whole conversation in this folder (unless `wholeThreads`
    /// is off, as for the open message's own buttons).
    func request(_ kind: TriageKind, _ rows: [MessageSummary.ID], wholeThreads: Bool = true) {
        let ids = wholeThreads ? expandingThreads(rows) : rows
        guard !ids.isEmpty else { return }
        switch kind {
        case .archive, .delete, .junk:
            guard specialFoldersKnown(for: ids) else {
                status = String(localized: "Still looking up the server's folders. Try again in a moment.")
                return
            }
        case .move:
            // A folder belongs to one account.
            guard Set(ids.map(\.account)).count == 1 else {
                status = String(localized: "Messages from different accounts can't go to the same folder. Select one account's messages.")
                return
            }
        default:
            break
        }
        // Deleting from Trash can't be undone, so it always asks, even for one message.
        var permanent = 0
        if case .delete = kind {
            permanent = ids.filter { id in
                id.folder.id == Folder.localTrash.id || (account(of: id).map { $0.trashFolder.id == id.folder.id } ?? false)
            }.count
        }
        if rows.count > 1 || permanent > 0 {
            pendingTriage = PendingTriage(kind: kind, ids: ids, permanentCount: permanent)
        } else {
            perform(kind, ids)
        }
    }

    /// u and *: for one message, flips it. For several, marks them all read (or flagged) if
    /// any aren't yet, otherwise all unread (or unflagged).
    func requestToggle(_ flag: MessageFlag, _ rows: [MessageSummary.ID], wholeThreads: Bool = true) {
        let ids = wholeThreads ? expandingThreads(rows) : rows
        switch flag {
        case .seen: request(.markRead(shouldMarkRead(ids)), rows, wholeThreads: wholeThreads)
        case .flagged: request(.flag(shouldFlag(ids)), rows, wholeThreads: wholeThreads)
        }
    }

    func shouldMarkRead(_ ids: [MessageSummary.ID]) -> Bool {
        summaries(ids).values.contains { !$0.isSeen }
    }

    func shouldFlag(_ ids: [MessageSummary.ID]) -> Bool {
        summaries(ids).values.contains { !$0.isFlagged }
    }

    // MARK: - Doing

    /// Does a triage action. Messages can come from several accounts (All Inboxes, search
    /// results there): each account's go to its own Archive or Trash.
    /// Returns the server work for Archive and Delete, for anything that waits for it (the
    /// Cleaner, to say when it's done).
    @discardableResult
    func perform(_ kind: TriageKind, _ ids: [MessageSummary.ID]) -> [Task<[UndoMove], Never>] {
        let n = ids.count
        var work: [Task<[UndoMove], Never>] = []
        switch kind {
        case .archive:
            for (accountID, refs) in groupedByAccount(ids) {
                guard let account = accounts.first(where: { $0.id == accountID }) else { continue }
                let done = n == 1 ? String(localized: "Archived.") : String(localized: "Archived \(n) messages.")
                // Mail kept on this Mac only goes to its own Archive (LocalMail.swift).
                let local = refs.filter(\.folder.isLocal)
                let onServer = refs.filter { !$0.folder.isLocal }
                if let task = move(local, to: .localArchive, done: done, undoName: "Archive") { work.append(task) }
                if let task = move(onServer, to: account.archiveFolder, done: done, undoName: "Archive") { work.append(task) }
            }
        case .delete:
            for (accountID, refs) in groupedByAccount(ids) {
                guard let account = accounts.first(where: { $0.id == accountID }) else { continue }
                let local = refs.filter(\.folder.isLocal)
                let onServer = refs.filter { !$0.folder.isLocal }
                if !local.isEmpty { work.append(deleteLocally(local, count: n)) }
                if !onServer.isEmpty { work.append(delete(onServer, in: account, count: n)) }
            }
        case .markRead(let isRead):
            setFlag(.seen, to: isRead, ids: ids)
        case .flag(let isFlagged):
            setFlag(.flagged, to: isFlagged, ids: ids)
        case .move(let destination):
            noteRescuedFromJunk(ids, to: destination)
            move(ids, to: destination, done: n == 1 ? String(localized: "Moved to \(destination.displayName).")
                 : String(localized: "Moved \(n) messages to \(destination.displayName)."), undoName: "Move")
        case .junk(let isJunk):
            // Kept on this Mac only: the sender is marked (and learned from), and the message
            // goes to the local Trash, there being no junk folder here.
            let local = ids.filter(\.folder.isLocal)
            if !local.isEmpty {
                Task { await teachJunkFilter(local, isJunk: isJunk) }
                if isJunk { move(local, to: .localTrash, done: String(localized: "Moved to \(Folder.localTrash.displayName)."), undoName: "Junk") }
            }
            let onServer = ids.filter { !$0.folder.isLocal }
            if !onServer.isEmpty { markJunk(onServer, isJunk: isJunk) }
        }
        return work
    }

    /// Mail kept on this Mac only: to its Trash, or (already there) gone for good.
    func deleteLocally(_ ids: [MessageSummary.ID], count n: Int) -> Task<[UndoMove], Never> {
        let inTrash = ids.filter { $0.folder.id == Folder.localTrash.id }
        let elsewhere = ids.filter { $0.folder.id != Folder.localTrash.id }
        if !elsewhere.isEmpty {
            let done = n == 1 ? String(localized: "Moved to \(Folder.localTrash.displayName).") : String(localized: "Moved \(n) messages to \(Folder.localTrash.displayName).")
            if let task = move(elsewhere, to: .localTrash, done: done, undoName: "Delete") {
                if !inTrash.isEmpty { _ = removeFromList(inTrash, done: done) { [] } }
                return task
            }
        }
        let done = n == 1 ? String(localized: "Deleted permanently.") : String(localized: "Deleted \(n) messages permanently.")
        return removeFromList(inTrash, done: done) { [] }
    }

    /// One account's messages: those already in its Trash are deleted for good, the rest go to
    /// Trash. (Search results can be a mix.)
    @discardableResult
    func delete(_ ids: [MessageSummary.ID], in account: AccountSettings, count n: Int) -> Task<[UndoMove], Never> {
        let trash = account.trashFolder
        let inTrash = ids.filter { $0.folder.id == trash.id }
        let elsewhere = ids.filter { $0.folder.id != trash.id }
        let done = elsewhere.isEmpty
            ? (n == 1 ? String(localized: "Deleted permanently.") : String(localized: "Deleted \(n) messages permanently."))
            : (n == 1 ? String(localized: "Moved to \(trash.displayName).") : String(localized: "Moved \(n) messages to \(trash.displayName)."))
        // Only what went to Trash can come back.
        let undo = elsewhere.isEmpty ? nil : UndoTemplate(name: "Delete")
        // Gmail: Trash takes a message out of All Mail and every label too; those copies leave
        // the cache with it, rather than lingering until each of those folders is synced.
        let store = MailStore.forAccount(account.id)
        let isGmail = account.isGmail
        return removeFromList(ids, done: done, undo: undo) {
            // (Read before they move, off the main thread: there may be thousands.)
            let copies = isGmail ? await Task.detached {
                groupedByFolder(elsewhere).flatMap { store.messageIDs(uids: $0.uids, in: $0.folder) }
            }.value : []
            for group in groupedByFolder(inTrash) {
                try await MailClient.deletePermanently(uids: group.uids, in: group.folder, account: group.account)
            }
            var moves: [UndoMove] = []
            for group in groupedByFolder(elsewhere) {
                let newUIDs = try await MailClient.move(uids: group.uids, from: group.folder, to: trash, account: group.account)
                if let move = UndoMove(account: group.account, from: group.folder, to: trash, newUIDs: newUIDs) { moves.append(move) }
            }
            await Task.detached { store.deleteCopies(of: copies, except: trash) }.value
            return moves
        }
    }

    /// Moves one account's messages (from one folder or several) to `destination`, a folder of
    /// that account. Any already there stay put. `undo` (or a plain one named `undoName`) is
    /// what ⌘Z will take back.
    @discardableResult
    func move(_ ids: [MessageSummary.ID], to destination: Folder, done: String,
              undoName: String? = nil, undo: UndoTemplate? = nil) -> Task<[UndoMove], Never>? {
        let moving = ids.filter { $0.folder.id != destination.id }
        guard !moving.isEmpty else { return nil }
        let action = undo ?? undoName.map { UndoTemplate(name: $0) }
        return removeFromList(moving, done: done, undo: action) {
            var moves: [UndoMove] = []
            for group in groupedByFolder(moving) {
                let newUIDs = try await MailClient.move(uids: group.uids, from: group.folder, to: destination, account: group.account)
                if let move = UndoMove(account: group.account, from: group.folder, to: destination, newUIDs: newUIDs) { moves.append(move) }
            }
            return moves
        }
    }

    /// Takes messages out of the list right away, moves the cursor to the next remaining
    /// message, then does the server work. If one message was open and removed, the next one
    /// opens (Pine-style). With `undo`, the step goes on the Edit menu's undo stack at once
    /// (named, e.g. "Undo Archive"); it learns where the messages went when the server answers.
    ///
    /// The messages stay in the cache (hidden from the list by `pendingRemovals`) until the
    /// server confirms; only then are they removed from it (unless `keepsInCache`, as for a
    /// snooze kept on this Mac, which only hides them). If the server can't be reached or
    /// refuses, they simply come back into the list, downloaded text and all. If part of the
    /// work did happen on the server, the next sync notices: it checks every cached message's
    /// flags against the server, and any no longer there drop out. `failedVerb` names the
    /// action in "Couldn't …" when there's no undo step to name it. Returns the work, for
    /// anything that needs to wait for it.
    @discardableResult
    func removeFromList(_ ids: [MessageSummary.ID], done: String, undo: UndoTemplate? = nil,
                        keepsInCache: Bool = false, failedVerb verb: String? = nil,
                        _ operation: @escaping @Sendable () async throws -> [UndoMove]) -> Task<[UndoMove], Never> {
        let removed = Set(ids)
        guard !ids.isEmpty else { return Task { [] } }
        // (The messages may be inside a collapsed conversation, with no row of their own.)
        let firstIndex = messages.firstIndex(where: { removed.contains($0.id) }) ?? index(of: selectedID) ?? 0
        let account = ids[0].account
        let openWasRemoved = openedID.map { removed.contains($0) } ?? false
        let cursorWasRemoved = selectedID.map { removed.contains($0) } ?? false

        // Unread inbox messages going away take the menu counts and the Dock badge down now,
        // rather than when the server answers (the counts are recounted from the cache then).
        var unreadGone: [UUID: Int] = [:]
        var counted: Set<MessageSummary.ID> = []
        for summary in messages + folderMessages
        where removed.contains(summary.id) && !summary.isSeen && summary.id.folder.id == Folder.inbox.id {
            if counted.insert(summary.id).inserted { unreadGone[summary.id.account, default: 0] += 1 }
        }
        if !unreadGone.isEmpty {
            for (gone, count) in unreadGone { unreadCounts[gone] = max(0, (unreadCounts[gone] ?? 0) - count) }
            MailNotifications.shared.setBadge(unreadCounts.values.reduce(0, +))
        }

        pendingRemovals.formUnion(removed)
        messages.removeAll { removed.contains($0.id) }
        folderMessages.removeAll { removed.contains($0.id) }
        sentMessages.removeAll { removed.contains($0.id) }
        if groupsRows {
            settleList()
            rebuildRows()
        }
        selection.subtract(removed)
        collapseSelectionIfSingle()

        let nextID = messages.isEmpty ? nil : messages[min(firstIndex, messages.count - 1)].id
        if cursorWasRemoved {
            selectedID = nextID
            anchorID = nextID
        }
        if openWasRemoved {
            // Reading on: the next message takes its place on screen (without going back to
            // the mailbox in between); after several, or the last, back to the mailbox.
            openMessage = nil
            if ids.count == 1, let nextID {
                openedID = nextID
                Task { await open(nextID) }
            } else {
                openedID = nil
            }
        }

        let work = Task<[UndoMove], Never> {
            do {
                let moves = try await operation()
                // Done on the server: now out of the cache too, and their notifications withdrawn.
                if !keepsInCache {
                    // (Off the main thread: thousands at once, from the Cleaner, take a moment.)
                    let groups = groupedByFolder(ids)
                    await Task.detached {
                        for group in groups { MailStore.forAccount(group.account).deleteMessages(uids: group.uids, in: group.folder) }
                    }.value
                }
                MailNotifications.shared.withdraw(ids)
                pendingRemovals.subtract(removed)
                refreshUnreadCounts()
                // It works again: an earlier notice about this account is settled.
                if notice?.account == account { notice = nil }
                let moved = moves.reduce(0) { $0 + $1.uids.count }
                if undo?.isMoveOnly == true && moved == 0 {
                    status = String(localized: "\(done) (This server doesn\u{2019}t say where moved mail goes, so it can\u{2019}t be undone.)")
                } else {
                    status = done
                }
                return moves
            } catch {
                // Still in the cache, so they reappear; the next sync settles anything that did
                // happen on the server.
                pendingRemovals.subtract(removed)
                if isSearching { runSearch() } else { showCached(currentFolder) }
                let what = verb ?? Self.failedVerb(undo?.name)
                let why = friendlyDescription(of: error)
                // In the location bar, where it stays (the refresh soon rewrites the status line).
                postNotice(ids.count == 1 ? String(localized: "Couldn\u{2019}t \(what), so the message is back. \(why)")
                           : String(localized: "Couldn\u{2019}t \(what), so the \(ids.count) messages are back. \(why)"),
                           account: account)
                await refresh()
                return []
            }
        }
        if let undo {
            registerUndo(undo.step(accountID: account, moves: work))
        }
        return work
    }

    /// What failed, for "Couldn't …": from the undo step's name (none for permanent deletes).
    static func failedVerb(_ undoName: String?) -> String {
        switch undoName {
        case "Archive": return String(localized: "archive", comment: "Couldn’t … (what failed)")
        case "Delete": return String(localized: "delete", comment: "Couldn’t … (what failed)")
        case "Move": return String(localized: "move", comment: "Couldn’t … (what failed)")
        case "Junk": return String(localized: "move to Junk", comment: "Couldn’t … (what failed)")
        case "Not Junk": return String(localized: "move back to the inbox", comment: "Couldn’t … (what failed)")
        case nil: return String(localized: "delete permanently", comment: "Couldn’t … (what failed)")
        default: return String(localized: "do that", comment: "Couldn’t … (what failed)")
        }
    }

    /// Changes a flag in the list and the cache right away, then on the server.
    func setFlag(_ flag: MessageFlag, to isOn: Bool, ids: [MessageSummary.ID]) {
        // One pass over each list, and one transaction per folder, however many there are.
        let changing = Set(ids)
        func update(_ list: inout [MessageSummary]) {
            for position in list.indices where changing.contains(list[position].id) {
                switch flag {
                case .seen: list[position].isSeen = isOn
                case .flagged: list[position].isFlagged = isOn
                }
            }
        }
        update(&messages)
        update(&folderMessages)
        update(&sentMessages)
        for group in groupedByFolder(ids) {
            MailStore.forAccount(group.account).setFlag(flag, to: isOn, uids: group.uids, in: group.folder)
        }
        if groupsRows { rebuildRows() }   // a collapsed row shows its conversation's state (and flagged mail leaves bundles)
        if flag == .seen { refreshUnreadCounts() } else { WidgetFeed.update() }
        if flag == .seen && isOn { MailNotifications.shared.withdraw(ids) }
        Task {
            do {
                for group in groupedByFolder(ids) {
                    try await MailClient.setFlag(flag, to: isOn, uids: group.uids, in: group.folder, account: group.account)
                }
            } catch {
                postNotice(String(localized: "Couldn't update the server, so the change shows here only until the next sync. \(friendlyDescription(of: error))"),
                           account: ids.first?.account)
            }
        }
    }

    /// Replies to the open message (or, if none is open, the highlighted one), from the
    /// account it arrived in.
    func reply() {
        if let openMessage {
            var reply = MessageComposer.reply(to: openMessage, accountID: openedID?.account ?? accountID)
            reply.replyingTo = openedID
            draft = reply
            return
        }
        guard let id = selectedID else { return }
        Task {
            guard let raw = await loadRaw(id, account: id.account) else { return }
            var reply = MessageComposer.reply(to: MessageParser.parse(raw), accountID: id.account)
            reply.replyingTo = id
            draft = reply
        }
    }

    /// Reply to List (⌥⌘R, the list bar's button): a reply addressed to the list's posting
    /// address (List-Post) instead of the sender.
    func replyToList() {
        guard let openMessage, let address = MailingList.postingAddress(openMessage.listPost) else { return }
        var reply = MessageComposer.reply(to: openMessage, accountID: openedID?.account ?? accountID, sendingTo: address)
        reply.replyingTo = openedID
        draft = reply
    }

    /// Forwards the open message (or, if none is open, the highlighted one), attachments
    /// included, from the account it's in. If it hasn't been read to the end here, Send asks first.
    func forward() {
        if let openMessage, let openedID {
            startForward(openMessage, account: openedID.account,
                         unread: !hasReadToEnd(openMessage, account: openedID.account))
            return
        }
        guard let id = selectedID else { return }
        Task {
            guard let raw = await loadRaw(id, account: id.account) else { return }
            let message = MessageParser.parse(raw)
            startForward(message, account: id.account, unread: !hasReadToEnd(message, account: id.account))
        }
    }

    func startForward(_ message: ParsedMessage, account: UUID, unread: Bool) {
        var forwarded = MessageComposer.forward(message, accountID: account)
        forwarded.forwardsUnreadMessage = unread
        draft = forwarded
    }

    /// Redirects the open message (or, if none is open, the highlighted one): it goes on
    /// unchanged, still from its sender. Opens Compose for the recipients.
    func redirect() {
        guard let id = openedID ?? selectedID, !isDraft(id) else { return }
        Task {
            guard let raw = await loadRaw(id, account: id.account) else { return }
            draft = MessageComposer.redirect(raw, accountID: id.account)
        }
    }
}
