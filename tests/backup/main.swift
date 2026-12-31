import Foundation
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
typealias B = Backup

// Names
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "UTC")!
check(B.folderName(at: Date(timeIntervalSince1970: 1_793_024_520), calendar: calendar) == "dumbmail Backup 2026-10-26 1422",
      "folder name (\(B.folderName(at: Date(timeIntervalSince1970: 1_793_024_520), calendar: calendar)))")
check(B.safeName("a/b:c") == "a-b-c" && B.safeName("..hidden") == "hidden" && B.safeName("  ") == "Untitled"
      && B.safeName(String(repeating: "x", count: 300)).count == 120, "safe names")
check(B.mailPath(for: "Work/2024") == "Work/2024.mbox" && B.mailPath(for: "INBOX") == "INBOX.mbox"
      && B.mailPath(for: "a:b/../c") == "a-b/Untitled/c.mbox",
      "mail paths keep the hierarchy (\(B.mailPath(for: "a:b/../c")))")
check(B.uniquePaths(["INBOX.mbox", "Inbox.mbox", "inbox.mbox", "Sent.mbox"]) == ["INBOX.mbox", "Inbox 2.mbox", "inbox 3.mbox", "Sent.mbox"],
      "unique whatever the case")
check(B.uniquePaths(["a@x.com", "A@x.com"]) == ["a@x.com", "A@x.com 2"], "account folders too")

// Preferences
let rulesJSON = try! JSONSerialization.data(withJSONObject: [["name": "Bills", "on": true]])
let when = Date(timeIntervalSince1970: 1_790_000_000.5)
let domain: [String: Any] = [
    "rules": rulesJSON, "readerTextSize": 15.5, "showCommandBar": true, "undoSendSeconds": 10,
    "remoteImages": "skipTrackers", "blob": Data([0, 1, 2, 255]), "when": when,
    "smimeCertificates": ["ann@x.com": "MIIB"], "list": ["a", "b"],
    "NSWindow Frame main": "0 0 100 100", "AppleLanguages": ["en"], "com.apple.thing": 1]
let json = B.encodePreferences(domain)
let text = String(decoding: json, as: UTF8.self)
check(text.contains("\"$json\"") && text.contains("\"Bills\""), "a JSON setting is readable JSON")
check(text.contains("\"showCommandBar\" : true") && text.contains("\"undoSendSeconds\" : 10"), "booleans and numbers as they are")
check(!text.contains("NSWindow") && !text.contains("AppleLanguages") && !text.contains("com.apple"), "the system's keys left out")
let back = B.decodePreferences(json)
check(back.count == domain.count - 3, "everything else comes back (\(back.keys.sorted()))")
let rulesBack = back["rules"] as? Data
check(rulesBack.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }?.first?["name"] as? String == "Bills",
      "JSON settings back as data the app reads")
check(back["blob"] as? Data == Data([0, 1, 2, 255]), "other data back byte for byte")
check((back["when"] as? Date).map { abs($0.timeIntervalSince(when)) < 0.001 } == true, "dates back")
check(back["showCommandBar"] as? Bool == true && (back["readerTextSize"] as? Double) == 15.5
      && (back["undoSendSeconds"] as? Int) == 10 && back["remoteImages"] as? String == "skipTrackers", "plain values back")
check((back["smimeCertificates"] as? [String: String])?["ann@x.com"] == "MIIB" && back["list"] as? [String] == ["a", "b"],
      "dictionaries and arrays back")
check(B.decodePreferences(Data("not json".utf8)).isEmpty, "a damaged file gives nothing, not a crash")

// vCards
let card = B.vCard(name: "Ann Lee", addresses: ["ann@x.com", "a@home.org"], notes: "met at work; likes tea\nsecond line")
check(card.hasPrefix("BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Ann Lee\r\nN:Lee;Ann;;;\r\n"), "header, name, structured name")
check(card.contains("EMAIL;TYPE=INTERNET:ann@x.com\r\n") && card.contains("EMAIL;TYPE=INTERNET:a@home.org\r\n"), "each address")
check(card.contains("NOTE:met at work\\; likes tea\\nsecond line\r\n") && card.hasSuffix("END:VCARD\r\n"), "notes escaped")
check(B.structuredName("Lee, Ann") == "Lee;Ann;;;" && B.structuredName("Cher") == "Cher;;;;" && B.structuredName("") == ";;;;"
      && B.structuredName("Mary Ann Smith") == "Smith;Mary Ann;;;", "structured names")
