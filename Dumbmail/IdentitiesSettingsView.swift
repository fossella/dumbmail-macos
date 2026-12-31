import SwiftUI

// MARK: - Identities

/// Settings ▸ Identities: for each account, the names and addresses it sends as (its own first),
/// each with a signature, a Reply-To, and where replies go. Changes are kept as they're made.
struct IdentitiesSettingsView: View {
    /// Which signature the Signature field shows: the rich one (true) or the plain one.
    @State private var showsRichSignature = false
    /// Bumped when the rich signature is replaced from outside its editor, so it shows the new one.
    @State private var richSignatureRevision = 0
    @State private var signatureController = RichTextController()
    @State private var accounts = Accounts.all
    @State private var accountID = Accounts.currentID
    @State private var identities: [Identity] = []
    @State private var selection: UUID?
    /// The account whose identities are in `identities` (saving waits until they're loaded).
    @State private var loadedFor: UUID?

    private let fieldWidth: CGFloat = 320
    @Environment(RetroFocus.self) private var focus: RetroFocus?

    private var account: AccountSettings? { accounts.first { $0.id == accountID } }

    var body: some View {
        // Three levels, each headed: the account, the identities it sends as, and the one chosen.
        VStack(alignment: .leading, spacing: 14) {
            if accounts.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    RetroHeading(Text("Account"))
                    RetroPicker(selection: $accountID, options: accounts.map { ($0.id, $0.label) }, usesUpDown: true)
                        .help("Whose identities to show: each account has its own (\u{2191} \u{2193} to change)")
                }
                .environment(\.retroSection, -1)
            }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    RetroHeading(Text("Sends As"))
                    identityList
                }
                VStack(alignment: .leading, spacing: 8) {
                    RetroHeading(Text("Identity"))
                    editor
                }
                .environment(\.retroSection, 1)
            }
        }
        .padding(28)
        .frame(width: 820, alignment: .topLeading)
        .onAppear { load() }
        .onChange(of: accountID) { _, _ in load() }
        .onChange(of: selection) { _, _ in showDefaultSignature() }
        .onChange(of: identities) { _, list in
            if let loadedFor, loadedFor == accountID { Identities.save(list, for: loadedFor) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .accountListDidChange)) { _ in
            accounts = Accounts.all
            if !accounts.contains(where: { $0.id == accountID }) { accountID = Accounts.currentID }
            load()
        }
    }

    func load() {
        guard let account else { return }
        identities = Identities.all(for: account)
        loadedFor = account.id
        if !identities.contains(where: { $0.id == selection }) { selection = identities.first?.id }
        showDefaultSignature()
    }

    /// The signature an identity's messages start with: rich if its new messages are rich.
    func showDefaultSignature() {
        showsRichSignature = identities.first { $0.id == selection }?.richByDefault ?? false
    }

    // MARK: List

    var identityList: some View {
        VStack(alignment: .leading, spacing: 8) {
            RetroList(id: "identities", items: identities, chosen: selection,
                      choose: { selection = $0 }, minHeight: 300) { identity in
                VStack(alignment: .leading, spacing: 2) {
                    Text(identity.name.isEmpty ? String(localized: "No name") : identity.name)
                        .lineLimit(1)
                    Text(identity.address.isEmpty ? String(localized: "No address yet") : identity.address)
                        .font(Brand.mono(.caption))
                        .opacity(0.75)
                        .lineLimit(1)
                    // The account's own name and address, as opposed to the others it sends as.
                    if identity.id == accountID {
                        Text("The account\u{2019}s own")
                            .font(Brand.mono(.caption, italic: true))
                            .opacity(0.75)
                    }
                }
            }
            HStack(spacing: 8) {
                RetroButton("+ Add Identity", id: "identity.add") { add() }
                    .help("Add a name and address this account sends as")
                RetroButton("\u{2212} Remove", id: "identity.remove") { remove() }
                    .help(selection == accountID ? "The account's own identity can't be removed" : "Remove the selected identity")
                    .disabled(selection == nil || selection == accountID)
            }
        }
        .frame(width: 240)
    }

    func add() {
        let new = Identity(name: account?.displayName ?? "", address: "")
        identities.append(new)
        selection = new.id
        // Straight to its name.
        DispatchQueue.main.async { focus?.current = "identity.name" }
    }

    func remove() {
        guard let selection, selection != accountID else { return }
        identities.removeAll { $0.id == selection }
        self.selection = identities.first?.id
    }

    // MARK: Editor

    /// The identity with this id, read and written in place (safe if it's removed meanwhile).
    func binding(_ id: UUID) -> Binding<Identity> {
        Binding(
            get: { identities.first { $0.id == id } ?? Identity(id: id) },
            set: { new in
                if let index = identities.firstIndex(where: { $0.id == id }) { identities[index] = new }
            }
        )
    }

    @ViewBuilder
    var editor: some View {
        if let selection, identities.contains(where: { $0.id == selection }) {
            form(binding(selection), isOwn: selection == accountID)
        } else {
            Text("Choose an identity, or add one with +.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    /// S/MIME (SMIME.swift): the certificate found for the address, and the defaults for Compose.
    func smimeSection(_ identity: Binding<Identity>) -> some View {
        let address = identity.wrappedValue.address
        let signer = address.contains("@") ? SMIME.signingIdentity(for: address) : nil
        let certificate = signer.flatMap(SMIME.certificate(of:))
        return VStack(alignment: .leading, spacing: 4) {
            if let certificate {
                let name = SecCertificateCopySubjectSummary(certificate) as String? ?? address
                let shown = SMIME.expiry(certificate).map { String(localized: "\(name) \u{00B7} valid until \($0.formatted(date: .abbreviated, time: .omitted))") } ?? name
                Label(shown, systemImage: "checkmark.seal")
                RetroToggle("Sign messages", isOn: Binding(get: { identity.wrappedValue.smimeSign ?? false },
                                                      set: { identity.wrappedValue.smimeSign = $0 }), id: "smime.sign")
                RetroToggle("Encrypt when every recipient has a certificate", isOn: Binding(get: { identity.wrappedValue.smimeEncrypt ?? false },
                                                                                      set: { identity.wrappedValue.smimeEncrypt = $0 }))
                Text("Defaults for new messages; Compose\u{2019}s Sign and Encrypt buttons change them for one message. People\u{2019}s certificates come from signed mail they send you (or your Keychain).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: fieldWidth + 100, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(address.contains("@")
                     ? String(localized: "No S/MIME certificate for \(address) in your Keychain. With one (from your workplace, or a certificate authority; some are free for personal mail), dumbmail can sign and encrypt. Add it by double-clicking its .p12 file.")
                     : String(localized: "Fill in the address first."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: fieldWidth + 100, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// PGP (PGPSend.swift): the key found for the address, the defaults for Compose, Autocrypt,
    /// and which to use when there's an S/MIME certificate too.
    func pgpSection(_ identity: Binding<Identity>) -> some View {
        let address = identity.wrappedValue.address
        let key = address.contains("@") ? PGPKeys.own.filter { $0.emails.contains(address.lowercased()) }.max { $0.created < $1.created } : nil
        let hasCertificate = address.contains("@") && SMIME.signingIdentity(for: address) != nil
        return VStack(alignment: .leading, spacing: 4) {
            if let key {
                Label("Key \(PGP.spaced(String(key.fingerprint.suffix(16)))) \u{00B7} made \(key.created.formatted(date: .abbreviated, time: .omitted))",
                      systemImage: "key")
                RetroToggle("Sign messages", isOn: Binding(get: { identity.wrappedValue.pgpSign ?? false },
                                                      set: { identity.wrappedValue.pgpSign = $0 }), id: "pgp.sign")
                RetroToggle("Encrypt when every recipient has a key", isOn: Binding(get: { identity.wrappedValue.pgpEncrypt ?? false },
                                                                              set: { identity.wrappedValue.pgpEncrypt = $0 }))
                RetroToggle("Include my public key in messages (Autocrypt)", isOn: Binding(get: { identity.wrappedValue.sendsAutocrypt },
                                                                                     set: { identity.wrappedValue.autocrypt = $0 }))
                    .help("A header carrying your public key, so people's mail apps can encrypt to you and check your signatures")
                RetroToggle("Put the key's fingerprint under my signature", isOn: Binding(get: { identity.wrappedValue.showsKeyInfo ?? false },
                                                                                       set: { identity.wrappedValue.showsKeyInfo = $0 }))
                    .help("A \u{201C}PGP key: \u{2026}\u{201D} line after your signature, so people can check that the key they have is yours")
                if hasCertificate {
                    RetroPicker("With an S/MIME certificate too, use", selection: Binding(get: { identity.wrappedValue.prefersPGP ?? false },
                                                                                           set: { identity.wrappedValue.prefersPGP = $0 }),
                                options: [(false, "S/MIME"), (true, "PGP")])
                }
                Text(hasCertificate
                     ? String(localized: "Defaults for new messages; Compose\u{2019}s Sign and Encrypt buttons change them for one message, and it switches to whichever every recipient can receive. People\u{2019}s keys come from their mail (Autocrypt, an attached key), their domain (Web Key Directory), or Settings \u{25B8} Privacy.")
                     : String(localized: "Defaults for new messages; Compose\u{2019}s Sign and Encrypt buttons change them for one message. People\u{2019}s keys come from their mail (Autocrypt, an attached key), their domain (Web Key Directory), or Settings \u{25B8} Privacy."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: fieldWidth + 100, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(address.contains("@")
                     ? String(localized: "No PGP key for \(address). Make or import one in Settings \u{25B8} Privacy \u{25B8} PGP.")
                     : String(localized: "Fill in the address first."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: fieldWidth + 100, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func form(_ identity: Binding<Identity>, isOwn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 14) {
                GridRow {
                    Text("Name:").gridColumnAlignment(.trailing)
                    if isOwn {
                        Text(identity.wrappedValue.name.isEmpty ? "None" : identity.wrappedValue.name)
                            .foregroundStyle(.secondary)
                    } else {
                        RetroTextField(text: identity.name, prompt: "Your Name", id: "identity.name")
                            .frame(width: fieldWidth)
                    }
                }
                GridRow {
                    Text("Email address:")
                    if isOwn {
                        Text(identity.wrappedValue.address)
                            .foregroundStyle(.secondary)
                    } else {
                        RetroTextField(text: identity.address, prompt: "you@example.com")
                            .frame(width: fieldWidth)
                    }
                }
                if isOwn {
                    GridRow {
                        Text("")
                        Text("The account's own name and address. Change them in Accounts.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text("Reply-To:")
                    RetroTextField(text: identity.replyTo, prompt: "Optional: where replies should go")
                        .frame(width: fieldWidth)
                }
                GridRow {
                    Text("Replies go:")
                    RetroPicker(selection: identity.placement, options: SignaturePlacement.allCases.map { ($0, $0.label) })
                    .help("Where your reply and its signature go")
                }
                GridRow {
                    Text("New messages:")
                    RetroPicker(selection: Binding(get: { identity.wrappedValue.richByDefault ?? false },
                                                   set: { identity.wrappedValue.richByDefault = $0 }),
                                options: [(false, String(localized: "Plain text")), (true, String(localized: "Rich text"))])
                    .help("How new messages from this identity start. Compose\u{2019}s Rich Text button changes it for one message.")
                }
                GridRow(alignment: .top) {
                    Text("Signature:")
                    VStack(alignment: .leading, spacing: 6) {
                        RetroPicker(selection: $showsRichSignature,
                                    options: [(false, String(localized: "Plain Text")), (true, String(localized: "Rich Text"))])
                        .help("Each identity can have both: plain text messages get the plain one, rich text messages the rich one")
                        if showsRichSignature {
                            richSignatureField(identity)
                        } else {
                            RetroTextEditor(text: identity.signature, id: "signature.plain")
                                .frame(width: fieldWidth + 100, height: 120)
                        }
                        Text(showsRichSignature
                             ? "For rich text messages. Without one, they get the plain signature."
                             : String(localized: "For plain text messages, and rich text ones when there's no rich signature. It goes under a \u{201C}-- \u{201D} line, which tells mail apps it's a signature. Changing From in a message swaps it for that identity's."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: fieldWidth + 100, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                GridRow(alignment: .top) {
                    Text("Quotes:")
                    VStack(alignment: .leading, spacing: 6) {
                        RetroTextEditor(text: Binding(get: { identity.wrappedValue.quotes ?? "" },
                                                      set: { identity.wrappedValue.quotes = $0.isEmpty ? nil : $0 }),
                                        id: "signature.quotes")
                            .frame(width: fieldWidth + 100, height: 120)
                        let count = identity.wrappedValue.quoteList.count
                        Text(count == 0
                             ? String(localized: "Optional. Quotes to end your signature with, a different one in each message, as in a fortune file: put a line with just % between them.")
                             : String(localized: "\(count) quotes. One goes at the end of your signature in each message, plain or rich; a line with just % goes between them."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: fieldWidth + 100, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                GridRow(alignment: .top) {
                    Text("S/MIME:")
                    smimeSection(identity)
                }
                GridRow(alignment: .top) {
                    Text("PGP:")
                    pgpSection(identity)
                }
            }
            if !isOwn, let note = serverNote {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !isOwn, !identity.wrappedValue.address.isEmpty, !identity.wrappedValue.address.contains("@") {
                Text("That doesn't look like an email address yet.")
                    .font(.callout)
                    .foregroundStyle(Brand.danger)
            }
        }
    }

    /// The rich signature, edited in place with the formatting bar (⌘B, ⌘I, ⌘U, ⌘K work too).
    /// Emptying it goes back to none.
    func richSignatureField(_ identity: Binding<Identity>) -> some View {
        let text = Binding<NSAttributedString>(
            get: { identity.wrappedValue.richSignature.flatMap(RichMail.fromOurHTML) ?? NSAttributedString() },
            set: { new in
                let isEmpty = new.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                identity.wrappedValue.richSignature = isEmpty ? nil : RichMail.html(from: new)
                focus?.changed(nil, autosaves: true, delay: .milliseconds(700))
            }
        )
        let isEmpty = identity.wrappedValue.richSignature == nil
        let plain = identity.wrappedValue.signature
        return VStack(alignment: .leading, spacing: 4) {
            RichFormatBar(controller: signatureController)
            RichEditorView(text: text, controller: signatureController)
                .id("\(identity.wrappedValue.id)-\(richSignatureRevision)")
                .frame(width: fieldWidth + 100, height: 120)
                .background(Brand.paperSunken)
                .overlay {
                    let hasCursor = focus?.current == "signature.rich"
                    Rectangle().stroke(hasCursor ? Brand.amberInk : Brand.rule, lineWidth: hasCursor ? 2 : 1)
                }
                // A stop like the plain one: the cursor arriving puts the keyboard in it.
                .retroStop("signature.rich", kind: .multiline)
                .onChange(of: focus?.current == "signature.rich") { _, on in
                    if on, let view = signatureController.textView { view.window?.makeFirstResponder(view) }
                }
                .onAppear {
                    DispatchQueue.main.async { focus?.claim(signatureController.textView, for: "signature.rich") }
                }
                .overlay(alignment: .topLeading) {
                    if isEmpty {
                        Text("No rich signature")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
            if isEmpty, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                RetroButton("Copy Plain Signature") {
                    identity.wrappedValue.richSignature = RichMail.html(from: RichText(plain: plain).text)
                    richSignatureRevision += 1
                }
                .help("Start from the plain signature, then format it")
            }
        }
    }

    /// What the account's server needs before it will send as another address.
    var serverNote: String? {
        guard let account else { return nil }
        let host = account.smtpHost.lowercased()
        if host.hasSuffix("gmail.com") || host.hasSuffix("googlemail.com") {
            return String(localized: "Gmail sends as another address only after it's been added in Gmail's settings, under Accounts ▸ Send mail as. Until then, Gmail puts \(account.address) in From instead.")
        }
        if host.contains("office365") || host.contains("outlook") {
            return String(localized: "Outlook and Microsoft 365 send as another address only if it's an alias of this mailbox or you've been given Send As permission for it. Otherwise the message comes back with an error.")
        }
        return String(localized: "The mail server has to allow sending as this address (most allow your own aliases). Mail goes out through \(account.label)'s server either way.")
    }
}

// MARK: - Nicknames

/// Settings ▸ Nicknames: short names that stand for one or more addresses in To and Cc.
/// Changes are kept as they're made.
struct NicknamesSettingsView: View {
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @State private var nicknames = Nicknames.all
    @State private var selection: UUID?

    private let fieldWidth: CGFloat = 420

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            nicknameList
            editor
                .environment(\.retroSection, 1)
        }
        .padding(28)
        .frame(width: 820, alignment: .topLeading)
        .onAppear { if selection == nil { selection = nicknames.first?.id } }
        .onChange(of: nicknames) { _, list in Nicknames.save(list) }
        // Make Nickname… (MakeNickname.swift) saved one while this was open.
        .onReceive(NotificationCenter.default.publisher(for: .nicknamesDidChange)) { _ in
            let saved = Nicknames.all
            if saved != nicknames { nicknames = saved }
        }
    }

    var nicknameList: some View {
        VStack(alignment: .leading, spacing: 8) {
            RetroList(id: "groups", items: nicknames, chosen: selection,
                      choose: { selection = $0 }, minHeight: 360) { nickname in
                VStack(alignment: .leading, spacing: 2) {
                    Text(nickname.name.isEmpty ? String(localized: "New group") : nickname.name)
                        .lineLimit(1)
                    Text(nickname.addresses.isEmpty ? String(localized: "No addresses yet") : nickname.summary)
                        .font(Brand.mono(.caption))
                        .opacity(0.75)
                        .lineLimit(1)
                }
            }
            HStack(spacing: 8) {
                RetroButton("+ Add Group", id: "group.add") { add() }
                    .help("Add a group")
                RetroButton("\u{2212} Remove", id: "group.remove") { remove() }
                    .help("Remove the selected group")
                    .disabled(selection == nil)
            }
        }
        .frame(width: 240)
    }

    func add() {
        let new = Nickname(name: "", addresses: "")
        nicknames.append(new)
        selection = new.id
        // Straight to its name.
        DispatchQueue.main.async { focus?.current = "group.name" }
    }

    func remove() {
        guard let selection else { return }
        nicknames.removeAll { $0.id == selection }
        self.selection = nicknames.first?.id
    }

    func binding(_ id: UUID) -> Binding<Nickname> {
        Binding(
            get: { nicknames.first { $0.id == id } ?? Nickname(id: id, name: "", addresses: "") },
            set: { new in
                if let index = nicknames.firstIndex(where: { $0.id == id }) { nicknames[index] = new }
            }
        )
    }

    @ViewBuilder
    var editor: some View {
        if let selection, nicknames.contains(where: { $0.id == selection }) {
            form(binding(selection))
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("A group is a short name for one or more addresses: type it in To or Cc and it becomes them.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Add one with +.")
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    func form(_ nickname: Binding<Nickname>) -> some View {
        let name = Binding(
            get: { nickname.wrappedValue.name },
            set: { nickname.wrappedValue.name = Nicknames.cleanName($0) }
        )
        let isTaken = !nickname.wrappedValue.name.isEmpty && nicknames.contains {
            $0.id != nickname.wrappedValue.id && $0.name.lowercased() == nickname.wrappedValue.name.lowercased()
        }
        return VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 14) {
                GridRow {
                    Text("Group name:").gridColumnAlignment(.trailing)
                    RetroTextField(text: name, prompt: "family", id: "group.name")
                        .frame(width: 200)
                }
                GridRow(alignment: .top) {
                    Text("Addresses:")
                    RetroTextEditor(text: nickname.addresses, id: "group.addresses")
                        .frame(width: fieldWidth, height: 90)
                        .help("Ann Lee <ann@example.com>, bob@example.com")
                }
            }
            if isTaken {
                Text("Another group already has that name; the first one is used.")
                    .font(.callout)
                    .foregroundStyle(Brand.danger)
            }
            Text("Separate addresses with commas. A group can include other groups. Letters, numbers, and . _ - only in the group name, so it can't be mistaken for an address.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: fieldWidth + 90, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
