import SwiftUI

/// One step on the window's undo stack (Edit ▸ Undo / Redo, ⌘Z / ⇧⌘Z): messages to move back
/// (archive, delete to Trash, move, Junk / Not Junk, the junk filter), plus junk marks and
/// unsubscribes to put back. Running a step registers its opposite, which is how Redo works.
///
/// The steps live in the window's own NSUndoManager, so the Edit menu names them ("Undo
/// Archive"), dims only when there's nothing to undo, and text fields keep their own typing
/// undo, as in Mail.
nonisolated struct UndoAction: Sendable {
    /// "Archive", "Delete", "Junk", … ("Undo Archive" in the Edit menu).
    let name: String
    let accountID: UUID
    /// The messages this step moves back: where they are now and where they came from. A task,
    /// because the server says where moved messages went only once the move has finished.
    let moves: Task<[UndoMove], Never>
    /// Junk marks to set when this step runs (nil: no mark), and the ones its opposite sets.
    var marks: [String: Bool?] = [:]
    var oppositeMarks: [String: Bool?] = [:]
    /// Unsubscribes that Not Junk forgot: recorded again by this step if `recordsLists`, else
    /// forgotten again.
    var lists: [LeftList] = []
    var recordsLists = true

    /// The step that undoes this one, once it has run (its moves are this step's, reversed).
    func opposite(moves reversed: Task<[UndoMove], Never>) -> UndoAction {
        UndoAction(name: name, accountID: accountID, moves: reversed,
                   marks: oppositeMarks, oppositeMarks: marks,
                   lists: lists, recordsLists: !recordsLists)
    }
}

/// What an action will put on the undo stack, before its server work has started: the step
/// gets its moves (a task) when the action runs.
nonisolated struct UndoTemplate: Sendable {
    let name: String
    /// Junk marks as they were (set by Undo) and as they are now (set by Redo).
    var marksBefore: [String: Bool?] = [:]
    var marksAfter: [String: Bool?] = [:]
    /// Unsubscribes the action forgot (Undo records them again).
    var forgottenLists: [LeftList] = []

    /// Nothing but moved messages, so nothing to undo if the server didn't say where they went.
    var isMoveOnly: Bool { marksBefore.isEmpty && forgottenLists.isEmpty }

    func step(accountID: UUID, moves: Task<[UndoMove], Never>) -> UndoAction {
        UndoAction(name: name, accountID: accountID, moves: moves,
                   marks: marksBefore, oppositeMarks: marksAfter,
                   lists: forgottenLists, recordsLists: true)
    }
}

/// Messages that went from `original` to `current`.
nonisolated struct UndoMove: Sendable {
    /// Whose messages (both folders are this account's).
    let account: UUID
    let original: Folder
    let current: Folder
    /// Each message's UID in `current`, by the UID it had in `original`.
    var currentUIDs: [UInt32: UInt32]

    var uids: [UInt32] { currentUIDs.values.sorted() }

    /// From a move's answer (old UID → new UID, from the server's COPYUID); nil if the server
    /// didn't say, in which case those messages can't be moved back.
    init?(account: UUID, from original: Folder, to current: Folder, newUIDs: [UInt32: UInt32]) {
        guard !newUIDs.isEmpty else { return nil }
        self.account = account
        self.original = original
        self.current = current
        self.currentUIDs = newUIDs
    }
}

/// The window's link to its undo manager: the object undo steps are registered against, and
/// what they need to remember between steps.
@MainActor
final class UndoCenter {
    /// Runs a step (set by ContentView when its window appears).
    var perform: ((UndoAction) -> Void)?
    /// Takes back a message waiting in Undo Send.
    var undoSend: (() -> Void)?
    /// Undo Send is registered against this, so it can be removed alone once the message goes.
    let sendTarget = SendTarget()
    /// Messages moved back by undo or redo get new UIDs: (folder, old UID) → new UID, so an
    /// older step still finds them (archive, then delete, then ⌘Z twice).
    var renames: [MessageRef: UInt32] = [:]
    /// The latest step's server work; the next one waits for it, since it may change UIDs.
    var lastWork: Task<Void, Never>?

    final class SendTarget {}

