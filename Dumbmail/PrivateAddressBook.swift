import Foundation

/// dumbmail's own address book: people you add yourself, kept only on this Mac (in the app's
/// preferences, beside nicknames) and never sent to any server or service. Its names come
/// first in suggestions and sender details.
nonisolated struct PrivateContact: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id = UUID()
    var name: String
    /// As typed, without repeats; the first is the one written to by default.
    var addresses: [String]
    var notes = ""
    var added = Date()

    var lowercasedAddresses: [String] { addresses.map { $0.lowercased() } }
}

nonisolated enum PrivateContacts {
    /// JSON (`[PrivateContact]`) in the app's preferences. Views read it with @AppStorage, so
    /// every window shows a change at once.
    static let key = "privateContacts"

    static var all: [PrivateContact] { decode(UserDefaults.standard.data(forKey: key) ?? Data()) }

    static func save(_ list: [PrivateContact]) {
        UserDefaults.standard.set(encode(list), forKey: key)
    }

    static func decode(_ data: Data) -> [PrivateContact] {
        (try? JSONDecoder().decode([PrivateContact].self, from: data)) ?? []
    }

    static func encode(_ list: [PrivateContact]) -> Data {
        (try? JSONEncoder().encode(list)) ?? Data()
    }

    /// Whether text looks like an address worth keeping: one @, something before it, a dot after.
    static func isAddress(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".")
            && !parts[1].hasPrefix(".") && !parts[1].hasSuffix(".") && !text.contains(where: \.isWhitespace)
    }

    /// Addresses trimmed, real ones only, each once (whatever its case).
    static func clean(_ addresses: [String]) -> [String] {
        var seen: Set<String> = []
        var kept: [String] = []
        for address in addresses {
            let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            guard isAddress(trimmed), seen.insert(trimmed.lowercased()).inserted else { continue }
            kept.append(trimmed)
        }
        return kept
    }

    /// The contact with this address, if any.
    static func contact(for address: String, in list: [PrivateContact]) -> PrivateContact? {
        let lower = address.lowercased()
        return list.first { $0.lowercasedAddresses.contains(lower) }
    }

    /// Adds people (from a message): an address already in the book is left alone (its name
    /// too), an empty name takes what the message gave, and two people with one address are
    /// one. Returns the new list and the ids of the contacts each person ended up in.
    static func adding(_ people: [EmailAddress], to list: [PrivateContact], now: Date = .now)
        -> (list: [PrivateContact], ids: [UUID]) {
        var list = list
        var ids: [UUID] = []
        for person in people {
            guard let address = clean([person.address]).first else { continue }
            if let existing = contact(for: address, in: list) {
                if existing.name.isEmpty, let index = list.firstIndex(where: { $0.id == existing.id }) {
                    list[index].name = cleanName(person.name, address: address)
                }
                ids.append(existing.id)
                continue
            }
            let contact = PrivateContact(name: cleanName(person.name, address: address), addresses: [address], added: now)
            list.append(contact)
            ids.append(contact.id)
        }
        return (list, ids)
    }

    /// A name as a header gave it, without quotes, and none if it's just the address.
    static func cleanName(_ name: String, address: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return trimmed.lowercased() == address.lowercased() ? "" : trimmed
    }
}

// MARK: - Everyone, for the Address Book

/// One row of the Address Book: a contact of yours (with all its addresses), or one
/// address that suggestions know from Contacts, Google / Microsoft, or your mail.
nonisolated struct AddressBookEntry: Identifiable, Sendable, Equatable {
    /// "mine:<id>" for your contacts, otherwise the address.
    var id: String
    var name: String
    /// Lowercased except for your own contacts' (as typed). The first is the main one.
    var addresses: [String]
    /// Where it's written down, yours first.
    var books: [SenderDetails.Book] = []
    /// Seen in your mail (sent or received).
    var fromMail = false
    var privateID: UUID?
    /// Messages to them, and from them, across accounts.
    var sent = 0
    var received = 0
    var lastUsed: Date?
    /// You asked Compose not to suggest it (⇧⌫, or Don't Suggest).
    var forgotten = false
    /// You've never written to it and it's in no address book, so Compose doesn't suggest it.
    var unanswered = false

    /// Left out of Compose's suggestions.
    var notSuggested: Bool { forgotten || unanswered }

    var mainAddress: String { addresses.first ?? "" }
    /// For sorting: the name, else the address.
    var sortName: String { (name.isEmpty ? mainAddress : name).lowercased() }
    var mailCount: Int { sent + received }

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return true }
        return name.lowercased().contains(query) || addresses.contains { $0.lowercased().contains(query) }
    }
}

