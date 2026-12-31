import Foundation
// The app's Keychain, in memory, for tests.
nonisolated enum Keychain {
    nonisolated(unsafe) static var store: [String: String] = [:]
    static func password(for account: String) -> String? { store[account] }
    @discardableResult static func setPassword(_ password: String, for account: String) -> Bool { store[account] = password; return true }
    static func deletePassword(for account: String) { store[account] = nil }
}
