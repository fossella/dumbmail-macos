import Foundation
import os

/// The address books of accounts signed in with Google or Microsoft, for address suggestions:
/// Google Contacts (and Google's "other contacts", the people you've written to without saving
/// them) through the People API, and Outlook contacts through Microsoft Graph. Read only:
/// dumbmail never changes them.
///
/// Downloaded into the account's cache (so they're encrypted with it, and go with the account)
/// and downloaded again once they're more than six hours old: when Compose opens, right after
/// signing in, and with Update Now in Settings ▸ General. An address book that's also in the
/// Mac's Contacts (System Settings ▸ Internet Accounts) does no harm: one address is one
/// suggestion.
nonisolated struct ProviderContact: Sendable, Equatable {
    /// Lowercased.
    var address: String
    var name: String
    /// In the address book, rather than one of Google's "other contacts".
    var saved: Bool
    /// The contact it belongs to at Google or Microsoft (Google's resource name, Graph's id),
    /// so one person's several addresses can be shown together. Empty if not known.
    var person = ""
}

nonisolated enum ProviderContacts {
    /// Settings ▸ General ▸ "Also suggest people from…".
    static let enabledKey = "suggestFromProviderContacts"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// How old a download can get before Compose asks for a new one.
    static let maxAge: TimeInterval = 6 * 3600
    /// After a failure, how long before Compose tries again on its own (Update Now always does).
    static let retryAfter: TimeInterval = 3600

    static func canSync(_ account: AccountSettings) -> Bool { account.oauthProvider != nil }

    // MARK: What went wrong last

    private static func errorKey(_ account: UUID) -> String { "providerContactsError.\(account.uuidString)" }

    /// Why the last download failed, for Settings; nil after one worked.
    static func lastError(for account: UUID) -> String? {
        UserDefaults.standard.string(forKey: errorKey(account))
    }

    static func setLastError(_ message: String?, for account: UUID) {
        UserDefaults.standard.set(message, forKey: errorKey(account))
    }

    /// Turned off: every account's downloaded copy goes.
    static func forgetAll() {
        for account in Accounts.all where canSync(account) {
            MailStore.forAccount(account.id).forgetProviderContacts()
            setLastError(nil, for: account.id)
        }
    }

    // MARK: Downloading

    /// One address as an address book gives it: the contact's name and which contact it is.
    struct Entry: Sendable, Equatable {
        var name: String
        var address: String
        var person = ""
    }

    /// Everything in an account's address book, merged: one entry per address.
    static func download(_ account: AccountSettings) async throws -> [ProviderContact] {
        switch account.oauthProvider {
        case .google:
            let saved = try await googlePeople(googleConnectionsURL, list: \.connections, account: account)
            // A sign-in can leave this one out (Google lets people untick it); the rest still counts.
            let others: [Entry]
            do {
                others = try await googlePeople(googleOtherContactsURL, list: \.otherContacts, account: account)
            } catch ProviderContactsError.permissionNeeded {
                others = []
            }
            return merge(saved: saved, others: others)
        case .microsoft:
            var saved = try await graphContacts(graphContactsURL, account: account)
            for folder in try await graphFolders(account) {
                saved += try await graphContacts(graphContactsURL(folder: folder), account: account)
            }
            return merge(saved: saved, others: [])
        case nil:
            return []
        }
    }

    /// One entry per address (lowercased, trimmed, with an @): saved contacts over other ones,
    /// and the first name given (a saved contact's over an other one's). A "name" that's just
    /// the address counts as none. The contact it belongs to comes with the entry kept.
    static func merge(saved: [Entry], others: [Entry]) -> [ProviderContact] {
        var byAddress: [String: ProviderContact] = [:]
        var order: [String] = []
        for (list, isSaved) in [(saved, true), (others, false)] {
            for entry in list {
                let address = entry.address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let parts = address.split(separator: "@", omittingEmptySubsequences: false)
                guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { continue }
                var name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if name.lowercased() == address { name = "" }
                if var known = byAddress[address] {
                    if known.name.isEmpty { known.name = name }
                    byAddress[address] = known
                } else {
                    byAddress[address] = ProviderContact(address: address, name: name, saved: isSaved, person: entry.person)
                    order.append(address)
                }
            }
        }
        return order.compactMap { byAddress[$0] }
    }

    /// No address book is this big; a server repeating itself shouldn't keep us going forever.
    static let maxPages = 200

    // MARK: Google (People API)

    static let googleConnectionsURL = URL(string: "https://people.googleapis.com/v1/people/me/connections?personFields=names,emailAddresses&pageSize=1000")!
    static let googleOtherContactsURL = URL(string: "https://people.googleapis.com/v1/otherContacts?readMask=names,emailAddresses&pageSize=1000")!

    struct GooglePerson: Decodable {
        struct Name: Decodable { var displayName: String? }
        struct Email: Decodable { var value: String? }
        /// "people/c123" or "otherContacts/c123", always given.
        var resourceName: String?
        var names: [Name]?
        var emailAddresses: [Email]?
    }

    struct GooglePage: Decodable {
        var connections: [GooglePerson]?
        var otherContacts: [GooglePerson]?
        var nextPageToken: String?
    }

    /// Each person's addresses, with their name.
    static func addresses(of people: [GooglePerson]) -> [Entry] {
        people.flatMap { person -> [Entry] in
            let name = person.names?.lazy.compactMap(\.displayName).first ?? ""
            return (person.emailAddresses ?? []).compactMap(\.value).map {
                Entry(name: name, address: $0, person: person.resourceName ?? "")
            }
        }
    }

    static func googlePeople(_ first: URL, list: KeyPath<GooglePage, [GooglePerson]?>,
                             account: AccountSettings) async throws -> [Entry] {
        var found: [Entry] = []
        var pageToken: String?
        for _ in 0..<maxPages {
            let url = pageToken.map { pageURL(first, token: $0) } ?? first
            let page = try JSONDecoder().decode(GooglePage.self, from: try await get(url, account: account))
            found += addresses(of: page[keyPath: list] ?? [])
            guard let next = page.nextPageToken, !next.isEmpty, next != pageToken else { break }
            pageToken = next
        }
        return found
    }

    static func pageURL(_ first: URL, token: String) -> URL {
        var components = URLComponents(url: first, resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "pageToken", value: token)]
        // URLComponents leaves "+" alone, which servers read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    // MARK: Microsoft (Graph)

    /// The default Contacts folder.
    static let graphContactsURL = URL(string: "https://graph.microsoft.com/v1.0/me/contacts?$select=id,displayName,emailAddresses&$top=500")!
    /// The folders made beside it (not inside them: Outlook rarely nests contact folders).
    static let graphFoldersURL = URL(string: "https://graph.microsoft.com/v1.0/me/contactFolders?$select=id&$top=100")!

    static func graphContactsURL(folder: String) -> URL {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove("/")
        let id = folder.addingPercentEncoding(withAllowedCharacters: allowed) ?? folder
        return URL(string: "https://graph.microsoft.com/v1.0/me/contactFolders/\(id)/contacts?$select=id,displayName,emailAddresses&$top=500")!
    }

    struct GraphContact: Decodable {
        struct Email: Decodable { var name: String?; var address: String? }
        var id: String?
        var displayName: String?
        var emailAddresses: [Email]?
    }

    struct GraphPage<Item: Decodable>: Decodable {
        var value: [Item]
        var nextLink: String?

        enum CodingKeys: String, CodingKey {
            case value
            case nextLink = "@odata.nextLink"
        }
    }

    struct GraphFolder: Decodable { var id: String }

    /// Each contact's addresses, with the contact's name (else the one stored with the address).
    static func addresses(of contacts: [GraphContact]) -> [Entry] {
        contacts.flatMap { contact -> [Entry] in
            let name = contact.displayName ?? ""
            return (contact.emailAddresses ?? []).compactMap { email in
                email.address.map { Entry(name: name.isEmpty ? email.name ?? "" : name, address: $0, person: contact.id ?? "") }
            }
        }
    }

    /// Every page: Graph gives the next one's whole address.
    static func graphPages<Item: Decodable>(_ first: URL, account: AccountSettings) async throws -> [Item] {
        var items: [Item] = []
        var url = first
        for _ in 0..<maxPages {
            let page = try JSONDecoder().decode(GraphPage<Item>.self, from: try await get(url, account: account))
            items += page.value
            guard let next = page.nextLink.flatMap(URL.init(string:)), next != url,
                  next.host == "graph.microsoft.com" else { break }
            url = next
        }
        return items
    }

    static func graphContacts(_ url: URL, account: AccountSettings) async throws -> [Entry] {
        addresses(of: try await graphPages(url, account: account) as [GraphContact])
    }

    static func graphFolders(_ account: AccountSettings) async throws -> [String] {
        (try await graphPages(graphFoldersURL, account: account) as [GraphFolder]).map(\.id)
    }

    // MARK: Calling

    /// One GET with the account's token (Microsoft: its Graph token for contacts). A refusal of
    /// the token or the permission means the sign-in doesn't cover contacts: signing in again
    /// asks for it.
    static func get(_ url: URL, account: AccountSettings) async throws -> Data {
        guard let provider = account.oauthProvider else { throw OAuthError.signInNeeded(.google) }
        let scope = provider == .microsoft ? OAuthProvider.graphContactsScope : nil
        let token: String
        do {
            token = try await OAuthTokens.shared.accessToken(for: account, scope: scope)
        } catch let error as OAuthError {
            // Microsoft: a sign-in from before this asked for contacts can't get its token.
            if case .tokenRequestFailed = error { throw ProviderContactsError.permissionNeeded(provider) }
            throw error
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return data }
        // Only a 2xx is success; every other answer is thrown.
        AuthLog.log.error("\(url.host ?? "", privacy: .public) answered \(status) for contacts")
        let message = ProviderVacation.errorMessage(data)
        if status == 401 {
            await OAuthTokens.shared.invalidate(account)
            throw ProviderContactsError.permissionNeeded(provider)
        }
        if status == 403, isMissingPermission(message) {
            throw ProviderContactsError.permissionNeeded(provider)
        }
        // Anything else, a 403 included, says why (Google: "People API has not been used in project…").
        throw ProviderContactsError.refused(provider, status: status, message: message)
    }

    /// Google: "Request had insufficient authentication scopes." Graph: "Access is denied…".
    static func isMissingPermission(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("insufficient") || lower.contains("access is denied") || lower.contains("accessdenied")
    }
}

