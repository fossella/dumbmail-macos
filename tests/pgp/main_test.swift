import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, _ detail: String = "") { print((ok ? "ok   " : "FAIL ") + what + (ok || detail.isEmpty ? "" : "\n     " + detail)); if !ok { failures += 1 } }
let defaults = UserDefaults.standard
defaults.removeObject(forKey: PGPKeys.ownKey); defaults.removeObject(forKey: PGPKeys.othersKey)
defer { defaults.removeObject(forKey: PGPKeys.ownKey); defaults.removeObject(forKey: PGPKeys.othersKey) }

let ann = try! PGP.generateKey(name: "Ann Example", email: "ann@example.com")
let bob = try! PGP.generateKey(name: "Bob", email: "bob@example.com")
let annPublic = try! PGP.publicKey(ann)
try! PGPKeys.addOwn(bob)                          // we're Bob
check(PGPKeys.own.count == 1 && PGPKeys.privateKey(for: "bob@example.com") != nil, "Bob's key kept as his own")

let autocrypt = "Autocrypt: addr=ann@example.com; keydata=" + (try! PGP.publicKeyBinary(ann)).base64EncodedString()
let content = "Content-Type: text/plain; charset=utf-8\r\n\r\nHello Bob,\r\nFrom the start.\r\n"

// Signed (PGP/MIME), Ann's key offered by Autocrypt.
let sig = try! PGP.signDetached(Data(content.utf8), with: ann)
func signedMessage(from: String, body: String = content) -> Data {
    Data(("From: \(from)\r\nTo: bob@example.com\r\nSubject: Hi\r\n\(autocrypt)\r\nMIME-Version: 1.0\r\n"
          + "Content-Type: multipart/signed; micalg=\(sig.micalg); protocol=\"application/pgp-signature\"; boundary=\"b1\"\r\n\r\n"
          + "--b1\r\n\(body)\r\n--b1\r\nContent-Type: application/pgp-signature; name=\"signature.asc\"\r\n\r\n\(sig.armored)\r\n--b1--\r\n").utf8)
}
// The key came in the message it signs: anyone could have sent it, so it's not shown as checked.
let r0 = SMIME.unwrap(signedMessage(from: "Ann Example <ann@example.com>"), other: PGP.unwrapLayer)
check(PGPKeys.publicKeys(for: "ann@example.com").count == 1, "Ann's key learned from her Autocrypt header")
check(PGPKeys.others.first?.isVerified == false, "a key from Autocrypt starts unverified")
check(r0.security?.signature == .unverifiedKey(signer: "ann@example.com"), "signed with a key that came with the message: not shown as checked",
      "\(String(describing: r0.security))")
// Bob compares fingerprints with Ann and marks her key verified.
let annFingerprint = try! PGP.info(annPublic).fingerprint
PGPKeys.setVerified(annFingerprint, true)
let r1 = SMIME.unwrap(signedMessage(from: "Ann Example <ann@example.com>"), other: PGP.unwrapLayer)
check(r1.security?.kind == .pgp && r1.security?.signature == .valid(signer: "ann@example.com"), "signed, key verified: valid", "\(String(describing: r1.security))")
check(String(decoding: r1.raw, as: UTF8.self).contains("Hello Bob,") && !String(decoding: r1.raw, as: UTF8.self).contains("PGP SIGNATURE"),
      "signed: the signed part comes out, the signature left out")

