import SwiftUI
import AppKit

/// Unsubscribing from a mailing list, the way its own headers say to (never by hunting for
/// links in the message body).
///
/// - List-Unsubscribe (RFC 2369) lists addresses in angle brackets: mailto: and http(s): links.
/// - List-Unsubscribe-Post: List-Unsubscribe=One-Click (RFC 8058) means the https: address takes
///   a POST that unsubscribes at once, with no page to visit.
nonisolated enum Unsubscribe: Equatable, Sendable {
    /// An HTTPS address that unsubscribes when sent a POST: done in the background.
    case oneClick(URL)
    /// An email to send to the list's unsubscribe address.
    case email(to: String, subject: String, body: String)
    /// A web page to finish on, in the browser.
    case webPage(URL)

    /// The best way the message offers: one-click, then email, then a web page. Nil if it isn't
    /// from a list (or the header has nothing usable).
    static func method(for message: ParsedMessage) -> Unsubscribe? {
        method(listUnsubscribe: message.listUnsubscribe, listUnsubscribePost: message.listUnsubscribePost)
    }

    static func method(listUnsubscribe: String, listUnsubscribePost: String) -> Unsubscribe? {
        let found = links(in: listUnsubscribe)
        let isOneClick = listUnsubscribePost
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
            .contains("list-unsubscribe=one-click")
        if isOneClick, let https = found.first(where: { $0.scheme?.lowercased() == "https" }) {
            return .oneClick(https)
        }
        for link in found where link.scheme?.lowercased() == "mailto" {
            if let method = emailMethod(from: link) { return method }
        }
        if let web = found.first(where: { ["https", "http"].contains($0.scheme?.lowercased() ?? "") }) {
            return .webPage(web)
        }
        return nil
    }

    /// The <…> entries of a List-Unsubscribe header, in order. A long header may have been
    /// folded across lines, leaving spaces inside an address; those are removed.
    static func links(in header: String) -> [URL] {
        var result: [URL] = []
        var rest = Substring(header)
        while let open = rest.firstIndex(of: "<"),
              let close = rest[open...].firstIndex(of: ">") {
            let inside = rest[rest.index(after: open)..<close]
                .filter { !$0.isWhitespace }
            if let url = URL(string: String(inside)) { result.append(url) }
            rest = rest[rest.index(after: close)...]
        }
        return result
    }

    /// "mailto:leave@list.example?subject=unsubscribe" as the email to send.
    static func emailMethod(from link: URL) -> Unsubscribe? {
        guard let components = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return nil }
        let to = components.path.removingPercentEncoding ?? components.path
        guard to.contains("@"), !to.contains(",") else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name.lowercased() == name }?.value
        }
        return .email(to: to, subject: value("subject") ?? "unsubscribe", body: value("body") ?? "unsubscribe")
    }

    /// The list's name for display: the List-Id's description ("Weekly News"), else its id
    /// ("news.example.com"), else the sender.
    static func listName(for message: ParsedMessage) -> String {
        let id = message.listID.trimmingCharacters(in: .whitespaces)
        if let open = id.firstIndex(of: "<") {
            let description = id[..<open].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if !description.isEmpty { return description }
            if let close = id.lastIndex(of: ">"), open < close {
                return String(id[id.index(after: open)..<close])
            }
        }
        if !id.isEmpty { return id }
        return message.from
    }

    /// What identifies the list, for remembering it's been left: the List-Id's id
    /// ("news.example.com", lowercased), else the sender's address.
    static func listKey(for message: ParsedMessage) -> String {
        let id = message.listID.trimmingCharacters(in: .whitespaces)
        if let open = id.lastIndex(of: "<"), let close = id.lastIndex(of: ">"), open < close {
            let inside = id[id.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            if !inside.isEmpty { return inside.lowercased() }
        }
        if !id.isEmpty { return id.lowercased() }
        return message.senderAddress
    }

    /// Lists have to stop within two days (Gmail's and Yahoo's rule for bulk senders);
    /// mail dated later than that is a list ignoring the request.
    static let gracePeriod: TimeInterval = 2 * 24 * 60 * 60

    /// How the method is recorded.
    var recordedName: String {
        switch self {
        case .oneClick: return "one-click"
        case .email: return "email"
        case .webPage: return "web page"
        }
    }

    // MARK: - Doing it

    /// Sends the one-click unsubscribe request. Uses a session that keeps no cookies or cache,
    /// so the list learns nothing from earlier visits to its site.
    static func sendOneClick(to url: URL) async throws {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (_, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw UnsubscribeError.refused(status: status) }
    }
}

