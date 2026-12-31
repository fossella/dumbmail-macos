import Foundation
import IMAPCommands
import NIOIMAP

// Just enough of the app for MailSession.swift: one account, on the fake server.

nonisolated struct AccountSettings: Sendable {
    var id = UUID()
    var imapHost = "127.0.0.1"
    var imapPortNumber: UInt16 = 0
    var username = "test"
}

nonisolated enum Accounts {
    nonisolated(unsafe) static var only = AccountSettings()
    static var all: [AccountSettings] { [only] }
    static var currentID: UUID { only.id }
    static func account(_ id: UUID) -> AccountSettings? { id == only.id ? only : nil }
}

nonisolated struct Folder: Hashable, Sendable {
    let id: [UInt8]
    let displayName: String
    static let inbox = Folder(id: Array("INBOX".utf8), displayName: "INBOX")
    var isLocal: Bool { false }
    var mailboxName: MailboxName { MailboxName(id) }
}

nonisolated enum MailClient {
    static func configuration(for account: AccountSettings) -> IMAPConnection.Configuration {
        IMAPConnection.Configuration(hostname: account.imapHost, port: account.imapPortNumber, useTLS: false, logging: .noLogging)
    }

    /// A NOOP stands in for LOGIN: the fake server answers it, or not.
    static func login(_ connection: IMAPConnection, as account: AccountSettings) async throws {
        try await connection.send(.noop) { _, responses in
            try await responses.waitForCompletion().checkOK()
        }
    }
}

/// What Window ▸ Connections would have been told, in order.
nonisolated enum Connections {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var heard: [Doing] = []

    enum Doing: Sendable, Equatable {
        case connecting(host: String)
        case loggingIn(host: String)
        case watching(folder: String)
        case polling(folder: String)
        case working(String)
        case offline(reason: String, retry: Date)
    }

    static func now(_ account: UUID, _ doing: Doing) {
        lock.lock(); heard.append(doing); lock.unlock()
    }
    static func waiting(_ account: UUID, _ labels: [String]) {}
    static func forget(_ account: UUID) {}

    static var states: [Doing] {
        lock.lock(); defer { lock.unlock() }
        return heard
    }
}

nonisolated struct OAuthError: Error { var description: String { "oauth" } }
nonisolated struct SMTPError: Error { var description: String { "smtp" } }
nonisolated struct IMAPLoginError: Error { var description: String { "imap login" } }
nonisolated struct OutboxError: Error { var description: String { "outbox" } }
nonisolated struct ProviderVacationError: Error { var description: String { "vacation" } }

nonisolated enum SMTPConfiguration {
    static func isOnThisMac(_ host: String) -> Bool { host == "127.0.0.1" || host == "localhost" }
}
