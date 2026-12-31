import SwiftUI

/// Settings ▸ Office Hours: when mail may be checked, the same for all accounts or per account.
/// Changes are kept as they're made.
struct OfficeHoursSettingsView: View {
    @State private var accounts = Accounts.all
    @State private var accountID = Accounts.currentID
    /// One set of settings (and one count of checks) for every account.
    @State private var sameForAll = OfficeHours.sameForAll
    @State private var settings = OfficeHours.Settings.off
    /// Sending while closed: wait for the next check (SendLater.swift), rather than at once.
    @State private var holdsSends = false
    /// The account whose settings are in `settings` (saving waits until they're loaded).
    @State private var loadedFor: UUID?
    @State private var now = Date()

    private var account: AccountSettings? { accounts.first { $0.id == accountID } }

    /// Whose settings are on screen: the shared ones, or the chosen account's.
    private var editingID: UUID { sameForAll && accounts.count > 1 ? OfficeHours.allAccountsID : accountID }

    private var editingLabel: String {
        sameForAll && accounts.count > 1 ? String(localized: "your accounts") : (account?.label ?? String(localized: "this account"))
    }

    // Every account down the left with how its mail hours stand right now; the chosen one
    // (or the shared settings) beside it.
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            if accounts.count > 1 {
                AccountStatusList(accounts: accounts, selected: accountID, height: 500,
                                  status: { statusLine(for: $0.id) },
                                  onSelect: { accountID = $0 }) {
                    RetroToggle("Same for all accounts", isOn: $sameForAll)
                        .help("One set of hours and one count of checks for every account, instead of one for each")
                }
            }
            editor
                .environment(\.retroSection, 1)
        }
        .padding(28)
        .frame(width: 820, alignment: .topLeading)
        .onAppear { load() }
        .onChange(of: accountID) { _, _ in load() }
        .onChange(of: sameForAll) { _, isOn in
            OfficeHours.setSameForAll(isOn, startingFrom: accountID)
            load()
        }
        .onChange(of: settings) { _, new in
            if let loadedFor, loadedFor == editingID {
                OfficeHours.save(new, for: loadedFor)
                now = .now
            }
        }
        .onChange(of: holdsSends) { _, isOn in
            if loadedFor == editingID { OfficeHours.setHoldsSends(isOn, for: accountID) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .accountListDidChange)) { _ in
            accounts = Accounts.all
            if !accounts.contains(where: { $0.id == accountID }) { accountID = Accounts.currentID }
            load()
        }
        // Open and closed change with the clock: the list keeps up.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                now = .now
            }
        }
    }

    /// "Off", "Open until 5:00 PM", "Closed until tomorrow 9:00 AM", for the list.
    func statusLine(for id: UUID) -> AccountStatus {
        _ = now
        switch OfficeHours.state(for: id, now: now) {
        case .off:
            return .init(text: "Off", color: nil)
        case .open(let until):
            return .init(text: until.map { String(localized: "Open until \(OfficeHours.when($0, now: now))") } ?? String(localized: "Open all day"), color: Brand.success)
        case .checking(let until):
            return .init(text: String(localized: "Checking until \(OfficeHours.when(until, now: now))"), color: Brand.success)
        case .closed(let next):
            guard let next else { return .init(text: String(localized: "Closed: no days chosen"), color: Brand.amber) }
            if next <= now { return .init(text: String(localized: "Closed until you check"), color: Brand.amber) }
            return .init(text: String(localized: "Closed until \(OfficeHours.when(next, now: now))"), color: Brand.amber)
        }
    }

    private let textWidth: CGFloat = 500

    var editor: some View {
        VStack(alignment: .leading, spacing: 16) {
            if sameForAll && accounts.count > 1 {
                Text("Shared by all accounts: one set of hours and one count of checks; a check gets mail for all of them.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: textWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            RetroToggle(verbatim: sameForAll && accounts.count > 1 ? String(localized: "Limit when \(editingLabel) check for mail")
                        : String(localized: "Limit when \(editingLabel) checks for mail"), isOn: $settings.isOn, id: "hours.on")
            Text("Outside the times below, nothing new comes in for this account: no new mail, notifications, or unread counts, and snoozed mail waits too. Mail that's already here can still be read, searched, filed, and answered. Get Mail (g) can still check early, after asking.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: textWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 14) {
                GridRow {
                    Text("Days:").gridColumnAlignment(.trailing)
                    dayButtons
                }
                GridRow(alignment: .top) {
                    Text("Hours:")
                    hoursList
                }
                GridRow {
                    Text("Checks:")
                    VStack(alignment: .leading, spacing: 4) {
                        RetroPicker(selection: $settings.checksPerDay,
                                    options: [(0, String(localized: "Mail comes in by itself during the hours"))]
                                        + (1...12).map { ($0, $0 == 1 ? String(localized: "1 check a day, when I ask") : String(localized: "\($0) checks a day, when I ask")) })
                        Text(settings.checksPerDay == 0
                             ? "During the hours, new mail arrives as it's sent."
                             : "Each Get Mail during the hours is a check. Checking early counts as one too.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text("A check lasts:")
                    VStack(alignment: .leading, spacing: 4) {
                        RetroPicker(selection: $settings.checkMinutes,
                                    options: [5, 10, 15, 30, 60].map { ($0, $0 == 60 ? String(localized: "1 hour") : String(localized: "\($0) minutes")) })
                        Text("Mail arriving while a check (or a check early) is open comes in too.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text("Sending:")
                    VStack(alignment: .leading, spacing: 4) {
                        RetroPicker(selection: $holdsSends,
                                    options: [(false, String(localized: "Messages go out right away")),
                                              (true, String(localized: "Messages wait for the next check"))])
                        Text(holdsSends
                             ? "Outside the times above, a sent message waits (in Drafts) and goes out when mail is next checked, so replies don't start arriving early. Mailbox ▸ Scheduled and Snoozed has Send Now."
                             : "Sending works as usual at any time.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 380, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .disabled(!settings.isOn)

            if let summary = currentSummary {
                Label(summary, systemImage: "moon.zzz.fill")
                    .font(.callout)
                    .frame(width: textWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    func load() {
        settings = OfficeHours.settings(for: editingID)
        holdsSends = OfficeHours.holdsSends(for: accountID)   // (filed with the shared settings when shared)
        loadedFor = editingID
        now = .now
    }

    /// How things stand right now, with these settings.
    var currentSummary: String? {
        guard settings.isOn else { return nil }
        _ = now
        return OfficeHours.summary(for: accountID).map { "Now: " + $0 }   // (shared: the same for all)
    }

    // MARK: Days

    var dayButtons: some View {
        let calendar = Calendar.current
        // In the order the week starts here (Sunday or Monday).
        let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
        // One row; beside the account list (more than one account) there isn't room, so two.
        // Never squeezed: a squeezed checkbox wraps its "[ ]" and day name.
        func days(_ weekdays: ArraySlice<Int>) -> some View {
            HStack(spacing: 4) {
                ForEach(weekdays, id: \.self) { weekday in
                    RetroCheckbox(isOn: day(weekday), id: "hours.day.\(weekday)") {
                        Text(calendar.shortWeekdaySymbols[weekday - 1])
                    }
                    .fixedSize()
                    .accessibilityLabel(calendar.weekdaySymbols[weekday - 1])
                    .help("Whether mail may be checked on \(calendar.weekdaySymbols[weekday - 1])s")
                }
            }
        }
        return VStack(alignment: .leading, spacing: 4) {
            if accounts.count > 1 {
                days(order[..<4])
                days(order[4...])
            } else {
                days(order[...])
            }
            HStack(spacing: 12) {
                RetroButton("Weekdays") { settings.days = Set(2...6) }
                RetroButton("Every day") { settings.days = Set(1...7) }
            }
        }
    }

    func day(_ weekday: Int) -> Binding<Bool> {
        Binding(
            get: { settings.days.contains(weekday) },
            set: { isOn in
                if isOn { settings.days.insert(weekday) } else { settings.days.remove(weekday) }
            }
        )
    }

    // MARK: Hours

    var hoursList: some View {
        VStack(alignment: .leading, spacing: 6) {
            if settings.hours.isEmpty {
                Text("Any time on those days")
                    .foregroundStyle(.secondary)
            }
            ForEach(settings.hours) { window in
                HStack(spacing: 8) {
                    RetroTimeField(date: time(of: window.id, \.start), id: "hours.from.\(window.id)")
                        .accessibilityLabel("From")
                    Text("to")
                    RetroTimeField(date: time(of: window.id, \.end), id: "hours.until.\(window.id)")
                        .accessibilityLabel("Until")
                    RetroButton("\u{2212} Remove", id: "hours.remove.\(window.id)") {
                        settings.hours.removeAll { $0.id == window.id }
                    }
                    .help("Remove these hours")
                    if window.end <= window.start {
                        Text("Ends before it starts")
                            .font(.callout)
                            .foregroundStyle(Brand.danger)
                    }
                }
            }
            RetroButton("+ Add Hours", id: "hours.add") {
                let last = settings.hours.map(\.end).max() ?? 8 * 60
                let start = min(last + 60, 22 * 60)
                settings.hours.append(OfficeHours.Window(start: start, end: min(start + 60, 24 * 60 - 1)))
            }
        }
    }

    /// A window's start or end as a time of day, for the time pickers.
    func time(of id: UUID, _ edge: WritableKeyPath<OfficeHours.Window, Int>) -> Binding<Date> {
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: .now)
        return Binding(
            get: {
                let minutes = settings.hours.first { $0.id == id }?[keyPath: edge] ?? 0
                return midnight.addingTimeInterval(TimeInterval(minutes * 60))
            },
            set: { date in
                guard let index = settings.hours.firstIndex(where: { $0.id == id }) else { return }
                settings.hours[index][keyPath: edge] = OfficeHours.minuteOfDay(date, calendar: calendar)
            }
        )
    }
}
