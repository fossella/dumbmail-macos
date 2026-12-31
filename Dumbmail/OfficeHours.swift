import SwiftUI

/// Office hours: limit when an account checks for mail, per account.
///
/// - **Hours** (and days): mail comes in by itself only during them (9:00–10:00 and
///   16:00–17:00, say, on weekdays). With no hours set, any time on the chosen days.
/// - **Checks a day**: instead of mail coming in by itself, each Get Mail is a check, up to so
///   many a day, and only within the hours. A check stays open for a few minutes (mail that
///   arrives meanwhile comes in too), then closes.
///
/// While an account is closed, nothing new is fetched (the inbox, Archive, and your other
/// folders; Sent, Drafts, and Trash only hold what you put there, so they still update), no
/// notifications, and no unread counts in the menus, location bar, or Dock. Mail already here
/// can still be read, searched, filed, and answered; sending works as usual. Checking early is a
/// deliberate step: Get Mail asks first, saying when the next check is and how many are left.
nonisolated enum OfficeHours {

    /// A stretch of the day when mail may be checked, in minutes after midnight.
    struct Window: Codable, Equatable, Hashable, Identifiable, Sendable {
        var id = UUID()
        var start: Int
        var end: Int

        func contains(minute: Int) -> Bool { start <= minute && minute < end }
    }

    struct Settings: Codable, Equatable, Sendable {
        var isOn = false
        /// The days mail may be checked at all (Calendar weekdays: 1 is Sunday).
        var days: Set<Int> = Set(1...7)
        /// Empty: any time on those days.
        var hours: [Window] = [Window(start: 9 * 60, end: 10 * 60), Window(start: 16 * 60, end: 17 * 60)]
        /// 0: mail comes in by itself during the hours. Otherwise, at most this many checks a day.
        var checksPerDay = 0
        /// How long a check (or a check early) stays open.
        var checkMinutes = 10

        static let off = Settings()
    }

    /// Today's checks, and the check under way if any.
    struct Usage: Codable, Equatable, Sendable {
        /// The day `checksUsed` counts ("2026-10-09"); a new day starts again at 0.
        var day = ""
        var checksUsed = 0
        var checkEnds: Date?
    }

    enum State: Equatable, Sendable {
        /// Office hours are off for the account.
        case off
        /// Within the hours, mail comes in by itself (until the window ends; nil: all day).
        case open(until: Date?)
        /// A check (or early check) is under way.
        case checking(until: Date)
        /// Nothing comes in. `next`: when the next check may be made (now, if one is waiting
        /// to be used); nil if never (no days chosen).
        case closed(next: Date?)

        /// Whether mail may be fetched.
        var isOpen: Bool {
            if case .closed = self { return false }
            return true
        }
    }

    /// What Get Mail does.
    enum CheckRequest: Equatable, Sendable {
        /// Fetch (it's open, or a check is due and available).
        case go
        /// Ask first: it's outside the hours (or not a mail day).
        case outsideHours(next: Date?, checksLeft: Int?)
        /// Ask first: today's checks are used up.
        case noChecksLeft(limit: Int, next: Date?)
    }

    // MARK: - The rules (pure, for testing)

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The usage as of `now`: a new day's count starts at 0.
    static func current(_ usage: Usage, now: Date, calendar: Calendar) -> Usage {
        var usage = usage
        let today = dayKey(now, calendar: calendar)
        if usage.day != today {
            usage.day = today
            usage.checksUsed = 0
        }
        if let ends = usage.checkEnds, ends <= now { usage.checkEnds = nil }
        return usage
    }

    static func minuteOfDay(_ date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// Whether `now` is within the hours on a chosen day.
    static func inHours(_ settings: Settings, now: Date, calendar: Calendar) -> Bool {
        guard settings.days.contains(calendar.component(.weekday, from: now)) else { return false }
        if settings.hours.isEmpty { return true }
        let minute = minuteOfDay(now, calendar: calendar)
        return settings.hours.contains { $0.contains(minute: minute) }
    }

    /// The checks left today, or nil when checks aren't limited.
    static func checksLeft(_ settings: Settings, _ usage: Usage, now: Date, calendar: Calendar) -> Int? {
        guard settings.checksPerDay > 0 else { return nil }
        return max(0, settings.checksPerDay - current(usage, now: now, calendar: calendar).checksUsed)
    }

    static func state(_ settings: Settings, _ usage: Usage, now: Date, calendar: Calendar) -> State {
        guard settings.isOn else { return .off }
        let usage = current(usage, now: now, calendar: calendar)
        if let ends = usage.checkEnds, ends > now { return .checking(until: ends) }
        if settings.checksPerDay == 0, inHours(settings, now: now, calendar: calendar) {
            return .open(until: windowEnd(settings, now: now, calendar: calendar))
        }
        return .closed(next: nextCheck(settings, usage, now: now, calendar: calendar))
    }

    /// When the hours window `now` is in ends (nil with no hours set: all day).
    static func windowEnd(_ settings: Settings, now: Date, calendar: Calendar) -> Date? {
        let minute = minuteOfDay(now, calendar: calendar)
        guard let window = settings.hours.filter({ $0.contains(minute: minute) }).max(by: { $0.end < $1.end })
        else { return nil }
        return calendar.startOfDay(for: now).addingTimeInterval(TimeInterval(window.end * 60))
    }

    /// When the next check may be made: now, if one's available (checks mode, within the
    /// hours, some left); otherwise the next start of the hours (from tomorrow if today's checks
    /// are used up). Nil if there's no day to check on.
    static func nextCheck(_ settings: Settings, _ usage: Usage, now: Date, calendar: Calendar) -> Date? {
        let left = checksLeft(settings, usage, now: now, calendar: calendar)
        if let left, left > 0, inHours(settings, now: now, calendar: calendar) { return now }
        let firstDay = (left == 0) ? 1 : 0
        let today = calendar.startOfDay(for: now)
        for offset in firstDay...8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  settings.days.contains(calendar.component(.weekday, from: day)) else { continue }
            let starts = settings.hours.isEmpty
                ? [day]
                : settings.hours.map { day.addingTimeInterval(TimeInterval($0.start * 60)) }.sorted()
            if let start = starts.first(where: { $0 > now }) { return start }
        }
        return nil
    }

    /// What Get Mail should do now.
    static func checkRequest(_ settings: Settings, _ usage: Usage, now: Date, calendar: Calendar) -> CheckRequest {
        if state(settings, usage, now: now, calendar: calendar).isOpen { return .go }
        let left = checksLeft(settings, usage, now: now, calendar: calendar)
        let next = nextCheck(settings, usage, now: now, calendar: calendar)
        if inHours(settings, now: now, calendar: calendar) {
            if let left, left > 0 { return .go }   // a check, as planned
            return .noChecksLeft(limit: settings.checksPerDay, next: next)
        }
        return .outsideHours(next: next, checksLeft: left)
    }

    /// The usage after starting a check now (counted if checks are limited).
    static func startingCheck(_ settings: Settings, _ usage: Usage, now: Date, calendar: Calendar) -> Usage {
        var usage = current(usage, now: now, calendar: calendar)
        if settings.checksPerDay > 0 { usage.checksUsed += 1 }
        usage.checkEnds = now.addingTimeInterval(TimeInterval(max(1, settings.checkMinutes) * 60))
        return usage
    }

    // MARK: - Saved settings

    // (Stored under the feature's first name, Brain Saver, so settings made then still apply.)

    // With "the same for all accounts", every account reads and writes one shared set of
    // settings and one shared count of checks: a check checks every account at once.

    /// Where the shared settings are filed (in place of an account's id).
    static let allAccountsID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    private static let sameForAllKey = "brainSaverSameForAll"

    /// Settings ▸ Office Hours ▸ The same for all accounts.
    static var sameForAll: Bool {
        UserDefaults.standard.bool(forKey: sameForAllKey)
    }

    /// Switching to the same for all starts from `startingFrom`'s settings if none are shared yet.
    static func setSameForAll(_ isOn: Bool, startingFrom account: UUID) {
        if isOn, UserDefaults.standard.data(forKey: "brainSaver.\(allAccountsID.uuidString)") == nil {
            let own = settings(for: account)
            UserDefaults.standard.set(true, forKey: sameForAllKey)
            save(own, for: allAccountsID)
        }
        UserDefaults.standard.set(isOn, forKey: sameForAllKey)
        Task { @MainActor in NotificationCenter.default.post(name: .officeHoursDidChange, object: nil) }
    }

    /// The id the settings and checks are filed under: the shared one, or the account's own.
    static func filedUnder(_ id: UUID) -> UUID { sameForAll ? allAccountsID : id }

    private static func settingsKey(_ id: UUID) -> String { "brainSaver.\(filedUnder(id).uuidString)" }
    private static func usageKey(_ id: UUID) -> String { "brainSaverUsage.\(filedUnder(id).uuidString)" }

    static func settings(for account: UUID) -> Settings {
        guard let data = UserDefaults.standard.data(forKey: settingsKey(account)),
              let settings = try? JSONDecoder().decode(Settings.self, from: data) else { return .off }
        return settings
    }

    static func save(_ settings: Settings, for account: UUID) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey(account))
        }
        Task { @MainActor in NotificationCenter.default.post(name: .officeHoursDidChange, object: nil) }
    }

    static func usage(for account: UUID) -> Usage {
        guard let data = UserDefaults.standard.data(forKey: usageKey(account)),
              let usage = try? JSONDecoder().decode(Usage.self, from: data) else { return Usage() }
        return usage
    }

    static func saveUsage(_ usage: Usage, for account: UUID) {
        if let data = try? JSONEncoder().encode(usage) {
            UserDefaults.standard.set(data, forKey: usageKey(account))
        }
    }

    // MARK: - For the app

    static func state(for account: UUID, now: Date = .now) -> State {
        state(settings(for: account), usage(for: account), now: now, calendar: .current)
    }

    static func isOpen(_ account: UUID, now: Date = .now) -> Bool {
        state(for: account, now: now).isOpen
    }

    /// Whether a folder may be synced now. Sent, Drafts, and Trash only change by what you do,
    /// so they always may; everything else (where new mail lands) only while the account is open.
    static func mayFetch(_ folder: Folder, account: AccountSettings) -> Bool {
        for role in [FolderRole.sent, .drafts, .trash] where account.specialFolder(role)?.id == folder.id {
            return true
        }
        return isOpen(account.id)
    }

    static func checkRequest(for account: UUID, now: Date = .now) -> CheckRequest {
        checkRequest(settings(for: account), usage(for: account), now: now, calendar: .current)
    }

    /// Starts a check (or a check early): the account is open for its check length.
    static func startCheck(for account: UUID, now: Date = .now) {
        let started = startingCheck(settings(for: account), usage(for: account), now: now, calendar: .current)
        saveUsage(started, for: account)
    }

    /// Starts one check for each set of settings among the accounts (just one when they're shared).
    static func startCheck(for accounts: [UUID], now: Date = .now) {
        var done: Set<UUID> = []
        for account in accounts where done.insert(filedUnder(account)).inserted {
            startCheck(for: account, now: now)
        }
    }

    // MARK: - Words

    /// "4:00 PM", "tomorrow 9:00 AM", "Monday 9:00 AM".
    static func when(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "tomorrow " + time
        }
        return date.formatted(.dateTime.weekday(.wide)) + " " + time
    }

    /// The location bar's line for an account (nil when office hours are off for it).
    static func summary(for account: UUID, now: Date = .now) -> String? {
        let saved = settings(for: account)
        let used = usage(for: account)
        let left = checksLeft(saved, used, now: now, calendar: .current)
        /// " · 2 of 3 checks left today", after the state.
        func withChecks(_ text: String) -> String {
            guard let left else { return text }
            return String(localized: "\(text) · \(left) of \(saved.checksPerDay) checks left today", comment: "Office hours: the state, then checks left")
        }
        switch state(saved, used, now: now, calendar: .current) {
        case .off:
            return nil
        case .open(let until):
            return until.map { String(localized: "Mail hours until \(when($0, now: now))") } ?? String(localized: "Mail hours: all day today")
        case .checking(let until):
            return withChecks(String(localized: "Checking mail until \(when(until, now: now))"))
        case .closed(let next):
            guard let next else { return String(localized: "Closed: no mail days chosen (Settings ▸ Office Hours)") }
            if next <= now { return withChecks(String(localized: "Closed until you check: g to check")) }
            return withChecks(String(localized: "Closed until \(when(next, now: now)) · g to check early"))
        }
    }

    /// The question Get Mail asks before checking early, for an account.
    static func question(_ request: CheckRequest, label: String, now: Date = .now) -> String? {
        switch request {
        case .go:
            return nil
        case .outsideHours(let next, let left):
            var text = next.map { String(localized: "It\u{2019}s outside the mail hours for \(label); the next check is \(when($0, now: now)).") }
                ?? String(localized: "It\u{2019}s outside the mail hours for \(label).")
            if let left {
                text += " " + (left > 0 ? String(localized: "This uses one of today\u{2019}s checks (\(left) left).")
                               : String(localized: "Today\u{2019}s checks are all used."))
            }
            return text
        case .noChecksLeft(let limit, let next):
            return next.map { String(localized: "You\u{2019}ve used all \(limit) of today\u{2019}s checks for \(label); the next is \(when($0, now: now)).") }
                ?? String(localized: "You\u{2019}ve used all \(limit) of today\u{2019}s checks for \(label).")
        }
    }
}

