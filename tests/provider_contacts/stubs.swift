// Stand-ins for the app types ProviderContacts.swift uses (tests/provider_contacts/run.sh).
import Foundation
nonisolated enum OAuthProvider: Sendable { case google, microsoft
  var name: String { self == .google ? "Google" : "Microsoft" }
  static let graphContactsScope = "graph" }
nonisolated struct AccountSettings: Sendable { var id = UUID(); var oauthProvider: OAuthProvider? }
nonisolated enum Accounts { static var all: [AccountSettings] { [] } }
nonisolated struct EmailAddress: Sendable, Hashable { var name: String; var address: String }
nonisolated enum OAuthError: Error { case tokenRequestFailed(String); case signInNeeded(OAuthProvider) }
actor OAuthTokens { static let shared = OAuthTokens()
  func accessToken(for a: AccountSettings, scope: String?) async throws -> String { "" }
  func invalidate(_ a: AccountSettings) {} }
nonisolated enum ProviderVacation { static func errorMessage(_ d: Data) -> String { "" } }
nonisolated func friendlyDescription(of error: any Error) -> String { "\(error)" }
nonisolated final class MailStore: @unchecked Sendable {
  static func forAccount(_ id: UUID) -> MailStore { MailStore() }
  func replaceProviderContacts(_ c: [ProviderContact], syncedAt: Date) {}
  func forgetProviderContacts() {}
  func providerContactsStatus() -> (count: Int, syncedAt: Date?) { (0, nil) } }
