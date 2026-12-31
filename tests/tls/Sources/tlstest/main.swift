import Foundation
import IMAPCommands

// Servers offering only TLS 1.1, then only TLS 1.2 or 1.3 (openssl s_server, self-signed): IMAP
// (swift-nio-imap) and SMTP / ManageSieve (LineConnection) must refuse 1.1 during the version
// handshake unless the account allows old TLS, and get past it with 1.2 and 1.3 (then refusing the self-signed certificate, which is
// expected and not what's tested). What the server saw tells the two apart.
//   tlstest <cert.pem> <key.pem> <work folder>
// A stuck handshake fails the test rather than hanging it.
DispatchQueue.global().asyncAfter(deadline: .now() + 300) { print("FAIL timed out"); exit(2) }
let cert = CommandLine.arguments[1], key = CommandLine.arguments[2], work = CommandLine.arguments[3]
nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String, _ detail: String = "") {
    print((ok ? "ok   " : "FAIL ") + what + (ok || detail.isEmpty ? "" : "\n     " + detail))
    if !ok { failures += 1 }
}

/// Runs `client` against an openssl server offering only `version`; what the server logged.
func serve(_ version: String, port: Int, _ client: () async -> Void) async -> String {
    let log = URL(fileURLWithPath: work + "/server-\(version)-\(port).log")
    FileManager.default.createFile(atPath: log.path, contents: nil)
    let server = Process()
    server.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/openssl")
    server.arguments = ["s_server", "-accept", "\(port)", "-cert", cert, "-key", key,
                        "-" + version, "-cipher", "DEFAULT@SECLEVEL=0"]
    let handle = try! FileHandle(forWritingTo: log)
    server.standardOutput = handle
    server.standardError = handle
    let input = Pipe()   // kept open: s_server stops when its input ends
    server.standardInput = input
    try! server.run()
    try? await Task.sleep(for: .milliseconds(700))
    await client()
    try? await Task.sleep(for: .milliseconds(300))
    server.terminate()
    server.waitUntilExit()
    return (try? String(contentsOf: log, encoding: .utf8)) ?? ""
}

func imap(port: Int, host: String = "localhost") async -> String {
    do {
        let configuration = IMAPConnection.Configuration(hostname: host, port: UInt16(port), useTLS: true, logging: .noLogging)
        try await IMAPConnection.withConnection(configuration: configuration) { _, _ in }
        return "connected"
    } catch { return "\(error)" }
}

func smtp(port: Int) async -> String {
    do {
        let connection = try await LineConnection.open(host: "localhost", port: UInt16(port), tls: true, timeout: 5)
        defer { connection.close() }
        _ = try await connection.readReply()
        return "connected"
    } catch { return "\(error)" }
}

/// The server turned the client down over the version: the client offered nothing it serves.
func refusedVersion(_ log: String) -> Bool { log.contains("unsupported protocol") }
/// The server saw a handshake that agreed on a version: it got as far as the client turning
/// down the self-signed certificate.
func agreedVersion(_ log: String) -> Bool { !refusedVersion(log) && log.contains("certificate") }

var result = ""
var log = await serve("tls1_1", port: 47211) { result = await imap(port: 47211) }
check(refusedVersion(log) && result != "connected", "IMAP refuses a server offering only TLS 1.1", "client: \(result)\n     server: \(log)")
log = await serve("tls1_2", port: 47212) { result = await imap(port: 47212) }
check(agreedVersion(log), "IMAP agrees on TLS 1.2", "client: \(result)\n     server: \(log)")

log = await serve("tls1_1", port: 47213) { result = await smtp(port: 47213) }
check(refusedVersion(log) && result != "connected", "SMTP / ManageSieve refuse a server offering only TLS 1.1", "client: \(result)\n     server: \(log)")
log = await serve("tls1_2", port: 47214) { result = await smtp(port: 47214) }
check(agreedVersion(log), "SMTP / ManageSieve agree on TLS 1.2", "client: \(result)\n     server: \(log)")

// And the newest: a server offering only TLS 1.3.
log = await serve("tls1_3", port: 47215) { result = await imap(port: 47215) }
check(agreedVersion(log), "IMAP agrees on TLS 1.3", "client: \(result)\n     server: \(log)")
log = await serve("tls1_3", port: 47216) { result = await smtp(port: 47216) }
check(agreedVersion(log), "SMTP / ManageSieve agree on TLS 1.3", "client: \(result)\n     server: \(log)")

// And the oldest still served: TLS 1.0, refused too. (There's no setting to allow either.)
log = await serve("tls1", port: 47217) { result = await imap(port: 47217) }
check(refusedVersion(log) && result != "connected", "IMAP refuses a server offering only TLS 1.0", "client: \(result)\n     server: \(log)")
log = await serve("tls1", port: 47218) { result = await smtp(port: 47218) }
check(refusedVersion(log) && result != "connected", "SMTP / ManageSieve refuse a server offering only TLS 1.0", "client: \(result)\n     server: \(log)")

// A server given by IP address: no SNI (which can't carry one), so the handshake goes ahead
// instead of failing before it starts (NIOSSL's cannotUseIPAddressInSNI).
log = await serve("tls1_2", port: 47219) { result = await imap(port: 47219, host: "127.0.0.1") }
check(agreedVersion(log) && !result.contains("SNI"), "IMAP to an IP address gets through the handshake", "client: \(result)\n     server: \(log)")

print(failures == 0 ? "all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
