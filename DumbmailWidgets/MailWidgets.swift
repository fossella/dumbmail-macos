import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Timelines

/// What a widget draws at a moment: the app's latest summary (nil until the app has run).
struct MailEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    /// The saved search a Saved Search widget shows (its id), if one is chosen.
    var searchID: UUID? = nil
}

/// The app reloads the widgets whenever their summary changes; the quarter-hourly refresh only
/// keeps "2 hours ago" and office hours' notes current.
private func timeline(_ entry: MailEntry) -> Timeline<MailEntry> {
    Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(15 * 60)))
}

private let sample: WidgetSnapshot = {
    let now = Date()
    let messages = [
        WidgetSnapshot.Message(id: "a", sender: "Ann Lee", subject: "Lunch on Thursday?", date: now.addingTimeInterval(-1800),
                               isUnread: true, accountLabel: "you@example.com", color: "blue"),
        WidgetSnapshot.Message(id: "b", sender: "Airline", subject: "Your boarding pass", date: now.addingTimeInterval(-7200),
                               isUnread: false, accountLabel: "you@example.com", color: "blue"),
        WidgetSnapshot.Message(id: "c", sender: "Sam Ortiz", subject: "Re: the draft", date: now.addingTimeInterval(-86_400),
                               isUnread: true, accountLabel: "you@work.com", color: "green"),
    ]
    return WidgetSnapshot(
        accounts: [
            .init(id: UUID(), label: "you@example.com", color: "blue", unread: 4, note: nil),
            .init(id: UUID(), label: "you@work.com", color: "green", unread: 12, note: nil),
        ],
        flagged: messages,
        savedSearches: [.init(id: UUID(), name: "From Ann", query: "from:ann", messages: messages)])
}()

struct MailProvider: TimelineProvider {
    func placeholder(in context: Context) -> MailEntry { MailEntry(date: .now, snapshot: sample) }

    func getSnapshot(in context: Context, completion: @escaping (MailEntry) -> Void) {
        completion(MailEntry(date: .now, snapshot: context.isPreview ? (WidgetSnapshot.load() ?? sample) : WidgetSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MailEntry>) -> Void) {
        completion(timeline(MailEntry(date: .now, snapshot: WidgetSnapshot.load())))
    }
}

// MARK: - Choosing a saved search

/// A saved search, as the widget's settings list them (from the app's summary).
struct WidgetSearchEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Saved Search"
    static let defaultQuery = WidgetSearchQuery()

    let id: UUID
    let name: String
    let query: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(query)")
    }
}

struct WidgetSearchQuery: EntityQuery {
    private func all() -> [WidgetSearchEntity] {
        (WidgetSnapshot.load()?.savedSearches ?? []).map { WidgetSearchEntity(id: $0.id, name: $0.name, query: $0.query) }
    }

    func entities(for identifiers: [UUID]) async throws -> [WidgetSearchEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [WidgetSearchEntity] { all() }

    func defaultResult() async -> WidgetSearchEntity? { all().first }
}

struct ChooseSavedSearch: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Saved Search"
    static let description = IntentDescription("Which saved search the widget shows. Make them in dumbmail with Save Search… (⌥⌘S).")

    @Parameter(title: "Saved Search")
    var search: WidgetSearchEntity?
}

struct SearchProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MailEntry {
        MailEntry(date: .now, snapshot: sample, searchID: sample.savedSearches.first?.id)
    }

    func snapshot(for configuration: ChooseSavedSearch, in context: Context) async -> MailEntry {
        if context.isPreview && WidgetSnapshot.load()?.savedSearches.isEmpty != false { return placeholder(in: context) }
        return entry(configuration)
    }

    func timeline(for configuration: ChooseSavedSearch, in context: Context) async -> Timeline<MailEntry> {
        timeline(entry(configuration))
    }

    private func entry(_ configuration: ChooseSavedSearch) -> MailEntry {
        let snapshot = WidgetSnapshot.load()
        return MailEntry(date: .now, snapshot: snapshot,
                         searchID: configuration.search?.id ?? snapshot?.savedSearches.first?.id)
    }

    private func timeline(_ entry: MailEntry) -> Timeline<MailEntry> {
        Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(15 * 60)))
    }
}

// MARK: - Widgets

