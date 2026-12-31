import Foundation
import os

extension Notification.Name {
    /// An account's settings were saved. `userInfo["account"]` holds its id (`UUID`).
    static let accountDidChange = Notification.Name("accountDidChange")
    /// Accounts were added, removed, or edited in Settings.
    static let accountListDidChange = Notification.Name("accountListDidChange")
}

/// Everything about one account except the password, as edited in Settings.
/// Saved in the app's preferences; the password lives in the Keychain.
nonisolated struct AccountSettings: Identifiable, Equatable, Sendable, Codable {
    /// Ties the account to its cache and its special folders. Never changes.
    var id: UUID

    var displayName: String
    var address: String

    var imapHost: String
    var imapPort: Int
    var imapUseTLS: Bool
    var username: String

    var smtpHost: String
    var smtpPort: Int
    /// Implicit TLS, as on port 465.
    var smtpUseTLS: Bool
    /// STARTTLS: plain at first, then encrypted before logging in, as on port 587 (Outlook,
    /// iCloud). Only used when `smtpUseTLS` is off. Optional so settings saved before it
    /// existed still load (nil is off).
    var smtpStartTLS: Bool?

    /// Gmail files a copy of everything sent through its SMTP server by itself, so the app
    /// shouldn't add a second one.
    var serverSavesSentMail: Bool

    /// Signed in with Google or Microsoft (OAuth) rather than a password. Nil for a password
    /// (and for settings saved before sign-in existed).
    var oauthProvider: OAuthProvider?

    /// The account's color in All Inboxes. Nil: one picked by its place in the list.
    var color: AccountColor? = nil

    /// Encrypted mail goes with its real subject inside the encryption and "..." outside
    /// (protected headers). Nil (settings saved before it existed) is on.
    var hidesEncryptedSubject: Bool? = nil
    var protectsSubject: Bool { hidesEncryptedSubject ?? true }

    // MARK: Presets (each keeps the id it's given, so Settings can refill an existing account)

    static func testServer(id: UUID = UUID()) -> AccountSettings {
        AccountSettings(
            id: id, displayName: "Test User", address: "test@localhost",
            imapHost: "localhost", imapPort: 3143, imapUseTLS: false, username: "test@localhost",
            smtpHost: "localhost", smtpPort: 3025, smtpUseTLS: false, smtpStartTLS: false,
            serverSavesSentMail: false, oauthProvider: nil
        )
    }

    /// Proton Mail through Proton Mail Bridge, which runs on this Mac and hands out its own
    /// username and password. Its connections never leave the Mac, so they're unencrypted:
    /// Bridge only offers STARTTLS for IMAP (which the IMAP library can't do), with a
    /// certificate macOS doesn't trust. Proton files sent mail in Sent itself.
    static func protonBridge(id: UUID = UUID(), name: String, address: String) -> AccountSettings {
        AccountSettings(
            id: id, displayName: name, address: address,
            imapHost: "127.0.0.1", imapPort: 1143, imapUseTLS: false, username: address,
            smtpHost: "127.0.0.1", smtpPort: 1025, smtpUseTLS: false, smtpStartTLS: false,
            serverSavesSentMail: true, oauthProvider: nil
        )
    }

    /// `signIn`: Google sign-in rather than an app password.
    static func gmail(id: UUID = UUID(), name: String, address: String, signIn: Bool = false) -> AccountSettings {
        AccountSettings(
            id: id, displayName: name, address: address,
            imapHost: "imap.gmail.com", imapPort: 993, imapUseTLS: true, username: address,
            smtpHost: "smtp.gmail.com", smtpPort: 465, smtpUseTLS: true, smtpStartTLS: false,
            serverSavesSentMail: true,
            oauthProvider: signIn ? .google : nil
        )
    }

    /// Outlook.com (and Hotmail, Live) or Microsoft 365, which only take Microsoft sign-in.
    /// Personal addresses send through smtp-mail.outlook.com, work ones through
    /// smtp.office365.com; both on 587 with STARTTLS. `username` is the Microsoft account's
    /// sign-in name, which the servers check the sign-in against: it can differ from the
    /// address mail is sent from (a Gmail address signing in for an outlook.com alias).
    static func microsoft(id: UUID = UUID(), name: String, address: String, username: String? = nil) -> AccountSettings {
        let domain = address.split(separator: "@").last.map { $0.lowercased() } ?? ""
        let personal = ["outlook.com", "hotmail.com", "live.com", "msn.com"].contains(domain)
            || domain.hasPrefix("outlook.") || domain.hasPrefix("hotmail.") || domain.hasPrefix("live.")
        return AccountSettings(
            id: id, displayName: name, address: address,
            imapHost: "outlook.office365.com", imapPort: 993, imapUseTLS: true, username: username ?? address,
            smtpHost: personal ? "smtp-mail.outlook.com" : "smtp.office365.com", smtpPort: 587,
            smtpUseTLS: false, smtpStartTLS: true,
            // Exchange files mail sent through its SMTP server in Sent Items itself.
            serverSavesSentMail: true,
            oauthProvider: .microsoft
        )
    }

    /// A new account with the usual secure ports and nothing else filled in.
    static func blank(id: UUID = UUID()) -> AccountSettings {
        AccountSettings(
            id: id, displayName: "", address: "",
            imapHost: "", imapPort: 993, imapUseTLS: true, username: "",
            smtpHost: "", smtpPort: 465, smtpUseTLS: true, smtpStartTLS: false,
            serverSavesSentMail: false, oauthProvider: nil
        )
    }

    // MARK: Derived

    var isTestServer: Bool { imapHost == "localhost" }

    /// The name the password is filed under in the Keychain.
    var keychainKey: String { "\(username)@\(imapHost)" }

    /// How the account is named in menus, lists, and the window title.
    var label: String {
        if !address.isEmpty { return address }
        if !displayName.isEmpty { return displayName }
        return String(localized: "New Account")
    }

    /// "Name <address>", as in a From: line.
    var fromLine: String {
        displayName.isEmpty ? address : "\(displayName) <\(address)>"
    }

    var imapPortNumber: UInt16 { UInt16(clamping: imapPort) }

    var password: String {
        // The test server accepts any password.
        Keychain.password(for: keychainKey) ?? (isTestServer ? "test" : "")
    }

    /// Whether it signs in with Google or Microsoft rather than a password.
    var usesOAuth: Bool { oauthProvider != nil }

    var smtpSecurity: SMTPSecurity {
        if smtpUseTLS { return .tls }
        return smtpStartTLS == true ? .startTLS : .none
    }

    var smtp: SMTPConfiguration {
        // GreenMail's test SMTP server needs no login; real servers do.
        let needsLogin = !isTestServer
        let login: SMTPLogin?
        if !needsLogin {
            login = nil
        } else if usesOAuth {
            login = .oauth(user: username, account: self)
        } else {
            login = .password(user: username, password: password)
        }
        return SMTPConfiguration(
            host: smtpHost,
            port: UInt16(clamping: smtpPort),
            security: smtpSecurity,
            login: login
        )
    }

    // MARK: Special folders

    // Servers that support SPECIAL-USE say which mailbox is which (Gmail's are
    // "[Gmail]/Sent Mail", "[Gmail]/Trash", and "[Gmail]/All Mail", named in your language).
    // The app looks them up and remembers them per account; until then, or on servers that
    // don't say, it uses plain names and creates those mailboxes when first needed.

    /// The folder for `role`: the one chosen in Settings ▸ Accounts if any, else the one found
    /// on the server.
    func specialFolder(_ role: FolderRole) -> Folder? { SpecialFolders.load(for: id)[role] }

    var sentFolder: Folder { specialFolder(.sent) ?? .named("Sent") }
    var draftsFolder: Folder { specialFolder(.drafts) ?? .named("Drafts") }
    var trashFolder: Folder { specialFolder(.trash) ?? .named("Trash") }
    var archiveFolder: Folder { specialFolder(.archive) ?? .named("Archive") }
    /// Gmail's is "[Gmail]/Spam".
    var junkFolder: Folder { specialFolder(.junk) ?? .named("Junk") }

    /// Gmail's All Mail (marked \All), which every message stays in whatever its labels, even
    /// when Settings sends archived mail to some other label. Nil elsewhere, or not found yet.
    var gmailAllMail: Folder? {
        guard isGmail else { return nil }
        return SpecialFolders.discovered(for: id)[.archive]
    }

    /// A folder's name as shown in the folder list and the location bar. The archive is always
    /// "Archive" (Gmail's is "[Gmail]/All Mail"), so a different folder that happens to be
    /// called Archive, such as a Gmail label another mail app made, says what it is.
    func title(for folder: Folder) -> String {
        if let archive = specialFolder(.archive) {
            if folder.id == archive.id { return String(localized: "Archive") }
            if folder.displayName.caseInsensitiveCompare("Archive") == .orderedSame {
                return isGmail ? String(localized: "Archive (label)") : String(localized: "Archive (folder)")
            }
        }
        return folder.displayName
    }
}

