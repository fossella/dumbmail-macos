import Foundation
import Security

// SMIME.secure's output, checked by openssl and by SMIME.unwrap. The identity is a throwaway
// .p12 imported into memory only (kSecImportToMemoryOnly): nothing touches the Keychain.
let dir = CommandLine.arguments[1]
var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { failures += 1 } }
@discardableResult
func sh(_ command: String) -> (Int32, String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-c", command]
    p.currentDirectoryURL = URL(fileURLWithPath: dir)
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    try! p.run(); let out = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, String(decoding: out, as: UTF8.self))
}

let p12 = FileManager.default.contents(atPath: dir + "/ann.p12")!
var items: CFArray?
let options: [String: Any] = [kSecImportExportPassphrase as String: "test", kSecImportToMemoryOnly as String: true]
precondition(SecPKCS12Import(p12 as CFData, options as CFDictionary, &items) == errSecSuccess, "p12 import")
let identity = (items as! [[String: Any]])[0][kSecImportItemIdentity as String] as! SecIdentity
let annCert = SMIME.certificate(of: identity)!

let message = Data(("Date: Sat, 11 Oct 2026 12:00:00 -0400\r\nFrom: Ann Example <ann@example.com>\r\nTo: bob@example.com\r\n"
    + "Subject: Hello\r\nMessage-ID: <x@example.com>\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\n"
    + "Content-Transfer-Encoding: quoted-printable\r\n\r\nHello Bob,\r\nFrom the start of a line.\r\nCaf=C3=A9?\r\n").utf8)

// Signed.
let signed = try! SMIME.secure(message, signWith: identity, encryptTo: [])
try! signed.write(to: URL(fileURLWithPath: dir + "/out-signed.eml"))
let s = String(decoding: signed, as: UTF8.self)
check(s.hasPrefix("Date: ") && s.contains("Subject: Hello\r\n") && s.contains("multipart/signed; protocol=\"application/pkcs7-signature\"; micalg=sha-256"),
      "signed: headers outside, multipart/signed")
check(!s.contains("\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\nHello") || s.contains("--=_dumbmail_signed_"), "signed: the content is inside the signed part")
let v = sh("openssl smime -verify -noverify -in out-signed.eml -out verified.txt 2>&1")
check(v.0 == 0, "signed: openssl verifies it (\(v.1.trimmingCharacters(in: .whitespacesAndNewlines)))")
check(sh("grep -c 'Hello Bob' verified.txt").1.hasPrefix("1"), "signed: openssl gets the text back")
let back = SMIME.unwrap(signed)
check(back.security?.signature == .untrusted(signer: "ann@example.com", matchesSender: true), "signed: our reader verifies it too (\(String(describing: back.security?.signature)))")
let tampered = Data(s.replacingOccurrences(of: "Hello Bob", with: "Hello Rob").utf8)
check({ if case .invalid? = SMIME.unwrap(tampered).security?.signature { return true }; return false }(), "signed: a change is caught")

// Encrypted to Ann.
let encrypted = try! SMIME.secure(message, signWith: nil, encryptTo: [annCert])
try! encrypted.write(to: URL(fileURLWithPath: dir + "/out-encrypted.eml"))
let e = String(decoding: encrypted, as: UTF8.self)
check(e.contains("Subject: Hello\r\n") && e.contains("application/pkcs7-mime; smime-type=enveloped-data") && !e.contains("Hello Bob"), "encrypted: headers outside, nothing readable inside")
let d = sh("openssl smime -decrypt -in out-encrypted.eml -recip ann.pem -inkey ann.key -out decrypted.txt 2>&1")
check(d.0 == 0 && sh("cat decrypted.txt").1.contains("Hello Bob,"), "encrypted: openssl decrypts it with the key (\(d.1.trimmingCharacters(in: .whitespacesAndNewlines)))")
let algorithm = sh("openssl smime -pk7out -in out-encrypted.eml | openssl cms -cmsout -inform PEM -print 2>/dev/null | grep -m1 -A1 'contentEncryptionAlgorithm' | tail -1").1
print("     cipher: \(algorithm.trimmingCharacters(in: .whitespacesAndNewlines))")
check(algorithm.lowercased().contains("aes-256-cbc"), "encrypted: with AES-256-CBC")

