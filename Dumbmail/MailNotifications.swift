import SwiftUI
import AppKit
import UserNotifications

/// New-mail notifications: one per new inbox message (a summary when several arrive at once),
/// with Archive, Mark as Read, and Reply; clicking one opens the message. None while you're
/// looking at that inbox, and they're withdrawn once the message is read or moved. Plus the
/// Dock badge with the unread count. Settings ▸ Notifications turns them on and off per account
/// and picks the sound.
///
/// Every notification goes through `MailNotifications.announce`, so anything that should hold
/// them back (office hours, later) has one place to do it.
nonisolated enum NotificationSettings {
    /// + the account's id: whether its new mail is announced (on unless turned off).
    static let enabledPrefix = "notifyNewMail."
    /// "default", "none", or one of `systemSounds`.
    static let soundKey = "notificationSound"
    static let badgeKey = "showDockBadge"
    /// Whether mail that goes into a bundle (receipts, newsletters…) is announced too. Off
    /// unless turned on, so notifications are for people, as the inbox's bundles are.
    static let bundledKey = "notifyBundledMail"
    static let systemSounds = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse",
                               "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]

    static func isEnabled(for account: UUID) -> Bool {
        UserDefaults.standard.object(forKey: enabledPrefix + account.uuidString) as? Bool ?? true
    }

    static func setEnabled(_ on: Bool, for account: UUID) {
        UserDefaults.standard.set(on, forKey: enabledPrefix + account.uuidString)
    }

    static var sound: String { UserDefaults.standard.string(forKey: soundKey) ?? "default" }
    static var showsBadge: Bool { UserDefaults.standard.object(forKey: badgeKey) as? Bool ?? true }
    static var announcesBundled: Bool { UserDefaults.standard.bool(forKey: bundledKey) }
}

/// What to post for mail that just arrived in one account's inbox: a notification per message
/// for a few, or one summary for a burst (so twenty messages after a night offline don't
/// bury the screen).
nonisolated struct NewMailPlan: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        var identifier: String
        var title: String
        var subtitle: String
        var body: String
        /// The message to open or act on; nil for a summary (which just opens the inbox).
        var ref: MessageRef?
    }

    static let individualLimit = 3

    static func make(new messages: [MessageSummary], account: UUID, accountLabel: String,
                     showsAccount: Bool) -> [Item] {
        let subtitle = showsAccount ? accountLabel : ""
        let newest = messages.sorted(by: Threading.newerFirst)
        if newest.count <= individualLimit {
            return newest.map { message in
                Item(identifier: identifier(for: message.id), title: message.from.isEmpty ? message.senderAddress : message.from,
                     subtitle: subtitle, body: message.subject, ref: message.id)
            }
        }
        var senders: [String] = []
        for message in newest {
            let name = message.from.isEmpty ? message.senderAddress : message.from
            if !senders.contains(name) { senders.append(name) }
        }
        let shown = senders.prefix(3).joined(separator: ", ")
        let others = senders.count - min(senders.count, 3)
        let from = others > 0 ? String(localized: "From \(shown), and \(others) more.") : String(localized: "From \(shown).")
        return [Item(identifier: "summary|\(account.uuidString)", title: String(localized: "\(newest.count) new messages"),
                     subtitle: subtitle, body: from, ref: nil)]
    }

    /// The same message always gets the same identifier, so it can be withdrawn.
    static func identifier(for ref: MessageRef) -> String {
        "\(ref.account.uuidString)|\(ref.folder.id.map { String(format: "%02x", $0) }.joined())|\(ref.uid)"
    }
}

