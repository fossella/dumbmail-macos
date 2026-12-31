import SwiftUI
import Contacts

/// Address suggestions for To and Cc: your nicknames first, then everyone you've written to or
/// heard from (in any account), plus the Mac's Contacts app (which also brings in the Google,
/// Outlook/Exchange, and iCloud address books turned on in System Settings → Internet Accounts)
/// the address books of accounts signed in with Google or Microsoft (ProviderContacts.swift),
/// and dumbmail's own address book (PrivateAddressBook.swift), whose names win.
///
/// Only people you've written to or who are in an address book (Contacts, Google's or
/// Microsoft's, Google's "other contacts", or yours) are suggested: someone who has only ever
/// written to you isn't (since October 26). Ranked by how much you write to someone (from the
/// account you're sending from counting double), how recently, and whether they're in Contacts.
/// Google's "other contacts" (people written to but never saved) count for a little, and give a
/// name where mail didn't. A suggestion can be forgotten (⇧⌫ or its ⓧ).
nonisolated struct AddressBook: Sendable {
    var correspondents: [Correspondent] = []
    /// From the Contacts app, and signed-in accounts' Google or Microsoft contacts.
    var contacts: [EmailAddress] = []
    /// Google's "other contacts".
    var otherContacts: [EmailAddress] = []
    /// Your own accounts' addresses, never suggested.
    var ownAddresses: Set<String> = []
    /// Suggestions turned down with "forget".
    var forgotten: Set<String> = []
    /// Settings ▸ Nicknames.
    var nicknames: [Nickname] = []

    static let empty = AddressBook()

    /// Up to `limit` suggestions for what's being typed (the text after the last comma).
    func suggestions(for fragment: String, from account: UUID, excluding entered: Set<String> = [],
                     limit: Int = 6, now: Date = .now) -> [AddressSuggestion] {
        let query = fragment.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }

        let nicknameSuggestions = Nicknames.matches(query, in: nicknames).map { nickname in
            AddressSuggestion(name: nickname.name, address: nickname.summary, source: .nickname,
                              expansion: Nicknames.expand(nickname.name, using: nicknames))
        }

        struct Person {
            var name = ""
            var nameFromContacts = false
            var inContacts = false
            var inOtherContacts = false
            var sent = 0.0
            var received = 0.0
            var lastUsed = Date.distantPast
        }
        var people: [String: Person] = [:]
        for entry in correspondents {
            let address = entry.address.lowercased()
            var person = people[address] ?? Person()
            let weight = entry.account == account ? 2.0 : 1.0
            person.sent += Double(entry.sentCount) * weight
            person.received += Double(entry.receivedCount) * weight
            if entry.lastUsed > person.lastUsed {
                person.lastUsed = entry.lastUsed
                if !person.nameFromContacts, !entry.name.isEmpty { person.name = entry.name }
            } else if person.name.isEmpty {
                person.name = entry.name
            }
            people[address] = person
        }
        for other in otherContacts {
            let address = other.address.lowercased()
            var person = people[address] ?? Person()
            person.inOtherContacts = true
            if person.name.isEmpty { person.name = other.name }
            people[address] = person
        }
        for contact in contacts {
            let address = contact.address.lowercased()
            var person = people[address] ?? Person()
            person.inContacts = true
            if !contact.name.isEmpty {
                person.name = contact.name
                person.nameFromContacts = true
            }
            people[address] = person
        }

        var scored: [(AddressSuggestion, Double)] = []
        for (address, person) in people {
            guard !ownAddresses.contains(address), !forgotten.contains(address), !entered.contains(address) else { continue }
            // Someone who has only ever written to you, and isn't in an address book.
            if person.sent == 0, !person.inContacts, !person.inOtherContacts { continue }
            // Google remembers who you've written to, sometimes a noreply@ you replied to by mistake.
            if person.sent == 0, !person.inContacts, Self.isAutomated(address) { continue }
            // An address a mailing program made up (a bounce or tracking address, say).
            if !person.inContacts, Self.isMachineMade(address) { continue }
            let match = Self.matchStrength(query: query, name: person.name, address: address)
            guard match > 0 else { continue }
            let days = max(0, now.timeIntervalSince(person.lastUsed) / 86_400)
            let recency = person.lastUsed == .distantPast ? 0 : 8 * pow(0.5, days / 60)
            let score = match * 10
                + person.sent * 4 + min(person.received, 20) * 0.5
                + recency
                + (person.inContacts ? 6 : person.inOtherContacts ? 2 : 0)
            let source: AddressSuggestion.Source = person.inContacts
                ? (person.sent + person.received > 0 ? .both : .contacts) : .mail
            scored.append((AddressSuggestion(name: person.name == address ? "" : person.name,
                                             address: address, source: source), score))
        }
        let ranked = scored
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.address < $1.0.address }
            .map { $0.0 }
        return Array((nicknameSuggestions + ranked).prefix(limit))
    }

    /// How well typed text fits a person: 3 for the start of the address or the whole name,
    /// 2 for the start of a word in the name (or every typed word starting a name word),
    /// 1.5 for a piece of the address ("smith" in jane.smith@…), 1 for the domain; 0 for none.
    static func matchStrength(query: String, name: String, address: String) -> Double {
        let lowerName = name.lowercased()
        if address.hasPrefix(query) || (!lowerName.isEmpty && lowerName.hasPrefix(query)) { return 3 }
        let nameWords = lowerName.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "." || $0 == "-" || $0 == "'" })
        let queryWords = query.split(separator: " ")
        if queryWords.count > 1,
           queryWords.allSatisfy({ word in nameWords.contains { $0.hasPrefix(word) } }) { return 2 }
        if nameWords.contains(where: { $0.hasPrefix(query) }) { return 2 }
        let parts = address.split(separator: "@")
        let local = parts.first.map(String.init) ?? ""
        if local.split(whereSeparator: { ".-_+".contains($0) }).contains(where: { $0.hasPrefix(query) }) { return 1.5 }
        if parts.count > 1, parts[1].hasPrefix(query) { return 1 }
        return 0
    }

    // MARK: - Editing the field

    /// Splits a To/Cc field into what's already entered and the address being typed (after
    /// the last comma that isn't inside quotes).
    static func split(_ field: String) -> (entered: String, fragment: String) {
        var inQuotes = false
        var lastComma: String.Index?
        for index in field.indices {
            let character = field[index]
            if character == "\"" { inQuotes.toggle() }
            if character == ",", !inQuotes { lastComma = index }
        }
        guard let lastComma else { return ("", field) }
        let after = field.index(after: lastComma)
        return (String(field[..<after]), String(field[after...]))
    }

    /// The field with the typed fragment replaced by the chosen address (or a nickname's
    /// addresses), ready for the next.
    static func accepting(_ suggestion: AddressSuggestion, in field: String) -> String {
        let entered = split(field).entered
        let lead = entered.isEmpty ? "" : entered + " "
        return lead + suggestion.formatted + ", "
    }

    /// What a keystroke at the end of the field becomes when it was meant to separate addresses:
    /// a semicolon, or a space after a whole address ("ann@x.com" or "Ann <ann@x.com>"), turns
    /// into ", " so you see the list the way it's kept. Nil when the keystroke stays as typed.
    static func separating(_ old: String, _ new: String) -> String? {
        guard new.count == old.count + 1, new.hasPrefix(old), let typed = new.last,
              typed == " " || typed == ";" else { return nil }
        let fragment = split(old).fragment.trimmingCharacters(in: .whitespaces)
        let isOpen = fragment.filter { $0 == "\"" }.count % 2 == 1
            || (fragment.contains("<") && !fragment.hasSuffix(">"))   // mid-name or mid-<address>
        guard !fragment.isEmpty, !isOpen else { return nil }
        let isWhole = PrivateContacts.isAddress(fragment)
            || (fragment.hasSuffix(">") && PrivateContacts.isAddress(MessageComposer.parseAddress(fragment).address))
        guard typed == ";" || isWhole else { return nil }
        return old.trimmingCharacters(in: .whitespaces) + ", "
    }

    /// The field with other ways of listing addresses made into commas, for when you leave it:
    /// semicolons and line breaks (outside quotes and <>), and bare addresses with only spaces
    /// between them ("ann@x.com bob@y.org; cy@z.io" → "ann@x.com, bob@y.org, cy@z.io").
    /// Unchanged when it was already a comma list.
    static func tidied(_ field: String) -> String {
        var commas = ""
        var inQuotes = false
        var inAngles = false
        for character in field {
            if character == "\"" { inQuotes.toggle() }
            if !inQuotes, character == "<" { inAngles = true }
            if !inQuotes, character == ">" { inAngles = false }
            let separates = character == ";" || character.isNewline
            commas.append(separates && !inQuotes && !inAngles ? "," : character)
        }
        var entries: [String] = []
        for entry in MessageComposer.splitAddressList(commas) {
            let words = entry.split(whereSeparator: \.isWhitespace).map(String.init)
            if words.count > 1, words.allSatisfy(PrivateContacts.isAddress) {
                entries += words
            } else {
                entries.append(entry)
            }
        }
        return entries == MessageComposer.splitAddressList(field) ? field : entries.joined(separator: ", ")
    }

    /// The addresses already in a field, lowercased.
    static func enteredAddresses(in field: String) -> Set<String> {
        Set(MessageComposer.addresses(in: split(field).entered).map { $0.lowercased() })
    }

}

