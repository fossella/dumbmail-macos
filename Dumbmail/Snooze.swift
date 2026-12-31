import SwiftUI

/// Snooze (z): messages leave the list until a chosen time, then come back, marked unread.
///
/// Where snoozed mail is kept is chosen in Settings ▸ Snooze, the same for all accounts or each
/// account on its own:
/// - **On the server**: the message moves to a folder ("Snoozed" unless renamed), so it's out
///   of the inbox in every mail app, and comes back to the folder it came from when it's time.
///   Other apps show it in that folder meanwhile. Bringing it back needs dumbmail running
///   (here or, later, on another device).
/// - **On this Mac only**: nothing changes on the server; dumbmail just hides the message
///   (from its folder, the unread counts, and search) until it's time. Other apps and devices
///   still show it where it was.
///
/// How each snooze is kept is recorded with it, so changing the setting only affects new
/// snoozes. A snooze that comes due while office hours have the account closed waits for the
/// next open time or check, like new mail. Every snooze is listed in Mailbox ▸ Scheduled and
/// Snoozed, with Wake Now. The record of when each comes back is kept on this Mac (the
/// account's cache), so a message snoozed on the server shows up in another app's "Snoozed"
/// folder but only dumbmail on this Mac knows when to bring it back.
nonisolated enum Snooze {

    enum Storage: String, Codable, Sendable, CaseIterable {
        /// Moved to a folder on the server.
        case server
        /// Hidden on this Mac; left where it is on the server.
        case local
    }

    struct Settings: Codable, Equatable, Sendable {
        var storage: Storage = .server
        /// The server folder for `.server` (created when first needed).
        var folderName = Snooze.defaultFolderName

        static let standard = Settings()

        enum CodingKeys: String, CodingKey {
            case storage, folderName
        }

        /// The folder snoozed messages go to on the server.
        var folder: Folder { .named(Snooze.cleanFolderName(folderName)) }
    }

    static let defaultFolderName = "Snoozed"

    /// One snoozed message, as recorded in its account's cache.
    struct Record: Identifiable, Equatable, Sendable {
        /// The row in the cache's `snoozes` table.
        let id: Int64
        let account: UUID
        /// Where the message is while snoozed: its own folder (on this Mac only), or the
        /// server's Snoozed folder.
        let folder: Folder
        /// Its UID there; 0 if the server didn't say (no UIDPLUS), in which case it's found
        /// by Message-ID.
        let uid: UInt32
        /// Where it goes back to when it wakes (on the server).
        let returnFolder: Folder
        let wakeAt: Date
        let snoozedAt: Date
        let onServer: Bool
        let messageID: String
        let subject: String
        let sender: String
        /// The snooze it was part of (all the messages snoozed at once), for Undo.
        let batch: String

        var ref: MessageRef { MessageRef(account: account, folder: folder, uid: uid) }
    }

    /// What's recorded when a message is snoozed (the rest comes with the snooze).
    struct NewRecord: Sendable {
        let folder: Folder
        let uid: UInt32
        let returnFolder: Folder
        let onServer: Bool
        let messageID: String
        let subject: String
        let sender: String
    }

    // MARK: - Folder names

    /// The folder name as it will be used: trimmed, or the default if empty.
    static func cleanFolderName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? defaultFolderName : trimmed
    }

    /// Why a folder name won't do, or nil. Names are kept to plain ASCII (other characters
    /// need IMAP's modified UTF-7), without IMAP's wildcards and quotes, and not INBOX.
    static func folderNameProblem(_ name: String) -> String? {
        let clean = cleanFolderName(name)
        if clean.uppercased() == "INBOX" { return String(localized: "That's the inbox itself.") }
        if !clean.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) {
            return String(localized: "Use plain letters, digits, and punctuation (no accents or emoji).")
        }
        if clean.contains(where: { "*%\"\\&".contains($0) }) {
            return String(localized: "A folder name can't contain * % \" \\ or &.")
        }
        return nil
    }

    // MARK: - Saved settings

    // With "the same for all accounts", every account reads and writes one shared set of
    // settings, filed under `allAccountsID` (as office hours do).

    static let allAccountsID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    private static let sameForAllKey = "snoozeSameForAll"

    /// Settings ▸ Snooze ▸ The same for all accounts (the default).
    static var sameForAll: Bool {
        UserDefaults.standard.object(forKey: sameForAllKey) as? Bool ?? true
    }

    /// The id the settings are filed under: the shared one, or the account's own.
    static func filedUnder(_ id: UUID) -> UUID { sameForAll ? allAccountsID : id }

    private static func key(_ filed: UUID) -> String { "snooze.\(filed.uuidString)" }

    private static func load(filed: UUID) -> Settings? {
        guard let data = UserDefaults.standard.data(forKey: key(filed)) else { return nil }
        return try? JSONDecoder().decode(Settings.self, from: data)
    }

    private static func store(_ settings: Settings, filed: UUID) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: key(filed))
        }
    }

    static func settings(for account: UUID) -> Settings {
        load(filed: filedUnder(account)) ?? .standard
    }

    static func save(_ settings: Settings, for account: UUID) {
        store(settings, filed: filedUnder(account))
    }

    /// Switches between one set for all and each account on its own without changing what any
    /// account does: going to shared starts from `account`'s settings (if none are shared yet);
    /// going separate gives each account without its own settings the shared ones.
    static func setSameForAll(_ isOn: Bool, startingFrom account: UUID, accounts: [UUID]) {
        if isOn {
            if load(filed: allAccountsID) == nil { store(settings(for: account), filed: allAccountsID) }
        } else {
            let shared = load(filed: allAccountsID) ?? .standard
            for id in accounts where load(filed: id) == nil { store(shared, filed: id) }
        }
        UserDefaults.standard.set(isOn, forKey: sameForAllKey)
    }

    // MARK: - Waking

    /// Brings a snoozed message back: on the server, from the Snoozed folder to where it came
    /// from; on this Mac, it simply shows again. Marked unread unless `markUnread` is off (Undo
    /// and Wake Now leave it as it was). Returns where it is now, or nil if it's gone (deleted
    /// or moved elsewhere meanwhile, or the snooze was undone): its record is dropped either way.
    /// Throws if the server can't be reached; the record stays, to try again.
    static func wake(_ record: Record, markUnread: Bool) async throws -> [MessageRef]? {
        let store = MailStore.forAccount(record.account)
        guard record.onServer else {
            store.removeSnooze(record.id)
            guard store.hasMessage(uid: record.uid, in: record.folder) else { return nil }
            if markUnread {
                store.setFlag(.seen, to: false, uid: record.uid, in: record.folder)
                // (If this doesn't reach the server, the next sync shows it as read again.)
                try? await MailClient.setFlag(.seen, to: false, uids: [record.uid], in: record.folder, account: record.account)
            }
            return [record.ref]
        }

        // Found by Message-ID when there is one, so it doesn't matter what UID it has now.
        var uids: [UInt32] = []
        if !record.messageID.isEmpty {
            uids = try await MailClient.uids(withMessageID: record.messageID, in: record.folder, account: record.account)
        } else if record.uid > 0 {
            uids = [record.uid]
        }
        guard !uids.isEmpty else {
            store.removeSnooze(record.id)
            return nil
        }
        let newUIDs = try await MailClient.move(uids: uids, from: record.folder, to: record.returnFolder, account: record.account)
        for uid in uids { store.deleteMessage(uid: uid, in: record.folder) }
        store.removeSnooze(record.id)
        if markUnread, !newUIDs.isEmpty {
            try? await MailClient.setFlag(.seen, to: false, uids: Array(newUIDs.values), in: record.returnFolder,
                                          account: record.account)
        }
        return newUIDs.values.map { MessageRef(account: record.account, folder: record.returnFolder, uid: $0) }
    }
}

