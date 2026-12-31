import Foundation

// What SMTPConfiguration.swift needs from the app, for its LineConnection (SMTP and ManageSieve).
nonisolated struct AccountSettings: Sendable {}
actor OAuthTokens {
    static let shared = OAuthTokens()
    func accessToken(for account: AccountSettings) async throws -> String { "" }
    func invalidate(_ account: AccountSettings) {}
}
func xoauth2(user: String, accessToken: String) -> Data { Data() }
