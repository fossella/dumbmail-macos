import Foundation

// SealedFiles.swift: messages waiting to go out are sealed when mail on this Mac is encrypted,
// still read when written before, and converted both ways when the setting changes.
var failed = false
func check(_ ok: Bool, _ what: String) {
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failed = true }
}

testFolder = URL(fileURLWithPath: CommandLine.arguments[1])
for folder in CacheEncryption.sealedFolders { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
let secret = Data(#"{"subject":"Quarterly numbers","body":"the secret plan"}"#.utf8)
let scheduled = SendLater.folder().appendingPathComponent("a.json")
let failure = FailedSends.folder().appendingPathComponent("b.json")
func onDisk(_ url: URL) -> Data { (try? Data(contentsOf: url)) ?? Data() }
func showsSecret(_ url: URL) -> Bool { onDisk(url).range(of: Data("secret plan".utf8)) != nil }

// Off: plain, as before.
try CacheEncryption.write(secret, to: scheduled)
check(onDisk(scheduled) == secret, "off: written as plain JSON")
check(CacheEncryption.read(scheduled) == secret, "off: reads back")

// On: a file written before is still read, and converted.
CacheEncryption.isOn = true
check(CacheEncryption.read(scheduled) == secret, "on: a plain file from before still reads")
check(CacheEncryption.matchFiles(), "on: converting reports success")
check(!showsSecret(scheduled), "on: the file from before is sealed after converting")
check(CacheEncryption.read(scheduled) == secret, "on: the converted file reads back")

try CacheEncryption.write(secret, to: failure)
check(!showsSecret(failure) && onDisk(failure).count > secret.count, "on: a failed send is written sealed")
check(CacheEncryption.read(failure) == secret, "on: and reads back")

// Tampered: refused, not returned changed.
var tampered = onDisk(failure)
tampered[tampered.count - 20] ^= 1
try tampered.write(to: failure)
check(CacheEncryption.read(failure) == nil, "on: a tampered file doesn't read")
try CacheEncryption.write(secret, to: failure)

// Another key (the Keychain entry gone or replaced): doesn't read.
let key = CacheEncryption.savedKey
CacheEncryption.savedKey = String(repeating: "ab", count: 32)
check(CacheEncryption.read(scheduled) == nil, "on: another key can't read it")
CacheEncryption.savedKey = key

// Off again: back to plain, so the key can be deleted.
CacheEncryption.isOn = false
check(CacheEncryption.matchFiles(), "off again: converting reports success")
check(onDisk(scheduled) == secret && onDisk(failure) == secret, "off again: both files are plain")
CacheEncryption.savedKey = nil
check(CacheEncryption.read(scheduled) == secret, "off again: they read with the key gone")

// On, but no key can be had (the Keychain refused): nothing written at all.
CacheEncryption.isOn = true
let unwritten = SendLater.folder().appendingPathComponent("c.json")
CacheEncryption.savedKey = "not hex, odd length"
check((try? CacheEncryption.write(secret, to: unwritten)) == nil && !FileManager.default.fileExists(atPath: unwritten.path),
      "on without a usable key: nothing written")

exit(failed ? 1 : 0)