/// Special mailboxes the app needs to know about.
nonisolated enum FolderRole: String, Codable, Sendable, CaseIterable {
    case sent
    case trash
    case archive
    case drafts
    case junk

    /// The roles Settings ▸ Accounts lets you point at a folder of your choosing.
    static let choosable: [FolderRole] = [.archive, .trash, .junk]

    /// Its name in Settings.
    var title: String {
        switch self {
        case .sent: return String(localized: "Sent")
        case .trash: return String(localized: "Trash")
        case .archive: return String(localized: "Archive")
        case .drafts: return String(localized: "Drafts")
        case .junk: return String(localized: "Spam")
        }
    }
}

/// Each account's special folders, saved in preferences under the account's id: the ones found
/// on the server, and separately the ones chosen in Settings, which win. Finding them again
/// never touches the choices.
nonisolated enum SpecialFolders {
    /// Where single-account versions of the app kept them.
    static let legacyKey = "specialFolders"

    private static func key(for id: UUID) -> String { "specialFolders.\(id.uuidString)" }
    private static func choicesKey(for id: UUID) -> String { "folderChoices.\(id.uuidString)" }

    /// The folders in use: chosen ones over found ones. Kept in memory once read, since it's
    /// asked often (for every row of the list, say); saving or clearing starts it over.
    static func load(for id: UUID) -> [FolderRole: Folder] {
        if let known = cache.withLock({ $0[id] }) { return known }
        let folders = discovered(for: id).merging(choices(for: id)) { _, chosen in chosen }
        cache.withLock { $0[id] = folders }
        return folders
    }

    private static let cache = OSAllocatedUnfairLock<[UUID: [FolderRole: Folder]]>(initialState: [:])

    private static func forget(_ id: UUID) {
        cache.withLock { $0[id] = nil }
    }

    /// The folders found on the server.
    static func discovered(for id: UUID) -> [FolderRole: Folder] {
        read(key(for: id))
    }

    /// The folders chosen in Settings ▸ Accounts.
    static func choices(for id: UUID) -> [FolderRole: Folder] {
        read(choicesKey(for: id))
    }

    /// Remembers the folders found on the server.
    static func save(_ folders: [FolderRole: Folder], for id: UUID) {
        write(folders, to: key(for: id))
        forget(id)
    }

    /// Remembers the folders chosen in Settings (none: use the ones found).
    static func saveChoices(_ folders: [FolderRole: Folder], for id: UUID) {
        if folders.isEmpty {
            UserDefaults.standard.removeObject(forKey: choicesKey(for: id))
        } else {
            write(folders, to: choicesKey(for: id))
        }
        forget(id)
    }

    static func clear(for id: UUID) {
        UserDefaults.standard.removeObject(forKey: key(for: id))
        UserDefaults.standard.removeObject(forKey: choicesKey(for: id))
        forget(id)
    }

    private static func read(_ key: String) -> [FolderRole: Folder] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let byName = try? JSONDecoder().decode([String: Folder].self, from: data)
        else { return [:] }
        var result: [FolderRole: Folder] = [:]
        for (name, folder) in byName {
            // Names this version doesn't know (from a newer one) are skipped.
            if let role = FolderRole(rawValue: name) { result[role] = folder }
        }
        return result
    }

    private static func write(_ folders: [FolderRole: Folder], to key: String) {
        let byName = Dictionary(uniqueKeysWithValues: folders.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(byName) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // MARK: Known providers

    /// Whether `folder` is called `name`, ignoring case, at the top level or just inside INBOX
    /// (as on servers that keep every folder there, like "INBOX.Trash").
    static func matches(_ folder: Folder, name: String) -> Bool {
        var shown = folder.displayName
        if shown.lowercased().hasPrefix("inbox/") { shown = String(shown.dropFirst("inbox/".count)) }
        return shown.caseInsensitiveCompare(name) == .orderedSame
    }

    /// What well-known providers call their special folders, for when the server doesn't mark
    /// them (SPECIAL-USE). The first name the account has wins. Gmail always marks its own, in
    /// your language; these are its English names, as a last resort.
    static func knownNames(host: String) -> [FolderRole: [String]] {
        let host = host.lowercased()
        if host.hasSuffix("gmail.com") || host.hasSuffix("googlemail.com") {
            return [.archive: ["[Gmail]/All Mail", "[Google Mail]/All Mail"],
                    .trash: ["[Gmail]/Trash", "[Google Mail]/Trash", "[Gmail]/Bin", "[Google Mail]/Bin"],
                    .junk: ["[Gmail]/Spam", "[Google Mail]/Spam"],
                    .sent: ["[Gmail]/Sent Mail", "[Google Mail]/Sent Mail"],
                    .drafts: ["[Gmail]/Drafts", "[Google Mail]/Drafts"]]
        }
        if host.hasSuffix("mail.me.com") {   // iCloud
            return [.archive: ["Archive"], .trash: ["Deleted Messages"], .junk: ["Junk"],
                    .sent: ["Sent Messages"], .drafts: ["Drafts"]]
        }
        if host.hasSuffix("office365.com") || host.hasSuffix("outlook.com") {   // Outlook, Microsoft 365
            return [.archive: ["Archive"], .trash: ["Deleted Items"], .junk: ["Junk Email"],
                    .sent: ["Sent Items"], .drafts: ["Drafts"]]
        }
        if host.hasSuffix("yahoo.com") || host.hasSuffix("aol.com") {
            return [.archive: ["Archive"], .trash: ["Trash"], .junk: ["Bulk", "Bulk Mail", "Spam"],
                    .sent: ["Sent"], .drafts: ["Draft", "Drafts"]]
        }
        if host.hasSuffix("fastmail.com") {
            return [.archive: ["Archive"], .trash: ["Trash"], .junk: ["Spam"],
                    .sent: ["Sent"], .drafts: ["Drafts"]]
        }
        // Anyone else: the usual names. (Junk goes by name everywhere, since older servers
        // often have one without marking it.)
        return [.archive: ["Archive", "Archives"],
                .trash: ["Trash", "Deleted Messages", "Deleted Items", "Deleted"],
                .junk: ["Junk", "Spam", "Junk E-mail", "Junk Email", "Bulk Mail"],
                .sent: ["Sent", "Sent Messages", "Sent Items", "Sent Mail"],
                .drafts: ["Drafts"]]
    }

    /// Copies the single-account version's special folders to an account. (The old entry is
    /// left alone, so an older build still finds it.)
    static func adoptLegacy(for id: UUID) {
        if let data = UserDefaults.standard.data(forKey: legacyKey) {
            UserDefaults.standard.set(data, forKey: key(for: id))
        }
        forget(id)
    }
}

/// The saved accounts, in the order shown in Settings, and which one is on screen.
/// There is always at least one account.
nonisolated enum Accounts {
    private static let listKey = "accounts"
    private static let currentKey = "currentAccountID"
    /// Where single-account versions of the app saved the account.
    private static let legacyKey = "account"

    private static var defaults: UserDefaults { .standard }

    /// Brings over settings from the single-account version, once per launch, before anything
    /// reads the list. (A static `let` is set up exactly once, even across threads.)
    private static let ready: Bool = {
        migrateIfNeeded()
        return true
    }()

    static var all: [AccountSettings] {
        _ = ready
        if let data = defaults.data(forKey: listKey),
           let list = try? JSONDecoder().decode([AccountSettings].self, from: data),
           !list.isEmpty {
            return list
        }
        // Only if the saved list is damaged: start over with the test server.
        let fallback = AccountSettings.testServer()
        write([fallback])
        return [fallback]
    }

    static func account(_ id: UUID) -> AccountSettings? {
        all.first { $0.id == id }
    }

    /// The account on screen (and the only one connected).
    static var current: AccountSettings {
        let list = all
        if let saved = defaults.string(forKey: currentKey).flatMap(UUID.init(uuidString:)),
           let account = list.first(where: { $0.id == saved }) {
            return account
        }
        return list[0]
    }

    static var currentID: UUID { current.id }

    static func setCurrent(_ id: UUID) {
        defaults.set(id.uuidString, forKey: currentKey)
    }

    /// Adds the account, or replaces the saved one with the same id.
    static func save(_ account: AccountSettings) {
        var list = all
        if let index = list.firstIndex(where: { $0.id == account.id }) {
            list[index] = account
        } else {
            list.append(account)
        }
        write(list)
    }

    /// Removes an account along with its cache, its special folders, and its password (unless
    /// another account logs in with the same one). The last account can't be removed.
    /// If it was the current account, the first remaining one becomes current.
    static func remove(_ id: UUID) {
        var list = all
        guard list.count > 1, let index = list.firstIndex(where: { $0.id == id }) else { return }
        let wasCurrent = currentID == id
        let removed = list.remove(at: index)
        write(list)
        if wasCurrent { setCurrent(list[0].id) }

        if !list.contains(where: { $0.keychainKey == removed.keychainKey }) {
            // Revoked at the provider and dropped from memory too, after it's already gone from
            // the Keychain here (in case the app quits before the revoke finishes).
            let refresh = Keychain.password(for: OAuthTokens.keychainKey(for: removed))
            Keychain.deletePassword(for: removed.keychainKey)
            Keychain.deletePassword(for: OAuthTokens.keychainKey(for: removed))
            Task { await OAuthTokens.shared.signOut(removed, refreshToken: refresh) }
        }
        SpecialFolders.clear(for: id)
        MailStore.deleteDatabase(for: id)
        MailSpotlight.forget(account: id)
    }

    private static func write(_ list: [AccountSettings]) {
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: listKey)
        }
    }

    // MARK: - Moving over from one account

    /// The first time this version runs, turns the single saved account (if any) into the first
    /// entry of the list, with its special folders and cache. A fresh install gets the test
    /// server, as before.
    private static func migrateIfNeeded() {
        guard defaults.data(forKey: listKey) == nil else { return }
        let account: AccountSettings
        if let data = defaults.data(forKey: legacyKey), let old = decodeLegacy(data) {
            account = old
            SpecialFolders.adoptLegacy(for: account.id)
            MailStore.adoptLegacyDatabase(for: account.id)
        } else {
            account = .testServer()
        }
        write([account])
        setCurrent(account.id)
    }

    /// The single-account version saved settings without an id: add one.
    private static func decodeLegacy(_ data: Data) -> AccountSettings? {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        object["id"] = UUID().uuidString
        guard let withID = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(AccountSettings.self, from: withID)
    }
}

