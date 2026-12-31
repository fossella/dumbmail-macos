import SwiftUI

/// t, Message ▸ Label…: the labels, each with a box showing whether the chosen messages have it
/// (all, some, or none). Clicking a label puts it on all of them, or takes it off if they all
/// have it. Typing narrows the list; Return applies the first match, or makes a new label.
struct LabelPicker: View {
    let title: String
    let labels: [MailLabel]
    /// How many of the messages have a label, and how many messages there are.
    let count: (MailLabel) -> Int
    let total: Int
    let onSet: (MailLabel, Bool) -> Void
    let onCreate: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""

    init(title: String, labels: [MailLabel], total: Int, count: @escaping (MailLabel) -> Int,
         onSet: @escaping (MailLabel, Bool) -> Void, onCreate: @escaping (String) -> Void) {
        self.title = title
        self.labels = labels
        self.total = total
        self.count = count
        self.onSet = onSet
        self.onCreate = onCreate
    }

    private var trimmed: String { MailLabels.cleanName(filter) }

    private var shown: [MailLabel] {
        trimmed.isEmpty ? labels : labels.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    private var canCreate: Bool {
        !trimmed.isEmpty && !labels.contains { $0.name.lowercased() == trimmed.lowercased() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField("", text: $filter, prompt: Text(labels.isEmpty ? "Name a new label" : "Find or make a label"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { submit() }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(shown) { label in
                        row(label)
                    }
                    if canCreate {
                        Button {
                            onCreate(trimmed)
                            filter = ""
                        } label: {
                            Label("Make \u{201C}\(trimmed)\u{201D}", systemImage: "plus.circle")
                                .padding(.vertical, 4)
                                .padding(.horizontal, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if shown.isEmpty && !canCreate {
                        Text("No labels yet. Type a name to make one.")
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                }
            }
            .frame(height: 240)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    func row(_ label: MailLabel) -> some View {
        let have = count(label)
        let symbol = have == 0 ? "square" : (have == total ? "checkmark.square.fill" : "minus.square.fill")
        return Button {
            onSet(label, have != total)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(have == 0 ? Color.secondary : Color.accentColor)
                Circle().fill(label.color.swiftUIColor).frame(width: 9, height: 9)
                Text(label.name)
                Spacer()
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(have == 0 ? String(localized: "\(label.name), not on these messages")
                            : have == total ? String(localized: "\(label.name), on these messages")
                            : String(localized: "\(label.name), on some of these messages"))
    }

    /// Return: the first match is put on (or taken off), or a new label is made.
    func submit() {
        if canCreate {
            onCreate(trimmed)
        } else if let first = shown.first {
            onSet(first, count(first) != total)
        }
        filter = ""
    }
}

/// Settings ▸ Labels: the labels with their colors (+ to add, − to remove), and the selected
/// one's name and color. Renaming a label also renames it in Gmail. Changes are kept as made.
/// Below: whether Gmail's categories show as labels (GmailCategories.swift).
struct LabelsSettingsView: View {
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @State private var labels = MailLabels.all
    @State private var showsGmailCategories = BundleSettings.current.usesGmailCategories
    @State private var selection: UUID?
    @State private var isConfirmingRemoval = false
    /// The label being edited and its name when chosen (to tell Gmail about a rename).
    @State private var editing: (id: UUID, name: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    RetroList(id: "labels", items: labels, chosen: selection,
                              choose: { selection = $0 }, minHeight: 340) { label in
                        HStack(spacing: 8) {
                            Circle().fill(label.color.swiftUIColor).frame(width: 10, height: 10)
                            Text(label.name.isEmpty ? "New label" : label.name)
                                .lineLimit(1)
                        }
                    }
                    HStack(spacing: 8) {
                        RetroButton("+ Add Label", id: "label.add") { add() }
                            .help("Add a label")
                        RetroButton("\u{2212} Remove", id: "label.remove") { isConfirmingRemoval = true }
                            .help("Remove the selected label")
                            .disabled(selection == nil)
                    }
                }
                .frame(width: 240)

                editor
                    .environment(\.retroSection, 1)
            }
            if Accounts.all.contains(where: { $0.isGmail && $0.oauthProvider == .google }) {
                RetroToggle("Show Gmail\u{2019}s categories as labels (accounts signed in with Google)", isOn: $showsGmailCategories)
                Text("Inbox mail Gmail puts in Promotions, Social, Updates or Forums, or among Purchases or Reservations, shows that as a gray label. dumbmail asks Gmail about the last \(GmailCategories.days) days of the inbox when new mail comes in and when you Get Mail. They don\u{2019}t choose bundles.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(28)
        .frame(width: 820, alignment: .topLeading)
        .onChange(of: labels) { _, list in MailLabels.write(list) }
        .onChange(of: showsGmailCategories) { _, on in
            var settings = BundleSettings.current
            settings.usesGmailCategories = on
            BundleSettings.write(settings)
        }
        .onAppear { startEditing(selection) }
        .onChange(of: selection) { _, new in
            commitRename()
            startEditing(new)
        }
        .onReceive(NotificationCenter.default.publisher(for: .labelsDidChange)) { _ in
            let saved = MailLabels.all
            if saved != labels { labels = saved }   // made in the label picker meanwhile
        }
        .onDisappear { commitRename() }
        .alert(String(localized: "Remove \u{201C}\(selectedLabel?.name ?? "")\u{201D}?"), isPresented: $isConfirmingRemoval) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It's no longer shown or offered here. Messages keep it on the server; in Gmail it stays a label.")
        }
    }

    private var selectedLabel: MailLabel? { labels.first { $0.id == selection } }

    @ViewBuilder
    var editor: some View {
        if let index = labels.firstIndex(where: { $0.id == selection }) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 14) {
                GridRow {
                    Text("Name:").gridColumnAlignment(.trailing)
                    RetroTextField(text: $labels[index].name, prompt: "Receipts", id: "label.name", onSubmit: { commitRename() })
                        .frame(width: 260)
                }
                GridRow {
                    Text("Color:")
                    HStack(spacing: 8) {
                        Circle().fill(labels[index].color.swiftUIColor).frame(width: 12, height: 12)
                            .accessibilityHidden(true)
                        // The named colors from the keyboard; any other with the Mac's color well.
                        RetroPicker(selection: $labels[index].color, options: colorOptions(labels[index].color))
                        ColorPicker("", selection: colorBinding(index), supportsOpacity: false)
                            .labelsHidden()
                            .help("Choose any color (opens the Colors panel)")
                    }
                }
            }
        } else {
            Text(labels.isEmpty ? "Add a label with +, or press t on a message." : "Choose a label.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    /// The named colors, and the label's own if it's another.
    func colorOptions(_ current: LabelColor) -> [(value: LabelColor, label: String)] {
        var options = AccountColor.allCases.map { (value: LabelColor.named($0), label: $0.name) }
        if case .rgb = current { options.append((current, String(localized: "Custom"))) }
        return options
    }

    /// The color well's color, kept as sRGB when changed.
    func colorBinding(_ index: Int) -> Binding<Color> {
        Binding(get: { labels.indices.contains(index) ? labels[index].color.swiftUIColor : .gray },
                set: { new in
                    guard labels.indices.contains(index) else { return }
                    let chosen = LabelColor(new)
                    if chosen != labels[index].color { labels[index].color = chosen }
                })
    }

    func add() {
        let name = "New label"
        let label = MailLabel(name: name, color: .named(AccountColor.automatic(forIndex: labels.count)),
                              keyword: MailLabels.keyword(for: name, taken: Set(labels.map { $0.keyword.lowercased() })))
        labels.append(label)
        selection = label.id
        // Straight to its name.
        DispatchQueue.main.async { focus?.current = "label.name" }
    }

    func remove() {
        guard let index = labels.firstIndex(where: { $0.id == selection }) else { return }
        labels.remove(at: index)
        editing = nil
        selection = labels.indices.contains(index) ? labels[index].id : labels.last?.id
    }

    func startEditing(_ id: UUID?) {
        editing = id.flatMap { id in labels.first { $0.id == id }.map { (id, $0.name) } }
    }

    /// A finished rename (Return, choosing another label, or leaving): Gmail is told, so its
    /// label keeps up. (Keywords elsewhere don't change; only the name shown does.) A label
    /// just added hasn't been used yet, so there's nothing to rename there.
    func commitRename() {
        guard let editing, let label = labels.first(where: { $0.id == editing.id }) else { return }
        let new = MailLabels.cleanName(label.name)
        // A label just added gets its keyword from the name it's given.
        if editing.name == "New label", !new.isEmpty, new != editing.name,
           let index = labels.firstIndex(where: { $0.id == editing.id }) {
            let taken = Set(labels.filter { $0.id != editing.id }.map { $0.keyword.lowercased() })
            labels[index].keyword = MailLabels.keyword(for: new, taken: taken)
        }
        if !new.isEmpty, new != editing.name, !editing.name.isEmpty, editing.name != "New label" {
            NotificationCenter.default.post(name: .labelRenamed, object: nil, userInfo: ["from": editing.name, "to": new])
        }
        self.editing = (editing.id, new)
    }
}
