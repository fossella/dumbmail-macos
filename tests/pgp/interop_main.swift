import Foundation
// Interop with PGPy (an unrelated OpenPGP implementation): "emit" writes our keys, a detached
// signature, and a signed-and-encrypted message; "check" reads PGPy's and checks them here.
let dir = CommandLine.arguments[2]
func write(_ name: String, _ text: String) { try! text.write(toFile: dir + "/" + name, atomically: true, encoding: .utf8) }
func read(_ name: String) -> String { try! String(contentsOfFile: dir + "/" + name, encoding: .utf8) }
let data = Data("Content-Type: text/plain\r\n\r\nInterop hello\r\n".utf8)
if CommandLine.arguments[1] == "emit" {
    let ann = try! PGP.generateKey(name: "Ann", email: "ann@example.com")
    let bob = try! PGP.generateKey(name: "Bob", email: "bob@example.com")
    write("ann.pub.asc", try! PGP.publicKey(ann)); write("bob.sec.asc", bob); write("bob.pub.asc", try! PGP.publicKey(bob))
    try! data.write(to: URL(fileURLWithPath: dir + "/data.txt"))
    write("data.sig.asc", try! PGP.signDetached(data, with: ann).armored)
    write("msg.asc", try! PGP.encrypt(data, to: [try! PGP.publicKey(bob)], signWith: ann))
    // Whole PGP/MIME messages, as Dumbmail sends them (PGPSend.swift).
    let mail = Data(("From: ann@example.com\r\nTo: bob@example.com\r\nSubject: Interop\r\nMIME-Version: 1.0\r\n"
                     + "Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
                     + "Interop mail =3D fine\r\n").utf8)
    try! PGP.secure(mail, signWith: ann, encryptTo: []).write(to: URL(fileURLWithPath: dir + "/signed.eml"))
    try! PGP.secure(mail, signWith: ann, encryptTo: [try! PGP.publicKey(bob)]).write(to: URL(fileURLWithPath: dir + "/encrypted.eml"))
    print("emitted")
} else {
    var failures = 0
    func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { failures += 1 } }
    let pyPublic = read("py.pub.asc")
    let theirData = try! Data(contentsOf: URL(fileURLWithPath: dir + "/py-data.txt"))
    check(PGP.verifyDetached(theirData, signature: read("py.sig.asc"), keys: [pyPublic]).valid, "we verify PGPy's detached signature")
    let out = try? PGP.decrypt(read("py-msg.asc"), keys: [read("bob.sec.asc")], verifyWith: [pyPublic])
    check(out?.data == theirData, "we decrypt PGPy's message to Bob")
    check(out?.verification?.valid == true, "and verify PGPy's signature inside it")
    // PGPy's cleartext-signed mail, quoted-printable, read as the app reads mail.
    UserDefaults.standard.removeObject(forKey: PGPKeys.othersKey)
    PGPKeys.learn(pyPublic, for: "py@example.com", source: "test")
    let cleartext = SMIME.unwrap(try! Data(contentsOf: URL(fileURLWithPath: dir + "/py-cleartext.eml")), other: PGP.unwrapLayer)
    let shown = String(decoding: cleartext.raw, as: UTF8.self)
    check(cleartext.security?.signature == .valid(signer: "py@example.com"), "we verify PGPy's cleartext-signed mail (quoted-printable)")
    check(shown.contains("- a line starting with a dash") && shown.contains("5 = five") && !shown.contains("BEGIN PGP"), "and show its text, dashes unescaped")
    let changed = SMIME.unwrap(Data(String(decoding: try! Data(contentsOf: URL(fileURLWithPath: dir + "/py-cleartext.eml")), as: UTF8.self)
                                    .replacingOccurrences(of: "five", with: "six").utf8), other: PGP.unwrapLayer)
    if case .invalid? = changed.security?.signature { check(true, "a changed cleartext message: invalid") } else { check(false, "a changed cleartext message: invalid") }
    UserDefaults.standard.removeObject(forKey: PGPKeys.othersKey)
    exit(failures == 0 ? 0 : 1)
}
