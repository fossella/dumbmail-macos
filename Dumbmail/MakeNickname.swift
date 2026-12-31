import SwiftUI

/// Make Nickname (Pass 14, step 3), as in Eudora: a nickname for a message's sender, some of
/// its recipients, or someone in the Address Book, to type in To and Cc. Saved with
/// the others (Settings ▸ Nicknames).
nonisolated enum MakeNickname {
    /// What the nickname field starts with: one person's first name ("ann" for "Ann Lee" or
    /// "Lee, Ann"), else their address's first part ("jsmith"); for several people, nothing.
    static func suggestedName(for people: [EmailAddress]) -> String {
        guard people.count == 1, let person = people.first else { return "" }
        var name = person.name.trimmingCharacters(in: .whitespaces)
        if let comma = name.firstIndex(of: ",") {
            name = String(name[name.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
        }
        let first = name.split(separator: " ").first.map(String.init) ?? ""
        let fromName = Nicknames.cleanName(first).lowercased()
        if !fromName.isEmpty { return fromName }
        let local = person.address.split(separator: "@").first.map(String.init) ?? ""
        let base = local.split(separator: "+").first.map(String.init) ?? local
        return Nicknames.cleanName(base).lowercased()
    }

    /// The people as a nickname's addresses: "Ann Lee <ann@x.com>, bob@y.com".
    static func entries(_ people: [EmailAddress]) -> String {
        people.map { AddressBook.formatted(name: $0.name, address: $0.address) }.joined(separator: ", ")
    }

    /// The nickname already called `name` (whatever its case), if there is one.
    static func existing(_ name: String, in list: [Nickname]) -> Nickname? {
        let lower = Nicknames.cleanName(name).lowercased()
        guard !lower.isEmpty else { return nil }
        return list.first { $0.name.lowercased() == lower }
    }

    /// The addresses a nickname names directly, lowercased.
    static func addresses(of nickname: Nickname) -> Set<String> {
        Set(MessageComposer.splitAddressList(nickname.addresses)
            .map { MessageComposer.parseAddress($0).address.lowercased() }
            .filter { $0.contains("@") })
    }

    /// Saves the people under `name`: a new nickname, or, when one has that name already,
    /// added to the end of it (addresses it has are left as they are). `addedTo` says which.
    static func make(_ name: String, people: [EmailAddress], in list: [Nickname])
        -> (list: [Nickname], addedTo: Bool) {
        let name = Nicknames.cleanName(name)
        var list = list
        if let found = existing(name, in: list), let index = list.firstIndex(where: { $0.id == found.id }) {
            let have = addresses(of: found)
            var seen = have
            let new = people.filter { seen.insert($0.address.lowercased()).inserted }
            if !new.isEmpty {
                let old = found.addresses.trimmingCharacters(in: .whitespaces)
                list[index].addresses = old.isEmpty ? entries(new) : old + ", " + entries(new)
            }
            return (list, true)
        }
        var seen: Set<String> = []
        let unique = people.filter { seen.insert($0.address.lowercased()).inserted }
        list.append(Nickname(name: name, addresses: entries(unique)))
        return (list, false)
    }

    /// The nicknames that name this address directly, for "(in ann)" beside someone.
    static func nicknames(naming address: String, in list: [Nickname]) -> [String] {
        let lower = address.lowercased()
        return list.filter { addresses(of: $0).contains(lower) }.map(\.name)
    }
}

// MARK: - The sheet

/// Who Make Nickname offers, and who's ticked to start with.
struct MakingNickname: Identifiable {
    let id = UUID()
    let people: [EmailAddress]
    let chosen: Set<String>

    /// A message's sender and everyone in To and Cc, the sender ticked.
    init(message: ParsedMessage) {
        people = AddingPeople(message: message).people
        chosen = people.first.map { [$0.address] } ?? []
    }

    /// Someone in the Address Book: each of their addresses, the first ticked.
    init(name: String, addresses: [String]) {
        people = addresses.map { EmailAddress(name: name, address: $0.lowercased()) }
        chosen = people.first.map { [$0.address] } ?? []
    }
}

/// Message ▸ Make Nickname…, the sender card, the Address Book: a nickname and the
/// people it stands for (a checkbox and an editable name each).
struct MakeNicknameSheet: View {
    let making: MakingNickname
    let done: (String?) -> Void

    @State private var name = ""
    /// Until the nickname is typed in, it follows who's ticked.
    @State private var nameEdited = false
    @State private var chosen: Set<String> = []
    @State private var names: [String: String] = [:]
    @State private var nicknames = Nicknames.all
    @State private var own: Set<String> = []

    var body: some View {
        let clean = Nicknames.cleanName(name)
        let found = MakeNickname.existing(clean, in: nicknames)
        VStack(alignment: .leading, spacing: Brand.Space.s4) {
            Text("Make Group")
                .font(Brand.mono(.title3, weight: .semibold))
            Text("Type the group\u{2019}s name in To or Cc and it becomes these addresses. Change it any time in Settings \u{25B8} Groups.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: Brand.Space.s2) {
                    Text("Group name:")
                    TextField("e.g. ann, family, team", text: Binding(
                        get: { name },
                        set: { name = Nicknames.cleanName($0); nameEdited = true }))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                }
                if let found {
                    Text("\u{201C}\(found.name)\u{201D} is already a group (\(found.summary)). The people ticked will be added to it.")
                        .font(Brand.mono(.callout))
                        .foregroundStyle(Brand.amberInk)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Letters, digits, and . _ - only.")
                        .font(Brand.mono(.callout))
                        .foregroundStyle(.tertiary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(making.people, id: \.address) { person in
                        row(person, alreadyIn: found.map { MakeNickname.addresses(of: $0).contains(person.address) } ?? false)
                    }
                }
            }
            .frame(maxHeight: 320)
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(found.map { String(localized: "Add to \u{201C}\($0.name)\u{201D}") } ?? String(localized: "Make Group")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(clean.isEmpty || chosen.isEmpty)
            }
        }
        .font(Brand.mono(.body))
        .padding(Brand.Space.s6)
        .frame(width: 600)
        .onAppear {
            let accounts = Accounts.all
            var mine = Set(accounts.map { $0.address.lowercased() })
            for account in accounts { mine.formUnion(Identities.all(for: account).map { $0.address.lowercased() }) }
            own = mine
            // You aren't ticked to start with (a group may still want you in it).
            chosen = making.chosen.subtracting(mine)
            suggest()
        }
        .onChange(of: chosen) { _, _ in suggest() }
    }

    func row(_ person: EmailAddress, alreadyIn: Bool) -> some View {
        let notes = (own.contains(person.address) ? ["you"] : [])
            + MakeNickname.nicknames(naming: person.address, in: nicknames).map { "in \($0)" }
        return HStack(spacing: Brand.Space.s2) {
            Toggle("", isOn: Binding(
                get: { alreadyIn || chosen.contains(person.address) },
                set: { isOn in if isOn { chosen.insert(person.address) } else { chosen.remove(person.address) } }))
                .labelsHidden()
                .disabled(alreadyIn)
            TextField("Name", text: Binding(get: { names[person.address] ?? person.name },
                                            set: { names[person.address] = $0 }))
                .textFieldStyle(.roundedBorder)
                .frame(width: 170)
                .disabled(alreadyIn)
            Text(person.address)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if !notes.isEmpty {
                Text("(" + notes.joined(separator: ", ") + ")")
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    /// The people ticked, in the order offered, with the names as edited.
    var picked: [EmailAddress] {
        making.people.filter { chosen.contains($0.address) }
            .map { EmailAddress(name: names[$0.address] ?? $0.name, address: $0.address) }
    }

    func suggest() {
        guard !nameEdited else { return }
        name = MakeNickname.suggestedName(for: picked)
    }

    func save() {
        let clean = Nicknames.cleanName(name)
        let people = picked
        let result = MakeNickname.make(clean, people: people, in: Nicknames.all)
        Nicknames.save(result.list)
        NotificationCenter.default.post(name: .nicknamesDidChange, object: nil)
        done(result.addedTo
             ? String(localized: "Added to the group \u{201C}\(clean)\u{201D}.")
             : String(localized: "Made the group \u{201C}\(clean)\u{201D}: type it in To or Cc."))
    }
}

extension Notification.Name {
    /// Make Nickname saved: Settings ▸ Nicknames reads them again.
    static let nicknamesDidChange = Notification.Name("nicknamesDidChange")
}
