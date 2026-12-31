import Foundation
import CryptoKit

/// Messages waiting to go out (Send Later, and sends that failed) are files beside the caches,
/// whole, attachments and all. When mail saved on this Mac is encrypted (CacheEncryption), so
/// are they: AES-GCM, under a key made from the cache key.
nonisolated extension CacheEncryption {
    /// Where the files written with `write` are: Send Later's, and failed sends'.
    static var sealedFolders: [URL] { [SendLater.folder(), FailedSends.folder()] }

    /// Starts a sealed file, so one written before encryption was turned on (plain JSON) still reads.
    private static let sealedMark = Data("dumbmail sealed 1\n".utf8)

    /// AES-GCM, under a key made from the cache key for these files alone.
    private static func fileKey(creating: Bool) -> SymmetricKey? {
        guard let hex = key(creating: creating), hex.count == 64 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: bytes),
                                      info: Data("dumbmail waiting messages".utf8), outputByteCount: 32)
    }

    /// Writes `data` to `url`, sealed if encryption is on. If it's on but the key can't be had,
    /// nothing is written: the message isn't left on disk unencrypted.
    static func write(_ data: Data, to url: URL) throws {
        guard isOn else { return try data.write(to: url, options: .atomic) }
        guard let key = fileKey(creating: true), let sealed = try AES.GCM.seal(data, using: key).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        try (sealedMark + sealed).write(to: url, options: .atomic)
    }

    /// A file written with `write`, sealed or not. Nil if it can't be read or opened.
    static func read(_ url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard data.starts(with: sealedMark) else { return data }
        guard let key = fileKey(creating: false),
              let box = try? AES.GCM.SealedBox(combined: data.dropFirst(sealedMark.count)) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    /// Seals the files in `sealedFolders` that aren't, or opens those that shouldn't be, to
    /// match the setting: when it changes, and at launch (for files from before files were
    /// sealed). Returns false if one couldn't be converted.
    @discardableResult
    static func matchFiles() -> Bool {
        var ok = true
        for folder in sealedFolders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "json" {
                guard let raw = try? Data(contentsOf: file), raw.starts(with: sealedMark) != isOn else { continue }
                guard let data = read(file), (try? write(data, to: file)) != nil else { ok = false; continue }
            }
        }
        return ok
    }
}
