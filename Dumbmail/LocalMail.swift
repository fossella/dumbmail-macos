import Foundation

/// Labs ▸ Keep mail on this Mac only: POP3's way with mail, for servers that no longer offer
/// POP3. Mail arriving on the server is downloaded into the account's local mailboxes (On This
/// Mac) and deleted from the server, so the server holds as little as possible for as short a
/// time as possible. Per account, for the inbox only (what POP3 did) or every folder.
///
/// The safety rules:
/// - A message is deleted from the server only after its whole source is in the local mailbox,
///   read back and found identical, and written to disk.
/// - Local mailboxes are never synced, trimmed by Mail on This Mac, or emptied when an
///   account's server changes; they go in Back Up Everything. They are the only copy.
/// - Only mail that arrives after the mode is turned on moves by itself; what was already on
///   the server moves only with Move Now, after a question.
/// - Drafts (which Compose and Send Later look for on the server) and the snooze folder stay.
nonisolated enum LocalMail {
    enum Scope: String, Codable, Sendable, CaseIterable {
        case off
        /// New mail in the inbox, as POP3 did.
        case inbox
        /// New mail in every folder but Drafts and the snooze folder.
        case everything
    }

    /// One account's choice, and where "new" starts in each server folder: the highest UID
    /// there when it was first looked at with the mode on (under that folder's UIDVALIDITY).
    struct Settings: Codable, Sendable {
        var scope: Scope = .off
        var since: [String: Mark] = [:]

        struct Mark: Codable, Sendable {
            var uidValidity: Int64?
            var highestUID: UInt32
        }
    }

    // MARK: Settings

    private static func key(_ account: UUID) -> String { "localMail." + account.uuidString }

    static func settings(for account: UUID) -> Settings {
        UserDefaults.standard.data(forKey: key(account)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    static func save(_ settings: Settings, for account: UUID) {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: key(account)) }
    }

    /// The account's scope, if the experiment is on (off otherwise; local mail stays either way).
    static func scope(for account: UUID) -> Scope {
        LabsExperiment.localMail.isOn ? settings(for: account).scope : .off
    }

    /// Sets the scope. Turning it on marks where new mail starts in every folder already seen,
    /// so nothing already there moves until Move Now.
    static func setScope(_ scope: Scope, for account: UUID) {
        var settings = settings(for: account)
        settings.scope = scope
        settings.since = [:]
        if scope != .off {
            let store = MailStore.forAccount(account)
            for folder in store.cachedFolders() where !folder.isLocal {
                let state = store.folderState(folder)
                settings.since[hex(folder)] = .init(uidValidity: state.uidValidity, highestUID: state.highestUID)
            }
            store.ensureLocalFolder(.localInbox)
        }
        save(settings, for: account)
    }

    /// Whether mail in this server folder is moved to this Mac.
    static func covers(_ folder: Folder, account: AccountSettings) -> Bool {
        guard !folder.isLocal else { return false }
        switch scope(for: account.id) {
        case .off: return false
        case .inbox: return folder.isInbox
        case .everything:
            return folder.id != account.draftsFolder.id && folder.id != Snooze.settings(for: account.id).folder.id
        }
    }

    static func hex(_ folder: Folder) -> String { folder.id.map { String(format: "%02x", $0) }.joined() }

    // MARK: Where moved messages went

    private static let movedLock = NSLock()
    nonisolated(unsafe) private static var moved: [MessageRef: MessageRef] = [:]

    private static func noteMoved(_ pairs: [(from: UInt32, to: UInt32)], from folder: Folder, to destination: Folder, account: UUID) {
        movedLock.lock()
        defer { movedLock.unlock() }
        for pair in pairs {
            moved[MessageRef(account: account, folder: folder, uid: pair.from)] = MessageRef(account: account, folder: destination, uid: pair.to)
        }
    }

    /// Where a message moved to this Mac is now (a notification for it was shown before it moved).
    static func whereMoved(_ ref: MessageRef) -> MessageRef? {
        movedLock.lock()
        defer { movedLock.unlock() }
        return moved[ref]
    }

    // MARK: One at a time

    nonisolated(unsafe) private static var busy: Set<String> = []

    private static func claim(_ folder: Folder, account: UUID) -> Bool {
        movedLock.lock()
        defer { movedLock.unlock() }
        return busy.insert(account.uuidString + hex(folder)).inserted
    }

    private static func release(_ folder: Folder, account: UUID) {
        movedLock.lock()
        defer { movedLock.unlock() }
        busy.remove(account.uuidString + hex(folder))
    }

    /// Waits its turn for a folder (Move Now, behind an automatic move).
    private static func claimWaiting(_ folder: Folder, account: UUID) async throws {
        while !claim(folder, account: account) {
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    // MARK: Moving

    /// After a server folder's sync (and its junk filtering, rules, and notifications): moves
    /// what's arrived since the mode was turned on. The first look at a folder only marks where
    /// new mail starts. Returns how many moved.
    @discardableResult
    static func moveNewMail(in folder: Folder, account: AccountSettings) async -> Int {
        guard covers(folder, account: account) else { return 0 }
        let store = MailStore.forAccount(account.id)
        var settings = settings(for: account.id)
        let state = store.folderState(folder)
        let key = hex(folder)
        guard let mark = settings.since[key], mark.uidValidity == state.uidValidity else {
            settings.since[key] = .init(uidValidity: state.uidValidity, highestUID: state.highestUID)
            save(settings, for: account.id)
            return 0
        }
        let new = store.cachedUIDs(in: folder).filter { $0 > mark.highestUID }.sorted()
        guard !new.isEmpty, claim(folder, account: account.id) else { return 0 }   // (another move has it: next time)
        defer { release(folder, account: account.id) }
        return (try? await moveToThisMac(new, from: folder, to: .local(mirroring: folder), account: account.id)) ?? 0
    }

    /// Downloads these server messages into `destination` (a local folder) and deletes them
    /// from the server, a batch at a time: each batch's sources are stored, read back, and
    /// written to disk before any of that batch is deleted. A message that can't be fetched
    /// whole stays on the server. Returns how many moved.
    static func moveToThisMac(_ uids: [UInt32], from folder: Folder, to destination: Folder, account: UUID,
                              progress: @Sendable (Int) -> Void = { _ in }) async throws -> Int {
        guard !folder.isLocal, destination.isLocal, !uids.isEmpty else { return 0 }
        let store = MailStore.forAccount(account)
        var moved = 0
        for start in stride(from: 0, to: uids.count, by: 25) {
            try Task.checkCancellation()
            let batch = Array(uids[start..<min(start + 25, uids.count)])
            // The server's own description (flags and all), into the cache so sources can be kept.
            // (Trial over: what arrived since stays on the server, Trial.swift.)
            let summaries = try await MailClient.summaries(uids: batch, in: folder, account: account)
                .filter { Trial.mayKeep(arrivedAt: $0.date) }
            store.addFound(summaries, in: folder)
            let missing = summaries.map(\.uid).filter { store.raw(uid: $0, in: folder) == nil }
            if !missing.isEmpty { try await MailClient.downloadBodies(missing, in: folder, account: account) }
            let alreadyHere = summaries.map(\.uid).filter { whereMoved(MessageRef(account: account, folder: folder, uid: $0)) != nil }
            let items = summaries.compactMap { summary -> (summary: MessageSummary, raw: Data)? in
                guard !alreadyHere.contains(summary.uid),
                      let raw = store.raw(uid: summary.uid, in: folder), !raw.isEmpty else { return nil }
                return (summary, raw)
            }
            let kept = store.insertLocal(items, into: destination)
            if !kept.isEmpty {
                store.flushToDisk()
                noteMoved(kept, from: folder, to: destination, account: account)
            }
            let keptUIDs = kept.map(\.from) + alreadyHere
            guard !keptUIDs.isEmpty else { continue }
            try await deleteFromServer(keptUIDs, in: folder, account: account)
            store.deleteMessages(uids: keptUIDs, in: folder)
            moved += keptUIDs.count
            progress(moved)
        }
        if moved > 0 {
            await MainActor.run {
                NotificationCenter.default.post(name: .cachedMailDidChange, object: nil, userInfo: ["account": account])
            }
        }
        return moved
    }

    /// Deletes messages from the server for good. On Gmail, deleting from a folder only takes
    /// that label off (the message stays in All Mail), so they go to Gmail's Trash and are
    /// deleted there.
    private static func deleteFromServer(_ uids: [UInt32], in folder: Folder, account: UUID) async throws {
        guard let settings = Accounts.account(account), settings.isGmail, folder.id != settings.trashFolder.id else {
            try await MailClient.deletePermanently(uids: uids, in: folder, account: account)
            return
        }
        let trash = settings.trashFolder
        let inTrash = try await MailClient.move(uids: uids, from: folder, to: trash, account: account)
        // (If Gmail didn't say where they went, they wait in its Trash, which it empties after 30 days.)
        if !inTrash.isEmpty { try await MailClient.deletePermanently(uids: Array(inTrash.values), in: trash, account: account) }
    }

    /// Moves messages between local folders (Archive, Trash, Move to Folder). Returns each
    /// message's new UID; the old rows are left for the caller to drop, as after a server move.
    static func moveLocally(_ uids: [UInt32], from folder: Folder, to destination: Folder, account: UUID) -> [UInt32: UInt32] {
        let store = MailStore.forAccount(account)
        let items = uids.compactMap { uid -> (summary: MessageSummary, raw: Data)? in
            guard let summary = store.message(uid: uid, in: folder), let raw = store.raw(uid: uid, in: folder) else { return nil }
            return (summary, raw)
        }
        let kept = store.insertLocal(items, into: destination)
        store.flushToDisk()
        return Dictionary(kept.map { ($0.from, $0.to) }, uniquingKeysWith: { first, _ in first })
    }

    /// Move Now: every message already on the server in the folders covered, however old. Asks
    /// first (Labs pane). Reports (moved so far, total) as it goes.
    static func moveEverythingNow(account: AccountSettings, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> Int {
        var plan: [(folder: Folder, uids: [UInt32])] = []
        for folder in try await MailClient.listFolders(account: account.id) where covers(folder, account: account) {
            let uids = try await MailClient.allServerUIDs(in: folder, account: account.id)
            if !uids.isEmpty { plan.append((folder, uids)) }
        }
        let total = plan.reduce(0) { $0 + $1.uids.count }
        progress(0, total)
        var done = 0
        for entry in plan {
            let before = done
            try await claimWaiting(entry.folder, account: account.id)
            defer { release(entry.folder, account: account.id) }
            done += try await moveToThisMac(entry.uids, from: entry.folder, to: .local(mirroring: entry.folder),
                                            account: account.id) { moved in progress(before + moved, total) }
        }
        return done
    }

    /// How many messages Move Now would move (for its question).
    static func countOnServer(account: AccountSettings) async throws -> Int {
        var total = 0
        for folder in try await MailClient.listFolders(account: account.id) where covers(folder, account: account) {
            total += try await MailClient.messageCount(in: folder, account: account.id)
        }
        return total
    }

    /// Every-folder mode: other folders than the one on screen are only synced when visited, so
    /// every few minutes each covered folder is synced and its new mail moved.
    @MainActor static var lastSweep: [UUID: Date] = [:]

    @MainActor
    static func sweepIfDue(_ account: AccountSettings) {
        guard scope(for: account.id) == .everything, OfficeHours.isOpen(account.id) else { return }
        if let last = lastSweep[account.id], Date().timeIntervalSince(last) < 5 * 60 { return }
        lastSweep[account.id] = Date()
        Task.detached(priority: .utility) {
            guard let folders = try? await MailClient.listFolders(account: account.id) else { return }
            for folder in folders where covers(folder, account: account) && !folder.isInbox {
                guard (try? await MailClient.sync(folder, account: account.id)) != nil else { continue }
                await moveNewMail(in: folder, account: account)
            }
        }
    }
}

enum LocalMailError: Error, CustomStringConvertible {
    /// Mail kept on this Mac only can't go back to the server (that would undo the point).
    case staysOnThisMac
    /// A local message's source is missing (it should never be).
    case notHere

    var description: String {
        switch self {
        case .staysOnThisMac: return String(localized: "Mail kept on this Mac only can move only between its On This Mac mailboxes.")
        case .notHere: return String(localized: "This message isn\u{2019}t on this Mac.")
        }
    }
}

extension Folder {
    /// A mailbox on this Mac only: its name starts with a 0 byte, which no server name has.
    var isLocal: Bool { id.first == 0 }

    private static func local(_ name: [UInt8], displayName: String) -> Folder {
        Folder(id: [0] + Array("local/".utf8) + name, displayName: displayName)
    }

    /// On This Mac: where the inbox's mail goes.
    static let localInbox = local(Array("INBOX".utf8), displayName: String(localized: "On This Mac"))
    static let localArchive = local(Array("Archive".utf8), displayName: String(localized: "On This Mac/Archive"))
    static let localTrash = local(Array("Trash".utf8), displayName: String(localized: "On This Mac/Trash"))

    /// The local mailbox for a server folder's mail: On This Mac for the inbox, "On This Mac/…"
    /// for the rest.
    static func local(mirroring server: Folder) -> Folder {
        server.isInbox ? .localInbox : local(server.id, displayName: String(localized: "On This Mac/\(server.displayName)"))
    }
}