extension Snooze.Settings {
    /// Settings saved by a version with fewer of them still load: anything missing takes its default.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        storage = try container.decodeIfPresent(Snooze.Storage.self, forKey: .storage) ?? .server
        folderName = try container.decodeIfPresent(String.self, forKey: .folderName) ?? Snooze.defaultFolderName
    }
}

/// The times offered by Snooze and Send Later, Inbox-style: later today, this evening,
/// tomorrow morning, this weekend, next week; plus a date and time of your own.
nonisolated enum LaterTimes {
    struct Choice: Identifiable, Equatable, Sendable {
        let id: String
        let label: String
        let date: Date
    }

    static let morningHour = 8
    static let eveningHour = 18
    /// "Later today" isn't offered once it would land after this hour.
    static let latestLaterToday = 21

    static func choices(now: Date, calendar: Calendar) -> [Choice] {
        var result: [Choice] = []
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today }
        func at(_ day: Date, _ hour: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day.addingTimeInterval(TimeInterval(hour * 3600))
        }
        func add(_ id: String, _ label: String, _ date: Date) {
            guard date > now, !result.contains(where: { $0.date == date }) else { return }
            result.append(Choice(id: id, label: label, date: date))
        }

        // Later today: three hours on, rounded up to the hour, while it's still this evening
        // (and not 6 PM, which is offered as This Evening).
        let evening = at(today, eveningHour)
        if let later = calendar.date(byAdding: .hour, value: 3, to: now) {
            let parts = calendar.dateComponents([.year, .month, .day, .hour], from: later)
            if let hour = calendar.date(from: parts) {
                let rounded = hour < later ? hour.addingTimeInterval(3600) : hour
                if calendar.isDate(rounded, inSameDayAs: now), calendar.component(.hour, from: rounded) <= latestLaterToday,
                   rounded != evening {
                    add("later", String(localized: "Later Today"), rounded)
                }
            }
        }
        // This evening, if it's at least an hour away.
        if evening.timeIntervalSince(now) >= 3600 { add("evening", String(localized: "This Evening"), evening) }
        // Tomorrow morning.
        let tomorrow = at(day(1), morningHour)
        add("tomorrow", String(localized: "Tomorrow"), tomorrow)
        // This weekend: Saturday morning, on weekdays (on Friday that's tomorrow, already offered).
        let weekday = calendar.component(.weekday, from: now)   // 1 is Sunday, 7 Saturday
        if (2...6).contains(weekday) {
            add("weekend", String(localized: "This Weekend"), at(day(7 - weekday), morningHour))
        }
        // Next week: Monday morning (on Sunday that's tomorrow, already offered).
        let toMonday = (9 - weekday) % 7
        add("week", String(localized: "Next Week"), at(day(toMonday == 0 ? 7 : toMonday), morningHour))
        // Soonest first (late afternoon, Later Today can come after This Evening).
        return result.sorted { $0.date < $1.date }
    }
}

