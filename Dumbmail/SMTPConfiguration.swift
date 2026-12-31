import Foundation
import os

/// How to reach the outgoing (SMTP) server.
nonisolated struct SMTPConfiguration: Sendable {
    var host: String
    var port: UInt16
    var security: SMTPSecurity
    /// Nil for a server that needs no login (the local test server).
    var login: SMTPLogin?
    /// A server on this Mac (the test server, Proton Mail Bridge): nothing sent to it leaves the
    /// Mac, so a password may go unencrypted.
    static func isOnThisMac(_ host: String) -> Bool {
        let host = host.lowercased()
        return host == "localhost" || host == "::1" || host == "[::1]" || host.hasPrefix("127.")
    }
}

/// How the connection to the SMTP server is encrypted.
nonisolated enum SMTPSecurity: String, Sendable, CaseIterable {
    /// Encrypted from the start, as on port 465 (Gmail).
    case tls
    /// Plain at first, then upgraded with STARTTLS before anything private is sent, as on
    /// port 587 (Outlook, iCloud, most others). If the server doesn't offer STARTTLS, nothing
    /// is sent.
    case startTLS
    /// Unencrypted: only for a server on this Mac (the test server, Proton Mail Bridge).
    case none
}

nonisolated enum SMTPLogin: Sendable {
    case password(user: String, password: String)
    /// Google or Microsoft sign-in: an access token, sent with XOAUTH2.
    case oauth(user: String, account: AccountSettings)
}

nonisolated enum SMTPError: Error, CustomStringConvertible {
    case connectionFailed(String)
    case unexpectedReply(command: String, reply: String)
    case insecure
    case noStartTLS

    var description: String {
        switch self {
        case .connectionFailed(let reason):
            return String(localized: "Couldn't reach the mail server: \(reason)")
        case .unexpectedReply(let command, let reply):
            return String(localized: "The mail server refused \(command): \(reply)")
        case .insecure:
            return String(localized: "Refusing to send a password over an unencrypted connection.")
        case .noStartTLS:
            return String(localized: "The outgoing server doesn't offer encryption (STARTTLS) on this port, so nothing was sent. Check the port and security setting.")
        }
    }
}

