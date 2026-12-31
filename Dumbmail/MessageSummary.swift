import Foundation

/// Which message: its account, folder, and IMAP UID. (A UID alone repeats from folder to
/// folder; search results come from several folders, and All Inboxes from several accounts.)
nonisolated struct MessageRef: Hashable, Sendable {
    let account: UUID
    let folder: Folder
    let uid: UInt32
}

/// One line in the message index.
nonisolated struct MessageSummary: Identifiable, Sendable {
    /// Stands in for the account on summaries that haven't been read back from an account's
    /// cache (fresh from the server, on their way into it). The cache sets the real one.
    static let noAccount = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    /// The message's IMAP UID in `folder`.
    let uid: UInt32
    let folder: Folder
    let from: String
    let subject: String
    let date: Date?
    var isSeen: Bool
    var isFlagged: Bool
    /// Whether the server's description of the message (BODYSTRUCTURE) includes attached files.
    var hasAttachments: Bool = false
    /// Whether it carries a calendar invitation (a text/calendar part or an .ics file); the
    /// list shows a little calendar for it instead of the paperclip.
    var hasInvite: Bool = false
    /// The whole message's size in bytes (RFC822.SIZE), if known.
    var size: Int? = nil
    /// The sender's bare address (`from` may be just a name), for search.
    var senderAddress: String = ""
    /// To and Cc, names and addresses, for search.
    var recipients: String = ""
    /// Its Message-ID (no brackets), and the IDs it refers to (References, then In-Reply-To),
    /// for grouping conversations. Empty if unknown.
    var messageID: String = ""
    var parentIDs: [String] = []
    /// The account whose cache it came from.
    var account: UUID = MessageSummary.noAccount
    /// Fresh from the server only (not kept in the cache): the sender's name, and everyone
    /// in To, Cc, and Bcc, for address suggestions.
    var senderName: String = ""
    var recipientList: [EmailAddress] = []
    /// Its labels (MailLabel.swift): Gmail label names on Gmail, IMAP keywords elsewhere.
    var labels: [String] = []
    /// What its headers say about who sent it (MailBundle.swift); empty until looked at.
    var signals: MailSignals = []
    /// The server's own conversation ID ("gm:<X-GM-THRID>" on Gmail), joining messages that
    /// lack reply headers; "" when there's none.
    var serverThread: String = ""

    var id: MessageRef { MessageRef(account: account, folder: folder, uid: uid) }

    /// Who it went to, as the list shows it in Sent: "Ann, bob@x.com". `recipients` is an
    /// address list ("Ann <ann@x.com>, bob@x.com"); mail cached before it was one has just
    /// words and addresses, and shows the addresses.
    var recipientNames: String {
        var shown: [String] = []
        for entry in MessageComposer.splitAddressList(recipients) {
            let (name, address) = MessageComposer.parseAddress(entry)
            if address.contains("@"), !address.contains(where: \.isWhitespace), !name.contains("<"), !name.contains("@") {
                shown.append(name.isEmpty ? address : name)
            } else {
                shown += Correspondent.addresses(inText: entry)
            }
        }
        return shown.joined(separator: ", ")
    }
}

/// Messages in one folder of one account: what a single server command can act on.
nonisolated struct FolderGroup: Sendable {
    let account: UUID
    let folder: Folder
    let uids: [UInt32]
}

/// Groups messages by account and folder, keeping the order they first appear in. Server
/// commands work one folder (of one account) at a time.
nonisolated func groupedByFolder(_ refs: [MessageRef]) -> [FolderGroup] {
    struct Key: Hashable { let account: UUID; let folder: Folder }
    var order: [Key] = []
    var uids: [Key: [UInt32]] = [:]
    for ref in refs {
        let key = Key(account: ref.account, folder: ref.folder)
        if uids[key] == nil { order.append(key) }
        uids[key, default: []].append(ref.uid)
    }
    return order.map { FolderGroup(account: $0.account, folder: $0.folder, uids: uids[$0] ?? []) }
}

/// Groups messages by account, keeping the order accounts first appear in.
nonisolated func groupedByAccount(_ refs: [MessageRef]) -> [(account: UUID, refs: [MessageRef])] {
    var order: [UUID] = []
    var byAccount: [UUID: [MessageRef]] = [:]
    for ref in refs {
        if byAccount[ref.account] == nil { order.append(ref.account) }
        byAccount[ref.account, default: []].append(ref)
    }
    return order.map { ($0, byAccount[$0] ?? []) }
}

/// A mailbox on the server.
nonisolated struct Folder: Identifiable, Hashable, Sendable, Codable {
    /// The mailbox's name exactly as the server spells it, which is what commands need.
    let id: [UInt8]
    /// A readable version of the name, for display only.
    let displayName: String

    static let inbox = Folder(id: Array("INBOX".utf8), displayName: "INBOX")

    /// A folder with a plain ASCII name, such as "Archive".
    static func named(_ name: String) -> Folder {
        Folder(id: Array(name.utf8), displayName: name)
    }

    var isInbox: Bool { displayName.uppercased() == "INBOX" }

    /// INBOX first, then alphabetical.
    static func sortedForDisplay(_ folders: [Folder]) -> [Folder] {
        folders.sorted { lhs, rhs in
            if lhs.isInbox != rhs.isInbox { return lhs.isInbox }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }
}

/// Flags the app can turn on and off.
nonisolated enum MessageFlag: Sendable {
    case seen
    case flagged
}

/// A message's flags as the server reported them during a sync.
nonisolated struct ServerFlags: Sendable {
    var isSeen: Bool
    var isFlagged: Bool
    /// Its labels (Gmail labels, or keywords), as the server has them now.
    var labels: [String] = []
}

/// What the server says about a message's structure: whether it has attachments or a
/// calendar invitation, and its size.
nonisolated struct MessageStructure: Sendable {
    var hasAttachments: Bool
    var hasInvite: Bool = false
    var size: Int?
}

/// Senders whose remote images load automatically. Stored as a JSON list of lowercased
/// addresses under one preferences key, so SwiftUI views can watch it with @AppStorage.
nonisolated enum TrustedSenders {
    static let storageKey = "trustedImageSenders"

    static func decode(_ json: String) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }

    static func encode(_ list: [String]) -> String {
        let sorted = Array(Set(list)).sorted()
        guard let data = try? JSONEncoder().encode(sorted) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Byte counts the way Finder shows them ("2.4 MB").
nonisolated func formattedSize(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}
