import SwiftUI
import AppKit
import UserNotifications

/// Settings ▸ Backups: Back Up Everything on its own, daily or weekly, into a folder chosen
/// once, keeping the last few. It runs while dumbmail is open (checked with the window's
/// half-minute tick), as soon as the last good backup is older than the interval; one that
/// fails is tried again an hour later, and says so in Settings and in a notification.
///
/// - The folder is kept as a security-scoped bookmark, so the sandbox lets dumbmail back into it.
/// - Encrypted backups use a passphrase kept in the Keychain ("Dumbmail backup passphrase"),
///   since there's no one to type it. Private keys go in only then.
/// - Only backups made here automatically are ever removed (by the names kept in `made`), so a
///   folder that also holds other files, or backups made by hand, is safe.
/// - Mail goes in a month at a time, and a month that hasn't changed is linked from the last
///   automatic backup rather than written (or downloaded) again (BackupRunner's `MonthPlan`).
///   Encrypted, each month is sealed on its own beside an archive of the rest.
nonisolated struct AutoBackupSettings: Codable, Equatable, Sendable {
    enum Interval: String, Codable, CaseIterable, Sendable {
        case off, daily, weekly

        var seconds: TimeInterval? {
            switch self {
            case .off: return nil
            case .daily: return 24 * 60 * 60
            case .weekly: return 7 * 24 * 60 * 60
            }
        }
    }

    var interval = Interval.off
    /// The folder, as a security-scoped bookmark, and its path for showing.
    var bookmark: Data?
    var folderPath = ""
    var mail = Backup.MailChoice.here
    var encrypts = true
    var includesPrivateKeys = false
    /// How many automatic backups to keep there.
    var keep = 5
    /// The automatic backups written there, oldest first (file or folder names).
    var made: [String] = []
    var lastSuccess: Date?
    var lastAttempt: Date?
    /// Why the last try failed; nil once one works.
    var lastProblem: String?

    static let key = "autoBackup"
    static let keepChoices = [1, 2, 3, 5, 7, 10, 14, 30]

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        interval = try container.decodeIfPresent(Interval.self, forKey: .interval) ?? .off
        bookmark = try container.decodeIfPresent(Data.self, forKey: .bookmark)
        folderPath = try container.decodeIfPresent(String.self, forKey: .folderPath) ?? ""
        mail = try container.decodeIfPresent(Backup.MailChoice.self, forKey: .mail) ?? .here
        encrypts = try container.decodeIfPresent(Bool.self, forKey: .encrypts) ?? true
        includesPrivateKeys = try container.decodeIfPresent(Bool.self, forKey: .includesPrivateKeys) ?? false
        keep = try container.decodeIfPresent(Int.self, forKey: .keep) ?? 5
        made = try container.decodeIfPresent([String].self, forKey: .made) ?? []
        lastSuccess = try container.decodeIfPresent(Date.self, forKey: .lastSuccess)
        lastAttempt = try container.decodeIfPresent(Date.self, forKey: .lastAttempt)
        lastProblem = try container.decodeIfPresent(String.self, forKey: .lastProblem)
    }

    static var current: AutoBackupSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let settings = try? JSONDecoder().decode(AutoBackupSettings.self, from: data) else { return AutoBackupSettings() }
        return settings
    }

    static func write(_ settings: AutoBackupSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: key)
        }
        Task { @MainActor in NotificationCenter.default.post(name: .autoBackupDidChange, object: nil) }
    }

    static func update(_ change: (inout AutoBackupSettings) -> Void) {
        var settings = current
        change(&settings)
        write(settings)
    }

    // MARK: The passphrase

    private static let passphraseName = "Dumbmail backup passphrase"

    static var passphrase: String? { Keychain.password(for: passphraseName) }

    /// A new passphrase means writing every month again: one backup's months all open with one.
    @MainActor @discardableResult
    static func setPassphrase(_ passphrase: String) -> Bool {
        BackupRunner.forgetMonths()
        return Keychain.setPassword(passphrase, for: passphraseName)
    }

    @MainActor
    static func forgetPassphrase() {
        BackupRunner.forgetMonths()
        Keychain.deletePassword(for: passphraseName)
    }

    // MARK: When

    /// What's missing before automatic backups can run, or nil if nothing is.
    var setupProblem: String? {
        if bookmark == nil { return String(localized: "Choose a folder for the backups.") }
        if encrypts, Self.passphrase == nil { return String(localized: "Set a passphrase, or turn off encryption.") }
        return nil
    }

    /// Whether a backup should start now: on, set up, the last good one older than the
    /// interval, and (after a failure) an hour since the last try.
    func isDue(at now: Date) -> Bool {
        guard let seconds = interval.seconds, setupProblem == nil else { return false }
        if let lastSuccess, now.timeIntervalSince(lastSuccess) < seconds { return false }
        if let lastAttempt, lastAttempt > (lastSuccess ?? .distantPast), now.timeIntervalSince(lastAttempt) < 60 * 60 { return false }
        return true
    }

    /// When the next one is due (for Settings), or nil when it's off or not set up.
    var nextDue: Date? {
        guard let seconds = interval.seconds, setupProblem == nil else { return nil }
        guard let lastSuccess else { return .now }
        let due = lastSuccess.addingTimeInterval(seconds)
        if let lastAttempt, lastAttempt > lastSuccess { return max(due, lastAttempt.addingTimeInterval(60 * 60)) }
        return due
    }

    /// After a backup named `name`: it's added to the list, and the names that no longer fit
    /// in `keep` are returned, oldest first, to be removed.
    mutating func recordMade(_ name: String) -> [String] {
        made.removeAll { $0 == name }
        made.append(name)
        let extra = max(0, made.count - max(keep, 1))
        let old = Array(made.prefix(extra))
        made.removeFirst(extra)
        return old
    }
}

