import SwiftUI
import Contacts

/// Who sent a message: their name, their other addresses, which address books they're in,
/// and how much mail you've exchanged, shown when the reader's From line is clicked.
///
/// Read fresh each time from what's already on this Mac: dumbmail's own address book
/// (PrivateAddressBook.swift), the Contacts app (if suggestions may use it), each signed-in account's downloaded Google or Microsoft contacts, your nicknames,
/// and the cached mail (from them anywhere; from you to them in Sent). Nothing is asked of a server.
nonisolated struct SenderDetails: Sendable, Equatable {
    /// Lowercased.
    var address: String
    /// The best name known: yours, then Contacts, then Google / Microsoft, then the message's own.
    var name: String
    /// Their other addresses in Contacts or Google / Microsoft, lowercased, without `address`.
    var otherAddresses: [String] = []
    var books: [Book] = []
    /// Accounts with any mail from or to them, in account order.
    var exchanges: [Exchange] = []
    /// The card in the Contacts app, for Open in Contacts.
    var contactID: String?
    /// Their entry in dumbmail's own address book.
    var privateID: UUID?
    /// One of your own accounts' or identities' addresses.
    var isYou = false

    /// Where they're written down.
    enum Book: Sendable, Hashable {
        /// dumbmail's own address book.
        case mine
        case macContacts
        /// An account's Google or Microsoft contacts; `saved` false for Google's "other contacts".
        case provider(account: UUID, provider: OAuthProvider, saved: Bool)
        case nickname(String)
    }

    /// One account's mail with them, as cached.
    struct Exchange: Sendable, Equatable {
        var account: UUID
        var fromThem: Int
        var lastFromThem: Date?
        var toThem: Int
        var lastToThem: Date?

        var isEmpty: Bool { fromThem == 0 && toThem == 0 }
    }

    /// One entry found in Contacts.
    struct MacContact: Sendable, Equatable {
        var id: String
        var name: String
        var addresses: [String]
    }

    /// One account's Google or Microsoft entry for the address.
    struct ProviderEntry: Sendable, Equatable {
        var account: UUID
        var provider: OAuthProvider
        var contact: ProviderContact
        var otherAddresses: [String]
    }

    /// Puts together what each place knows.
    static func assemble(address: String, shownName: String, privateContact: PrivateContact? = nil, macContact: MacContact?,
                         providerEntries: [ProviderEntry], nicknames: [Nickname],
                         exchanges: [Exchange], ownAddresses: Set<String>) -> SenderDetails {
        let address = address.lowercased()
        var details = SenderDetails(address: address, name: "")
        details.isYou = ownAddresses.contains(address)

        var others: [String] = []
        func addOthers(_ list: [String]) {
            for other in list.map({ $0.lowercased() }) where other != address && !others.contains(other) {
                others.append(other)
            }
        }
        if let privateContact {
            details.books.append(.mine)
            details.privateID = privateContact.id
            details.name = privateContact.name
            addOthers(privateContact.addresses)
        }
        if let macContact {
            details.books.append(.macContacts)
            details.contactID = macContact.id
            if details.name.isEmpty, !macContact.name.isEmpty { details.name = macContact.name }
            addOthers(macContact.addresses)
        }
        for entry in providerEntries {
            details.books.append(.provider(account: entry.account, provider: entry.provider, saved: entry.contact.saved))
            if details.name.isEmpty, entry.contact.saved, !entry.contact.name.isEmpty { details.name = entry.contact.name }
            addOthers(entry.otherAddresses)
        }
        for nickname in nicknames {
            let expanded = Nicknames.expand(nickname.name, using: nicknames)
            if Correspondent.addresses(inText: expanded).contains(address) {
                details.books.append(.nickname(nickname.name))
            }
        }
        if details.name.isEmpty {
            let shown = shownName.trimmingCharacters(in: .whitespaces)
            details.name = shown.lowercased() == address ? "" : shown
        }
        if details.name.isEmpty {
            details.name = providerEntries.lazy.map(\.contact.name).first { !$0.isEmpty } ?? ""
        }
        details.otherAddresses = others
        details.exchanges = exchanges.filter { !$0.isEmpty }
        return details
    }

    /// "Google Contacts (you@gmail.com)", "Contacts on this Mac", "Group “ann”".
    static func describe(_ book: Book, accountLabel: (UUID) -> String?) -> String {
        switch book {
        case .mine:
            return String(localized: "Your address book (on this Mac only)")
        case .macContacts:
            return String(localized: "Contacts on this Mac")
        case .provider(let account, let provider, let saved):
            let kind = switch (provider, saved) {
            case (.google, true): String(localized: "Google Contacts")
            case (.google, false): String(localized: "Google\u{2019}s other contacts")
            case (.microsoft, _): String(localized: "Outlook contacts")
            }
            return accountLabel(account).map { "\(kind) (\($0))" } ?? kind
        case .nickname(let name):
            return String(localized: "Group \u{201C}\(name)\u{201D}")
        }
    }

    /// "12 from them, the latest Oct 20, 2026. 3 from you, the latest Oct 18, 2026."
    static func describe(_ exchange: Exchange) -> String {
        func day(_ date: Date?) -> String? { date?.formatted(date: .abbreviated, time: .omitted) }
        let fromThem: String
        switch (exchange.fromThem, day(exchange.lastFromThem)) {
        case (0, _): fromThem = String(localized: "None from them.")
        case (let n, let latest?): fromThem = String(localized: "\(n) messages from them, the latest \(latest).")
        case (let n, nil): fromThem = String(localized: "\(n) messages from them.")
        }
        let fromYou: String
        switch (exchange.toThem, day(exchange.lastToThem)) {
        case (0, _): fromYou = String(localized: "None from you.")
        case (let n, let latest?): fromYou = String(localized: "\(n) messages from you, the latest \(latest).")
        case (let n, nil): fromYou = String(localized: "\(n) messages from you.")
        }
        return fromThem + " " + fromYou
    }
}