    /// Where a message is now, following any renames.
    func resolve(_ uid: UInt32, in folder: Folder, account: UUID) -> UInt32 {
        var current = uid
        var hops = 0
        while let next = renames[MessageRef(account: account, folder: folder, uid: current)], hops < 100 {
            current = next
            hops += 1
        }
        return current
    }
}

extension ContentView {
    /// The window's undo manager, which the Edit menu's Undo and Redo use.
    var undoManager: UndoManager? {
        windowHolder.window?.undoManager
    }

    /// Hooks the window's undo manager up, once the window is there.
    func setUpUndo() {
        undoCenter.perform = { step in runUndoStep(step) }
        undoCenter.undoSend = { undoSend() }
    }

    /// Puts a step on the undo stack, named for the Edit menu.
    func registerUndo(_ step: UndoAction) {
        guard let manager = undoManager else { return }
        if manager.levelsOfUndo == 0 { manager.levelsOfUndo = 50 }
        manager.registerUndo(withTarget: undoCenter) { center in
            MainActor.assumeIsolated { center.perform?(step) }
        }
        manager.setActionName(Self.undoTitle(step.name))
    }

    /// An undo step's name as Edit ▸ Undo shows it (the name itself is a key code compares).
    static func undoTitle(_ name: String) -> String {
        switch name {
        case "Archive": String(localized: "Archive", comment: "Edit ▸ Undo Archive")
        case "Delete": String(localized: "Delete", comment: "Edit ▸ Undo Delete")
        case "Move": String(localized: "Move", comment: "Edit ▸ Undo Move")
        case "Junk": String(localized: "Junk", comment: "Edit ▸ Undo Junk")
        case "Not Junk": String(localized: "Not Junk", comment: "Edit ▸ Undo Not Junk")
        case "Snooze": String(localized: "Snooze", comment: "Edit ▸ Undo Snooze")
        case "Send": String(localized: "Send", comment: "Edit ▸ Undo Send")
        case "Junk Filter": String(localized: "Junk Filter", comment: "Edit ▸ Undo Junk Filter")
        case "Rules": String(localized: "Rules", comment: "Edit ▸ Undo Rules")
        default: name
        }
    }

    /// Undo Send as an Edit menu item ("Undo Send"), while the message waits.
    func registerUndoSend() {
        guard let manager = undoManager else { return }
        manager.registerUndo(withTarget: undoCenter.sendTarget) { [undoCenter] _ in
            MainActor.assumeIsolated { undoCenter.undoSend?() }
        }
        manager.setActionName(Self.undoTitle("Send"))
    }

    /// The message went (or came back by other means): Undo Send leaves the menu.
    func removeUndoSend() {
        guard let manager = undoManager, !manager.isUndoing else { return }
        manager.removeAllActions(withTarget: undoCenter.sendTarget)
    }

    /// Clears everything undoable. (Not needed when switching accounts any more: every step
    /// knows its messages' account.)
    func clearUndo() {
        undoManager?.removeAllActions()
        undoCenter.renames = [:]
        undoCenter.lastWork = nil
    }

    /// Undo or Redo of a step: marks and unsubscribes at once, then the messages move back on
    /// the server. Its opposite is registered right away, which puts it on the redo stack while
    /// undoing (and back on the undo stack while redoing).
    func runUndoStep(_ step: UndoAction) {
        let redoing = undoManager?.isRedoing ?? false
        let reversed: Task<[UndoMove], Never>
        if accounts.contains(where: { $0.id == step.accountID }) {
            applyMarksAndLists(of: step)
            reversed = reverseMoves(of: step, redoing: redoing)
        } else {
            status = String(localized: "That account has been removed, so it can\u{2019}t be undone.")
            reversed = Task { [] }
        }
        registerUndo(step.opposite(moves: reversed))
    }

    func applyMarksAndLists(of step: UndoAction) {
        let store = MailStore.forAccount(step.accountID)
        for (address, mark) in step.marks {
            if let isJunk = mark {
                store.markSenders([address], junk: isJunk)
            } else {
                store.forgetSender(address)
            }
        }
        for list in step.lists {
            if step.recordsLists {
                store.recordUnsubscribe(list)
            } else {
                store.forgetLeftList(key: list.key)
            }
        }
        if !step.marks.isEmpty { reloadMarkedSenders() }
        if !step.lists.isEmpty { reloadLeftLists() }
    }

