import Foundation
// Just enough of the app for MailBundle.swift's guessing and Cleaner.swift to build on their own.
nonisolated enum NamedColor: Sendable { case green, blue, orange, pink, graphite }
nonisolated enum LabelColor: Equatable, Sendable { case named(NamedColor) }
nonisolated struct MailLabel: Sendable { let id: UUID; let name: String; let color: LabelColor; func key(gmail: Bool) -> String { name } }
nonisolated struct EmailAddress: Sendable {}
nonisolated struct ThreadMember: Sendable { let message: MessageSummary; let depth: Int; let isElsewhere: Bool }
nonisolated struct MessageThread: Sendable {
    let key: String; let members: [ThreadMember]; let newest: MessageSummary; let bundle: BundleInfo?
    var inFolder: [MessageSummary] { members.map(\.message) }
}
nonisolated enum Threading { static func newerFirst(_ a: MessageSummary, _ b: MessageSummary) -> Bool { (a.date ?? .distantPast) > (b.date ?? .distantPast) } }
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
