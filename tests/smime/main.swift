import Foundation

func load(_ name: String) -> Data { FileManager.default.contents(atPath: CommandLine.arguments[1] + "/" + name)! }
/// As it would arrive by SMTP/IMAP: every line ending CRLF.
func crlf(_ d: Data) -> Data { SMIME.canonical(d) }
func text(_ d: Data) -> String { String(decoding: d, as: UTF8.self) }
var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { failures += 1 } }

// 1. Detached signature, certificate from a CA this Mac doesn't trust.
let signed = crlf(load("signed.eml"))
let r1 = SMIME.unwrap(signed)
check(r1.security?.signature == .untrusted(signer: "ann@example.com", matchesSender: true), "detached: intact, untrusted issuer, signer = sender (\(String(describing: r1.security?.signature)))")
check(text(r1.raw).contains("Hello Bob,") && text(r1.raw).contains("Subject: Signed hello") && !text(r1.raw).contains("pkcs7-signature"),
      "detached: the signed part comes out with the message's headers, the signature left out")
check(text(r1.raw).contains("Content-Type: text/plain; charset=utf-8"), "detached: the part's own Content-Type replaces multipart/signed")

// 2. Changed after signing.
var tampered = text(signed).replacingOccurrences(of: "Hello Bob,", with: "Hello Rob,")
let r2 = SMIME.unwrap(Data(tampered.utf8))
if case .invalid(let reason)? = r2.security?.signature { check(true, "tampered: \(reason)") } else { check(false, "tampered: \(String(describing: r2.security?.signature))") }

// 3. A different From than the certificate's address.
tampered = text(signed).replacingOccurrences(of: "From: ann@example.com", with: "From: Mallory <mallory@example.com>")
let r3 = SMIME.unwrap(Data(tampered.utf8))
check(r3.security?.signature == .untrusted(signer: "ann@example.com", matchesSender: false), "other sender: noticed (\(String(describing: r3.security?.signature)))")

// 4. LF-only copy (as some caches or exports keep it): still checks, since signed content is canonicalized.
let lf = Data(text(signed).replacingOccurrences(of: "\r\n", with: "\n").utf8)
check(SMIME.unwrap(lf).security?.signature == .untrusted(signer: "ann@example.com", matchesSender: true), "LF line endings: still verifies")

// 5. Opaque signed (application/pkcs7-mime; smime-type=signed-data).
let r5 = SMIME.unwrap(crlf(load("opaque.eml")))
check(r5.security?.signature == .untrusted(signer: "ann@example.com", matchesSender: true) && r5.security?.encrypted == false, "opaque: verified (\(String(describing: r5.security)))")
check(text(r5.raw).contains("Hello Bob,") && text(r5.raw).contains("Subject: Opaque hello"), "opaque: content extracted with the headers")

// 6. Encrypted to a certificate whose key isn't in this Mac's Keychain.
let r6 = SMIME.unwrap(crlf(load("encrypted.eml")))
check(r6.security?.encrypted == true && r6.security?.problem != nil, "encrypted, no key here: says so (\(r6.security?.problem ?? "nil"))")
check(r6.security?.neverLoadsRemoteContent == true, "encrypted: remote content never loads (EFAIL)")

// 7. Ordinary mail: untouched.
let plain = Data("From: a@b.c\r\nSubject: hi\r\nContent-Type: text/plain\r\n\r\nHello\r\n".utf8)
let r7 = SMIME.unwrap(plain)
check(r7.security == nil && r7.raw == plain, "ordinary mail: untouched")

// 8. Truncated signature part.
let cut = text(signed)
let short = String(cut.prefix(cut.count - 400))
check({ if case .invalid? = SMIME.unwrap(Data(short.utf8)).security?.signature { return true }; return false }(), "truncated: invalid, no crash")

// 9. Garbage in a pkcs7-mime body.
let junk = Data("From: a@b.c\r\nContent-Type: application/pkcs7-mime; smime-type=enveloped-data\r\nContent-Transfer-Encoding: base64\r\n\r\nAAAA////\r\n".utf8)
check(SMIME.unwrap(junk).security?.problem != nil, "garbage encrypted body: a problem, no crash")
print(failures == 0 ? "all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
