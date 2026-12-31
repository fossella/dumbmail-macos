import Foundation

// What SealedFiles.swift needs from the app: the setting, the key (as the Keychain would keep
// it), and the two folders.
nonisolated enum CacheEncryption {
    nonisolated(unsafe) static var isOn = false
    nonisolated(unsafe) static var savedKey: String?
    static func key(creating: Bool) -> String? {
        if let savedKey { return savedKey }
        guard creating else { return nil }
        savedKey = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        return savedKey
    }
}

nonisolated(unsafe) var testFolder = URL(fileURLWithPath: "/nonexistent")
nonisolated enum SendLater { static func folder() -> URL { testFolder.appendingPathComponent("Scheduled") } }
nonisolated enum FailedSends { static func folder() -> URL { testFolder.appendingPathComponent("Failed Sends") } }
