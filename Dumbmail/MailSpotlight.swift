import Foundation
import CoreSpotlight
import UniformTypeIdentifiers

/// Spotlight: cached mail can be found from the Spotlight menu (⌘Space), and choosing a result
/// opens the message here. Settings ▸ General ▸ Spotlight turns it off, or leaves message text out.
///
/// Each account's cache keeps track of what Spotlight has been given (`SQL.spotlightPending`),
/// so after any sync, Load Older, or background download the indexer hands over what's new, a
/// batch at a time, and takes out whatever was deleted since, however it went. Trash and junk
/// stay out. Items are filed under their account (the domain), so removing an account takes its
/// mail out in one go.
nonisolated enum MailSpotlight {
    static let enabledKey = "spotlightEnabled"
    static let textKey = "spotlightIncludesText"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var includesText: Bool { UserDefaults.standard.object(forKey: textKey) as? Bool ?? true }

    /// Messages handed over per call to Spotlight.
    static let batchSize = 200
    /// How much of a message's text Spotlight gets (enough to find it by; not the whole thing).
    static let textLimit = 20_000

    // MARK: Telling the indexer

    /// Brings Spotlight up to date with an account's cache, in the background.
    static func update(_ account: UUID) {
        Task.detached(priority: .utility) { await SpotlightIndexer.shared.update(account) }
    }

    static func updateAll() {
        // Items made by an earlier version of this code are replaced, all at once.
        if UserDefaults.standard.integer(forKey: itemVersionKey) != itemVersion {
            UserDefaults.standard.set(itemVersion, forKey: itemVersionKey)
            rebuild()
            return
        }
        for account in Accounts.all { update(account.id) }
    }

    /// Goes up whenever what Spotlight is given changes, so everything is handed over again.
    /// 2: generic items (Spotlight hides other apps' email messages, and lists plain text and
    /// content as Documents; generic items show as Other).
    static let itemVersion = 2
    static let itemVersionKey = "spotlightItemVersion"

    /// The settings changed: clears everything this app put in Spotlight, then (if it's still on)
    /// hands every account's mail over again.
    static func rebuild() {
        Task.detached(priority: .utility) {
            try? await CSSearchableIndex.default().deleteAllSearchableItems()
            for account in Accounts.all {
                MailStore.forAccount(account.id).resetSpotlight()
                await SpotlightIndexer.shared.update(account.id)
            }
        }
    }

    /// An account was removed: its mail leaves Spotlight.
    static func forget(account: UUID) {
        let domain = account.uuidString
        Task.detached(priority: .utility) {
            try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain])
        }
    }

    // MARK: Opening a result

    /// What Spotlight or a widget asked to open, until the main window does (main thread only).
    @MainActor static var pending: WidgetShared.Request?

    // MARK: Identifiers

    /// "account/folder name in hex/UID": everything needed to find the message again.
    static func identifier(for ref: MessageRef) -> String {
        "\(ref.account.uuidString)/\(hex(ref.folder.id))/\(ref.uid)"
    }

    /// The message a Spotlight result stands for, with its folder's name as the cache knows it.
    static func ref(from identifier: String) -> MessageRef? {
        let parts = identifier.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, let account = UUID(uuidString: String(parts[0])),
              let bytes = bytes(fromHex: parts[1]), let uid = UInt32(parts[2]) else { return nil }
        let known = MailStore.forAccount(account).cachedFolders().first { $0.id == bytes }
        let folder = known ?? Folder(id: bytes, displayName: String(decoding: bytes, as: UTF8.self))
        return MessageRef(account: account, folder: folder, uid: uid)
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func bytes(fromHex text: Substring) -> [UInt8]? {
        guard text.count.isMultiple(of: 2) else { return nil }
        var result: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            result.append(byte)
            index = next
        }
        return result
    }

    // MARK: What Spotlight gets

    /// Trash and junk stay out of Spotlight.
    static func leavesOut(_ folder: Folder, account: AccountSettings) -> Bool {
        [account.specialFolder(.trash), account.specialFolder(.junk)].contains { $0?.id == folder.id }
    }

    /// What to record for a message handed over (see `SQL.spotlightPending`): 1 if its text
    /// should follow once downloaded, else 2.
    static func state(for entry: SpotlightEntry, includesText: Bool) -> Int {
        includesText && entry.text == nil ? 1 : 2
    }

    static func item(for entry: SpotlightEntry, account: AccountSettings, includesText: Bool) -> CSSearchableItem {
        // Not .emailMessage: Spotlight only shows Mail's own (see `itemVersion`).
        let attributes = CSSearchableItemAttributeSet(contentType: .item)
        let subject = entry.subject.isEmpty ? "(no subject)" : entry.subject
        attributes.title = subject
        attributes.displayName = subject
        attributes.subject = entry.subject
        if !entry.sender.isEmpty { attributes.authorNames = [entry.sender] }
        if !entry.senderAddress.isEmpty { attributes.authorEmailAddresses = [entry.senderAddress] }
        let recipients = addresses(in: entry.recipients)
        if !recipients.isEmpty { attributes.recipientEmailAddresses = recipients }
        attributes.contentCreationDate = entry.date
        attributes.contentModificationDate = entry.date
        attributes.containerDisplayName = "\(account.title(for: entry.ref.folder)) — \(account.label)"
        if includesText, let text = entry.text, !text.isEmpty {
            attributes.textContent = String(text.prefix(textLimit))
            let preview = text.prefix(300).split(whereSeparator: \.isNewline).joined(separator: " ")
            attributes.contentDescription = entry.sender.isEmpty ? preview : "\(entry.sender) — \(preview)"
        } else {
            attributes.contentDescription = entry.sender
        }
        let item = CSSearchableItem(uniqueIdentifier: identifier(for: entry.ref),
                                    domainIdentifier: entry.ref.account.uuidString,
                                    attributeSet: attributes)
        item.expirationDate = .distantFuture   // the default is a month
        return item
    }

    /// The email addresses in To / Cc text ("Ann <ann@example.com>, bob@example.com").
    static func addresses(in text: String) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for word in text.split(whereSeparator: { " ,;<>\"'()\t\n".contains($0) }) where word.contains("@") {
            let address = word.lowercased()
            if seen.insert(address).inserted { result.append(address) }
        }
        return result
    }
}

