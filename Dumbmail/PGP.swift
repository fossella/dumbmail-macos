import Foundation
import DumbmailPGP

/// OpenPGP (Pass 11): GopenPGP (Proton, MIT) through Dumbmail's Go wrapper (PGP/dumbmailpgp,
/// built into PGPKit by PGP/build.sh). This file: Swift calls for it, your keys and other
/// people's, and reading PGP/MIME (RFC 3156) and inline PGP (encrypted, or signed in the clear).
/// Sending is in PGPSend.swift.
nonisolated enum PGP {
    struct KeyInfo: Sendable, Equatable {
        let fingerprint: String
        let keyID: String
        let emails: [String]
        let name: String
        let isPrivate: Bool
        let isLocked: Bool
        let canEncrypt: Bool
        let isExpired: Bool
        let isRevoked: Bool
        /// Mail encrypted to it is post-quantum (an ML-KEM subkey), not only X25519 or RSA.
        let isQuantumSafe: Bool
        let created: Date
        var isUsable: Bool { !isExpired && !isRevoked }
    }

    struct Verification: Sendable, Equatable {
        let valid: Bool
        let signed: Bool
        let problem: String
    }

    /// A PGP step that failed. The library's own error text is never kept or shown: it can say
    /// which check failed (integrity, padding, a key) or describe the message or key. Shown to
    /// people is `description`: always the same sentence for the library's failures, or one of
    /// dumbmail's own messages.
    enum Failure: LocalizedError, CustomStringConvertible {
        /// The library refused or failed, for whatever reason.
        case library
        /// One of dumbmail's own checks, in its own words.
        case refused(String)
        var description: String {
            switch self {
            case .library: return String(localized: "The PGP step couldn\u{2019}t be completed.")
            case .refused(let text): return text
            }
        }
        var errorDescription: String? { description }
    }

    /// gomobile hands errors back through a pointer, not `throws`.
    private static func call<T>(_ body: (NSErrorPointer) -> T?) throws -> T {
        var error: NSError?
        let result = body(&error)
        if error != nil { throw Failure.library }
        guard let result else { throw Failure.library }
        return result
    }

    private static func json(_ keys: [String]) -> String {
        String(data: (try? JSONEncoder().encode(keys)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
    }

    // MARK: Backups with a passphrase (PGP/dumbmailpgp/archive.go)

    /// A folder as one passphrase-encrypted tar archive, as `gpg --symmetric` makes them.
    static func sealFolder(_ folder: URL, to file: URL, passphrase: String) throws {
        var error: NSError?
        _ = DumbmailpgpSealFolder(folder.path, file.path, passphrase, &error)
        if error != nil { throw Failure.library }
    }

    /// One file, encrypted the same way (an automatic backup's month of mail).
    static func sealFile(_ file: URL, to sealed: URL, passphrase: String) throws {
        var error: NSError?
        _ = DumbmailpgpSealFile(file.path, sealed.path, passphrase, &error)
        if error != nil { throw Failure.library }
    }

    /// Opens a `sealFolder` archive into `folder`; returns the folder it held.
    static func openArchive(_ file: URL, into folder: URL, passphrase: String) throws -> URL {
        var error: NSError?
        let top = DumbmailpgpOpenArchive(file.path, folder.path, passphrase, &error)
        // Any failure (wrong passphrase, failed integrity check, damaged file) is the same one.
        if error != nil { throw Failure.library }
        return URL(fileURLWithPath: top, isDirectory: true)
    }

    static func generateKey(name: String, email: String) throws -> String {
        try call { DumbmailpgpGenerateKey(name, email, $0) }
    }

    static func publicKey(_ armored: String) throws -> String {
        try call { DumbmailpgpPublicKey(armored, $0) }
    }

    static func publicKeyBinary(_ armored: String) throws -> Data {
        try call { DumbmailpgpPublicKeyBinary(armored, $0) }
    }

    static func armor(binary: Data) throws -> String {
        try call { DumbmailpgpArmorBinaryKey(binary, $0) }
    }

    static func info(_ armored: String) throws -> KeyInfo {
        let info: DumbmailpgpKeyInfo = try call { DumbmailpgpInfo(armored, $0) }
        return KeyInfo(fingerprint: info.fingerprint, keyID: info.keyID,
                       emails: info.emails.split(separator: "\n").map(String.init), name: info.name,
                       isPrivate: info.isPrivate, isLocked: info.isLocked, canEncrypt: info.canEncrypt,
                       isExpired: info.isExpired, isRevoked: info.isRevoked, isQuantumSafe: info.quantumSafe,
                       created: Date(timeIntervalSince1970: TimeInterval(info.created)))
    }

    /// An unlocked private key with a post-quantum subkey added (the same key, fingerprint and
    /// all); returned as it is if it has one.
    static func addQuantumSubkey(_ privateArmored: String) throws -> String {
        try call { DumbmailpgpAddQuantumSubkey(privateArmored, $0) }
    }

    static func unlock(_ armored: String, passphrase: String) throws -> String {
        try call { DumbmailpgpUnlock(armored, passphrase, $0) }
    }

    static func signDetached(_ data: Data, with privateKey: String) throws -> (armored: String, micalg: String) {
        let signature: DumbmailpgpSignature = try call { DumbmailpgpSignDetached(privateKey, data, $0) }
        return (signature.armored, signature.micalg)
    }

    static func verifyDetached(_ data: Data, signature: String, keys: [String]) -> Verification {
        guard let result = DumbmailpgpVerifyDetached(json(keys), data, signature) else {
            return Verification(valid: false, signed: true, problem: String(localized: "the signature couldn\u{2019}t be checked"))
        }
        return Verification(valid: result.valid, signed: result.signed_, problem: result.problem)
    }

    static func encrypt(_ data: Data, to keys: [String], signWith privateKey: String?) throws -> String {
        try call { DumbmailpgpEncrypt(json(keys), privateKey ?? "", data, $0) }
    }

    /// The plaintext, and what its signature said (nil: no keys to check it with).
    static func decrypt(_ armored: String, keys: [String], verifyWith: [String]) throws -> (data: Data, verification: Verification?) {
        let result: DumbmailpgpDecryption = try call { DumbmailpgpDecrypt(json(keys), json(verifyWith), armored, $0) }
        let verification = result.verification.map { Verification(valid: $0.valid, signed: $0.signed_, problem: $0.problem) }
        return (result.data ?? Data(), verification)
    }

    /// A cleartext-signed message's text, and what its signature said.
    static func verifyCleartext(_ armored: String, keys: [String]) throws -> (text: String, verification: Verification) {
        let result: DumbmailpgpCleartext = try call { DumbmailpgpVerifyCleartext(json(keys), armored, $0) }
        let verification = result.verification.map { Verification(valid: $0.valid, signed: $0.signed_, problem: $0.problem) }
            ?? Verification(valid: false, signed: true, problem: String(localized: "the signature couldn\u{2019}t be checked"))
        return (result.text, verification)
    }

    /// "ABCD 1234 …": a fingerprint in groups of four, for people to compare.
    static func spaced(_ fingerprint: String) -> String {
        stride(from: 0, to: fingerprint.count, by: 4).map { start -> String in
            let from = fingerprint.index(fingerprint.startIndex, offsetBy: start)
            let to = fingerprint.index(from, offsetBy: 4, limitedBy: fingerprint.endIndex) ?? fingerprint.endIndex
            return String(fingerprint[from..<to])
        }.joined(separator: " ")
    }
}

// MARK: - Keys

/// Your keys (private halves in the Keychain, as "Dumbmail PGP <fingerprint>") and other
/// people's public keys (in preferences: public, so nothing to hide).
nonisolated enum PGPKeys {
    struct Entry: Codable, Sendable, Equatable, Identifiable {
        let fingerprint: String
        let emails: [String]
        let name: String
        let created: Date
        /// Other people's: the armored public key, and where it came from.
        var armored: String?
        var source: String?
        /// You marked it verified, or not (Settings ▸ Privacy), having compared its fingerprint
        /// with its owner some other way. Nil: you haven't said.
        var verified: Bool?
        var id: String { fingerprint }

        /// A key you vouched for: marked verified, or imported by hand (unless you've said
        /// otherwise). One picked up automatically (Autocrypt, an attached key, Web Key
        /// Directory) isn't: anyone can send a key with any address on it.
        var isVerified: Bool { verified ?? (source == "imported") }
    }

    static let ownKey = "pgpOwnKeys"
    static let othersKey = "pgpPublicKeys"

    private static func keychainName(_ fingerprint: String) -> String { "Dumbmail PGP \(fingerprint)" }

    private static func load(_ key: String) -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return list
    }

    private static func save(_ list: [Entry], _ key: String) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
        Task { @MainActor in NotificationCenter.default.post(name: .pgpKeysDidChange, object: nil) }
    }

    // MARK: Yours

    static var own: [Entry] { load(ownKey) }

    static func privateKey(_ fingerprint: String) -> String? {
        Keychain.password(for: keychainName(fingerprint))
    }

    /// Every private key here (for decrypting).
    static var allPrivateKeys: [String] { own.compactMap { privateKey($0.fingerprint) } }

    /// Your key for an address (the newest, if several).
    static func ownEntry(for address: String) -> Entry? {
        own.filter { $0.emails.contains(address.lowercased()) }.max { $0.created < $1.created }
    }

    /// Your private key for an address (the newest, if several).
    static func privateKey(for address: String) -> String? {
        own.filter { $0.emails.contains(address.lowercased()) }.sorted { $0.created > $1.created }
            .lazy.compactMap { privateKey($0.fingerprint) }.first
    }

    /// Keeps a private key (unlocked) and lists it as yours.
    @discardableResult
    static func addOwn(_ armored: String) throws -> Entry {
        let info = try PGP.info(armored)
        guard info.isPrivate, !info.isLocked else { throw PGP.Failure.refused(String(localized: "That isn\u{2019}t an unlocked private key.")) }
        guard Keychain.setPassword(armored, for: keychainName(info.fingerprint)) else {
            throw PGP.Failure.refused(String(localized: "The Keychain wouldn\u{2019}t keep the key."))
        }
        let entry = Entry(fingerprint: info.fingerprint, emails: info.emails, name: info.name, created: info.created)
        save(own.filter { $0.fingerprint != entry.fingerprint } + [entry], ownKey)
        return entry
    }

    /// Gives one of your keys a post-quantum subkey (PGP.addQuantumSubkey). Its public half goes
    /// out with your mail (Autocrypt) as before, so people's apps pick up the new subkey.
    static func upgradeOwn(_ fingerprint: String) throws {
        guard let armored = privateKey(fingerprint) else {
            throw PGP.Failure.refused(String(localized: "That key wasn\u{2019}t in the Keychain."))
        }
        try addOwn(PGP.addQuantumSubkey(armored))
    }

    /// Whether mail encrypted to a key here is post-quantum.
    static func isQuantumSafe(_ entry: Entry) -> Bool {
        guard let armored = entry.armored ?? privateKey(entry.fingerprint) else { return false }
        return (try? PGP.info(armored))?.isQuantumSafe ?? false
    }

    static func removeOwn(_ fingerprint: String) {
        Keychain.deletePassword(for: keychainName(fingerprint))
        save(own.filter { $0.fingerprint != fingerprint }, ownKey)
    }

    // MARK: Other people's

    static var others: [Entry] { load(othersKey) }

    /// Public keys for an address: other people's, and your own (to encrypt to yourself).
    static func publicKeys(for address: String) -> [String] {
        let address = address.lowercased()
        let theirs = others.filter { $0.emails.contains(address) }.compactMap(\.armored)
        let mine = own.filter { $0.emails.contains(address) }.compactMap { privateKey($0.fingerprint).flatMap { try? PGP.publicKey($0) } }
        return theirs + mine
    }

    /// Public keys for checking `address`'s signatures, split by whether you vouched for them
    /// (your own keys count as vouched for).
    static func signatureKeys(for address: String) -> (verified: [String], unverified: [String]) {
        let address = address.lowercased()
        let theirs = others.filter { $0.emails.contains(address) }
        let mine = own.filter { $0.emails.contains(address) }.compactMap { privateKey($0.fingerprint).flatMap { try? PGP.publicKey($0) } }
        return (theirs.filter(\.isVerified).compactMap(\.armored) + mine, theirs.filter { !$0.isVerified }.compactMap(\.armored))
    }

    /// Marks someone's key verified (or not), after comparing fingerprints with its owner.
    static func setVerified(_ fingerprint: String, _ verified: Bool) {
        var list = others
        guard let index = list.firstIndex(where: { $0.fingerprint == fingerprint }) else { return }
        list[index].verified = verified
        save(list, othersKey)
    }

    /// Keeps someone's public key, if it's usable and says it's for `address` (when given).
    /// A key already kept for an address isn't replaced by a different one without asking. The
    /// same key is, when it now has a post-quantum subkey and the copy kept doesn't (its owner
    /// upgraded it); never the other way.
    @discardableResult
    static func learn(_ armored: String, for address: String? = nil, source: String) -> Bool {
        guard let info = try? PGP.info(armored), info.isUsable,
              let publicArmored = info.isPrivate ? (try? PGP.publicKey(armored)) : armored else { return false }
        if let address, !info.emails.contains(address.lowercased()) { return false }
        var list = others
        if let index = list.firstIndex(where: { $0.fingerprint == info.fingerprint }) {
            guard info.isQuantumSafe, !isQuantumSafe(list[index]) else { return false }
            list[index].armored = publicArmored
            save(list, othersKey)
            return true
        }
        if address != nil, list.contains(where: { !Set($0.emails).isDisjoint(with: info.emails) }) { return false }
        list.append(Entry(fingerprint: info.fingerprint, emails: info.emails, name: info.name, created: info.created,
                          armored: publicArmored, source: source))
        save(list, othersKey)
        return true
    }

    /// Adds a public key by hand (Settings), whatever was kept for its addresses before.
    static func importPublic(_ armored: String) throws -> Entry {
        let info = try PGP.info(armored)
        let publicArmored = info.isPrivate ? try PGP.publicKey(armored) : armored
        let entry = Entry(fingerprint: info.fingerprint, emails: info.emails, name: info.name, created: info.created,
                          armored: publicArmored, source: "imported")
        save(others.filter { $0.fingerprint != info.fingerprint } + [entry], othersKey)
        return entry
    }

    static func removeOther(_ fingerprint: String) {
        save(others.filter { $0.fingerprint != fingerprint }, othersKey)
    }
}

