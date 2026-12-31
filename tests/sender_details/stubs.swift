// Stand-ins for the app types SenderDetails.swift's model uses (tests/sender_details/run.sh).
// MessageComposer's two address helpers and Correspondent.addresses are copies of the app's.
import Foundation
nonisolated enum OAuthProvider: String, Sendable { case google, microsoft }
nonisolated struct ProviderContact: Sendable, Equatable {
  var address: String; var name: String; var saved: Bool; var person = "" }
nonisolated enum MessageComposer {
  static func splitAddressList(_ field: String) -> [String] {
    var entries: [String] = []; var current = ""; var inQuotes = false
    for character in field {
      if character == "\"" { inQuotes.toggle() }
      if character == "," && !inQuotes { entries.append(current); current = "" } else { current.append(character) }
    }
    entries.append(current)
    return entries.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }
  static func parseAddress(_ entry: String) -> (name: String, address: String) {
    if let open = entry.lastIndex(of: "<"), let close = entry.lastIndex(of: ">"), open < close {
      return (String(entry[..<open]).trimmingCharacters(in: .whitespaces),
              String(entry[entry.index(after: open)..<close]).trimmingCharacters(in: .whitespaces))
    }
    return ("", entry.trimmingCharacters(in: .whitespaces))
  }
}
nonisolated struct EmailAddress: Sendable, Hashable { var name: String; var address: String }
nonisolated struct Correspondent: Sendable {
  let address: String; let name: String; let sentCount: Int; let receivedCount: Int; let lastUsed: Date; let account: UUID
  static func addresses(inText text: String) -> [String] {
    text.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "<" || $0 == ">" || $0 == ";" })
      .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'()")).lowercased() }
      .filter { word in let parts = word.split(separator: "@"); return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") }
  }
}
nonisolated enum AddressBook {}   // AddressPatterns.swift adds the real checks.
