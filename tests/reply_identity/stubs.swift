// Stand-ins for the app types Identities' reply choice uses (tests/reply_identity/run.sh).
import Foundation
nonisolated struct Identity: Equatable, Sendable { var id = UUID(); var name = ""; var address: String }
nonisolated struct AccountSettings: Sendable { var id = UUID(); var identities: [Identity] }
nonisolated enum Accounts { nonisolated(unsafe) static var all: [AccountSettings] = [] }
nonisolated enum MessageComposer {
  static func addresses(in field: String) -> [String] {
    field.split(separator: ",").map { part in
      let s = part.trimmingCharacters(in: .whitespaces)
      if let open = s.firstIndex(of: "<"), let close = s.firstIndex(of: ">") {
        return String(s[s.index(after: open)..<close])
      }
      return s
    }.filter { !$0.isEmpty }
  }
}
nonisolated extension Identities { static func all(for account: AccountSettings) -> [Identity] { account.identities } }