/// The current account, as most of the app sees it.
nonisolated enum Account {
    static var settings: AccountSettings { Accounts.current }
    static var id: UUID { settings.id }

    static var displayName: String { settings.displayName }
    static var address: String { settings.address }

    static var imapHost: String { settings.imapHost }
    static var imapPort: UInt16 { settings.imapPortNumber }
    static var imapUseTLS: Bool { settings.imapUseTLS }
    static var username: String { settings.username }
    static var password: String { settings.password }
    static var smtp: SMTPConfiguration { settings.smtp }

    static func specialFolder(_ role: FolderRole) -> Folder? { settings.specialFolder(role) }
    static var sentFolder: Folder { settings.sentFolder }
    static var draftsFolder: Folder { settings.draftsFolder }
    static var trashFolder: Folder { settings.trashFolder }
    static var archiveFolder: Folder { settings.archiveFolder }
}

/// The colors an account can have in All Inboxes (a dot on each of its messages).
nonisolated enum AccountColor: String, Codable, Sendable, CaseIterable {
    case blue, purple, pink, red, orange, yellow, green, teal, graphite

    var name: String { rawValue.capitalized }

    /// The color an account gets until one is chosen: the next in the list, by its place.
    static func automatic(forIndex index: Int) -> AccountColor {
        allCases[index % allCases.count]
    }
}

extension AccountSettings {
    /// Its chosen color, or the automatic one for its place among the accounts.
    func displayColor(in accounts: [AccountSettings]) -> AccountColor {
        if let color { return color }
        return AccountColor.automatic(forIndex: accounts.firstIndex { $0.id == id } ?? 0)
    }

    /// Short enough for a column: the part of the address before "@", or the name.
    var shortLabel: String {
        if let local = address.split(separator: "@").first, !local.isEmpty { return String(local) }
        return label
    }
}
