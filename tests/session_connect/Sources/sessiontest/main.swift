import Foundation

// A server that takes the connection and then says nothing must not hold an account's
// connection (and everything queued on it) forever: after `connectLimit` the attempt is given up
// and a fresh connection takes over. The fake server's first connection never greets, the
// second greets but never answers the login, the third works. A job queued at the start must
// run on the third; the two abandoned ones must never count as connected.
//   sessiontest   (run.sh builds and runs it)
DispatchQueue.global().asyncAfter(deadline: .now() + 60) { print("FAIL timed out"); exit(2) }
nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String, _ detail: String = "") {
    print((ok ? "ok   " : "FAIL ") + what + (ok || detail.isEmpty ? "" : "\n     " + detail))
    if !ok { failures += 1 }
}

// MARK: - The fake server

/// How the fake server treats each connection, in the order they arrive.
nonisolated enum Mode: Sendable { case silent, muteLogin, normal }

nonisolated final class FakeServer: @unchecked Sendable {
    let modes: [Mode]
    private(set) var port: UInt16 = 0
    private let lock = NSLock()
    private var accepted = 0
    /// Connections held open without a word, so the client sees silence rather than a close.
    private var held: [Int32] = []
    /// Which connection (1, 2, 3…) the NOOPs after login arrived on.
    private(set) var jobConnections: [Int] = []

    init(modes: [Mode]) { self.modes = modes }

    func start() {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        listen(listener, 8)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(listener, $0, &length) }
        }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread {
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                self.lock.lock()
                self.accepted += 1
                let number = self.accepted
                let mode = number <= self.modes.count ? self.modes[number - 1] : .normal
                if mode == .silent { self.held.append(client) }
                self.lock.unlock()
                if mode != .silent {
                    Thread.detachNewThread { self.talk(client, number: number, mode: mode) }
                }
            }
        }
    }

    var connections: Int {
        lock.lock(); defer { lock.unlock() }
        return accepted
    }

    private func talk(_ client: Int32, number: Int, mode: Mode) {
        func say(_ text: String) { _ = text.withCString { write(client, $0, strlen($0)) } }
        say("* OK fake ready\r\n")
        var loggedIn = false
        var idleTag: String?
        var pending = ""
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { close(client); return }
            pending += String(decoding: buffer[0..<count], as: UTF8.self)
            while let end = pending.range(of: "\r\n") {
                let line = String(pending[..<end.lowerBound])
                pending = String(pending[end.upperBound...])
                if line == "DONE", let tag = idleTag {
                    idleTag = nil
                    say("\(tag) OK idle done\r\n")
                    continue
                }
                let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
                guard parts.count >= 2 else { continue }
                let (tag, command) = (parts[0], parts[1].uppercased())
                switch command {
                case "NOOP" where !loggedIn:
                    // The login stand-in (stubs.swift).
                    if mode == .muteLogin { continue }   // never answered
                    loggedIn = true
                    say("\(tag) OK logged in\r\n")
                case "NOOP":
                    lock.lock(); jobConnections.append(number); lock.unlock()
                    say("\(tag) OK done\r\n")
                case "CAPABILITY":
                    say("* CAPABILITY IMAP4rev1 IDLE\r\n\(tag) OK done\r\n")
                case "SELECT":
                    say("* 0 EXISTS\r\n\(tag) OK [READ-WRITE] done\r\n")
                case "IDLE":
                    idleTag = tag
                    say("+ idling\r\n")
                default:
                    say("\(tag) OK done\r\n")
                }
            }
        }
    }
}

// MARK: - The test

let server = FakeServer(modes: [.silent, .muteLogin, .normal])
server.start()
Accounts.only.imapPortNumber = server.port

// What the main window would have been told.
nonisolated final class Statuses: @unchecked Sendable {
    let lock = NSLock()
    var heard: [(status: String, detail: String)] = []
}
let statuses = Statuses()
NotificationCenter.default.addObserver(forName: .connectionStatusDidChange, object: nil, queue: nil) { note in
    let status = note.userInfo?["status"] as? String ?? ""
    let detail = note.userInfo?["detail"] as? String ?? ""
    statuses.lock.lock(); statuses.heard.append((status, detail)); statuses.lock.unlock()
}

let limit = Duration.seconds(2)
let session = MailSession.forAccount(Accounts.only.id)
session.connectLimit = limit
let started = ContinuousClock.now
let answer = try? await session.perform(in: nil, account: Accounts.only.id, what: "A queued job") { connection in
    try await connection.send(.noop) { _, responses in
        try await responses.waitForCompletion().checkOK()
    }
    return "ran"
}
let took = ContinuousClock.now - started
try? await Task.sleep(for: .milliseconds(500))   // the last notifications, posted on the main actor

check(answer == "ran", "the job queued while the server was silent ran in the end")
check(took >= limit * 2 && took < limit * 2 + .seconds(5),
      "it waited out two silent attempts, and no more (\(took))")
check(server.connections == 3, "three connections: silent, mute at login, working", "\(server.connections)")
check(server.jobConnections == [3], "the job ran on the working connection", "\(server.jobConnections)")

statuses.lock.lock()
let heard = statuses.heard
statuses.lock.unlock()
let giveUps = heard.filter { $0.status == "Offline" && $0.detail.contains("didn\u{2019}t answer") }
check(giveUps.count == 2, "the window heard the server didn't answer, twice", "\(heard)")
check(heard.filter { $0.status == "Connected" }.count == 1, "connected once: the abandoned attempts never claim to be", "\(heard)")
check(heard.last?.status == "Connected", "connected at the end", "\(heard)")

let states = Connections.states
check(states.contains(.loggingIn(host: "127.0.0.1")), "Connections heard it logging in (the second attempt got that far)")
check(states.last == .watching(folder: "INBOX"), "Connections ends on watching INBOX", "\(states)")

print(failures == 0 ? "All passed." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
