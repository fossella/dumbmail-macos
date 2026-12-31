import Foundation
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
typealias P = PrivateContacts

// Addresses
check(P.isAddress("ann@x.com") && !P.isAddress("ann@x") && !P.isAddress("@x.com") && !P.isAddress("a b@x.com")
      && !P.isAddress("a@b@c.com") && !P.isAddress("a@.com") && !P.isAddress("a@x.") && !P.isAddress(""), "what counts as an address")
check(P.clean([" Ann@X.com ", "ann@x.com", "<bob@y.org>", "half@", "", "Cy@Z.io"]) == ["Ann@X.com", "bob@y.org", "Cy@Z.io"],
      "cleaned: trimmed, real, once whatever the case, as typed")
check(P.cleanName("\"Ann Lee\"", address: "a@x.com") == "Ann Lee" && P.cleanName("A@X.com", address: "a@x.com") == "",
      "names: quotes off, the address isn't a name")

// Adding from a message
let t0 = Date(timeIntervalSince1970: 1_790_000_000)
var r = P.adding([EmailAddress(name: "Ann Lee", address: "Ann@X.com"), EmailAddress(name: "", address: "bob@y.org"),
                  EmailAddress(name: "Ann again", address: "ann@x.com"), EmailAddress(name: "Junk", address: "nope")], to: [], now: t0)
check(r.list.count == 2 && r.list[0].name == "Ann Lee" && r.list[0].addresses == ["Ann@X.com"], "two added (\(r.list.map(\.name)))")
check(r.ids.count == 3 && r.ids[0] == r.ids[2], "the repeat ends up in the same contact; not-an-address skipped")
check(r.list[1].name == "" && r.list[0].added == t0, "no name kept empty; when added")
var list = r.list
list[0].addresses.append("ann@home.org")
r = P.adding([EmailAddress(name: "Someone Else", address: "ANN@HOME.ORG"), EmailAddress(name: "Bob Ng", address: "bob@y.org")], to: list)
check(r.list.count == 2 && r.list[0].name == "Ann Lee", "an address already in: left alone, name too")
check(r.list[1].name == "Bob Ng", "but a contact without a name takes the message's")
check(P.contact(for: "Ann@Home.org", in: r.list)?.id == list[0].id && P.contact(for: "x@y.z", in: r.list) == nil, "found by any address, any case")
let round = P.decode(P.encode(r.list))
check(round == r.list && P.decode(Data()).isEmpty && P.decode(Data("junk".utf8)).isEmpty, "stored as JSON; nothing or junk reads as empty")

// The window's list
let a1 = UUID(), a2 = UUID()
let mine = PrivateContact(name: "Ann (mine)", addresses: ["Ann@X.com", "ann@home.org"])
let empty = PrivateContact(name: "", addresses: [])
func c(_ address: String, _ name: String, sent: Int, received: Int, last: Double, _ account: UUID) -> Correspondent {
    Correspondent(address: address, name: name, sentCount: sent, receivedCount: received,
                  lastUsed: Date(timeIntervalSince1970: last), account: account)
}
let rows = AddressBookDirectory.entries(
    privates: [mine, empty],
    macContacts: [EmailAddress(name: "Ann Contacts", address: "ann@x.com"), EmailAddress(name: "Cy Twombly", address: "cy@art.org"),
                  EmailAddress(name: "Me", address: "me@gmail.com")],
    providers: [.init(account: a1, provider: .google, contacts: [
        ProviderContact(address: "cy@art.org", name: "Cy T", saved: true),
        ProviderContact(address: "dee@x.com", name: "Dee Other", saved: false),
        ProviderContact(address: "ed@x.com", name: "Ed Saved", saved: true)])],
    correspondents: [c("ann@home.org", "Annie", sent: 2, received: 5, last: 100, a1),
                     c("dee@x.com", "Dee Mail", sent: 0, received: 3, last: 50, a1),
                     c("dee@x.com", "", sent: 1, received: 1, last: 300, a2),
                     c("noreply@shop.com", "Shop", sent: 0, received: 40, last: 10, a1),
                     c("news@paper.com", "Paper", sent: 1, received: 9, last: 0, a2),
                     c("gone@x.com", "Gone", sent: 3, received: 0, last: 5, a1),
                     c("spam@bad.biz", "Spam", sent: 0, received: 12, last: 7, a1),
                     c("ME@gmail.com", "Me", sent: 9, received: 9, last: 9, a1)],
    ownAddresses: ["me@gmail.com"], forgotten: ["gone@x.com"],
    junkSenders: ["spam@bad.biz", "news@paper.com", "ed@x.com"])