@MainActor
final class MailNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MailNotifications()

    enum Action: Sendable { case open, archive, markRead, reply }

    /// Set by the main window: does what a notification's button or click asked.
    var handle: ((Action, MessageRef) -> Void)?
    /// A summary was clicked: show that account's inbox.
    var showInbox: ((UUID) -> Void)?
    /// Whether the main window is showing this account's inbox (so its new mail is already in view).
    var isShowingInbox: ((UUID) -> Bool)?

    private static let category = "newMessage"
    private var center: UNUserNotificationCenter { .current() }
    private var lastUnread = 0

    /// Once, when the main window appears: becomes the delegate, registers the buttons, and
    /// asks for permission the first time.
    func setUp() {
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(
            identifier: Self.category,
            actions: [
                UNNotificationAction(identifier: "archive", title: "Archive"),
                UNNotificationAction(identifier: "markRead", title: "Mark as Read"),
                UNNotificationAction(identifier: "reply", title: "Reply", options: [.foreground]),
            ],
            intentIdentifiers: [])])
        Task {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
        }
    }

    /// Announces mail that just arrived in an account's inbox (unless that account's
    /// notifications are off, or its inbox is on screen in the app you're using).
    func announce(_ messages: [MessageSummary], account: AccountSettings, showsAccount: Bool) {
        guard !messages.isEmpty, NotificationSettings.isEnabled(for: account.id), FocusFilter.shows(account.id) else { return }
        if NSApp.isActive, isShowingInbox?(account.id) == true { return }
        let plan = NewMailPlan.make(new: messages, account: account.id, accountLabel: account.label,
                                    showsAccount: showsAccount)
        let sound = NotificationSettings.sound
        for item in plan {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.subtitle = item.subtitle
            content.body = item.body
            content.threadIdentifier = account.id.uuidString   // grouped per account
            content.sound = sound == "default" ? .default : nil
            if let ref = item.ref {
                content.categoryIdentifier = Self.category
                content.userInfo = Self.encode(ref)
            } else {
                content.userInfo = ["summaryAccount": account.id.uuidString]
            }
            center.add(UNNotificationRequest(identifier: item.identifier, content: content, trigger: nil))
        }
        // A chosen system sound is played here, once per batch (notifications can only use
        // sounds inside the app).
        if sound != "default", sound != "none" { NSSound(named: NSSound.Name(sound))?.play() }
    }

    /// Takes back the notifications of messages that were read, archived, or deleted.
    func withdraw(_ refs: [MessageRef]) {
        guard !refs.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: refs.map(NewMailPlan.identifier(for:)))
    }

    /// The Dock icon's badge: unread mail in every inbox (or nothing, if turned off).
    func setBadge(_ unread: Int) {
        lastUnread = unread
        NSApp.dockTile.badgeLabel = NotificationSettings.showsBadge && unread > 0 ? unread.formatted() : nil
    }

    func refreshBadge() { setBadge(lastUnread) }

    // MARK: - Delegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]   // whether to post at all was decided in `announce`
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let actionID = response.actionIdentifier
        let info = response.notification.request.content.userInfo
        let summaryAccount = (info["summaryAccount"] as? String).flatMap(UUID.init(uuidString:))
        let fields = Self.fields(info)
        await MainActor.run {
            if let summaryAccount {
                NSApp.activate()
                showInbox?(summaryAccount)
                return
            }
            guard let fields, let ref = Self.decode(fields) else { return }
            let action: Action
            switch actionID {
            case "archive": action = .archive
            case "markRead": action = .markRead
            case "reply": action = .reply
            default: action = .open
            }
            if action == .open || action == .reply { NSApp.activate() }
            handle?(action, ref)
        }
    }

    // MARK: - Which message

    private static func encode(_ ref: MessageRef) -> [String: Any] {
        ["account": ref.account.uuidString, "folder": Data(ref.folder.id).base64EncodedString(),
         "folderName": ref.folder.displayName, "uid": Int(ref.uid)]
    }

    /// The plain values (Sendable), pulled out before leaving the delegate's thread.
    nonisolated private static func fields(_ info: [AnyHashable: Any]) -> (String, String, String, Int)? {
        guard let account = info["account"] as? String, let folder = info["folder"] as? String,
              let name = info["folderName"] as? String, let uid = info["uid"] as? Int else { return nil }
        return (account, folder, name, uid)
    }

    private static func decode(_ fields: (String, String, String, Int)) -> MessageRef? {
        guard let account = UUID(uuidString: fields.0), let bytes = Data(base64Encoded: fields.1) else { return nil }
        return MessageRef(account: account, folder: Folder(id: [UInt8](bytes), displayName: fields.2), uid: UInt32(fields.3))
    }
}

