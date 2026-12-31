import Foundation
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
typealias S = SenderDetails
let gmail = UUID(), outlook = UUID(), plain = UUID()
let none = S.assemble(address: "Ann@Work.com", shownName: "Ann", macContact: nil, providerEntries: [], nicknames: [],
                      exchanges: [], ownAddresses: [])
check(none.address == "ann@work.com" && none.name == "Ann", "only the message: its name, the address lowercased")
check(none.books.isEmpty && none.otherAddresses.isEmpty && none.contactID == nil, "in no address book")
check(S.assemble(address: "x@y.com", shownName: "X@Y.com", macContact: nil, providerEntries: [], nicknames: [],
                 exchanges: [], ownAddresses: []).name == "", "a shown name that's the address is no name")

let card = S.MacContact(id: "ABC:ABPerson", name: "Ann Lee", addresses: ["ann@work.com", "Ann@Home.org", "ann@work.com"])
let google = S.ProviderEntry(account: gmail, provider: .google,
                             contact: ProviderContact(address: "ann@work.com", name: "Annie L", saved: true, person: "people/c1"),
                             otherAddresses: ["ann@home.org", "a.lee@gmail.com"])
let others = S.ProviderEntry(account: outlook, provider: .microsoft,
                             contact: ProviderContact(address: "ann@work.com", name: "", saved: true), otherAddresses: [])
let nicks = [Nickname(name: "ann", addresses: "Ann Lee <ann@work.com>"),
             Nickname(name: "family", addresses: "ann, bob@x.com"),
             Nickname(name: "joann", addresses: "joann@work.com")]
let ex = [S.Exchange(account: gmail, fromThem: 12, lastFromThem: Date(timeIntervalSince1970: 1_792_500_000),
                     toThem: 3, lastToThem: nil),
          S.Exchange(account: plain, fromThem: 0, lastFromThem: nil, toThem: 0, lastToThem: nil)]
let all = S.assemble(address: "ann@work.com", shownName: "ANN (work)", macContact: card, providerEntries: [google, others],
                     nicknames: nicks, exchanges: ex, ownAddresses: ["me@gmail.com"])
check(all.name == "Ann Lee", "Contacts' name first")
check(all.contactID == "ABC:ABPerson", "Open in Contacts")
check(all.otherAddresses == ["ann@home.org", "a.lee@gmail.com"], "other addresses once each, lowercased, not hers again (\(all.otherAddresses))")
check(all.books == [.macContacts, .provider(account: gmail, provider: .google, saved: true),
                    .provider(account: outlook, provider: .microsoft, saved: true), .nickname("ann"), .nickname("family")],
      "every book, nickname inside a nickname too, not joann (\(all.books))")
check(all.exchanges.count == 1 && all.exchanges[0].account == gmail, "accounts with no mail left out")
check(!all.isYou, "not you")
let noCard = S.assemble(address: "ann@work.com", shownName: "ann", macContact: nil, providerEntries: [google],
                        nicknames: [], exchanges: [], ownAddresses: [])
check(noCard.name == "Annie L", "then a saved contact's name")
let otherOnly = S.assemble(address: "ann@work.com", shownName: "",
                           macContact: nil,
                           providerEntries: [S.ProviderEntry(account: gmail, provider: .google,
                                                             contact: ProviderContact(address: "ann@work.com", name: "Ann G", saved: false),
                                                             otherAddresses: [])],
                           nicknames: [], exchanges: [], ownAddresses: [])
check(otherOnly.name == "Ann G", "an other contact's name only when nothing else has one")
check(S.assemble(address: "Me@Gmail.com", shownName: "", macContact: nil, providerEntries: [], nicknames: [],
                 exchanges: [], ownAddresses: ["me@gmail.com"]).isYou, "your own address")

let mine = PrivateContact(name: "Ann (mine)", addresses: ["ann@work.com", "ann@third.net"])
let withMine = S.assemble(address: "ann@work.com", shownName: "ann", privateContact: mine, macContact: card,
                          providerEntries: [google], nicknames: [], exchanges: [], ownAddresses: [])
check(withMine.name == "Ann (mine)" && withMine.privateID == mine.id, "your address book's name first")
check(withMine.books.first == .mine && withMine.otherAddresses.first == "ann@third.net", "yours listed first, with its addresses")
check(S.describe(.mine, accountLabel: { _ in nil }) == "Your address book (on this Mac only)", "describe: yours")
let label: (UUID) -> String? = { $0 == gmail ? "me@gmail.com" : $0 == outlook ? "me@outlook.com" : nil }
check(S.describe(.macContacts, accountLabel: label) == "Contacts on this Mac", "describe: Contacts")
check(S.describe(.provider(account: gmail, provider: .google, saved: true), accountLabel: label) == "Google Contacts (me@gmail.com)", "describe: Google")
check(S.describe(.provider(account: gmail, provider: .google, saved: false), accountLabel: label) == "Google\u{2019}s other contacts (me@gmail.com)", "describe: other contacts")
check(S.describe(.provider(account: outlook, provider: .microsoft, saved: true), accountLabel: label) == "Outlook contacts (me@outlook.com)", "describe: Outlook")
check(S.describe(.provider(account: plain, provider: .microsoft, saved: true), accountLabel: label) == "Outlook contacts", "describe: account gone")
check(S.describe(.nickname("ann"), accountLabel: label) == "Group \u{201C}ann\u{201D}", "describe: nickname")
let line = S.describe(ex[0])
check(line.hasPrefix("12 messages from them, the latest ") && line.hasSuffix(". 3 messages from you."), "exchange line: \(line)")
// (The singular, "1 message", comes from the string catalog's plural forms, which a test built
// outside the app doesn't load; here it's the catalog's key with the number in.)
let one = S.describe(S.Exchange(account: gmail, fromThem: 1, lastFromThem: nil, toThem: 0, lastToThem: nil))
check(one.hasPrefix("1 ") && one.contains("from them.") && one.hasSuffix(" None from you."), "one, and none: \(one)")
print(fails == 0 ? "ALL PASSED" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)
