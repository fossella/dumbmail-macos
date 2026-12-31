import SwiftUI

/// Settings ▸ Rules: the rules in order (+, −, ↑, ↓, and a checkbox to switch one off), the
/// selected rule's search and action, and where each account's rules run. Changes are kept
/// as they're made.
struct RulesSettingsView: View {
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @State private var rules = Rules.all
    @State private var selection: UUID?
    @State private var accounts = Accounts.all
    @State private var statuses: [UUID: Sieve.Status] = [:]
    @State private var labels = MailLabels.all
    @State private var newLabelName = ""

    private let fieldWidth: CGFloat = 340

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 20) {
                ruleList
                editor
                    .environment(\.retroSection, 1)
            }
            Divider()
            whereRulesRun
        }
        .padding(28)
        .frame(width: 820, alignment: .topLeading)
        .onAppear { reloadStatuses() }
        .onChange(of: rules) { _, list in Rules.write(list) }
        .onReceive(NotificationCenter.default.publisher(for: .sieveStatusDidChange)) { _ in reloadStatuses() }
        .onReceive(NotificationCenter.default.publisher(for: .labelsDidChange)) { _ in labels = MailLabels.all }
        .onReceive(NotificationCenter.default.publisher(for: .accountListDidChange)) { _ in
            accounts = Accounts.all
            reloadStatuses()
        }
    }

    func reloadStatuses() {
        statuses = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, Sieve.status(for: $0.id)) })
    }

    // MARK: List

    var ruleList: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Space on the chosen rule switches it on or off.
            RetroList(id: "rules", items: rules, chosen: selection, choose: { selection = $0 },
                      activate: { toggleRule($0) }, minHeight: 340) { rule in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(rule.isOn ? "[x]" : "[ ]")
                        .font(Brand.mono(.body, weight: .semibold))
                        .onTapGesture { toggleRule(rule.id) }
                        .accessibilityLabel(rule.isOn ? String(localized: "On") : String(localized: "Off"))
                        .help(rule.isOn ? "On: uncheck to switch this rule off (Space)" : "Off: check to switch this rule on (Space)")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.name.isEmpty ? String(localized: "New rule") : rule.name)
                            .lineLimit(1)
                        Text(rule.isUsable ? summary(of: rule) : String(localized: "Not finished"))
                            .font(Brand.mono(.caption))
                            .opacity(0.75)
                            .lineLimit(1)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    RetroButton("+ Add Rule", id: "rule.add") { add() }
                    RetroButton("\u{2212} Remove", id: "rule.remove") { remove() }
                        .disabled(selection == nil)
                }
                HStack(spacing: 8) {
                    RetroButton("\u{2191} Move Up", id: "rule.up") { move(by: -1) }
                        .disabled(index(of: selection).map { $0 == 0 } ?? true)
                    RetroButton("\u{2193} Move Down", id: "rule.down") { move(by: 1) }
                        .disabled(index(of: selection).map { $0 == rules.count - 1 } ?? true)
                }
            }
        }
        .frame(width: 260)
    }

    func toggleRule(_ id: UUID) {
        guard let index = index(of: id) else { return }
        rules[index].isOn.toggle()
    }

    func index(of id: UUID?) -> Int? {
        guard let id else { return nil }
        return rules.firstIndex { $0.id == id }
    }

    func add() {
        let rule = Rule(name: "", query: "", action: .moveToFolder, folder: nil,
                        account: accounts.count == 1 ? accounts.first?.id : Accounts.currentID)
        rules.append(rule)
        selection = rule.id
        // Straight to its name.
        DispatchQueue.main.async { focus?.current = "rule.name" }
    }

    func remove() {
        guard let index = index(of: selection) else { return }
        rules.remove(at: index)
        selection = rules.indices.contains(index) ? rules[index].id : rules.last?.id
    }

    func move(by offset: Int) {
        guard let index = index(of: selection), rules.indices.contains(index + offset) else { return }
        rules.swapAt(index, index + offset)
    }

    // MARK: Editor

    @ViewBuilder
    var editor: some View {
        if let index = index(of: selection) {
            form($rules[index])
        } else {
            Text(rules.isEmpty ? "Add a rule with +." : "Choose a rule.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    func form(_ rule: Binding<Rule>) -> some View {
        let value = rule.wrappedValue
        return VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 14) {
                GridRow {
                    Text("Name:").gridColumnAlignment(.trailing)
                    RetroTextField(text: rule.name, prompt: Rules.defaultName(for: value.query).isEmpty
                                   ? "Receipts" : LocalizedStringResource(stringLiteral: Rules.defaultName(for: value.query)),
                                   id: "rule.name")
                        .frame(width: fieldWidth)
                }
                GridRow {
                    Text("When new mail matches:")
                    RetroTextField(text: rule.query, prompt: "from:shop.example.com subject:order")
                        .frame(width: fieldWidth)
                }
                if accounts.count > 1 {
                    GridRow {
                        Text("In:")
                        RetroPicker(selection: account(rule),
                                    options: [(UUID?.none, String(localized: "Every account"))] + accounts.map { (UUID?.some($0.id), $0.label) })
                    }
                }
                GridRow {
                    Text("Then:")
                    RetroPicker(selection: action(rule), options: Rule.Action.allCases.map { ($0, $0.label) })
                }
                if value.action == .moveToFolder {
                    GridRow {
                        Text("Folder:")
                        folderPicker(rule)
                    }
                }
                if value.action == .applyLabel {
                    GridRow {
                        Text("Label:")
                        labelPicker(rule)
                    }
                }
            }

            if let problem = problem(with: value) {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(Brand.amberInk)
            }
            RetroButton("Apply to Inbox Now") {
                NotificationCenter.default.post(name: .applyRulesNow, object: nil, userInfo: ["rule": value.id])
            }
            .disabled(!value.isUsable || !value.isOn)
            .help("Run this rule on the mail already in the inbox")
        }
    }

    /// The action under a rule's name ("Label “Receipts”").
    func summary(of rule: Rule) -> String {
        if rule.action == .applyLabel, let label = labels.first(where: { $0.id == rule.label }) {
            return String(localized: "Label \u{201C}\(label.name)\u{201D}")
        }
        if rule.action == .moveToFolder, let folder = rule.folder {
            return String(localized: "Move to \(folder.displayName)")
        }
        return rule.action.label
    }

    /// What's missing before a rule can run, if anything.
    func problem(with rule: Rule) -> String? {
        if SearchQuery.parse(rule.query).isEmpty { return String(localized: "Type a search for the mail this rule is for.") }
        if rule.action == .moveToFolder {
            if rule.account == nil { return String(localized: "Choose an account: each account has its own folders.") }
            if rule.folder == nil { return String(localized: "Choose a folder.") }
        }
        if rule.action == .applyLabel, rule.label == nil {
            return labels.isEmpty ? String(localized: "Make a label first: type a name in Label, or use Settings ▸ Labels.") : String(localized: "Choose a label.")
        }
        return nil
    }

    /// The account picker; a folder belongs to one account, so changing it clears the folder.
    func account(_ rule: Binding<Rule>) -> Binding<UUID?> {
        Binding(get: { rule.wrappedValue.account }, set: { new in
            if new != rule.wrappedValue.account { rule.wrappedValue.folder = nil }
            rule.wrappedValue.account = new
        })
    }

    /// The action picker; moving to a folder needs one account, so it picks the one on screen.
    func action(_ rule: Binding<Rule>) -> Binding<Rule.Action> {
        Binding(get: { rule.wrappedValue.action }, set: { new in
            rule.wrappedValue.action = new
            if new == .moveToFolder, rule.wrappedValue.account == nil { rule.wrappedValue.account = Accounts.currentID }
            if new != .moveToFolder { rule.wrappedValue.folder = nil }
            if new != .applyLabel { rule.wrappedValue.label = nil }
        })
    }

    /// The label picker, with a field to make a new one (labels apply in every account).
    func labelPicker(_ rule: Binding<Rule>) -> some View {
        HStack(spacing: 8) {
            RetroPicker(selection: rule.label,
                        options: [(UUID?.none, String(localized: "Choose…"))] + labels.map { (UUID?.some($0.id), $0.name) })
            RetroTextField(text: $newLabelName, prompt: "New label", onSubmit: {
                guard let made = MailLabels.make(newLabelName) else { return }
                labels = MailLabels.all
                rule.wrappedValue.label = made.id
                newLabelName = ""
            })
            .frame(width: 140)
            .help("Type a name and press Return to make a label")
        }
    }

    @ViewBuilder
    func folderPicker(_ rule: Binding<Rule>) -> some View {
        if let account = rule.wrappedValue.account {
            let folders = MailStore.forAccount(account).cachedFolders().filter { $0.id != Folder.inbox.id && !$0.isLocal }
            RetroPicker(selection: rule.folder,
                        options: [(Folder?.none, String(localized: "Choose…"))] + folders.map { (Folder?.some($0), $0.displayName) })
        } else {
            Text("Choose an account first.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Where they run

    var whereRulesRun: some View {
        VStack(alignment: .leading, spacing: 6) {
            RetroHeading(Text("Where rules run"))
            ForEach(accounts) { account in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: icon(for: statuses[account.id]?.state ?? .unknown))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    if accounts.count > 1 {
                        Text(account.label).fontWeight(.medium)
                    }
                    Text(summary(for: account))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
        // A stop, though there's nothing to change: Tab (and with it VoiceOver) comes here, since
        // whether rules run with dumbmail closed is worth hearing.
        .accessibilityElement(children: .combine)
        .retroStop("rules.where")
    }

    func icon(for state: Sieve.Status.State) -> String {
        switch state {
        case .installed: return "server.rack"
        case .failed: return "exclamationmark.triangle"
        case .unknown: return "ellipsis"
        case .unavailable, .otherScript: return "macwindow"
        }
    }

    /// One line: on the server (and how many stay in dumbmail), or in dumbmail and why.
    func summary(for account: AccountSettings) -> String {
        let status = statuses[account.id] ?? Sieve.Status()
        let mine = Rules.applying(to: account.id, in: rules)
        switch status.state {
        case .installed:
            let here = mine.filter { !status.installed.contains($0.id) }.count
            return here == 0
                ? String(localized: "On the server, so they work even when dumbmail is closed.")
                : String(localized: "On the server, except \(here) rules that dumbmail runs while it\u{2019}s open.")
        case .unknown:
            return String(localized: "Checking whether the server can run rules…")
        case .failed:
            return status.detail
        case .unavailable, .otherScript:
            return String(localized: "In dumbmail, while it\u{2019}s open. \(status.detail)")
        }
    }
}
