import AppKit
import Foundation
import IMAPCommands
import NIOCore
import NIOIMAP
import NIOPosix
import Network

extension Notification.Name {
    /// The server reported new mail or other changes in a folder while the app was idling.
    /// `userInfo["folder"]` holds the folder's id (`[UInt8]`), `userInfo["account"]` the
    /// account's (`UUID`).
    static let mailboxDidChange = Notification.Name("mailboxDidChange")
    /// An account's connection came up or went down. `userInfo["status"]` is "Connected" or
    /// "Offline"; `userInfo["detail"]` explains, in plain words; `userInfo["account"]` says whose.
    static let connectionStatusDidChange = Notification.Name("connectionStatusDidChange")
}

/// One long-lived connection to an account's IMAP server: **every account has one**, so new
/// mail shows up in every inbox the moment it arrives.
///
/// Operations are queued as jobs and run one at a time, since IMAP commands depend on which
/// folder is selected. When there's nothing to do, the connection IDLEs on the folder it's
/// told to watch (the folder on screen for the account on screen, the inbox for the others),
/// so the server can announce new mail. If the connection drops, it reconnects on its own,
/// waiting a little longer after each failure.
nonisolated final class MailSession: @unchecked Sendable {
    /// The account this connection logs in as.
    let accountID: UUID

    private init(accountID: UUID) {
        self.accountID = accountID
    }

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var sessions: [UUID: MailSession] = [:]

    /// The connection for an account, created (not yet connected) on first use.
    static func forAccount(_ id: UUID) -> MailSession {
        registryLock.lock()
        defer { registryLock.unlock() }
        if let session = sessions[id] { return session }
        let session = MailSession(accountID: id)
        sessions[id] = session
        return session
    }

    /// The account on screen's connection.
    static var current: MailSession { forAccount(Accounts.currentID) }

    /// Ends the connections of accounts that have been removed.
    static func closeRemovedAccounts() {
        let existing = Set(Accounts.all.map(\.id))
        registryLock.lock()
        let gone = sessions.filter { !existing.contains($0.key) }
        for id in gone.keys { sessions[id] = nil }
        registryLock.unlock()
        for session in gone.values { session.stop() }
    }

    private struct Job: Sendable {
        let id = UUID()
        /// The account the job belongs to.
        let account: UUID
        /// The folder to select first, or nil if the job doesn't need one (or selects its own).
        let folder: Folder?
        /// What it's for, in plain words, for Window ▸ Connections ("Checking Inbox for new mail").
        let what: String
        let run: @Sendable (IMAPConnection) async throws -> Void
        /// Reports a failure to the caller when the job can't run at all.
        let fail: @Sendable (any Error) -> Void
    }

    private let lock = NSLock()
    private var jobs: [Job] = []
    private var wakeup: Wakeup?           // set while idling
    private var runner: Task<Void, Never>?
    /// The job running now, so it can be failed if its connection is abandoned.
    private var running: Job?
    private var watched = Folder.inbox     // the folder to idle on
    private var isStopped = false          // the account was removed

    /// How long to idle before starting a fresh IDLE. Servers drop IDLE after about 30 minutes,
    /// but home routers forget a quiet connection sooner, without telling either end; renewing
    /// every few minutes finds a dead connection (and replaces it) before you need it.
    private let idleLimit = Duration.seconds(8 * 60)

    /// How often to check for new mail on servers without IDLE.
    private let pollInterval = Duration.seconds(120)

    /// How long connecting and logging in may take before the attempt is given up for a new one.
    /// (tests/session_connect shortens it.)
    var connectLimit = Duration.seconds(45)

    // MARK: - Public interface

    /// Runs `body` on the shared connection, after selecting `folder` if one is given,
    /// and returns its result once it has had its turn. If `account` isn't the account the
    /// connection belongs to when the job's turn comes, it fails with CancellationError.
    /// `what` says what it's for, in Window ▸ Connections.
    func perform<T: Sendable>(
        in folder: Folder?,
        account: UUID,
        what: String,
        _ body: @escaping @Sendable (IMAPConnection) async throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            let once = OnceContinuation(continuation)
            enqueue(Job(
                account: account,
                folder: folder,
                what: what,
                run: { connection in
                    do {
                        once.resume(with: .success(try await body(connection)))
                    } catch {
                        // The caller hears which server; the loop gets the original, to reconnect.
                        once.resume(with: .failure(ConnectionProblem.tagging(error, with: Accounts.account(account))))
                        throw error
                    }
                },
                fail: { error in once.resume(with: .failure(ConnectionProblem.tagging(error, with: Accounts.account(account)))) }
            ))
        }
    }

    /// Sets the folder to watch for new mail (the one on screen).
    func watch(_ folder: Folder) {
        // A mailbox on this Mac only has nothing to watch on the server: the inbox instead.
        let folder = folder.isLocal ? Folder.inbox : folder
        lock.lock()
        let changed = watched != folder
        watched = folder
        let currentWakeup = wakeup
        lock.unlock()
        if changed { currentWakeup?.fire(.work) }   // stop idling on the old folder
        startIfNeeded()
    }

    /// Ends the connection for good (the account was removed). Anything queued is cancelled.
    func stop() {
        lock.lock()
        let oldRunner = runner
        runner = Task {}   // never nil again, so nothing restarts it
        isStopped = true
        let pending = jobs
        jobs = []
        let currentWakeup = wakeup
        lock.unlock()
        oldRunner?.cancel()
        currentWakeup?.fire(.timeout)
        for job in pending { job.fail(CancellationError()) }
        Connections.forget(accountID)
    }

    /// Abandons the connection and starts a new one, keeping what's queued: after the network
    /// changed or the Mac woke, when the old connection may be dead without knowing it (a
    /// command on it would wait for an answer forever). The job running on it, if any, fails.
    func reconnect(detail: String? = nil) {
        lock.lock()
        guard runner != nil, !isStopped else {
            lock.unlock()
            return
        }
        let oldRunner = runner
        runner = nil
        let stuck = running
        running = nil
        let currentWakeup = wakeup
        wakeup = nil
        lock.unlock()

        oldRunner?.cancel()
        currentWakeup?.fire(.timeout)
        stuck?.fail(IMAPConnection.Error.connectionClosed)
        if let account = Accounts.account(accountID) {
            post(.connectionStatusDidChange, ["status": "Offline", "account": account.id,
                                              "detail": detail ?? String(localized: "The network changed. Reconnecting to \(account.imapHost)…")])
        }
        startIfNeeded()
    }

    /// Reconnects every account (the network changed, or the Mac woke).
    static func reconnectAll(because reason: String) {
        registryLock.lock()
        let all = Array(sessions.values)
        registryLock.unlock()
        guard !all.isEmpty else { return }
        print("Reconnecting all accounts: \(reason)")
        for session in all { session.reconnect() }
    }

    /// Drops the connection and starts a new one, e.g. after the account's settings changed.
    /// Anything still queued fails with a cancellation error.
    func restart() {
        lock.lock()
        let oldRunner = runner
        runner = nil
        let pending = jobs + (running.map { [$0] } ?? [])
        jobs = []
        running = nil
        let currentWakeup = wakeup
        wakeup = nil
        lock.unlock()

        oldRunner?.cancel()
        currentWakeup?.fire(.timeout)
        for job in pending { job.fail(CancellationError()) }
        reportWaiting()
        startIfNeeded()
    }

    // MARK: - Queue

    private func enqueue(_ job: Job) {
        lock.lock()
        jobs.append(job)
        let currentWakeup = wakeup
        lock.unlock()
        reportWaiting()
        currentWakeup?.fire(.work)   // stop idling so the job can run
        startIfNeeded()
    }

    /// The next job, now marked as running. None for a connection that's been abandoned.
    private func takeJob() -> Job? {
        lock.lock()
        guard !Task.isCancelled, !jobs.isEmpty else {
            lock.unlock()
            return nil
        }
        running = jobs.removeFirst()
        let job = running
        lock.unlock()
        reportWaiting()
        return job
    }

    /// Tells Window ▸ Connections what's queued now.
    private func reportWaiting() {
        lock.lock()
        let labels = jobs.map(\.what)
        lock.unlock()
        Connections.waiting(accountID, labels)
    }

    /// The job is over (unless it was already failed by `reconnect`).
    private func finishJob(_ job: Job) {
        lock.lock()
        if running?.id == job.id { running = nil }
        lock.unlock()
    }

    private func failAllJobs(_ error: any Error) {
        lock.lock()
        let pending = jobs
        jobs = []
        lock.unlock()
        for job in pending { job.fail(error) }
        reportWaiting()
    }

    private var watchedFolder: Folder {
        lock.lock()
        defer { lock.unlock() }
        return watched
    }

    private func startIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard runner == nil else { return }
        runner = Task { await self.runLoop() }
    }

    // MARK: - Connection loop

    /// Connects, serves jobs until the connection drops, and reconnects, until cancelled.
    private func runLoop() async {
        var delay = Duration.seconds(1)
        while !Task.isCancelled {
            // The account's settings as they are now; this connection keeps them until it ends.
            guard let account = Accounts.account(accountID) else { return }   // removed
            var didConnect = false
            Connections.now(account.id, .connecting(host: account.imapHost))
            // A server that takes the connection but never greets (or never finishes TLS, or never
            // answers the login) would hold it here forever, everything queued waiting behind it:
            // the library's wait for the greeting can't be cancelled. So it's abandoned, left to
            // fail on its own, and a fresh connection takes over, as with IDLE below.
            let connectTimer = Task {
                try? await Task.sleep(for: connectLimit)
                guard !Task.isCancelled else { return }
                print("\(account.imapHost) didn't answer within \(connectLimit); reconnecting")
                self.reconnect(detail: String(localized: "\(account.imapHost) didn\u{2019}t answer. Trying again\u{2026}"))
            }
            defer { connectTimer.cancel() }
            do {
                try await IMAPConnection.withConnection(configuration: MailClient.configuration(for: account)) { (_, connection) -> Void in
                    // The greeting came after this connection was given up on: a new one has taken over.
                    guard !Task.isCancelled else { return }
                    Connections.now(account.id, .loggingIn(host: account.imapHost))
                    do {
                        try await MailClient.login(connection, as: account)
                    } catch let refusal as TaggedResponse.StateNotOK {
                        throw LoginFailed(refusal: refusal)
                    }
                    connectTimer.cancel()
                    guard !Task.isCancelled else { return }
                    didConnect = true
                    print("Connected to \(account.imapHost) as \(account.username)")
                    post(.connectionStatusDidChange, ["status": "Connected", "detail": String(localized: "Connected to \(account.imapHost)."),
                                                      "account": account.id])
                    delay = .seconds(1)
                    try await serve(connection, account: account)
                }
            } catch {
                guard !Task.isCancelled else { break }
                // The full technical error goes to Xcode's console; the window gets plain words.
                print("Connection to \(account.imapHost) ended: \(error)")
                let reason: String
                if error is LoginFailed || error is OAuthError || didConnect {
                    reason = friendlyDescription(of: ConnectionProblem.tagging(error, with: account))
                } else {
                    reason = String(localized: "Can\u{2019}t reach \(account.imapHost) right now.")
                }
                post(.connectionStatusDidChange, ["status": "Offline", "detail": String(localized: "\(reason) Retrying automatically."),
                                                  "account": account.id])
                Connections.now(account.id, .offline(reason: reason, retry: .now + TimeInterval(delay.components.seconds)))
                // Don't leave callers waiting for a connection that may not come back soon.
                failAllJobs(error)
            }
            guard !Task.isCancelled else { break }
            await pause(for: delay)
            delay = min(delay * 2, .seconds(60))
        }
    }

    /// Waits before reconnecting, but stops early if something is queued, so an action taken
    /// while offline retries right away instead of waiting out the delay.
    private func pause(for duration: Duration) async {
        let wakeup = Wakeup()
        lock.lock()
        if !jobs.isEmpty {
            lock.unlock()
            return
        }
        self.wakeup = wakeup
        lock.unlock()

        let timer = Task {
            try? await Task.sleep(for: duration)
            wakeup.fire(.timeout)
        }
        _ = await wakeup.wait()
        timer.cancel()

        lock.lock()
        if self.wakeup === wakeup { self.wakeup = nil }
        lock.unlock()
    }

    /// Runs queued jobs; when there are none, idles until there's work or news from the server.
    private func serve(_ connection: IMAPConnection, account: AccountSettings) async throws {
        var selected: Folder?
        let canIdle = try await supportsIdle(connection)
        if !canIdle { print("\(account.imapHost) doesn't support IDLE; checking for mail every 2 minutes instead") }

        while !Task.isCancelled {
            if let job = takeJob() {
                guard job.account == account.id else {
                    // Queued for another account: never run it against this server.
                    job.fail(CancellationError())
                    continue
                }
                defer { finishJob(job) }
                Connections.now(account.id, .working(job.what))
                if let folder = job.folder, folder != selected {
                    let reply: TaggedResponse
                    do {
                        reply = try await connection.send(.select(folder.mailboxName)) { _, responses in
                            try await responses.waitForCompletion()
                        }
                    } catch {
                        job.fail(error)   // don't leave the caller waiting while this reconnects
                        throw error
                    }
                    do {
                        try reply.checkOK()
                        selected = folder
                    } catch {
                        selected = nil
                        job.fail(error)
                        continue
                    }
                }

                do {
                    try await job.run(connection)
                } catch let error as IMAPConnection.Error {
                    throw error   // the connection itself failed: reconnect
                } catch {
                    // The server refused something; the job has already told its caller.
                }
                // A job without a folder may have selected one itself (syncing does).
                if job.folder == nil { selected = nil }
            } else {
                let folder = watchedFolder
                if folder != selected {
                    let reply = try await connection.send(.select(folder.mailboxName)) { _, responses in
                        try await responses.waitForCompletion()
                    }
                    guard (try? reply.checkOK()) != nil else {
                        // The folder is gone (deleted elsewhere, say): watch the inbox instead.
                        lock.lock()
                        watched = .inbox
                        lock.unlock()
                        selected = nil
                        continue
                    }
                    selected = folder
                }
                Connections.now(account.id, canIdle ? .watching(folder: folder.displayName) : .polling(folder: folder.displayName))
                if canIdle {
                    if try await idle(connection) == .serverChange {
                        post(.mailboxDidChange, ["folder": folder.id, "account": account.id])
                    }
                } else {
                    // No IDLE: wait a while (or until there's work), then have the app check.
                    await pause(for: pollInterval)
                    if takeNothingQueued() {
                        post(.mailboxDidChange, ["folder": folder.id, "account": account.id])
                    }
                }
            }
        }
    }

    /// Whether the server offers IDLE (almost all do, including Gmail).
    private func supportsIdle(_ connection: IMAPConnection) async throws -> Bool {
        var capabilities: [Capability] = []
        try await connection.send(.capability) { _, responses in
            try await responses.forEach { response in
                if case .untagged(.capabilityData(let list)) = response {
                    capabilities.append(contentsOf: list)
                }
            }.checkOK()
        }
        return capabilities.contains(.idle)
    }

    /// True if no job is waiting (so a pause ended because time ran out, not because of work).
    private func takeNothingQueued() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return jobs.isEmpty
    }

    /// Runs IDLE until a job is queued, the server reports a change, or the time limit passes.
    private func idle(_ connection: IMAPConnection) async throws -> Wakeup.Reason {
        let wakeup = Wakeup()
        lock.lock()
        if !jobs.isEmpty {
            lock.unlock()
            return .work
        }
        self.wakeup = wakeup
        lock.unlock()
        defer {
            lock.lock()
            if self.wakeup === wakeup { self.wakeup = nil }
            lock.unlock()
        }

        let limit = idleLimit
        let timer = Task {
            try? await Task.sleep(for: limit)
            wakeup.fire(.timeout)
        }
        defer { timer.cancel() }

        // Fires once the server answers "+ idling" (or, if the IDLE fails, when its stream ends).
        let confirmed = Wakeup()
        // Fires when the IDLE command is completely finished: its final OK has arrived (.work),
        // or the server never sent it (.timeout).
        let finished = Wakeup()
        // A server that doesn't answer in time is gone (the network dropped without the
        // connection noticing): give up on this connection rather than wait forever.
        let answerLimit = Duration.seconds(10)
        // No "+ idling" in time: this connection can't be ended cleanly (sending DONE now would
        // stop the app, see below), so it's left to fail on its own while a new one takes over.
        let confirmTimer = Task {
            try? await Task.sleep(for: answerLimit)
            guard !Task.isCancelled else { return }
            print("\(Accounts.account(self.accountID)?.imapHost ?? "The server") didn't start IDLE; reconnecting")
            self.reconnect(detail: String(localized: "The server stopped answering. Reconnecting…"))
        }
        defer { confirmTimer.cancel() }

        let reason = try await connection.sendIdle { _, responses in
            // Listen to the server in the background. This keeps going until the IDLE command
            // completes, which happens after this handler returns and DONE is sent.
            Task {
                do {
                    for try await response in responses {
                        switch response {
                        case .idleStarted:
                            confirmed.fire(.work)
                        case .untagged(.mailboxData(.exists)),       // new mail
                             .untagged(.messageData(.expunge)),      // a message was removed
                             .untagged(.messageData(.vanished)),
                             .fetch:                                 // flags changed
                            wakeup.fire(.serverChange)
                        default:
                            break
                        }
                    }
                } catch {
                    // The connection broke; the next command will notice.
                }
                confirmed.fire(.timeout)
                wakeup.fire(.timeout)   // the IDLE ended on the server's side
                finished.fire(.work)
            }

            // Wait for the server to confirm IDLE before doing anything else, however soon work
            // arrives, and however long it takes: ending IDLE (sending DONE) before "+ idling" is
            // a programming error as far as the library is concerned, and it stops the app. (Only
            // the end of the stream, when the connection itself is gone, gets past this early.)
            let started = await confirmed.wait()
            confirmTimer.cancel()
            guard started == .work else {
                throw IMAPConnection.Error.connectionClosed   // IDLE never started
            }
            return await wakeup.wait()
        }

        // sendIdle returns as soon as DONE is sent, but the server's final OK for this IDLE comes
        // a moment later. Wait for it: the library won't start another IDLE while this one is
        // still open, and stops the app if asked to. No answer at all means the connection is
        // dead: end it, and a fresh one is made.
        let finishTimer = Task {
            try? await Task.sleep(for: answerLimit)
            finished.fire(.timeout)
        }
        defer { finishTimer.cancel() }
        guard await finished.wait() == .work else {
            print("\(Accounts.account(accountID)?.imapHost ?? "The server") didn't finish IDLE; reconnecting")
            throw IMAPConnection.Error.connectionClosed
        }
        return reason
    }

    private func post(_ name: Notification.Name, _ info: [String: any Sendable]) {
        Task { @MainActor in
            NotificationCenter.default.post(name: name, object: nil, userInfo: info)
        }
    }
}