nonisolated enum UnsubscribeError: Error, CustomStringConvertible {
    case refused(status: Int)

    var description: String {
        switch self {
        case .refused(let status):
            return String(localized: "The list's server didn't accept it (HTTP \(status)).")
        }
    }
}

// MARK: - Lists left

/// A list left with the Unsubscribe button, as kept in the account's cache (`unsubscribed`).
nonisolated struct LeftList: Identifiable, Sendable, Equatable {
    /// The List-Id's id, or the sender's address when there's no List-Id.
    let key: String
    let name: String
    /// Lowercased, for spotting the list's mail in the message list.
    let senderAddress: String
    /// "one-click", "email", or "web page".
    let method: String
    let date: Date

    var id: String { key }

    /// Whether a message dated `messageDate` shows the list still mailing after being told
    /// to stop (allowing the grace period).
    func ignoredRequest(messageDate: Date?) -> Bool {
        guard let messageDate else { return false }
        return messageDate > date.addingTimeInterval(Unsubscribe.gracePeriod)
    }
}

// MARK: - Asking and offering (in any window)

/// An unsubscribe waiting for the person to confirm it.
struct PendingUnsubscribe: Identifiable {
    let id = UUID()
    let method: Unsubscribe
    let listName: String
    let listKey: String
    /// The account the list mails, which is the address being taken off it.
    let accountID: UUID
    let accountAddress: String
    /// For offering to archive the list's other messages afterwards.
    let senderAddress: String
    let folder: Folder
    /// Unsubscribing a second time from a list that kept mailing.
    let isAgain: Bool

    var question: String {
        isAgain
            ? String(localized: "Unsubscribe from \u{201C}\(listName)\u{201D} again?")
            : String(localized: "Unsubscribe from \u{201C}\(listName)\u{201D}?")
    }

    var confirmLabel: String {
        switch method {
        case .oneClick, .email: return String(localized: "Unsubscribe")
        case .webPage: return String(localized: "Open Unsubscribe Page")
        }
    }

    var explanation: String {
        let how: String
        switch method {
        case .oneClick(let url):
            how = String(localized: "dumbmail will tell the list\u{2019}s server (\(url.host() ?? String(localized: "the list"))) to take \(accountAddress) off the list. Nothing opens in your browser and no email is sent.")
        case .email(let to, _, _):
            how = String(localized: "dumbmail will send an unsubscribe email from \(accountAddress) to \(to). A copy goes in Sent.")
        case .webPage(let url):
            how = String(localized: "This list only offers a web page (\(url.host() ?? url.absoluteString)). It opens in your browser, where you finish unsubscribing \(accountAddress).")
        }
        return how + String(localized: "\n\nIf this is spam rather than a list you signed up for, delete it instead: unsubscribing tells a spammer your address works.")
    }
}

/// After unsubscribing: archive what the list already sent? Asked at once, from what's on this
/// Mac; the server is asked for the rest only once the answer is Archive.
struct PendingSenderArchive: Identifiable {
    let id = UUID()
    let sender: String
    let folder: Folder
    let account: UUID
    /// Messages from the sender already known here (the server may have more).
    let knownCount: Int

    var question: String {
        String(localized: "Archive the messages from \(sender) in \(folder.displayName)?")
    }

    var explanation: String {
        return knownCount == 0
            ? String(localized: "Everything from this sender in the folder, including this message. The server is asked for any not downloaded yet.")
            : String(localized: "Everything from this sender in the folder, including this message (\(knownCount) so far on this Mac). The server is asked for any not downloaded yet.")
    }
}

