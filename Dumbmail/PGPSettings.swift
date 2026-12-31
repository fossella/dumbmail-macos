import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Settings ▸ Privacy ▸ PGP: your keys (make, import, export, delete) and the public keys of
/// people you write to (learned from their mail, or imported).
struct PGPSettingsSection: View {
    @State private var own = PGPKeys.own
    @State private var others = PGPKeys.others
    /// Fingerprints of the keys here that mail is encrypted to post-quantum.
    @State private var quantumSafe: Set<String> = []
    @State private var isCreating = false
    @State private var importText = ""
    @State private var isImporting = false
    @State private var passphrase = ""
    @State private var lockedKey: String?
    @State private var deleting: PGPKeys.Entry?
    @State private var message = ""
    @AppStorage(WKD.enabledKey) private var looksUpKeys = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RetroHeading(Text("PGP"))
            Text("Your PGP keys, for signing and for reading mail encrypted to you. Private keys stay in your Keychain on this Mac.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if own.isEmpty {
                Text("No keys yet.").foregroundStyle(.tertiary)
            }
            ForEach(own) { entry in
                keyRow(entry, mine: true)
            }
            HStack {
                RetroButton("Create Key\u{2026}") { isCreating = true }
                    .help("Make a new key for one of your addresses")
                RetroButton("Import\u{2026}") { importText = ""; isImporting = true }
                    .help("Add a key from a file or pasted text: yours (private) or someone else's (public)")
            }
            if !message.isEmpty {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            RetroHeading(Text("Other people\u{2019}s keys"))
            Text("Learned from their mail (an Autocrypt header, or a key they attached) when it\u{2019}s for their From address, found on their domain, or imported here. Used to check their signatures and to encrypt to them. A key picked up automatically isn\u{2019}t proof of who sent a message until you verify it: compare its fingerprint with its owner some other way.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            RetroToggle("Look up keys on people\u{2019}s domains when encrypting to them (Web Key Directory)", isOn: $looksUpKeys)
                .help("Asks only when you encrypt to someone with no key here; that tells their domain someone is writing to the address")
            if others.isEmpty {
                Text("None yet.").foregroundStyle(.tertiary)
            }
            ForEach(others) { entry in
                keyRow(entry, mine: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: checkQuantumSafe)
        .onReceive(NotificationCenter.default.publisher(for: .pgpKeysDidChange)) { _ in
            own = PGPKeys.own
            others = PGPKeys.others
            checkQuantumSafe()
        }
        .sheet(isPresented: $isCreating) {
            PGPCreateKeySheet { entry in
                message = String(localized: "Made a key for \(entry.emails.formatted(.list(type: .and))). Share its public half (Export) with people who\u{2019}ll write to you.")
            }
        }
        .sheet(isPresented: $isImporting) { importSheet }
        .alert("Delete this key?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { entry in
            Button("Delete", role: .destructive) {
                guard PGPKeys.own.contains(entry) else { return PGPKeys.removeOther(entry.fingerprint) }
                Task {
                    guard await OwnerCheck.confirm("delete your PGP key", reason: String(localized: "delete your PGP private key")) else { return }
                    PGPKeys.removeOwn(entry.fingerprint)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text(PGPKeys.own.contains(entry)
                 ? String(localized: "Mail encrypted to it can\u{2019}t be read here any more, unless you import it again. Export it first if you\u{2019}re not sure.")
                 : String(localized: "Signatures by this key won\u{2019}t be checked until it\u{2019}s learned or imported again."))
        }
    }

    private func keyRow(_ entry: PGPKeys.Entry, mine: Bool) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name.isEmpty ? entry.emails.joined(separator: ", ") : "\(entry.name) <\(entry.emails.joined(separator: ", "))>")
                    .lineLimit(1)
                Text(PGP.spaced(entry.fingerprint))
                    .font(Brand.mono(.caption))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text(mine ? String(localized: "Made \(entry.created.formatted(date: .abbreviated, time: .omitted))")
                          : String(localized: "From \(entry.source ?? String(localized: "somewhere")) \u{00B7} made \(entry.created.formatted(date: .abbreviated, time: .omitted))"))
                    .font(.callout).foregroundStyle(.tertiary)
                if !mine {
                    Text(entry.isVerified ? String(localized: "Verified: their signatures show as checked")
                                          : String(localized: "Not verified: their signatures show a warning until you compare fingerprints"))
                        .font(.callout).foregroundStyle(entry.isVerified ? Brand.success : Brand.amberInk)
                }
                Text(quantumSafe.contains(entry.fingerprint) ? String(localized: "Post-quantum encryption (ML-KEM)") : String(localized: "Classical encryption only (X25519 or RSA), not post-quantum"))
                    .font(.callout).foregroundStyle(.tertiary)
                    .help(quantumSafe.contains(entry.fingerprint)
                          ? String(localized: "Mail encrypted to this key by apps that know ML-KEM can\u{2019}t be read later by a quantum computer. Other apps use its X25519 subkey.")
                          : String(localized: "Mail encrypted to this key could be read later by someone who keeps a copy until quantum computers can break it."))
            }
            Spacer()
            if mine && !quantumSafe.contains(entry.fingerprint) {
                RetroButton("Upgrade", id: "pgp.upgrade.\(entry.fingerprint)") { upgrade(entry) }
                    .help("Add a post-quantum (ML-KEM) subkey. The key and its fingerprint stay the same; people\u{2019}s apps get the new part with your next mail.")
            }
            if mine {
                RetroButton("Export\u{2026}", id: "pgp.export.\(entry.fingerprint)") { exportPublic(entry) }
                    .help("Save its public half (.asc) to send to people")
                RetroButton("Copy", id: "pgp.copy.\(entry.fingerprint)") { copyPublic(entry) }
                    .help("Copy its public half, to paste into a message or a key server")
            }
            if !mine {
                RetroButton(verbatim: entry.isVerified ? String(localized: "Unverify") : String(localized: "Verify"),
                            id: "pgp.verify.\(entry.fingerprint)") { PGPKeys.setVerified(entry.fingerprint, !entry.isVerified) }
                    .help(entry.isVerified
                          ? String(localized: "Go back to warning on this key\u{2019}s signatures")
                          : String(localized: "Only after comparing this fingerprint with its owner some other way (in person, or on a call): then their signatures show as checked"))
            }
            RetroButton(verbatim: mine ? String(localized: "Delete\u{2026}") : String(localized: "Remove"), id: "pgp.delete.\(entry.fingerprint)") { deleting = entry }
        }
        .padding(8)
        .background(Brand.paperSunken)
        .overlay { Rectangle().stroke(Brand.rule, lineWidth: 1) }
    }