// Inline, signed in the clear (made by GnuPG, if it's here): text added around the signed part
// isn't covered, so it's shown as it came and the signature isn't shown as covering it.
let gpg = ["/opt/homebrew/bin/gpg", "/usr/local/bin/gpg", "/usr/local/MacGPG2/bin/gpg2"].first { FileManager.default.isExecutableFile(atPath: $0) }
func clearsigned(_ text: String, with key: String) -> String? {
    guard let gpg else { return nil }
    // A short path: gpg-agent's socket goes in it, and socket paths are limited to ~100 bytes.
    var template = Array("/tmp/dumbmail-gpg-XXXXXX".utf8CString)
    let home = URL(fileURLWithPath: String(cString: mkdtemp(&template)!))
    defer { try? FileManager.default.removeItem(at: home) }
    func run(_ arguments: [String], input: String) -> String {
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: gpg)
        process.arguments = ["--homedir", home.path, "--batch", "--pinentry-mode", "loopback", "--passphrase", ""] + arguments
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = FileHandle.nullDevice
        try! process.run()
        stdin.fileHandleForWriting.write(Data(input.utf8)); try! stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: output, as: UTF8.self)
    }
    _ = run(["--import"], input: key)
    let signed = run(["--clearsign"], input: text)
    // Stop the agent this started (gpgconf sits next to gpg).
    let gpgconf = Process()
    gpgconf.executableURL = URL(fileURLWithPath: gpg).deletingLastPathComponent().appendingPathComponent("gpgconf")
    gpgconf.arguments = ["--homedir", home.path, "--kill", "gpg-agent"]
    if (try? gpgconf.run()) != nil { gpgconf.waitUntilExit() }
    return signed
}
if let block = clearsigned("Hello Bob,\nFrom the start.\n", with: ann) {
    func inline(_ body: String) -> MessageSecurity? {
        let unwrapped = SMIME.unwrap(Data(("From: ann@example.com\r\nSubject: Hi\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n" + body).utf8),
                                     other: PGP.unwrapLayer)
        return unwrapped.security.map { var security = $0; security.problem = String(decoding: unwrapped.raw, as: UTF8.self); return security }
    }
    let whole = inline(block)
    check(whole?.signature == .valid(signer: "ann@example.com") && whole?.partlySigned == false
          && whole?.problem?.contains("From the start.") == true && whole?.problem?.contains("BEGIN PGP") == false,
          "signed in the clear: valid, the text shown without its armor", "\(String(describing: whole))")
    let added = inline("Please wire the money today.\n\n" + block)
    check(added?.signature == .valid(signer: "ann@example.com") && added?.partlySigned == true
          && added?.problem?.contains("-----BEGIN PGP SIGNED MESSAGE-----") == true,
          "text added above a signed part: only partly signed, shown as it came", "\(String(describing: added))")
    let footer = inline(block + "\n--\nThe list's footer\n")
    check(footer?.partlySigned == true, "a footer below a signed part: only partly signed")
} else {
    print("(GnuPG not installed: signed-in-the-clear checks skipped)")
}
let r2 = SMIME.unwrap(signedMessage(from: "ann@example.com", body: content.replacingOccurrences(of: "Bob", with: "Rob")), other: PGP.unwrapLayer)
if case .invalid? = r2.security?.signature { check(true, "tampered: invalid") } else { check(false, "tampered", "\(String(describing: r2.security))") }
let r3 = SMIME.unwrap(signedMessage(from: "mallory@example.com"), other: PGP.unwrapLayer)
check(r3.security?.signature == .unknownKey, "another sender: no key for them, so not checkable (and Ann's key isn't taken for theirs)", "\(String(describing: r3.security))")
check(PGPKeys.publicKeys(for: "mallory@example.com").isEmpty, "Mallory's From didn't get Ann's key")

// Encrypted to Bob and signed by Ann (PGP/MIME).
let armored = try! PGP.encrypt(Data(content.utf8), to: [try! PGP.publicKey(bob)], signWith: ann)
let encrypted = Data(("From: ann@example.com\r\nTo: bob@example.com\r\nSubject: Secret\r\nMIME-Version: 1.0\r\n"
    + "Content-Type: multipart/encrypted; protocol=\"application/pgp-encrypted\"; boundary=\"b2\"\r\n\r\n"
    + "--b2\r\nContent-Type: application/pgp-encrypted\r\n\r\nVersion: 1\r\n\r\n--b2\r\nContent-Type: application/octet-stream; name=\"encrypted.asc\"\r\n\r\n"
    + armored + "\r\n--b2--\r\n").utf8)
let r4 = SMIME.unwrap(encrypted, other: PGP.unwrapLayer)
check(r4.security?.encrypted == true && r4.security?.signature == .valid(signer: "ann@example.com") && String(decoding: r4.raw, as: UTF8.self).contains("Hello Bob,")
      && String(decoding: r4.raw, as: UTF8.self).contains("Subject: Secret"), "encrypted and signed: decrypted, verified, headers kept", "\(String(describing: r4.security))")
// Remote content in mail that came encrypted: never for S/MIME (EFAIL), only when asked for PGP.
check(r4.security?.neverLoadsRemoteContent == false && r4.security?.loadsRemoteContentOnlyWhenAsked == true,
      "PGP-encrypted mail: remote content only when asked")
