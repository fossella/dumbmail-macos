import Foundation
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
typealias M = MakeNickname
func p(_ name: String, _ address: String) -> EmailAddress { EmailAddress(name: name, address: address) }

// The name it starts with
check(M.suggestedName(for: [p("Ann Lee", "ann.lee@x.com")]) == "ann", "first name")
check(M.suggestedName(for: [p("Lee, Ann", "a@x.com")]) == "ann", "\"Last, First\": the first name")
check(M.suggestedName(for: [p("", "j.smith+lists@x.com")]) == "j.smith", "no name: the address's first part, before +")
check(M.suggestedName(for: [p("Zoë O'Brien", "z@x.com")]) == "zoë", "letters kept, other characters dropped")
check(M.suggestedName(for: [p("Ann", "a@x.com"), p("Bob", "b@x.com")]) == "", "several people: none")
check(M.suggestedName(for: []) == "", "nobody: none")

// Written out
check(M.entries([p("Ann Lee", "ann@x.com"), p("", "bob@y.org"), p("Lee, Cy", "cy@z.io")])
      == "Ann Lee <ann@x.com>, bob@y.org, \"Lee, Cy\" <cy@z.io>", "names, bare addresses, quoted when needed")

// Making one
var made = M.make("Ann!", people: [p("Ann Lee", "ann@x.com")], in: [])
check(!made.addedTo && made.list.count == 1 && made.list[0].name == "Ann" && made.list[0].addresses == "Ann Lee <ann@x.com>",
      "a new nickname, its name cleaned (\(made.list.map(\.name)))")
check(Nicknames.expand("ann", using: made.list) == "Ann Lee <ann@x.com>", "and it expands in To")
let twice = M.make("pair", people: [p("A", "a@x.com"), p("A again", "A@X.com")], in: [])
check(twice.list[0].addresses == "A <a@x.com>", "the same address twice: once")

// Adding to one that exists
let family = Nickname(name: "Family", addresses: "Mum <mum@x.com>, dad@x.com")
made = M.make("family", people: [p("Dad", "DAD@x.com"), p("Sis", "sis@x.com")], in: [family])
check(made.addedTo && made.list.count == 1 && made.list[0].id == family.id, "same name, any case: added to it")
check(made.list[0].addresses == "Mum <mum@x.com>, dad@x.com, Sis <sis@x.com>", "only the new address added, at the end")
made = M.make("family", people: [p("Mum", "mum@x.com")], in: [family])
check(made.addedTo && made.list[0].addresses == family.addresses, "nobody new: left as it was")
let empty = Nickname(name: "team", addresses: "")
made = M.make("TEAM", people: [p("", "a@x.com")], in: [empty])
check(made.list[0].addresses == "a@x.com" && made.list[0].name == "team", "an empty one filled; its name kept")
check(M.existing("FAMILY", in: [family])?.id == family.id && M.existing("", in: [family]) == nil
      && M.existing("fam", in: [family]) == nil, "which exists")

// Which nicknames name an address
let nested = Nickname(name: "all", addresses: "family, ann@x.com")
check(M.nicknames(naming: "DAD@x.com", in: [family, nested]) == ["Family"], "directly only (not through another nickname)")
check(M.addresses(of: nested) == ["ann@x.com"], "a nickname inside isn't an address")

print(fails == 0 ? "ALL PASSED" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
