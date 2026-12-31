import SwiftUI

/// Choosing a time, for Snooze (z) and Send Later (⌥⌘↩). Every choice is a row you click,
/// like a menu item: its name, the exact day and time, and the key that picks it (shown as a
/// keycap on the right, the way menus show shortcuts). The last row, Pick a Date and Time…,
/// opens a calendar and clock in place.
struct LaterPicker: View {
    let title: String
    /// The button for a time of your own ("Snooze", "Schedule").
    let confirmLabel: String
    /// A line under the choices, if anything needs saying.
    var note: String? = nil
    let onChoose: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var choices = LaterTimes.choices(now: .now, calendar: .current)
    @State private var isPickingOwn = false
    @State private var ownDate = LaterTimes.choices(now: .now, calendar: .current)
        .first { $0.id == "tomorrow" }?.date ?? Date.now.addingTimeInterval(86_400)

    /// Spelled out: the private state would otherwise make Swift's own initializer private.
    init(title: String, confirmLabel: String, note: String? = nil, onChoose: @escaping (Date) -> Void) {
        self.title = title
        self.confirmLabel = confirmLabel
        self.note = note
        self.onChoose = onChoose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            VStack(spacing: 4) {
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                    LaterRow(label: choice.label, detail: Self.exact(choice.date), key: "\(index + 1)") {
                        choose(choice.date)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
                    .help("\(choice.label): \(choice.date.formatted(date: .complete, time: .shortened))")
                }
                LaterRow(label: String(localized: "Pick a Date and Time…"), detail: isPickingOwn ? Self.exact(ownDate) : "",
                         key: "P", isSelected: isPickingOwn) {
                    isPickingOwn.toggle()
                }
                .keyboardShortcut("p", modifiers: [])
                .help("Choose any day and time")
            }
            if isPickingOwn {
                DatePicker("Date and time", selection: $ownDate, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
            }
            if let note {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if isPickingOwn {
                    Button(confirmLabel) { choose(ownDate) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(ownDate <= .now)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    /// "Sunday, Oct 11, 8:00 AM": the exact day and time, so the row's name isn't repeated.
    static func exact(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().hour().minute())
    }

    func choose(_ date: Date) {
        onChoose(date)
        dismiss()
    }
}

/// One choice in the time sheet: a full-width row that highlights under the pointer, with the
/// exact time and a keycap for its key.
struct LaterRow: View {
    let label: String
    let detail: String
    let key: String
    var isSelected = false
    let action: () -> Void

    @State private var isHovered = false

    /// Spelled out: the private state would otherwise make Swift's own initializer private.
    init(label: String, detail: String, key: String, isSelected: Bool = false, action: @escaping () -> Void) {
        self.label = label
        self.detail = detail
        self.key = key
        self.isSelected = isSelected
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(label)
                    .foregroundStyle(.primary)
                Spacer(minLength: 12)
                Text(detail)
                    .foregroundStyle(.secondary)
                Text(key)
                    .font(.system(.caption, design: .rounded).weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 18)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.4)))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isHovered || isSelected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.25))
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(detail.isEmpty ? label : "\(label), \(detail)")
    }
}

/// What the scheduled-and-snoozed list can ask the main window to do.
struct LaterListActions {
    var sendNow: (SendLater.Scheduled) -> Void
    var edit: (SendLater.Scheduled) -> Void
    var cancelSend: (SendLater.Scheduled) -> Void
    var wake: (Snooze.Record) -> Void
}

/// Mailbox ▸ Scheduled and Snoozed: messages waiting to go out, and snoozed messages, each
/// with what can be done about it.
struct LaterListView: View {
    let accounts: [AccountSettings]
    let actions: LaterListActions

    @Environment(\.dismiss) private var dismiss
    @State private var scheduled: [SendLater.Scheduled] = []
    @State private var snoozed: [Snooze.Record] = []

    init(accounts: [AccountSettings], actions: LaterListActions) {
        self.accounts = accounts
        self.actions = actions
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Scheduled and Snoozed")
                .font(.title3.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section(String(localized: "Scheduled to send"), empty: String(localized: "Nothing. Use Send Later (⌥⌘↩) in a message to schedule it.")) {
                        ForEach(scheduled) { item in scheduledRow(item) }
                    }
                    section(String(localized: "Snoozed"), empty: String(localized: "Nothing. Press z on a message to snooze it.")) {
                        ForEach(snoozed) { record in snoozedRow(record) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Scheduled messages go out, and snoozed ones come back, while dumbmail is open (or as soon as it opens afterwards).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620, height: 460)
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .laterDidChange)) { _ in reload() }
    }

    func reload() {
        let ids = Set(accounts.map(\.id))
        scheduled = SendLater.all().filter { ids.contains($0.accountID) }
        snoozed = accounts.flatMap { MailStore.forAccount($0.id).snoozes() }.sorted { $0.wakeAt < $1.wakeAt }
    }

    func label(for account: UUID) -> String? {
        guard accounts.count > 1 else { return nil }
        return accounts.first { $0.id == account }?.label
    }

    func section<Rows: View>(_ title: String, empty: String, @ViewBuilder rows: () -> Rows) -> some View {
        let isEmpty = title == String(localized: "Scheduled to send") ? scheduled.isEmpty : snoozed.isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            if isEmpty {
                Text(empty)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                rows()
            }
        }
    }

    func scheduledRow(_ item: SendLater.Scheduled) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.shownSubject)
                    .lineLimit(1)
                Text(["To: " + item.to, label(for: item.accountID).map { "from " + $0 }]
                        .compactMap { $0 }.joined(separator: "  ·  "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(item.waitsForCheck ? String(localized: "At the next check") : OfficeHours.when(item.sendAt))
                .foregroundStyle(.secondary)
            Button("Send Now") { actions.sendNow(item) }
                .help("Send it now instead of waiting")
            Button("Edit") { actions.edit(item) }
                .help("Open it in a compose window; it comes off the schedule until you send it again")
            Button("Don't Send") { actions.cancelSend(item) }
                .help(item.hasDraftCopy ? "Take it off the schedule; it stays in Drafts" : "Take it off the schedule")
        }
    }

    func snoozedRow(_ record: Snooze.Record) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(record.subject.isEmpty ? String(localized: "(no subject)") : record.subject)
                    .lineLimit(1)
                Text([record.sender.isEmpty ? nil : record.sender,
                      record.onServer ? String(localized: "in \(record.folder.displayName) on the server") : String(localized: "on this Mac"),
                      label(for: record.account)]
                        .compactMap { $0 }.joined(separator: "  ·  "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(OfficeHours.when(record.wakeAt))
                .foregroundStyle(.secondary)
            Button("Wake Now") { actions.wake(record) }
                .help(record.onServer
                      ? String(localized: "Move it back to \(record.returnFolder.displayName) now")
                      : String(localized: "Show it in \(record.folder.displayName) again now"))
        }
    }
}