/// What the reader shows about the open message's list.
struct ListStatus {
    /// "Weekly News".
    var name: String
    /// Set if this list has been left.
    var left: LeftList?
    /// The list was left, and this message came after it should have stopped.
    var ignoredRequest: Bool
    /// The list says how to unsubscribe (false for a left list whose header has gone).
    var canUnsubscribe: Bool
}

/// Where an unsubscribe reports back: the window that asked (the main window, or a message
/// window). `say` gets each step for the status line or a notice; `offer` gets the "archive
/// what it already sent?" question to ask.
struct UnsubscribeReply {
    var say: (String) -> Void
    var problem: (String) -> Void
    var offer: (PendingSenderArchive) -> Void
}

extension View {
    /// The two unsubscribe questions, for whichever window asks them.
    func unsubscribeDialogs(pending: Binding<PendingUnsubscribe?>, archiveOffer: Binding<PendingSenderArchive?>,
                            unsubscribe: @escaping (PendingUnsubscribe) -> Void,
                            archive: @escaping (PendingSenderArchive) -> Void) -> some View {
        self
            .alert(pending.wrappedValue?.question ?? "",
                   isPresented: Binding(get: { pending.wrappedValue != nil }, set: { if !$0 { pending.wrappedValue = nil } }),
                   presenting: pending.wrappedValue) { request in
                Button(request.confirmLabel) { unsubscribe(request) }
                Button("Cancel", role: .cancel) {}
            } message: { request in
                Text(request.explanation)
            }
            .alert(archiveOffer.wrappedValue?.question ?? "",
                   isPresented: Binding(get: { archiveOffer.wrappedValue != nil }, set: { if !$0 { archiveOffer.wrappedValue = nil } }),
                   presenting: archiveOffer.wrappedValue) { offer in
                Button("Archive") { archive(offer) }
                Button("Not Now", role: .cancel) {}
            } message: { offer in
                Text(offer.explanation)
            }
    }
}

// MARK: - In the main window

extension ContentView {
    /// How the open message's list can be left, if it's from one.
    var unsubscribeMethod: Unsubscribe? {
        openMessage.flatMap { Unsubscribe.method(for: $0) }
    }

    var canUnsubscribe: Bool {
        unsubscribeMethod != nil
    }

    /// The list left that a message belongs to (in `account`): by List-Id, else by sender.
    func leftList(for message: ParsedMessage, account: UUID) -> LeftList? {
        let lists = leftListsByAccount[account] ?? []
        return lists.first { $0.key == Unsubscribe.listKey(for: message) }
            ?? lists.first { !$0.senderAddress.isEmpty && $0.senderAddress == message.senderAddress }
    }

    /// An account's lists left, by sender address (the most recent wins).
    func leftListsBySender(for account: UUID) -> [String: LeftList] {
        var bySender: [String: LeftList] = [:]
        for list in (leftListsByAccount[account] ?? []).reversed() where !list.senderAddress.isEmpty {
            bySender[list.senderAddress] = list
        }
        return bySender
    }

    /// For the message list: when the row's sender is a list that was left and this message
    /// came after it should have stopped, the date it was left; otherwise nil.
    func leftListDate(for summary: MessageSummary) -> Date? {
        let address = summary.senderAddress.lowercased()
        guard !address.isEmpty, let lists = leftListsByAccount[summary.account], !lists.isEmpty,
              let list = lists.first(where: { $0.senderAddress == address }),
              list.ignoredRequest(messageDate: summary.date) else { return nil }
        return list.date
    }

    /// For a reader's list bar; nil when the message isn't list mail.
    func listStatus(for message: ParsedMessage, ref: MessageRef) -> ListStatus? {
        let canLeave = Unsubscribe.method(for: message) != nil
        let left = leftList(for: message, account: ref.account)
        guard canLeave || left != nil else { return nil }
        let date = summary(ref)?.date
        return ListStatus(
            name: left?.name ?? Unsubscribe.listName(for: message),
            left: left,
            ignoredRequest: left?.ignoredRequest(messageDate: date) ?? false,
            canUnsubscribe: canLeave
        )
    }

