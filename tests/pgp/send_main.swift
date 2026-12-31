import Foundation
// Writes three PGP test messages from a throwaway "Ann" to test@localhost: signed (with her key
// in an Autocrypt header), encrypted to the given public key and signed, and inline-encrypted.
let recipient = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let out = CommandLine.arguments[2]
let ann = try! PGP.generateKey(name: "Ann Example", email: "ann@example.com")
let autocrypt = "Autocrypt: addr=ann@example.com; keydata=" + (try! PGP.publicKeyBinary(ann)).base64EncodedString()
let rfc5322: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"; return f }()
let head = "From: Ann Example <ann@example.com>\r\nTo: test@localhost\r\nDate: \(rfc5322.string(from: Date()))\r\n\(autocrypt)\r\nMIME-Version: 1.0\r\n"
let content = "Content-Type: text/plain; charset=utf-8\r\n\r\nHello,\r\nThis is a PGP test from Ann.\r\nCaf\u{00E9} at noon?\r\n"
let signature = try! PGP.signDetached(Data(content.utf8), with: ann)
let signed = head + "Subject: PGP test: signed\r\nContent-Type: multipart/signed; micalg=\(signature.micalg); protocol=\"application/pgp-signature\"; boundary=\"s1\"\r\n\r\n"
    + "--s1\r\n" + content + "\r\n--s1\r\nContent-Type: application/pgp-signature; name=\"signature.asc\"\r\n\r\n" + signature.armored + "\r\n--s1--\r\n"
let encrypted = head + "Subject: PGP test: encrypted and signed\r\nContent-Type: multipart/encrypted; protocol=\"application/pgp-encrypted\"; boundary=\"e1\"\r\n\r\n"
    + "--e1\r\nContent-Type: application/pgp-encrypted\r\n\r\nVersion: 1\r\n\r\n--e1\r\nContent-Type: application/octet-stream; name=\"encrypted.asc\"\r\n\r\n"
    + (try! PGP.encrypt(Data(content.utf8), to: [recipient], signWith: ann)) + "\r\n--e1--\r\n"
let inline = head + "Subject: PGP test: inline\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n"
    + (try! PGP.encrypt(Data("This inline message was encrypted to you.".utf8), to: [recipient], signWith: nil)) + "\r\n"
for (name, text) in [("1-signed", signed), ("2-encrypted", encrypted), ("3-inline", inline)] {
    try! text.write(toFile: "\(out)/\(name).eml", atomically: true, encoding: .utf8)
}
