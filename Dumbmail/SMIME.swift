import Foundation
import Security
import CommonCrypto
import CryptoKit
import os

/// S/MIME (RFC 8551), read side: signed mail is verified and encrypted mail decrypted, with
/// macOS's own CMS (the Security framework, as Apple Mail uses), the keys and certificates in
/// your Keychain. `unwrap` runs before a message is parsed: it hands the parser the message as
/// it was meant to be read (the signed part, or the decrypted one) and says what it found.
///
/// Self-contained (Foundation and Security only), so tests can build it on its own.
nonisolated enum SMIME {
    /// Uses of your S/MIME private keys (decrypting, signing, backing up, restoring), in the same
    /// log as Keychain.swift's. The keys stay in the Keychain; macOS's CMS uses them there.
    private static let log = Logger(subsystem: "app.dumbmail", category: "keychain")

    /// How deep a message can nest signing and encrypting (encrypted, then signed inside, ...).
    static let maxDepth = 4

    /// The message to parse, and what S/MIME made of it (nil for ordinary mail). `other` is
    /// another kind of layer to try at each depth (the app passes PGP's).
    static func unwrap(_ raw: Data,
                       other: ((Data, inout MessageSecurity) -> Data?)? = nil) -> (raw: Data, security: MessageSecurity?) {
        var current = raw
        var security = MessageSecurity()
        var found = false
        for _ in 0..<maxDepth {
            guard let step = unwrapOnce(current, into: &security) ?? other?(current, &security) else { break }
            found = true
            current = step
        }
        // A layer that couldn't be opened (no key, damaged) gives no inner message but still
        // has something to say.
        return (current, found || security != MessageSecurity() ? security : nil)
    }

    /// One layer: signed (detached or opaque) or encrypted. Nil if it's neither (or broken
    /// beyond reading, which `security` then says).
    private static func unwrapOnce(_ raw: Data, into security: inout MessageSecurity) -> Data? {
        guard let message = Entity(raw) else { return nil }
        let type = message.contentType
        let protocolName = (type.params["protocol"] ?? "").lowercased()
        if type.type == "multipart/signed",
           protocolName == "application/pkcs7-signature" || protocolName == "application/x-pkcs7-signature" {
            return unwrapDetached(message, into: &security)
        }
        if type.type == "application/pkcs7-mime" || type.type == "application/x-pkcs7-mime" {
            return unwrapEnveloped(message, into: &security)
        }
        return nil
    }

    // MARK: Signed: multipart/signed with a detached signature

    private static func unwrapDetached(_ message: Entity, into security: inout MessageSecurity) -> Data? {
        guard let boundary = message.contentType.params["boundary"],
              let parts = message.multipartParts(boundary: boundary), parts.count >= 2 else {
            security.signature = .invalid(String(localized: "The signed message is incomplete."))
            return nil
        }
        let signed = canonical(parts[0])
        guard let signaturePart = Entity(parts[1]),
              let signature = Data(base64Encoded: signaturePart.bodyText, options: .ignoreUnknownCharacters) else {
            security.signature = .invalid(String(localized: "The signature is unreadable."))
            return message.replacingContent(with: parts[0])
        }
        security.signature = verify(signature: signature, detachedContent: signed, from: message.header("from"))
        return message.replacingContent(with: parts[0])
    }

    // MARK: Encrypted, or signed with the content inside (application/pkcs7-mime)

    private static func unwrapEnveloped(_ message: Entity, into security: inout MessageSecurity) -> Data? {
        guard let der = Data(base64Encoded: message.bodyText, options: .ignoreUnknownCharacters), !der.isEmpty else {
            security.problem = String(localized: "The encrypted message is unreadable.")
            return nil
        }
        var decoder: CMSDecoder?
        guard CMSDecoderCreate(&decoder) == errSecSuccess, let decoder else { return nil }
        let fed = der.withUnsafeBytes { CMSDecoderUpdateMessage(decoder, $0.baseAddress!, $0.count) }
        let finalized = fed == errSecSuccess ? CMSDecoderFinalizeMessage(decoder) : fed
        var isEncrypted = DarwinBoolean(false)
        CMSDecoderIsContentEncrypted(decoder, &isEncrypted)
        let smimeType = (message.contentType.params["smime-type"] ?? "").lowercased()
        let encrypted = isEncrypted.boolValue || smimeType == "enveloped-data" || smimeType == "authenveloped-data"
        guard finalized == errSecSuccess else {
            if encrypted {
                security.encrypted = true
                // One message for every failure (no key, wrong key, bad padding, damage): which
                // one isn't said.
                security.problem = String(localized: "Couldn\u{2019}t decrypt this message: it may be for a certificate whose private key isn\u{2019}t in your Keychain on this Mac, or it may be damaged.")
            } else {
                security.signature = .invalid(String(localized: "The signature is damaged."))
            }
            return nil
        }
        if encrypted {
            security.encrypted = true
            log.notice("S/MIME private key used to decrypt a message")
        }
        var signers = 0
        CMSDecoderGetNumSigners(decoder, &signers)
        if signers > 0 { security.signature = signerStatus(decoder, from: message.header("from")) }
        var content: CFData?
        guard CMSDecoderCopyContent(decoder, &content) == errSecSuccess, let content else { return nil }
        return message.replacingContent(with: canonical(content as Data))
    }

    // MARK: Checking signatures

    static func verify(signature: Data, detachedContent: Data, from: String) -> MessageSecurity.Signature {
        var decoder: CMSDecoder?
        guard CMSDecoderCreate(&decoder) == errSecSuccess, let decoder else { return .invalid(String(localized: "Couldn\u{2019}t check the signature.")) }
        let fed = signature.withUnsafeBytes { CMSDecoderUpdateMessage(decoder, $0.baseAddress!, $0.count) }
        guard fed == errSecSuccess,
              CMSDecoderSetDetachedContent(decoder, detachedContent as CFData) == errSecSuccess,
              CMSDecoderFinalizeMessage(decoder) == errSecSuccess else {
            return .invalid(String(localized: "The signature is damaged."))
        }
        return signerStatus(decoder, from: from)
    }

    private static func signerStatus(_ decoder: CMSDecoder, from: String) -> MessageSecurity.Signature {
        var status = CMSSignerStatus.unsigned
        var verifyResult: OSStatus = 0
        // The S/MIME policy, not just a valid chain: the certificate has to be one for signing
        // email (key usage, extended key usage), not, say, a web server's. It's given no address:
        // whether the certificate is the From address's is checked below, to say who signed.
        guard let policy = SecPolicyCreateWithProperties(kSecPolicyAppleSMIME, nil) else {
            return .invalid(String(localized: "The signature couldn\u{2019}t be checked."))
        }
        CMSDecoderCopySignerStatus(decoder, 0, policy, true, &status, nil, &verifyResult)
        var certificate: SecCertificate?
        CMSDecoderCopySignerCert(decoder, 0, &certificate)
        let emails = certificate.map(emailAddresses) ?? []
        let sender = addressIn(from)
        let matches = !sender.isEmpty && emails.contains(sender)
        let signer = emails.first ?? certificate.flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? "someone"
        switch status {
        case .valid:
            if matches, let certificate { SMIMECertificates.remember(certificate, for: emails) }
            return matches ? .valid(signer: signer) : .wrongSigner(signer: signer, sender: sender)
        case .invalidCert:
            return .untrusted(signer: signer, matchesSender: matches)
        case .invalidSignature:
            return .invalid(String(localized: "The message was changed after it was signed."))
        default:
            return .invalid(String(localized: "The signature couldn\u{2019}t be checked."))
        }
    }

    static func emailAddresses(_ certificate: SecCertificate) -> [String] {
        var addresses: CFArray?
        SecCertificateCopyEmailAddresses(certificate, &addresses)
        return ((addresses as? [String]) ?? []).map { $0.lowercased() }
    }

    /// The bare address in a From line, lowercased.
    static func addressIn(_ from: String) -> String {
        if let open = from.lastIndex(of: "<"), let close = from.lastIndex(of: ">"), open < close {
            return from[from.index(after: open)..<close].trimmingCharacters(in: .whitespaces).lowercased()
        }
        return from.split(whereSeparator: { $0 == " " || $0 == "," }).first { $0.contains("@") }
            .map { String($0).lowercased() } ?? ""
    }

    /// Signed content is checked as sent: CRLF line endings.
    static func canonical(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        var out = Data()
        out.reserveCapacity(data.count + data.count / 40)
        var previous: UInt8 = 0
        for byte in data {
            if byte == 0x0A && previous != 0x0D { out.append(0x0D) }
            out.append(byte)
            previous = byte
        }
        return out
    }

    // MARK: A MIME entity, byte for byte

    /// A message or part as bytes (Latin-1 text, so every byte maps to one character and back).
    struct Entity {
        let headerBlock: String
        let body: String
        let fields: [(name: String, value: String, text: String)]

        init?(_ data: Data) {
            guard let text = String(data: data, encoding: .isoLatin1) else { return nil }
            let split = text.range(of: "\r\n\r\n") ?? text.range(of: "\n\n")
            if text.hasPrefix("\r\n") || text.hasPrefix("\n") {
                // No headers: the blank line comes first.
                headerBlock = ""
                body = String(text.dropFirst(text.hasPrefix("\r\n") ? 2 : 1))
            } else if let split {
                headerBlock = String(text[..<split.lowerBound])
                body = String(text[split.upperBound...])
            } else {
                headerBlock = text
                body = ""
            }
            var fields: [(String, String, String)] = []
            for line in headerBlock.components(separatedBy: "\n").map({ $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }) {
                if (line.hasPrefix(" ") || line.hasPrefix("\t")), let last = fields.popLast() {
                    fields.append((last.0, last.1 + " " + line.trimmingCharacters(in: .whitespaces), last.2 + "\r\n" + line))
                } else if let colon = line.firstIndex(of: ":") {
                    fields.append((line[..<colon].lowercased(), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces), line))
                }
            }
            self.fields = fields
        }

        func header(_ name: String) -> String {
            fields.first { $0.name == name }?.value ?? ""
        }

        var contentType: (type: String, params: [String: String]) {
            SMIME.parseContentType(header("content-type"))
        }

        /// The body without the transfer encoding's line breaks (it's base64 for S/MIME parts).
        var bodyText: String { body }

        /// The parts of a multipart body, each exactly as sent (without the CRLF before the
        /// next boundary).
        func multipartParts(boundary: String) -> [Data]? {
            let delimiter = "--" + boundary
            var parts: [Data] = []
            var lines = body.components(separatedBy: "\n")
            if lines.last == "" { lines.removeLast() }
            var current: [String]?
            for line in lines {
                let bare = line.hasSuffix("\r") ? String(line.dropLast()) : line
                if bare == delimiter || bare == delimiter + "--" {
                    if let current { parts.append(Data(current.joined(separator: "\n").utf8Latin1)) }
                    current = bare == delimiter ? [] : nil
                    if bare != delimiter { break }
                } else if current != nil {
                    current?.append(line)
                }
            }
            // The CRLF before each boundary belongs to the boundary, not the part.
            return parts.isEmpty ? nil : parts.map { part in
                var part = part
                if part.last == 0x0D { part.removeLast() }
                return part
            }
        }

        /// This message's own headers (From, To, Subject, ...) with `content` (a MIME entity:
        /// its headers, a blank line, its body) in place of its own content. `hidingSubject`:
        /// the Subject becomes "..." (the real one is inside `content`, `innerContent`).
        ///
        /// Opening a layer, a `content` with protected headers (`protected-headers`, or RFC 9788's
        /// `hp`, on its Content-Type, and a Subject of its own) has its Subject read instead of this one:
        /// it's the one that was encrypted or signed. Its other headers come after this
        /// message's, so the parser still reads this message's From, To, and the rest.
        func replacingContent(with content: Data, hidingSubject: Bool = false) -> Data {
            let mimeFields: Set<String> = ["content-type", "content-transfer-encoding", "content-disposition", "content-description", "content-id"]
            let inner = Entity(content)
            let innerSubject = inner.map { entity in
                let params = entity.contentType.params
                return (params["protected-headers"] != nil || params["hp"] != nil) && entity.fields.contains { $0.name == "subject" }
            } ?? false
            let kept = fields.filter { !mimeFields.contains($0.name) && !(innerSubject && $0.name == "subject") }
                .map { hidingSubject && $0.name == "subject" ? "Subject: \(SMIME.hiddenSubject)" : $0.text }
            var out = Data((kept.joined(separator: "\r\n") + (kept.isEmpty ? "" : "\r\n")).utf8Latin1)
            // A part with no headers of its own starts with its blank line: the header block ends there.
            out.append(content)
            return out
        }
    }

    static func parseContentType(_ value: String) -> (type: String, params: [String: String]) {
        let pieces = value.split(separator: ";", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
        let type = (pieces.first ?? "text/plain").lowercased()
        var params: [String: String] = [:]
        for piece in pieces.dropFirst() {
            guard let equals = piece.firstIndex(of: "=") else { continue }
            let name = piece[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            var val = piece[piece.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 { val = String(val.dropFirst().dropLast()) }
            params[name] = val
        }
        return (type, params)
    }
}

private extension String {
    /// Back to the bytes it was read from (Latin-1: one byte per character).
    nonisolated var utf8Latin1: Data { data(using: .isoLatin1) ?? Data(utf8) }
}

/// What S/MIME made of a message, for the reader.
nonisolated struct MessageSecurity: Sendable, Equatable {
    enum Signature: Sendable, Equatable {
        /// Signed by the sender, the signature intact, the certificate trusted.
        case valid(signer: String)
        /// Intact and trusted, but signed by someone other than the From address.
        case wrongSigner(signer: String, sender: String)
        /// Intact, but the certificate isn't trusted on this Mac (self-made, unknown issuer, expired).
        case untrusted(signer: String, matchesSender: Bool)
        /// Changed after signing, or unreadable.
        case invalid(String)
        /// Signed with a key not known here (PGP), so it can't be checked yet.
        case unknownKey
        /// Intact, signed with a PGP key for the sender's address that was picked up
        /// automatically (Autocrypt, an attached key, Web Key Directory) and never verified.
        case unverifiedKey(signer: String)
    }

    /// Which kind: S/MIME or OpenPGP.
    enum Kind: Sendable, Equatable { case smime, pgp }
    var kind: Kind = .smime

    var encrypted = false
    var signature: Signature?
    /// Why it couldn't be decrypted or read.
    var problem: String?
    /// Only part of the text is signed (inline PGP with text around the signed block), and
    /// the message is shown as it came, so the signed part is the one between the armor lines.
    var partlySigned = false

    /// Remote content never loads in mail that came encrypted with S/MIME. Its encryption has no
    /// integrity check, so someone with a copy can change it to add a picture whose address
    /// carries the rest of the decrypted text (EFAIL), and loading it would send them that.
    var neverLoadsRemoteContent: Bool { encrypted && kind == .smime }

    /// In mail that came encrypted (PGP's can't be changed that way), remote content loads only
    /// when asked for this message: never by itself, from a trusted sender (matched by From,
    /// which anyone can write) or while skipping trackers.
    var loadsRemoteContentOnlyWhenAsked: Bool { encrypted }

    /// Whether a reply to `recipients` may quote the message, from `from`. Mail that came
    /// encrypted is quoted only when it was signed with a key for its From address and the
    /// reply goes back to that address alone. Otherwise someone with a copy of mail encrypted
    /// to you (taken in transit, or from a server) could send it again as their own, or with
    /// your correspondent's From but their own Reply-To, and a reply quoting it would hand it
    /// to them readable, encrypted to their key if need be.
    func allowsQuoting(from: String, to recipients: [String]) -> Bool {
        guard encrypted, problem == nil else { return true }
        let sender = SMIME.addressIn(from)
        switch signature {
        case .valid?, .unverifiedKey?, .untrusted(_, matchesSender: true)?:
            let recipients = recipients.map { SMIME.addressIn($0) }
            return !sender.isEmpty && !recipients.isEmpty && recipients.allSatisfy { $0 == sender }
        default:
            return false
        }
    }
}

/// Certificates learned from correspondents' signed mail (trusted, matching their From), for
/// encrypting to them later. Public certificates, so plain preferences are fine.
nonisolated enum SMIMECertificates {
    static let key = "smimeCertificates"

    static func remember(_ certificate: SecCertificate, for emails: [String]) {
        let der = (SecCertificateCopyData(certificate) as Data).base64EncodedString()
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        var changed = false
        for email in emails where all[email] != der {
            all[email] = der
            changed = true
        }
        if changed { UserDefaults.standard.set(all, forKey: key) }
    }

    static func certificate(for email: String) -> SecCertificate? {
        let all = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        guard let der = all[email.lowercased()].flatMap({ Data(base64Encoded: $0) }) else { return nil }
        return SecCertificateCreateWithData(nil, der as CFData)
    }

    /// Everyone with a certificate here.
    static var addresses: [String] {
        ((UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]).keys.sorted()
    }
}

// MARK: - Sending (RFC 8551): sign and/or encrypt a rendered message

nonisolated enum SMIMEError: Error, CustomStringConvertible {
    case noIdentity(String)
    case missingCertificates([String])
    case weakKey
    case cms(String, OSStatus)

    var description: String {
        switch self {
        case .noIdentity(let address):
            return String(localized: "There\u{2019}s no S/MIME certificate with its private key for \(address) in your Keychain, so it can\u{2019}t be signed.")
        case .missingCertificates(let addresses):
            return String(localized: "It can\u{2019}t be encrypted: there\u{2019}s no certificate for \(addresses.formatted(.list(type: .and))). They need to send you a signed message first (or turn Encrypt off).")
        case .weakKey:
            return String(localized: "A certificate\u{2019}s key is too short to sign or encrypt with (RSA needs 2048 bits or more, EC needs P-256 or more).")
        case .cms(let step, _):
            // The status code isn't shown: one sentence for any failure of each step.
            return step == "sign" ? String(localized: "Couldn\u{2019}t sign it.")
                : String(localized: "Couldn\u{2019}t encrypt it.")
        }
    }
}

extension SMIME {
    /// The shortest keys used to encrypt to or sign with: 112-bit security or more (NIST SP
    /// 800-57 and 800-131A). A certificate with a shorter key is passed over, as if absent.
    static let minimumRSABits = 2048
    static let minimumECBits = 256

    /// Whether a certificate's key is RSA of at least 2048 bits or EC of at least P-256.
    static func hasStrongKey(_ certificate: SecCertificate) -> Bool {
        guard let key = SecCertificateCopyKey(certificate),
              let attributes = SecKeyCopyAttributes(key) as? [String: Any],
              let bits = attributes[kSecAttrKeySizeInBits as String] as? Int else { return false }
        let type = attributes[kSecAttrKeyType as String] as? String
        if type == kSecAttrKeyTypeRSA as String { return bits >= minimumRSABits }
        if type == kSecAttrKeyTypeECSECPrimeRandom as String { return bits >= minimumECBits }
        return false
    }

    /// Your certificate with its private key for `address`, from the Keychain: the one that's
    /// valid longest, if several. Only one with a key long enough (`hasStrongKey`).
    static func signingIdentity(for address: String) -> SecIdentity? {
        let address = address.lowercased()
        let query: [String: Any] = [kSecClass as String: kSecClassIdentity,
                                    kSecMatchLimit as String: kSecMatchLimitAll,
                                    kSecReturnRef as String: true]
        var found: CFTypeRef?
        guard !address.isEmpty, SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let identities = found as? [SecIdentity] else { return nil }
        let now = Date()
        return identities
            .compactMap { identity -> (SecIdentity, Date)? in
                var certificate: SecCertificate?
                guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
                      emailAddresses(certificate).contains(address), hasStrongKey(certificate) else { return nil }
                let expires = expiry(certificate) ?? .distantFuture
                return expires > now ? (identity, expires) : nil
            }
            .max { $0.1 < $1.1 }?.0
    }

    /// Back Up Everything with a passphrase: your S/MIME certificates with their private keys,
    /// for these addresses, as one PKCS #12 file locked with the passphrase. (macOS may ask
    /// to allow it, once per key.) Nil if there are none or the Keychain wouldn't.
    static func exportIdentities(for addresses: [String], passphrase: String) -> (data: Data, count: Int)? {
        var seen: Set<Data> = []
        var identities: [SecIdentity] = []
        for address in addresses {
            guard let identity = signingIdentity(for: address), let certificate = certificate(of: identity) else { continue }
            if seen.insert(SecCertificateCopyData(certificate) as Data).inserted { identities.append(identity) }
        }
        guard !identities.isEmpty else { return nil }
        var parameters = SecItemImportExportKeyParameters()
        parameters.version = UInt32(SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION)
        parameters.passphrase = Unmanaged.passUnretained(passphrase as CFString as CFTypeRef)
        var exported: CFData?
        let status = SecItemExport(identities as CFArray, .formatPKCS12, [], &parameters, &exported)
        guard status == errSecSuccess, let exported else {
            log.error("S/MIME identity export for backup refused: \(status)")
            return nil
        }
        log.notice("exported \(identities.count) S/MIME identities to an encrypted backup")
        return (exported as Data, identities.count)
    }

    /// Restore: a PKCS #12 file made by `exportIdentities` back into the Keychain. Returns how
    /// many identities it held, or nil if the passphrase didn't open it.
    static func importIdentities(_ data: Data, passphrase: String) -> Int? {
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: passphrase] as CFDictionary
        guard SecPKCS12Import(data as CFData, options, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else { return nil }
        var count = 0
        for item in list {
            guard let value = item[kSecImportItemIdentity as String] else { continue }
            let identity = value as! SecIdentity
            // Importing may already have put it in the Keychain; adding again is then a duplicate.
            let status = SecItemAdd([kSecValueRef as String: identity] as CFDictionary, nil)
            if status == errSecSuccess || status == errSecDuplicateItem { count += 1 }
        }
        log.notice("restored \(count) S/MIME identities from a backup")
        return count
    }

    static func certificate(of identity: SecIdentity) -> SecCertificate? {
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity, &certificate)
        return certificate
    }

    /// When a certificate stops being valid.
    static func expiry(_ certificate: SecCertificate) -> Date? {
        SecCertificateCopyNotValidAfterDate(certificate) as Date?
    }

    /// Someone's certificate to encrypt to: learned from their signed mail, or in the Keychain.
    /// Only one with a key long enough (`hasStrongKey`).
    static func encryptionCertificate(for address: String) -> SecCertificate? {
        let address = address.lowercased()
        if let learned = SMIMECertificates.certificate(for: address), hasStrongKey(learned) { return learned }
        let query: [String: Any] = [kSecClass as String: kSecClassCertificate,
                                    kSecMatchEmailAddressIfPresent as String: address,
                                    kSecMatchLimit as String: kSecMatchLimitAll,
                                    kSecReturnRef as String: true]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let certificates = found as? [SecCertificate] else { return nil }
        let now = Date()
        return certificates
            .filter { emailAddresses($0).contains(address) && hasStrongKey($0) && (expiry($0).map { $0 > now } ?? true) }
            .max { (expiry($0) ?? .distantPast) < (expiry($1) ?? .distantPast) }
    }

    /// The addresses (of `addresses`) with no certificate to encrypt to.
    static func missingCertificates(_ addresses: [String]) -> [String] {
        addresses.filter { encryptionCertificate(for: $0) == nil }
    }

    /// The rendered message, signed with `identity` (multipart/signed, SHA-256, with its
    /// certificate chain) and/or encrypted to `recipients` (application/pkcs7-mime). The
    /// message's own headers (From, To, Subject, ...) stay outside; its content (Content-Type,
    /// encoding, body) goes inside. Encrypted with `protectingSubject`, a copy of the headers
    /// goes inside too and the Subject outside is "..." (`innerContent`).
    static func secure(_ message: Data, signWith identity: SecIdentity?, encryptTo recipients: [SecCertificate],
                       protectingSubject: Bool = false) throws -> Data {
        guard identity != nil || !recipients.isEmpty, let entity = Entity(canonical(message)) else { return message }
        let hides = protectingSubject && !recipients.isEmpty
        var content = innerContent(of: entity, protectingHeaders: hides)
        if let identity { content = try signedEntity(content, identity: identity) }
        if !recipients.isEmpty { content = try encryptedEntity(content, to: recipients) }
        return entity.replacingContent(with: content, hidingSubject: hides)
    }

    /// The Subject outside a message whose real one is encrypted, as Thunderbird and others send it.
    static let hiddenSubject = "..."

    /// Headers copied inside with protected headers: what's shown of a message, and what threads it.
    static let protectedFields: Set<String> = ["subject", "from", "to", "cc", "reply-to", "date", "message-id", "in-reply-to", "references"]

    /// A message's content as a MIME entity of its own (its Content-* headers, a blank line, its
    /// body), for signing or encrypting; the message's other headers stay outside.
    ///
    /// `protectingHeaders`: protected headers, as Thunderbird, K-9, and Delta Chat send and read
    /// them (the "protected-headers" convention, from Autocrypt and Enigmail): the message's
    /// Subject, From, To, and so on also go inside, and its Content-Type says so with
    /// protected-headers="v1". Apps that don't know it show the "..." outside.
    static func innerContent(of entity: Entity, protectingHeaders: Bool = false) -> Data {
        let mimeFields: Set<String> = ["content-type", "content-transfer-encoding", "content-disposition", "content-description", "content-id"]
        var inside = entity.fields.filter { mimeFields.contains($0.name) }.map(\.text)
        if protectingHeaders {
            let marked = "protected-headers=\"v1\""
            if let index = entity.fields.filter({ mimeFields.contains($0.name) }).firstIndex(where: { $0.name == "content-type" }) {
                inside[index] += ";\r\n \(marked)"
            } else {
                inside.insert("Content-Type: text/plain; charset=us-ascii; \(marked)", at: 0)
            }
            inside = entity.fields.filter { protectedFields.contains($0.name) }.map(\.text) + inside
        }
        var content = Data((inside.joined(separator: "\r\n") + "\r\n\r\n").utf8Latin1)
        content.append(Data(entity.body.utf8Latin1))
        return content
    }

    /// multipart/signed around `content`, with a detached signature.
    static func signedEntity(_ content: Data, identity: SecIdentity) throws -> Data {
        guard let own = certificate(of: identity), hasStrongKey(own) else { throw SMIMEError.weakKey }
        var encoder: CMSEncoder?
        guard CMSEncoderCreate(&encoder) == errSecSuccess, let encoder else { throw SMIMEError.cms("sign", errSecAllocate) }
        try step("sign", CMSEncoderAddSigners(encoder, identity))
        try step("sign", CMSEncoderSetHasDetachedContent(encoder, true))
        try step("sign", CMSEncoderSetSignerAlgorithm(encoder, kCMSEncoderDigestAlgorithmSHA256))
        try step("sign", CMSEncoderSetCertificateChainMode(encoder, .chain))
        try step("sign", CMSEncoderAddSignedAttributes(encoder, [.attrSmimeCapabilities, .attrSmimeEncryptionKeyPrefs, .attrSigningTime]))
        try step("sign", content.withUnsafeBytes { CMSEncoderUpdateContent(encoder, $0.baseAddress!, $0.count) })
        var der: CFData?
        try step("sign", CMSEncoderCopyEncodedContent(encoder, &der))
        guard let der else { throw SMIMEError.cms("sign", errSecDecode) }
        log.notice("S/MIME private key used to sign a message")
        let boundary = "=_dumbmail_signed_" + UUID().uuidString
        var out = Data(("Content-Type: multipart/signed; protocol=\"application/pkcs7-signature\"; micalg=sha-256;\r\n"
                        + " boundary=\"\(boundary)\"\r\n\r\n"
                        + "This is a cryptographically signed message in MIME format.\r\n\r\n"
                        + "--\(boundary)\r\n").utf8)
        out.append(content)
        out.append(Data(("\r\n--\(boundary)\r\n"
                         + "Content-Type: application/pkcs7-signature; name=\"smime.p7s\"\r\n"
                         + "Content-Transfer-Encoding: base64\r\n"
                         + "Content-Disposition: attachment; filename=\"smime.p7s\"\r\n\r\n"
                         + base64Lines(der as Data)
                         + "\r\n--\(boundary)--\r\n").utf8))
        return out
    }

    /// application/pkcs7-mime (enveloped-data) holding `content`, for `recipients`: AES-256 to
    /// every recipient, RSA or elliptic-curve (our own envelope, `envelopeAES256`). Never
    /// macOS's encoder, whose cipher can't be chosen (it picks Triple-DES).
    static func encryptedEntity(_ content: Data, to recipients: [SecCertificate]) throws -> Data {
        guard recipients.allSatisfy(hasStrongKey) else { throw SMIMEError.weakKey }
        let der = try envelopeAES256(content, to: recipients)
        return Data(("Content-Type: application/pkcs7-mime; smime-type=enveloped-data; name=\"smime.p7m\"\r\n"
                     + "Content-Transfer-Encoding: base64\r\n"
                     + "Content-Disposition: attachment; filename=\"smime.p7m\"\r\n\r\n"
                     + base64Lines(der) + "\r\n").utf8)
    }

    // MARK: AES-256 envelope (CMS EnvelopedData, RFC 5652 and 3565)

    static func isRSA(_ certificate: SecCertificate) -> Bool {
        guard let key = SecCertificateCopyKey(certificate),
              let attributes = SecKeyCopyAttributes(key) as? [String: Any] else { return false }
        return (attributes[kSecAttrKeyType as String] as? String) == (kSecAttrKeyTypeRSA as String)
    }

    /// ContentInfo { envelopedData, EnvelopedData { version 0 (2 with an EC recipient), one
    /// RecipientInfo per recipient, EncryptedContentInfo { data, aes256-CBC with its IV, the
    /// content } } }. A fresh random key and IV each time. An RSA recipient gets a
    /// KeyTransRecipientInfo (issuer and serial, rsaEncryption: the content key wrapped with RSA
    /// PKCS#1 v1.5, as Apple Mail, Outlook, and Thunderbird read); an EC one a
    /// KeyAgreeRecipientInfo (`keyAgreement`).
    static func envelopeAES256(_ content: Data, to recipients: [SecCertificate]) throws -> Data {
        let key = try randomBytes(32)
        let iv = try randomBytes(16)
        let ciphertext = try aes256CBC(content, key: key, iv: iv)
        var infos: [Data] = []
        var agreed = false
        for certificate in recipients {
            guard let identifier = DER.issuerAndSerial(of: SecCertificateCopyData(certificate) as Data) else {
                throw SMIMEError.cms("encrypt", errSecDecode)
            }
            guard let publicKey = SecCertificateCopyKey(certificate) else { throw SMIMEError.cms("encrypt", errSecNoSuchKeychain) }
            if !isRSA(certificate) {
                infos.append(try keyAgreement(wrapping: key, for: publicKey, identifier: identifier))
                agreed = true
                continue
            }
            var error: Unmanaged<CFError>?
            guard let wrapped = SecKeyCreateEncryptedData(publicKey, .rsaEncryptionPKCS1, key as CFData, &error) as Data? else {
                throw SMIMEError.cms("encrypt", OSStatus((error?.takeRetainedValue()).map { CFErrorGetCode($0) } ?? Int(errSecParam)))
            }
            infos.append(DER.sequence([
                DER.integer(0),
                identifier,
                DER.sequence([DER.oid([1, 2, 840, 113549, 1, 1, 1]), DER.null]),   // rsaEncryption
                DER.octetString(wrapped),
            ]))
        }
        let encryptedContentInfo = DER.sequence([
            DER.oid([1, 2, 840, 113549, 1, 7, 1]),                                   // data
            DER.sequence([DER.oid([2, 16, 840, 1, 101, 3, 4, 1, 42]), DER.octetString(iv)]),   // aes256-CBC
            DER.tlv(0x80, ciphertext),                                               // [0] IMPLICIT OCTET STRING
        ])
        let envelopedData = DER.sequence([DER.integer(agreed ? 2 : 0), DER.set(infos), encryptedContentInfo])
        return DER.sequence([
            DER.oid([1, 2, 840, 113549, 1, 7, 3]),                                   // envelopedData
            DER.tlv(0xA0, envelopedData),                                            // [0] EXPLICIT
        ])
    }

    /// [1] KeyAgreeRecipientInfo for an EC recipient (RFC 5753, ephemeral-static ECDH):
    /// { version 3, originator: a fresh key on the recipient's curve, dhSinglePass-stdDH-
    /// sha256kdf-scheme with id-aes256-wrap, { issuer and serial, the content key wrapped } }.
    /// The wrapping key is the ANSI X9.63 KDF (SHA-256) of the shared secret and
    /// ECC-CMS-SharedInfo, 256 bits, then AES key wrap (RFC 3394).
    static func keyAgreement(wrapping key: Data, for publicKey: SecKey, identifier: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let point = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw SMIMEError.cms("encrypt", errSecDecode)
        }
        let aes256Wrap = DER.sequence([DER.oid([2, 16, 840, 1, 101, 3, 4, 1, 45])])      // id-aes256-wrap
        let sharedInfo = DER.sequence([
            aes256Wrap,
            DER.tlv(0xA2, DER.octetString(Data([0, 0, 1, 0]))),                          // suppPubInfo: 256 bits
        ])
        let ephemeral: Data
        let secret: SharedSecret
        do {
            switch point.count {
            case 65:
                let mine = P256.KeyAgreement.PrivateKey()
                secret = try mine.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: point))
                ephemeral = mine.publicKey.x963Representation
            case 97:
                let mine = P384.KeyAgreement.PrivateKey()
                secret = try mine.sharedSecretFromKeyAgreement(with: P384.KeyAgreement.PublicKey(x963Representation: point))
                ephemeral = mine.publicKey.x963Representation
            case 133:
                let mine = P521.KeyAgreement.PrivateKey()
                secret = try mine.sharedSecretFromKeyAgreement(with: P521.KeyAgreement.PublicKey(x963Representation: point))
                ephemeral = mine.publicKey.x963Representation
            default:
                throw SMIMEError.weakKey
            }
        } catch let error as SMIMEError {
            throw error
        } catch {
            throw SMIMEError.cms("encrypt", errSecParam)
        }
        let wrappingKey = secret.x963DerivedSymmetricKey(using: SHA256.self, sharedInfo: sharedInfo, outputByteCount: 32)
        let wrapped: Data
        do {
            wrapped = try AES.KeyWrap.wrap(SymmetricKey(data: key), using: wrappingKey)
        } catch {
            throw SMIMEError.cms("encrypt", errSecParam)
        }
        let originator = DER.tlv(0xA1, DER.sequence([DER.oid([1, 2, 840, 10045, 2, 1])])   // [1] originatorKey: id-ecPublicKey
                                    + DER.tlv(0x03, Data([0]) + ephemeral))                 // BIT STRING
        return DER.tlv(0xA1, DER.integer(3)                                                 // [1] kari, version 3
            + DER.tlv(0xA0, originator)                                                     // originator [0]
            + DER.sequence([DER.oid([1, 3, 132, 1, 11, 1]), aes256Wrap])                    // dhSinglePass-stdDH-sha256kdf-scheme
            + DER.sequence([DER.sequence([identifier, DER.octetString(wrapped)])]))         // recipientEncryptedKeys
    }

    static func randomBytes(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw SMIMEError.cms("encrypt", errSecAllocate) }
        return Data(bytes)
    }

    /// AES-256-CBC with PKCS#7 padding.
    static func aes256CBC(_ plain: Data, key: Data, iv: Data) throws -> Data {
        var out = Data(count: plain.count + kCCBlockSizeAES128)
        var written = 0
        let capacity = out.count
        let status = out.withUnsafeMutableBytes { outBytes in
            plain.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                                inBytes.baseAddress, plain.count, outBytes.baseAddress, capacity, &written)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw SMIMEError.cms("encrypt", OSStatus(status)) }
        return out.prefix(written)
    }

    private static func step(_ what: String, _ status: OSStatus) throws {
        if status != errSecSuccess { throw SMIMEError.cms(what, status) }
    }

    private static func base64Lines(_ data: Data) -> String {
        data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
    }
}

