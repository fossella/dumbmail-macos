import SwiftUI

/// Send Later (Eudora's queue, as scheduled sending): a message waits until a chosen time, then
/// goes out. Also how office hours hold sends until the next check, when they're set to.
///
/// A scheduled message is kept two ways: as a draft in the account's Drafts folder (as Undo
/// Send does), so it's never lost and shows in other mail apps; and as a file on this Mac with
/// everything needed to send it (`Scheduled`), in the app's support folder next to the caches
/// (left out of backups; sealed when mail saved on this Mac is encrypted, CacheEncryption.swift). It goes out when it's due and dumbmail is running, or as soon as
/// dumbmail opens after that. Just before sending, the draft is looked for: if it's been
/// deleted (in another app, say), the message isn't sent. Opening the draft to edit it takes it
/// off the schedule.
nonisolated enum SendLater {

    /// A file attached to a scheduled message.
    struct StoredAttachment: Codable, Sendable {
        var filename: String
        var mimeType: String
        var data: Data
    }

    /// One message waiting to go out.
    struct Scheduled: Codable, Identifiable, Sendable {
        var id: String { key }
        /// From its Message-ID (`SendLater.key`).
        let key: String
        /// When it goes (now, for a send held by office hours).
        var sendAt: Date
        /// Held by office hours: it goes once the account's mail hours (or a check) come round.
        var waitsForCheck: Bool
        let scheduledAt: Date
        /// Whether a copy was put in Drafts (not for a redirect), so a missing copy means it was deleted.
        var hasDraftCopy: Bool

        // The message, as Compose left it.
        var accountID: UUID
        var identityID: UUID?
        var to: String
        var cc: String
        var subject: String
        var body: String
        var inReplyTo: String?
        var references: String?
        var messageID: String
        var signatureBlock: String?
        var attachments: [StoredAttachment]
        /// A redirect: the original message and its sender.
        var redirectRaw: Data?
        var redirectFrom: String?
        /// Rich text (as the HTML written for it), and signing and encrypting. Nil in messages
        /// scheduled before these were kept.
        var richHTML: String?
        var sign: Bool?
        var encrypt: Bool?
        var secureWith: SecureMethod?

        init(draft: Draft, sendAt: Date, waitsForCheck: Bool, now: Date = .now) {
            let messageID = draft.messageID ?? MessageComposer.makeMessageID(for: Accounts.account(draft.accountID)?.address ?? "")
            key = SendLater.key(messageID)
            self.sendAt = sendAt
            self.waitsForCheck = waitsForCheck
            scheduledAt = now
            hasDraftCopy = !draft.isRedirect
            accountID = draft.accountID
            identityID = draft.identityID
            to = draft.to
            cc = draft.cc
            subject = draft.subject
            body = draft.body
            inReplyTo = draft.inReplyTo
            references = draft.references
            self.messageID = messageID
            signatureBlock = draft.signatureBlock
            attachments = draft.attachments.map { StoredAttachment(filename: $0.filename, mimeType: $0.mimeType, data: $0.data) }
            redirectRaw = draft.redirect?.raw
            redirectFrom = draft.redirect?.from
            richHTML = draft.rich.map { RichMail.html(from: $0.text) }
            sign = draft.sign
            encrypt = draft.encrypt
            secureWith = draft.secureWith
        }

        /// The message again, ready to send or to open in Compose.
        var draft: Draft {
            var draft = Draft(accountID: accountID)
            draft.identityID = identityID
            draft.to = to
            draft.cc = cc
            draft.subject = subject
            draft.body = body
            draft.inReplyTo = inReplyTo
            draft.references = references
            draft.messageID = messageID
            draft.signatureBlock = signatureBlock
            draft.attachments = attachments.map { OutgoingAttachment(filename: $0.filename, mimeType: $0.mimeType, data: $0.data) }
            draft.hasBeenSaved = hasDraftCopy
            if let redirectRaw {
                draft.redirect = RedirectedMessage(raw: redirectRaw, from: redirectFrom ?? "", subject: subject)
            }
            if let richHTML, let rich = RichMail.fromOurHTML(richHTML) { draft.rich = RichText(rich) }
            draft.sign = sign ?? false
            draft.encrypt = encrypt ?? false
            draft.secureWith = secureWith ?? .smime
            return draft
        }

        var shownSubject: String { subject.isEmpty ? String(localized: "(no subject)") : subject }
    }

    /// The same Message-ID however it's written ("<A@b>", "a@b"), for matching a draft to its schedule.
    static func key(_ messageID: String) -> String {
        var id = messageID.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.hasPrefix("<") { id.removeFirst() }
        if id.hasSuffix(">") { id.removeLast() }
        return id.lowercased()
    }

    /// Whether it should go now: its time has come, and, if office hours are holding it, the
    /// account is open.
    static func isDue(_ scheduled: Scheduled, now: Date, isOpen: (UUID) -> Bool) -> Bool {
        scheduled.sendAt <= now && (!scheduled.waitsForCheck || isOpen(scheduled.accountID))
    }

    // MARK: - Files

    static func folder() -> URL {
        let folder = MailStore.supportFolder().appendingPathComponent("Scheduled", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func fileURL(_ key: String) -> URL {
        let name = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? UUID().uuidString
        return folder().appendingPathComponent(String(name.prefix(200)) + ".json")
    }

    /// Every scheduled message, soonest first.
    static func all() -> [Scheduled] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(), includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { CacheEncryption.read($0).flatMap { try? JSONDecoder().decode(Scheduled.self, from: $0) } }
            .sorted { $0.sendAt < $1.sendAt }
    }

    static func find(_ key: String) -> Scheduled? {
        guard let data = CacheEncryption.read(fileURL(key)) else { return nil }
        return try? JSONDecoder().decode(Scheduled.self, from: data)
    }

    static func save(_ scheduled: Scheduled) throws {
        try CacheEncryption.write(JSONEncoder().encode(scheduled), to: fileURL(scheduled.key))
        changed()
    }

    /// Takes a message off the schedule (its draft stays). Returns whether it was scheduled.
    @discardableResult
    static func remove(_ key: String) -> Bool {
        let url = fileURL(key)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        try? FileManager.default.removeItem(at: url)
        changed()
        return true
    }

    private static func changed() {
        Task { @MainActor in NotificationCenter.default.post(name: .laterDidChange, object: nil) }
    }
}

extension Notification.Name {
    /// A message was scheduled or sent, or a snooze made or woken (Mailbox ▸ Scheduled and Snoozed).
    static let laterDidChange = Notification.Name("laterDidChange")
}

/// Keeps scheduled sends and snoozes from being done twice at once (two windows, or a tick
/// while Send Now is under way), and spaces out retries when the server can't be reached.
@MainActor
final class LaterScheduler {
    static let shared = LaterScheduler()

    /// How long to wait before trying again after a failure.
    static let retryDelay: TimeInterval = 120

    private var busy: Set<String> = []
    private var retryAt: [String: Date] = [:]

    static func key(for record: Snooze.Record) -> String { "snooze \(record.account.uuidString) \(record.id)" }
    static func key(for scheduled: SendLater.Scheduled) -> String { "send \(scheduled.key)" }

    /// Claims the job; false if it's already under way, or failed lately (unless `ignoringRetry`).
    func begin(_ key: String, now: Date = .now, ignoringRetry: Bool = false) -> Bool {
        guard !busy.contains(key) else { return false }
        if !ignoringRetry, let retry = retryAt[key], retry > now { return false }
        busy.insert(key)
        return true
    }

    func finish(_ key: String, failed: Bool, now: Date = .now) {
        busy.remove(key)
        retryAt[key] = failed ? now.addingTimeInterval(Self.retryDelay) : nil
    }

    func isBusy(_ key: String) -> Bool { busy.contains(key) }
}

extension OfficeHours {
    // Kept beside the other office hours settings (the same for all accounts, or each its own).
    private static func holdsSendsKey(_ account: UUID) -> String { "brainSaverHoldsSends.\(filedUnder(account).uuidString)" }

    /// Settings ▸ Office Hours ▸ Sending: wait for the next check, rather than going out at once.
    static func holdsSends(for account: UUID) -> Bool {
        UserDefaults.standard.bool(forKey: holdsSendsKey(account))
    }

    static func setHoldsSends(_ isOn: Bool, for account: UUID) {
        UserDefaults.standard.set(isOn, forKey: holdsSendsKey(account))
    }

    /// Whether a message from this account should wait for the next check now.
    static func holdsSendNow(from account: UUID, now: Date = .now) -> Bool {
        settings(for: account).isOn && holdsSends(for: account) && !isOpen(account, now: now)
    }
}

extension MailClient {
    /// Whether the account's Drafts folder still has a copy of this draft.
    nonisolated static func draftExists(messageID: String, account: AccountSettings) async throws -> Bool {
        try await withAccount(account, doing: String(localized: "Checking a scheduled message\u{2019}s draft is still there")) { connection in
            let drafts = try await resolveFolder(.drafts, for: account, connection)
            return try await !uids(withMessageID: messageID, in: drafts, connection).isEmpty
        }
    }
}

extension ContentView {
    // MARK: - Scheduling

    /// Send Later from Compose: into Drafts, and on the schedule.
    func scheduleSend(_ message: Draft, at sendAt: Date) {
        var message = message
        if !message.isRedirect { message.hasBeenSaved = true }
        let toSave = message
        Task { try? await DraftKeeper.shared.save(toSave) }
        let scheduled = SendLater.Scheduled(draft: message, sendAt: sendAt, waitsForCheck: false)
        do {
            try SendLater.save(scheduled)
            status = String(localized: "\u{201C}\(scheduled.shownSubject)\u{201D} will be sent \(OfficeHours.when(sendAt)). (Mailbox ▸ Scheduled and Snoozed)")
        } catch {
            postNotice(String(localized: "Couldn't schedule \u{201C}\(scheduled.shownSubject)\u{201D}. \(friendlyDescription(of: error)) It's in Drafts."),
                       account: message.accountID)
        }
    }

    /// After Undo Send: out now, or, if office hours hold sends and the account is closed,
    /// waiting for its next check (the copy in Drafts is already saved).
    func sendOrHold(_ message: Draft) async {
        guard OfficeHours.holdsSendNow(from: message.accountID) else {
            await deliver(message)
            return
        }
        let scheduled = SendLater.Scheduled(draft: message, sendAt: .now, waitsForCheck: true)
        do {
            try SendLater.save(scheduled)
            var when = String(localized: "the next check")
            if case .closed(let next?) = OfficeHours.state(for: message.accountID), next > .now {
                when += " (\(OfficeHours.when(next)))"
            }
            status = String(localized: "\u{201C}\(scheduled.shownSubject)\u{201D} will be sent at \(when). Office hours are holding sends.")
        } catch {
            await deliver(message)   // couldn't hold it, so it goes
        }
    }

    /// A draft opened for editing comes off the schedule (sending it again reschedules it).
    func unscheduleForEditing(_ opened: Draft) {
        guard let id = opened.messageID, SendLater.remove(SendLater.key(id)) else { return }
        let subject = opened.subject.isEmpty ? String(localized: "(no subject)") : opened.subject
        status = String(localized: "\u{201C}\(subject)\u{201D} is no longer scheduled. Send Later again to reschedule it.")
    }

    /// Every half minute (and at launch): sends what's due, and wakes snoozes that are due in
    /// accounts office hours have open.
    func laterTick() {
        let scheduler = LaterScheduler.shared
        let now = Date.now
        for scheduled in SendLater.all()
        where SendLater.isDue(scheduled, now: now, isOpen: { OfficeHours.isOpen($0, now: now) }) {
            let key = LaterScheduler.key(for: scheduled)
            guard !scheduler.isBusy(key), scheduler.begin(key, now: now) else { continue }
            Task {
                let failed = await deliverScheduled(scheduled)
                scheduler.finish(key, failed: failed)
            }
        }
        var due: [Snooze.Record] = []
        for account in accounts where OfficeHours.isOpen(account.id, now: now) {
            due += MailStore.forAccount(account.id).dueSnoozes(now: now)
        }
        // (wake claims each one, and skips any under way or waiting to retry.)
        if !due.isEmpty { Task { await wake(due, early: false) } }
    }

    /// Sends a scheduled message (when due, or Send Now). Returns whether it should be tried
    /// again later (the server couldn't be reached).
    func deliverScheduled(_ scheduled: SendLater.Scheduled) async -> Bool {
        let message = scheduled.draft
        let subject = "\u{201C}\(scheduled.shownSubject)\u{201D}"
        guard let account = Accounts.account(scheduled.accountID) else {
            SendLater.remove(scheduled.key)
            sendFailed(message, reason: OutboxError.accountRemoved.description)
            return false
        }
        // Its draft deleted meanwhile (in another app, say) means it shouldn't go.
        if scheduled.hasDraftCopy {
            do {
                if try await !MailClient.draftExists(messageID: scheduled.messageID, account: account) {
                    SendLater.remove(scheduled.key)
                    FailedSends.shared.remove(message)   // deleted on purpose, so not a failure
                    postNotice(String(localized: "\(subject) wasn't sent at its scheduled time: its draft has been deleted."), account: account.id)
                    return false
                }
            } catch {
                sendFailed(message, reason: String(localized: "\(friendlyDescription(of: error)) Trying again in a couple of minutes."))
                return true
            }
        }
        status = String(localized: "Sending \(subject)…")
        do {
            try await Outbox.send(message)
            SendLater.remove(scheduled.key)
            FailedSends.shared.remove(message)
            noteRecipients(of: message)
            discardDraftCopy(of: message)
            status = accounts.count > 1 ? String(localized: "Sent \(subject) from \(account.label), as scheduled.") : String(localized: "Sent \(subject), as scheduled.")
            return false
        } catch let error as OutboxError {
            SendLater.remove(scheduled.key)
            if case .sentButNotSaved = error {
                FailedSends.shared.remove(message)
                discardDraftCopy(of: message)
                status = error.description   // it did go out; only the Sent copy failed
            } else {
                sendFailed(message, reason: error.description)
            }
            return false
        } catch {
            sendFailed(message, reason: String(localized: "\(friendlyDescription(of: error)) Trying again in a couple of minutes."))
            return true
        }
    }

    /// Mailbox ▸ Scheduled and Snoozed: Send Now.
    func sendScheduledNow(_ scheduled: SendLater.Scheduled) {
        let scheduler = LaterScheduler.shared
        let key = LaterScheduler.key(for: scheduled)
        guard scheduler.begin(key, ignoringRetry: true) else { return }
        Task {
            let failed = await deliverScheduled(scheduled)
            scheduler.finish(key, failed: failed)
        }
    }

    /// Edit: off the schedule and into Compose (after the list closes).
    func editScheduled(_ scheduled: SendLater.Scheduled) {
        SendLater.remove(scheduled.key)
        isShowingLater = false
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            draft = scheduled.draft
        }
    }

    /// Don't Send: off the schedule; the draft stays in Drafts.
    func cancelScheduled(_ scheduled: SendLater.Scheduled) {
        SendLater.remove(scheduled.key)
        status = scheduled.hasDraftCopy
            ? String(localized: "\u{201C}\(scheduled.shownSubject)\u{201D} won't be sent. It's in Drafts.")
            : String(localized: "\u{201C}\(scheduled.shownSubject)\u{201D} won't be sent.")
    }

    /// What the list of scheduled and snoozed mail needs (LaterPicker.swift).
    var laterListActions: LaterListActions {
        LaterListActions(
            sendNow: { sendScheduledNow($0) },
            edit: { editScheduled($0) },
            cancelSend: { cancelScheduled($0) },
            wake: { record in Task { await wake([record], early: true) } }
        )
    }
}