extension Notification.Name {
    /// A PGP key was added or removed (yours or someone else's).
    static let pgpKeysDidChange = Notification.Name("pgpKeysDidChange")
}

// MARK: - Reading (PGP/MIME, RFC 3156; and inline PGP)

extension PGP {
    /// One layer of PGP: signed (multipart/signed with a pgp-signature), encrypted
    /// (multipart/encrypted), or an inline "BEGIN PGP MESSAGE" in plain text. Nil if none.
    /// Keys the sender offers (Autocrypt, an attached key) are learned first, matching their From.
    static func unwrapLayer(_ raw: Data, into security: inout MessageSecurity) -> Data? {
        guard let message = SMIME.Entity(raw) else { return nil }
        let from = SMIME.addressIn(message.header("from"))
        learnOfferedKeys(message, sender: from)
        let type = message.contentType
        let protocolName = (type.params["protocol"] ?? "").lowercased()

        if type.type == "multipart/signed", protocolName == "application/pgp-signature" {
            security.kind = .pgp
            guard let boundary = type.params["boundary"], let parts = message.multipartParts(boundary: boundary), parts.count >= 2,
                  let signaturePart = SMIME.Entity(parts[1]) else {
                security.signature = .invalid(String(localized: "The signed message is incomplete."))
                return nil
            }
            let signed = SMIME.canonical(parts[0])
            security.signature = checkSignature(from: from) { verifyDetached(signed, signature: signaturePart.bodyText, keys: $0) }
            return message.replacingContent(with: parts[0])
        }

        if type.type == "multipart/encrypted", protocolName == "application/pgp-encrypted" {
            security.kind = .pgp
            security.encrypted = true
            guard let boundary = type.params["boundary"], let parts = message.multipartParts(boundary: boundary), parts.count >= 2,
                  let payload = SMIME.Entity(parts[1]) else {
                security.problem = String(localized: "The encrypted message is incomplete.")
                return nil
            }
            return decryptInto(message, armored: payload.bodyText, from: from, security: &security)
        }

        // Inline: a plain-text message whose text is a PGP message, or is signed in the clear.
        guard type.type == "text/plain" || message.header("content-type").isEmpty else { return nil }
        let text = decodedText(message)
        if let start = text.range(of: "-----BEGIN PGP MESSAGE-----"),
           let end = text.range(of: "-----END PGP MESSAGE-----") {
            security.kind = .pgp
            security.encrypted = true
            // Only a message that is nothing but the encrypted text is opened. Someone who has
            // a copy of mail encrypted to you can wrap it in words of their own and hope you
            // answer, quoting it: then they'd have it readable.
            let around = text[..<start.lowerBound] + text[end.upperBound...]
            guard around.allSatisfy(\.isWhitespace) else {
                security.problem = String(localized: "Not decrypted: encrypted text came mixed in with other text. Someone with a copy of mail encrypted to you could send it this way, hoping your reply quotes it.")
                return nil
            }
            let armored = String(text[start.lowerBound..<end.upperBound])
            guard let inner = decryptInto(nil, armored: armored, from: from, security: &security) else { return nil }
            // The decrypted text is the message's text (inline PGP carries no MIME inside).
            var content = Data("Content-Type: text/plain; charset=utf-8\r\n\r\n".utf8)
            content.append(inner)
            return message.replacingContent(with: content)
        }
        if let start = text.range(of: "-----BEGIN PGP SIGNED MESSAGE-----"),
           let end = text.range(of: "-----END PGP SIGNATURE-----", range: start.upperBound..<text.endIndex) {
            security.kind = .pgp
            let armored = String(text[start.lowerBound..<end.upperBound])
            var signedText: String?
            let checked = checkSignature(from: from) { keys in
                guard let result = try? verifyCleartext(armored, keys: keys) else { return nil }
                signedText = result.text
                return result.verification
            }
            guard let signedText, let checked else {
                security.signature = .invalid(String(localized: "The signed message is unreadable."))
                return nil
            }
            security.signature = checked
            // Text around the signed part (a list footer, or words someone added to a message
            // they didn't write) isn't covered by the signature. Then the message is shown as
            // it came, armor lines and all, so where the signed part starts and ends is plain,
            // and the reader says only that part is signed. Lines of our own marking it could
            // be typed by anyone; the armor at least has to be real for the signature to check.
            guard (text[..<start.lowerBound] + text[end.upperBound...]).allSatisfy(\.isWhitespace) else {
                security.partlySigned = true
                return nil
            }
            var content = Data("Content-Type: text/plain; charset=utf-8\r\n\r\n".utf8)
            content.append(Data(signedText.utf8))
            return message.replacingContent(with: content)
        }
        return nil
    }