// MARK: - Looking them up

extension SenderDetails {
    /// Everything known about an address, read off the main thread.
    @MainActor
    static func load(address: String, shownName: String) async -> SenderDetails {
        let address = address.lowercased()
        let accounts = Accounts.all
        var own = Set(accounts.map { $0.address.lowercased() })
        for account in accounts {
            own.formUnion(Identities.all(for: account).map { $0.address.lowercased() })
        }
        let nicknames = Nicknames.all
        let privateContact = PrivateContacts.contact(for: address, in: PrivateContacts.all)
        let useContacts = MacContacts.isEnabled
        let useProviders = ProviderContacts.isEnabled
        let places = accounts.map { account in
            (id: account.id, provider: account.oauthProvider,
             sent: account.isTestServer || account.specialFolder(.sent) != nil ? account.sentFolder : nil)
        }
        return await Task.detached(priority: .userInitiated) { () -> SenderDetails in
            let contact = useContacts ? macContact(for: address) : nil
            var entries: [ProviderEntry] = []
            if useProviders {
                for place in places {
                    guard let provider = place.provider,
                          let found = MailStore.forAccount(place.id).providerContact(for: address) else { continue }
                    entries.append(ProviderEntry(account: place.id, provider: provider, contact: found.contact,
                                                 otherAddresses: found.otherAddresses))
                }
            }
            // Mail to or from any of their addresses counts.
            var everyAddress = [address]
            for other in (privateContact?.addresses ?? []) + (contact?.addresses ?? []) + entries.flatMap(\.otherAddresses) {
                let lower = other.lowercased()
                if !everyAddress.contains(lower), !own.contains(lower) { everyAddress.append(lower) }
            }
            let exchanges = places.map { place in
                MailStore.forAccount(place.id).exchanges(with: everyAddress, sentFolder: place.sent)
            }
            return assemble(address: address, shownName: shownName, privateContact: privateContact,
                            macContact: contact, providerEntries: entries,
                            nicknames: nicknames, exchanges: exchanges, ownAddresses: own)
        }.value
    }

    /// The Contacts card with this address, if permission was given (never asks here).
    nonisolated static func macContact(for address: String) -> MacContact? {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return nil }
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
        ]
        let predicate = CNContact.predicateForContacts(matchingEmailAddress: address)
        guard let contact = (try? CNContactStore().unifiedContacts(matching: predicate, keysToFetch: keys))?.first else {
            return nil
        }
        let name = CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName
        let addresses = contact.emailAddresses.map { ($0.value as String).trimmingCharacters(in: .whitespaces) }
        return MacContact(id: contact.identifier, name: name, addresses: addresses.filter { $0.contains("@") })
    }
}

// MARK: - The card

/// The popover from the reader's From line.
struct SenderDetailsView: View {
    let address: String
    let shownName: String
    /// Nil leaves the button out.
    var writeTo: ((String) -> Void)?
    var findMailFrom: ((String) -> Void)?
    /// Add to Address Book… for everyone the message names; nil when it names only the sender.
    var addPeople: (() -> Void)? = nil
    /// Make Nickname… (MakeNickname.swift), the sender ticked; nil leaves it out.
    var makeNickname: (() -> Void)? = nil
    let dismiss: () -> Void

