// Stand-ins for the app types MessageThread.swift and MailBundle.swift (cut by run.sh) use.
import Foundation
nonisolated struct EmailAddress: Sendable, Hashable { var name: String; var address: String }
nonisolated enum AccountColor: String, Codable, Hashable, Sendable { case graphite, blue, green, orange, purple, red, yellow, pink, teal, gray, brown, indigo, mint, cyan }
nonisolated enum LabelColor: Codable, Hashable, Sendable { case named(AccountColor); case rgb(red: Double, green: Double, blue: Double) }
nonisolated struct MailLabel: Codable, Hashable, Sendable, Identifiable { var id = UUID(); var name: String; var color: LabelColor
  func key(gmail: Bool) -> String { name } }
// MessageSummary.recipientNames uses these: copies of the app's (as in tests/sender_details/stubs.swift).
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
nonisolated enum Correspondent {
  static func addresses(inText text: String) -> [String] {
    text.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "<" || $0 == ">" || $0 == ";" })
      .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'()")).lowercased() }
      .filter { word in let parts = word.split(separator: "@"); return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") }
  }
}