    private func checkQuantumSafe() {
        quantumSafe = Set((own + others).filter(PGPKeys.isQuantumSafe).map(\.fingerprint))
    }

    private func upgrade(_ entry: PGPKeys.Entry) {
        do {
            try PGPKeys.upgradeOwn(entry.fingerprint)
            message = String(localized: "Added a post-quantum subkey. Mail to you from apps that know it is now encrypted with it; it goes out with your mail. Export the key again for anywhere you\u{2019}ve put it by hand (a key server, another app).")
        } catch {
            message = String(localized: "Couldn\u{2019}t upgrade it: \(friendlyDescription(of: error))")
        }
    }

    private func publicHalf(_ entry: PGPKeys.Entry) -> String? {
        PGPKeys.privateKey(entry.fingerprint).flatMap { try? PGP.publicKey($0) }
    }

    private func exportPublic(_ entry: PGPKeys.Entry) {
        guard let armored = publicHalf(entry) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(localized: "\(entry.emails.first ?? String(localized: "key")) public key.asc")
        panel.allowedContentTypes = [UTType(filenameExtension: "asc") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? armored.write(to: url, atomically: true, encoding: .utf8)
    }

    private func copyPublic(_ entry: PGPKeys.Entry) {
        guard let armored = publicHalf(entry) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(armored, forType: .string)
        message = entry.emails.first.map { String(localized: "Copied the public key for \($0).") } ?? String(localized: "Copied the public key.")
    }

    // MARK: Importing

    private var importSheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            RetroHeading(Text("Import a PGP key"))
            Text("Paste a key (\u{201C}-----BEGIN PGP ...-----\u{201D}), or choose a file. A private key with a passphrase asks for it once; it\u{2019}s then kept in your Keychain without it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $importText)
                .font(Brand.mono(.caption))
                .frame(height: 180)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor)))
            if lockedKey != nil {
                SecureField("Passphrase", text: $passphrase)
            }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(Brand.amberInk) }
            HStack {
                Button("Choose File\u{2026}") { chooseFile() }
                Spacer()
                Button("Cancel") { isImporting = false; lockedKey = nil; passphrase = ""; message = "" }
                    .keyboardShortcut(.cancelAction)
                Button("Import") { importKey() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(importText.isEmpty)
            }
        }
        .padding(28)
        .frame(width: 560)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["asc", "gpg", "pgp", "key", "txt"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        if let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN PGP") {
            importText = text
        } else if let armored = try? PGP.armor(binary: data) {
            importText = armored   // a binary (.gpg) key
        } else {
            message = String(localized: "That file doesn\u{2019}t hold a PGP key.")
        }
    }

    private func importKey() {
        do {
            let text = lockedKey ?? importText.trimmingCharacters(in: .whitespacesAndNewlines)
            let info = try PGP.info(text)
            if info.isPrivate {
                if info.isLocked {
                    guard lockedKey != nil, !passphrase.isEmpty else {
                        lockedKey = text
                        message = String(localized: "It has a passphrase: type it, then Import.")
                        return
                    }
                    let unlocked = try PGP.unlock(text, passphrase: passphrase)
                    try PGPKeys.addOwn(unlocked)
                } else {
                    try PGPKeys.addOwn(text)
                }
                message = String(localized: "Imported your key for \(info.emails.formatted(.list(type: .and))).")
            } else {
                _ = try PGPKeys.importPublic(text)
                message = String(localized: "Imported \(info.emails.formatted(.list(type: .and)))\u{2019}s public key.")
            }
            isImporting = false
            lockedKey = nil
            passphrase = ""
        } catch {
            message = lockedKey != nil ? String(localized: "That passphrase didn\u{2019}t open it.") : (error as? PGP.Failure).flatMap { if case .refused(let text) = $0 { text } else { nil } }
                ?? String(localized: "That isn\u{2019}t a PGP key dumbmail can read.")
        }
    }
}