// MARK: - In the main window

extension ContentView {
    /// Hooks notifications up (once, when the window appears).
    func setUpNotifications() {
        let notifications = MailNotifications.shared
        notifications.handle = { action, ref in handleNotification(action, ref) }
        notifications.showInbox = { account in switchAccount(to: account) }
        notifications.isShowingInbox = { account in
            guard !isSearching, windowHolder.window?.isMiniaturized == false,
                  windowHolder.window?.isVisible == true else { return false }
            return isAllInboxes || (accountID == account && currentFolder.id == Folder.inbox.id)
        }
        notifications.setUp()
    }

    /// After an account's inbox has synced (and the junk filter run): announces what's new and
    /// still unread. Nothing on a folder's first sync (`afterUID` 0), which is everything. Mail
    /// that goes into a bundle is left out, unless Settings ▸ Notifications says otherwise.
    func announceNewMail(account: UUID, afterUID: UInt32) {
        guard afterUID > 0, let settings = accounts.first(where: { $0.id == account }) else { return }
        let announcesBundled = NotificationSettings.announcesBundled
        let fresh = MailStore.forAccount(account).messages(in: .inbox)
            .filter { $0.uid > afterUID && !$0.isSeen && !pendingRemovals.contains($0.id) }
            .filter { announcesBundled || bundleOf($0) == nil }
        MailNotifications.shared.announce(fresh, account: settings, showsAccount: accounts.count > 1)
    }

    /// A notification's button, or a click on it.
    func handleNotification(_ action: MailNotifications.Action, _ announced: MessageRef) {
        // Kept on this Mac only since it was announced: it's in On This Mac now (LocalMail.swift).
        let ref = LocalMail.whereMoved(announced) ?? announced
        switch action {
        case .archive:
            guard specialFoldersKnown(for: [ref]) else {
                postNotice(String(localized: "Couldn't archive from the notification yet: still looking up the server's folders."), account: ref.account)
                return
            }
            perform(.archive, [ref])
        case .markRead:
            setFlag(.seen, to: true, ids: [ref])
        case .reply:
            windowHolder.window?.makeKeyAndOrderFront(nil)
            utility = nil   // out of Settings or the Address Book, into the reply
            guard !isComposing else {
                postNotice(String(localized: "Finish or close the message you're writing, then reply."), account: ref.account)
                return
            }
            Task {
                guard let raw = await loadRaw(ref, account: ref.account) else { return }
                draft = MessageComposer.reply(to: MessageParser.parse(raw), accountID: ref.account)
            }
        case .open:
            Task { await showMessage(ref) }
        }
    }

    /// Shows a message from outside the list (a notification, Spotlight, a widget, the Cleaner),
    /// going to its account and folder first if needed. Whatever's on screen gives way: Settings
    /// and the Address Book close, and Compose closes as Esc does (asking about the draft if it
    /// changed), so the message is what you see.
    func showMessage(_ ref: MessageRef) async {
        windowHolder.window?.makeKeyAndOrderFront(nil)
        utility = nil
        if let composing { composing.model.closeRequests += 1 }
        let inView = !isSearching && ((isAllInboxes && ref.folder.id == Folder.inbox.id)
                                      || (!isAllInboxes && accountID == ref.account && currentFolder == ref.folder))
        if !inView {
            if ref.account != accountID { MailSession.forAccount(accountID).watch(.inbox) }
            Accounts.setCurrent(ref.account)
            accountID = ref.account
            isAllInboxes = false
            await start(in: ref.folder)
        }
        await open(ref)
    }
}

