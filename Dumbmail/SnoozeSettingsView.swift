import SwiftUI

/// Settings ▸ Snooze: where snoozed mail is kept, the same for all accounts or per account.
/// Changes are kept as they're made, and apply to messages snoozed from then on.
struct SnoozeSettingsView: View {
    @State private var accounts = Accounts.all
    @State private var accountID = Accounts.currentID
    @State private var sameForAll = Snooze.sameForAll
    @State private var settings = Snooze.Settings.standard
    /// The account (or shared set) whose settings are in `settings`; saving waits until loaded.
    @State private var loadedFor: UUID?
    /// The folder name as typed, saved when it's a usable name.
    @State private var folderName = Snooze.defaultFolderName
    /// Bumped when a setting is saved, so the list's lines are read again.
    @State private var listVersion = 0

    private var account: AccountSettings? { accounts.first { $0.id == accountID } }
    private var isShared: Bool { sameForAll || accounts.count < 2 }
    private var editingID: UUID { isShared ? Snooze.allAccountsID : accountID }

    // Every account down the left with where its snoozed mail goes; the chosen one (or the
    // shared settings) beside it.
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            if accounts.count > 1 {
                AccountStatusList(accounts: accounts, selected: accountID, showsDots: false, height: 360,
                                  status: { .init(text: storageLine(for: $0.id)) },
                                  onSelect: { accountID = $0 }) {
                    RetroToggle("Same for all accounts", isOn: $sameForAll)
                        .help("One setting for every account, instead of one for each")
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
            Snooze.setSameForAll(isOn, startingFrom: accountID, accounts: accounts.map(\.id))
            load()
        }
        .onChange(of: settings) { _, new in
            if loadedFor == editingID {
                saveFiled(new)
                listVersion += 1
            }
        }
        .onChange(of: folderName) { _, name in
            if Snooze.folderNameProblem(name) == nil { settings.folderName = Snooze.cleanFolderName(name) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .accountListDidChange)) { _ in
            accounts = Accounts.all
            if !accounts.contains(where: { $0.id == accountID }) { accountID = Accounts.currentID }
            load()
        }
    }

    /// "In “Snoozed” on the server" or "On this Mac only", for the list.
    func storageLine(for id: UUID) -> String {
        _ = listVersion
        let settings = Snooze.settings(for: id)
        switch settings.storage {
        case .server: return String(localized: "In \u{201C}\(settings.folderName)\u{201D} on the server")
        case .local: return "On this Mac only"
        }
    }

    var editor: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isShared && accounts.count > 1 {
                Text("Shared by all accounts.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            RetroHeading(Text(isShared || account == nil ? String(localized: "Keep snoozed mail:") : String(localized: "Keep \(account?.label ?? "")\u{2019}s snoozed mail:")))
            RetroPicker(selection: $settings.storage,
                        options: [(Snooze.Storage.server, String(localized: "On the server, in a folder")),
                                  (Snooze.Storage.local, String(localized: "On this Mac only"))])

            Group {
                switch settings.storage {
                case .server:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Snoozed mail moves to this folder, so it's out of your inbox in every mail app.")
                        HStack {
                            Text("Folder:")
                            RetroTextField(text: $folderName, prompt: LocalizedStringResource(stringLiteral: Snooze.defaultFolderName))
                                .frame(width: 220)
                        }
                        if let problem = Snooze.folderNameProblem(folderName) {
                            Text(problem)
                                .foregroundStyle(Brand.danger)
                        }
                    }
                case .local:
                    Text("Snoozed mail is hidden only in dumbmail; other mail apps still show it in your inbox.")
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    func load() {
        // Read through the account, which reads the shared set when settings are shared.
        settings = Snooze.settings(for: accountID)
        folderName = settings.folderName
        loadedFor = editingID
        listVersion += 1
    }

    func saveFiled(_ new: Snooze.Settings) {
        Snooze.save(new, for: accountID)   // filed under the shared id when shared
    }
}
