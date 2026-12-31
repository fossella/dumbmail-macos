import SwiftUI

/// Why the folder picker is open.
enum FolderPickerPurpose: String, Identifiable {
    case open    // l: go to a folder, or to another account
    case move    // s: save the highlighted message to a folder (in this account)
    var id: String { rawValue }
}

/// A list of folders. Arrow keys to choose, Return to pick, Esc to cancel.
///
/// Shows the account on screen's cached folders at once, then refreshes them from the server.
/// With `includeOtherAccounts`, each other account gets a single row at the top (choosing it
/// opens that account's inbox), so switching never means scrolling past a long folder list.
/// Saved searches, when given, come first of all, then labels (choosing one shows the mail with
/// that label). The highlight starts on this account's first folder, so ↑ reaches the saved
/// searches, labels, and other accounts.
struct FolderPicker: View {
    let title: String
    /// The account on screen.
    let accountID: UUID
    var includeOtherAccounts = false
    /// Saved searches to list at the top (going to a folder only), and what choosing one does.
    var savedSearches: [SavedSearchRow] = []
    var onSavedSearch: @MainActor (UUID) -> Void = { _ in }
    /// Labels to list after the saved searches (going to a folder only), and what choosing one does.
    var labels: [MailLabel] = []
    var onLabel: @MainActor (MailLabel) -> Void = { _ in }
    /// Called with the chosen folder and the account it belongs to.
    let onChoose: @MainActor (UUID, Folder) -> Void

    /// A saved search as a row: its name, and where it looks ("every account", an address, or
    /// "" when there's only one account).
    struct SavedSearchRow: Identifiable, Hashable {
        let id: UUID
        let name: String
        let place: String
    }

    /// A row: a folder in a particular account, or a saved search.
    struct Choice: Hashable {
        let account: UUID
        let folder: Folder
        var savedSearch: UUID? = nil
        var label: UUID? = nil
    }

    @State private var otherAccounts: [AccountSettings] = []
    /// The account on screen, for its folders' names and icons.
    @State private var account: AccountSettings?
    @State private var currentLabel = ""
    @State private var folders: [Folder] = []
    @State private var selection: Choice?
    @State private var status = String(localized: "Loading…")
    @Environment(\.dismiss) private var dismiss

    init(title: String, accountID: UUID, includeOtherAccounts: Bool = false,
         savedSearches: [SavedSearchRow] = [], onSavedSearch: @escaping @MainActor (UUID) -> Void = { _ in },
         labels: [MailLabel] = [], onLabel: @escaping @MainActor (MailLabel) -> Void = { _ in },
         onChoose: @escaping @MainActor (UUID, Folder) -> Void) {
        self.title = title
        self.accountID = accountID
        self.includeOtherAccounts = includeOtherAccounts
        self.savedSearches = savedSearches
        self.onSavedSearch = onSavedSearch
        self.labels = labels
        self.onLabel = onLabel
        self.onChoose = onChoose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .padding(12)

            List(selection: $selection) {
                if !savedSearches.isEmpty {
                    Section("Saved searches") {
                        ForEach(savedSearches) { search in
                            HStack {
                                Label(search.name, systemImage: "magnifyingglass")
                                if !search.place.isEmpty {
                                    Spacer()
                                    Text(search.place)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            .tag(Choice(account: accountID, folder: .inbox, savedSearch: search.id))
                        }
                    }
                }
                if !labels.isEmpty {
                    Section("Labels") {
                        ForEach(labels) { label in
                            Label {
                                Text(label.name)
                            } icon: {
                                Image(systemName: "tag.fill")
                                    .foregroundStyle(label.color.swiftUIColor)
                            }
                            .help("Show the mail labeled \u{201C}\(label.name)\u{201D}")
                            .tag(Choice(account: accountID, folder: .inbox, label: label.id))
                        }
                    }
                }
                if otherAccounts.isEmpty && savedSearches.isEmpty && labels.isEmpty {
                    folderRows
                } else {
                    if !otherAccounts.isEmpty {
                        Section("Other accounts") {
                            ForEach(otherAccounts) { account in
                                Text(account.label)
                                    .tag(Choice(account: account.id, folder: .inbox))
                                    .help("Switch to \(account.label) and open its inbox")
                            }
                        }
                    }
                    Section(currentLabel) {
                        folderRows
                    }
                }
            }

            HStack(spacing: 20) {
                Text(status)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .help("Close without choosing (Esc)")
                Button("Choose") { choose() }
                    .keyboardShortcut(.defaultAction)
                    .help("Use the highlighted folder, account, saved search, or label (Return)")
                    .disabled(selection == nil)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .font(Brand.mono(.body))
        .frame(minWidth: 380, minHeight: 360)
        .task { await load() }
    }

    /// The account on screen's folders, by the names the app gives them (Gmail's All Mail is
    /// Archive, with its server name beside it), with the special ones' icons.
    var folderRows: some View {
        ForEach(folders, id: \.self) { folder in
            let title = account?.title(for: folder) ?? folder.displayName
            HStack {
                Label(title, systemImage: Folder.symbol(for: folder, in: account, filled: false))
                // Renamed ones (Gmail's All Mail as Archive) also say what the server calls them.
                if title != folder.displayName {
                    Spacer()
                    Text(folder.displayName)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .help(folder.displayName)
            .tag(Choice(account: accountID, folder: folder))
        }
    }

    /// INBOX first, then alphabetical by the names shown.
    func sorted(_ list: [Folder]) -> [Folder] {
        guard let account else { return list }
        return list.sorted { lhs, rhs in
            if lhs.isInbox != rhs.isInbox { return lhs.isInbox }
            return account.title(for: lhs).localizedStandardCompare(account.title(for: rhs)) == .orderedAscending
        }
    }

    func load() async {
        let all = FocusFilter.visible(Accounts.all)   // not the accounts a Focus hides
        account = all.first { $0.id == accountID }
        currentLabel = account?.label ?? ""
        otherAccounts = includeOtherAccounts ? all.filter { $0.id != accountID } : []

        let store = MailStore.forAccount(accountID)
        let cached = store.cachedFolders()
        folders = cached.isEmpty ? [.inbox] : sorted(cached)
        selectFirstFolder()

        do {
            let live = try await MailClient.listFolders(account: accountID)
            store.saveFolders(live)
            folders = sorted(store.cachedFolders())   // the server's, and any kept on this Mac only
            // Keep the highlight if it's still there (or on another account's row, a saved search, or a label).
            if let selection, selection.savedSearch == nil, selection.label == nil, selection.account == accountID, !folders.contains(selection.folder) {
                selectFirstFolder()
            }
            status = "\(live.count) folders"
        } catch {
            status = cached.isEmpty ? String(localized: "Error: \(friendlyDescription(of: error))") : String(localized: "Offline: showing saved folders")
        }
    }

    func selectFirstFolder() {
        selection = folders.first.map { Choice(account: accountID, folder: $0) }
    }

    func choose() {
        guard let selection else { return }
        dismiss()
        if let search = selection.savedSearch {
            onSavedSearch(search)
        } else if let id = selection.label, let label = labels.first(where: { $0.id == id }) {
            onLabel(label)
        } else {
            onChoose(selection.account, selection.folder)
        }
    }
}