extension Notification.Name {
    /// Office hours settings changed (Settings ▸ Office Hours).
    static let officeHoursDidChange = Notification.Name("officeHoursDidChange")
}

/// Get Mail outside the hours (or with no checks left), waiting for Check Now or Cancel.
struct EarlyCheck: Identifiable {
    let id = UUID()
    let accounts: [UUID]
    let message: String
}

extension ContentView {
    /// The accounts on screen: every account in All Inboxes, otherwise the one shown.
    var accountsOnScreen: [AccountSettings] {
        isAllInboxes ? accounts : (currentAccount.map { [$0] } ?? [])
    }

    /// g, Get Mail: checks right away if it may; otherwise asks first (CheckRequest).
    func getMail() {
        var asking: [UUID] = []
        var questions: [String] = []
        let shared = OfficeHours.sameForAll
        for account in accountsOnScreen {
            GmailCategories.askAgain(account.id)
            let request = OfficeHours.checkRequest(for: account.id)
            if request == .go {
                if !OfficeHours.isOpen(account.id) {   // a planned check
                    OfficeHours.startCheck(for: account.id)
                    officeHoursOpen.insert(account.id)   // so the tick doesn't sync it a second time
                }
            } else if let question = OfficeHours.question(request, label: shared ? String(localized: "your accounts") : account.label) {
                asking.append(account.id)
                if !questions.contains(question) { questions.append(question) }
            }
        }
        officeHoursNow = .now
        refreshUnreadCounts()
        if asking.isEmpty || asking.count < accountsOnScreen.count {
            Task { await refresh() }   // the open ones now
        }
        if !asking.isEmpty {
            pendingEarlyCheck = EarlyCheck(accounts: asking, message: questions.joined(separator: "\n\n"))
        }
    }