/// A name and an address.
nonisolated struct EmailAddress: Sendable, Hashable {
    var name: String
    var address: String
}

/// Someone an account has corresponded with, as kept in its cache (`correspondents`).
nonisolated struct Correspondent: Sendable {
    let address: String
    let name: String
    let sentCount: Int
    let receivedCount: Int
    let lastUsed: Date
    let account: UUID

    /// The addresses in a line of names and addresses ("Ann Lee ann@x.com Bob bob@y.org").
    static func addresses(inText text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "<" || $0 == ">" || $0 == ";" })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'()")).lowercased() }
            .filter { word in
                let parts = word.split(separator: "@")
                return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".")
            }
    }
}

/// One suggestion in the list under To or Cc: a person, or one of your nicknames.
nonisolated struct AddressSuggestion: Identifiable, Sendable, Equatable {
    enum Source: Sendable { case mail, contacts, both, nickname }

    let name: String
    /// For a nickname, what it stands for in short ("ann@x.com", "4 addresses").
    let address: String
    let source: Source
    /// For a nickname: the addresses it puts in the field.
    var expansion: String? = nil

    var id: String { source == .nickname ? "nickname:" + name : address }
    var formatted: String { expansion ?? AddressBook.formatted(name: name, address: address) }
}

/// Suggestions turned down with "forget", for every account (kept in the app's preferences).
nonisolated enum ForgottenAddresses {
    static let key = "forgottenAddresses"

    static var all: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func forget(_ address: String) {
        var list = all
        list.insert(address.lowercased())
        UserDefaults.standard.set(Array(list).sorted(), forKey: key)
    }

    /// Suggested again (the Address Book, or added to your address book).
    static func remember(_ address: String) {
        var list = all
        guard list.remove(address.lowercased()) != nil else { return }
        UserDefaults.standard.set(Array(list).sorted(), forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// MARK: - The Contacts app

/// The Mac's Contacts (and the accounts synced into it): everyone with an email address.
/// Read once permission is given, kept in memory, and read again when Contacts changes.
@MainActor
final class MacContacts {
    static let shared = MacContacts()

    private(set) var entries: [EmailAddress] = []
    private var loaded = false
    private var observer: (any NSObjectProtocol)?

    /// Whether suggestions may use Contacts (Settings → General).
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "suggestFromContacts") as? Bool ?? true
    }

    static var status: CNAuthorizationStatus {
        CNContactStore.authorizationStatus(for: .contacts)
    }

    /// The Contacts addresses, asking macOS for permission the first time (only if the
    /// setting is on). Empty if it's off or permission was refused.
    func load() async -> [EmailAddress] {
        guard Self.isEnabled else { return [] }
        if loaded { return entries }
        if Self.status == .notDetermined {
            let granted = (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
            guard granted else { return [] }
        }
        guard Self.status == .authorized else { return [] }
        entries = await Self.readAll()
        loaded = true
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacContacts.shared.loaded = false }
            }
        }
        return entries
    }

    /// Reads every contact's name and email addresses, off the main thread.
    nonisolated static func readAll() async -> [EmailAddress] {
        await Task.detached(priority: .userInitiated) { () -> [EmailAddress] in
            let store = CNContactStore()
            let keys: [CNKeyDescriptor] = [
                CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                CNContactEmailAddressesKey as CNKeyDescriptor,
                CNContactOrganizationNameKey as CNKeyDescriptor,
            ]
            let request = CNContactFetchRequest(keysToFetch: keys)
            var found: [EmailAddress] = []
            try? store.enumerateContacts(with: request) { contact, _ in
                let name = CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName
                for email in contact.emailAddresses {
                    let address = (email.value as String).trimmingCharacters(in: .whitespaces)
                    if address.contains("@") { found.append(EmailAddress(name: name, address: address)) }
                }
            }
            return found
        }.value
    }
}

