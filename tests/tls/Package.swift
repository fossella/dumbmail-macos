// swift-tools-version:6.2
import PackageDescription
import Foundation

// The IMAP package to test: the vendored, patched one, unless IMAP_PACKAGE names another
// (upstream's checkout, to see the test fail without the patch).
let imap = ProcessInfo.processInfo.environment["IMAP_PACKAGE"] ?? "../../Vendor/swift-nio-imap"

let package = Package(
    name: "tlstest",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: imap)],
    targets: [
        .executableTarget(
            name: "tlstest",
            dependencies: [.product(name: "IMAPCommands", package: "swift-nio-imap")]
        ),
    ]
)