/// A cached message as Spotlight gets it.
nonisolated struct SpotlightEntry: Sendable {
    let ref: MessageRef
    let sender: String
    let senderAddress: String
    let subject: String
    let date: Date?
    let recipients: String
    /// The downloaded message's text (nil until it's downloaded).
    let text: String?
}

/// Hands each account's new mail to Spotlight and takes deleted mail out, one account at a
/// time. Asked again while it's at work on an account, it goes round once more afterward.
actor SpotlightIndexer {
    static let shared = SpotlightIndexer()

    private var running: Set<UUID> = []
    private var again: Set<UUID> = []

    func update(_ account: UUID) async {
        if running.contains(account) {
            again.insert(account)
            return
        }
        running.insert(account)
        repeat {
            again.remove(account)
            await run(account)
        } while again.contains(account)
        running.remove(account)
    }

    private func run(_ id: UUID) async {
        guard let account = Accounts.account(id) else { return }
        let store = MailStore.forAccount(id)
        let index = CSSearchableIndex.default()

        // Deleted mail first, whether or not Spotlight is on (turning it off already cleared it).
        while true {
            let gone = store.spotlightGone(limit: 500)
            guard let last = gone.last else { break }
            let identifiers = gone.map { MailSpotlight.identifier(for: MessageRef(account: id, folder: Folder(id: $0.folder, displayName: ""), uid: $0.uid)) }
            do {
                try await index.deleteSearchableItems(withIdentifiers: identifiers)
            } catch {
                print("Spotlight: couldn't remove \(identifiers.count) deleted messages: \(error)")
                return
            }
            store.forgetSpotlightGone(through: last.position)
        }

        guard MailSpotlight.isEnabled else { return }
        let includesText = MailSpotlight.includesText
        var handedOver = 0
        let started = ContinuousClock.now
        while !Task.isCancelled {
            let pending = store.spotlightPending(limit: MailSpotlight.batchSize)
            if pending.isEmpty { break }
            var items: [CSSearchableItem] = []
            var states: [(ref: MessageRef, state: Int)] = []
            for entry in pending {
                if MailSpotlight.leavesOut(entry.ref.folder, account: account) {
                    states.append((entry.ref, 0))
                } else {
                    items.append(MailSpotlight.item(for: entry, account: account, includesText: includesText))
                    states.append((entry.ref, MailSpotlight.state(for: entry, includesText: includesText)))
                }
            }
            if !items.isEmpty {
                do {
                    try await index.indexSearchableItems(items)
                } catch {
                    print("Spotlight: couldn't add \(items.count) messages: \(error)")
                    return
                }
            }
            store.setSpotlight(states)
            handedOver += items.count
        }
        // Only the big passes (the first, or after a settings change): background downloading
        // hands over a few at a time, all day.
        if handedOver >= 100 {
            print("Spotlight: handed over \(handedOver) messages from \(account.label) in \(ContinuousClock.now - started)")
        }
        #if DEBUG
        if !checked.contains(id) {
            checked.insert(id)
            let found = await MailSpotlight.countInSpotlight(account: id)
            print("Spotlight check: \(found.map(String.init) ?? "couldn't ask") of this app's items for \(account.label) can be found")
        }
        #endif
    }

    #if DEBUG
    /// Accounts already checked this launch.
    private var checked: Set<UUID> = []
    #endif
}

#if DEBUG
extension MailSpotlight {
    /// How many items Spotlight finds for an account (debug builds: is anything getting there?).
    static func countInSpotlight(account: UUID) async -> Int? {
        let context = CSSearchQueryContext()
        context.fetchAttributes = ["title"]
        let query = CSSearchQuery(queryString: "domainIdentifier == \"\(account.uuidString)\"", queryContext: context)
        do {
            var count = 0
            for try await _ in query.results { count += 1 }
            return count
        } catch {
            print("Spotlight check failed: \(error)")
            return nil
        }
    }
}
#endif

extension Notification.Name {
    /// A Spotlight result or a widget's link was chosen; `MailSpotlight.pending` says what.
    static let openSpotlightResult = Notification.Name("openSpotlightResult")
}

extension ContentView {
    /// Shows what Spotlight or a widget asked for, if anything is waiting.
    func openSpotlightResult() {
        guard let request = MailSpotlight.pending else { return }
        MailSpotlight.pending = nil
        switch request {
        case .message(let identifier):
            guard let ref = MailSpotlight.ref(from: identifier) else {
                postNotice(String(localized: "Couldn't find that message here any more."), account: nil)
                return
            }
            Task { await showMessage(ref) }
        case .savedSearch(let id):
            openSavedSearch(id: id)
        case .inbox(let account):
            guard accounts.contains(where: { $0.id == account }) else { return }
            if isAllInboxes || account != accountID { switchAccount(to: account) }
            else { Task { await go(to: .inbox) } }
        case .app:
            break
        }
    }
}