check(B.vCard(name: "", addresses: ["bob@y.org"]).contains("FN:bob@y.org\r\n"), "no name: the address is shown")
let long = B.foldVCard("NOTE:" + String(repeating: "é", count: 60))
check(long.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 } && long.contains("\r\n ")
      && long.replacingOccurrences(of: "\r\n ", with: "") == "NOTE:" + String(repeating: "é", count: 60),
      "long lines folded at 75 bytes without splitting a character")

// README
var manifest = B.Manifest(created: when, appVersion: "1.0", mail: .everything, includesPrivateKeys: false, accounts: [])
var readme = B.readme(manifest)
check(readme.contains("preferences.json") && readme.contains("address-book.vcf") && readme.contains("learned.json")
      && readme.contains("Private keys were left out") && !readme.contains("Problems"), "README names every file")
manifest.includesPrivateKeys = true
manifest.problems = ["work@x.com: Archive: timed out"]
readme = B.readme(manifest)
check(readme.contains("unprotected") && readme.contains("- work@x.com: Archive: timed out"), "private keys warned; problems listed")
manifest.encrypted = true
manifest.smimeIdentities = 2
readme = B.readme(manifest)
check(readme.contains("locked with your passphrase") && readme.contains("your-smime-identities.p12 holds 2 S/MIME certificates")
      && !readme.contains("unprotected: anyone with\n    this file"), "encrypted: the keys and the .p12 explained")
manifest.encrypted = nil
manifest.smimeIdentities = nil
let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
manifest.created = Date(timeIntervalSince1970: 1_790_000_000)
manifest.accounts = [.init(id: UUID(), address: "a@x.com", folder: "accounts/a@x.com",
                           mailFiles: [.init(path: "mail/INBOX.mbox", serverFolder: "INBOX", messages: 12)])]
check((try? decoder.decode(B.Manifest.self, from: encoder.encode(manifest))) == manifest, "backup.json round trip")
check(B.learnedTables.contains("view_choices") && B.learnedTables.contains("junk_tokens") && !B.learnedTables.contains("messages"),
      "what's taken from the cache")

// Restoring: what's set, and lists merged
func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }
func list(_ data: Any?) -> [[String: Any]] { (data as? Data).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? [] }
let a1 = UUID().uuidString, a2 = UUID().uuidString, a3 = UUID().uuidString, t1 = UUID().uuidString
let backupPrefs: [String: Any] = [
    "accounts": json([["id": a1, "imapHost": "imap.gmail.com", "username": "me@gmail.com"],
                      ["id": a2, "imapHost": "localhost", "username": "test"]]),
    "nicknames": json([["id": "n1", "name": "family", "addresses": "a@x.com"]]),
    "forgottenAddresses": json(["Old@x.com", "spam@y.com"]),
    "rules": json([["name": "Bills"]]), "showCommandBar": false,
    "encryptCache": true, "pgpOwnKeys": json([]), "currentAccountID": a1]
let currentPrefs: [String: Any] = [
    "accounts": json([["id": t1, "imapHost": "localhost", "username": "test"],      // the same test server, made anew
                      ["id": a3, "imapHost": "imap.work.com", "username": "me"],     // only here
                      ["id": a1, "imapHost": "imap.gmail.com", "username": "me@gmail.com", "displayName": "here"]]),
    "nicknames": json([["id": "n2", "name": "team", "addresses": "b@x.com"], ["id": "n1", "name": "fam", "addresses": "old@x.com"]]),
    "forgottenAddresses": json(["old@x.com", "here@z.com"]),
    "rules": json([["name": "Mine"]])]
var restored = B.preferencesToRestore(backup: backupPrefs, current: currentPrefs, settings: true, addresses: true)
check(restored["encryptCache"] == nil && restored["pgpOwnKeys"] == nil && restored["currentAccountID"] == nil,
      "cache encryption, PGP key list, and the account on screen never set")
