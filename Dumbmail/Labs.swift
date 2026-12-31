import SwiftUI

/// Settings ▸ Labs: new ideas to try, each off until switched on, Gmail Labs style. Adding one:
/// a case here (its title and description), and a check of `isOn` where it applies.
nonisolated enum LabsExperiment: String, CaseIterable, Identifiable, Sendable {
    case sendAndArchive
    case cannedResponses
    case inboxZero
    case localMail

    var id: String { rawValue }
    var key: String { "labs." + rawValue }

    var title: String {
        switch self {
        case .sendAndArchive: return String(localized: "Send & Archive")
        case .cannedResponses: return String(localized: "Canned responses")
        case .inboxZero: return String(localized: "Inbox zero")
        case .localMail: return String(localized: "Keep mail on this Mac only (POP3-style)")
        }
    }

    var description: String {
        switch self {
        case .sendAndArchive:
            return String(localized: "Replying to a message in your inbox, a second button (⌥⌘D) sends the reply and archives the message in one go. ⌘Z brings it back.")
        case .cannedResponses:
            return String(localized: "Save text you write often (what's selected, or the whole message above your signature) under a name, and put it into any message from the Canned menu in Compose.")
        case .inboxZero:
            return String(localized: "An empty inbox says so, Pine-style, instead of showing a blank list.")
        case .localMail:
            return String(localized: "For servers that no longer offer POP3: mail is downloaded to this Mac and deleted from the server, so the server keeps as little as possible. Choose for each account below. The mail is then only on this Mac \u{2014} back it up.")
        }
    }

    var symbol: String {
        switch self {
        case .sendAndArchive: return "paperplane.circle"
        case .cannedResponses: return "text.badge.plus"
        case .inboxZero: return "sun.max"
        case .localMail: return "internaldrive"
        }
    }

    var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
}

// MARK: - Canned responses

nonisolated struct CannedResponse: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var text: String
}

nonisolated enum CannedResponses {
    static let key = "cannedResponses"

    static var all: [CannedResponse] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([CannedResponse].self, from: data) else { return [] }
        return list
    }

    static func write(_ list: [CannedResponse]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Adds one, or replaces the one with the same name (any case).
    static func save(name: String, text: String) {
        var list = all
        let name = name.trimmingCharacters(in: .whitespaces)
        if let index = list.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            list[index].text = text
        } else {
            list.append(CannedResponse(name: name, text: text))
        }
        write(list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    static func remove(_ id: UUID) {
        write(all.filter { $0.id != id })
    }

    /// What "Save as Canned Response" keeps: the selection, if any; otherwise your own text,
    /// without the signature or the quoted message you're replying to.
    static func textToSave(selection: String, body: String, signature: String?) -> String {
        let chosen = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        if !chosen.isEmpty { return selection }
        let own = Signatures.removing(signature, from: body)
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix(">") }
            .joined(separator: "\n")
        return own.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Lets Compose put text in at the insertion point (and read the selection), as typing would:
/// one undoable change.
@MainActor
final class ComposeTextInserter {
    weak var textView: NSTextView?

    var selectedText: String {
        guard let textView else { return "" }
        return (textView.string as NSString).substring(with: textView.selectedRange())
    }

    func insert(_ text: String) {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
        textView.insertText(text, replacementRange: textView.selectedRange())
    }
}

// MARK: - Inbox zero

nonisolated enum InboxZero {
    static let sayings = [
        String(localized: "Nothing here. Go outside."),
        String(localized: "Inbox zero. The mail can wait; you can't."),
        String(localized: "All caught up. Make some tea."),
        String(localized: "Nothing new. Write someone a letter."),
        String(localized: "Empty. Enjoy the quiet."),
        String(localized: "No mail. Somewhere, a dog wants a walk."),
        String(localized: "Done for now. Close the laptop."),
    ]

    /// One per day, so it doesn't change as the list redraws.
    static func saying(on day: Date = .now, calendar: Calendar = .current) -> String {
        let number = calendar.ordinality(of: .day, in: .era, for: day) ?? 0
        return sayings[number % sayings.count]
    }
}

extension ContentView {
    /// Shown over the empty list: an inbox (or All Inboxes) with nothing in it, not a search,
    /// once it's been checked.
    var showsInboxZero: Bool {
        _ = labsVersion   // redrawn when switched on or off
        return LabsExperiment.inboxZero.isOn && messages.isEmpty && !isSearching && !isRefreshing && !isOpeningFolder
            && (isAllInboxes || currentFolder.isInbox)
    }

    var inboxZeroView: some View {
        VStack(spacing: 10) {
            Text("( \u{2022}\u{203F}\u{2022} )")
                .font(Brand.mono(size: 28))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(InboxZero.saying())
                .font(Brand.mono(.title3))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

// MARK: - Settings ▸ Labs

struct LabsSettingsView: View {
    @State private var on: [LabsExperiment: Bool] = [:]
    @State private var canned = CannedResponses.all

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New ideas to try. They\u{2019}re off until you switch them on, and they may change or go away.")
                .foregroundStyle(.secondary)
            ForEach(LabsExperiment.allCases) { experiment in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: experiment.symbol)
                        .font(.title2)
                        .frame(width: 30)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        RetroToggle(verbatim: experiment.title, isOn: binding(experiment), id: "labs.\(experiment.key)")
                            .font(Brand.mono(.headline, weight: .semibold))
                        Text(experiment.description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if experiment == .cannedResponses && on[.cannedResponses] == true {
                            cannedList
                        }
                        if experiment == .localMail && on[.localMail] == true {
                            LocalMailSettings()
                        }
                    }
                }
            }
        }
        .padding(28)
        .frame(width: 640, alignment: .topLeading)
        .onAppear {
            for experiment in LabsExperiment.allCases { on[experiment] = experiment.isOn }
            canned = CannedResponses.all
        }
    }

    private func binding(_ experiment: LabsExperiment) -> Binding<Bool> {
        Binding(get: { on[experiment] ?? false }, set: { value in
            on[experiment] = value
            UserDefaults.standard.set(value, forKey: experiment.key)
            NotificationCenter.default.post(name: .labsDidChange, object: nil)
        })
    }

    private var cannedList: some View {
        VStack(alignment: .leading, spacing: 4) {
            if canned.isEmpty {
                Text("None saved yet: in Compose, Canned ▸ Save as Canned Response\u{2026}")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
            ForEach(canned) { response in
                HStack {
                    Text(response.name).fontWeight(.medium)
                    Text(response.text.replacingOccurrences(of: "\n", with: " "))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    RetroButton("Delete", id: "canned.delete.\(response.id)") {
                        CannedResponses.remove(response.id)
                        canned = CannedResponses.all
                    }
                    .help("Delete \u{201C}\(response.name)\u{201D}")
                }
                .font(.callout)
            }
        }
        .padding(.top, 4)
    }
}

extension Notification.Name {
    /// An experiment was switched on or off (Settings ▸ Labs).
    static let labsDidChange = Notification.Name("labsDidChange")
}
