import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) { if !ok { failures += 1; print("FAIL:", what) } }

let work = AccountSettings(identities: [Identity(address: "me@work.example"), Identity(address: "sales@work.example")])
let home = AccountSettings(identities: [Identity(address: "me@home.example"), Identity(address: "")])
Accounts.all = [work, home]

func who(_ to: String, delivered: String = "", arriving: AccountSettings) -> (UUID, String?) {
  let r = Identities.replying(to: to, deliveredTo: delivered, accountID: arriving.id)
  return (r.accountID, r.identity?.address)
}

// To and Cc, in the arriving account.
check(who("Sales <SALES@work.example>", arriving: work) == (work.id, "sales@work.example"), "To, case-insensitive")
// Settings order wins when several are addressed.
check(who("sales@work.example, me@work.example", arriving: work) == (work.id, "me@work.example"), "first in Settings order")
// Addressed to the other account's identity: answered from that account.
check(who("me@home.example", arriving: work) == (home.id, "me@home.example"), "another account's identity")
// The arriving account is looked through first.
let shared = AccountSettings(identities: [Identity(address: "x@shared.example")])
let shared2 = AccountSettings(identities: [Identity(address: "x@shared.example")])
Accounts.all = [shared, shared2]
check(who("x@shared.example", arriving: shared2).0 == shared2.id, "arriving account first")
Accounts.all = [work, home]
// Bcc: nothing in To/Cc, so Delivered-To decides.
check(who("list@lists.example", delivered: "sales@work.example", arriving: home) == (work.id, "sales@work.example"), "Delivered-To")
// To and Cc win over Delivered-To.
check(who("me@home.example", delivered: "sales@work.example", arriving: work) == (home.id, "me@home.example"), "To before Delivered-To")
// Nothing matches: the arriving account's own identity.
check(who("someone@else.example", arriving: home) == (home.id, "me@home.example"), "fallback to own")
// An identity with no address never matches an empty one.
check(Identities.exactMatch(for: "", in: home.identities) == nil, "empty address")

// Delivery headers, folded lines included; other headers left out.
let headers = "Received: from x\n by y\nDelivered-To: a@x.example\nX-Original-To:\n b@x.example\nEnvelope-To: c@x.example\nTo: d@x.example\n"
let found = MessageComposer.addresses(in: Identities.deliveredTo(in: headers))
check(found == ["a@x.example", "b@x.example", "c@x.example"], "deliveredTo: \(found)")
check(Identities.deliveredTo(in: "To: d@x.example\n").isEmpty, "deliveredTo: none")

print(failures == 0 ? "reply identity: all passed" : "reply identity: \(failures) failed")
exit(failures == 0 ? 0 : 1)