/// Reconnects every account when the network comes back or changes (Wi-Fi dropping and
/// returning, a different network) and when the Mac wakes: connections made before may be
/// dead without knowing it.
nonisolated enum NetworkWatcher {
    private static let monitor = NWPathMonitor()
    private static let queue = DispatchQueue(label: "dumbmail.network")
    nonisolated(unsafe) private static var last: (satisfied: Bool, interfaces: [String])?
    nonisolated(unsafe) private static var started = false

    /// Starts watching (once; later calls do nothing).
    @MainActor static func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { path in
            // On `queue`, so `last` is only touched there.
            let now = (satisfied: path.status == .satisfied,
                       interfaces: path.availableInterfaces.map(\.name).sorted())
            defer { last = now }
            guard let before = last, now.satisfied else { return }   // the first report, or offline
            if !before.satisfied {
                MailSession.reconnectAll(because: "the network is back")
            } else if before.interfaces != now.interfaces {
                MailSession.reconnectAll(because: "the network changed")
            }
        }
        monitor.start(queue: queue)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
            MailSession.reconnectAll(because: "the Mac woke")
        }
    }
}

/// A one-time signal that several things can race to fire; the first reason wins.
nonisolated final class Wakeup: @unchecked Sendable {
    enum Reason: Sendable {
        case work           // a job was queued, or the watched folder changed
        case serverChange   // the server reported something new
        case timeout        // time to renew IDLE, or it ended
    }

    private let lock = NSLock()
    private var reason: Reason?
    private var continuation: CheckedContinuation<Reason, Never>?

    func fire(_ newReason: Reason) {
        lock.lock()
        guard reason == nil else {
            lock.unlock()
            return
        }
        reason = newReason
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: newReason)
    }

    /// Waits for the first `fire`. Call at most once.
    func wait() async -> Reason {
        await withCheckedContinuation { (continuation: CheckedContinuation<Reason, Never>) in
            lock.lock()
            if let reason {
                lock.unlock()
                continuation.resume(returning: reason)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }
}

/// Resumes a throwing continuation at most once.
nonisolated final class OnceContinuation<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?

    init(_ continuation: CheckedContinuation<T, any Error>) {
        self.continuation = continuation
    }

    func resume(with result: Result<T, any Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}

/// The server turned down the username or password.
nonisolated struct LoginFailed: Error {
    let refusal: TaggedResponse.StateNotOK
}

/// A connection-level failure, tagged with the server it happened on, so the message names
/// that account's server rather than whichever account is current.
nonisolated struct ConnectionProblem: Error {
    let host: String
    let port: UInt16
    let underlying: any Error

    /// `error` tagged with `account`'s server if it's about the connection itself (it can't be
    /// reached, dropped, or refused the login); anything else is returned as it was.
    static func tagging(_ error: any Error, with account: AccountSettings?) -> any Error {
        guard let account, error is LoginFailed || error is IMAPConnection.Error || error is NIOConnectionError else {
            return error
        }
        return ConnectionProblem(host: account.imapHost, port: account.imapPortNumber, underlying: error)
    }
}

/// A plain-English description of an error, for the window: every error a person sees goes
/// through here. (The technical version goes to Xcode's console in Debug builds only.)
nonisolated func friendlyDescription(of error: any Error) -> String {
    switch error {
    case is CancellationError:
        return String(localized: "Cancelled.")
    case let problem as ConnectionProblem:
        return describe(problem)
    case is LoginFailed, is IMAPConnection.Error, is NIOConnectionError:
        // Untagged, so which server isn't known.
        return String(localized: "Lost the connection to the mail server.")
    case let error as TaggedResponse.StateNotOK:
        return String(localized: "The server refused: \(serverText(error))")
    case let error as SMTPError:
        return error.description
    case let error as IMAPLoginError:
        return error.description
    case let error as OAuthError:
        return error.description
    case let error as OutboxError:
        return error.description
    case let error as ProviderVacationError:
        return error.description
    default:
        return plainDescription(of: error)
    }
}

/// Any other error, in words fit to show: dumbmail's own errors as they describe themselves,
/// and the system's message where it's written for people (files, networking, the App Store).
/// For anything else, such as a library's internal error, a general sentence: never a type
/// name, internal state, code or stack trace.
nonisolated func plainDescription(of error: any Error) -> String {
    // Only a type that writes its own description: any other would print its internals.
    if String(reflecting: type(of: error)).hasPrefix("Dumbmail."), type(of: error) is CustomStringConvertible.Type {
        return String(describing: error)
    }
    if error is LocalizedError { return error.localizedDescription }
    let forPeople = [NSCocoaErrorDomain, NSURLErrorDomain, NSPOSIXErrorDomain, "SKErrorDomain", "ASDErrorDomain"]
    if forPeople.contains((error as NSError).domain) { return error.localizedDescription }
    return String(localized: "Something went wrong. Try again in a moment.")
}

private nonisolated func describe(_ problem: ConnectionProblem) -> String {
    let host = problem.host
    switch problem.underlying {
    case let error as LoginFailed:
        return String(localized: "Couldn't log in to \(host): \(serverText(error.refusal)). Check the account in Settings.")
    case let error as IMAPConnection.Error where error.isUnexpectedGreeting:
        return String(localized: "\(host) didn't answer like a mail server. Check the server name in Settings.")
    case let error where isRefusedConnection(error):
        // Nothing is listening. On this machine that's usually a local proxy that isn't running.
        let port = String(problem.port)
        if SMTPConfiguration.isOnThisMac(host) {
            return String(localized: "Couldn\u{2019}t connect to \(host):\(port). Is Proton Mail Bridge (or your local mail proxy) running?")
        }
        return String(localized: "\(host) refused the connection on port \(port). Check the server and port in Settings.")
    default:
        return String(localized: "Lost the connection to \(host).")
    }
}

private nonisolated extension IMAPConnection.Error {
    var isUnexpectedGreeting: Bool {
        if case .unexpectedGreeting = self { return true }
        return false
    }
}

/// The connection was refused: the host is up, but nothing is listening on that port. The
/// library reports it inside `.connectionFailed`; NIO's own error is checked too.
private nonisolated func isRefusedConnection(_ error: any Error) -> Bool {
    switch error {
    case IMAPConnection.Error.connectionFailed(let underlying):
        return isRefusedConnection(underlying)
    case let error as NIOConnectionError:
        return error.isRefused
    default:
        return false
    }
}

private nonisolated extension NIOConnectionError {
    /// Every address tried refused the connection (ECONNREFUSED): the host is up, but nothing
    /// is listening on that port.
    var isRefused: Bool {
        !connectionErrors.isEmpty && connectionErrors.allSatisfy { ($0.error as? IOError)?.errnoCode == ECONNREFUSED }
    }
}

/// The human-readable part of a server's NO or BAD reply, e.g. "Invalid credentials (Failure)".
private nonisolated func serverText(_ refusal: TaggedResponse.StateNotOK) -> String {
    switch refusal.state {
    case .no(let text), .bad(let text), .ok(let text):
        return text.text
    }
}