nonisolated enum AddressBookDirectory {
    /// A provider's downloaded contacts, for one account.
    struct ProviderBook: Sendable {
        var account: UUID
        var provider: OAuthProvider
        var contacts: [ProviderContact]
    }

    /// Everyone, merged: each of your contacts is one row (an address of theirs found
    /// elsewhere adds to it), every other address one row. The name is yours, else Contacts',
    /// else a saved Google / Microsoft contact's, else the one in your mail, else an other contact's.
    /// Senders you marked as junk (in any account) are left out, unless you've written to them or
    /// they're in an address book; addresses a mailing program made up (`isMachineMade`) are left
    /// out unless they're in an address book.
    static func entries(privates: [PrivateContact], macContacts: [EmailAddress], providers: [ProviderBook],
                        correspondents: [Correspondent], ownAddresses: Set<String>,
                        forgotten: Set<String>, junkSenders: Set<String> = []) -> [AddressBookEntry] {
        var rows: [AddressBookEntry] = []
        var nameRank: [Int] = []
        var rowOf: [String: Int] = [:]

        for contact in privates {
            let addresses = PrivateContacts.clean(contact.addresses)
            rows.append(AddressBookEntry(id: "mine:" + contact.id.uuidString, name: contact.name,
                                         addresses: addresses, books: [.mine], privateID: contact.id))
            nameRank.append(contact.name.isEmpty ? 0 : 5)
            for address in addresses where rowOf[address.lowercased()] == nil {
                rowOf[address.lowercased()] = rows.count - 1
            }
        }

        /// The row for an address (made if new), or nil for your own.
        func row(_ address: String) -> Int? {
            let address = address.trimmingCharacters(in: .whitespaces).lowercased()
            guard PrivateContacts.isAddress(address), !ownAddresses.contains(address) else { return nil }
            if let index = rowOf[address] { return index }
            rows.append(AddressBookEntry(id: address, name: "", addresses: [address]))
            nameRank.append(0)
            rowOf[address] = rows.count - 1
            return rows.count - 1
        }
        func offer(_ name: String, rank: Int, to index: Int) {
            let name = PrivateContacts.cleanName(name, address: rows[index].mainAddress)
            guard !name.isEmpty, rank > nameRank[index] else { return }
            rows[index].name = name
            nameRank[index] = rank
        }
        func add(_ book: SenderDetails.Book, to index: Int) {
            if !rows[index].books.contains(book) { rows[index].books.append(book) }
        }

        for contact in macContacts {
            guard let index = row(contact.address) else { continue }
            add(.macContacts, to: index)
            offer(contact.name, rank: 4, to: index)
        }
        for book in providers {
            for contact in book.contacts {
                guard let index = row(contact.address) else { continue }
                add(.provider(account: book.account, provider: book.provider, saved: contact.saved), to: index)
                offer(contact.name, rank: contact.saved ? 3 : 1, to: index)
            }
        }
        for person in correspondents {
            guard let index = row(person.address) else { continue }
            rows[index].fromMail = true
            rows[index].sent += person.sentCount
            rows[index].received += person.receivedCount
            if person.lastUsed.timeIntervalSince1970 > 0, person.lastUsed > (rows[index].lastUsed ?? .distantPast) {
                rows[index].lastUsed = person.lastUsed
            }
            offer(person.name, rank: 2, to: index)
        }

        for index in rows.indices where rows[index].privateID == nil {
            let address = rows[index].mainAddress
            rows[index].forgotten = forgotten.contains(address)
            rows[index].unanswered = rows[index].sent == 0 && rows[index].books.isEmpty
        }
        return rows.filter { row in
            if row.privateID != nil || !row.books.isEmpty { return true }
            // Addresses a mailing program made up are never anyone's.
            if AddressBook.isMachineMade(row.mainAddress) { return false }
            return row.sent > 0 || !junkSenders.contains(row.mainAddress)
        }
    }
}

extension Notification.Name {
    /// Sender details' Add to Address Book / Show in Address Book: the window should open and
    /// select `userInfo["id"]` (a PrivateContact's id).
    static let showInAddressBook = Notification.Name("showInAddressBook")
}