extension AddressBook {
    /// Everything suggestions draw on right now: every account's correspondents (filled in
    /// from cached mail the first time), Contacts, Google and Microsoft contacts, your own addresses (every identity's),
    /// forgotten ones, and nicknames.
    @MainActor
    static func current() async -> AddressBook {
        let accounts = Accounts.all
        var own = Set(accounts.map { $0.address.lowercased() })
        for account in accounts {
            own.formUnion(Identities.all(for: account).map { $0.address.lowercased() })
        }
        var people: [Correspondent] = []
        for account in accounts {
            let store = MailStore.forAccount(account.id)
            let sent = account.isTestServer || account.specialFolder(.sent) != nil ? account.sentFolder : nil
            store.backfillCorrespondentsIfNeeded(sentFolder: sent, ownAddresses: own)
            people += store.correspondents()
        }
        var contacts = await MacContacts.shared.load()
        var others: [EmailAddress] = []
        if ProviderContacts.isEnabled {
            for account in accounts where ProviderContacts.canSync(account) {
                for contact in MailStore.forAccount(account.id).providerContacts() {
                    let entry = EmailAddress(name: contact.name, address: contact.address)
                    if contact.saved { contacts.append(entry) } else { others.append(entry) }
                }
            }
            // Missing or old ones download in the background (Compose reloads when they come).
            Task.detached(priority: .utility) { await ProviderContactsSync.shared.syncIfStale(accounts) }
        }
        // dumbmail's own address book last, so its names win (a later name replaces an earlier one).
        contacts += PrivateContacts.all.flatMap { contact in
            contact.addresses.map { EmailAddress(name: contact.name, address: $0) }
        }
        return AddressBook(correspondents: people, contacts: contacts, otherContacts: others, ownAddresses: own,
                           forgotten: ForgottenAddresses.all, nicknames: Nicknames.all)
    }
}