struct UnreadWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShared.unreadKind, provider: MailProvider()) { entry in
            UnreadView(entry: entry)
        }
        .configurationDisplayName("Unread")
        .description("Unread mail in each account's inbox.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct FlaggedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShared.flaggedKind, provider: MailProvider()) { entry in
            MessageListView(title: String(localized: "Flagged"), symbol: "flag.fill", messages: entry.snapshot?.flagged,
                            empty: String(localized: "Nothing flagged."), link: WidgetShared.appURL, snapshot: entry.snapshot)
        }
        .configurationDisplayName("Flagged")
        .description("Your newest flagged messages.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct SavedSearchWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetShared.savedSearchKind, intent: ChooseSavedSearch.self,
                               provider: SearchProvider()) { entry in
            let search = entry.snapshot?.savedSearches.first { $0.id == entry.searchID }
            MessageListView(title: search?.name ?? String(localized: "Saved Search"), symbol: "magnifyingglass",
                            messages: search?.messages,
                            empty: search == nil ? String(localized: "Choose a saved search: right-click ▸ Edit Widget.") : String(localized: "No matches."),
                            link: search.map { WidgetShared.savedSearchURL($0.id) } ?? WidgetShared.appURL,
                            snapshot: entry.snapshot)
        }
        .configurationDisplayName("Saved Search")
        .description("The newest messages matching one of your saved searches.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

// MARK: - Views

/// Sizes: the widgets sit on the desktop, read from across a desk.
private let mono = Font.system(.callout, design: .monospaced)
private let monoSmall = Font.system(.footnote, design: .monospaced)

/// Shown until the app has written a summary.
private struct NotYet: View {
    var body: some View {
        Text("Open dumbmail once to fill this in.")
            .font(mono)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct UnreadView: View {
    let entry: MailEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let snapshot = entry.snapshot {
                content(snapshot)
            } else {
                NotYet()
            }
        }
        .containerBackground(.background, for: .widget)
        .widgetURL(WidgetShared.appURL)
    }

    private func content(_ snapshot: WidgetSnapshot) -> some View {
        let total = snapshot.accounts.compactMap(\.unread).reduce(0, +)
        let rows = Array(snapshot.accounts.prefix(family == .systemSmall ? 3 : 4))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(total.formatted())
                    .font(.system(size: 40, weight: .semibold, design: .monospaced))
                    .contentTransition(.numericText())
                Text("unread")
                    .font(mono)
                    .foregroundStyle(.secondary)
            }
            ForEach(rows) { account in
                Link(destination: WidgetShared.inboxURL(account.id)) {
                    HStack(spacing: 6) {
                        Circle().fill(WidgetShared.color(named: account.color)).frame(width: 9, height: 9)
                        Text(family == .systemSmall ? shortLabel(account.label) : account.label)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if let unread = account.unread {
                            Text(unread.formatted()).monospacedDigit()
                        } else {
                            Image(systemName: "moon.zzz").foregroundStyle(.secondary)
                                .help(account.note ?? String(localized: "Office hours"))
                        }
                    }
                    .font(mono)
                }
            }
            Spacer(minLength: 0)
            if let note = snapshot.focusNote, family != .systemSmall {
                Text(note).font(monoSmall).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func shortLabel(_ label: String) -> String {
        label.split(separator: "@").first.map(String.init) ?? label
    }
}

struct MessageListView: View {
    let title: String
    let symbol: String
    let messages: [WidgetSnapshot.Message]?
    let empty: String
    /// Where the title goes (the app, or the saved search).
    let link: URL
    let snapshot: WidgetSnapshot?
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if snapshot == nil {
                NotYet()
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    Link(destination: link) {
                        Label(title, systemImage: symbol)
                            .font(.system(.headline, design: .monospaced))
                    }
                    let shown = Array((messages ?? []).prefix(family == .systemLarge ? 7 : 3))
                    if shown.isEmpty {
                        Text(empty).font(mono).foregroundStyle(.secondary)
                    }
                    ForEach(shown) { message in
                        Link(destination: WidgetShared.messageURL(message.id)) { row(message) }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .containerBackground(.background, for: .widget)
        .widgetURL(link)
    }

    private func row(_ message: WidgetSnapshot.Message) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(WidgetShared.color(named: message.color)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(message.sender.isEmpty ? String(localized: "(no sender)") : message.sender)
                        .fontWeight(message.isUnread ? .semibold : .regular)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let date = message.date {
                        Text(date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                            .font(monoSmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .font(mono)
                Text(message.subject.isEmpty ? String(localized: "(no subject)") : message.subject)
                    .font(monoSmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}