    /// Moves a step's messages back where they came from, after any earlier step's server work.
    /// Returns where they went, for the opposite step.
    func reverseMoves(of step: UndoAction, redoing: Bool) -> Task<[UndoMove], Never> {
        let center = undoCenter
        let previous = center.lastWork
        let hasMarks = !step.marks.isEmpty
        let name = Self.undoTitle(step.name)
        // Whole sentences, so each language can put the words where they go.
        func done(count: Int? = nil) -> String {
            switch (redoing, count) {
            case (true, let n?): String(localized: "Redid \(name) (\(n) messages).")
            case (true, nil): String(localized: "Redid \(name).")
            case (false, let n?): String(localized: "Undid \(name) (\(n) messages).")
            case (false, nil): String(localized: "Undid \(name).")
            }
        }
        let doing = redoing ? String(localized: "Redoing \(name)…") : String(localized: "Undoing \(name)…")
        func failed(_ why: String) -> String {
            redoing ? String(localized: "Couldn\u{2019}t redo \(name). \(why)") : String(localized: "Couldn\u{2019}t undo \(name). \(why)")
        }
        // Gmail's archive is All Mail, which a message never leaves: copying it to INBOX puts
        // the Inbox label back, whereas moving it out of All Mail could delete it.
        var allMailOfGmail: [UUID: Folder] = [:]
        for account in accounts {
            if let allMail = account.gmailAllMail { allMailOfGmail[account.id] = allMail }
        }
        let gmailAllMail = allMailOfGmail
        let work = Task<[UndoMove], Never> {
            await previous?.value
            let moves = await step.moves.value
            if moves.isEmpty {
                status = hasMarks ? done()
                    : redoing ? String(localized: "Couldn\u{2019}t redo \(name): the server didn\u{2019}t say where those messages went.")
                    : String(localized: "Couldn\u{2019}t undo \(name): the server didn\u{2019}t say where those messages went.")
                return []
            }
            status = doing
            var reversed: [UndoMove] = []
            var arrived: [MessageRef] = []
            do {
                for move in moves {
                    // Where each message is now (an earlier undo may have given it a new UID).
                    var byNow: [UInt32: UInt32] = [:]   // UID in `current` now → UID in `original` before
                    for (before, uid) in move.currentUIDs {
                        byNow[center.resolve(uid, in: move.current, account: move.account)] = before
                    }
                    let uids = byNow.keys.sorted()
                    let newUIDs: [UInt32: UInt32]
                    if let allMail = gmailAllMail[move.account], move.current.id == allMail.id {
                        // Copied: it's still in All Mail too, so its cached copy stays.
                        newUIDs = try await MailClient.copy(uids: uids, from: move.current, to: move.original, account: move.account)
                    } else {
                        newUIDs = try await MailClient.move(uids: uids, from: move.current, to: move.original, account: move.account)
                        let store = MailStore.forAccount(move.account)
                        for uid in uids { store.deleteMessage(uid: uid, in: move.current) }
                    }
                    for (now, back) in newUIDs {
                        if let before = byNow[now] {
                            center.renames[MessageRef(account: move.account, folder: move.original, uid: before)] = back
                        }
                        arrived.append(MessageRef(account: move.account, folder: move.original, uid: back))
                    }
                    if let opposite = UndoMove(account: move.account, from: move.current, to: move.original, newUIDs: newUIDs) {
                        reversed.append(opposite)
                    }
                }
            } catch {
                status = failed(friendlyDescription(of: error))
                await refresh()
                return reversed
            }
            // Put back by hand: the junk filter leaves these alone when they show up.
            filterExempt.formUnion(arrived)
            await refresh()
            status = arrived.count == 1 ? done() : done(count: arrived.count)
            if let first = messages.first(where: { arrived.contains($0.id) }) {
                selectedID = first.id
                anchorID = first.id
                selection = []
            }
            return reversed
        }
        center.lastWork = Task { _ = await work.value }
        return work
    }
}
