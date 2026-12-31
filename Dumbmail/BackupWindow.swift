import SwiftUI
import AppKit

/// File ▸ Back Up Everything…: what to include, where to put it, and how it's going
/// (BackupRunner.swift does the work; Backup.swift is the layout).
struct BackupWindow: View {
    static let id = "backup"

    @State private var runner = BackupRunner.shared
    @AppStorage("backupMail") private var mail = Backup.MailChoice.everything
    @State private var includesPrivateKeys = false
    @AppStorage("backupEncrypts") private var encrypts = true
    @State private var passphrase = ""
    @State private var repeated = ""

    /// A passphrase long enough to be worth having, typed the same twice.
    private var passphraseProblem: String? {
        guard encrypts else { return nil }
        if passphrase.count < 8 { return String(localized: "At least 8 characters; a few unrelated words is best.") }
        if passphrase != repeated { return repeated.isEmpty ? String(localized: "Type it again below.") : String(localized: "The two don\u{2019}t match.") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s4) {
            Text("Back Up Everything")
                .font(Brand.mono(.title3, weight: .semibold))
            switch runner.state {
            case .idle: choices
            case .running(let step, let detail): running(step, detail)
            case .finished(let folder, let manifest): finished(folder, manifest)
            case .failed(let problem): ended(problem)
            case .cancelled: ended(String(localized: "Stopped. Nothing was left behind."))
            }
        }
        .font(Brand.mono(.body))
        .padding(Brand.Space.s6)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Before

    var choices: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s4) {
            Text("One folder with all of dumbmail\u{2019}s data in open formats: mail as mbox, contacts as vCard, keys, and settings and everything dumbmail has learned as JSON, with a README saying what each file is. Keep it on another disk, a cloud drive, or a NAS.")
                .fixedSize(horizontal: false, vertical: true)
            Picker("Mail:", selection: $mail) {
                Text("Everything on the server").tag(Backup.MailChoice.everything)
                Text("Only what\u{2019}s downloaded to this Mac").tag(Backup.MailChoice.here)
                Text("No mail: settings, contacts, and what\u{2019}s learned").tag(Backup.MailChoice.none)
            }
            .pickerStyle(.radioGroup)
            Text(mailNote)
                .font(Brand.mono(.callout))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Encrypt with a passphrase", isOn: $encrypts)
            if encrypts {
                VStack(alignment: .leading, spacing: 6) {
                    SecureField("Passphrase", text: $passphrase)
                    SecureField("The same again", text: $repeated)
                    Text(passphraseProblem ?? String(localized: "Without it the backup can\u{2019}t be opened, by you or anyone: dumbmail doesn\u{2019}t keep it. Write it down somewhere safe."))
                        .font(Brand.mono(.callout))
                        .foregroundStyle(passphraseProblem == nil ? Brand.amberInk : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 380, alignment: .leading)
                Text("One file (.tar.gpg), a standard OpenPGP archive: dumbmail restores it, and `gpg --decrypt` then `tar -x` open it anywhere.")
                    .font(Brand.mono(.callout))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle(encrypts ? "Include my private keys (PGP and S/MIME)" : "Include my PGP private keys", isOn: $includesPrivateKeys)
            if includesPrivateKeys {
                Text(encrypts
                     ? "Locked inside the archive with the passphrase. macOS may ask to allow dumbmail to export each S/MIME key."
                     : "They go in unprotected: anyone with the backup could read your encrypted mail and sign as you. (S/MIME keys go in only with a passphrase.)")
                    .font(Brand.mono(.callout))
                    .foregroundStyle(encrypts ? Color.secondary : Brand.amberInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(encrypts
                 ? "Passwords and sign-ins are left out; you sign in again after restoring."
                 : "Passwords and sign-ins are left out; you sign in again after restoring. Without a passphrase the backup holds readable mail: keep it somewhere only you can reach.")
                .font(Brand.mono(.callout))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Back Up\u{2026}") { chooseAndStart() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(passphraseProblem != nil)
            }
        }
    }

    var mailNote: String {
        switch mail {
        case .everything: String(localized: "Every folder but Trash and Junk (on Gmail, All Mail, which holds every message once). Mail not on this Mac is downloaded for the backup only. A big mailbox takes a long time; you can keep working, or close this window.")
        case .here: String(localized: "Quick, but leaves out mail never loaded here and messages whose text isn\u{2019}t downloaded.")
        case .none: String(localized: "The mail stays on your servers; this keeps everything else.")
        }
    }

    func chooseAndStart() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Back Up Here")
        panel.message = encrypts
            ? String(localized: "Choose where to put the backup. A file named \u{201C}\(Backup.folderName(at: .now)).tar.gpg\u{201D} is made there.")
            : String(localized: "Choose where to put the backup. A folder named \u{201C}\(Backup.folderName(at: .now))\u{201D} is made there.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let options = BackupRunner.Options(mail: mail, includesPrivateKeys: includesPrivateKeys,
                                           passphrase: encrypts ? passphrase : nil)
        passphrase = ""
        repeated = ""
        Task {
            if options.includesPrivateKeys {
                guard await OwnerCheck.confirm("back up private keys", reason: String(localized: "copy your private keys into a backup")) else { return }
            }
            runner.start(in: url, options: options)
        }
    }

    // MARK: - During and after

    func running(_ step: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: Brand.Space.s2) {
            ProgressView()
                .progressViewStyle(.linear)
            Text(step)
                .lineLimit(2)
            Text(detail.isEmpty ? " " : detail)
                .font(Brand.mono(.callout))
                .foregroundStyle(.secondary)
            Text("You can close this window; the backup carries on.")
                .font(Brand.mono(.callout))
                .foregroundStyle(.tertiary)
            HStack {
                Spacer()
                Button("Stop") { runner.cancel() }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    func finished(_ folder: URL, _ manifest: Backup.Manifest) -> some View {
        let messages = manifest.accounts.flatMap(\.mailFiles).reduce(0) { $0 + $1.messages }
        return VStack(alignment: .leading, spacing: Brand.Space.s2) {
            Label("Backed up to \u{201C}\(folder.lastPathComponent)\u{201D}.", systemImage: "checkmark.circle")
            Text([manifest.mail == .none
                  ? String(localized: "Settings, contacts, and what dumbmail learned, for \(manifest.accounts.count) accounts.")
                  : String(localized: "\(messages) messages from \(manifest.accounts.count) accounts, with settings, contacts, and what dumbmail learned."),
                  manifest.encrypted == true ? String(localized: "Encrypted with your passphrase.") : nil]
                .compactMap { $0 }.joined(separator: " "))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !manifest.problems.isEmpty {
                Text("Some things couldn\u{2019}t be backed up (also listed in the README):")
                    .foregroundStyle(Brand.amberInk)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(manifest.problems, id: \.self) { Text("\u{2022} " + $0).fixedSize(horizontal: false, vertical: true) }
                    }
                    .font(Brand.mono(.callout))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                Spacer()
                Button("Done") { runner.reset() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    func ended(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: Brand.Space.s4) {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("OK") { runner.reset() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
