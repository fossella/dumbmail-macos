import Foundation
import SwiftUI

// Compiled into both the app and the widget extension (the Shared folder): what the app tells
// the widgets, and where. The widgets can't open the app's mail caches (each is sandboxed on its
// own), so after each sync and change the app writes a small summary to the App Group's folder,
// and the widgets draw from that.

nonisolated enum WidgetShared {
    /// The App Group both are in (their entitlements). Team-prefixed, as macOS expects.
    static let appGroup = "KA7CST4UR4.app.dumbmail"

    /// Widget kinds, for reloading one kind at a time.
    static let unreadKind = "DumbmailUnread"
    static let flaggedKind = "DumbmailFlagged"
    static let savedSearchKind = "DumbmailSavedSearch"

    static var snapshotURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("widgets.json")
    }

    // MARK: Links back into the app (dumbmail://, in the app's Info.plist)

    /// Opens a message (the id is its Spotlight identifier).
    static func messageURL(_ id: String) -> URL { url("message", id) }
    /// Opens a saved search.
    static func savedSearchURL(_ id: UUID) -> URL { url("savedsearch", id.uuidString) }
    /// Opens an account's inbox.
    static func inboxURL(_ account: UUID) -> URL { url("inbox", account.uuidString) }
    /// Brings the app forward.
    static let appURL = URL(string: "dumbmail://open")!

    private static func url(_ host: String, _ id: String) -> URL {
        var parts = URLComponents()
        parts.scheme = "dumbmail"
        parts.host = host
        parts.queryItems = [URLQueryItem(name: "id", value: id)]
        return parts.url ?? appURL
    }

    /// What a dumbmail:// link asks for.
    enum Request: Equatable, Sendable {
        case message(String)
        case savedSearch(UUID)
        case inbox(UUID)
        case app
    }

    static func request(from url: URL) -> Request? {
        guard url.scheme == "dumbmail" else { return nil }
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
        switch url.host {
        case "message": return id.map(Request.message)
        case "savedsearch": return id.flatMap(UUID.init(uuidString:)).map(Request.savedSearch)
        case "inbox": return id.flatMap(UUID.init(uuidString:)).map(Request.inbox)
        default: return .app
        }
    }

    /// An account's color, by the name the app saves (AccountColor).
    static func color(named name: String) -> Color {
        switch name {
        case "blue": return .blue
        case "purple": return .purple
        case "pink": return .pink
        case "red": return .red
        case "orange": return .orange
        case "yellow": return .yellow
        case "green": return .green
        case "teal": return .teal
        default: return .gray
        }
    }
}

/// Everything the widgets show.
nonisolated struct WidgetSnapshot: Codable, Equatable, Sendable {
    var accounts: [Account] = []
    var flagged: [Message] = []
    var savedSearches: [SearchResult] = []
    /// A Focus hiding accounts: "Focus: only you@work.com · 1 hidden".
    var focusNote: String?

    struct Account: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        let label: String
        let color: String
        /// Nil while office hours have the account closed (no count to call you back).
        let unread: Int?
        /// The office hours note when closed: "Closed until 9:00 AM".
        let note: String?
    }

    struct Message: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let sender: String
        let subject: String
        let date: Date?
        let isUnread: Bool
        let accountLabel: String
        let color: String
    }

    struct SearchResult: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        let name: String
        let query: String
        let messages: [Message]
    }

    static func load() -> WidgetSnapshot? {
        guard let url = WidgetShared.snapshotURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    /// Writes it if it's changed. Returns whether it did.
    @discardableResult
    func save() -> Bool {
        guard let url = WidgetShared.snapshotURL else { return false }
        if WidgetSnapshot.load() == self { return false }
        guard let data = try? JSONEncoder().encode(self) else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}