let accountsBack = list(restored["accounts"]).compactMap { $0["id"] as? String }
check(accountsBack == [a1, a2, a3], "accounts: the backup's, then those only here; the same server and user is one account (\(accountsBack.count))")
check(list(restored["accounts"]).first?["displayName"] == nil, "an account in both: as the backup has it")
check(list(restored["nicknames"]).compactMap { $0["id"] as? String } == ["n1", "n2"]
      && list(restored["nicknames"]).first?["name"] as? String == "family", "groups merged by id, the backup's winning")
let forgottenBack = (restored["forgottenAddresses"] as? Data).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String] }
check(forgottenBack == ["Old@x.com", "spam@y.com", "here@z.com"], "forgotten addresses: both, once whatever the case")
check(list(restored["rules"]).first?["name"] as? String == "Bills" && restored["showCommandBar"] as? Bool == false,
      "other settings replaced")
restored = B.preferencesToRestore(backup: backupPrefs, current: currentPrefs, settings: false, addresses: true)
check(Set(restored.keys) == ["nicknames", "forgottenAddresses"], "address book only (\(restored.keys.sorted()))")
restored = B.preferencesToRestore(backup: backupPrefs, current: currentPrefs, settings: true, addresses: false)
check(restored["nicknames"] == nil && restored["rules"] != nil && restored["accounts"] != nil, "settings only")
restored = B.preferencesToRestore(backup: backupPrefs, current: [:], settings: true, addresses: true)
check(list(restored["accounts"]).count == 2, "nothing here yet: the backup's as they are")

// Private keys in an .asc file
let asc = "-----BEGIN PGP PRIVATE KEY BLOCK-----\nabc\n-----END PGP PRIVATE KEY BLOCK-----\n\n-----BEGIN PGP PRIVATE KEY BLOCK-----\ndef\n-----END PGP PRIVATE KEY BLOCK-----\n"
let blocks = B.armoredBlocks(asc)
check(blocks.count == 2 && blocks[1].contains("def") && blocks[0].hasPrefix("-----BEGIN") && blocks[0].hasSuffix("BLOCK-----\n"),
      "each private key block found")
check(B.armoredBlocks("nothing here").isEmpty && B.armoredBlocks("-----BEGIN PGP PRIVATE KEY BLOCK-----\ncut off").isEmpty,
      "none, or a cut-off one: nothing")

// Month by month (automatic backups)
let utc = { (y: Int, m: Int, d: Int, h: Int) -> Date in
    var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
    return c.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
}
check(B.month(of: utc(2026, 10, 31, 23)) == "2026-10" && B.month(of: utc(2026, 11, 1, 0)) == "2026-11" && B.month(of: nil) == "undated",
      "months in UTC; no date is undated")
let grouped = B.byMonth([(9, utc(2026, 10, 2, 0)), (3, utc(2025, 1, 5, 0)), (7, nil), (4, utc(2026, 10, 1, 0)), (5, utc(2025, 1, 9, 0))])
check(grouped.map(\.month) == ["2025-01", "2026-10", "undated"] && grouped.map(\.uids) == [[3, 5], [4, 9], [7]],
      "grouped oldest first, undated last, UIDs in order")
check(B.byMonth([]).isEmpty, "no mail, no months")
let print1 = B.fingerprint(uidValidity: 7, uids: [1, 2, 3])
check(print1 == B.fingerprint(uidValidity: 7, uids: [1, 2, 3]) && print1.count == 64, "a fingerprint is stable")
check(print1 != B.fingerprint(uidValidity: 8, uids: [1, 2, 3]) && print1 != B.fingerprint(uidValidity: 7, uids: [1, 2])
      && print1 != B.fingerprint(uidValidity: 7, uids: [1, 2, 4]) && print1 != B.fingerprint(uidValidity: nil, uids: [1, 2, 3])
      && B.fingerprint(uidValidity: 7, uids: [1, 23]) != B.fingerprint(uidValidity: 7, uids: [12, 3]),
      "a new UIDVALIDITY, a deleted or different message: a new fingerprint")
check(B.monthPath(folderPath: "Work/2024.mbox", month: "2026-10") == "Work/2024/2026-10.mbox"
      && B.monthPath(folderPath: "INBOX.mbox", month: "undated") == "INBOX/undated.mbox", "a month under its folder's path")
check(B.sealedMonthPath(folder: 3, month: 42) == "mail/0003-0042.mbox.gpg", "sealed months say nothing about what's in them")