    /// A text part's text: its transfer encoding (quoted-printable, base64) undone and its
    /// charset read, so armor isn't mangled ("=" is "=3D" in quoted-printable).
    static func decodedText(_ entity: SMIME.Entity) -> String {
        let raw = entity.body.data(using: .isoLatin1) ?? Data(entity.body.utf8)
        let bytes: Data
        switch entity.header("content-transfer-encoding").lowercased() {
        case "quoted-printable": bytes = decodeQuotedPrintable(raw)
        case "base64": bytes = Data(base64Encoded: String(decoding: raw, as: UTF8.self), options: .ignoreUnknownCharacters) ?? raw
        default: bytes = raw
        }
        if let charset = entity.contentType.params["charset"] {
            let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if encoding != kCFStringEncodingInvalidId,
               let text = String(data: bytes, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))) {
                return text
            }
        }
        return String(data: bytes, encoding: .utf8) ?? String(decoding: bytes, as: UTF8.self)
    }

    static func decodeQuotedPrintable(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var out = Data()
        out.reserveCapacity(bytes.count)
        func hex(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: return byte - 0x30
            case 0x41...0x46: return byte - 0x41 + 10
            case 0x61...0x66: return byte - 0x61 + 10
            default: return nil
            }
        }
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "=") {
                // A soft line break ("=" at the end of a line) joins the lines.
                if index + 1 < bytes.count, bytes[index + 1] == 0x0A { index += 2; continue }
                if index + 2 < bytes.count, bytes[index + 1] == 0x0D, bytes[index + 2] == 0x0A { index += 3; continue }
                if index + 2 < bytes.count, let high = hex(bytes[index + 1]), let low = hex(bytes[index + 2]) {
                    out.append(high << 4 | low)
                    index += 3
                    continue
                }
            }
            out.append(byte)
            index += 1
        }
        return out
    }

    /// Decrypts and checks the signature inside; the inner content, or nil with the problem said.
    private static func decryptInto(_ message: SMIME.Entity?, armored: String, from: String,
                                    security: inout MessageSecurity) -> Data? {
        let keys = PGPKeys.allPrivateKeys
        guard !keys.isEmpty else {
            security.problem = String(localized: "Couldn\u{2019}t decrypt this message: it\u{2019}s encrypted with PGP, and there\u{2019}s no PGP key of yours here (Settings \u{25B8} Privacy).")
            return nil
        }
        // Decrypted again only if the signature needs checking with keys picked up automatically.
        var decrypted: Data?
        let checked = checkSignature(from: from) { verifyWith in
            guard let result = try? decrypt(armored, keys: keys, verifyWith: verifyWith) else { return nil }
            decrypted = decrypted ?? result.data
            return result.verification
        }
        guard let decrypted else {
            security.problem = String(localized: "Couldn\u{2019}t decrypt this message: none of your PGP keys here opens it (it may be for another of your keys, or another address).")
            return nil
        }
        if let checked { security.signature = checked }
        let data = SMIME.canonical(decrypted)
        return message?.replacingContent(with: data) ?? data
    }

    /// What `from`'s signature says. Checked first with keys you vouched for (imported, marked
    /// verified, or your own); only a signature none of those made is checked with keys picked
    /// up automatically, and valid with one of those is `.unverifiedKey`: anyone can send a key
    /// with any address on it, even in the message it signs. `check` is nil when it has no
    /// keys to check with or can't read the message; the result is nil when it isn't signed.
    private static func checkSignature(from: String, _ check: ([String]) -> Verification?) -> MessageSecurity.Signature? {
        let keys = PGPKeys.signatureKeys(for: from)
        let vouched = check(keys.verified)
        if let vouched, vouched.valid || !vouched.problem.contains("isn't known") {
            return signature(vouched, from: from)
        }
        if !keys.unverified.isEmpty, let picked = check(keys.unverified), picked.signed {
            if picked.valid { return .unverifiedKey(signer: from.isEmpty ? String(localized: "the sender") : from) }
            return signature(picked, from: from)
        }
        return vouched.flatMap { signature($0, from: from) }
    }

    private static func signature(_ result: Verification, from: String) -> MessageSecurity.Signature? {
        if result.valid { return .valid(signer: from.isEmpty ? String(localized: "the sender") : from) }
        if !result.signed { return nil }
        if result.problem.contains("isn't known") { return .unknownKey }
        // Only dumbmail's own sentences (PGP/dumbmailpgp/pgp.go `verification`) are shown; any
        // other text is the library's raw error, and becomes the general one.
        if result.problem == "the message was changed after it was signed" {
            return .invalid(String(localized: "The message was changed after it was signed."))
        }
        return .invalid(String(localized: "The signature couldn\u{2019}t be checked."))
    }

    /// Autocrypt (RFC-like, autocrypt.org): "Autocrypt: addr=...; keydata=<base64>", and keys
    /// attached as application/pgp-keys. Kept only when they're for the sender's address.
    private static func learnOfferedKeys(_ message: SMIME.Entity, sender: String) {
        guard !sender.isEmpty else { return }
        let autocrypt = message.header("autocrypt")
        if !autocrypt.isEmpty {
            var attributes: [String: String] = [:]
            for piece in autocrypt.split(separator: ";") {
                let pair = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2 { attributes[pair[0].lowercased()] = pair[1] }
            }
            if attributes["addr"]?.lowercased() == sender,
               let data = attributes["keydata"].flatMap({ Data(base64Encoded: $0.replacingOccurrences(of: " ", with: ""), options: .ignoreUnknownCharacters) }),
               let armored = try? armor(binary: data) {
                PGPKeys.learn(armored, for: sender, source: "Autocrypt")
            }
        }
        if message.contentType.type.hasPrefix("multipart/"), let boundary = message.contentType.params["boundary"],
           let parts = message.multipartParts(boundary: boundary) {
            for part in parts {
                guard let entity = SMIME.Entity(part), entity.contentType.type == "application/pgp-keys" else { continue }
                var text = entity.bodyText
                if entity.header("content-transfer-encoding").lowercased() == "base64",
                   let decoded = Data(base64Encoded: text, options: .ignoreUnknownCharacters) {
                    text = String(decoding: decoded, as: UTF8.self)
                }
                if text.contains("BEGIN PGP PUBLIC KEY BLOCK") { PGPKeys.learn(text, for: sender, source: "attached") }
            }
        }
    }
}
