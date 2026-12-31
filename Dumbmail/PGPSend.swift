import Foundation
import CryptoKit

/// Sending with OpenPGP (Pass 11, step 2): PGP/MIME signed and encrypted messages (RFC 3156),
/// the Autocrypt header that offers your key, and finding other people's keys through Web Key
/// Directory. Reading is in PGP.swift; the choice between S/MIME and PGP is in Compose.

/// How a message is signed and encrypted.
nonisolated enum SecureMethod: String, Codable, Sendable, CaseIterable {
    case smime
    case pgp

    var label: String {
        switch self {
        case .smime: return "S/MIME"
        case .pgp: return "PGP"
        }
    }
}

// MARK: - PGP/MIME

extension PGP {
    /// The rendered message, signed with `privateKey` and/or encrypted to `keys` (PGP/MIME).
    /// Its own headers (From, To, Subject, ...) stay outside; its content (Content-Type,
    /// encoding, body) goes inside. Encrypted and signed is one encrypted part with the
    /// signature inside it (RFC 3156 §6.2), as other mail apps send it. Encrypted with
    /// `protectingSubject`, the headers go inside too and the Subject outside is "..."
    /// (protected headers, `SMIME.innerContent`).
    static func secure(_ message: Data, signWith privateKey: String?, encryptTo keys: [String],
                       protectingSubject: Bool = false) throws -> Data {
        guard privateKey != nil || !keys.isEmpty, let entity = SMIME.Entity(SMIME.canonical(message)) else { return message }
        let hides = protectingSubject && !keys.isEmpty
        let content = SMIME.innerContent(of: entity, protectingHeaders: hides)
        if !keys.isEmpty {
            return entity.replacingContent(with: try encryptedEntity(content, to: keys, signWith: privateKey), hidingSubject: hides)
        }
        return entity.replacingContent(with: try signedEntity(content, privateKey: privateKey!))
    }

    /// multipart/signed around `content`, with a detached signature over it exactly as sent.
    static func signedEntity(_ content: Data, privateKey: String) throws -> Data {
        let signature = try signDetached(content, with: privateKey)
        let boundary = "=_dumbmail_pgp_signed_" + UUID().uuidString
        var out = Data(("Content-Type: multipart/signed; micalg=\"\(signature.micalg)\";\r\n"
                        + " protocol=\"application/pgp-signature\"; boundary=\"\(boundary)\"\r\n\r\n"
                        + "This is an OpenPGP/MIME signed message (RFC 4880 and 3156).\r\n"
                        + "--\(boundary)\r\n").utf8)
        out.append(content)
        out.append(Data(("\r\n--\(boundary)\r\n"
                         + "Content-Type: application/pgp-signature; name=\"signature.asc\"\r\n"
                         + "Content-Description: OpenPGP digital signature\r\n"
                         + "Content-Disposition: attachment; filename=\"signature.asc\"\r\n\r\n"
                         + crlf(signature.armored)
                         + "\r\n--\(boundary)--\r\n").utf8))
        return out
    }

    /// multipart/encrypted holding `content`, encrypted to `keys` (and signed inside, if given).
    static func encryptedEntity(_ content: Data, to keys: [String], signWith privateKey: String?) throws -> Data {
        let armored = try encrypt(content, to: keys, signWith: privateKey)
        let boundary = "=_dumbmail_pgp_encrypted_" + UUID().uuidString
        return Data(("Content-Type: multipart/encrypted; protocol=\"application/pgp-encrypted\";\r\n"
                     + " boundary=\"\(boundary)\"\r\n\r\n"
                     + "This is an OpenPGP/MIME encrypted message (RFC 4880 and 3156).\r\n"
                     + "--\(boundary)\r\n"
                     + "Content-Type: application/pgp-encrypted\r\n"
                     + "Content-Description: PGP/MIME version identification\r\n\r\n"
                     + "Version: 1\r\n\r\n"
                     + "--\(boundary)\r\n"
                     + "Content-Type: application/octet-stream; name=\"encrypted.asc\"\r\n"
                     + "Content-Description: OpenPGP encrypted message\r\n"
                     + "Content-Disposition: inline; filename=\"encrypted.asc\"\r\n\r\n"
                     + crlf(armored)
                     + "\r\n--\(boundary)--\r\n").utf8)
    }

    /// Armored text with CRLF line ends and no trailing line break.
    private static func crlf(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
            .replacingOccurrences(of: "\n", with: "\r\n")
    }
}

// MARK: - Whose keys

extension PGPKeys {
    /// Keys to encrypt to for an address: other people's (and yours, for your own address)
    /// that are usable and can encrypt.
    static func encryptionKeys(for address: String) -> [String] {
        publicKeys(for: address).filter { key in
            guard let info = try? PGP.info(key) else { return false }
            return info.isUsable && info.canEncrypt
        }
    }

    /// The addresses (of `addresses`) with no key to encrypt to.
    static func missingKeys(_ addresses: [String]) -> [String] {
        addresses.filter { encryptionKeys(for: $0).isEmpty }
    }

