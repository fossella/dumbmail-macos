// Stand-ins for the app types ProviderVacation.swift uses (tests/provider_vacation/run.sh).
import Foundation
nonisolated enum OAuthProvider: Sendable { case google, microsoft
  static let graphMailboxSettingsScope = "graph" }
nonisolated struct AccountSettings: Sendable { var id = UUID(); var oauthProvider: OAuthProvider? }
nonisolated enum OAuthError: Error { case tokenRequestFailed(String) }
actor OAuthTokens { static let shared = OAuthTokens()
  func accessToken(for a: AccountSettings, scope: String?) async throws -> String { "" }
  func invalidate(_ a: AccountSettings) {} }
nonisolated enum HTMLText { static func plainText(fromHTML h: String) -> String { h } }
nonisolated enum Vacation {
  struct Settings: Codable, Equatable, Sendable {
    var isOn = false; var start = Date(); var end: Date?; var subject = ""; var message = ""; var days = 4; var turnedOnAt: Date? } }
import os
nonisolated enum AuthLog { static let log = Logger(subsystem: "test", category: "auth") }