// MARK: - Settings

/// Settings ▸ Notifications: which accounts announce new mail, the sound, and the Dock badge.
struct NotificationsSettingsView: View {
    @AppStorage(NotificationSettings.soundKey) private var sound = "default"
    @AppStorage(NotificationSettings.badgeKey) private var showsBadge = true
    @AppStorage(NotificationSettings.bundledKey) private var announcesBundled = false
    @State private var enabled: [UUID: Bool] = [:]
    @State private var permission: UNAuthorizationStatus = .notDetermined
    @State private var badgesOff = false

    private var accounts: [AccountSettings] { Accounts.all }

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 14) {
            RetroHeading(Text("New mail"))
            ForEach(accounts) { account in
                GridRow {
                    Text("").gridColumnAlignment(.trailing)
                    RetroToggle(verbatim: accounts.count > 1 ? String(localized: "Notify me of new mail in \(account.label)") : String(localized: "Notify me of new mail"),
                                isOn: Binding(get: { enabled[account.id] ?? NotificationSettings.isEnabled(for: account.id) },
                                              set: { on in
                                                  enabled[account.id] = on
                                                  NotificationSettings.setEnabled(on, for: account.id)
                                              }),
                                id: "notify.\(account.id)")
                }
            }
            GridRow {
                Text("")
                VStack(alignment: .leading, spacing: 4) {
                    RetroToggle("Notify me of bundled mail too", isOn: $announcesBundled)
                    Text("Receipts, travel, newsletters, promotions and notifications that go into a bundle in the inbox arrive quietly unless this is on.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            GridRow {
                Text("Sound:")
                RetroPicker(selection: $sound,
                            options: [("default", String(localized: "Default")), ("none", String(localized: "None"))]
                                + NotificationSettings.systemSounds.map { ($0, $0) })
                // Choosing a sound plays it, as in System Settings.
                .onChange(of: sound) { _, chosen in
                    if chosen == "default" {
                        NSSound.beep()
                    } else if chosen != "none" {
                        NSSound(named: NSSound.Name(chosen))?.play()
                    }
                }
            }
            GridRow {
                Text("")
                RetroToggle("Show the unread count on the Dock icon", isOn: $showsBadge)
                    .onChange(of: showsBadge) { _, _ in MailNotifications.shared.refreshBadge() }
            }
            if showsBadge, badgesOff {
                GridRow {
                    Text("")
                    Text("macOS is hiding the Dock badge. Turn on Badges for dumbmail in Notification Settings.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            GridRow {
                Text("")
                permissionNote
            }
            GridRow {
                Text("")
                // Always here, so whoever goes looking for banners, sounds, or badges finds them.
                RetroButton("Open Notification Settings") { Self.openSystemSettings() }
            }
        }
        .padding(28)
        .frame(width: 620, alignment: .leading)
        .task { await checkPermission() }
        // Coming back from System Settings: show what was changed there.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await checkPermission() }
        }
    }

    private func checkPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        permission = settings.authorizationStatus
        badgesOff = settings.authorizationStatus == .denied || settings.badgeSetting == .disabled
    }

    /// System Settings ▸ Notifications, on dumbmail's page when macOS knows the app.
    static func openSystemSettings() {
        let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        let id = Bundle.main.bundleIdentifier.map { "?id=\($0)" } ?? ""
        if let url = URL(string: pane + id) { NSWorkspace.shared.open(url) }
    }

    @ViewBuilder
    private var permissionNote: some View {
        switch permission {
        case .denied:
            Text("Notifications are turned off for dumbmail in System Settings.")
                .font(.callout).foregroundStyle(.secondary)
        case .notDetermined:
            Text("dumbmail will ask for permission to show notifications.")
                .font(.callout).foregroundStyle(.secondary)
        default:
            Text("Notifications follow Focus and System Settings ▸ Notifications. None appear while you're looking at that inbox.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