    /// Check Now, after Get Mail asked.
    func checkEarly(_ check: EarlyCheck) {
        OfficeHours.startCheck(for: check.accounts)
        officeHoursOpen.formUnion(check.accounts)   // so the tick doesn't sync them a second time
        officeHoursNow = .now
        refreshUnreadCounts()
        Task { await refresh() }
    }

    /// Every half minute: when an account's hours begin (or a check ends, or they end), its
    /// mail catches up (or its counts are hidden), and the location bar's times stay right.
    func officeHoursTick() {
        officeHoursNow = .now
        let open = Set(accounts.filter { OfficeHours.isOpen($0.id) }.map(\.id))
        let opened = open.subtracting(officeHoursOpen)
        let closed = officeHoursOpen.subtracting(open)
        officeHoursOpen = open
        // The first look, at launch, only notes how things stand: start() is syncing already.
        guard officeHoursStarted else {
            officeHoursStarted = true
            return
        }
        if !closed.isEmpty { refreshUnreadCounts() }
        for account in opened {
            if !isAllInboxes && account == accountID {
                Task { await refresh() }
            } else {
                Task { await syncInboxInBackground(account, showing: isAllInboxes) }
            }
        }
    }

    /// The location bar's office hours line: the account on screen's; in All Inboxes, each
    /// account that has it on.
    var officeHoursLine: String? {
        _ = officeHoursNow   // redrawn as time passes
        // A Focus hiding accounts says so on the same line (FocusFilter.swift).
        let focus = FocusFilter.note(all: Accounts.all)
        let saver: String?
        // Shared settings: one line says it for every account.
        if OfficeHours.sameForAll, let first = accountsOnScreen.first {
            saver = OfficeHours.summary(for: first.id)
        } else {
            let lines = accountsOnScreen.compactMap { account -> String? in
                guard let summary = OfficeHours.summary(for: account.id) else { return nil }
                return isAllInboxes ? "\(account.label): \(summary)" : summary
            }
            saver = lines.isEmpty ? nil : lines.joined(separator: "   ")
        }
        let parts = [focus, vacationNote, saver].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "   ")
    }
}
