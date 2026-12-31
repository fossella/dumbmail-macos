import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// File ▸ Restore from Backup… (Pass 14, step 7b): reads a folder Back Up Everything made
/// (Backup.swift) and puts back what you choose: settings and accounts, your address book and
/// groups, what dumbmail learned in each account, Send Later messages, and PGP private keys.
/// Mail isn't restored: it's on the servers and downloads again. dumbmail then starts again,
/// since most of what's restored is read at launch.
struct RestoreWindow: View {
    static let id = "restore"

    /// A backup that's been chosen and read.
    struct Chosen {
        let folder: URL
        let manifest: Backup.Manifest
        let preferences: [String: Any]
        let scheduled: [URL]
        let privateKeys: [String]
        /// your-smime-identities.p12, in a backup sealed with a passphrase.
        var smime: Data? = nil
        /// The passphrase it was opened with (the .p12 is locked with the same one).
        var passphrase: String? = nil
    }

    @State private var chosen: Chosen?
    @State private var problem: String?
    @State private var settings = true
    @State private var addresses = true
    @State private var learned = true
    @State private var scheduled = true
    @State private var keys = true
    /// What was done, once it's done.
    @State private var report: [String]?
    /// A .tar.gpg chosen, waiting for its passphrase; and where it's opened (removed after).
    @State private var sealed: URL?
    @State private var passphrase = ""
    @State private var isOpening = false
    @State private var openedInto: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s4) {
            Text("Restore from Backup")
                .font(Brand.mono(.title3, weight: .semibold))
            if let report {
                done(report)
            } else if let chosen {
                choices(chosen)
            } else if let sealed {
                unlock(sealed)
            } else {
                start
            }
        }
        .onDisappear { cleanUp() }
        .font(Brand.mono(.body))
        .padding(Brand.Space.s6)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Choosing

    var start: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s4) {
            Text("Choose what File \u{25B8} Back Up Everything\u{2026} or an automatic backup made: a folder (with a backup.json and a README.txt inside, or a backup.tar.gpg), or a .tar.gpg file locked with a passphrase.")
                .fixedSize(horizontal: false, vertical: true)
            if let problem {
                Text(problem)
                    .foregroundStyle(Brand.amberInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Choose Backup\u{2026}") { choose() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, .init(filenameExtension: "gpg") ?? .data]
        panel.prompt = "Choose"
        panel.message = String(localized: "Choose a dumbmail backup: its folder, or its .tar.gpg file.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        cleanUp()
        // An encrypted automatic backup: a folder holding the archive (and its mail, not restored).
        let inside = url.appendingPathComponent("backup.tar.gpg")
        if url.pathExtension.lowercased() != "gpg", Self.holdsOnlyArchive(url) {
            chosen = nil
            problem = nil
            passphrase = ""
            sealed = inside
            return
        }
        if url.pathExtension.lowercased() == "gpg" {
            chosen = nil
            problem = nil
            passphrase = ""
            sealed = url
            return
        }
        do {
            chosen = try Self.read(url)
            problem = nil
        } catch {
            chosen = nil
            problem = (error as? RestoreError)?.description ?? friendlyDescription(of: error)
        }
    }

    enum RestoreError: Error, CustomStringConvertible {
        case notABackup, tooNew(Int)
        var description: String {
            switch self {
            case .notABackup: String(localized: "That folder isn\u{2019}t a dumbmail backup (there\u{2019}s no backup.json in it).")
            case .tooNew(let format): String(localized: "That backup was made by a newer dumbmail (format \(format)). Update dumbmail to restore it.")
            }
        }
    }

    /// A folder with a backup.tar.gpg in it and no backup.json.
    static func holdsOnlyArchive(_ folder: URL) -> Bool {
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        let files = FileManager.default
        return files.fileExists(atPath: folder.appendingPathComponent("backup.tar.gpg").path)
            && !files.fileExists(atPath: folder.appendingPathComponent("backup.json").path)
    }

    static func read(_ folder: URL) throws -> Chosen {
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("backup.json")) else { throw RestoreError.notABackup }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(Backup.Manifest.self, from: data)
        guard manifest.format <= Backup.formatVersion else { throw RestoreError.tooNew(manifest.format) }
        let preferences = Backup.decodePreferences((try? Data(contentsOf: folder.appendingPathComponent("preferences.json"))) ?? Data())
        let waiting = (try? FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("scheduled"),
                                                                     includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" } ?? []
        let keyText = (try? String(contentsOf: folder.appendingPathComponent("keys/your-pgp-private-keys.asc"), encoding: .utf8)) ?? ""
        return Chosen(folder: folder, manifest: manifest, preferences: preferences, scheduled: waiting,
                      privateKeys: Backup.armoredBlocks(keyText))
    }

    // MARK: - A backup with a passphrase

    func unlock(_ file: URL) -> some View {
        VStack(alignment: .leading, spacing: Brand.Space.s4) {
            Text("\u{201C}\(file.lastPathComponent)\u{201D} is locked with a passphrase.")
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Passphrase", text: $passphrase)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 380)
                .onSubmit { open(file) }
                .disabled(isOpening)
            if isOpening {
                HStack(spacing: Brand.Space.s2) {
                    ProgressView().controlSize(.small)
                    Text("Opening it (a big backup takes a while)\u{2026}").foregroundStyle(.secondary)
                }
            } else if let problem {
                Text(problem)
                    .foregroundStyle(Brand.amberInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Choose Another\u{2026}") { choose() }
                    .disabled(isOpening)
                Spacer()
                Button("Cancel") { sealed = nil; problem = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isOpening)
                Button("Open") { open(file) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(passphrase.isEmpty || isOpening)
            }
        }
    }

    /// Decrypts the archive into this app's temporary folder (off the main thread), then reads
    /// it like any backup folder.
    func open(_ file: URL) {
        guard !passphrase.isEmpty, !isOpening else { return }
        let phrase = passphrase
        let into = FileManager.default.temporaryDirectory.appendingPathComponent("Restore-" + UUID().uuidString, isDirectory: true)
        isOpening = true
        problem = nil
        Task {
            let result: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                let accessing = file.startAccessingSecurityScopedResource()
                defer { if accessing { file.stopAccessingSecurityScopedResource() } }
                do {
                    try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
                    return .success(try PGP.openArchive(file, into: into, passphrase: phrase))
                } catch {
                    return .failure(error)
                }
            }.value
            isOpening = false
            switch result {
            case .success(let top):
                openedInto = into
                do {
                    var read = try Self.read(top)
                    read.passphrase = phrase
                    read.smime = try? Data(contentsOf: top.appendingPathComponent("keys/your-smime-identities.p12"))
                    chosen = read
                    sealed = nil
                    passphrase = ""
                } catch {
                    problem = (error as? RestoreError)?.description ?? friendlyDescription(of: error)
                    cleanUp()
                }
            case .failure(let error):
                try? FileManager.default.removeItem(at: into)
                // One message for every failure: a wrong passphrase, a failed integrity check, and
                // a damaged file aren't told apart, and the library's error isn't shown.
                problem = String(localized: "Couldn\u{2019}t open it: the passphrase is wrong, or the file is damaged.")
            }
        }
    }

    /// The opened archive's readable copy goes as soon as it isn't needed.
    func cleanUp() {
        if let openedInto { try? FileManager.default.removeItem(at: openedInto) }
        openedInto = nil
    }

    func choices(_ chosen: Chosen) -> some View {
        let manifest = chosen.manifest
        let names = manifest.accounts.map(\.address).filter { !$0.isEmpty }
        return VStack(alignment: .leading, spacing: Brand.Space.s4) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\u{201C}\(chosen.folder.lastPathComponent)\u{201D}")
                Text(names.isEmpty
                     ? String(localized: "Made \(manifest.created.formatted(date: .long, time: .shortened)) by dumbmail \(manifest.appVersion).")
                     : String(localized: "Made \(manifest.created.formatted(date: .long, time: .shortened)) by dumbmail \(manifest.appVersion), with \(names.formatted(.list(type: .and))).")).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: Brand.Space.s2) {
                choice($settings, String(localized: "Settings and accounts"),
                       String(localized: "Servers and user names, identities and signatures, rules, labels, bundles, saved searches, and every other setting. They replace the ones here; accounts here that aren\u{2019}t in the backup stay."))
                choice($addresses, String(localized: "Address book and groups"),
                       String(localized: "Added to what\u{2019}s here; someone in both is as the backup has them."))
                choice($learned, String(localized: "What dumbmail learned"),
                       String(localized: "The junk filter, senders marked Junk, lists you left, snoozes, address suggestions, which messages you chose to see as HTML or with images."))
                if !chosen.scheduled.isEmpty {
                    choice($scheduled, String(localized: "Messages waiting for Send Later (\(chosen.scheduled.count))"),
                           String(localized: "They go out at their times, if their drafts are still in Drafts."))
                }
                if !chosen.privateKeys.isEmpty || chosen.smime != nil {
                    choice($keys, chosen.smime == nil ? String(localized: "Your PGP private keys (\(chosen.privateKeys.count))") : String(localized: "Your private keys (PGP and S/MIME)"),
                           String(localized: "Into your Keychain, as when you add one yourself."))
                }
            }
            Text("Mail isn\u{2019}t restored: it\u{2019}s on your servers, and downloads again. The backup\u{2019}s mbox files are yours to keep or to open in another mail app. You\u{2019}ll sign in to each account again (passwords aren\u{2019}t in backups). dumbmail starts again when it\u{2019}s done.")
                .font(Brand.mono(.callout))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Choose Another\u{2026}") { choose() }
                Spacer()
                Button("Cancel") { self.chosen = nil; cleanUp() }
                    .keyboardShortcut(.cancelAction)
                Button("Restore") {
                    Task {
                        guard await OwnerCheck.confirm("restore from a backup", reason: String(localized: "restore settings and keys from a backup")) else { return }
                        restore(chosen)
                    }
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!(settings || addresses || learned || (scheduled && !chosen.scheduled.isEmpty)
                                || (keys && (!chosen.privateKeys.isEmpty || chosen.smime != nil))))
            }
        }
    }

    func choice(_ isOn: Binding<Bool>, _ title: String, _ detail: String) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(Brand.mono(.callout))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Restoring

    func restore(_ chosen: Chosen) {
        let folder = chosen.folder
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        var lines: [String] = []

        if settings || addresses {
            let defaults = UserDefaults.standard
            let current = Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
            let values = Backup.preferencesToRestore(backup: chosen.preferences, current: current,
                                                     settings: settings, addresses: addresses)
            for (key, value) in values { defaults.set(value, forKey: key) }
            if settings { lines.append(String(localized: "Settings and accounts restored.")) }
            if addresses { lines.append(String(localized: "Address book and groups restored.")) }
        }

        if learned {
            let accounts = Accounts.all
            for entry in chosen.manifest.accounts {
                // The same account here, or else one with the same address.
                guard let account = accounts.first(where: { $0.id == entry.id })
                        ?? accounts.first(where: { !entry.address.isEmpty && $0.address.lowercased() == entry.address.lowercased() }) else {
                    lines.append(String(localized: "\(entry.address): no such account here, so what it learned wasn\u{2019}t restored (restore settings and accounts too)."))
                    continue
                }
                let file = folder.appendingPathComponent(entry.folder).appendingPathComponent("learned.json")
                guard let data = try? Data(contentsOf: file),
                      let tables = try? JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]] else {
                    lines.append(String(localized: "\(entry.address): learned.json couldn\u{2019}t be read."))
                    continue
                }
                let store = MailStore.forAccount(account.id)
                var rows = 0
                for table in Backup.learnedTables { rows += store.restoreRows(table, tables[table] ?? []) }
                lines.append(String(localized: "\(account.label): what dumbmail learned (\(rows.formatted()) entries)."))
            }
        }

        if scheduled, !chosen.scheduled.isEmpty {
            var copied = 0
            for file in chosen.scheduled {
                let target = SendLater.folder().appendingPathComponent(file.lastPathComponent)
                guard !FileManager.default.fileExists(atPath: target.path) else { continue }
                if let data = try? Data(contentsOf: file), (try? CacheEncryption.write(data, to: target)) != nil { copied += 1 }
            }
            lines.append(String(localized: "\(copied) messages waiting for Send Later."))
        }

        if keys, !chosen.privateKeys.isEmpty {
            var added = 0
            for armored in chosen.privateKeys {
                do {
                    try PGPKeys.addOwn(armored)
                    added += 1
                } catch {
                    lines.append(String(localized: "A PGP private key wasn\u{2019}t added: \(friendlyDescription(of: error))"))
                }
            }
            lines.append(String(localized: "\(added) PGP private keys added to your Keychain."))
        }

        if keys, let smime = chosen.smime, let phrase = chosen.passphrase {
            if let count = SMIME.importIdentities(smime, passphrase: phrase) {
                lines.append(String(localized: "\(count) S/MIME certificates with their private keys added to your Keychain."))
            } else {
                lines.append(String(localized: "The S/MIME certificates couldn\u{2019}t be added to your Keychain."))
            }
        }
        report = lines
        cleanUp()
    }

    func done(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: Brand.Space.s2) {
            Label("Restored.", systemImage: "checkmark.circle")
            ForEach(lines, id: \.self) { line in
                Text("\u{2022} " + line)
                    .font(Brand.mono(.callout))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("dumbmail needs to start again to use what was restored. Then sign in to each account (Settings \u{25B8} Accounts).")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Start dumbmail Again") { Self.relaunch() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// Opens a fresh copy of the app, then quits this one.
    static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
