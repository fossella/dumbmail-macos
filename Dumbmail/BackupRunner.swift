import Foundation
import Observation

/// Writes a backup (the layout is in Backup.swift). One at a time, app-wide, so closing the
/// Back Up window doesn't stop it; the window shows how it's going.
@MainActor
@Observable
final class BackupRunner {
    static let shared = BackupRunner()

    struct Options: Sendable {
        var mail: Backup.MailChoice
        var includesPrivateKeys: Bool
        /// Sealed into one encrypted archive with this (7c); nil for a plain folder.
        var passphrase: String? = nil
        /// An automatic backup: mail month by month, sharing the months that haven't changed
        /// with `previous` (the last automatic backup's name, in the same folder). Sealed, it's a
        /// folder of encrypted pieces rather than one archive (Backup.swift).
        var incremental = false
        var previous: String? = nil
    }

    enum State {
        case idle
        case running(step: String, detail: String)
        case finished(folder: URL, manifest: Backup.Manifest)
        case failed(String)
        case cancelled
    }

    private(set) var state: State = .idle
    private var task: Task<Void, Never>?

    var isRunning: Bool { if case .running = state { return true } else { return false } }

    /// `automatic` (AutoBackup.swift): when it ends, `done` hears how, and the Back Up window
    /// goes back to its choices rather than showing the result.
    func start(in parent: URL, options: Options, automatic: Bool = false,
               done: (@MainActor (State) -> Void)? = nil) {
        guard !isRunning else { return }
        state = .running(step: automatic ? String(localized: "Starting the automatic backup") : String(localized: "Starting"), detail: "")
        task = Task {
            await run(in: parent, options: options)
            done?(state)
            if automatic { state = .idle }
        }
    }

    func cancel() { task?.cancel() }

    func reset() { if !isRunning { state = .idle } }

    // MARK: - Writing

    private func say(_ step: String, _ detail: String = "") {
        state = .running(step: step, detail: detail)
    }

