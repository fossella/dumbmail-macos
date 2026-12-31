import SwiftUI
import Security

/// Settings ▸ Privacy ▸ "Encrypt mail saved on this Mac": every account's cache
/// (SQL.swift) encrypted with SQLCipher, under one random 256-bit key kept in the Keychain. The
/// files can then only be read by this app, as you, on this Mac: not by another app reading the
/// disk. FileVault already protects a lost or stolen Mac; this is on top of it. It covers what's
/// written from then on: a copy made before (a disk snapshot) stays readable, and Back Up
/// Everything writes mail readable unless the backup has a passphrase.
///
/// Spotlight, the widgets, and notifications keep their own copies of some of it (subjects,
/// senders, and Spotlight's text if that's on), outside the cache.
///
/// Messages waiting to go out (Send Later, and sends that failed) are kept as files beside the
/// caches, whole, attachments and all. With this on they're sealed too (SealedFiles.swift).
nonisolated enum CacheEncryption {
    static let settingKey = "encryptCache"
    /// The Keychain entry holding the key (hex).
    static let keychainName = "Dumbmail cache key"

    static var isOn: Bool { UserDefaults.standard.bool(forKey: settingKey) }

    /// The key, as 64 hex digits; made (and saved) the first time if `creating`.
    static func key(creating: Bool) -> String? {
        if let saved = Keychain.password(for: keychainName), saved.count == 64 { return saved }
        guard creating else { return nil }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let key = bytes.map { String(format: "%02x", $0) }.joined()
        guard Keychain.setPassword(key, for: keychainName) else { return nil }
        return key
    }

    /// Turns encryption on or off for every account's cache. On: the key is made first and the
    /// setting saved before converting, so a cache left half-done is finished when next opened.
    /// Off: the key is kept until every cache is plain again. Returns the accounts that failed.
    static func set(_ on: Bool, progress: @escaping @Sendable (Int, Int) -> Void) async -> [String] {
        if on && key(creating: true) == nil { return [String(localized: "the Keychain wouldn\u{2019}t keep the key")] }
        UserDefaults.standard.set(on, forKey: settingKey)
        let accounts = Accounts.all
        var failed: [String] = []
        for (index, account) in accounts.enumerated() {
            progress(index, accounts.count)
            let store = MailStore.forAccount(account.id)
            if store.isEncrypted != on && !store.setEncrypted(on) { failed.append(account.label) }
        }
        if !matchFiles() { failed.append(String(localized: "messages waiting to go out")) }
        progress(accounts.count, accounts.count)
        if !on && failed.isEmpty { Keychain.deletePassword(for: keychainName) }
        return failed
    }
}

/// Settings ▸ Privacy: what's kept on this Mac, and how; and PGP keys (PGPSettings.swift).
struct PrivacySettingsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RetroHeading(Text("Mail on this Mac"))
            CacheEncryptionSection(fieldWidth: 560)
            PGPSettingsSection()
        }
        .padding(28)
        .frame(width: 620, alignment: .topLeading)
    }
}

/// The encryption switch, in Settings ▸ Privacy.
struct CacheEncryptionSection: View {
    @State private var isOn = CacheEncryption.isOn
    @State private var working: String?
    @State private var problem: String?
    let fieldWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    RetroToggle("Encrypt mail saved on this Mac", isOn: Binding(get: { isOn }, set: { change(to: $0) }))
                        .disabled(working != nil)
                    if let working {
                        ProgressView().controlSize(.small)
                        Text(working).foregroundStyle(.secondary)
                    }
                }
                Text("Only dumbmail, signed in as you, can read the mail it keeps here, messages waiting to send included; not other apps reading the disk. The key is in your Keychain. FileVault already protects a lost Mac; this adds to it. It covers what\u{2019}s saved from now on: a copy made before you turned it on (a snapshot of the disk, say) stays readable. Spotlight and the widgets keep their own copies of subjects and senders (turn them off for those too), and File \u{25B8} Back Up Everything saves your mail readable unless you encrypt the backup with a passphrase. Turning this on or off rewrites the saved mail, which takes a moment for a big mailbox.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: fieldWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(Brand.danger)
                        .frame(width: fieldWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
        }
    }

    private func change(to on: Bool) {
        guard on != isOn, working == nil else { return }
        if on { return apply(true) }
        Task {
            guard await OwnerCheck.confirm("turn off cache encryption", reason: String(localized: "turn off encryption of the mail saved on this Mac")) else { return }
            apply(false)
        }
    }

    private func apply(_ on: Bool) {
        guard on != isOn, working == nil else { return }
        isOn = on
        problem = nil
        working = on ? "Encrypting\u{2026}" : "Decrypting\u{2026}"
        Task.detached(priority: .userInitiated) {
            let failed = await CacheEncryption.set(on) { done, total in
                Task { @MainActor in
                    if total > 1 && done < total { working = on ? String(localized: "Encrypting \(done + 1) of \(total)\u{2026}") : String(localized: "Decrypting \(done + 1) of \(total)\u{2026}") }
                }
            }
            await MainActor.run {
                working = nil
                if !failed.isEmpty {
                    let which = failed.formatted(.list(type: .and))
                    problem = on ? String(localized: "Couldn\u{2019}t encrypt \(which). It\u{2019}s tried again when dumbmail next opens.")
                        : String(localized: "Couldn\u{2019}t decrypt \(which). It\u{2019}s tried again when dumbmail next opens.")
                }
            }
        }
    }
}