/// Snoozed messages waiting for a time to be chosen.
struct PendingSnooze: Identifiable {
    let id = UUID()
    let ids: [MessageSummary.ID]
}

/// Lets ⌘Z reach this window's Undo Snooze (registered against it).
@MainActor
final class SnoozeUndo {
    var undo: ((String) -> Void)?
}

extension MailClient {
    /// The UIDs in `folder` of messages with this Message-ID (finding a snoozed message again,
    /// whatever its UID is now). A folder that doesn't exist has none.
    nonisolated static func uids(withMessageID messageID: String, in folder: Folder, account: UUID) async throws -> [UInt32] {
        try await withConnection(account: account, doing: String(localized: "Finding a snoozed message in \(folder.displayName)")) { connection in
            try await uids(withMessageID: messageID, in: folder, connection)
        }
    }
}

extension ContentView {
    // MARK: - Snoozing

    /// z: there's something to snooze (drafts can't be).
    var canSnooze: Bool {
        !targets.isEmpty && !targets.allSatisfy { isDraft($0) }
    }

    /// z, Message ▸ Snooze…: asks until when. A collapsed conversation's row means its whole
    /// conversation in this folder.
    func requestSnooze(_ rows: [MessageSummary.ID], wholeThreads: Bool = true) {
        let ids = (wholeThreads ? expandingThreads(rows) : rows).filter { !isDraft($0) }
        // Snoozing works through the server (or hides mail the server still has), so not for
        // mail kept on this Mac only.
        guard !ids.contains(where: \.folder.isLocal) else {
            status = String(localized: "Mail kept on this Mac only can\u{2019}t be snoozed.")
            return
        }
        guard !ids.isEmpty else {
            status = rows.isEmpty ? String(localized: "Nothing to snooze.") : String(localized: "Drafts can't be snoozed.")
            return
        }
        pendingSnooze = PendingSnooze(ids: ids)
    }

