import Foundation
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
typealias P = ProviderContacts

// Google: people.connections.list, as the People API answers (people without names or
// addresses, several addresses, a name per source).
let connections = """
{"connections":[
 {"resourceName":"people/c1","etag":"x","names":[{"metadata":{"primary":true},"displayName":"Ann Lee","givenName":"Ann"}],
  "emailAddresses":[{"metadata":{"primary":true},"value":"Ann.Lee@Example.com","type":"work"},{"value":"ann@home.org"}]},
 {"resourceName":"people/c2","names":[{"displayName":"No Email"}]},
 {"resourceName":"people/c3","emailAddresses":[{"value":"nameless@x.io"}]}
],"nextPageToken":"tok+/=","totalPeople":3,"totalItems":3}
"""
let gp = try! JSONDecoder().decode(P.GooglePage.self, from: Data(connections.utf8))
let saved = P.addresses(of: gp.connections!)
check(saved.count == 3, "google: 3 addresses from 3 people (\(saved.count))")
check(saved[0] == P.Entry(name: "Ann Lee", address: "Ann.Lee@Example.com", person: "people/c1"), "google: name with address and contact")
check(saved[1].person == "people/c1", "google: second address, same contact")
check(saved[2].name == "", "google: no name")
check(gp.nextPageToken == "tok+/=", "google: page token")
let next = P.pageURL(P.googleConnectionsURL, token: "tok+/=")
check(next.absoluteString.hasSuffix("&pageToken=tok%2B/%3D") || next.absoluteString.hasSuffix("&pageToken=tok%2B%2F%3D"),
      "page token escaped, + not left as a space: \(next.absoluteString)")
check(next.absoluteString.contains("personFields=names,emailAddresses"), "first query kept")

let other = """
{"otherContacts":[{"resourceName":"otherContacts/c9","names":[{"displayName":"Bob Ng"}],"emailAddresses":[{"value":"bob@ng.net"}]},
 {"resourceName":"otherContacts/c8","emailAddresses":[{"value":"ann@home.org"}]},
 {"resourceName":"otherContacts/c7","names":[{"displayName":"ann.lee@example.com"}],"emailAddresses":[{"value":"ANN.LEE@example.com"}]}]}
"""
let op = try! JSONDecoder().decode(P.GooglePage.self, from: Data(other.utf8))
let others = P.addresses(of: op.otherContacts!)
check(op.nextPageToken == nil && others.count == 3, "other contacts decoded, last page")

// Merging
let merged = P.merge(saved: saved + [P.Entry(name: "Dup", address: " ann.lee@example.com ", person: "people/c99")], others: others)
check(merged.count == 4, "one per address (\(merged.map(\.address)))")
let ann = merged.first { $0.address == "ann.lee@example.com" }
check(ann?.saved == true && ann?.name == "Ann Lee" && ann?.person == "people/c1", "saved wins, first name and contact kept")
check(merged.first { $0.address == "ann@home.org" }?.person == "people/c1", "address in both: the saved contact")
check(merged.first { $0.address == "bob@ng.net" }?.person == "otherContacts/c9", "other contact keeps its own")
check(merged.first { $0.address == "bob@ng.net" }?.saved == false, "other contact kept as other")
check(merged.first { $0.address == "ann@home.org" }?.saved == true, "address in both: saved")
let nameless = P.merge(saved: [P.Entry(name: "", address: "x@y.z")], others: [P.Entry(name: "Xavier", address: "X@Y.Z")])
check(nameless.count == 1 && nameless[0].saved && nameless[0].name == "Xavier", "saved without a name takes the other's")
let selfNamed = P.merge(saved: [P.Entry(name: "Q@R.S", address: "q@r.s")], others: [])
check(selfNamed[0].name == "", "name that is the address counts as none")
let junk = P.merge(saved: ["", "no-at", "@x.com", "a@", "a@b@c", "  "].map { P.Entry(name: "J", address: $0) }, others: [])
check(junk.isEmpty, "not addresses dropped")
check(P.merge(saved: saved, others: others).map(\.address) == ["ann.lee@example.com", "ann@home.org", "nameless@x.io", "bob@ng.net"],
      "order: saved first, as given")

// Microsoft Graph: /me/contacts
let graph = """
{"@odata.context":"https://graph.microsoft.com/v1.0/$metadata#users('x')/contacts(displayName,emailAddresses)",
 "value":[{"@odata.etag":"W/\\"x\\"","id":"AAMk=","displayName":"Cy Twombly","emailAddresses":[{"name":"Cy T","address":"cy@art.org"}]},
          {"id":"AAMk2","displayName":"","emailAddresses":[{"name":"Dee","address":"dee@x.com"},{"name":"Dee 2"}]},
          {"id":"AAMk3","displayName":"Empty","emailAddresses":[]}],
 "@odata.nextLink":"https://graph.microsoft.com/v1.0/me/contacts?$select=displayName,emailAddresses&$top=500&$skip=500"}
"""
let page = try! JSONDecoder().decode(P.GraphPage<P.GraphContact>.self, from: Data(graph.utf8))
let ms = P.addresses(of: page.value)
check(ms == [P.Entry(name: "Cy Twombly", address: "cy@art.org", person: "AAMk="), P.Entry(name: "Dee", address: "dee@x.com", person: "AAMk2")],
      "graph: display name first, else the address's own name; contact id kept; no address skipped")
check(P.graphContactsURL.absoluteString.contains("$select=id,displayName,emailAddresses"), "graph asks for the id")
check(page.nextLink?.contains("$skip=500") == true, "graph: next link")
let last = try! JSONDecoder().decode(P.GraphPage<P.GraphFolder>.self, from: Data(#"{"value":[{"id":"AQMk/a+b="}]}"#.utf8))
check(last.nextLink == nil && last.value[0].id == "AQMk/a+b=", "graph folders, last page")
let folderURL = P.graphContactsURL(folder: "AQMk/a+b=").absoluteString
check(folderURL.contains("/contactFolders/AQMk%2Fa+b=/contacts?") || folderURL.contains("/contactFolders/AQMk%2Fa%2Bb%3D/contacts?"),
      "folder id escaped in the path: \(folderURL)")

// Permission or something else
check(P.isMissingPermission("Request had insufficient authentication scopes."), "google scope missing")
check(P.isMissingPermission("Access is denied. Check credentials and try again."), "graph access denied")
check(!P.isMissingPermission("People API has not been used in project 123 before or it is disabled."), "API off isn't a sign-in problem")
check(ProviderContactsError.permissionNeeded(.google).description.contains("Sign In Again"), "says what to do")

print(fails == 0 ? "ALL PASSED" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)
