import SwiftUI

/// A saved search (a smart mailbox, Thunderbird and Apple Mail style): a name, a search in the
/// usual language (`from:ann has:attachment`), and where it looks: one account, or every account
/// (nil). Opening one runs the search and shows the results under its name; they stay current
/// as mail comes and goes, since a search is re-run whenever the list refreshes.
nonisolated struct SavedSearch: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var query: String
    /// The account it searches; nil for every account.
    var account: UUID?

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }
}

/// The saved searches, app-wide, in the order made, as JSON under `savedSearches`.
nonisolated enum SavedSearches {
    static let key = "savedSearches"

    static var all: [SavedSearch] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([SavedSearch].self, from: data) else { return [] }
        return list
    }

    static func write(_ list: [SavedSearch]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
        Task { @MainActor in NotificationCenter.default.post(name: .savedSearchesDidChange, object: nil) }
    }

    /// Adds a new one, or replaces the one with the same id (keeping its place).
    static func upsert(_ search: SavedSearch) {
        var list = all
        if let index = list.firstIndex(where: { $0.id == search.id }) {
            list[index] = search
        } else {
            list.append(search)
        }
        write(list)
    }

    static func remove(_ id: UUID) {
        write(all.filter { $0.id != id })
    }

    /// The ones that can be opened: every-account searches, and those whose account still
    /// exists. (A removed account's searches are kept, in case it's added back, but not shown.)
    static func visible(_ list: [SavedSearch], accounts: [UUID]) -> [SavedSearch] {
        list.filter { search in search.account.map { accounts.contains($0) } ?? true }
    }

    /// The name a new saved search starts with: what was typed, shortened if long.
    static func defaultName(for query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        return trimmed.count <= 40 ? trimmed : String(trimmed.prefix(39)) + "…"
    }
}

extension Notification.Name {
    /// A saved search was added, changed, or deleted.
    static let savedSearchesDidChange = Notification.Name("savedSearchesDidChange")
}

/// A saved search being made or edited in the sheet.
struct SavedSearchEdit: Identifiable {
    var search: SavedSearch
    let isNew: Bool
    var id: UUID { search.id }
}

/// Save Search… and Edit Saved Search…: its name, the search itself, and where it looks.
struct SaveSearchView: View {
    @State var search: SavedSearch
    let isNew: Bool
    let accounts: [AccountSettings]
    let onSave: (SavedSearch) -> Void
    let onDelete: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss

    /// Spelled out: the main window creates it with arguments.
    init(edit: SavedSearchEdit, accounts: [AccountSettings],
         onSave: @escaping (SavedSearch) -> Void, onDelete: @escaping (UUID) -> Void) {
        _search = State(initialValue: edit.search)
        isNew = edit.isNew
        self.accounts = accounts
        self.onSave = onSave
        self.onDelete = onDelete
    }

    private var canSave: Bool {
        !search.name.trimmingCharacters(in: .whitespaces).isEmpty && !SearchQuery.parse(search.query).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "Save Search" : "Edit Saved Search")
                .font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Name:").gridColumnAlignment(.trailing)
                    TextField("", text: $search.name, prompt: Text("Invoices"))
                }
                GridRow {
                    Text("Search for:")
                    TextField("", text: $search.query, prompt: Text("from:ann has:attachment"))
                        .font(Brand.mono(.body))
                }
                if accounts.count > 1 {
                    GridRow {
                        Text("Look in:")
                        Picker("", selection: $search.account) {
                            Text("Every account").tag(UUID?.none)
                            Divider()
                            ForEach(accounts) { account in
                                Text(account.label).tag(UUID?.some(account.id))
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) {
                        onDelete(search.id)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    var saved = search
                    saved.name = saved.name.trimmingCharacters(in: .whitespaces)
                    saved.query = saved.trimmedQuery
                    onSave(saved)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

extension ContentView {
    // MARK: - Saved searches

    /// The saved searches that can be opened now, in the order made.
    var visibleSavedSearches: [SavedSearch] {
        SavedSearches.visible(savedSearches, accounts: accounts.map(\.id))
    }

    /// The saved search on screen: the one last opened, as long as the search field still
    /// holds its search and the window looks where it looks (its account, or All Inboxes for an
    /// every-account search when there's more than one account). Typing a different search, or
    /// switching away, simply makes it an ordinary search again.
    var shownSavedSearch: SavedSearch? {
        guard let id = savedSearchID, let search = savedSearches.first(where: { $0.id == id }),
              search.trimmedQuery == searchText.trimmingCharacters(in: .whitespaces) else { return nil }
        if let account = search.account {
            guard accounts.count == 1 || (!isAllInboxes && account == accountID) else { return nil }
        } else if accounts.count > 1 {
            guard isAllInboxes else { return nil }
        }
        return search
    }

    /// Opens a saved search: goes to its account (or All Inboxes for every account), then
    /// runs it.
    func openSavedSearch(_ search: SavedSearch) {
        if let account = search.account, accounts.count > 1, account != accountID || isAllInboxes,
           accounts.contains(where: { $0.id == account }) {
            // start() empties the search field, then picks this up.
            pendingSavedSearch = search
            switchAccount(to: account)
            return
        }
        if search.account == nil, accounts.count > 1, !isAllInboxes {
            showAllInboxes()   // (empties the search field at once)
        }
        savedSearchID = search.id
        searchText = search.trimmedQuery
        leaveSearchField()
    }

    func openSavedSearch(id: UUID) {
        if let search = savedSearches.first(where: { $0.id == id }) { openSavedSearch(search) }
    }

    /// Save Search… is possible while there's a search worth saving.
    var canSaveSearch: Bool {
        isSearching && !SearchQuery.parse(searchText).isEmpty
    }

    /// Save Search…: the search on screen, named after itself, looking where the window looks.
    /// (On a saved search, it edits that one instead.)
    func saveSearch() {
        if let shown = shownSavedSearch {
            editingSavedSearch = SavedSearchEdit(search: shown, isNew: false)
            return
        }
        guard canSaveSearch else { return }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let search = SavedSearch(name: SavedSearches.defaultName(for: query), query: query,
                                 account: isAllInboxes ? nil : accountID)
        editingSavedSearch = SavedSearchEdit(search: search, isNew: true)
    }

    func editShownSavedSearch() {
        if let shown = shownSavedSearch { editingSavedSearch = SavedSearchEdit(search: shown, isNew: false) }
    }

    /// The sheet's Save: kept, then shown (the search or where it looks may have changed).
    func savedSearchSaved(_ search: SavedSearch) {
        SavedSearches.upsert(search)
        savedSearches = SavedSearches.all
        openSavedSearch(search)
        status = String(localized: "Saved \u{201C}\(search.name)\u{201D}. It's in the folder list (l) and the Mailbox menu.")
    }

    func savedSearchDeleted(_ id: UUID) {
        let name = savedSearches.first { $0.id == id }?.name ?? String(localized: "the saved search")
        SavedSearches.remove(id)
        savedSearches = SavedSearches.all
        if savedSearchID == id { savedSearchID = nil }
        status = String(localized: "Deleted \u{201C}\(name)\u{201D}. The search is still on screen until you press Esc.")
    }

    /// Where a saved search looks, for lists: "every account", or the account's address.
    func savedSearchPlace(_ search: SavedSearch) -> String {
        guard let account = search.account else { return String(localized: "every account") }
        return accounts.first { $0.id == account }?.label ?? ""
    }
}
