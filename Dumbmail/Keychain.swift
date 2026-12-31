import Foundation
import Security
import os

/// Stores account passwords in the macOS Keychain rather than in a file or settings.
///
/// Uses the modern "data protection" keychain, which identifies the app by its signing team
/// rather than by the exact build, so it doesn't ask for your Mac password after every rebuild.
/// (That needs a Team set under Signing & Capabilities; without one, it falls back to the older
/// file-based keychain.) Passwords are also kept in memory after the first read, so the
/// Keychain is consulted once per launch instead of once per connection.
///
/// Every read, write and removal is written to the system log (subsystem `app.dumbmail`,
/// category `keychain`): what kind of secret, which source file asked, and whether the Keychain
/// said yes. Never the secret. Each kind may only be used by the files listed in `permitted`;
/// any other caller is refused and logged as a fault. To watch:
/// `log stream --level info --predicate 'subsystem == "app.dumbmail" AND category == "keychain"'`
nonisolated enum Keychain {
    private static var service: String { Bundle.main.bundleIdentifier ?? "Mail" }
    private static let cache = PasswordCache()
    private static let log = Logger(subsystem: "app.dumbmail", category: "keychain")

    /// The kinds of secret kept here, told apart by their item names.
    enum Kind: String {
        case accountPassword = "account password"
        case refreshToken = "OAuth refresh token"
        case pgpKey = "PGP private key"
        case cacheKey = "cache key"
        case backupPassphrase = "backup passphrase"
        case trialStart = "trial start date"

        init(item: String) {
            if item.hasPrefix("oauth:") { self = .refreshToken }
            else if item.hasPrefix("Dumbmail PGP ") { self = .pgpKey }
            else if item == "Dumbmail cache key" { self = .cacheKey }
            else if item == "Dumbmail backup passphrase" { self = .backupPassphrase }
            else if item == "dumbmail.trialStarted" { self = .trialStart }
            else { self = .accountPassword }
        }
    }

    /// The only source files that may use each kind (least privilege).
    static let permitted: [Kind: Set<String>] = [
        // Connecting (Account), and the account editor showing and saving it (SettingsView).
        .accountPassword: ["Dumbmail/Account.swift", "Dumbmail/SettingsView.swift"],
        // Signing in and refreshing (OAuthProvider); revoking on removal (Account).
        .refreshToken: ["Dumbmail/OAuthProvider.swift", "Dumbmail/Account.swift"],
        .pgpKey: ["Dumbmail/PGP.swift"],
        .cacheKey: ["Dumbmail/CacheEncryption.swift"],
        .backupPassphrase: ["Dumbmail/AutoBackup.swift"],
        .trialStart: ["Dumbmail/Trial.swift"],
    ]

    /// Whether `caller` may use `item`; if not, says so in the log (and stops a debug build).
    private static func allows(_ caller: String, _ item: String, _ action: StaticString) -> Bool {
        let kind = Kind(item: item)
        if permitted[kind]?.contains(caller) == true { return true }
        log.fault("refused \(action, privacy: .public) of \(kind.rawValue, privacy: .public) by \(caller, privacy: .public)")
        assertionFailure("\(caller) may not \(action) the \(kind.rawValue)")
        return false
    }

    private static func query(for account: String, modern: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if modern {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        return query
    }

    static func password(for account: String, caller: String = #fileID) -> String? {
        guard allows(caller, account, "read") else { return nil }
        if let cached = cache.password(for: account) { return cached }
        let kind = Kind(item: account).rawValue

        // The modern keychain first; then the older one, where earlier builds saved it.
        for modern in [true, false] {
            var request = query(for: account, modern: modern)
            request[kSecReturnData as String] = true
            request[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(request as CFDictionary, &item)
            guard status == errSecSuccess,
                  let data = item as? Data,
                  let password = String(data: data, encoding: .utf8) else {
                if status != errSecItemNotFound {
                    log.error("read of \(kind, privacy: .public) \(account, privacy: .private) by \(caller, privacy: .public) failed: \(status)")
                }
                continue
            }

            log.notice("read \(kind, privacy: .public) \(account, privacy: .private) for \(caller, privacy: .public)")
            cache.set(password, for: account)
            if !modern {
                // Copy it into the modern keychain so future launches don't ask.
                _ = add(password, for: account, modern: true)
            }
            return password
        }
        return nil
    }

    /// Saves (or replaces) the password. Returns false if the Keychain refused.
    @discardableResult
    static func setPassword(_ password: String, for account: String, caller: String = #fileID) -> Bool {
        guard allows(caller, account, "write") else { return false }
        cache.set(password, for: account)
        // No signing team means no modern keychain (errSecMissingEntitlement): use the old one.
        let saved = add(password, for: account, modern: true) || add(password, for: account, modern: false)
        let kind = Kind(item: account).rawValue
        if saved {
            log.notice("wrote \(kind, privacy: .public) \(account, privacy: .private) for \(caller, privacy: .public)")
        } else {
            log.error("write of \(kind, privacy: .public) \(account, privacy: .private) by \(caller, privacy: .public) refused")
        }
        return saved
    }

    /// Forgets the password, from both keychains and from memory (when an account is removed).
    static func deletePassword(for account: String, caller: String = #fileID) {
        guard allows(caller, account, "delete") else { return }
        log.notice("deleted \(Kind(item: account).rawValue, privacy: .public) \(account, privacy: .private) for \(caller, privacy: .public)")
        cache.remove(account)
        for modern in [true, false] {
            SecItemDelete(query(for: account, modern: modern) as CFDictionary)
        }
    }

    private static func add(_ password: String, for account: String, modern: Bool) -> Bool {
        SecItemDelete(query(for: account, modern: modern) as CFDictionary)
        var item = query(for: account, modern: modern)
        item[kSecValueData as String] = Data(password.utf8)
        if modern {
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

/// Passwords already read this launch.
nonisolated final class PasswordCache: @unchecked Sendable {
    private let lock = NSLock()
    private var passwords: [String: String] = [:]

    func password(for account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return passwords[account]
    }

    func set(_ password: String, for account: String) {
        lock.lock()
        defer { lock.unlock() }
        passwords[account] = password
    }

    func remove(_ account: String) {
        lock.lock()
        defer { lock.unlock() }
        passwords[account] = nil
    }
}
