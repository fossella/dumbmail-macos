import Foundation
import os
import IMAPCommands
import NIOIMAP
import NIOCore
import OrderedCollections   // RENAME's parameters are an OrderedDictionary (swift-collections, which swift-nio-imap brings in)

extension Folder {
    nonisolated var mailboxName: MailboxName { MailboxName(id) }
}

extension Notification.Name {
    /// Server search moved on to another folder. `userInfo["status"]` says where it's up to.
    static let serverSearchProgress = Notification.Name("serverSearchProgress")
}

nonisolated enum IMAPLoginError: Error, CustomStringConvertible {
    case insecure
    case noXOAUTH2

    var description: String {
        switch self {
        case .insecure:
            String(localized: "Refusing to send your password over an unencrypted connection. Turn on TLS for the incoming server.")
        case .noXOAUTH2:
            String(localized: "Couldn\u{2019}t sign in: XOAUTH2 isn\u{2019}t available.")
        }
    }
}

/// Talks to IMAP servers. Operations run as jobs on the shared connection (MailSession), which
/// belongs to the current account. Each operation names the account it's for, so one started
/// just before switching accounts can't land in the wrong account's cache.
nonisolated enum MailClient {
    static func configuration(for account: AccountSettings) -> IMAPConnection.Configuration {
        var configuration = IMAPConnection.Configuration(
            hostname: account.imapHost,
            port: account.imapPortNumber,
            useTLS: account.imapUseTLS,
            logging: .noLogging
        )
        return configuration
    }

    // MARK: - Connection helpers

    /// Fails closed: the connection is used only if the server answered OK. Anything else (a
    /// refusal, a token that can't be had, a dropped connection, any other error) is thrown,
    /// so the caller never sends a mailbox command on it.
    static func login(_ connection: IMAPConnection, as account: AccountSettings) async throws {
        do {
            try await authenticate(connection, as: account)
        } catch {
            AuthLog.log.error("IMAP login to \(account.imapHost, privacy: .public) denied (\(String(describing: type(of: error)), privacy: .public))")
            throw error
        }
    }

    private static func authenticate(_ connection: IMAPConnection, as account: AccountSettings) async throws {
        // Without TLS, the password (or sign-in token) would cross the network readable by anyone
        // on the way. Allowed only for a server on this Mac (the test server, Proton Mail Bridge),
        // as for sending (SMTPConfiguration).
        guard account.imapUseTLS || SMTPConfiguration.isOnThisMac(account.imapHost) else { throw IMAPLoginError.insecure }
        if account.usesOAuth {
            try await loginWithOAuth(connection, as: account)
            return
        }
        let username = account.username
        let password = account.password
        try await connection.send(.login(username: username, password: password)) { _, responses in
            try await responses.waitForCompletion().checkOK()
        }
    }

    /// AUTHENTICATE XOAUTH2 with the account's current access token (sent with the command,
    /// SASL-IR). If the server turns it down it explains in a challenge, which gets an empty
    /// answer before the NO; then the token is fetched fresh and tried once more.
    static func loginWithOAuth(_ connection: IMAPConnection, as account: AccountSettings) async throws {
        guard let mechanism = AuthenticationMechanism("XOAUTH2") else { throw IMAPLoginError.noXOAUTH2 }
        var refusal: (any Error)?
        for attempt in 1...2 {
            let token = try await OAuthTokens.shared.accessToken(for: account)
            let message = ByteBuffer(bytes: xoauth2(user: account.username, accessToken: token))
            let tagged = try await connection.sendAuthenticate(
                mechanism: mechanism, initialResponse: InitialResponse(message)
            ) { _, responses, writer -> TaggedResponse in
                var final: TaggedResponse?
                for try await response in responses {
                    switch response {
                    case .authenticationChallenge:
                        try await writer.writeContinuation(ByteBuffer())
                    case .tagged(let tagged):
                        final = tagged
                    default:
                        break
                    }
                }
                guard let final else { throw IMAPConnection.Error.missingTaggedResponse }
                return final
            }
            do {
                try tagged.checkOK()
                return
            } catch {
                refusal = error
                if attempt == 1 { await OAuthTokens.shared.invalidate(account) }
            }
        }
        if let refusal { throw refusal }
    }

    /// Runs `body` on the shared connection with `folder` selected. `what` says what it's for,
    /// in plain words, in Window ▸ Connections.
    static func withFolder<Result: Sendable>(
        _ folder: Folder,
        account: UUID,
        doing what: String,
        _ body: @escaping @Sendable (IMAPConnection) async throws -> Result
    ) async throws -> Result {
        try await MailSession.forAccount(account).perform(in: folder, account: account, what: what, body)
    }

    /// Runs `body` on the shared connection without selecting a folder first.
    static func withConnection<Result: Sendable>(
        account: UUID,
        doing what: String,
        _ body: @escaping @Sendable (IMAPConnection) async throws -> Result
    ) async throws -> Result {
        try await MailSession.forAccount(account).perform(in: nil, account: account, what: what, body)
    }

    static func uidSet(_ uid: UInt32) -> LastCommandSet<UID> {
        .set(MessageIdentifierSetNonEmpty(range: MessageIdentifierRange(UID(rawValue: uid))))
    }

    static func uidSet(_ uids: [UInt32]) -> LastCommandSet<UID>? {
        let set = MessageIdentifierSet<UID>(uids.map { MessageIdentifierRange(UID(rawValue: $0)) })
        return MessageIdentifierSetNonEmpty(set: set).map { LastCommandSet<UID>.set($0) }
    }

    /// Creates a mailbox in case it doesn't exist yet. If it does, the server answers NO,
    /// which is fine, so the reply isn't checked.
    static func createIfMissing(_ folder: Folder, _ connection: IMAPConnection) async throws {
        try await connection.send(.create(folder.mailboxName, [])) { _, responses in
            _ = try await responses.waitForCompletion()
        }
    }

    /// Selects `folder`, returning its UIDVALIDITY and how many messages it holds.
    static func select(_ folder: Folder, _ connection: IMAPConnection) async throws -> (uidValidity: Int64?, messageCount: Int) {
        var uidValidity: Int64?
        var messageCount = 0
        try await connection.send(.select(folder.mailboxName)) { _, responses in
            try await responses.forEach { response in
                switch response {
                case .untagged(.conditionalState(.ok(let text))):
                    if case .uidValidity(let validity)? = text.code {
                        uidValidity = Int64(validity)
                    }
                case .untagged(.mailboxData(.exists(let count))):
                    messageCount = count
                default:
                    break
                }
            }.checkOK()
        }
        return (uidValidity, messageCount)
    }

    // MARK: - Syncing

    /// Brings the account's cache for `folder` up to date: fetches messages that arrived since
    /// the last sync, refreshes flags (and labels), and drops messages that were deleted on the server.
    static func sync(_ folder: Folder, account: UUID) async throws {
        guard !folder.isLocal else { return }   // kept on this Mac only: nothing on the server (LocalMail.swift)
        let store = MailStore.forAccount(account)
        let gmail = Accounts.account(account)?.isGmail ?? false
        let attributes = summaryAttributes(gmail: gmail)
        try await withConnection(account: account, doing: String(localized: "Checking \(folder.displayName) for new mail")) { connection in
            // SELECT reports the folder's UIDVALIDITY and message count.
            let (uidValidity, messageCount) = try await select(folder, connection)

            // A new UIDVALIDITY means the old UIDs are meaningless: start over.
            var state = store.folderState(folder)
            if let uidValidity, uidValidity != state.uidValidity {
                store.resetFolder(folder, uidValidity: uidValidity)
                state = (uidValidity, 0)
            }

            var newMessages: [MessageSummary] = []
            var serverFlags: [UInt32: ServerFlags] = [:]
            // The trial is over and it isn't bought (Trial.swift): nothing past the newest
            // message already here, just how many there are, so Load Older doesn't count them
            // as older mail. Flags and deletions still keep in step. A folder starting from
            // nothing (never synced, or a new UIDVALIDITY) gets what arrived before it ended.
            let mayDownload = Trial.mayDownloadNewMail || state.highestUID == 0
            var notDownloaded = 0

            if messageCount > 0 {
                if state.highestUID == 0 && messageCount > firstSyncLimit {
                    // First look at a big folder (Gmail's All Mail can hold years of mail):
                    // fetch just the newest messages, chosen by position rather than UID.
                    // Load Older fetches the rest, a batch at a time, when asked.
                    let first = SequenceNumber(rawValue: UInt32(messageCount - firstSyncLimit + 1))
                    let last = SequenceNumber(rawValue: UInt32(messageCount))
                    let newest = MessageIdentifierSetNonEmpty(range: MessageIdentifierRange(first...last))
                    newMessages = try await fetchSummaries(.fetch(.set(newest), attributes, []), in: folder, connection)
                } else {
                    // Everything above the highest UID we've seen. ("N:*" always includes the
                    // newest message, even if its UID is below N, hence the filter.)
                    let newRange = MessageIdentifierRange<UID>(UID(rawValue: state.highestUID + 1)...)
                    let set = MessageIdentifierSetNonEmpty(range: newRange)
                    if mayDownload {
                        newMessages = try await fetchSummaries(.uidFetch(.set(set), attributes, []), in: folder, connection)
                            .filter { $0.uid > state.highestUID }
                    } else {
                        notDownloaded = try await fetchUIDs(.uidFetch(.set(set), [.uid], []), connection)
                            .filter { $0.uid > state.highestUID }.count
                    }

                    // Current flags for the messages we have cached (from the lowest, so older
                    // mail added by Load Older or a server search is included). Any we don't
                    // get back have been deleted on the server.
                    if state.highestUID > 0, let lowest = store.lowestUID(in: folder), lowest <= state.highestUID {
                        let knownRange = MessageIdentifierRange<UID>(UID(rawValue: lowest)...UID(rawValue: state.highestUID))
                        serverFlags = try await fetchFlags(.set(MessageIdentifierSetNonEmpty(range: knownRange)), gmail: gmail, connection)
                    }
                }
            }

            if !Trial.mayDownloadNewMail {
                let fetched = newMessages.count
                newMessages = newMessages.filter { Trial.mayKeep(arrivedAt: $0.date) }
                notDownloaded += fetched - newMessages.count
            }

            let newHighest = max(state.highestUID, newMessages.map(\.uid).max() ?? 0)
            store.applySync(folder: folder, newMessages: newMessages, serverFlags: serverFlags,
                            previousHighest: state.highestUID, newHighest: newHighest,
                            serverCount: messageCount - notDownloaded)

            // Who wrote and who was written to, for address suggestions in Compose.
            let settings = Accounts.account(account)
            let own = Set(Accounts.all.map { $0.address.lowercased() })
            store.noteCorrespondents(from: newMessages, isSentFolder: settings?.sentFolder.id == folder.id,
                                     ownAddresses: own)

            // Messages cached before attachments were tracked: ask the server about them once.
            let unknown = store.uidsMissingStructure(in: folder)
            for start in stride(from: 0, to: unknown.count, by: 500) {
                let batch = Array(unknown[start..<min(start + 500, unknown.count)])
                guard let set = uidSet(batch) else { continue }
                var structures = try await fetchStructures(set, connection)
                // Any the server didn't describe get "no attachments", so they aren't asked about again.
                for uid in batch where structures[uid] == nil {
                    structures[uid] = MessageStructure(hasAttachments: false, size: nil)
                }
                store.setStructure(structures, in: folder)
            }

            // Messages cached before conversations were tracked: their IDs, once, newest first.
            let unthreaded = store.uidsMissingThreading(in: folder)
            for start in stride(from: 0, to: unthreaded.count, by: 500) {
                let batch = Array(unthreaded[start..<min(start + 500, unthreaded.count)])
                guard let set = uidSet(batch) else { continue }
                let fetched = try await fetchSummaries(.uidFetch(set, [.uid, .envelope, referencesHeader], []), in: folder, connection)
                var found: [UInt32: (id: String, parents: [String])] = [:]
                for message in fetched { found[message.uid] = (message.messageID, message.parentIDs) }
                // Any the server didn't answer for get "none", so they aren't asked about again.
                for uid in batch where found[uid] == nil { found[uid] = ("", []) }
                store.setThreading(found, in: folder)
            }

            // Gmail: messages cached before its conversation IDs were used, once, newest first.
            if gmail {
                let unthreadedHere = store.uidsMissingServerThread(in: folder)
                for start in stride(from: 0, to: unthreadedHere.count, by: 500) {
                    let batch = Array(unthreadedHere[start..<min(start + 500, unthreadedHere.count)])
                    guard let set = uidSet(batch) else { continue }
                    let fetched = try await fetchSummaries(.uidFetch(set, [.uid, .gmailThreadID], []), in: folder, connection)
                    var found: [UInt32: String] = [:]
                    for message in fetched { found[message.uid] = message.serverThread }
                    for uid in batch where found[uid] == nil { found[uid] = "" }
                    store.setServerThreads(found, in: folder)
                }
            }

            // Messages cached before bundles: their list and sender headers, once, newest first.
            let unsignaled = store.uidsMissingSignals(in: folder)
            for start in stride(from: 0, to: unsignaled.count, by: 500) {
                let batch = Array(unsignaled[start..<min(start + 500, unsignaled.count)])
                guard let set = uidSet(batch) else { continue }
                let fetched = try await fetchSummaries(.uidFetch(set, [.uid, referencesHeader], []), in: folder, connection)
                var found: [UInt32: MailSignals] = [:]
                for message in fetched { found[message.uid] = message.signals }
                // Any the server didn't answer for get "nothing to say", so they aren't asked about again.
                for uid in batch where found[uid] == nil { found[uid] = .known }
                store.setSignals(found, in: folder)
            }
        }
        // New mail into Spotlight, deleted mail out of it.
        MailSpotlight.update(account)
    }

    /// How many messages to fetch the first time a folder is opened.
    static let firstSyncLimit = 1_000

    /// Load Older: fetches the newest `limit` messages in `folder` that the server has and the
    /// cache doesn't, at or below the highest UID synced (anything newer is sync's job), and
    /// records the exact count for the window's "older" row. Gaps left by earlier server
    /// searches are filled too, newest first.
    ///
    /// Every reply is kept to short lines, because the IMAP library drops the connection on any
    /// line over 8,192 bytes (IMAPDefaults.lineLengthLimit): so no UID SEARCH ALL (one line
    /// listing every UID). Instead it counts the newer messages, walks down the folder by
    /// position asking only for UIDs (one short line per message), and fetches the chosen
    /// messages by position in small chunks.
    ///
    /// Runs as one job on the account's connection, like sync, so the two never interleave:
    /// sync's flag check always sees these messages either before or after they're added.
    /// `progress` hears how far it's got (on no particular thread).
    ///
    /// `below` starts the walk under that position instead of at the top: the `lowest` an
    /// earlier call returned, so going through a whole folder batch by batch (the Cleaner)
    /// walks each position once rather than from the top every time.
    ///
    /// `beyondKept` (the Cleaner) fetches past the oldest date Mail on This Mac keeps; what's
    /// older than it is held for `MailStorage.holdForCleaning` before trimming may take it.
    static func loadOlder(_ folder: Folder, account: UUID, limit: Int = OlderMail.batchSize, below: Int? = nil,
                          beyondKept: Bool = false,
                          progress: @escaping @Sendable (OlderMail.Progress) -> Void = { _ in }) async throws -> LoadOlderResult {
        let store = MailStore.forAccount(account)
        let attributes = summaryAttributes(gmail: Accounts.account(account)?.isGmail ?? false)
        return try await withConnection(account: account, doing: String(localized: "Loading older messages in \(folder.displayName)")) { connection in
            let state = store.folderState(folder)
            guard state.highestUID > 0 else { return .notSynced }

            // If UIDVALIDITY changed, the cached UIDs mean nothing; sync starts the folder over.
            let (uidValidity, messageCount) = try await select(folder, connection)
            if let uidValidity, uidValidity != state.uidValidity { return .folderChanged }

            // Messages newer than the highest UID synced. ("N:*" always includes the newest
            // message, even if its UID is below N, hence the filter.) UIDs rise with position,
            // so every other message sits at positions 1...atOrBelow.
            var newer = 0
            if messageCount > 0 {
                let range = MessageIdentifierRange<UID>(UID(rawValue: state.highestUID + 1)...)
                newer = try await fetchUIDs(.uidFetch(.set(MessageIdentifierSetNonEmpty(range: range)), [.uid], []), connection)
                    .filter { $0.uid > state.highestUID }.count
            }
            let atOrBelow = max(0, messageCount - newer)
            store.setServerCount(atOrBelow, in: folder)

            // Walk down from the newest of those, a page of positions at a time, until enough
            // uncached ones are found.
            progress(.finding)
            let cached = store.cachedUIDs(in: folder)
            var wanted: [UInt32] = []   // positions, newest first
            var top = min(atOrBelow, below.map { $0 - 1 } ?? atOrBelow)
            while top > 0 && wanted.count < limit {
                let bottom = max(1, top - OlderMail.walkPageSize + 1)
                guard let page = sequenceSet([UInt32(bottom)...UInt32(top)]) else { break }
                let pairs = try await fetchUIDs(.fetch(page, [.uid], []), connection)
                wanted += OlderMail.uncached(pairs, cached: cached, highestUID: state.highestUID,
                                             limit: limit - wanted.count)
                top = bottom - 1
            }

            var found: [MessageSummary] = []
            progress(.downloading(done: 0, of: wanted.count))
            for chunk in OlderMail.sequenceRanges(wanted) {
                guard let set = sequenceSet(chunk) else { continue }
                found += try await fetchSummaries(.fetch(set, attributes, []), in: folder, connection)
                progress(.downloading(done: min(found.count, wanted.count), of: wanted.count))
            }
            progress(.adding)
            // (If a message was expunged mid-way, positions shift by one; anything newer that
            // slips in is left for sync, and anything already cached is just refreshed.)
            found = found.filter { $0.uid <= state.highestUID }
            // Mail older than Mail on This Mac keeps isn't kept (MailStorage.swift): once some
            // turns up, everything since that date is here, and the walk stops.
            var reachedCutoff = false
            var held: [UInt32] = []
            if let cutoff = MailStorage.mailCutoff(for: account) {
                let settings = Accounts.account(account)
                let kept = found.filter { MailStorage.keeps($0, in: folder, account: settings, cutoff: cutoff) }
                if beyondKept {
                    let keptUIDs = Set(kept.map(\.uid))
                    held = found.map(\.uid).filter { !keptUIDs.contains($0) }
                } else {
                    if kept.count < found.count {
                        reachedCutoff = true
                        store.setKeptSince(cutoff, in: folder)
                    }
                    found = kept
                }
            }
            store.addFound(found, in: folder)
            store.hold(held, in: folder, until: Date().addingTimeInterval(MailStorage.holdForCleaning))

            // Older senders count for address suggestions too.
            let settings = Accounts.account(account)
            let own = Set(Accounts.all.map { $0.address.lowercased() })
            store.noteCorrespondents(from: found.filter { !cached.contains($0.uid) },
                                     isSentFolder: settings?.sentFolder.id == folder.id, ownAddresses: own)
            MailSpotlight.update(account)
            // Where the next batch carries on: below the oldest one taken; 0 when the walk
            // reached the bottom (fewer than `limit` were left to find).
            let lowest = wanted.count < limit || reachedCutoff ? 0 : Int(wanted.last ?? 0)
            return .loaded(added: found.filter { !cached.contains($0.uid) }.count,
                           remaining: store.olderOnServer(in: folder, beyondKept: beyondKept) ?? 0, lowest: lowest)
        }
    }

    /// Position and UID of each message a FETCH (UID) or UID FETCH (UID) command asks for.
    static func fetchUIDs(_ command: Command, _ connection: IMAPConnection) async throws -> [(seq: UInt32, uid: UInt32)] {
        var result: [(seq: UInt32, uid: UInt32)] = []
        var seq: UInt32?
        var uid: UInt32?
        try await connection.send(command) { _, responses in
            try await responses.forEach { response in
                guard case .fetch(let part) = response else { return }
                switch part {
                case .start(let s):
                    seq = s.rawValue; uid = nil
                case .startUID(let u):
                    seq = nil; uid = u.rawValue
                case .simpleAttribute(.uid(let u)):
                    uid = u.rawValue
                case .finish:
                    if let uid { result.append((seq ?? 0, uid)) }
                default:
                    break
                }
            }.checkOK()
        }
        return result
    }

    /// Message positions (sequence numbers) as a command set, from ranges like 1...500.
    static func sequenceSet(_ ranges: [ClosedRange<UInt32>]) -> LastCommandSet<SequenceNumber>? {
        let set = MessageIdentifierSet<SequenceNumber>(ranges.map {
            MessageIdentifierRange(SequenceNumber(rawValue: $0.lowerBound)...SequenceNumber(rawValue: $0.upperBound))
        })
        return MessageIdentifierSetNonEmpty(set: set).map { LastCommandSet<SequenceNumber>.set($0) }
    }

    static let summaryAttributes: [FetchAttribute] = [
        .uid, .flags, .envelope, .internalDate, .rfc822Size, .bodyStructure(extensions: true),
        referencesHeader,
    ]

    /// What sync fetches for each message: `summaryAttributes`, plus Gmail's labels and its
    /// conversation ID (X-GM-THRID) on Gmail
    /// (other servers would refuse X-GM-LABELS; their labels are keywords, among the flags).
    static func summaryAttributes(gmail: Bool) -> [FetchAttribute] {
        gmail ? summaryAttributes + [.gmailLabels, .gmailThreadID] : summaryAttributes
    }

    static func summaryAttributes(for account: UUID) -> [FetchAttribute] {
        summaryAttributes(gmail: Accounts.account(account)?.isGmail ?? false)
    }

    /// The References header (the envelope has Message-ID and In-Reply-To but not this), for
    /// grouping conversations, and the few headers bundles go by (List-Id, List-Unsubscribe,
    /// Precedence, Auto-Submitted, Feedback-ID; `MailSignals`). PEEK, so nothing gets marked
    /// read. A few short lines per message.
    static let referencesHeader = FetchAttribute.bodySection(
        peek: true, SectionSpecifier(kind: .headerFields(MailSignals.headerNames)), nil)

    /// A message's labels from what the server sent: Gmail's labels when it sent them (its own
    /// system labels, like \Inbox, left out), otherwise the keywords among its flags.
    static func labels(flags: [Flag], gmailLabels: [GmailLabel]?) -> [String] {
        if let gmailLabels {
            return gmailLabels.map { $0.makeDisplayString() }.filter { !$0.hasPrefix("\\") && !$0.isEmpty }
        }
        return flags.map { String($0) }.filter { !$0.hasPrefix("\\") && !$0.isEmpty }
    }

    /// UID, flags, envelope, and date for the messages in `folder` (which must be selected)
    /// that a FETCH or UID FETCH command asks for.
    static func fetchSummaries(_ command: Command, in folder: Folder, _ connection: IMAPConnection) async throws -> [MessageSummary] {
        // FETCH replies arrive as a stream of pieces per message:
        // start → attributes (in any order) → finish.
        var messages: [MessageSummary] = []
        var uid: UID?
        var flags: [Flag] = []
        var gmailLabels: [GmailLabel]?
        var envelope: Envelope?
        var internalDate: ServerMessageDate?
        var size: Int?
        var attached = false
        var invite = false
        var references = ""
        var gmailThread: UInt64?

        try await connection.send(command) { _, responses in
            try await responses.forEach { response in
                guard case .fetch(let part) = response else { return }
                switch part {
                case .start:
                    uid = nil; flags = []; gmailLabels = nil; envelope = nil; internalDate = nil; size = nil; attached = false; invite = false; references = ""
                    gmailThread = nil
                case .startUID(let u):
                    uid = u; flags = []; gmailLabels = nil; envelope = nil; internalDate = nil; size = nil; attached = false; invite = false; references = ""
                    gmailThread = nil
                case .streamingBytes(let bytes):
                    // The only section asked for is the header fields above.
                    references += String(buffer: bytes)
                case .simpleAttribute(.uid(let u)):
                    uid = u
                case .simpleAttribute(.flags(let f)):
                    flags = f
                case .simpleAttribute(.gmailLabels(let labels)):
                    gmailLabels = labels
                case .simpleAttribute(.gmailThreadID(let id)):
                    gmailThread = id
                case .simpleAttribute(.envelope(let e)):
                    envelope = e
                case .simpleAttribute(.internalDate(let d)):
                    internalDate = d
                case .simpleAttribute(.rfc822Size(let s)):
                    size = s
                case .simpleAttribute(.body(.valid(let structure), _)):
                    // (A structure the server couldn't work out arrives as .invalid: no paperclip.)
                    attached = hasAttachments(structure)
                    invite = hasInvite(structure)
                case .finish:
                    if let uid {
                        let subject = envelope?.subject.map { String(buffer: $0) } ?? ""
                        let fields = MailBundles.headerFields(references)
                        messages.append(MessageSummary(
                            uid: uid.rawValue,
                            folder: folder,
                            from: describe(envelope?.from ?? []),
                            subject: subject.isEmpty ? String(localized: "(no subject)") : MessageParser.decodeEncodedWords(subject),
                            date: internalDate.flatMap(makeDate),
                            isSeen: flags.contains(.seen),
                            isFlagged: flags.contains(.flagged),
                            hasAttachments: attached,
                            hasInvite: invite,
                            size: size,
                            senderAddress: firstAddress(envelope?.from ?? []),
                            recipients: searchText((envelope?.to ?? []) + (envelope?.cc ?? [])),
                            messageID: Threading.normalizedID(envelope?.messageID.map { String($0) } ?? ""),
                            parentIDs: Threading.parentIDs(references: fields["references"] ?? "",
                                                           inReplyTo: envelope?.inReplyTo.map { String($0) } ?? ""),
                            senderName: addressList(envelope?.from ?? []).first?.name ?? "",
                            recipientList: addressList((envelope?.to ?? []) + (envelope?.cc ?? []) + (envelope?.bcc ?? [])),
                            labels: labels(flags: flags, gmailLabels: gmailLabels),
                            signals: MailSignals(fields: fields),
                            serverThread: gmailThread.map { "gm:\($0)" } ?? ""
                        ))
                    }
                default:
                    break
                }
            }.checkOK()
        }
        return messages
    }

    /// Just the flags (and labels) for a set of messages, keyed by UID.
    static func fetchFlags(_ set: LastCommandSet<UID>, gmail: Bool = false, _ connection: IMAPConnection) async throws -> [UInt32: ServerFlags] {
        var result: [UInt32: ServerFlags] = [:]
        var uid: UID?
        var flags: [Flag] = []
        var gmailLabels: [GmailLabel]?
        let attributes: [FetchAttribute] = gmail ? [.uid, .flags, .gmailLabels] : [.uid, .flags]

        try await connection.send(.uidFetch(set, attributes, [])) { _, responses in
            try await responses.forEach { response in
                guard case .fetch(let part) = response else { return }
                switch part {
                case .start:
                    uid = nil; flags = []; gmailLabels = nil
                case .startUID(let u):
                    uid = u; flags = []; gmailLabels = nil
                case .simpleAttribute(.uid(let u)):
                    uid = u
                case .simpleAttribute(.flags(let f)):
                    flags = f
                case .simpleAttribute(.gmailLabels(let labels)):
                    gmailLabels = labels
                case .finish:
                    if let uid {
                        result[uid.rawValue] = ServerFlags(isSeen: flags.contains(.seen),
                                                           isFlagged: flags.contains(.flagged),
                                                           labels: labels(flags: flags, gmailLabels: gmailLabels))
                    }
                default:
                    break
                }
            }.checkOK()
        }
        return result
    }

    /// Attachments and size for a set of messages, keyed by UID.
    static func fetchStructures(_ set: LastCommandSet<UID>, _ connection: IMAPConnection) async throws -> [UInt32: MessageStructure] {
        var result: [UInt32: MessageStructure] = [:]
        var uid: UID?
        var size: Int?
        var attached = false
        var invite = false

        try await connection.send(.uidFetch(set, [.uid, .rfc822Size, .bodyStructure(extensions: true)], [])) { _, responses in
            try await responses.forEach { response in
                guard case .fetch(let part) = response else { return }
                switch part {
                case .start:
                    uid = nil; size = nil; attached = false; invite = false
                case .startUID(let u):
                    uid = u; size = nil; attached = false; invite = false
                case .simpleAttribute(.uid(let u)):
                    uid = u
                case .simpleAttribute(.rfc822Size(let s)):
                    size = s
                case .simpleAttribute(.body(.valid(let structure), _)):
                    // (A structure the server couldn't work out arrives as .invalid: no paperclip.)
                    attached = hasAttachments(structure)
                    invite = hasInvite(structure)
                case .finish:
                    if let uid {
                        result[uid.rawValue] = MessageStructure(hasAttachments: attached, hasInvite: invite, size: size)
                    }
                default:
                    break
                }
            }.checkOK()
        }
        return result
    }

    /// Whether a message has files attached, from the server's description of its parts.
    /// Matches what the reader lists (MessageParser.attachments): anything marked as an
    /// attachment, forwarded messages, and non-text parts, except pictures with a Content-ID
    /// (normally shown in place in the HTML) and signatures.
    static func hasAttachments(_ body: BodyStructure) -> Bool {
        switch body {
        case .multipart(let multipart):
            return multipart.parts.contains { hasAttachments($0) }
        case .singlepart(let part):
            if part.extension?.dispositionAndLanguage?.disposition?.kind == .attachment {
                return true
            }
            switch part.kind {
            case .message:
                return true
            case .text:
                return false
            case .basic(let media):
                if media.topLevel == .image && part.fields.id != nil { return false }
                if media.topLevel == .application && signatureSubtypes.contains(media.sub) { return false }
                return true
            }
        }
    }

    /// Whether a message carries a calendar invitation: a text/calendar or application/ics
    /// part, or a file named .ics (MessageParser.invitation reads it).
    static func hasInvite(_ body: BodyStructure) -> Bool {
        switch body {
        case .multipart(let multipart):
            return multipart.parts.contains { hasInvite($0) }
        case .singlepart(let part):
            switch part.kind {
            case .text(let text) where text.mediaSubtype == Media.Subtype("calendar"):
                return true
            case .basic(let media) where media.topLevel == .application && media.sub == Media.Subtype("ics"):
                return true
            default:
                let names = (part.extension?.dispositionAndLanguage?.disposition?.parameters.values.map { $0 } ?? [])
                    + part.fields.parameters.values.map { $0 }
                return names.contains { $0.lowercased().hasSuffix(".ics") }
            }
        }
    }

    static let signatureSubtypes: Set<Media.Subtype> = [
        Media.Subtype("pkcs7-signature"), Media.Subtype("x-pkcs7-signature"), Media.Subtype("pgp-signature"),
    ]

    /// Messages bigger than this aren't downloaded in the background; they download when opened.
    static let prefetchSizeLimit = 5_000_000

    /// Downloads the source of the newest messages that aren't cached yet, so they open
    /// instantly and can be read offline. Uses BODY.PEEK so nothing is marked read.
    /// Skips messages over `prefetchSizeLimit` (usually ones with big attachments).
    /// Works in small batches: each is its own job, so a message you open while this runs
    /// waits for one batch at most, not all of them.
    /// `wanted` is asked before each batch; it stops early once it says no.
    static func prefetchBodies(_ folder: Folder, account: UUID, limit: Int = 50, batchSize: Int = 10,
                               while wanted: (@MainActor @Sendable () -> Bool)? = nil) async throws {
        let store = MailStore.forAccount(account)
        let missing = store.uidsMissingBodies(in: folder, limit: limit, maxSize: prefetchSizeLimit)
        try await downloadBodies(missing, in: folder, account: account, batchSize: batchSize, while: wanted)
    }

    /// Downloads these messages' sources into the cache (BODY.PEEK: nothing is marked read), a
    /// small batch per job. (The junk filter reads new mail this way before judging it.)
    static func downloadBodies(_ uids: [UInt32], in folder: Folder, account: UUID, batchSize: Int = 10,
                               while wanted: (@MainActor @Sendable () -> Bool)? = nil) async throws {
        guard !folder.isLocal else { return }   // already here, all of it
        let store = MailStore.forAccount(account)
        let missing = uids
        for start in stride(from: 0, to: missing.count, by: batchSize) {
            if let wanted, !(await wanted()) { return }
            let batch = Array(missing[start..<min(start + batchSize, missing.count)])
            guard let set = uidSet(batch) else { continue }

            try await withFolder(folder, account: account,
                                 doing: String(localized: "Downloading \(batch.count) messages in \(folder.displayName)")) { connection in
                var uid: UID?
                var bytes = Data()
                try await connection.send(.uidFetch(set, [.uid, .bodySection(peek: true, .complete, nil)], [])) { _, responses in
                    try await responses.forEach { response in
                        guard case .fetch(let part) = response else { return }
                        switch part {
                        case .start:
                            uid = nil; bytes = Data()
                        case .startUID(let u):
                            uid = u; bytes = Data()
                        case .simpleAttribute(.uid(let u)):
                            uid = u
                        case .streamingBytes(let chunk):
                            bytes.append(contentsOf: chunk.readableBytesView)
                        case .finish:
                            if let uid, !bytes.isEmpty {
                                store.saveRaw(bytes, uid: uid.rawValue, in: folder)
                            }
                        default:
                            break
                        }
                    }.checkOK()
                }
            }
        }
    }

    /// Downloads one message's source without marking it read.
    static func fetchRaw(uid: UInt32, in folder: Folder, account: UUID) async throws -> Data {
        if folder.isLocal { throw LocalMailError.notHere }
        return try await withFolder(folder, account: account, doing: String(localized: "Downloading a message in \(folder.displayName)")) { connection in
            var raw = Data()
            try await connection.send(.uidFetch(uidSet(uid), [.bodySection(peek: true, .complete, nil)], [])) { _, responses in
                try await responses.forEach { response in
                    if case .fetch(.streamingBytes(let bytes)) = response {
                        raw.append(contentsOf: bytes.readableBytesView)
                    }
                }.checkOK()
            }
            return raw
        }
    }

    /// Every mailbox on the server, with its attributes (such as \Noselect or \Trash).
    static func listMailboxes(_ connection: IMAPConnection) async throws -> [(folder: Folder, attributes: [MailboxInfo.Attribute])] {
        var result: [(folder: Folder, attributes: [MailboxInfo.Attribute])] = []
        let everything = MailboxPatterns.mailbox(ByteBuffer(string: "*"))
        try await connection.send(.list(nil, reference: MailboxName(ByteBuffer(string: "")), everything)) { _, responses in
            try await responses.forEach { response in
                guard case .untagged(.mailboxData(.list(let info))) = response else { return }
                let folder = Folder(
                    id: info.path.name.bytes,
                    displayName: info.path.displayStringComponents().joined(separator: "/")
                )
                result.append((folder, info.attributes))
            }.checkOK()
        }
        return result
    }

    /// Every mailbox that can hold messages, sorted for display.
    /// How many messages a folder holds on the server.
    static func messageCount(in folder: Folder, account: UUID) async throws -> Int {
        guard !folder.isLocal else { return 0 }
        return try await withConnection(account: account, doing: String(localized: "Counting the messages in \(folder.displayName)")) { connection in
            try await select(folder, connection).messageCount
        }
    }

    /// Every message's UID in a folder on the server, oldest first, asked by position a window
    /// at a time (a single UID SEARCH ALL answers on one line, too long for big folders).
    static func allServerUIDs(in folder: Folder, account: UUID) async throws -> [UInt32] {
        guard !folder.isLocal else { return [] }
        return try await withConnection(account: account, doing: String(localized: "Listing the messages in \(folder.displayName)")) { connection in
            let count = try await select(folder, connection).messageCount
            var uids: [UInt32] = []
            for window in windows(1...UInt32(max(count, 1)), size: 1_000) where count > 0 {
                guard let set = sequenceSet([window]) else { continue }
                uids += try await fetchUIDs(.fetch(set, [.uid], []), connection).map(\.uid)
            }
            return uids.sorted()
        }
    }

    static func listFolders(account: UUID) async throws -> [Folder] {
        try await withConnection(account: account, doing: String(localized: "Listing folders")) { connection in
            let selectable = try await listMailboxes(connection).filter { entry in
                // Skip containers that can't hold messages themselves, like Gmail's "[Gmail]".
                !entry.attributes.contains(.noSelect) && !entry.attributes.contains(.nonExistent)
            }
            return Folder.sortedForDisplay(selectable.map(\.folder))
        }
    }

    /// The Sent, Trash, Archive, Drafts, and junk mailboxes, from their special-use attributes
    /// (RFC 6154), or failing that by the names the provider (or most servers) use for them.
    /// Gmail has no Archive mailbox; archiving there means moving a message to All Mail,
    /// which is marked \All. Mailboxes that can't hold messages are passed over.
    static func specialFolders(in mailboxes: [(folder: Folder, attributes: [MailboxInfo.Attribute])],
                               host: String) -> [FolderRole: Folder] {
        let usable = mailboxes.filter { !$0.attributes.contains(.noSelect) && !$0.attributes.contains(.nonExistent) }
        func folder(marked name: String) -> Folder? {
            let attribute = MailboxInfo.Attribute(name)
            return usable.first { $0.attributes.contains(attribute) }?.folder
        }
        let known = SpecialFolders.knownNames(host: host)
        func folder(named role: FolderRole) -> Folder? {
            for name in known[role] ?? [] {
                if let match = usable.first(where: { SpecialFolders.matches($0.folder, name: name) }) { return match.folder }
            }
            return nil
        }
        var found: [FolderRole: Folder] = [:]
        found[.sent] = folder(marked: #"\Sent"#) ?? folder(named: .sent)
        found[.trash] = folder(marked: #"\Trash"#) ?? folder(named: .trash)
        found[.archive] = folder(marked: #"\Archive"#) ?? folder(marked: #"\All"#) ?? folder(named: .archive)
        found[.drafts] = folder(marked: #"\Drafts"#) ?? folder(named: .drafts)
        found[.junk] = folder(marked: #"\Junk"#) ?? folder(named: .junk)
        return found
    }

    /// Finds an account's special folders and remembers them for that account.
    static func discoverSpecialFolders(for account: UUID) async throws {
        let mailboxes = try await withConnection(account: account, doing: String(localized: "Looking up Sent, Drafts, Trash and the rest")) { connection in
            try await listMailboxes(connection)
        }
        let host = Accounts.account(account)?.imapHost ?? ""
        SpecialFolders.save(specialFolders(in: mailboxes, host: host), for: account)
    }

    /// Logs in and out on a separate, fresh connection, to check newly entered settings.
    static func testLogin(_ account: AccountSettings) async throws {
        do {
            try await IMAPConnection.withConnection(configuration: configuration(for: account)) { (_, connection) -> Void in
                try await login(connection, as: account)
            }
        } catch {
            throw ConnectionProblem.tagging(error, with: account)
        }
    }

    // MARK: - Triage

    /// Moves messages to another mailbox, creating that mailbox if needed. One command for
    /// the whole batch. Returns each message's new UID in `destination` (source UID → new UID),
    /// from the server's COPYUID answer (RFC 4315); empty if the server doesn't say, in which
    /// case the move can't be undone.
    @discardableResult
    ///
    /// A few hundred at a time, each its own job: the server's answer (COPYUID) lists every UID
    /// moved on one line, and the library drops the connection on a line over 8,192 bytes
    /// (IMAPDefaults.lineLengthLimit), which thousands of scattered UIDs (the Cleaner) would pass.
    /// `progress` hears how many have moved so far.
    static func move(uids: [UInt32], from folder: Folder, to destination: Folder, account: UUID,
                     progress: (@Sendable (Int) -> Void)? = nil) async throws -> [UInt32: UInt32] {
        // Mail kept on this Mac only (LocalMail.swift): between its mailboxes, here; from the
        // server into them, downloaded and then deleted there (no undo: it's gone from the
        // server); never back up to the server.
        switch (folder.isLocal, destination.isLocal) {
        case (true, true):
            // All or nothing: the originals are dropped by the caller, so a partial copy is taken
            // back and the move fails, leaving every message where it was.
            let moved = LocalMail.moveLocally(uids, from: folder, to: destination, account: account)
            guard moved.count == Set(uids).count else {
                MailStore.forAccount(account).deleteMessages(uids: Array(moved.values), in: destination)
                throw LocalMailError.notHere
            }
            return moved
        case (true, false):
            throw LocalMailError.staysOnThisMac
        case (false, true):
            _ = try await LocalMail.moveToThisMac(uids, from: folder, to: destination, account: account)
            return [:]
        case (false, false):
            break
        }
        var newUIDs: [UInt32: UInt32] = [:]
        var done = 0
        for chunk in uidChunks(uids) {
            newUIDs.merge(try await moveChunk(chunk, from: folder, to: destination, account: account)) { _, new in new }
            done += chunk.count
            progress?(done)
        }
        return newUIDs
    }

    /// UIDs in groups whose sets stay short (at most 150 runs like 1200:1290, so under about
    /// 2,500 bytes) and whose replies stay modest (at most 1,000 messages).
    static func uidChunks(_ uids: [UInt32]) -> [[UInt32]] {
        OlderMail.sequenceRanges(uids, maxRanges: 150, maxMessages: 1_000).map { $0.flatMap { Array($0) } }
    }

    private static func moveChunk(_ uids: [UInt32], from folder: Folder, to destination: Folder, account: UUID) async throws -> [UInt32: UInt32] {
        guard let set = uidSet(uids) else { return [:] }
        return try await withFolder(folder, account: account,
                                    doing: String(localized: "Moving \(uids.count) messages from \(folder.displayName) to \(destination.displayName)")) { connection in
            try await createIfMissing(destination, connection)

            var newUIDs: [UInt32: UInt32] = [:]
            // MOVE reports COPYUID in an untagged OK (it can't wait for the tagged one).
            let moved = try await connection.send(.uidMove(set, destination.mailboxName)) { _, responses in
                try await responses.forEach { response in
                    newUIDs.merge(copiedUIDs(in: response)) { _, new in new }
                }
            }
            if (try? moved.checkOK()) != nil { return newUIDs }

            // The server doesn't support MOVE: copy, then remove the originals.
            newUIDs = try await copy(set, to: destination, connection)
            try await remove(set, connection)
            return newUIDs
        }
    }

    /// Copies messages into another mailbox, leaving them where they are. Returns their UIDs
    /// there, as `move` does. (Undoing a Gmail archive: copying from All Mail to INBOX puts the
    /// Inbox label back, whereas moving out of All Mail could delete the message.)
    /// In chunks, like `move`, for the same reason.
    static func copy(uids: [UInt32], from folder: Folder, to destination: Folder, account: UUID) async throws -> [UInt32: UInt32] {
        if folder.isLocal || destination.isLocal { throw LocalMailError.staysOnThisMac }
        var newUIDs: [UInt32: UInt32] = [:]
        for chunk in uidChunks(uids) {
            guard let set = uidSet(chunk) else { continue }
            let copied = try await withFolder(folder, account: account,
                                              doing: String(localized: "Copying \(chunk.count) messages from \(folder.displayName) to \(destination.displayName)")) { connection in
                try await createIfMissing(destination, connection)
                return try await copy(set, to: destination, connection)
            }
            newUIDs.merge(copied) { _, new in new }
        }
        return newUIDs
    }

    static func copy(_ set: LastCommandSet<UID>, to destination: Folder, _ connection: IMAPConnection) async throws -> [UInt32: UInt32] {
        var newUIDs: [UInt32: UInt32] = [:]
        try await connection.send(.uidCopy(set, destination.mailboxName)) { _, responses in
            try await responses.forEach { response in
                newUIDs.merge(copiedUIDs(in: response)) { _, new in new }
            }.checkOK()
        }
        return newUIDs
    }

    /// Source UID → new UID, from a response carrying COPYUID (tagged or untagged OK).
    static func copiedUIDs(in response: Response) -> [UInt32: UInt32] {
        let text: ResponseText
        switch response {
        case .untagged(.conditionalState(.ok(let ok))): text = ok
        case .tagged(let tagged):
            guard case .ok(let ok) = tagged.state else { return [:] }
            text = ok
        default: return [:]
        }
        guard case .uidCopy(let code)? = text.code else { return [:] }
        return pairUIDs(source: code.sourceUIDs.map { ($0.range.lowerBound.rawValue, $0.range.upperBound.rawValue) },
                        destination: code.destinationUIDs.map { ($0.range.lowerBound.rawValue, $0.range.upperBound.rawValue) })
    }

    /// Lines up COPYUID's two lists of ranges, message by message ("1:3,7" with "101:104").
    static func pairUIDs(source: [(UInt32, UInt32)], destination: [(UInt32, UInt32)]) -> [UInt32: UInt32] {
        let from = source.flatMap { Array($0.0...max($0.0, $0.1)) }
        let to = destination.flatMap { Array($0.0...max($0.0, $0.1)) }
        guard from.count == to.count else { return [:] }
        return Dictionary(zip(from, to), uniquingKeysWith: { _, last in last })
    }

    /// Deletes messages for good (used when deleting from Trash).
    static func deletePermanently(uids: [UInt32], in folder: Folder, account: UUID) async throws {
        guard !folder.isLocal else { return }   // only on this Mac: the cache is all there is
        guard let set = uidSet(uids) else { return }
        try await withFolder(folder, account: account, doing: String(localized: "Deleting \(uids.count) messages for good in \(folder.displayName)")) { connection in
            try await remove(set, connection)
        }
    }

    /// Marks messages \Deleted and expunges them.
    static func remove(_ set: LastCommandSet<UID>, _ connection: IMAPConnection) async throws {
        try await connection.send(.uidStore(set, [], .flags(.add(silent: true, list: [.deleted])))) { _, responses in
            try await responses.waitForCompletion().checkOK()
        }
        // UID EXPUNGE removes just these messages. Servers without it only offer plain
        // EXPUNGE, which removes everything marked \Deleted in the mailbox.
        let expunged = try await connection.send(.uidExpunge(set)) { _, responses in
            try await responses.waitForCompletion()
        }
        if (try? expunged.checkOK()) == nil {
            try await connection.send(.expunge) { _, responses in
                try await responses.waitForCompletion().checkOK()
            }
        }
    }

    /// Turns a flag on or off for a batch of messages.
    static func setFlag(_ flag: MessageFlag, to isOn: Bool, uids: [UInt32], in folder: Folder, account: UUID) async throws {
        guard !folder.isLocal else { return }   // the cache, already changed, is all there is
        guard let set = uidSet(uids) else { return }
        try await withFolder(folder, account: account, doing: String(localized: "Updating flags on \(uids.count) messages in \(folder.displayName)")) { connection in
            let imapFlag: Flag
            switch flag {
            case .seen: imapFlag = .seen
            case .flagged: imapFlag = .flagged
            }
            let change: StoreFlags = isOn
                ? .add(silent: true, list: [imapFlag])
                : .remove(silent: true, list: [imapFlag])
            try await connection.send(.uidStore(set, [], .flags(change))) { _, responses in
                try await responses.waitForCompletion().checkOK()
            }
        }
    }

    // MARK: - Labels

    /// Adds or removes a label on a batch of messages: a Gmail label (STORE X-GM-LABELS; Gmail
    /// makes the label if it's new) or, elsewhere, a keyword among the flags.
    static func setLabel(_ key: String, gmail: Bool, to isOn: Bool, uids: [UInt32], in folder: Folder, account: UUID) async throws {
        guard !folder.isLocal else { return }
        guard let set = uidSet(uids) else { return }
        let data: StoreData
        if gmail {
            let label = GmailLabel(ByteBuffer(bytes: MailLabels.modifiedUTF7(key)))
            data = .gmailLabels(isOn ? .add(silent: true, gmailLabels: [label]) : .remove(silent: true, gmailLabels: [label]))
        } else {
            guard let flag = Flag(key) else { throw LabelError.notAKeyword(key) }
            data = .flags(isOn ? .add(silent: true, list: [flag]) : .remove(silent: true, list: [flag]))
        }
        try await withFolder(folder, account: account, doing: String(localized: "Labeling \(uids.count) messages in \(folder.displayName)")) { connection in
            try await connection.send(.uidStore(set, [], data)) { _, responses in
                try await responses.waitForCompletion().checkOK()
            }
        }
    }

    /// Renames a Gmail label (which is a mailbox there).
    static func renameGmailLabel(from old: String, to new: String, account: UUID) async throws {
        try await withConnection(account: account, doing: String(localized: "Renaming the label \(old)")) { connection in
            try await connection.send(.rename(from: MailboxName(MailLabels.modifiedUTF7(old)),
                                              to: MailboxName(MailLabels.modifiedUTF7(new)), parameters: [:])) { _, responses in
                try await responses.waitForCompletion().checkOK()
            }
        }
    }

    // MARK: - Searching the server

    /// Asks the server for messages matching a search that aren't in the cache yet, and adds
    /// up to 200 of the newest per folder. Returns how many were added, or nil if the search
    /// has nothing the server can look for (in: on its own, say).
    ///
    /// Every match it sees is remembered for this search (cached ones too), so the cache's
    /// results include messages that matched on text this Mac hasn't downloaded.
    ///
    /// Gmail keeps every message in All Mail, so there it searches just that; elsewhere, each
    /// folder in turn (or only the `in:` folder).
    static func searchServer(_ query: SearchQuery, account: UUID) async throws -> Int? {
        let settings = Accounts.account(account)
        guard let key = serverSearchKey(query, gmail: settings?.isGmail ?? false) else { return nil }
        let isASCII = query.terms.allSatisfy { $0.text.utf8.allSatisfy { $0 < 128 } }
        let charset: String? = isASCII ? nil : "UTF-8"
        let store = MailStore.forAccount(account)
        let attributes = summaryAttributes(gmail: settings?.isGmail ?? false)

        var folders = store.cachedFolders().filter { !$0.isLocal }   // (local mail is all searched here already)
        if folders.isEmpty { folders = [.inbox] }
        if let name = query.folder?.lowercased() {
            folders = folders.filter { folder in
                let display = folder.displayName.lowercased()
                return display == name || display.hasSuffix("/" + name)
            }
        } else if let allMail = settings?.gmailAllMail {
            folders = [allMail]
        }

        var added = 0
        for (position, folder) in folders.enumerated() {
            let progress = folders.count == 1
                ? String(localized: "Searching \(folder.displayName) on the server…")
                : String(localized: "Searching the server: \(folder.displayName) (\(position + 1) of \(folders.count))…")
            await MainActor.run {
                NotificationCenter.default.post(name: .serverSearchProgress, object: nil, userInfo: ["status": progress])
            }
            added += try await withConnection(account: account, doing: String(localized: "Searching \(folder.displayName) on the server")) { connection in
                let cached = store.cachedUIDs(in: folder)
                let matches = try await matchingUIDs(key, charset: charset, in: folder, limit: 200,
                                                     keep: { !cached.contains($0) }, connection)
                let missing = Array(matches.filter { !cached.contains($0) }.suffix(200))
                // (Only cached messages are ever shown, so the ones not fetched stay out.)
                store.rememberServerMatches(matches, in: folder, for: query)
                guard let set = uidSet(missing) else { return 0 }
                let found = try await fetchSummaries(.uidFetch(set, attributes, []), in: folder, connection)
                    .filter { Trial.mayKeep(arrivedAt: $0.date) }   // (trial over: no new mail this way either)
                store.addFound(found, in: folder)
                return found.count
            }
        }
        return added
    }

    /// The search in IMAP's terms. in: and label: aren't sent (the cache applies them to what
    /// comes back); if nothing else is left, there's nothing to ask. IMAP can't ask for
    /// attachments, so has:attachment asks for multipart/mixed messages (nearly every message
    /// with one), and the cache keeps those that really have one. Not on Gmail, whose HEADER
    /// search doesn't look at Content-Type.
    static func serverSearchKey(_ query: SearchQuery, gmail: Bool = false, calendar: Calendar = .current) -> SearchKey? {
        var keys: [SearchKey] = []
        for term in query.terms where SearchQuery.hasWords(term.text) {
            let text = ByteBuffer(string: term.text)
            let key: SearchKey
            switch term.field {
            case .anywhere: key = .text(text)
            case .from: key = .from(text)
            case .to: key = .or(.to(text), .cc(text))
            case .subject: key = .subject(text)
            }
            keys.append(term.isExcluded ? .not(key) : key)
        }
        if let unread = query.isUnread { keys.append(unread ? .unseen : .seen) }
        if let flagged = query.isFlagged { keys.append(flagged ? .flagged : .unflagged) }
        if let before = query.before, let day = calendarDay(before, calendar) { keys.append(.before(day)) }
        if let after = query.after, let day = calendarDay(after, calendar) { keys.append(.since(day)) }
        if query.hasAttachment == true, !gmail {
            keys.append(.header("Content-Type", ByteBuffer(string: "multipart/mixed")))
        }
        guard !keys.isEmpty else { return nil }
        return keys.count == 1 ? keys[0] : .and(keys)
    }

    static func calendarDay(_ date: Date, _ calendar: Calendar) -> IMAPCalendarDay? {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return IMAPCalendarDay(year: year, month: month, day: day)
    }

    /// Asks the server for a sender's messages in a folder (UID SEARCH FROM) and caches the
    /// newest 500 with their sender addresses, so the cache can then pick out exactly that
    /// sender. (FROM matches part of the address too, hence checking afterwards. Messages cached
    /// by older versions have no sender address until they're fetched again, which this does.)
    static func refreshSender(_ address: String, in folder: Folder, account: UUID) async throws {
        guard !folder.isLocal else { return }
        let store = MailStore.forAccount(account)
        let charset: String? = address.utf8.allSatisfy { $0 < 128 } ? nil : "UTF-8"
        let attributes = summaryAttributes(for: account)
        try await withConnection(account: account, doing: String(localized: "Looking up mail from \(address) in \(folder.displayName)")) { connection in
            let matches = try await searchUIDs(.from(ByteBuffer(string: address)), charset: charset, in: folder,
                                               limit: 500, connection)
            guard let set = uidSet(matches) else { return }
            let found = try await fetchSummaries(.uidFetch(set, attributes, []), in: folder, connection)
                .filter { Trial.mayKeep(arrivedAt: $0.date) }   // (trial over: no new mail this way either)
            store.addFound(found, in: folder)
        }
    }

    /// Fetches the index details (sender address included) of particular messages, without
    /// caching them. For marking messages cached by older versions as junk.
    static func summaries(uids: [UInt32], in folder: Folder, account: UUID) async throws -> [MessageSummary] {
        if folder.isLocal {
            let store = MailStore.forAccount(account)
            return uids.compactMap { store.message(uid: $0, in: folder) }
        }
        guard let set = uidSet(uids) else { return [] }
        let attributes = summaryAttributes(for: account)
        return try await withFolder(folder, account: account, doing: String(localized: "Fetching \(uids.count) messages\u{2019} details in \(folder.displayName)")) { connection in
            try await fetchSummaries(.uidFetch(set, attributes, []), in: folder, connection)
        }
    }

    /// A search reply listing this many UIDs always fits on one line under the library's
    /// 8,192-byte limit (a UID has at most 10 digits: 700 × 11 bytes ≈ 7,700).
    static let safeSearchCount = 700

    /// Selects `folder` and returns the newest `limit` UIDs matching `key` for which `keep` is
    /// true (newest first is by position; the result is sorted by UID). A folder that can't be
    /// selected has none.
    ///
    /// A plain UID SEARCH answers with every match on one line, which drops the connection once
    /// it passes 8,192 bytes (IMAPDefaults.lineLengthLimit). So no search is sent that could
    /// match more than `safeSearchCount` messages: small folders are searched whole; otherwise
    /// the server is asked how many match (ESEARCH `RETURN (COUNT)`, a short reply), and a range
    /// with too many is split in two by position, newer half first, until each piece is small
    /// enough to search. Servers without ESEARCH are searched in windows of `safeSearchCount`
    /// positions, newest first. Either way it stops once it has `limit` matches to keep.
    static func searchUIDs(_ key: SearchKey, charset: String?, in folder: Folder, limit: Int = 500,
                           keep: (UInt32) -> Bool = { _ in true },
                           _ connection: IMAPConnection) async throws -> [UInt32] {
        let matches = try await matchingUIDs(key, charset: charset, in: folder, limit: limit, keep: keep, connection)
        return Array(matches.filter(keep).suffix(limit))
    }

    /// Like `searchUIDs`, but returns every match it came across, kept or not, sorted by UID.
    /// (It still stops once it has `limit` to keep.)
    static func matchingUIDs(_ key: SearchKey, charset: String?, in folder: Folder, limit: Int,
                             keep: (UInt32) -> Bool,
                             _ connection: IMAPConnection) async throws -> [UInt32] {
        guard let messageCount = try await selectIfPossible(folder, connection), messageCount > 0 else { return [] }

        var found: [UInt32] = []
        var kept = 0
        func add(_ matches: [UInt32]) {
            found += matches
            kept += matches.count(where: keep)
        }
        var hasExtendedSearch: Bool?   // not known until asked
        // Ranges of positions still to search, newest on top; `safe` ranges can't match too many.
        var pending: [(range: ClosedRange<UInt32>, safe: Bool)] =
            [(1...UInt32(messageCount), messageCount <= safeSearchCount)]
        while let next = pending.popLast(), kept < limit {
            let (range, safe) = next
            let scoped = range == 1...UInt32(messageCount) ? key : SearchKey.and([positions(range), key])
            if safe {
                add(try await plainSearch(scoped, charset: charset, connection))
                continue
            }
            let count: Int? = hasExtendedSearch == false ? nil : try await countMatches(scoped, charset: charset, connection)
            if hasExtendedSearch == nil { hasExtendedSearch = count != nil }
            guard let count else {
                pending += windows(range, size: UInt32(safeSearchCount)).map { ($0, true) }
                continue
            }
            if count == 0 { continue }
            if count <= safeSearchCount || range.count == 1 {
                add(try await plainSearch(scoped, charset: charset, connection))
            } else {
                let middle = range.lowerBound + UInt32(range.count / 2)
                pending.append((range.lowerBound...(middle - 1), false))
                pending.append((middle...range.upperBound, false))   // newer half next
            }
        }
        return found.sorted()
    }

    /// A range of positions cut into pieces of at most `size`, oldest first (so the newest is
    /// last, which is where `searchUIDs` takes the next one from).
    static func windows(_ range: ClosedRange<UInt32>, size: UInt32) -> [ClosedRange<UInt32>] {
        var pieces: [ClosedRange<UInt32>] = []
        var bottom = range.lowerBound
        while bottom <= range.upperBound {
            let top = range.upperBound - bottom >= size ? bottom + size - 1 : range.upperBound
            pieces.append(bottom...top)
            if top == range.upperBound { break }
            bottom = top + 1
        }
        return pieces
    }

    /// Selects `folder`, returning how many messages it holds, or nil if it can't be selected.
    static func selectIfPossible(_ folder: Folder, _ connection: IMAPConnection) async throws -> Int? {
        var messageCount = 0
        let selected = try await connection.send(.select(folder.mailboxName)) { _, responses in
            try await responses.forEach { response in
                if case .untagged(.mailboxData(.exists(let count))) = response { messageCount = count }
            }
        }
        return (try? selected.checkOK()) != nil ? messageCount : nil
    }

    /// A search key limited to some message positions.
    static func positions(_ range: ClosedRange<UInt32>) -> SearchKey {
        .sequenceNumbers(.set(MessageIdentifierSetNonEmpty(
            range: MessageIdentifierRange(SequenceNumber(rawValue: range.lowerBound)...SequenceNumber(rawValue: range.upperBound)))))
    }

    /// UID SEARCH, every match listed. Only for searches that can't match more than
    /// `safeSearchCount` messages.
    static func plainSearch(_ key: SearchKey, charset: String?, _ connection: IMAPConnection) async throws -> [UInt32] {
        var found: [UInt32] = []
        try await connection.send(.uidSearch(key: key, charset: charset)) { _, responses in
            try await responses.forEach { response in
                if case .untagged(.mailboxData(.search(let ids, _))) = response {
                    found.append(contentsOf: ids.map(\.rawValue))
                }
            }.checkOK()
        }
        return found
    }

    /// How many messages match (ESEARCH, RFC 4731: `UID SEARCH RETURN (COUNT)`), or nil if the
    /// server doesn't support it (it refuses the command, or answers without a count).
    static func countMatches(_ key: SearchKey, charset: String?, _ connection: IMAPConnection) async throws -> Int? {
        var count: Int?
        let answer = try await connection.send(.uidSearch(key: key, charset: charset, returnOptions: [.count])) { _, responses in
            try await responses.forEach { response in
                if case .untagged(.mailboxData(.extendedSearch(let result))) = response {
                    for item in result.returnData {
                        if case .count(let number) = item { count = number }
                    }
                }
            }
        }
        guard (try? answer.checkOK()) != nil else { return nil }
        return count
    }

    // MARK: - Connections for any account

    /// Runs `body` on `account`'s own connection (every account has one).
    static func withAccount<Result: Sendable>(
        _ account: AccountSettings,
        doing what: String,
        _ body: @escaping @Sendable (IMAPConnection) async throws -> Result
    ) async throws -> Result {
        try await withConnection(account: account.id, doing: what, body)
    }

    /// The account's mailbox for `role`, looking the special folders up on the server first if
    /// they aren't known yet, so Gmail never gets a stray "Sent" or "Drafts" label instead of
    /// its own. Servers that don't mark them get the plain name, created when first needed.
    static func resolveFolder(_ role: FolderRole, for account: AccountSettings, _ connection: IMAPConnection) async throws -> Folder {
        if let known = account.specialFolder(role) { return known }
        let mailboxes = try await listMailboxes(connection)
        let found = specialFolders(in: mailboxes, host: account.imapHost)
        if !found.isEmpty { SpecialFolders.save(found, for: account.id) }
        if let folder = found[role] { return folder }
        switch role {
        case .sent: return .named("Sent")
        case .trash: return .named("Trash")
        case .archive: return .named("Archive")
        case .drafts: return .named("Drafts")
        case .junk: return .named("Junk")
        }
    }

    // MARK: - Sending

    /// Files a copy of a sent message in the account's Sent mailbox, marked as read.
    static func saveToSent(_ message: Data, account: AccountSettings) async throws {
        try await withAccount(account, doing: String(localized: "Saving a copy of a sent message")) { connection in
            let sent = try await resolveFolder(.sent, for: account, connection)
            try await append(message, to: sent, connection)
        }
    }

    /// Appends a message to a mailbox (creating it if needed) with the given flags.
    static func append(_ message: Data, to folder: Folder, flags: [Flag] = [.seen], _ connection: IMAPConnection) async throws {
        try await createIfMissing(folder, connection)

        try await connection.append(to: folder.mailboxName) { _, responses, writer in
            let appendMessage = AppendMessage(
                options: AppendOptions(flagList: flags),
                data: AppendData(byteCount: message.count)
            )
            try await writer.write(message: appendMessage) { messageWriter in
                try await messageWriter.write(messageBytes: ByteBuffer(bytes: message))
            }
            try await writer.finish()
            try await responses.waitForCompletion().checkOK()
        }
    }

    // MARK: - Drafts

    /// Saves a draft in the account's Drafts mailbox, replacing earlier copies of it (the ones
    /// with the same Message-ID). The new copy goes in before the old ones come out, so a failure
    /// part-way never leaves no copy at all; anything left over is cleared by the next save.
    static func saveDraft(_ message: Data, messageID: String, account: AccountSettings) async throws {
        try await withAccount(account, doing: String(localized: "Saving a draft")) { connection in
            let drafts = try await resolveFolder(.drafts, for: account, connection)
            try await createIfMissing(drafts, connection)
            let older = try await uids(withMessageID: messageID, in: drafts, connection)
            try await append(message, to: drafts, flags: [.seen, .draft], connection)
            // Drafts is still selected from the search.
            if let set = uidSet(older) { try await remove(set, connection) }
        }
    }

    /// Deletes every saved copy of a draft (after it's sent, or when you choose Don't Save).
    ///
    /// After sending through Gmail (`afterSending`), it first waits for Gmail's own copy to be
    /// in Sent: deleting the draft (same Message-ID) before Gmail had filed it lost the sent
    /// message entirely (seen on a Google Workspace account with Undo Send off). A copy in
    /// Drafts that's the same Gmail message as the one in Sent is left alone. If Sent doesn't
    /// have it after a while, the draft stays: a leftover draft beats lost mail.
    static func deleteDraft(messageID: String, account: AccountSettings, afterSending: Bool = false) async throws {
        var sentMessages: Set<UInt64> = []
        if afterSending, account.isGmail {
            for attempt in 0..<sentWaits {
                if attempt > 0 { try await Task.sleep(for: .seconds(1)) }
                sentMessages = try await withAccount(account, doing: String(localized: "Looking for a sent message in Sent")) { connection in
                    let sent = try await resolveFolder(.sent, for: account, connection)
                    let found = try await uids(withMessageID: messageID, in: sent, connection)
                    return Set(try await gmailMessageIDs(found, connection).values)
                }
                if !sentMessages.isEmpty { break }
            }
            guard !sentMessages.isEmpty else { return }
        }
        try await withAccount(account, doing: String(localized: "Removing a draft\u{2019}s saved copies")) { connection in
            let drafts = try await resolveFolder(.drafts, for: account, connection)
            var saved = try await uids(withMessageID: messageID, in: drafts, connection)
            if !sentMessages.isEmpty {
                let ids = try await gmailMessageIDs(saved, connection)
                saved.removeAll { uid in ids[uid].map(sentMessages.contains) ?? true }
            }
            if let set = uidSet(saved) { try await remove(set, connection) }
        }
    }

    /// How many seconds a draft's cleanup waits for Gmail to file the sent message.
    static let sentWaits = 15

    /// The Gmail message (X-GM-MSGID) of each of these messages in the selected folder.
    static func gmailMessageIDs(_ uids: [UInt32], _ connection: IMAPConnection) async throws -> [UInt32: UInt64] {
        guard let set = uidSet(uids) else { return [:] }
        var found: [UInt32: UInt64] = [:]
        var uid: UInt32?
        var message: UInt64?
        try await connection.send(.uidFetch(set, [.uid, .gmailMessageID], [])) { _, responses in
            try await responses.forEach { response in
                guard case .fetch(let part) = response else { return }
                switch part {
                case .start:
                    uid = nil; message = nil
                case .startUID(let u):
                    uid = u.rawValue; message = nil
                case .simpleAttribute(.uid(let u)):
                    uid = u.rawValue
                case .simpleAttribute(.gmailMessageID(let id)):
                    message = id
                case .finish:
                    if let uid, let message { found[uid] = message }
                default:
                    break
                }
            }.checkOK()
        }
        return found
    }

    /// Selects `folder` and finds the messages with this Message-ID. A folder that doesn't
    /// exist has none.
    static func uids(withMessageID messageID: String, in folder: Folder, _ connection: IMAPConnection) async throws -> [UInt32] {
        let selected = try await connection.send(.select(folder.mailboxName)) { _, responses in
            try await responses.waitForCompletion()
        }
        guard (try? selected.checkOK()) != nil else { return [] }

        var found: [UInt32] = []
        let key = SearchKey.header("Message-ID", ByteBuffer(string: messageID))
        try await connection.send(.uidSearch(key: key)) { _, responses in
            try await responses.forEach { response in
                if case .untagged(.mailboxData(.search(let ids, _))) = response {
                    found.append(contentsOf: ids.map(\.rawValue))
                }
            }.checkOK()
        }
        return found
    }

    // MARK: - Helpers

    /// The sender's name if there is one, otherwise their address.
    static func describe(_ list: [EmailAddressListElement]) -> String {
        for element in list {
            if case .singleAddress(let address) = element {
                if let name = address.personName {
                    return MessageParser.decodeEncodedWords(String(buffer: name))
                }
                let mailbox = address.mailbox.map { String(buffer: $0) } ?? ""
                let host = address.host.map { String(buffer: $0) } ?? ""
                return host.isEmpty ? mailbox : "\(mailbox)@\(host)"
            }
        }
        return String(localized: "(unknown sender)")
    }

    /// Every person in an address list (groups opened up), with names decoded.
    static func addressList(_ list: [EmailAddressListElement]) -> [EmailAddress] {
        var people: [EmailAddress] = []
        func visit(_ element: EmailAddressListElement) {
            switch element {
            case .singleAddress(let address):
                let mailbox = address.mailbox.map { String(buffer: $0) } ?? ""
                let host = address.host.map { String(buffer: $0) } ?? ""
                guard !mailbox.isEmpty, !host.isEmpty else { return }
                let name = address.personName.map { MessageParser.decodeEncodedWords(String(buffer: $0)) } ?? ""
                people.append(EmailAddress(name: name, address: "\(mailbox)@\(host)"))
            case .group(let group):
                group.children.forEach(visit)
            }
        }
        list.forEach(visit)
        return people
    }

    /// The first bare address in an address list ("ann@example.com").
    static func firstAddress(_ list: [EmailAddressListElement]) -> String {
        for element in list {
            if case .singleAddress(let address) = element {
                let mailbox = address.mailbox.map { String(buffer: $0) } ?? ""
                let host = address.host.map { String(buffer: $0) } ?? ""
                if !mailbox.isEmpty { return host.isEmpty ? mailbox : "\(mailbox)@\(host)" }
            }
        }
        return ""
    }

    /// Every name and address in an address list, for the search index and the list's To
    /// ("Ann Lee <ann@example.com>, bob@example.org"), including the members of groups.
    static func searchText(_ list: [EmailAddressListElement]) -> String {
        var words: [String] = []
        func visit(_ element: EmailAddressListElement) {
            switch element {
            case .singleAddress(let address):
                let mailbox = address.mailbox.map { String(buffer: $0) } ?? ""
                let host = address.host.map { String(buffer: $0) } ?? ""
                guard !mailbox.isEmpty else { return }
                let bare = host.isEmpty ? mailbox : "\(mailbox)@\(host)"
                let name = address.personName.map { MessageParser.decodeEncodedWords(String(buffer: $0)) } ?? ""
                words.append(name.isEmpty ? bare : (name.contains(",") ? "\"\(name)\"" : name) + " <\(bare)>")
            case .group(let group):
                group.children.forEach(visit)
            }
        }
        list.forEach(visit)
        return words.joined(separator: ", ")
    }

    /// Converts the server's received-date into a Swift Date.
    static func makeDate(_ serverDate: ServerMessageDate) -> Date? {
        let c = serverDate.components
        var parts = DateComponents(year: c.year, month: c.month, day: c.day,
                                   hour: c.hour, minute: c.minute, second: c.second)
        parts.timeZone = TimeZone(secondsFromGMT: c.zoneMinutes * 60)
        return Calendar(identifier: .gregorian).date(from: parts)
    }
}

nonisolated enum LabelError: Error, CustomStringConvertible {
    case notAKeyword(String)

    var description: String {
        switch self {
        case .notAKeyword(let keyword): return String(localized: "\u{201C}\(keyword)\u{201D} can't be used as a label on this server.")
        }
    }
}