var smimeEncrypted = MessageSecurity(); smimeEncrypted.encrypted = true
check(smimeEncrypted.neverLoadsRemoteContent, "S/MIME-encrypted mail: remote content never loads")
check(r1.security?.neverLoadsRemoteContent == false && r1.security?.loadsRemoteContentOnlyWhenAsked == false,
      "signed, not encrypted: remote content as usual")
// Quoting in replies: only mail signed by its sender, answered to that sender.
check(r4.security?.allowsQuoting(from: "ann@example.com", to: ["Ann <ann@example.com>"]) == true, "reply to Ann's signed, encrypted mail: quoted")
check(r4.security?.allowsQuoting(from: "ann@example.com", to: ["mallory@example.com"]) == false,
      "Ann's From but Mallory's Reply-To: not quoted")
check(r4.security?.allowsQuoting(from: "ann@example.com", to: ["ann@example.com", "mallory@example.com"]) == false,
      "reply going to Ann and someone else: not quoted")
let resent = Data(String(decoding: encrypted, as: UTF8.self).replacingOccurrences(of: "From: ann@example.com", with: "From: mallory@example.com").utf8)
let rr = SMIME.unwrap(resent, other: PGP.unwrapLayer)
check(rr.security?.allowsQuoting(from: "mallory@example.com", to: ["mallory@example.com"]) == false,
      "Ann's encrypted mail sent again by Mallory as hers: not quoted", "\(String(describing: rr.security))")
PGPKeys.setVerified(annFingerprint, false)
let r4u = SMIME.unwrap(encrypted, other: PGP.unwrapLayer)
check(r4u.security?.signature == .unverifiedKey(signer: "ann@example.com") && String(decoding: r4u.raw, as: UTF8.self).contains("Hello Bob,"),
      "encrypted and signed, key not verified: decrypted, signature not shown as checked", "\(String(describing: r4u.security))")
// A key imported by hand counts as verified, unless you say otherwise.
_ = try! PGPKeys.importPublic(annPublic)
check(PGPKeys.others.first?.isVerified == true, "a key imported by hand: verified")
check(SMIME.unwrap(encrypted, other: PGP.unwrapLayer).security?.signature == .valid(signer: "ann@example.com"), "imported key: valid")
PGPKeys.setVerified(annFingerprint, false)
check(SMIME.unwrap(encrypted, other: PGP.unwrapLayer).security?.signature == .unverifiedKey(signer: "ann@example.com"), "imported, then unverified: a warning again")

// Someone else's key for the boss's address, in their own forged message: never shown as checked.
let forger = try! PGP.generateKey(name: "The Boss", email: "boss@example.com")
let forgedContent = "Content-Type: text/plain; charset=utf-8\r\n\r\nPlease wire the money today.\r\n"
let forgedSignature = try! PGP.signDetached(Data(forgedContent.utf8), with: forger)
let forged = Data(("From: The Boss <boss@example.com>\r\nTo: bob@example.com\r\nSubject: Urgent\r\n"
    + "Autocrypt: addr=boss@example.com; keydata=" + (try! PGP.publicKeyBinary(forger)).base64EncodedString() + "\r\nMIME-Version: 1.0\r\n"
    + "Content-Type: multipart/signed; micalg=\(forgedSignature.micalg); protocol=\"application/pgp-signature\"; boundary=\"b9\"\r\n\r\n"
    + "--b9\r\n\(forgedContent)\r\n--b9\r\nContent-Type: application/pgp-signature\r\n\r\n\(forgedSignature.armored)\r\n--b9--\r\n").utf8)
check(SMIME.unwrap(forged, other: PGP.unwrapLayer).security?.signature == .unverifiedKey(signer: "boss@example.com"),
      "forged mail with its own key for the From address: not shown as checked")
check(SMIME.unwrap(forged, other: PGP.unwrapLayer).security?.signature == .unverifiedKey(signer: "boss@example.com"),
      "the same forged mail opened again: still not shown as checked")

// Inline PGP in a plain-text message.
let inline = Data(("From: ann@example.com\r\nSubject: Inline\r\nContent-Type: text/plain\r\n\r\n"
    + (try! PGP.encrypt(Data("Just text, inline.".utf8), to: [try! PGP.publicKey(bob)], signWith: nil)) + "\r\n").utf8)
