import SwiftUI

/// The Advanced Search form's fields. It reads a search as typed and writes one back, so the
/// form is only a way of filling in the operators (SearchQuery): what it can't show in a field
/// of its own (a second from:, a label:) stays in Words, as typed.
nonisolated struct AdvancedSearch: Equatable {
    enum Choice: Equatable, CaseIterable {
        case any, yes, no
    }

    var words = ""
    var without = ""
    var from = ""
    var to = ""
    var subject = ""
    var folder = ""
    /// The first and last days to look at, both included.
    var firstDay: Date?
    var lastDay: Date?
    var attachment = Choice.any
    var unread = Choice.any
    var flagged = Choice.any

    init() {}

    init(_ text: String, calendar: Calendar = .current) {
        let query = SearchQuery.parse(text, calendar: calendar)
        var extra: [String] = []
        var left: [String] = []
        for term in query.terms {
            switch (term.field, term.isExcluded) {
            case (.anywhere, false): extra.append(Self.quoted(term.text, if: term.isPhrase))
            case (.anywhere, true): left.append(Self.quoted(term.text, if: term.isPhrase))
            case (.from, false) where from.isEmpty: from = term.text
            case (.to, false) where to.isEmpty: to = term.text
            case (.subject, false) where subject.isEmpty: subject = term.text
            default: extra.append(Self.token(term))
            }
        }
        for label in query.labels {
            extra.append((label.isExcluded ? "-" : "") + "label:" + Self.quoted(label.name))
        }
        words = extra.joined(separator: " ")
        without = left.joined(separator: " ")
        folder = query.folder ?? ""
        firstDay = query.after   // after:X starts the day after X, the first day included
        lastDay = query.before.flatMap { calendar.date(byAdding: .day, value: -1, to: $0) }
        attachment = Self.choice(query.hasAttachment)
        unread = Self.choice(query.isUnread)
        flagged = Self.choice(query.isFlagged)
    }

    /// The search to type: operators for the fields filled in.
    func text(calendar: Calendar = .current) -> String {
        var parts: [String] = []
        let typed = words.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty { parts.append(typed) }
        for (key, value) in [("from", from), ("to", to), ("subject", subject)] {
            let value = Self.clean(value)
            if !value.isEmpty { parts.append(key + ":" + Self.quoted(value)) }
        }
        for token in SearchQuery.tokens(in: without) where SearchQuery.hasWords(token.value) {
            parts.append("-" + Self.quoted(token.value, if: token.isQuoted || token.value.contains(" ")))
        }
        let folder = Self.clean(folder)
        if !folder.isEmpty { parts.append("in:" + Self.quoted(folder)) }
        if let firstDay, let before = calendar.date(byAdding: .day, value: -1, to: firstDay) {
            parts.append("after:" + Self.day(before, calendar))
        }
        if let lastDay, let after = calendar.date(byAdding: .day, value: 1, to: lastDay) {
            parts.append("before:" + Self.day(after, calendar))
        }
        if let part = Self.operator(attachment, yes: "has:attachment", no: "-has:attachment") { parts.append(part) }
        if let part = Self.operator(unread, yes: "is:unread", no: "is:read") { parts.append(part) }
        if let part = Self.operator(flagged, yes: "is:flagged", no: "-is:flagged") { parts.append(part) }
        return parts.joined(separator: " ")
    }

    // MARK: - Helpers

    /// A term as it would be typed.
    static func token(_ term: SearchQuery.Term) -> String {
        let key: String
        switch term.field {
        case .anywhere: key = ""
        case .from: key = "from:"
        case .to: key = "to:"
        case .subject: key = "subject:"
        }
        return (term.isExcluded ? "-" : "") + key + quoted(term.text, if: term.isPhrase)
    }

    /// In quotes if asked, or if it has a space (so it stays one value).
    static func quoted(_ text: String, if phrase: Bool = false) -> String {
        phrase || text.contains(where: \.isWhitespace) ? "\"" + text + "\"" : text
    }

    /// Quotes can't be typed inside a quoted value, so they're left out.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "").trimmingCharacters(in: .whitespaces)
    }

    static func day(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func choice(_ value: Bool?) -> Choice {
        value.map { $0 ? .yes : .no } ?? .any
    }

    static func `operator`(_ choice: Choice, yes: String, no: String) -> String? {
        switch choice {
        case .any: nil
        case .yes: yes
        case .no: no
        }
    }
}

/// Advanced Search…: the search as a form, for those who'd rather not type operators.
struct AdvancedSearchView: View {
    @State private var form: AdvancedSearch
    let onSearch: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    init(text: String, onSearch: @escaping (String) -> Void) {
        _form = State(initialValue: AdvancedSearch(text))
        self.onSearch = onSearch
    }

    private var canSearch: Bool {
        !SearchQuery.parse(form.text()).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Advanced Search")
                .font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Words:").gridColumnAlignment(.trailing)
                    TextField("", text: $form.words, prompt: Text("invoice \"exact phrase\""))
                }
                GridRow {
                    Text("Without:")
                    TextField("", text: $form.without, prompt: Text("newsletter"))
                }
                GridRow {
                    Text("From:")
                    TextField("", text: $form.from, prompt: Text("name or address"))
                }
                GridRow {
                    Text("To or Cc:")
                    TextField("", text: $form.to, prompt: Text("name or address"))
                }
                GridRow {
                    Text("Subject:")
                    TextField("", text: $form.subject)
                }
                GridRow {
                    Text("Folder:")
                    TextField("", text: $form.folder, prompt: Text("Any folder"))
                }
                GridRow {
                    Text("Dated:")
                    HStack(spacing: 8) {
                        dayField("From", day: $form.firstDay)
                        dayField("through", day: $form.lastDay)
                    }
                }
                GridRow {
                    Text("Attachments:")
                    choicePicker($form.attachment, yes: "With attachments", no: "Without attachments")
                }
                GridRow {
                    Text("Read:")
                    choicePicker($form.unread, yes: "Unread", no: "Read")
                }
                GridRow {
                    Text("Flagged:")
                    choicePicker($form.flagged, yes: "Flagged", no: "Not flagged")
                }
            }
            .textFieldStyle(.roundedBorder)
            Text(form.text().isEmpty ? " " : form.text())
                .font(Brand.mono(.caption))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .textSelection(.enabled)
                .help("What goes in the search field; you can type this yourself next time")
            HStack {
                Button("Clear") { form = AdvancedSearch() }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Search") {
                    onSearch(form.text())
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSearch)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    /// A day that can be left out: a checkbox, and the date once it's on.
    private func dayField(_ label: LocalizedStringKey, day: Binding<Date?>) -> some View {
        HStack(spacing: 4) {
            Toggle(label, isOn: Binding(
                get: { day.wrappedValue != nil },
                set: { day.wrappedValue = $0 ? Calendar.current.startOfDay(for: Date()) : nil }))
            DatePicker("", selection: Binding(
                get: { day.wrappedValue ?? Calendar.current.startOfDay(for: Date()) },
                set: { day.wrappedValue = Calendar.current.startOfDay(for: $0) }),
                       displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.field)
                .disabled(day.wrappedValue == nil)
        }
    }

    private func choicePicker(_ choice: Binding<AdvancedSearch.Choice>, yes: LocalizedStringKey,
                              no: LocalizedStringKey) -> some View {
        Picker("", selection: choice) {
            Text("Any").tag(AdvancedSearch.Choice.any)
            Text(yes).tag(AdvancedSearch.Choice.yes)
            Text(no).tag(AdvancedSearch.Choice.no)
        }
        .labelsHidden()
        .fixedSize()
    }
}