    @State private var details: SenderDetails?
    /// dumbmail's own address book, so adding someone shows at once.
    @AppStorage(PrivateContacts.key) private var privateData = Data()

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s2 + 4) {
            if let details {
                content(details)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
        }
        .font(Brand.mono(.body))
        .padding(Brand.Space.s4)
        .frame(width: 400, alignment: .leading)
        .task(id: "\(address) \(privateData.hashValue)") {
            details = await SenderDetails.load(address: address, shownName: shownName)
        }
    }

    @ViewBuilder
    func content(_ details: SenderDetails) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !details.name.isEmpty {
                Text(details.name)
                    .font(Brand.mono(.title3, weight: .semibold))
            }
            Text(details.address)
                .foregroundStyle(details.name.isEmpty ? .primary : .secondary)
            if details.isYou {
                Text("This is you.")
                    .foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled)

        if !details.otherAddresses.isEmpty {
            section(details.otherAddresses.count == 1 ? String(localized: "Also") : String(localized: "Also at")) {
                ForEach(details.otherAddresses, id: \.self) { other in
                    Text(other)
                }
            }
        }

        section(String(localized: "Address books")) {
            if details.books.isEmpty {
                Text("None. Known only from your mail.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(details.books, id: \.self) { book in
                    Text(SenderDetails.describe(book, accountLabel: accountLabel))
                }
            }
        }

        section("Mail on this Mac") {
            if details.exchanges.isEmpty {
                Text("None cached.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(details.exchanges, id: \.account) { exchange in
                    VStack(alignment: .leading, spacing: 1) {
                        if Accounts.all.count > 1, let label = accountLabel(exchange.account) {
                            Text(label)
                                .foregroundStyle(.secondary)
                        }
                        Text(SenderDetails.describe(exchange))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }

        VStack(alignment: .leading, spacing: Brand.Space.s2) {
            HStack(spacing: Brand.Space.s2) {
                if let writeTo, !details.isYou {
                    Button("New Message") { dismiss(); writeTo(details.address) }
                        .help("Write to \(details.address)")
                }
                if let findMailFrom {
                    Button("Find Their Mail") { dismiss(); findMailFrom(details.address) }
                        .help("Search for mail from \(details.address)")
                }
            }
            HStack(spacing: Brand.Space.s2) {
                if let id = details.privateID {
                    Button("Show in Address Book") { dismiss(); showInAddressBook(id) }
                        .help("Open the Address Book window at their entry (⌥⌘A)")
                } else if !details.isYou {
                    Button("Add to Address Book") { add(details) }
                        .help("Keep \(details.address) in dumbmail's own address book, on this Mac only")
                }
                Button("Copy Address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(details.address, forType: .string)
                    dismiss()
                }
                if let id = details.contactID, let url = URL(string: "addressbook://" + id) {
                    Button("Open in Contacts") { dismiss(); NSWorkspace.shared.open(url) }
                        .help("Show their card in the Contacts app")
                }
            }
            HStack(spacing: Brand.Space.s4) {
                if let makeNickname, !details.isYou {
                    Button("Make Group…") { dismiss(); makeNickname() }
                        .buttonStyle(.link)
                        .help("A short name to type in To or Cc for \(details.address) (and anyone else in this message)")
                }
                if let addPeople {
                    Button("Add Others in This Message…") { dismiss(); addPeople() }
                        .buttonStyle(.link)
                        .help("Choose who in To and Cc to add to your address book")
                }
            }
        }
        .controlSize(.small)
        .font(Brand.mono(.callout))
    }

    func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Brand.mono(.callout, weight: .semibold))
                .foregroundStyle(Brand.inkMuted)
            content()
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .combine)
    }

    /// Adds them to dumbmail's own address book and shows the entry, to edit if wanted.
    func add(_ details: SenderDetails) {
        let added = PrivateContacts.adding([EmailAddress(name: details.name, address: details.address)],
                                           to: PrivateContacts.decode(privateData))
        privateData = PrivateContacts.encode(added.list)
        ForgottenAddresses.remember(details.address)
        if let id = added.ids.first {
            dismiss()
            showInAddressBook(id)
        }
    }

    func showInAddressBook(_ id: UUID) {
        MainWindowLink.shared.showAddressBook?(id)
    }

    func accountLabel(_ id: UUID) -> String? {
        Accounts.all.first { $0.id == id }?.label
    }
}