    /// The main reader's list bar.
    var listStatus: ListStatus? {
        guard let openMessage, let openedID else { return nil }
        return listStatus(for: openMessage, ref: openedID)
    }

    /// Reads every account's lists left from its cache (at start, and after each change).
    func reloadLeftLists() {
        var lists: [UUID: [LeftList]] = [:]
        for account in accounts {
            lists[account.id] = MailStore.forAccount(account.id).leftLists()
        }
        leftListsByAccount = lists
    }

    /// What to ask before unsubscribing from a message's list (nil if it can't be left).
    func unsubscribeRequest(for message: ParsedMessage, ref: MessageRef) -> PendingUnsubscribe? {
        guard let method = Unsubscribe.method(for: message), let account = account(of: ref) else { return nil }
        return PendingUnsubscribe(
            method: method,
            listName: Unsubscribe.listName(for: message),
            listKey: Unsubscribe.listKey(for: message),
            accountID: account.id,
            accountAddress: account.address.isEmpty ? account.label : account.address,
            senderAddress: message.senderAddress,
            folder: ref.folder,
            isAgain: leftList(for: message, account: account.id) != nil
        )
    }

    /// The main window's replies go to its status line, notices, and dialogs.
    var mainUnsubscribeReply: UnsubscribeReply {
        UnsubscribeReply(say: { status = $0 },
                         problem: { postNotice($0, account: openedID?.account) },
                         offer: { pendingSenderArchive = $0 })
    }

    /// The bar's button, k, and ⇧⌘K in the main window: asks first, always.
    func requestUnsubscribe() {
        guard let openMessage, let openedID else { return }
        pendingUnsubscribe = unsubscribeRequest(for: openMessage, ref: openedID)
    }

    /// Unsubscribes (after the question was answered), offering at once to archive what the
    /// list already sent; then remembers the list, reporting to whichever window asked.
    func unsubscribe(_ request: PendingUnsubscribe, reply: UnsubscribeReply) {
        Task {
            // The archive question doesn't wait for the list's server: it goes up as soon as the
            // unsubscribe one has gone (a moment's pause, or the second alert can't show), and
            // the unsubscribe's own result follows in the status line.
            try? await Task.sleep(for: .milliseconds(250))
            offerToArchive(from: request.senderAddress, in: request.folder, account: request.accountID, reply: reply)
            var done = ""
            do {
                switch request.method {
                case .oneClick(let url):
                    reply.say(String(localized: "Unsubscribing from \u{201C}\(request.listName)\u{201D}…"))
                    try await Unsubscribe.sendOneClick(to: url)
                    done = String(localized: "Unsubscribed from \u{201C}\(request.listName)\u{201D}.")
                case .email(let to, let subject, let body):
                    reply.say(String(localized: "Sending the unsubscribe email…"))
                    var message = Draft(accountID: request.accountID)
                    message.to = to
                    message.subject = subject
                    message.body = body
                    try await Outbox.send(message)
                    done = String(localized: "Sent the unsubscribe email for \u{201C}\(request.listName)\u{201D}. Lists can take a couple of days to stop.")
                case .webPage(let url):
                    guard NSWorkspace.shared.open(url) else {
                        reply.problem(String(localized: "Couldn't open the unsubscribe page."))
                        return
                    }
                    done = String(localized: "Opened the unsubscribe page for \u{201C}\(request.listName)\u{201D} in your browser.")
                }
            } catch let error as OutboxError {
                if case .sentButNotSaved = error {
                    done = String(localized: "Sent the unsubscribe email (but couldn't save a copy in Sent).")
                } else {
                    reply.problem(String(localized: "Couldn't unsubscribe: \(error.description)"))
                    return
                }
            } catch let error as UnsubscribeError {
                reply.problem(String(localized: "Couldn't unsubscribe: \(error.description)"))
                return
            } catch {
                reply.problem(String(localized: "Couldn't unsubscribe: \(friendlyDescription(of: error))"))
                return
            }
            reply.say(done)
            // Remembered in the account's cache, so later mail from the list is recognized.
            MailStore.forAccount(request.accountID).recordUnsubscribe(LeftList(
                key: request.listKey,
                name: request.listName,
                senderAddress: request.senderAddress,
                method: request.method.recordedName,
                date: .now
            ))
            reloadLeftLists()
        }
    }