    /// The addresses (of `addresses`) whose mail would be encrypted to a key picked up
    /// automatically and never verified (Autocrypt, an attached key, Web Key Directory). Anyone
    /// can send a key with any address on it, so it may not be theirs.
    static func unverifiedKeys(_ addresses: [String]) -> [String] {
        let unverified = others.filter { entry in
            guard !entry.isVerified, let armored = entry.armored, let info = try? PGP.info(armored) else { return false }
            return info.isUsable && info.canEncrypt
        }
        return addresses.filter { address in unverified.contains { $0.emails.contains(address.lowercased()) } }
    }
}

// MARK: - Autocrypt

/// Autocrypt (autocrypt.org, Level 1): every message from an address with a PGP key offers its
/// public key in a header, so the people you write to can encrypt to you and check your
/// signatures without asking for it.
nonisolated enum Autocrypt {
    /// "Autocrypt: addr=…; keydata=…", folded to 76 columns, for `address`'s newest key. Nil if
    /// there's no key for it.
    static func header(for address: String) -> String? {
        let address = address.lowercased()
        guard let key = PGPKeys.privateKey(for: address), let binary = try? PGP.publicKeyBinary(key) else { return nil }
        let data = binary.base64EncodedString()
        var lines = ["Autocrypt: addr=\(address); keydata="]
        var index = data.startIndex
        while index < data.endIndex {
            let end = data.index(index, offsetBy: 72, limitedBy: data.endIndex) ?? data.endIndex
            lines.append(" " + data[index..<end])
            index = end
        }
        return lines.joined(separator: "\r\n")
    }
}

// MARK: - Web Key Directory

/// Web Key Directory (draft-koch-openpgp-webkey-service): an address's key, from its own
/// domain over HTTPS. Looked up only when you encrypt to someone with no key here (a lookup
/// tells that domain's server the address is being written to), at most once a day per
/// address; a key found is kept only if it's really for that address.
nonisolated enum WKD {
    static let enabledKey = "pgpLookUpKeys"
    private static let notFoundKey = "pgpWKDNotFound"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// The z-base-32 SHA-1 of the lowercased local part, as WKD names keys.
    static func hashedLocalPart(_ local: String) -> String {
        let digest = Array(Insecure.SHA1.hash(data: Data(local.lowercased().utf8)))
        let alphabet = Array("ybndrfg8ejkmcpqxot1uwisza345h769")
        var out = ""
        var buffer = 0, bits = 0
        for byte in digest {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(buffer >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return out
    }

    /// The advanced address (openpgpkey.<domain>) first, then the direct one.
    static func urls(for address: String) -> [URL] {
        // The hash is of the lowercased local part; "l=" carries it as written.
        let parts = address.split(separator: "@", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasSuffix("."),
              let local = parts[0].addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) else { return [] }
        let domain = parts[1].lowercased()
        let hash = hashedLocalPart(parts[0])
        return [
            URL(string: "https://openpgpkey.\(domain)/.well-known/openpgpkey/\(domain)/hu/\(hash)?l=\(local)"),
            URL(string: "https://\(domain)/.well-known/openpgpkey/hu/\(hash)?l=\(local)"),
        ].compactMap { $0 }
    }

    /// Whether it's worth asking: lookups on, it looks like a whole address, and no lookup for
    /// it came up empty in the last day.
    static func shouldLookUp(_ address: String) -> Bool {
        guard isEnabled, !urls(for: address).isEmpty else { return false }
        let misses = UserDefaults.standard.dictionary(forKey: notFoundKey) as? [String: Date] ?? [:]
        guard let last = misses[address.lowercased()] else { return true }
        return Date().timeIntervalSince(last) > 24 * 60 * 60
    }

    private static func rememberMiss(_ address: String) {
        var misses = UserDefaults.standard.dictionary(forKey: notFoundKey) as? [String: Date] ?? [:]
        let dayAgo = Date().addingTimeInterval(-24 * 60 * 60)
        misses = misses.filter { $0.value > dayAgo }
        misses[address.lowercased()] = Date()
        UserDefaults.standard.set(misses, forKey: notFoundKey)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Looks up and keeps `address`'s key. True if one was found and kept.
    static func lookUp(_ address: String) async -> Bool {
        guard shouldLookUp(address) else { return false }
        for url in urls(for: address) {
            var request = URLRequest(url: url)
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            guard let result = try? await session.data(for: request),
                  let http = result.1 as? HTTPURLResponse else { continue }   // no such host: try the next
            if http.statusCode == 200, !result.0.isEmpty, result.0.count < 1_000_000 {
                if keep(result.0, for: address) { return true }
            }
            // The advanced host answered, so the direct one isn't to be asked (the draft says
            // so); except a plain 404 there, which many hosts give for a subdomain they don't use.
            if http.statusCode != 404 { break }
        }
        rememberMiss(address)
        return false
    }

    /// A key from WKD (binary, or armored by some servers), kept if it's for `address`.
    static func keep(_ data: Data, for address: String) -> Bool {
        let armored: String?
        if let text = String(data: data, encoding: .utf8), text.contains("BEGIN PGP PUBLIC KEY BLOCK") {
            armored = text
        } else {
            armored = try? PGP.armor(binary: data)
        }
        guard let armored else { return false }
        return PGPKeys.learn(armored, for: address, source: "Web Key Directory")
    }
}