/// Create Key…: a new key for one of your addresses.
struct PGPCreateKeySheet: View {
    let onCreated: (PGPKeys.Entry) -> Void
    @State private var choice = ""
    @State private var working = false
    @State private var problem = ""
    @Environment(\.dismiss) private var dismiss

    /// Every identity's "Name <address>", across accounts.
    private var addresses: [(name: String, address: String)] {
        var seen: Set<String> = []
        return Accounts.all.flatMap { Identities.all(for: $0) }.compactMap { identity in
            let address = identity.address.lowercased()
            guard address.contains("@"), seen.insert(address).inserted else { return nil }
            return (identity.name, address)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create a PGP key").font(.headline)
            Picker("For:", selection: $choice) {
                ForEach(addresses, id: \.address) { Text($0.name.isEmpty ? $0.address : "\($0.name) <\($0.address)>").tag($0.address) }
            }
            .fixedSize()
            Text("A modern key: Ed25519 to sign, and both X25519 and post-quantum ML-KEM to encrypt to (apps that don\u{2019}t know ML-KEM use X25519). It doesn\u{2019}t expire; delete it here if you stop using it. Back it up by importing it into another app, or keep this Mac\u{2019}s Keychain backed up.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !problem.isEmpty { Text(problem).foregroundStyle(Brand.danger) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(choice.isEmpty || working)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { choice = addresses.first?.address ?? "" }
    }

    private func create() {
        guard let pick = addresses.first(where: { $0.address == choice }) else { return }
        working = true
        do {
            let key = try PGP.generateKey(name: pick.name, email: pick.address)
            let entry = try PGPKeys.addOwn(key)
            onCreated(entry)
            dismiss()
        } catch {
            problem = String(localized: "Couldn\u{2019}t make it: \(friendlyDescription(of: error))")
            working = false
        }
    }
}