/// A minimal SMTP client: enough to hand one finished message to a server.
nonisolated enum SMTPClient {

    /// Connects, says hello, encrypts if asked (STARTTLS), and logs in.
    static func openSession(_ config: SMTPConfiguration) async throws -> LineConnection {
        let connection = try await LineConnection.open(host: config.host, port: config.port,
                                                       tls: config.security == .tls)
        do {
            let greeting = try await connection.readReply()
            guard greeting.code == 220 else {
                throw SMTPError.unexpectedReply(command: String(localized: "the connection"), reply: greeting.text)
            }

            // An address literal reveals nothing about this Mac and needs no DNS lookup.
            var hello = try await connection.command("EHLO [127.0.0.1]", expecting: [250])

            if config.security == .startTLS {
                guard offers("STARTTLS", in: hello) else { throw SMTPError.noStartTLS }
                try await connection.command("STARTTLS", expecting: [220])
                try await connection.startTLS()
                // Everything the server said before encryption is forgotten (RFC 3207).
                hello = try await connection.command("EHLO [127.0.0.1]", expecting: [250])
            }

            // Fails closed: only 235 lets the connection be used; anything else is thrown and the
            // connection closed below, so nothing is sent on it.
            do {
                switch config.login {
                case nil:
                    break
                case .password(let user, let password):
                    guard config.security != .none || SMTPConfiguration.isOnThisMac(config.host) else { throw SMTPError.insecure }
                    let token = Data("\0\(user)\0\(password)".utf8).base64EncodedString()
                    try await connection.command("AUTH PLAIN \(token)", expecting: [235], shownAs: String(localized: "the login"))
                case .oauth(let user, let account):
                    guard config.security != .none else { throw SMTPError.insecure }
                    try await authenticateXOAUTH2(connection, user: user, account: account)
                }
            } catch {
                AuthLog.log.error("SMTP login to \(config.host, privacy: .public) denied (\(String(describing: type(of: error)), privacy: .public))")
                throw error
            }
            return connection
        } catch {
            connection.close()
            throw error
        }
    }

    /// AUTH XOAUTH2 with a current access token. If the server turns it down, it explains in a
    /// 334 challenge, which gets an empty answer before the final refusal; then the token is
    /// fetched fresh and tried once more.
    static func authenticateXOAUTH2(_ connection: LineConnection, user: String, account: AccountSettings) async throws {
        for attempt in 1...2 {
            let token = try await OAuthTokens.shared.accessToken(for: account)
            let message = xoauth2(user: user, accessToken: token).base64EncodedString()
            try await connection.write(Data("AUTH XOAUTH2 \(message)\r\n".utf8))
            var reply = try await connection.readReply()
            if reply.code == 334 {
                try await connection.write(Data("\r\n".utf8))
                reply = try await connection.readReply()
            }
            if reply.code == 235 { return }
            if attempt == 1, reply.code == 535 || reply.code == 454 {
                await OAuthTokens.shared.invalidate(account)
                continue
            }
            throw SMTPError.unexpectedReply(command: String(localized: "the sign-in"), reply: reply.text)
        }
    }

    /// Whether an EHLO reply lists an extension ("250-STARTTLS").
    static func offers(_ keyword: String, in ehloReply: String) -> Bool {
        ehloReply.split(separator: "\n").contains { line in
            line.dropFirst(4).uppercased().split(separator: " ").first == Substring(keyword)
        }
    }

    /// Checks that the server is reachable and accepts the login, without sending anything.
    static func verify(using config: SMTPConfiguration) async throws {
        let connection = try await openSession(config)
        defer { connection.close() }
        _ = try? await connection.command("QUIT", expecting: [221])
    }

    static func send(_ message: Data, from sender: String, to recipients: [String],
                     using config: SMTPConfiguration) async throws {
        let connection = try await openSession(config)
        defer { connection.close() }

        try await connection.command("MAIL FROM:<\(sender)>", expecting: [250])
        for recipient in recipients {
            try await connection.command("RCPT TO:<\(recipient)>", expecting: [250, 251])
        }
        try await connection.command("DATA", expecting: [354])

        try await connection.write(dotStuffed(message))
        let accepted = try await connection.readReply()
        guard accepted.code == 250 else {
            throw SMTPError.unexpectedReply(command: String(localized: "the message"), reply: accepted.text)
        }

        _ = try? await connection.command("QUIT", expecting: [221])
    }

    /// Doubles any "." at the start of a line (so it can't end the message early),
    /// then adds the final "." line that marks the end of the message.
    static func dotStuffed(_ message: Data) -> Data {
        var output = Data()
        output.reserveCapacity(message.count + 64)
        var atLineStart = true
        for byte in message {
            if atLineStart && byte == UInt8(ascii: ".") {
                output.append(UInt8(ascii: "."))
            }
            output.append(byte)
            atLineStart = (byte == UInt8(ascii: "\n"))
        }
        if !output.suffix(2).elementsEqual([13, 10]) {
            output.append(contentsOf: [13, 10])
        }
        output.append(contentsOf: Array(".\r\n".utf8))
        return output
    }
}