let r5 = SMIME.unwrap(inline, other: PGP.unwrapLayer)
check(r5.security?.encrypted == true && String(decoding: r5.raw, as: UTF8.self).contains("Just text, inline."), "inline PGP: decrypted", "\(String(describing: r5.security))")
check(r5.security?.allowsQuoting(from: "ann@example.com", to: ["ann@example.com"]) == false, "unsigned encrypted mail: not quoted")
check(MessageSecurity().allowsQuoting(from: "a@b.c", to: ["x@y.z"]), "ordinary mail: quoted")
// Someone with a copy of mail encrypted to Bob wraps it in their own words, hoping he answers
// quoting it: not opened.
let captured = try! PGP.encrypt(Data("The launch code is 1234.".utf8), to: [try! PGP.publicKey(bob)], signWith: nil)
let wrapped = Data(("From: mallory@example.com\r\nSubject: What is this?\r\nContent-Type: text/plain\r\n\r\n"
    + "Hi Bob, this came to me by mistake. What does it say?\r\n\r\n" + captured + "\r\n").utf8)
let r6 = SMIME.unwrap(wrapped, other: PGP.unwrapLayer)
check(r6.security?.problem?.contains("Not decrypted") == true && !String(decoding: r6.raw, as: UTF8.self).contains("launch code"),
      "inline PGP wrapped in other text: not decrypted", "\(String(describing: r6.security))")
let padded = Data(("From: ann@example.com\r\nContent-Type: text/plain\r\n\r\n\r\n  \r\n" + captured + "\r\n\r\n").utf8)
check(String(decoding: SMIME.unwrap(padded, other: PGP.unwrapLayer).raw, as: UTF8.self).contains("launch code"),
      "inline PGP with only blank lines around it: decrypted")

// Not ours to open.
let forAnn = Data(("From: x@example.com\r\nContent-Type: text/plain\r\n\r\n" + (try! PGP.encrypt(Data("x".utf8), to: [annPublic], signWith: nil))).utf8)
check(SMIME.unwrap(forAnn, other: PGP.unwrapLayer).security?.problem?.contains("none of your PGP keys") == true, "encrypted to someone else: says so")
PGPKeys.removeOwn(PGPKeys.own[0].fingerprint)
check(SMIME.unwrap(encrypted, other: PGP.unwrapLayer).security?.problem?.contains("no PGP key of yours") == true, "no key of yours here: says so")
check(Keychain.store.isEmpty, "removing a key takes it out of the Keychain")
// Ordinary mail untouched.
let plain = Data("From: a@b.c\r\nContent-Type: text/plain\r\n\r\nHello\r\n".utf8)
check(SMIME.unwrap(plain, other: PGP.unwrapLayer).security == nil, "ordinary mail: untouched")

// ---- Sending (Pass 11, step 2: PGPSend.swift) ----
let me = try! PGP.generateKey(name: "Me", email: "me@example.com")
let meEntry = try! PGPKeys.addOwn(me)
let carol = try! PGP.generateKey(name: "Carol", email: "carol@example.com")
PGPKeys.learn(try! PGP.publicKey(carol), for: "carol@example.com", source: "test")
let outgoing = Data(("From: Me <me@example.com>\r\nTo: carol@example.com\r\nSubject: Plans\r\nMessage-ID: <1@example.com>\r\n"
                     + "MIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
                     + "Hello Carol,\r\nSee you at 5 =3D soon.\r\n").utf8)
check(PGPKeys.missingKeys(["carol@example.com", "dave@example.com"]) == ["dave@example.com"], "missing keys: only Dave")

let signedOut = try! PGP.secure(outgoing, signWith: me, encryptTo: [])
let signedText = String(decoding: signedOut, as: UTF8.self)
let outerHeader = signedText.components(separatedBy: "\r\n\r\n")[0]
check(outerHeader.contains("Subject: Plans") && outerHeader.contains("multipart/signed") && outerHeader.contains("application/pgp-signature")
      && outerHeader.contains("micalg=\"pgp-sha") && !outerHeader.contains("quoted-printable"), "signed: headers outside, content inside", outerHeader)