func row(_ id: String) -> AddressBookEntry? { rows.first { $0.id == id || $0.addresses.map { $0.lowercased() }.contains(id) } }
check(rows.count == 8, "rows: 2 of yours, cy, dee, ed, noreply, news, gone; not you (\(rows.map(\.id)))")
let ann = row("ann@x.com")
check(ann?.privateID == mine.id && ann?.name == "Ann (mine)" && ann?.addresses == ["Ann@X.com", "ann@home.org"], "your contact: your name, your addresses")
check(ann?.books == [.mine, .macContacts] && ann?.fromMail == true && ann?.sent == 2 && ann?.received == 5,
      "found in Contacts and mail under either address")
check(row("cy@art.org")?.name == "Cy Twombly" && row("cy@art.org")?.books.count == 2, "Contacts' name over Google's")
let dee = row("dee@x.com")
check(dee?.name == "Dee Mail" && dee?.sent == 1 && dee?.received == 4 && dee?.lastUsed == Date(timeIntervalSince1970: 300),
      "mail's name over an other contact's; counts added across accounts; latest kept")
check(row("ed@x.com")?.fromMail == false && row("ed@x.com")?.name == "Ed Saved", "in Google only")
check(row("spam@bad.biz") == nil, "marked junk and never written to: left out")
check(row("news@paper.com") != nil && row("ed@x.com") != nil, "marked junk but written to, or in an address book: kept")
check(row("noreply@shop.com")?.unanswered == true && row("noreply@shop.com")?.forgotten == false
      && row("noreply@shop.com")?.notSuggested == true, "never written to, in no book: not suggested")
check(row("ed@x.com")?.notSuggested == false && dee?.notSuggested == false, "in an address book, or written to: suggested")
check(row("news@paper.com")?.notSuggested == false && row("news@paper.com")?.lastUsed == nil, "written to once: suggested; no date given, none kept")
check(row("gone@x.com")?.forgotten == true && row("gone@x.com")?.notSuggested == true, "forgotten: not suggested")
check(ann?.forgotten == false && ann?.unanswered == false, "your contacts are never marked")
let blank = rows.first { $0.privateID == empty.id }
check(blank != nil && blank?.mainAddress == "" && blank?.sortName == "", "a new empty contact still has its row")
check(ann?.matches("HOME") == true && ann?.matches("mine") == true && ann?.matches("zzz") == false && ann?.matches(" ") == true,
      "search: name or any address, any case; blank matches all")
// Addresses a mailing program made up, and people's that must not be taken for them.
let machine = ["1axc628lkochrmwmmcuddzf5npz0nh8c1dqw0k-pat.lee=gmail.com@bf56x.hubspotemail.net",
               "bounces+12345-abcd-pat.lee=gmail.com@em1234.example.com",
               "SRS0=AbCd=XY=example.org=ann@forwarder.net", "msprvs1=19876abc=bounces-1234@bounces.amazon.com",
               "reply+AABQ3ZK7XKQ5J2LMN4OPQRSTUVWX@reply.github.com", "bounce-md_3105@mandrillapp.com",
               "a8f3e9c01b7d4e2f9a6c@email.shop.com", "anything@mail183.atl11.rsgsv.net",
               "news@bounce.newsletter.example.com", "x9k2m4p7q1r8s3t6u5v0w@notify.example.com"]
let people = ["pat.lee@gmail.com", "john.smith1985@gmail.com", "christopherjohnson2024@outlook.com",
              "firstname.lastname@company.co.uk", "jsmith+newsletters@gmail.com", "x7k2@proton.me",
              "ann-marie.o-neill@uni.ie", "info@smallbakery.com", "noreply@github.com", "r2d2c3po@starwars.net",
              "bobby@reply.example.com", "returns@shop.com"]
for address in machine { check(AddressBook.isMachineMade(address), "machine-made: \(address)") }
for address in people { check(!AddressBook.isMachineMade(address), "a person's (or at least typeable): \(address)") }
let withMachine = AddressBookDirectory.entries(privates: [], macContacts: [EmailAddress(name: "Kept", address: machine[1])], providers: [],
    correspondents: [c(machine[0], "HubSpot", sent: 2, received: 1, last: 1, a1), c("pat@x.com", "Pat", sent: 1, received: 0, last: 1, a1)],
    ownAddresses: [], forgotten: [])
check(withMachine.map(\.mainAddress).sorted() == [machine[1].lowercased(), "pat@x.com"],
      "made-up addresses left out of the window even if written to, unless in an address book")
print(fails == 0 ? "ALL PASSED" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)