/// A TCP connection that reads and writes CRLF-terminated lines, encrypted from the start or
/// after STARTTLS. (Built on a URLSession stream task, which, unlike Network.framework's
/// connections, can switch to TLS partway through.) Used by one task at a time. SMTP uses it,
/// and so does ManageSieve (Sieve.swift), which also reads literals by byte count.
nonisolated final class LineConnection: @unchecked Sendable {
    private let task: URLSessionStreamTask
    private let session: URLSession
    private var buffer = Data()
    /// How long a read or write may take before giving up.
    private let timeout: TimeInterval

    private init(task: URLSessionStreamTask, session: URLSession, timeout: TimeInterval) {
        self.task = task
        self.session = session
        self.timeout = timeout
    }

    /// TLS 1.2 or later (1.3 when the server has it), never older.
    static func open(host: String, port: UInt16, tls: Bool, timeout: TimeInterval = 60) async throws -> LineConnection {
        guard port > 0 else { throw SMTPError.connectionFailed(String(localized: "invalid port \(port)")) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        let session = URLSession(configuration: configuration)
        let task = session.streamTask(withHostName: host, port: Int(port))
        let connection = LineConnection(task: task, session: session, timeout: timeout)
        task.resume()
        if tls { task.startSecureConnection() }   // TLS before the first byte, as on port 465
        return connection
    }

    /// STARTTLS: switches the connection to TLS (after the server's "220 Ready to start TLS").
    func startTLS() async throws {
        buffer.removeAll()   // nothing sent before encryption may be trusted afterwards
        task.startSecureConnection()
    }

    func close() {
        task.cancel()
        session.finishTasksAndInvalidate()
    }

    func write(_ data: Data) async throws {
        do {
            try await once { done in
                task.write(data, timeout: timeout) { error in done(error.map { .failure($0) } ?? .success(())) }
            }
        } catch {
            throw SMTPError.connectionFailed(error.localizedDescription)
        }
    }

    /// Sends one command and checks the reply code. `shownAs` replaces the command text in
    /// error messages, so passwords never appear in them.
    @discardableResult
    func command(_ text: String, expecting codes: Set<Int>, shownAs: String? = nil) async throws -> String {
        try await write(Data((text + "\r\n").utf8))
        let reply = try await readReply()
        guard codes.contains(reply.code) else {
            throw SMTPError.unexpectedReply(command: shownAs ?? text, reply: reply.text)
        }
        return reply.text
    }

    /// Reads a full reply. Multi-line replies look like "250-first", "250-second", "250 last".
    func readReply() async throws -> (code: Int, text: String) {
        var lines: [String] = []
        while true {
            let line = try await readLine()
            lines.append(line)
            let isContinued = line.count > 3 && line[line.index(line.startIndex, offsetBy: 3)] == "-"
            if !isContinued {
                return (Int(line.prefix(3)) ?? 0, lines.joined(separator: "\n"))
            }
        }
    }

    /// One line, without its CRLF.
    func readLine() async throws -> String {
        while true {
            if let end = buffer.firstRange(of: Data([13, 10])) {
                let line = buffer[buffer.startIndex..<end.lowerBound]
                buffer.removeSubrange(buffer.startIndex..<end.upperBound)
                return String(decoding: line, as: UTF8.self)
            }
            buffer.append(try await receiveChunk())
        }
    }

    /// Exactly `count` bytes (a literal's contents).
    func readBytes(_ count: Int) async throws -> Data {
        while buffer.count < count {
            buffer.append(try await receiveChunk())
        }
        let bytes = buffer.prefix(count)
        buffer.removeFirst(count)
        return Data(bytes)
    }

    private func receiveChunk() async throws -> Data {
        let result: (Data?, Bool)
        do {
            result = try await once { done in
                task.readData(ofMinLength: 1, maxLength: 65_536, timeout: timeout) { data, atEnd, error in
                    done(error.map { .failure($0) } ?? .success((data, atEnd)))
                }
            }
        } catch {
            throw SMTPError.connectionFailed(error.localizedDescription)
        }
        let (data, atEnd) = result
        if let data, !data.isEmpty { return data }
        if atEnd { throw SMTPError.connectionFailed(String(localized: "the server closed the connection")) }
        return Data()
    }

    /// A stream task's completion handler, awaited. Not Foundation's own async versions: when a
    /// TLS handshake fails, the read gets its error, then cancelling the task (`close`) calls
    /// the same handler again, and resuming a continuation twice is a crash. The second call
    /// is ignored here.
    private func once<T: Sendable>(_ start: (@escaping @Sendable (Result<T, any Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            start { result in
                let first = resumed.withLock { wasResumed in
                    defer { wasResumed = true }
                    return !wasResumed
                }
                if first { continuation.resume(with: result) }
            }
        }
    }
}