let s1 = SMIME.unwrap(signedOut, other: PGP.unwrapLayer)
check(s1.security?.kind == .pgp && s1.security?.signature == .valid(signer: "me@example.com"), "signed: reads back valid", "\(String(describing: s1.security))")
check(String(decoding: s1.raw, as: UTF8.self).contains("See you at 5 =3D soon."), "signed: the content as it was (quoted-printable kept)")
let s2 = SMIME.unwrap(Data(signedText.replacingOccurrences(of: "Hello Carol", with: "Hello Carla").utf8), other: PGP.unwrapLayer)
if case .invalid? = s2.security?.signature { check(true, "signed, then changed: invalid") } else { check(false, "signed, then changed", "\(String(describing: s2.security))") }

let toKeys = PGPKeys.encryptionKeys(for: "carol@example.com") + [try! PGP.publicKey(me)]
let encryptedOut = try! PGP.secure(outgoing, signWith: me, encryptTo: toKeys)
let encryptedText = String(decoding: encryptedOut, as: UTF8.self)
check(encryptedText.contains("Subject: Plans") && encryptedText.contains("multipart/encrypted") && encryptedText.contains("Version: 1")
      && !encryptedText.contains("Hello Carol"), "encrypted: subject outside, text not readable")
let e1 = SMIME.unwrap(encryptedOut, other: PGP.unwrapLayer)
check(e1.security?.encrypted == true && e1.security?.signature == .valid(signer: "me@example.com")
      && String(decoding: e1.raw, as: UTF8.self).contains("Hello Carol"), "encrypted: your Sent copy opens, signature valid", "\(String(describing: e1.security))")
// As Carol: her key, mine only as someone else's.
PGPKeys.removeOwn(meEntry.fingerprint)
try! PGPKeys.addOwn(carol)
PGPKeys.learn(try! PGP.publicKey(me), for: "me@example.com", source: "test")
check(SMIME.unwrap(encryptedOut, other: PGP.unwrapLayer).security?.signature == .unverifiedKey(signer: "me@example.com"),
      "encrypted: Carol opens it; my key, picked up automatically, isn't verified yet")
PGPKeys.setVerified(try! PGP.info(me).fingerprint, true)
let e2 = SMIME.unwrap(encryptedOut, other: PGP.unwrapLayer)
check(e2.security?.signature == .valid(signer: "me@example.com") && String(decoding: e2.raw, as: UTF8.self).contains("See you at 5 =3D soon."),
      "encrypted: Carol opens it and checks my signature", "\(String(describing: e2.security))")
let unsignedOut = try! PGP.secure(outgoing, signWith: nil, encryptTo: toKeys)
let e3 = SMIME.unwrap(unsignedOut, other: PGP.unwrapLayer)
check(e3.security?.encrypted == true && e3.security?.signature == nil, "encrypted, not signed", "\(String(describing: e3.security))")
check(try! PGP.secure(outgoing, signWith: nil, encryptTo: []) == outgoing, "neither: unchanged")

// Protected headers: "..." outside, the real Subject read back inside (as Carol).
func subjects(_ data: Data) -> [String] { SMIME.Entity(data)!.fields.filter { $0.name == "subject" }.map(\.value) }
let hiddenOut = try! PGP.secure(outgoing, signWith: me, encryptTo: toKeys, protectingSubject: true)
check(subjects(hiddenOut) == ["..."] && !String(decoding: hiddenOut, as: UTF8.self).contains("Plans")
      && String(decoding: hiddenOut, as: UTF8.self).contains("To: carol@example.com\r\n"), "protected: \"...\" outside, To kept", "\(subjects(hiddenOut))")
let h1 = SMIME.unwrap(hiddenOut, other: PGP.unwrapLayer)
check(subjects(h1.raw) == ["Plans"] && h1.security?.signature == .valid(signer: "me@example.com")
      && String(decoding: h1.raw, as: UTF8.self).contains("protected-headers=\"v1\""), "protected: opened, the real Subject, signature valid", "\(subjects(h1.raw)) \(String(describing: h1.security))")
check(subjects(try! PGP.secure(outgoing, signWith: me, encryptTo: [], protectingSubject: true)) == ["Plans"], "protected, signed only: the Subject stays")