/// Just enough DER (X.690) for the envelope: writing a few types, and reading a certificate's
/// issuer and serial number, copied byte for byte.
nonisolated enum DER {
    static func tlv(_ tag: UInt8, _ value: Data) -> Data {
        var out = Data([tag])
        out.append(length(value.count))
        out.append(value)
        return out
    }

    static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var bytes: [UInt8] = []
        var n = count
        while n > 0 { bytes.insert(UInt8(n & 0xFF), at: 0); n >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func sequence(_ items: [Data]) -> Data { tlv(0x30, items.reduce(Data(), +)) }

    /// A SET OF, its elements sorted by their encodings, as DER requires.
    static func set(_ items: [Data]) -> Data {
        tlv(0x31, items.sorted { $0.lexicographicallyPrecedes($1) }.reduce(Data(), +))
    }

    static func integer(_ value: UInt8) -> Data { tlv(0x02, Data([value])) }
    static func octetString(_ data: Data) -> Data { tlv(0x04, data) }
    static let null = Data([0x05, 0x00])

    static func oid(_ arcs: [UInt]) -> Data {
        var body = Data([UInt8(arcs[0] * 40 + arcs[1])])
        for arc in arcs.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(arc & 0x7F)]
            var n = arc >> 7
            while n > 0 { chunk.insert(UInt8(n & 0x7F) | 0x80, at: 0); n >>= 7 }
            body.append(contentsOf: chunk)
        }
        return tlv(0x06, body)
    }

    /// One element at `offset`: its tag, where its value lies, and where it ends.
    static func element(_ der: [UInt8], at offset: Int) -> (tag: UInt8, value: Range<Int>, end: Int)? {
        guard offset >= 0, offset + 2 <= der.count else { return nil }
        let tag = der[offset]
        var index = offset + 1
        var count = Int(der[index]); index += 1
        if count & 0x80 != 0 {
            let octets = count & 0x7F
            guard octets > 0, octets <= 4, index + octets <= der.count else { return nil }
            count = 0
            for _ in 0..<octets { count = count << 8 | Int(der[index]); index += 1 }
        }
        guard index + count <= der.count else { return nil }
        return (tag, index..<(index + count), index + count)
    }

    /// IssuerAndSerialNumber { issuer, serialNumber } from a certificate's TBSCertificate:
    /// [0] version (optional), serialNumber, signature, issuer, ...
    static func issuerAndSerial(of certificate: Data) -> Data? {
        let der = [UInt8](certificate)
        guard let cert = element(der, at: 0), cert.tag == 0x30,
              let tbs = element(der, at: cert.value.lowerBound), tbs.tag == 0x30 else { return nil }
        var offset = tbs.value.lowerBound
        guard var item = element(der, at: offset) else { return nil }
        if item.tag == 0xA0 {   // version
            offset = item.end
            guard let next = element(der, at: offset) else { return nil }
            item = next
        }
        guard item.tag == 0x02 else { return nil }
        let serial = Data(der[offset..<item.end])
        guard let signature = element(der, at: item.end), signature.tag == 0x30,
              let issuer = element(der, at: signature.end), issuer.tag == 0x30 else { return nil }
        return sequence([Data(der[signature.end..<issuer.end]), serial])
    }
}