    /// The question in the snooze sheet.
    func snoozeTitle(_ pending: PendingSnooze) -> String {
        pending.ids.count == 1 ? String(localized: "Snooze this message until:") : String(localized: "Snooze \(pending.ids.count) messages until:")
    }

    /// Snoozes messages until `wakeAt`, each account's the way its settings say. One ⌘Z wakes
    /// them all again.
    func snooze(_ ids: [MessageSummary.ID], until wakeAt: Date) {
        let batch = UUID().uuidString
        let now = Date.now
        let when = OfficeHours.when(wakeAt, now: now)
        let done = ids.count == 1 ? String(localized: "Snoozed until \(when).") : String(localized: "Snoozed \(ids.count) messages until \(when).")
        var works: [Task<[UndoMove], Never>] = []
        let known = knownMessages(ids)
        for (accountID, refs) in groupedByAccount(ids) {
            let settings = Snooze.settings(for: accountID)
            let store = MailStore.forAccount(accountID)
            func record(_ ref: MessageRef, at folder: Folder, uid: UInt32, onServer: Bool) -> Snooze.NewRecord {
                let message = known[ref]
                return Snooze.NewRecord(folder: folder, uid: uid, returnFolder: ref.folder, onServer: onServer,
                                        messageID: message?.messageID ?? "", subject: message?.subject ?? "",
                                        sender: message?.from ?? "")
            }
            switch settings.storage {
            case .local:
                let records = refs.map { record($0, at: $0.folder, uid: $0.uid, onServer: false) }
                works.append(removeFromList(refs, done: done, keepsInCache: true, failedVerb: "snooze") {
                    store.addSnoozes(records, wakeAt: wakeAt, snoozedAt: now, batch: batch)
                    return []
                })
            case .server:
                let folder = settings.folder
                // Already in the Snoozed folder: just a new time.
                let resnoozed = refs.filter { $0.folder.id == folder.id }
                for ref in resnoozed {
                    if let existing = store.snooze(in: ref.folder, uid: ref.uid) {
                        store.setSnoozeWake(existing.id, wakeAt: wakeAt, batch: batch)
                    } else {
                        // (Put there some other way: it goes back to the inbox.)
                        let message = known[ref]
                        let fresh = Snooze.NewRecord(folder: folder, uid: ref.uid, returnFolder: .inbox, onServer: true,
                                                     messageID: message?.messageID ?? "", subject: message?.subject ?? "",
                                                     sender: message?.from ?? "")
                        store.addSnoozes([fresh], wakeAt: wakeAt, snoozedAt: now, batch: batch)
                    }
                }
                let moving = refs.filter { $0.folder.id != folder.id }
                guard !moving.isEmpty else {
                    status = done
                    continue
                }
                var details: [MessageRef: Snooze.NewRecord] = [:]
                for ref in moving { details[ref] = record(ref, at: folder, uid: 0, onServer: true) }
                let movingDetails = details
                works.append(removeFromList(moving, done: done, failedVerb: "snooze") {
                    var moves: [UndoMove] = []
                    for group in groupedByFolder(moving) {
                        let newUIDs = try await MailClient.move(uids: group.uids, from: group.folder, to: folder, account: group.account)
                        // Recorded folder by folder, so a failure part-way loses no snooze already made.
                        let records = group.uids.map { uid -> Snooze.NewRecord in
                            let detail = movingDetails[MessageRef(account: group.account, folder: group.folder, uid: uid)]
                            return Snooze.NewRecord(folder: folder, uid: newUIDs[uid] ?? 0, returnFolder: group.folder,
                                                    onServer: true, messageID: detail?.messageID ?? "",
                                                    subject: detail?.subject ?? "", sender: detail?.sender ?? "")
                        }
                        store.addSnoozes(records, wakeAt: wakeAt, snoozedAt: now, batch: batch)
                        if let move = UndoMove(account: group.account, from: group.folder, to: folder, newUIDs: newUIDs) { moves.append(move) }
                    }
                    return moves
                })
            }
        }
        snoozeWork[batch] = Task {
            for work in works { _ = await work.value }
        }
        registerSnoozeUndo(batch: batch)
    }

