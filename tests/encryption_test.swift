// Encrypting and decrypting a cache the way SQL.swift does (MailStore.open(key:), convertOpen(to:)), on a
// COPY of a real cache: counts, bodies, and full-text search must match after each step; the encrypted
// file must not open without the key or with a wrong one. Build against the SQLCipher framework Xcode
// downloaded (DerivedData/.../SourcePackages/artifacts/sqlcipher.swift/SQLCipher/SQLCipher.xcframework/macos-arm64_x86_64):
//   xcrun swiftc -O -F "$FD" -framework SQLCipher -Xlinker -rpath -Xlinker "$FD" tests/encryption_test.swift -o /tmp/enctest
//   sqlite3 -readonly path/to/cache-<id>.sqlite ".backup /tmp/cache-copy.sqlite" && /tmp/enctest /tmp/cache-copy.sqlite

import Foundation
import SQLCipher

// The same steps as MailStore.open(key:) / convertOpen(to:) in SQL.swift.
var db: OpaquePointer?
func exec(_ sql: String) -> Bool {
    var error: UnsafeMutablePointer<CChar>?
    if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
        print("  error: \(error.map { String(cString: $0) } ?? "?") in \(sql.prefix(80))"); sqlite3_free(error); return false
    }
    return true
}
func scalar(_ sql: String) -> String? {
    var st: OpaquePointer?; defer { sqlite3_finalize(st) }
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW else { return nil }
    return sqlite3_column_text(st, 0).map { String(cString: $0) }
}
func open(_ path: String, key: String?) -> Bool {
    if db != nil { sqlite3_close_v2(db); db = nil }
    guard sqlite3_open(path, &db) == SQLITE_OK else { return false }
    if let key { _ = exec("PRAGMA key = \"x'\(key)'\"") }
    if scalar("SELECT count(*) FROM sqlite_master") == nil { sqlite3_close_v2(db); db = nil; return false }
    _ = exec("PRAGMA journal_mode = WAL"); _ = exec("PRAGMA secure_delete = ON")
    return true
}
func convert(_ path: String, to key: String?) -> Bool {
    let tmp = path + ".converting"
    for s in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: tmp + s) }
    _ = exec("PRAGMA wal_checkpoint(TRUNCATE)")
    let q = "'" + tmp.replacingOccurrences(of: "'", with: "''") + "'"
    let k = key.map { "\"x'\($0)'\"" } ?? "''"
    guard exec("ATTACH DATABASE \(q) AS converted KEY \(k)") else { return false }
    let ok = exec("SELECT sqlcipher_export('converted')")
    _ = exec("DETACH DATABASE converted")
    guard ok else { return false }
    sqlite3_close_v2(db); db = nil
    for s in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) }
    _ = try? FileManager.default.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: tmp))
    return open(path, key: key)
}
func facts() -> [String] {
    ["SELECT count(*) FROM messages", "SELECT count(*) FROM bodies", "SELECT sum(length(raw)) FROM bodies",
     "SELECT count(*) FROM folders", "SELECT count(*) FROM search_index WHERE search_index MATCH 'invoice'",
     "SELECT count(*) FROM search_index WHERE search_index MATCH 'subject:meeting'",
     "SELECT group_concat(name) FROM (SELECT name FROM sqlite_master ORDER BY name)"].map { scalar($0) ?? "nil" }
}

let path = CommandLine.arguments[1]
let key = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
let size = { (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0 }
print("cipher_version:", { _ = open(path, key: nil); return scalar("PRAGMA cipher_version") ?? "none" }())
precondition(open(path, key: nil), "plain open")
let before = facts()
print("plain:", size() / 1_048_576, "MB;", before.prefix(6).joined(separator: " / "))
var t = Date()
precondition(convert(path, to: key), "encrypt")
print("encrypted in \(String(format: "%.1f", Date().timeIntervalSince(t))) s:", size() / 1_048_576, "MB")
precondition(facts() == before, "same after encrypting: \(facts())")
sqlite3_close_v2(db); db = nil
precondition(!open(path, key: nil), "must not open without the key")
precondition(!open(path, key: String(key.reversed())), "must not open with a wrong key")
precondition(open(path, key: key), "opens with the key")
precondition(facts() == before, "same on reopening")
// Writing while encrypted, then the FTS index still works.
precondition(exec("INSERT INTO meta (key, value) VALUES ('enc-test', 'x') ON CONFLICT(key) DO UPDATE SET value = 'x'"))
precondition(exec("INSERT INTO search_index(search_index) VALUES('optimize')"))
t = Date()
precondition(convert(path, to: nil), "decrypt")
print("decrypted in \(String(format: "%.1f", Date().timeIntervalSince(t))) s:", size() / 1_048_576, "MB")
precondition(scalar("SELECT value FROM meta WHERE key = 'enc-test'") == "x", "write kept")
precondition(facts() == before, "same after decrypting")
print("all checks passed")