    private func run(in parent: URL, options: Options) async {
        let started = Date.now
        let name = Backup.folderName(at: started)
        let passphrase = options.passphrase.flatMap { $0.isEmpty ? nil : $0 }
        // With a passphrase, the folder is made in this app's own temporary folder and sealed
        // into the place chosen, so readable mail is never left there.
        let work = passphrase == nil ? parent
            : FileManager.default.temporaryDirectory.appendingPathComponent("Backup-" + UUID().uuidString, isDirectory: true)
        let folder = work.appendingPathComponent(name, isDirectory: true)
        // An encrypted automatic backup is a folder: the archive, and the mail sealed a month at a time beside it.
        let sealsMonths = options.incremental && passphrase != nil
        let outer = parent.appendingPathComponent(name, isDirectory: true)
        let sealed = sealsMonths ? outer.appendingPathComponent("backup.tar.gpg") : parent.appendingPathComponent(name + ".tar.gpg")
        let final = passphrase == nil ? folder : sealsMonths ? outer : sealed
        // The months the backup before holds, if it's still there to share them.
        let months = MonthPlan(root: sealsMonths ? outer : folder, passphrase: sealsMonths ? passphrase : nil, scratch: work,
                               index: options.incremental ? Self.monthIndex() : nil,
                               previous: options.previous.map { parent.appendingPathComponent($0, isDirectory: true) })
        var newIndex = Backup.MonthIndex(backup: final.lastPathComponent, sealed: sealsMonths)
        let accounts = Accounts.all
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        var manifest = Backup.Manifest(created: started, appVersion: version, mail: options.mail,
                                       includesPrivateKeys: options.includesPrivateKeys, accounts: [])
        manifest.encrypted = passphrase != nil
        if sealsMonths { manifest.sealedMail = true }
        let accessing = parent.startAccessingSecurityScopedResource()
        defer {
            if accessing { parent.stopAccessingSecurityScopedResource() }
            if passphrase != nil { try? FileManager.default.removeItem(at: work) }
        }
        do {
            let files = FileManager.default
            guard !files.fileExists(atPath: final.path) else {
                state = .failed(String(localized: "There's already a backup named \u{201C}\(final.lastPathComponent)\u{201D} there. Wait a minute, or choose another place."))
                return
            }
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            if sealsMonths { try files.createDirectory(at: outer.appendingPathComponent("mail", isDirectory: true), withIntermediateDirectories: true) }

            say(String(localized: "Settings"))
            let domain = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
            try Backup.encodePreferences(domain).write(to: folder.appendingPathComponent("preferences.json"))

            say(String(localized: "Address book"))
            let cards = PrivateContacts.all.map { Backup.vCard(name: $0.name, addresses: $0.addresses, notes: $0.notes) }
            try Data(cards.joined().utf8).write(to: folder.appendingPathComponent("address-book.vcf"))

            say(String(localized: "Scheduled messages"))
            try copyScheduled(to: folder.appendingPathComponent("scheduled", isDirectory: true))

            say(String(localized: "Keys"))
            manifest.problems += try writeKeys(to: folder.appendingPathComponent("keys", isDirectory: true),
                                               includingPrivate: options.includesPrivateKeys)
            if options.includesPrivateKeys, let passphrase {
                // S/MIME private keys only travel locked (PKCS #12 needs a passphrase).
                var addresses = accounts.map(\.address)
                for account in accounts { addresses += Identities.all(for: account).map(\.address) }
                if let exported = SMIME.exportIdentities(for: addresses.filter { !$0.isEmpty }, passphrase: passphrase) {
                    try exported.data.write(to: folder.appendingPathComponent("keys/your-smime-identities.p12"))
                    manifest.smimeIdentities = exported.count
                }
            }

            let accountFolders = Backup.uniquePaths(accounts.map { Backup.safeName($0.label) })
            var folderNumber = 0
            for (account, name) in zip(accounts, accountFolders) {
                try Task.checkCancellation()
                let here = folder.appendingPathComponent("accounts", isDirectory: true).appendingPathComponent(name, isDirectory: true)
                try files.createDirectory(at: here, withIntermediateDirectories: true)
                var entry = Backup.Manifest.AccountEntry(id: account.id, address: account.address, folder: "accounts/" + name)

                say(account.label, String(localized: "What dumbmail learned"))
                let store = MailStore.forAccount(account.id)
                let learnedFile = here.appendingPathComponent("learned.json")
                // Off the main thread: the junk filter's words can run to tens of thousands of rows.
                try await Task.detached(priority: .utility) {
                    var learned: [String: Any] = [:]
                    for table in Backup.learnedTables { learned[table] = store.tableRows(table) }
                    try JSONSerialization.data(withJSONObject: learned, options: [.prettyPrinted, .sortedKeys]).write(to: learnedFile)
                }.value
                let contacts = store.providerContacts()
                if !contacts.isEmpty {
                    let provider = account.isGmail ? "google" : "outlook"
                    try Data(providerCards(contacts).utf8).write(to: here.appendingPathComponent("\(provider)-contacts.vcf"))
                }

                if options.mail != .none && options.incremental {
                    let (written, problems) = try await backUpMailByMonth(of: account, accountFolder: "accounts/" + name,
                                                                          everything: options.mail == .everything,
                                                                          plan: months, folderNumber: &folderNumber, index: &newIndex)
                    entry.mailFiles = written
                    manifest.problems += problems
                } else if options.mail != .none {
                    let (written, problems) = try await backUpMail(of: account, to: here.appendingPathComponent("mail", isDirectory: true),
                                                                   everything: options.mail == .everything)
                    entry.mailFiles = written
                    manifest.problems += problems
                }
                manifest.accounts.append(entry)
            }

            say(String(localized: "Finishing"))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(manifest).write(to: folder.appendingPathComponent("backup.json"))
            try Data(Backup.readme(manifest).utf8).write(to: folder.appendingPathComponent("README.txt"))
            if let passphrase {
                say(String(localized: "Encrypting"), String(localized: "Sealing the backup with your passphrase"))
                try Task.checkCancellation()
                try await Task.detached(priority: .utility) {
                    try PGP.sealFolder(folder, to: sealed, passphrase: passphrase)
                }.value
            }
            if sealsMonths {
                try Data(Backup.sealedReadme(manifest).utf8).write(to: outer.appendingPathComponent("README.txt"))
            }
            if options.incremental {
                // A passphrase changed meanwhile: these months don't open with the new one.
                if sealsMonths && AutoBackupSettings.passphrase != passphrase { Self.forgetMonths() } else { Self.saveMonthIndex(newIndex) }
            }
            state = .finished(folder: final, manifest: manifest)
        } catch is CancellationError {
            // A half-made backup would look like a whole one, so it goes.
            try? FileManager.default.removeItem(at: folder)
            if sealsMonths { try? FileManager.default.removeItem(at: outer) }
            state = .cancelled
        } catch {
            try? FileManager.default.removeItem(at: folder)
            if sealsMonths { try? FileManager.default.removeItem(at: outer) }
            state = .failed(String(localized: "Couldn't write the backup. \(friendlyDescription(of: error))"))
        }
    }