nonisolated enum ProviderContactsError: Error, CustomStringConvertible {
    /// The sign-in doesn't allow reading contacts (it's from before dumbmail asked).
    case permissionNeeded(OAuthProvider)
    case refused(OAuthProvider, status: Int, message: String)

    var description: String {
        switch self {
        case .permissionNeeded(let provider):
            return String(localized: "\(provider.name) needs permission to read contacts: use Sign In Again… in Settings ▸ Accounts.")
        case .refused(let provider, let status, let message):
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(localized: "\(provider.name) said no (\(status)): \(text)") + (text.hasSuffix(".") ? "" : ".")
        }
    }
}

extension Notification.Name {
    /// An account's Google or Microsoft contacts were downloaded. `userInfo["account"]`: its id.
    static let providerContactsDidChange = Notification.Name("providerContactsDidChange")
}

// MARK: - Keeping them up to date

/// One download at a time per account, and none again soon after one failed.
actor ProviderContactsSync {
    static let shared = ProviderContactsSync()

    private var running: [UUID: Task<Int, Error>] = [:]
    private var failedAt: [UUID: Date] = [:]

    /// Downloads an account's contacts now and keeps them. Returns how many there are.
    @discardableResult
    func sync(_ account: AccountSettings) async throws -> Int {
        if let task = running[account.id] { return try await task.value }
        let id = account.id
        let task = Task<Int, Error> {
            let contacts = try await ProviderContacts.download(account)
            // Turned off while it downloaded: keep nothing.
            guard ProviderContacts.isEnabled else { return 0 }
            MailStore.forAccount(id).replaceProviderContacts(contacts, syncedAt: .now)
            return contacts.count
        }
        running[id] = task
        defer { running[id] = nil }
        do {
            let count = try await task.value
            failedAt[id] = nil
            ProviderContacts.setLastError(nil, for: id)
            await MainActor.run {
                NotificationCenter.default.post(name: .providerContactsDidChange, object: nil, userInfo: ["account": id])
            }
            return count
        } catch {
            failedAt[id] = .now
            ProviderContacts.setLastError(friendlyDescription(of: error), for: id)
            await MainActor.run {
                NotificationCenter.default.post(name: .providerContactsDidChange, object: nil, userInfo: ["account": id])
            }
            throw error
        }
    }

    /// Downloads, one account after another, every signed-in account's contacts that are
    /// missing or older than `maxAge` (skipping any that failed within `retryAfter`).
    func syncIfStale(_ accounts: [AccountSettings], now: Date = .now) async {
        guard ProviderContacts.isEnabled else { return }
        for account in accounts where ProviderContacts.canSync(account) {
            if let failed = failedAt[account.id], now.timeIntervalSince(failed) < ProviderContacts.retryAfter { continue }
            let synced = MailStore.forAccount(account.id).providerContactsStatus().syncedAt
            if let synced, now.timeIntervalSince(synced) < ProviderContacts.maxAge { continue }
            _ = try? await sync(account)
        }
    }
}