extension Notification.Name {
    static let autoBackupDidChange = Notification.Name("autoBackupDidChange")
}

/// Starting automatic backups and tidying up after them.
@MainActor
enum AutoBackup {
    /// From the main window's tick: starts one if it's due and nothing else is backing up.
    /// `force` (Back Up Now) starts one whatever the schedule, as long as it's set up.
    static func runIfDue(now: Date = .now, force: Bool = false) {
        let settings = AutoBackupSettings.current
        guard force ? settings.setupProblem == nil : settings.isDue(at: now),
              !BackupRunner.shared.isRunning, let bookmark = settings.bookmark else { return }
        AutoBackupSettings.update { $0.lastAttempt = now }

        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil,
                                    bookmarkDataIsStale: &stale) else {
            failed(String(localized: "The backup folder can't be found. Choose it again in Settings \u{25B8} Backups."))
            return
        }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        if stale, let fresh = try? folder.bookmarkData(options: .withSecurityScope) {
            AutoBackupSettings.update { $0.bookmark = fresh }
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            failed(String(localized: "The backup folder isn't there (is its disk connected?). dumbmail tries again in an hour."))
            return
        }
        let passphrase = settings.encrypts ? AutoBackupSettings.passphrase : nil
        if settings.encrypts, passphrase == nil {
            failed(String(localized: "The backup passphrase isn't in the Keychain. Set it again in Settings \u{25B8} Backups."))
            return
        }
        let options = BackupRunner.Options(mail: settings.mail,
                                           includesPrivateKeys: settings.encrypts && settings.includesPrivateKeys,
                                           passphrase: passphrase, incremental: true, previous: settings.made.last)
        BackupRunner.shared.start(in: folder, options: options, automatic: true) { state in
            finished(state, in: folder)
        }
    }

    private static func finished(_ state: BackupRunner.State, in folder: URL) {
        switch state {
        case .finished(let made, _):
            var removing: [String] = []
            AutoBackupSettings.update { settings in
                settings.lastSuccess = .now
                settings.lastProblem = nil
                removing = settings.recordMade(made.lastPathComponent)
            }
            prune(removing, in: folder)
        case .failed(let problem):
            failed(problem)
        case .cancelled:
            failed(String(localized: "The automatic backup was stopped. dumbmail tries again in an hour."))
        case .idle, .running:
            break
        }
    }

    /// Removes old automatic backups (by name, only ones made here), to the Trash where the
    /// disk has one.
    private static func prune(_ names: [String], in folder: URL) {
        guard !names.isEmpty else { return }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        let files = FileManager.default
        for name in names {
            let url = folder.appendingPathComponent(name)
            guard files.fileExists(atPath: url.path) else { continue }
            if (try? files.trashItem(at: url, resultingItemURL: nil)) == nil {
                try? files.removeItem(at: url)
            }
        }
    }

    /// Kept for Settings, and announced once (not again until one has worked).
    private static func failed(_ problem: String) {
        let wasFailing = AutoBackupSettings.current.lastProblem != nil
        AutoBackupSettings.update { $0.lastProblem = problem }
        guard !wasFailing else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "The automatic backup didn't work")
        content.body = problem
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "autoBackup", content: content, trigger: nil))
    }
}

