import WidgetKit
import SwiftUI

/// Dumbmail's widgets: unread counts, flagged mail, and a saved search. They draw from the
/// summary the app keeps in the App Group (Shared/WidgetSnapshot.swift); clicking a message
/// opens it in the app (dumbmail:// links).
@main
struct DumbmailBundle: WidgetBundle {
    var body: some Widget {
        UnreadWidget()
        FlaggedWidget()
        SavedSearchWidget()
    }
}
