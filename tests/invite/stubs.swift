import Foundation

// Just what MessageParser.swift needs from SMIME.swift and PGP.swift.
struct MessageSecurity: Sendable { var problem: String? }
enum SMIME {
    static func unwrap(_ raw: Data, other: (Data) -> Data?) -> (raw: Data, security: MessageSecurity?) { (raw, nil) }
}
enum PGP {
    static func unwrapLayer(_ raw: Data) -> Data? { nil }
}