// MARK: - Settings ▸ Backups

struct BackupsSettingsView: View {
    @State private var settings = AutoBackupSettings.current
    @State private var hasPassphrase = AutoBackupSettings.passphrase != nil
    @State private var passphrase = ""
    @State private var repeated = ""
    @State private var passphraseNote: String?
    @State private var runner = BackupRunner.shared

    private func save(_ change: (inout AutoBackupSettings) -> Void) {
        change(&settings)
        AutoBackupSettings.update { stored in
            // What the backup itself records (made, last times) is kept as it is now.
            let made = stored.made, success = stored.lastSuccess, attempt = stored.lastAttempt, problem = stored.lastProblem
            stored = settings
            stored.made = made
            stored.lastSuccess = success
            stored.lastAttempt = attempt
            stored.lastProblem = problem
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<AutoBackupSettings, Value>) -> Binding<Value> {
        Binding(get: { settings[keyPath: path] }, set: { value in save { $0[keyPath: path] = value } })
    }

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 14) {
            RetroHeading(Text("Back up automatically"))
            GridRow {
                Text("Back up:").gridColumnAlignment(.trailing)
                RetroPicker(selection: binding(\.interval),
                            options: [(.off, String(localized: "Never (only with File \u{25B8} Back Up Everything\u{2026})")),
                                      (.daily, String(localized: "Every day")),
                                      (.weekly, String(localized: "Every week"))])
            }
            GridRow {
                Text("Into:")
                VStack(alignment: .leading, spacing: 4) {
                    Text(settings.folderPath.isEmpty ? String(localized: "No folder chosen") : settings.folderPath)
                        .foregroundStyle(settings.folderPath.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack {
                        RetroButton("Choose Folder\u{2026}", id: "autoBackup.folder") { chooseFolder() }
                        if !settings.folderPath.isEmpty {
                            RetroButton("Show in Finder", id: "autoBackup.show") { showFolder() }
                        }
                    }
                }
            }
            GridRow {
                Text("Mail:")
                RetroPicker(selection: binding(\.mail),
                            options: [(.here, String(localized: "Only what\u{2019}s downloaded to this Mac")),
                                      (.everything, String(localized: "Everything on the server")),
                                      (.none, String(localized: "No mail: settings, contacts, and what\u{2019}s learned"))])
            }
            if settings.mail == .everything {
                GridRow {
                    Text("")
                    note("The first backup downloads all the mail not on this Mac, which can take a long time. After that, only months with new or deleted mail are downloaded again.")
                }
            }
            GridRow {
                Text("Keep:")
                RetroPicker(selection: binding(\.keep),
                            options: AutoBackupSettings.keepChoices.map { ($0, String(localized: "The last \($0) backups")) })
            }
            GridRow {
                Text("")
                note("After the first, each backup writes only the months of mail that changed and shares the rest with the one before, so keeping more takes little extra space (on disks that can share files; others get a full copy). Older automatic backups go to the Trash. Other files in the folder, and backups made with File \u{25B8} Back Up Everything\u{2026}, are left alone.")
            }

            RetroHeading(Text("Encryption"))
            GridRow {
                Text("")
                RetroToggle("Encrypt with a passphrase", isOn: binding(\.encrypts))
            }
            if settings.encrypts {
                GridRow {
                    Text("Passphrase:")
                    VStack(alignment: .leading, spacing: 6) {
                        RetroTextField(text: $passphrase, prompt: hasPassphrase ? "Saved in the Keychain" : "Passphrase", isSecure: true, id: "autoBackup.passphrase")
                            .frame(width: 280)
                        RetroTextField(text: $repeated, prompt: "The same again", isSecure: true, id: "autoBackup.repeated")
                            .frame(width: 280)
                        HStack {
                            RetroButton(hasPassphrase ? "Change Passphrase" : "Set Passphrase", id: "autoBackup.setPassphrase") { setPassphrase() }
                        }
                        note(localized: passphraseNote ?? (hasPassphrase
                            ? String(localized: "Kept in your Keychain so backups can be made without you. Restoring one needs it: write it down somewhere safe too.")
                            : String(localized: "At least 8 characters; a few unrelated words is best. Kept in your Keychain so backups can be made without you.")))
                    }
                }
                GridRow {
                    Text("")
                    RetroToggle("Include my private keys (PGP and S/MIME)", isOn: Binding(
                        get: { settings.includesPrivateKeys },
                        set: { on in
                            guard on else { return save { $0.includesPrivateKeys = false } }
                            Task {
                                guard await OwnerCheck.confirm("include private keys in automatic backups", reason: String(localized: "include your private keys in automatic backups")) else { return }
                                save { $0.includesPrivateKeys = true }
                            }
                        }))
                }
                if settings.includesPrivateKeys {
                    GridRow {
                        Text("")
                        note("Locked inside the backup with the passphrase. macOS may ask to allow dumbmail to export each S/MIME key.")
                    }
                }
            } else {
                GridRow {
                    Text("")
                    Text("Without a passphrase the backups hold readable mail, and private keys are left out. Keep the folder somewhere only you can reach.")
                        .font(.callout).foregroundStyle(Brand.amberInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            RetroHeading(Text("Status"))
            GridRow {
                Text("")
                VStack(alignment: .leading, spacing: 6) {
                    statusLines
                    RetroButton("Back Up Now", id: "autoBackup.now") { backUpNow() }
                        .disabled(settings.setupProblem != nil || runner.isRunning)
                }
            }
        }
        .padding(28)
        .frame(width: 620, alignment: .leading)
        .onReceive(NotificationCenter.default.publisher(for: .autoBackupDidChange)) { _ in
            let stored = AutoBackupSettings.current
            settings.made = stored.made
            settings.lastSuccess = stored.lastSuccess
            settings.lastAttempt = stored.lastAttempt
            settings.lastProblem = stored.lastProblem
            settings.bookmark = stored.bookmark
        }
    }

    @ViewBuilder
    private var statusLines: some View {
        if case .running(let step, _) = runner.state {
            Label("Backing up: \(step)", systemImage: "arrow.triangle.2.circlepath")
        }
        if let problem = settings.lastProblem {
            Label(problem, systemImage: "exclamationmark.triangle")
                .foregroundStyle(Brand.amberInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let last = settings.lastSuccess {
            Text("Last backup: \(last.formatted(date: .abbreviated, time: .shortened)).")
        } else {
            Text("No automatic backup yet.")
                .foregroundStyle(.secondary)
        }
        if settings.interval != .off {
            if let setup = settings.setupProblem {
                Text(setup).foregroundStyle(Brand.amberInk)
            } else if let next = settings.nextDue {
                Text(next <= .now
                     ? String(localized: "The next one starts within a minute.")
                     : String(localized: "Next backup: \(next.formatted(date: .abbreviated, time: .shortened)), if dumbmail is open (otherwise as soon as it opens)."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A note written here, so it's in the string catalog.
    private func note(_ key: LocalizedStringKey) -> some View {
        noteStyle(Text(key))
    }

    /// A note already translated (`String(localized:)`).
    private func note(localized text: String) -> some View {
        noteStyle(Text(text))
    }

    private func noteStyle(_ text: Text) -> some View {
        text
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Back Up Here")
        panel.message = String(localized: "Choose a folder for automatic backups: another disk, a cloud drive, or a NAS.")
        guard panel.runModal() == .OK, let url = panel.url,
              let bookmark = try? url.bookmarkData(options: .withSecurityScope) else { return }
        if url.path != settings.folderPath {
            // A new place: none of the automatic backups there are ours to remove.
            AutoBackupSettings.update { $0.made = [] }
            settings.made = []
        }
        save { settings in
            settings.bookmark = bookmark
            settings.folderPath = url.path
        }
    }

    private func showFolder() {
        guard let bookmark = settings.bookmark else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func setPassphrase() {
        if passphrase.count < 8 {
            passphraseNote = String(localized: "At least 8 characters; a few unrelated words is best.")
        } else if passphrase != repeated {
            passphraseNote = String(localized: "The two don\u{2019}t match.")
        } else {
            Task {
                guard await OwnerCheck.confirm("set the backup passphrase", reason: String(localized: "change the passphrase for automatic backups")) else {
                    passphraseNote = String(localized: "Not changed: it needs your Mac\u{2019}s password or Touch ID.")
                    return
                }
                savePassphrase()
            }
        }
    }

    private func savePassphrase() {
        if AutoBackupSettings.setPassphrase(passphrase) {
            hasPassphrase = true
            passphrase = ""
            repeated = ""
            passphraseNote = String(localized: "Saved in your Keychain. Restoring a backup needs it: write it down somewhere safe too.")
            NotificationCenter.default.post(name: .autoBackupDidChange, object: nil)
        } else {
            passphraseNote = String(localized: "The Keychain wouldn\u{2019}t keep it.")
        }
    }

    private func backUpNow() {
        AutoBackup.runIfDue(force: true)
    }
}