let account = UUID()
let key = B.MonthIndex.key(account: account, serverFolder: "INBOX", month: "2026-10")
check(key != B.MonthIndex.key(account: UUID(), serverFolder: "INBOX", month: "2026-10")
      && key != B.MonthIndex.key(account: account, serverFolder: "INBOX", month: "2026-09")
      && key != B.MonthIndex.key(account: account, serverFolder: "Sent", month: "2026-10"), "a month's key: account, folder, month")
var index = B.MonthIndex(backup: "dumbmail Backup 2026-11-03 0300", sealed: true)
index.months[key] = .init(fingerprint: print1, path: "mail/0001-0010.mbox.gpg", size: 1234)
check(index.reusable(key, fingerprint: print1, previous: "dumbmail Backup 2026-11-03 0300", sealed: true)?.path == "mail/0001-0010.mbox.gpg",
      "the same month in the backup before: shared")
check(index.reusable(key, fingerprint: print1, previous: "dumbmail Backup 2026-11-02 0300", sealed: true) == nil
      && index.reusable(key, fingerprint: print1, previous: nil, sealed: true) == nil,
      "a different backup before (or none): not shared")
check(index.reusable(key, fingerprint: print1, previous: "dumbmail Backup 2026-11-03 0300", sealed: false) == nil,
      "encrypted then, plain now: not shared")
check(index.reusable(key, fingerprint: B.fingerprint(uidValidity: 7, uids: [1, 2, 3, 4]), previous: "dumbmail Backup 2026-11-03 0300", sealed: true) == nil
      && index.reusable(B.MonthIndex.key(account: account, serverFolder: "INBOX", month: "2026-11"), fingerprint: print1,
                        previous: "dumbmail Backup 2026-11-03 0300", sealed: true) == nil,
      "new mail in the month, or a month not there before: written")
check((try? JSONDecoder().decode(B.MonthIndex.self, from: JSONEncoder().encode(index))) == index, "the index round trip")

var monthly = B.Manifest(created: Date(timeIntervalSince1970: 1_790_000_000), appVersion: "1.1", mail: .here, includesPrivateKeys: false, accounts: [
    .init(id: account, address: "me@x.com", folder: "accounts/me@x.com",
          mailFiles: [.init(path: "mail/INBOX/2026-10.mbox", serverFolder: "INBOX", messages: 3, month: "2026-10", fingerprint: print1, title: "Inbox")])])
check(monthly.isMonthly && !manifest.isMonthly, "monthly or not")
readme = B.readme(monthly)
check(readme.contains("The mail is split by month") && readme.contains("mail/Inbox/2026-10.mbox")
      && !readme.contains("Which mail file is which"), "plain monthly README")
check((try? decoder.decode(B.Manifest.self, from: encoder.encode(monthly))) == monthly, "backup.json round trip with months")
let olderJSON = Data(#"{"path":"mail/INBOX.mbox","serverFolder":"INBOX","messages":12}"#.utf8)
check((try? decoder.decode(B.Manifest.MailFile.self, from: olderJSON))?.month == nil, "an older backup's mail files still read")
monthly.encrypted = true
monthly.sealedMail = true
monthly.accounts[0].mailFiles = [.init(path: "mail/0001-0001.mbox.gpg", serverFolder: "INBOX", messages: 1, month: "2026-10", fingerprint: print1, title: "Inbox"),
                                 .init(path: "mail/0002-0001.mbox.gpg", serverFolder: "Work/2024", messages: 3, month: "undated", fingerprint: print1, title: "Work/2024")]
readme = B.readme(monthly)
check(readme.contains("mail/0001-0001.mbox.gpg  me@x.com: Inbox, 2026-10, 1 message\n")
      && readme.contains("mail/0002-0001.mbox.gpg  me@x.com: Work/2024, undated, 3 messages\n")
      && readme.contains("gpg --decrypt 0001-0001.mbox.gpg"), "sealed README: which file is which, and how to open one")
let outside = B.sealedReadme(monthly)
check(outside.contains("backup.tar.gpg") && outside.contains("gpg --decrypt mail/0001-0001.mbox.gpg")
      && !outside.contains("me@x.com") && !outside.contains("Inbox") && !outside.contains("Work"),
      "the README outside the archive names no account or folder")

print(fails == 0 ? "ALL PASSED" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
