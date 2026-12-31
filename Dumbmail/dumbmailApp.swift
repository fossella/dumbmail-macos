//
//  dumbmailApp.swift
//  dumbmail
//
//  Created by Jason Fossella on 10/7/26.
//

import SwiftUI
import CoreSpotlight

@main
struct dumbmailApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        Brand.registerFonts()
        Trial.start()   // the free trial's clock, and whether it's been bought (Trial.swift)
        CacheEncryption.matchFiles()   // messages waiting to go out, sealed or not as the setting says
    }

    var body: some Scene {
        // Everything, Settings and the Address Book included, is a screen of this one window
        // (Screens.swift).
        WindowGroup { ContentView() }.commands { MailMenus() }
        // File ▸ Back Up Everything… (BackupWindow.swift).
        Window("Back Up Everything", id: BackupWindow.id) { BackupWindow() }
            .windowResizability(.contentSize)
            .commandsRemoved()
        // File ▸ Restore from Backup… (RestoreWindow.swift).
        Window("Restore from Backup", id: RestoreWindow.id) { RestoreWindow() }
            .windowResizability(.contentSize)
            .commandsRemoved()
        // Window ▸ Connections: what each account's connection is doing (ConnectionsWindow.swift).
        Window("Connections", id: ConnectionsWindow.id) { ConnectionsWindow() }
            .defaultSize(width: 760, height: 520)
            .commandsRemoved()
    }
}

/// What SwiftUI doesn't pass on reliably on the Mac: a Spotlight result being chosen, and a
/// widget's dumbmail:// link.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String
        else { return false }
        MailSpotlight.pending = .message(identifier)
        NotificationCenter.default.post(name: .openSpotlightResult, object: nil)
        return true
    }

    /// dumbmail:// links, from the widgets.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let request = urls.lazy.compactMap(WidgetShared.request(from:)).first else { return }
        MailSpotlight.pending = request
        NotificationCenter.default.post(name: .openSpotlightResult, object: nil)
    }
}