    /// Edit ▸ Undo Snooze: wakes that snooze's messages straight away, as they were.
    func registerSnoozeUndo(batch: String) {
        guard let manager = undoManager else { return }
        if manager.levelsOfUndo == 0 { manager.levelsOfUndo = 50 }
        snoozeUndo.undo = { batch in undoSnooze(batch: batch) }
        manager.registerUndo(withTarget: snoozeUndo) { target in
            MainActor.assumeIsolated { target.undo?(batch) }
        }
        manager.setActionName(ContentView.undoTitle("Snooze"))
    }

    func undoSnooze(batch: String) {
        let work = snoozeWork[batch]
        Task {
            await work?.value   // the snooze itself may still be under way on the server
            snoozeWork[batch] = nil
            let records = accounts.flatMap { MailStore.forAccount($0.id).snoozes(batch: batch) }
            guard !records.isEmpty else {
                status = String(localized: "Couldn't undo Snooze: those messages aren't snoozed any more.")
                return
            }
            await wake(records, early: true, undoing: true)
        }
    }

    /// Brings snoozed messages back (see `Snooze.wake`). `early`: Undo or Wake Now, so they're
    /// left read or unread as they were. Each is tried once now; any that can't be reached are
    /// tried again in a couple of minutes.
    func wake(_ records: [Snooze.Record], early: Bool, undoing: Bool = false) async {
        let scheduler = LaterScheduler.shared
        var back: [Snooze.Record] = []
        var arrived: [MessageRef] = []
        var failure: (account: UUID, reason: String)?
        var tried = 0
        for record in records {
            let key = LaterScheduler.key(for: record)
            guard scheduler.begin(key, ignoringRetry: early) else { continue }
            tried += 1
            do {
                if let refs = try await Snooze.wake(record, markUnread: !early) {
                    back.append(record)
                    arrived += refs
                }
                scheduler.finish(key, failed: false)
            } catch {
                scheduler.finish(key, failed: true)
                failure = (record.account, friendlyDescription(of: error))
            }
        }
        // (All under way already, or waiting to try again: nothing to show yet.)
        guard tried > 0 else { return }
        // Brought back on purpose: the junk filter leaves them alone when they show up.
        filterExempt.formUnion(arrived)
        NotificationCenter.default.post(name: .laterDidChange, object: nil)
        refreshUnreadCounts()
        await refresh()
        if let failure {
            postNotice(String(localized: "Couldn't bring snoozed mail back. \(failure.reason) Trying again in a couple of minutes."),
                       account: failure.account)
        }
        if undoing {
            status = back.isEmpty ? String(localized: "Couldn't undo Snooze: those messages aren't snoozed any more.") : String(localized: "Undid Snooze.")
        } else if back.count == 1 {
            status = back[0].subject.isEmpty ? String(localized: "A snoozed message is back from snooze.")
                : String(localized: "\u{201C}\(back[0].subject)\u{201D} is back from snooze.")
        } else if back.count > 1 {
            status = String(localized: "\(back.count) snoozed messages are back.")
        }
        if let first = messages.first(where: { arrived.contains($0.id) }), !early || undoing {
            selectedID = first.id
            anchorID = first.id
            selection = []
        }
    }

    /// Messages snoozed on this Mac are left out of search results too (they're hidden until
    /// they wake; snoozes kept on the server are found in the Snoozed folder).
    func withoutLocalSnoozes(_ results: [MessageSummary]) -> [MessageSummary] {
        let accountsInResults = Set(results.map(\.account))
        let hidden = Set(accountsInResults.flatMap { MailStore.forAccount($0).locallySnoozed() })
        return hidden.isEmpty ? results : results.filter { !hidden.contains($0.id) }
    }
}