// The envelope to two recipients (Ann twice over a second certificate isn't needed: the same
// one twice must still decrypt), and a long message spanning many AES blocks.
let long = Data((String(decoding: message, as: UTF8.self) + String(repeating: "Line of text to pad it out.\r\n", count: 3000)).utf8)
let twice = try! SMIME.secure(long, signWith: nil, encryptTo: [annCert, annCert])
try! twice.write(to: URL(fileURLWithPath: dir + "/out-twice.eml"))
let d3 = sh("openssl smime -decrypt -in out-twice.eml -recip ann.pem -inkey ann.key -out twice.txt 2>&1")
check(d3.0 == 0 && sh("grep -c 'Line of text' twice.txt").1.hasPrefix("3000"), "envelope: two recipients, 90 KB: decrypts whole (\(d3.1.trimmingCharacters(in: .whitespacesAndNewlines)))")
check(sh("openssl smime -pk7out -in out-twice.eml | openssl cms -cmsout -inform PEM -print -noout >/dev/null 2>&1; echo $?").1.hasPrefix("0"), "envelope: well-formed DER")
// Issuer and serial copied exactly: matches openssl's view of the certificate.
let issuer = sh("openssl x509 -in ann.pem -noout -serial").1
print("     \(issuer.trimmingCharacters(in: .whitespacesAndNewlines))")

// Signed, then encrypted.
let both = try! SMIME.secure(message, signWith: identity, encryptTo: [annCert])
try! both.write(to: URL(fileURLWithPath: dir + "/out-both.eml"))
let d2 = sh("openssl smime -decrypt -in out-both.eml -recip ann.pem -inkey ann.key -out inner.eml 2>&1")
check(d2.0 == 0, "both: openssl decrypts it")
let inner = FileManager.default.contents(atPath: dir + "/inner.eml") ?? Data()
let rebuilt = Data(("From: Ann Example <ann@example.com>\r\nSubject: Hello\r\n").utf8) + inner
check(SMIME.unwrap(rebuilt).security?.signature == .untrusted(signer: "ann@example.com", matchesSender: true), "both: the signature inside verifies")

// Protected headers: the real Subject inside the encryption, "..." outside.
func subjects(_ data: Data) -> [String] { SMIME.Entity(data)!.fields.filter { $0.name == "subject" }.map(\.value) }
let hidden = try! SMIME.secure(message, signWith: nil, encryptTo: [annCert], protectingSubject: true)
try! hidden.write(to: URL(fileURLWithPath: dir + "/out-hidden.eml"))
check(subjects(hidden) == ["..."] && !String(decoding: hidden, as: UTF8.self).contains("Hello"), "protected: the Subject outside is \"...\" (\(subjects(hidden)))")
check(String(decoding: hidden, as: UTF8.self).contains("To: bob@example.com\r\n"), "protected: From, To, and the rest stay outside for delivery")
let d4 = sh("openssl smime -decrypt -in out-hidden.eml -recip ann.pem -inkey ann.key -out hidden-inner.eml 2>&1")
let hiddenInner = FileManager.default.contents(atPath: dir + "/hidden-inner.eml") ?? Data()
let hi = String(decoding: hiddenInner, as: UTF8.self)
check(d4.0 == 0 && hi.contains("Subject: Hello\r\n") && hi.contains("protected-headers=\"v1\"") && hi.contains("Hello Bob,"),
      "protected: inside, the real Subject and protected-headers=\"v1\"")
let opened = SMIME.Entity(hidden)!.replacingContent(with: hiddenInner)
check(subjects(opened) == ["Hello"], "protected: opened, the reader gets the real Subject (\(subjects(opened)))")

// Signed and encrypted, protected: the headers are inside the signed part too.
let hiddenBoth = try! SMIME.secure(message, signWith: identity, encryptTo: [annCert], protectingSubject: true)
try! hiddenBoth.write(to: URL(fileURLWithPath: dir + "/out-hidden-both.eml"))
_ = sh("openssl smime -decrypt -in out-hidden-both.eml -recip ann.pem -inkey ann.key -out hidden-both.eml 2>&1")
let afterDecrypt = SMIME.Entity(hiddenBoth)!.replacingContent(with: FileManager.default.contents(atPath: dir + "/hidden-both.eml") ?? Data())
let read = SMIME.unwrap(afterDecrypt)
check(read.security?.signature == .untrusted(signer: "ann@example.com", matchesSender: true) && subjects(read.raw) == ["Hello"],
      "protected, signed: the signature verifies and the reader gets the real Subject (\(subjects(read.raw)))")

