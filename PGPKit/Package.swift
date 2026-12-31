// swift-tools-version: 6.0
// GopenPGP (Proton, MIT) through Dumbmail's Go wrapper (PGP/dumbmailpgp), built by gomobile into
// DumbmailPGP.xcframework: run `zsh PGP/build.sh` once after cloning (it isn't kept in git).
import PackageDescription

let package = Package(
    name: "PGPKit",
    platforms: [.macOS(.v15)],
    products: [.library(name: "DumbmailPGP", targets: ["DumbmailPGP"])],
    targets: [.binaryTarget(name: "DumbmailPGP", path: "DumbmailPGP.xcframework")]
)
