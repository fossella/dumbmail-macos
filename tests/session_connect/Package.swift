// swift-tools-version:6.2
import PackageDescription

// The real MailSession.swift (linked into Sources/sessiontest) with stubs for the rest of the
// app, against the vendored swift-nio-imap and a fake server. See run.sh.
let package = Package(
    name: "sessiontest",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "../../Vendor/swift-nio-imap"),
        .package(url: "https://github.com/apple/swift-nio", from: "2.64.0"),
    ],
    targets: [
        .executableTarget(
            name: "sessiontest",
            dependencies: [
                .product(name: "IMAPCommands", package: "swift-nio-imap"),
                .product(name: "NIOIMAP", package: "swift-nio-imap"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ],
            // As in the app.
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ],
    // As in the app, where Swift 6's stricter checks are warnings.
    swiftLanguageModes: [.v5]
)