    /// Offers to clear out the sender's messages in the folder, unless that folder is Archive
    /// or Trash (where there's nothing to tidy). Asks straight away; the server is searched
    /// once the answer is Archive (`archiveOffered`).
    func offerToArchive(from sender: String, in folder: Folder, account: UUID, reply: UnsubscribeReply) {
        guard let current = accounts.first(where: { $0.id == account }) else { return }
        guard !sender.isEmpty else {
            reply.say(String(localized: "No sender address, so there's nothing to archive."))
            return
        }
        guard folder.id != current.archiveFolder.id, folder.id != current.trashFolder.id else { return }
        let known = MailStore.forAccount(account).uids(fromAddress: sender, in: folder).count
        reply.offer(PendingSenderArchive(sender: sender, folder: folder, account: account, knownCount: known))
    }

    /// The bar's Archive All… on a list already left.
    func archiveFromSender(of message: ParsedMessage, ref: MessageRef, reply: UnsubscribeReply) {
        offerToArchive(from: message.senderAddress, in: ref.folder, account: ref.account, reply: reply)
    }

    func archiveFromOpenSender() {
        guard let openMessage, let openedID else { return }
        archiveFromSender(of: openMessage, ref: openedID, reply: mainUnsubscribeReply)
    }

    /// The bar's Forget: no longer treat a message's list as left. Returns what to say.
    @discardableResult
    func forgetLeftList(of message: ParsedMessage, ref: MessageRef) -> String {
        guard let list = leftList(for: message, account: ref.account) else { return "" }
        MailStore.forAccount(ref.account).forgetLeftList(key: list.key)
        reloadLeftLists()
        return String(localized: "Forgot unsubscribing from \u{201C}\(list.name)\u{201D}.")
    }

    func forgetLeftList() {
        guard let openMessage, let openedID else { return }
        status = forgetLeftList(of: openMessage, ref: openedID)
    }

    /// Archives what the list sent, after Archive (from any window): asks the server for the
    /// sender's messages not here yet (the cache may not know every message's sender address,
    /// or hold every message), then archives them all. Returns a problem to show at once, or nil;
    /// the rest is reported in the status line.
    @discardableResult
    func archiveOffered(_ offer: PendingSenderArchive) -> String? {
        guard let account = accounts.first(where: { $0.id == offer.account }), specialFoldersKnown(for: account) else {
            return String(localized: "Still looking up the server's folders, so nothing was archived.")
        }
        Task {
            status = String(localized: "Looking for messages from \(offer.sender)…")
            var note = ""
            do {
                try await MailClient.refreshSender(offer.sender, in: offer.folder, account: offer.account)
            } catch {
                note = String(localized: "Couldn't ask the server, so only messages already on this Mac were looked at.")
            }
            let ids = MailStore.forAccount(offer.account).uids(fromAddress: offer.sender, in: offer.folder)
                .map { MessageRef(account: offer.account, folder: offer.folder, uid: $0) }
            guard !ids.isEmpty else {
                let nothing = String(localized: "Nothing from \(offer.sender) in \(offer.folder.displayName).")
            status = note.isEmpty ? nothing : nothing + " " + note
                return
            }
            perform(.archive, ids)
            if !note.isEmpty { postNotice(note, account: offer.account) }
        }
        return nil
    }

    /// The main window's unsubscribe questions. Kept apart from withDialogs so the type checker copes.
    func withUnsubscribeDialogs<Content: View>(_ content: Content) -> some View {
        content.unsubscribeDialogs(
            pending: $pendingUnsubscribe, archiveOffer: $pendingSenderArchive,
            unsubscribe: { unsubscribe($0, reply: mainUnsubscribeReply) },
            archive: { offer in
                if let problem = archiveOffered(offer) { postNotice(problem, account: offer.account) }
            })
    }
}
