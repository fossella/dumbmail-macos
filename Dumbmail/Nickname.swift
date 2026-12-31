import Foundation

/// A short name that stands for one or more addresses, Eudora-style: type "family" in To or Cc
/// and it becomes everyone in the family. Kept for all accounts, edited in Settings ▸ Nicknames.
nonisolated struct Nickname: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id = UUID()
    /// What you type. Matched without regard to case.
    var name: String
    /// Addresses as in To ("Ann Lee <ann@example.com>, bob@example.com"). May name other
    /// nicknames, which are expanded too.
    var addresses: String

    /// The address, or "3 addresses", for the suggestion list.
    var summary: String {
        let count = MessageComposer.splitAddressList(addresses).count
        return count == 1 ? addresses.trimmingCharacters(in: .whitespaces) : "\(count) addresses"
    }
}

/// The saved nicknames, and turning them into addresses.
nonisolated enum Nicknames {
    static let key = "nicknames"

    static var all: [Nickname] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([Nickname].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [Nickname]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// A nickname's name: letters, digits, and . _ - (no spaces or commas, so it can't be
    /// mistaken for part of an address).
    static func cleanName(_ name: String) -> String {
        String(name.filter { $0.isLetter || $0.isNumber || ".-_".contains($0) })
    }

    /// The field with every entry that's a nickname (an entry without "@") replaced by its
    /// addresses, nicknames inside nicknames included. Addresses already in the field aren't
    /// added twice. Unchanged (exactly as typed) if there's nothing to expand.
    static func expand(_ field: String, using nicknames: [Nickname]) -> String {
        guard !nicknames.isEmpty else { return field }
        let byName = Dictionary(nicknames.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let entries = MessageComposer.splitAddressList(field)
        guard entries.contains(where: { !$0.contains("@") && byName[$0.lowercased()] != nil }) else { return field }

        var result: [String] = []
        var seen: Set<String> = []
        func add(_ entry: String, visiting: Set<String>) {
            let key = entry.lowercased()
            if !entry.contains("@"), let nickname = byName[key] {
                guard !visiting.contains(key) else { return }   // a nickname that names itself
                for inner in MessageComposer.splitAddressList(nickname.addresses) {
                    add(inner, visiting: visiting.union([key]))
                }
                return
            }
            let address = MessageComposer.parseAddress(entry).address.lowercased()
            if !address.isEmpty, address.contains("@") {
                guard seen.insert(address).inserted else { return }
            }
            result.append(entry)
        }
        for entry in entries { add(entry, visiting: []) }
        return result.joined(separator: ", ")
    }

    /// Nicknames that start with what's being typed (or have a part, split at . _ -, that does).
    static func matches(_ fragment: String, in nicknames: [Nickname]) -> [Nickname] {
        let query = fragment.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty, !query.contains("@") else { return [] }
        let starting = nicknames.filter { $0.name.lowercased().hasPrefix(query) }
        let inside = nicknames.filter { nickname in
            !nickname.name.lowercased().hasPrefix(query)
                && nickname.name.lowercased().split(whereSeparator: { ".-_".contains($0) }).contains { $0.hasPrefix(query) }
        }
        return (starting.sorted { $0.name.count < $1.name.count }) + inside
    }
}