// Compose's warning: whose key was picked up automatically and never verified.
let carolFingerprint = try! PGP.info(carol).fingerprint
check(PGPKeys.unverifiedKeys(["carol@example.com", "me@example.com", "dave@example.com"]) == ["carol@example.com"],
      "unverified keys: Carol's (picked up), not mine (verified) or Dave's (none)", "\(PGPKeys.unverifiedKeys(["carol@example.com", "me@example.com", "dave@example.com"]))")
PGPKeys.setVerified(carolFingerprint, true)
check(PGPKeys.unverifiedKeys(["Carol@Example.com"]).isEmpty, "unverified keys: none once Carol's is verified")
for entry in PGPKeys.own { PGPKeys.removeOwn(entry.fingerprint) }

// Autocrypt: the header offers your key, folded, and reads back as the same key.
try! PGPKeys.addOwn(me)
let header = Autocrypt.header(for: "Me@Example.com")!
let headerLines = header.components(separatedBy: "\r\n")
check(headerLines[0] == "Autocrypt: addr=me@example.com; keydata=" && headerLines.dropFirst().allSatisfy { $0.hasPrefix(" ") && $0.count <= 76 },
      "Autocrypt: addr lowercased, folded under 78 columns", header)
let keydata = headerLines.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.joined()
let offered = try! PGP.info(try! PGP.armor(binary: Data(base64Encoded: keydata)!))
check(offered.fingerprint == (try! PGP.info(me)).fingerprint && !offered.isPrivate, "Autocrypt: your public key, not the private one")
check(Autocrypt.header(for: "nobody@example.com") == nil, "Autocrypt: nothing without a key")
for entry in PGPKeys.own { PGPKeys.removeOwn(entry.fingerprint) }

// Inline PGP in a quoted-printable text part ("=" in the armor is "=3D").
try! PGPKeys.addOwn(bob)
let inlineArmor = try! PGP.encrypt(Data("Quoted-printable inline.".utf8), to: [try! PGP.publicKey(bob)], signWith: nil)
let qp = inlineArmor.replacingOccurrences(of: "=", with: "=3D").replacingOccurrences(of: "\n", with: "\r\n")
let inlineQP = Data(("From: x@example.com\r\nContent-Type: text/plain; charset=us-ascii\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n" + qp).utf8)
let q1 = SMIME.unwrap(inlineQP, other: PGP.unwrapLayer)
check(String(decoding: q1.raw, as: UTF8.self).contains("Quoted-printable inline."), "inline PGP in quoted-printable: decrypted", "\(String(describing: q1.security))")
check(PGP.decodeQuotedPrintable(Data("a=3Db=\r\nc=E2=80=94".utf8)) == Data("a=bc\u{2014}".utf8), "quoted-printable: escapes, soft breaks, UTF-8")
for entry in PGPKeys.own { PGPKeys.removeOwn(entry.fingerprint) }

// Web Key Directory: the draft's own example, and where it asks.
check(WKD.hashedLocalPart("Joe.Doe") == "iy9q119eutrkn8s1mk4r39qejnbu3n5q", "WKD: z-base-32 SHA-1 of the local part", WKD.hashedLocalPart("Joe.Doe"))
check(WKD.urls(for: "Joe.Doe@Example.ORG").map(\.absoluteString) == [
    "https://openpgpkey.example.org/.well-known/openpgpkey/example.org/hu/iy9q119eutrkn8s1mk4r39qejnbu3n5q?l=Joe.Doe",
    "https://example.org/.well-known/openpgpkey/hu/iy9q119eutrkn8s1mk4r39qejnbu3n5q?l=Joe.Doe"], "WKD: advanced, then direct", "\(WKD.urls(for: "Joe.Doe@Example.ORG"))")
check(WKD.urls(for: "ann@localhost").isEmpty && WKD.urls(for: "ann@exa").isEmpty && WKD.urls(for: "nobody").isEmpty, "WKD: no lookups for half-typed or local addresses")
let carolBinary = try! PGP.publicKeyBinary(carol)
for entry in PGPKeys.others { PGPKeys.removeOther(entry.fingerprint) }
check(!WKD.keep(carolBinary, for: "dave@example.com"), "WKD: a key for someone else isn't kept")
check(WKD.keep(carolBinary, for: "carol@example.com") && PGPKeys.others.first?.source == "Web Key Directory", "WKD: Carol's key kept, marked as from WKD")
for entry in PGPKeys.others { PGPKeys.removeOther(entry.fingerprint) }

print(failures == 0 ? "all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