    /// Send Later's files, opened if they're sealed (CacheEncryption): the key stays on this Mac.
    private func copyScheduled(to destination: URL) throws {
        let files = FileManager.default
        let waiting = (try? files.contentsOfDirectory(at: SendLater.folder(), includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" } ?? []
        guard !waiting.isEmpty else { return }
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        for file in waiting {
            guard let data = CacheEncryption.read(file) else { continue }
            try data.write(to: destination.appendingPathComponent(file.lastPathComponent))
        }
    }

    /// PGP public keys (yours, then others'), S/MIME certificates learned, and, if chosen, your
    /// PGP private keys. Returns problems (a key that wouldn't read).
    private func writeKeys(to destination: URL, includingPrivate: Bool) throws -> [String] {
        let files = FileManager.default
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        var problems: [String] = []
        var publics: [String] = []
        var privates: [String] = []
        for entry in PGPKeys.own {
            guard let secret = PGPKeys.privateKey(entry.fingerprint) else {
                problems.append(String(localized: "Your PGP key \(entry.fingerprint) wasn't in the Keychain."))
                continue
            }
            if let armored = try? PGP.publicKey(secret) { publics.append(armored) }
            if includingPrivate { privates.append(secret) }
        }
        if !publics.isEmpty {
            try Data(publics.joined(separator: "\n").utf8).write(to: destination.appendingPathComponent("your-pgp-public-keys.asc"))
        }
        if !privates.isEmpty {
            let url = destination.appendingPathComponent("your-pgp-private-keys.asc")
            try Data(privates.joined(separator: "\n").utf8).write(to: url)
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        let others = PGPKeys.others.compactMap(\.armored)
        if !others.isEmpty {
            try Data(others.joined(separator: "\n").utf8).write(to: destination.appendingPathComponent("others-pgp-public-keys.asc"))
        }
        let certificates = (UserDefaults.standard.dictionary(forKey: SMIMECertificates.key) as? [String: String]) ?? [:]
        if !certificates.isEmpty {
            let pem = certificates.sorted { $0.key < $1.key }.map { email, der in
                "# \(email)\n-----BEGIN CERTIFICATE-----\n" + Self.wrapped(der, width: 64) + "\n-----END CERTIFICATE-----\n"
            }
            try Data(pem.joined(separator: "\n").utf8).write(to: destination.appendingPathComponent("others-smime-certificates.pem"))
        }
        return problems
    }

    private static func wrapped(_ text: String, width: Int) -> String {
        var lines: [String] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            lines.append(String(rest.prefix(width)))
            rest = rest.dropFirst(width)
        }
        return lines.joined(separator: "\n")
    }

    /// Google's / Microsoft's contacts: one card per person (their addresses together).
    private func providerCards(_ contacts: [ProviderContact]) -> String {
        var order: [String] = []
        var people: [String: (name: String, addresses: [String])] = [:]
        for contact in contacts {
            let key = contact.person.isEmpty ? "address:" + contact.address : contact.person
            if people[key] == nil { order.append(key); people[key] = (contact.name, []) }
            people[key]?.addresses.append(contact.address)
            if people[key]?.name.isEmpty == true { people[key]?.name = contact.name }
        }
        return order.compactMap { people[$0] }.map { Backup.vCard(name: $0.name, addresses: $0.addresses) }.joined()
    }

    /// Which folders' mail goes in: on Gmail, All Mail (every message once; label folders would
    /// repeat them); elsewhere every folder but Trash and Junk.
    private func mailFolders(of account: AccountSettings) -> [Folder] {
        let listed = MailStore.forAccount(account.id).cachedFolders()
        // Mail kept on this Mac only (LocalMail.swift) always goes in: it's the only copy.
        if account.isGmail, let all = account.specialFolder(.archive) { return [all] + listed.filter(\.isLocal) }
        let skipped = Set([account.specialFolder(.trash), account.specialFolder(.junk)].compactMap { $0?.id })
        return listed.filter { !skipped.contains($0.id) }
    }

    private func backUpMail(of account: AccountSettings, to destination: URL, everything: Bool) async throws
        -> ([Backup.Manifest.MailFile], [String]) {
        let folders = mailFolders(of: account)
        guard !folders.isEmpty else {
            return ([], [String(localized: "\(account.label): no folders known yet (open the account once so its folders are listed).")])
        }
        let paths = Backup.uniquePaths(folders.map { Backup.mailPath(for: account.title(for: $0)) })
        var written: [Backup.Manifest.MailFile] = []
        var problems: [String] = []
        for (index, (folder, path)) in zip(folders, paths).enumerated() {
            try Task.checkCancellation()
            let title = account.title(for: folder)
            let step = String(localized: "\(account.label): \(title)", comment: "Backing up: account, then folder")
            let many = folders.count > 1
            let number = index + 1
            say(step, many ? String(localized: "Starting (folder \(number) of \(folders.count))") : String(localized: "Starting"))
            let url = destination.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let job = MailExport.Job(account: account.id, folder: folder, uids: nil, everything: everything,
                                     format: .mbox, destination: url)
            do {
                let outcome = try await MailExport.run(job) { done, total in
                    Task { @MainActor in
                        BackupRunner.shared.say(step, many
                            ? String(localized: "\(done.formatted()) of \(total) messages (folder \(number) of \(folders.count))")
                            : String(localized: "\(done.formatted()) of \(total) messages"))
                    }
                }
                written.append(.init(path: "mail/" + path, serverFolder: String(decoding: folder.id, as: UTF8.self),
                                     messages: outcome.exported))
                if outcome.skipped > 0 {
                    problems.append(String(localized: "\(step): \(outcome.skipped) messages the server wouldn\u{2019}t give."))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problems.append("\(step): \(friendlyDescription(of: error))")
            }
        }
        return (written, problems)
    }

    // MARK: - Month by month (automatic backups)

    private static var monthIndexURL: URL { MailStore.supportFolder().appendingPathComponent("autoBackupMonths.json") }

    /// What the last automatic backup holds (Backup.MonthIndex), if it's known.
    static func monthIndex() -> Backup.MonthIndex? {
        (try? Data(contentsOf: monthIndexURL)).flatMap { try? JSONDecoder().decode(Backup.MonthIndex.self, from: $0) }
    }

    private static func saveMonthIndex(_ index: Backup.MonthIndex) {
        try? JSONEncoder().encode(index).write(to: monthIndexURL, options: .atomic)
    }

    /// The next automatic backup writes all its mail again: after the passphrase changes, say,
    /// since a backup's months must all open with one passphrase.
    static func forgetMonths() {
        try? FileManager.default.removeItem(at: monthIndexURL)
    }

    /// Where an automatic backup's months go, and which come from the backup before. Used off
    /// the main thread, as each month is reached.
    private struct MonthPlan: Sendable {
        /// The new backup's folder (for an encrypted one, the folder beside its archive).
        let root: URL
        /// Months are sealed with it, each on its own.
        let passphrase: String?
        /// Where a month is written before it's sealed.
        let scratch: URL
        let index: Backup.MonthIndex?
        /// The backup before's folder.
        let previous: URL?

        /// A month's place in the backup: a numbered sealed file, or under its folder's own path.
        func path(_ month: MailExport.Month, folder: Mailbox) -> String {
            passphrase == nil ? folder.plainPath + "/mail/" + Backup.monthPath(folderPath: folder.mailPath, month: month.month)
                : Backup.sealedMonthPath(folder: folder.number, month: month.number)
        }

        /// Linked from the backup before if it has the month as it is now (copied where the disk
        /// can't link); else where to write it.
        func place(_ month: MailExport.Month, folder: Mailbox) throws -> MailExport.Placement {
            let files = FileManager.default
            let target = root.appendingPathComponent(path(month, folder: folder))
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let previous,
               let entry = index?.reusable(folder.key(month), fingerprint: month.fingerprint,
                                           previous: previous.lastPathComponent, sealed: passphrase != nil) {
                let earlier = previous.appendingPathComponent(entry.path)
                if Self.size(of: earlier) == entry.size {
                    if (try? files.linkItem(at: earlier, to: target)) != nil { return .done }
                    try? files.removeItem(at: target)
                    if (try? files.copyItem(at: earlier, to: target)) != nil { return .done }
                    try? files.removeItem(at: target)
                }
            }
            return .write(passphrase == nil ? target : scratch.appendingPathComponent(UUID().uuidString + ".mbox"))
        }

        /// An encrypted backup's month goes from the scratch folder into the backup, sealed.
        func written(_ month: MailExport.Month, _ file: URL, folder: Mailbox) throws {
            guard let passphrase else { return }
            defer { try? FileManager.default.removeItem(at: file) }
            try PGP.sealFile(file, to: root.appendingPathComponent(path(month, folder: folder)), passphrase: passphrase)
        }

        static func size(of url: URL) -> Int64? {
            (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        }

        /// One mail folder in the backup.
        struct Mailbox: Sendable {
            let account: UUID
            let serverFolder: String
            /// Its number in the backup (sealed months' names).
            let number: Int
            /// The account's folder in the backup ("accounts/me@x.com"), and this folder's mbox
            /// path under its mail/ ("Work/2024.mbox").
            let plainPath: String
            let mailPath: String

            func key(_ month: MailExport.Month) -> String {
                Backup.MonthIndex.key(account: account, serverFolder: serverFolder, month: month.month)
            }
        }
    }

    /// `backUpMail`, a month at a time: each folder's months linked from the backup before
    /// where they haven't changed, the rest written (and, encrypted, sealed one by one). Adds
    /// every month to `index` for the next backup.
    private func backUpMailByMonth(of account: AccountSettings, accountFolder: String, everything: Bool, plan: MonthPlan,
                                   folderNumber: inout Int, index: inout Backup.MonthIndex) async throws
        -> ([Backup.Manifest.MailFile], [String]) {
        let folders = mailFolders(of: account)
        guard !folders.isEmpty else {
            return ([], [String(localized: "\(account.label): no folders known yet (open the account once so its folders are listed).")])
        }
        let paths = Backup.uniquePaths(folders.map { Backup.mailPath(for: account.title(for: $0)) })
        var written: [Backup.Manifest.MailFile] = []
        var problems: [String] = []
        for (number, (folder, path)) in zip(folders, paths).enumerated() {
            try Task.checkCancellation()
            folderNumber += 1
            let title = account.title(for: folder)
            let step = String(localized: "\(account.label): \(title)", comment: "Backing up: account, then folder")
            let many = folders.count > 1
            let position = number + 1
            say(step, many ? String(localized: "Starting (folder \(position) of \(folders.count))") : String(localized: "Starting"))
            let serverFolder = String(decoding: folder.id, as: UTF8.self)
            let place = MonthPlan.Mailbox(account: account.id, serverFolder: serverFolder, number: folderNumber,
                                         plainPath: accountFolder, mailPath: path)
            do {
                let months = try await MailExport.runByMonth(
                    account: account.id, folder: folder, everything: everything,
                    place: { try plan.place($0, folder: place) },
                    written: { try plan.written($0, $1, folder: place) },
                    progress: { done, total in
                        Task { @MainActor in
                            BackupRunner.shared.say(step, many
                                ? String(localized: "\(done.formatted()) of \(total) messages (folder \(position) of \(folders.count))")
                                : String(localized: "\(done.formatted()) of \(total) messages"))
                        }
                    })
                var skipped = 0
                for (month, outcome) in months {
                    let inBackup = plan.path(month, folder: place)
                    written.append(.init(path: plan.passphrase == nil ? String(inBackup.dropFirst(accountFolder.count + 1)) : inBackup,
                                         serverFolder: serverFolder, messages: outcome?.exported ?? month.uids.count,
                                         month: month.month, fingerprint: month.fingerprint, title: title))
                    skipped += outcome?.skipped ?? 0
                    // A month missing messages the server wouldn't give is written again next time.
                    if (outcome?.skipped ?? 0) == 0, let size = MonthPlan.size(of: plan.root.appendingPathComponent(inBackup)) {
                        index.months[place.key(month)] = .init(fingerprint: month.fingerprint, path: inBackup, size: size)
                    }
                }
                if skipped > 0 {
                    problems.append(String(localized: "\(step): \(skipped) messages the server wouldn\u{2019}t give."))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problems.append("\(step): \(friendlyDescription(of: error))")
            }
        }
        return (written, problems)
    }
}