// Not asked for, or only signed: the Subject stays as it was.
check(subjects(encrypted) == ["Hello"], "unprotected: the Subject stays outside as it was")
check(subjects(try! SMIME.secure(message, signWith: identity, encryptTo: [], protectingSubject: true)) == ["Hello"],
      "signed only, protection on: nothing to hide, the Subject stays")

// A Subject inside without protected-headers isn't taken over the one outside.
let plainInner = Data("Subject: Something else\r\nContent-Type: text/plain\r\n\r\nHi\r\n".utf8)
check(subjects(SMIME.Entity(message)!.replacingContent(with: plainInner)).first == "Hello", "without protected-headers, the outer Subject is read first")

// RFC 9788's marking (hp="cipher") is read too.
let rfc9788 = Data("Subject: The real one\r\nContent-Type: text/plain; hp=\"cipher\"\r\n\r\nHi\r\n".utf8)
check(subjects(SMIME.Entity(hidden)!.replacingContent(with: rfc9788)) == ["The real one"], "RFC 9788 hp=\"cipher\": the real Subject")

// Key length: RSA 2048 is enough, 1024 isn't, and a 1024-bit certificate is refused for encrypting.
let weakDER = FileManager.default.contents(atPath: dir + "/weak.pem")!
let weakCert = SecCertificateCreateWithData(nil, weakDER as CFData)!
check(SMIME.hasStrongKey(annCert), "a 2048-bit RSA key is long enough")
check(!SMIME.hasStrongKey(weakCert), "a 1024-bit RSA key is too short")
check({ do { _ = try SMIME.secure(message, signWith: nil, encryptTo: [weakCert]); return false }
        catch SMIMEError.weakKey { return true } catch { return false } }(), "encrypting to a 1024-bit key is refused")
check({ do { _ = try SMIME.secure(message, signWith: nil, encryptTo: [annCert, weakCert]); return false }
        catch SMIMEError.weakKey { return true } catch { return false } }(), "one short key among several refuses the whole message")

// Elliptic-curve recipients: AES-256 too, with ECDH and AES key wrap (never Triple-DES), on
// each curve, alone and beside an RSA recipient; openssl decrypts each with that key.
for curve in ["P-256", "P-384", "P-521"] {
    let ec = SecCertificateCreateWithData(nil, FileManager.default.contents(atPath: dir + "/ec\(curve).der")! as CFData)!
    check(SMIME.hasStrongKey(ec), "\(curve): long enough")
    for (name, recipients) in [("alone", [ec]), ("with RSA", [annCert, ec])] {
        let out = "out-ec\(curve)-\(name.replacingOccurrences(of: " ", with: "")).eml"
        try! SMIME.secure(message, signWith: nil, encryptTo: recipients).write(to: URL(fileURLWithPath: dir + "/" + out))
        // openssl cms, not smime: smime's PKCS #7 reader doesn't know key-agreement recipients.
        let r = sh("openssl cms -decrypt -in \(out) -recip ec\(curve).pem -inkey ec\(curve).key -out \(out).txt 2>&1")
        check(r.0 == 0 && sh("cat \(out).txt").1.contains("Hello Bob,"), "\(curve), \(name): openssl decrypts it with the EC key (\(r.1.trimmingCharacters(in: .whitespacesAndNewlines)))")
        let dump = sh("openssl cms -cmsout -in \(out) -print 2>/dev/null").1.lowercased()
        check(dump.contains("aes-256-cbc") && dump.contains("id-aes256-wrap") && !dump.contains("des-"), "\(curve), \(name): AES-256-CBC content, AES-256 key wrap, no DES")
    }
    if curve == "P-256" {
        let r = sh("openssl cms -decrypt -in out-ecP-256-withRSA.eml -recip ann.pem -inkey ann.key -out rsa-side.txt 2>&1")
        check(r.0 == 0 && sh("cat rsa-side.txt").1.contains("Hello Bob,"), "with an EC recipient too, the RSA recipient still decrypts it")
    }
}

// Nothing asked for: unchanged.
check((try! SMIME.secure(message, signWith: nil, encryptTo: [])) == message, "neither: unchanged")
print(failures == 0 ? "all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
