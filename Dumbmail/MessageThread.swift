import SwiftUI

/// A conversation: messages linked by their Message-ID, In-Reply-To, and References headers,
/// including your replies from Sent. Shown as one row (collapsed) or as its messages,
/// indented as replies (expanded). A bundle (MailBundle.swift) is shown the same way.
nonisolated struct MessageThread: Sendable {
    /// Stays the same as the conversation grows (its first message's Message-ID), so an
    /// expanded thread stays expanded across refreshes. A bundle's is "bundle:<its key>".
    let key: String
    /// Every message, in reading order: each reply under what it answers, oldest first.
    /// (A bundle's: newest first.)
    let members: [ThreadMember]
    /// The newest message in the folder being shown: the thread's row when collapsed.
    let newest: MessageSummary
    /// Set when this stands for a bundle rather than a conversation.
    var bundle: BundleInfo? = nil
    /// Where the list places it when that isn't by `newest`: an expanded one keeps the place it
    /// had (ContentView.holdPlaces).
    var place: MessageSummary? = nil

    var placedBy: MessageSummary { place ?? newest }

    var count: Int { members.count }
    var hasUnread: Bool { members.contains { !$0.isElsewhere && !$0.message.isSeen } }
    var hasFlagged: Bool { members.contains { !$0.isElsewhere && $0.message.isFlagged } }
    var hasAttachments: Bool { members.contains { $0.message.hasAttachments } }
    var hasInvite: Bool { members.contains { $0.message.hasInvite } }

    /// The messages that are in the folder being shown (what thread triage acts on).
    var inFolder: [MessageSummary] { members.filter { !$0.isElsewhere }.map(\.message) }

    /// What to open when the thread is opened: its first unread message, else its newest.
    var toOpen: MessageSummary {
        members.first { !$0.isElsewhere && !$0.message.isSeen }?.message ?? newest
    }
}

nonisolated struct ThreadMember: Sendable {
    let message: MessageSummary
    /// How many replies deep (0 for the first message), for indenting.
    let depth: Int
    /// From another folder (your replies in Sent), shown for context.
    let isElsewhere: Bool
    /// Tree lines drawn before the subject, as in mutt ("│ ├─"), so a conversation's rows read
    /// as one piece. Empty for the first message.
    var tree: String = ""
}

/// What a row in the message list shows about its thread.
nonisolated struct ThreadRow: Sendable, Equatable {
    let key: String
    /// Messages in the conversation.
    let count: Int
    let depth: Int
    /// The row stands for the whole (collapsed) thread.
    let isCollapsed: Bool
    /// The first row of an expanded thread (where ▾ shows).
    let isFirstOfExpanded: Bool
    /// A reply of yours from Sent, shown for context.
    let isElsewhere: Bool
    /// For a collapsed row: whether any message in the folder is unread / flagged / has files /
    /// carries a calendar invitation.
    let hasUnread: Bool
    let hasFlagged: Bool
    let hasAttachments: Bool
    var hasInvite: Bool = false
    /// Tree lines for an expanded conversation's row ("├─", "│ └─"). After the `let`s, so the
    /// memberwise initializer takes it near the end.
    var tree: String = ""
    /// The bundle the row is (collapsed) or is in (expanded).
    var bundle: BundleInfo? = nil
    /// A bundle of one message: shown as that message, with the bundle's tag, and nothing
    /// to open out or fold up.
    var isLone = false
}

nonisolated enum Threading {
    /// Builds the folder's conversations, newest first (by the newest message in the folder).
    /// `others` (your Sent mail) only joins conversations that already have a message here.
    ///
    /// Messages join by the IDs they mention (References, In-Reply-To); by the server's own
    /// conversation ID where there is one (Gmail's X-GM-THRID); and, for a reply with no reply
    /// headers at all, by subject: "Re: Budget" goes under the latest earlier message about
    /// "Budget" within 45 days (`impliedParents`).
    static func threads(folder: [MessageSummary], others: [MessageSummary]) -> [MessageThread] {
        // A message in both places (Gmail shows some in several) counts once, from the folder.
        let folderIDs = Set(folder.map(\.messageID).filter { !$0.isEmpty })
        let extra = others.filter { $0.messageID.isEmpty || !folderIDs.contains($0.messageID) }
        let all = folder.map { ($0, false) } + extra.map { ($0, true) }

        // Group: a message joins every ID it mentions (union-find over Message-IDs).
        var parent: [String: String] = [:]
        func find(_ id: String) -> String {
            var root = id
            while let next = parent[root], next != root { root = next }
            var walk = id   // path compression
            while let next = parent[walk], next != root { parent[walk] = root; walk = next }
            return root
        }
        func union(_ a: String, _ b: String) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
        }
        func ownID(_ message: MessageSummary) -> String {
            message.messageID.isEmpty ? "local:\(message.folder.displayName):\(message.uid)" : message.messageID
        }
        let implied = impliedParents(all.map { $0.0 }, id: ownID)
        /// What a message answers: its reply headers, or else what its subject implies.
        func parents(of message: MessageSummary) -> [String] {
            if !message.parentIDs.isEmpty { return message.parentIDs }
            return implied[ownID(message)].map { [$0] } ?? []
        }
        for (message, _) in all {
            let id = ownID(message)
            if parent[id] == nil { parent[id] = id }
            for mentioned in parents(of: message) where !mentioned.isEmpty {
                if parent[mentioned] == nil { parent[mentioned] = mentioned }
                union(id, mentioned)
            }
            // The server's own conversation: a shared node every message in it joins.
            if !message.serverThread.isEmpty {
                let node = "server-thread:" + message.serverThread
                if parent[node] == nil { parent[node] = node }
                union(id, node)
            }
        }
        var groups: [String: [(MessageSummary, Bool)]] = [:]
        for entry in all {
            groups[find(ownID(entry.0)), default: []].append(entry)
        }

        var threads: [MessageThread] = []
        threads.reserveCapacity(groups.count)
        for (_, group) in groups {
            // Most conversations are one message: no tree to build (the same result, quicker).
            if group.count == 1 {
                let (message, isElsewhere) = group[0]
                guard !isElsewhere else { continue }   // only Sent: not shown
                threads.append(MessageThread(key: ownID(message),
                                             members: [ThreadMember(message: message, depth: 0, isElsewhere: false)],
                                             newest: message))
                continue
            }
            let here = group.filter { !$0.1 }.map { $0.0 }
            guard let newest = here.max(by: { order($0, $1) }) else { continue }   // only Sent: not shown

            // Each message's parent is the nearest message it mentions that's in the thread.
            let byID = Dictionary(group.map { (ownID($0.0), $0) }, uniquingKeysWith: { first, _ in first })
            var children: [String: [(MessageSummary, Bool)]] = [:]
            var roots: [(MessageSummary, Bool)] = []
            for entry in group {
                let id = ownID(entry.0)
                if let parentID = parents(of: entry.0).reversed().first(where: { $0 != id && byID[$0] != nil }) {
                    children[parentID, default: []].append(entry)
                } else {
                    roots.append(entry)
                }
            }
            // Oldest first throughout, depth-first, so replies sit under what they answer.
            var members: [ThreadMember] = []
            var visited: Set<String> = []
            // `lead` is the tree lines above this level: "│ " where an ancestor has more replies
            // still to come, "  " where it doesn't. Past six levels the lines stop growing.
            func visit(_ entry: (MessageSummary, Bool), depth: Int, lead: String, isLast: Bool) {
                let id = ownID(entry.0)
                guard visited.insert(id).inserted else { return }   // (a loop in bad headers)
                let tree = depth == 0 ? "" : lead + (isLast ? "\u{2514}\u{2500}" : "\u{251C}\u{2500}")
                members.append(ThreadMember(message: entry.0, depth: depth, isElsewhere: entry.1, tree: tree))
                let replies = (children[id] ?? []).sorted(by: { order($0.0, $1.0) })
                let childLead = depth == 0 || depth >= 6 ? lead : lead + (isLast ? "  " : "\u{2502} ")
                for (index, reply) in replies.enumerated() {
                    visit(reply, depth: depth + 1, lead: childLead, isLast: index == replies.count - 1)
                }
            }
            for root in roots.sorted(by: { order($0.0, $1.0) }) { visit(root, depth: 0, lead: "", isLast: true) }
            // Anything a header loop left out goes at the end, unindented.
            for entry in group where !visited.contains(ownID(entry.0)) { visit(entry, depth: 0, lead: "", isLast: true) }

            threads.append(MessageThread(key: ownID(members[0].message), members: members, newest: newest))
        }
        // Newest first, as the plain list is (by date: a message put back gets a new UID).
        return threads.sorted { newerFirst($0.newest, $1.newest) }
    }

    // MARK: - Subjects

    /// Words that mark a reply ("Re:", and its forms in other languages) and a forward.
    static let replyPrefixes: Set<String> = ["re", "aw", "sv", "antw", "vs", "ref", "odp", "r", "ynt", "atb", "rif", "res", "odg"]
    static let forwardPrefixes: Set<String> = ["fwd", "fw", "wg", "tr", "rv", "enc", "vb", "doorst", "i"]

    /// A subject without its "Re:" / "Fwd:" prefixes (also "Re[2]:", "RE :", "AW:") and leading
    /// "[list]" tags, lowercased with spaces collapsed; and whether it's a reply (its first
    /// prefix is a reply's, so "Fwd: Re: x" is a forward).
    static func baseSubject(_ subject: String) -> (base: String, isReply: Bool) {
        if let quick = asciiBaseSubject(subject) { return quick }
        return unicodeBaseSubject(subject)
    }

    /// `baseSubject` for plain-ASCII subjects (nearly all of them), on bytes rather than
    /// Characters: the same result, many times quicker. Nil for anything else.
    static func asciiBaseSubject(_ subject: String) -> (base: String, isReply: Bool)? {
        var bytes = Array(subject.utf8)
        for index in bytes.indices {
            let byte = bytes[index]
            guard byte < 0x80, byte != 0x1C, byte != 0x1D, byte != 0x1E, byte != 0x1F, byte != 0x85 else { return nil }
            if byte >= 0x41 && byte <= 0x5A { bytes[index] = byte + 0x20 }
        }
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (byte >= 0x09 && byte <= 0x0D) }
        func isLetter(_ byte: UInt8) -> Bool { byte >= 0x61 && byte <= 0x7A }
        func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
        var start = 0
        let end = bytes.count
        var first: String?
        func trim() { while start < end, isSpace(bytes[start]) { start += 1 } }
        trim()
        while true {
            if start < end, bytes[start] == 0x5B, let close = bytes[start..<end].firstIndex(of: 0x5D) {
                start = close + 1
                trim()
                continue
            }
            var index = start
            while index < end, isLetter(bytes[index]), index - start <= 6 { index += 1 }
            guard index > start else { break }
            let word = String(decoding: bytes[start..<index], as: UTF8.self)
            guard replyPrefixes.contains(word) || forwardPrefixes.contains(word) else { break }
            while index < end, bytes[index] == 0x20 { index += 1 }
            if index < end, bytes[index] == 0x5B || bytes[index] == 0x28 {
                let closing: UInt8 = bytes[index] == 0x5B ? 0x5D : 0x29
                var probe = index + 1
                while probe < end, isDigit(bytes[probe]) { probe += 1 }
                guard probe < end, bytes[probe] == closing else { break }
                index = probe + 1
                while index < end, bytes[index] == 0x20 { index += 1 }
            }
            guard index < end, bytes[index] == 0x3A else { break }
            if first == nil { first = word }
            start = index + 1
            trim()
        }
        // The rest, with runs of whitespace as one space and none at either end.
        var out: [UInt8] = []
        out.reserveCapacity(end - start)
        var pendingSpace = false
        for byte in bytes[start..<end] {
            if isSpace(byte) {
                pendingSpace = !out.isEmpty
            } else {
                if pendingSpace { out.append(0x20); pendingSpace = false }
                out.append(byte)
            }
        }
        return (String(decoding: out, as: UTF8.self), first.map { replyPrefixes.contains($0) } ?? false)
    }

    /// `baseSubject` for any subject, Character by Character.
    static func unicodeBaseSubject(_ subject: String) -> (base: String, isReply: Bool) {
        var text = Substring(subject.lowercased())
        var first: String?
        func trim() { while let c = text.first, c.isWhitespace { text = text.dropFirst() } }
        trim()
        while true {
            if text.first == "[", let close = text.firstIndex(of: "]") {
                text = text[text.index(after: close)...]
                trim()
                continue
            }
            // A prefix: up to six letters, then perhaps " [2]" or "(2)", then ":" (or a full-width colon).
            var index = text.startIndex
            var word = ""
            while index < text.endIndex, text[index].isLetter, word.count <= 6 {
                word.append(text[index])
                index = text.index(after: index)
            }
            guard !word.isEmpty, replyPrefixes.contains(word) || forwardPrefixes.contains(word) else { break }
            while index < text.endIndex, text[index] == " " { index = text.index(after: index) }
            if index < text.endIndex, text[index] == "[" || text[index] == "(" {
                let closing: Character = text[index] == "[" ? "]" : ")"
                var probe = text.index(after: index)
                while probe < text.endIndex, text[probe].isNumber { probe = text.index(after: probe) }
                guard probe < text.endIndex, text[probe] == closing else { break }
                index = text.index(after: probe)
                while index < text.endIndex, text[index] == " " { index = text.index(after: index) }
            }
            guard index < text.endIndex, text[index] == ":" || text[index] == "\u{FF1A}" else { break }
            if first == nil { first = word }
            text = text[text.index(after: index)...]
            trim()
        }
        let base = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return (base, first.map { replyPrefixes.contains($0) } ?? false)
    }

    /// Subjects too plain to join on.
    static func isTooPlain(_ base: String) -> Bool {
        base.count < 6 || base == "(no subject)" || base == "no subject"
    }

    /// For replies with no reply headers: the latest earlier message (within 45 days) with the
    /// same subject, by own ID.
    static func impliedParents(_ messages: [MessageSummary], id: (MessageSummary) -> String) -> [String: String] {
        var bySubject: [String: [MessageSummary]] = [:]
        var bases: [String: (base: String, isReply: Bool)] = [:]
        for message in messages {
            let subject = baseSubject(message.subject)
            bases[id(message)] = subject
            guard !isTooPlain(subject.base) else { continue }
            bySubject[subject.base, default: []].append(message)
        }
        var implied: [String: String] = [:]
        for message in messages where message.parentIDs.isEmpty {
            let own = id(message)
            guard let subject = bases[own], subject.isReply, !isTooPlain(subject.base) else { continue }
            let earlier = (bySubject[subject.base] ?? []).filter { other in
                guard id(other) != own, order(other, message) else { return false }
                if let mine = message.date, let theirs = other.date, mine.timeIntervalSince(theirs) > 45 * 86_400 { return false }
                return true
            }
            if let latest = earlier.max(by: { order($0, $1) }) { implied[own] = id(latest) }
        }
        return implied
    }

    // MARK: - Kept between layouts

    /// What the conversations are made of: which messages, and what joins them. It changes
    /// when mail arrives, goes, or moves, not when a message is read, flagged, or labeled, so
    /// the conversations needn't be worked out again then (ThreadCache).
    static func shape(folder: [MessageSummary], others: [MessageSummary], extra: Int) -> Int {
        var hasher = Hasher()
        hasher.combine(extra)
        for list in [folder, others] {
            hasher.combine(list.count)
            for message in list {
                hasher.combine(message.id)
                hasher.combine(message.messageID)
                hasher.combine(message.parentIDs)
                hasher.combine(message.subject)
                hasher.combine(message.serverThread)
                hasher.combine(message.date)
            }
        }
        return hasher.finalize()
    }

    /// Whether anything shown about a message has changed (not what joins it to others).
    static func differs(_ a: MessageSummary, _ b: MessageSummary) -> Bool {
        a.isSeen != b.isSeen || a.isFlagged != b.isFlagged || a.labels != b.labels || a.signals != b.signals
            || a.hasAttachments != b.hasAttachments || a.hasInvite != b.hasInvite || a.size != b.size || a.from != b.from
            || a.senderAddress != b.senderAddress || a.recipients != b.recipients
    }

    /// The same conversations with each message as it is now (read, flagged, labels).
    static func refreshed(_ threads: [MessageThread], from latest: [MessageRef: MessageSummary]) -> [MessageThread] {
        threads.map { thread in
            MessageThread(key: thread.key,
                          members: thread.members.map { member in
                              ThreadMember(message: latest[member.message.id] ?? member.message, depth: member.depth,
                                           isElsewhere: member.isElsewhere, tree: member.tree)
                          },
                          newest: latest[thread.newest.id] ?? thread.newest,
                          bundle: thread.bundle, place: thread.place)
        }
    }

    /// Each message on its own (conversations off, but bundles on).
    static func singles(_ messages: [MessageSummary]) -> [MessageThread] {
        messages.map { message in
            MessageThread(key: "local:\(message.account.uuidString):\(message.folder.displayName):\(message.uid)",
                          members: [ThreadMember(message: message, depth: 0, isElsewhere: false)],
                          newest: message)
        }
    }

    /// Newer first, by date, then UID: the list's standard order. (Not UID alone: a message
    /// moved back into a folder gets a new UID; and UIDs don't compare across accounts.)
    static func newerFirst(_ a: MessageSummary, _ b: MessageSummary) -> Bool {
        switch (a.date, b.date) {
        case let (x?, y?) where x != y: return x > y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.uid > b.uid
        }
    }

    /// Older first: by date, then UID.
    static func order(_ a: MessageSummary, _ b: MessageSummary) -> Bool {
        switch (a.date, b.date) {
        case let (x?, y?) where x != y: return x < y
        default: return a.uid < b.uid
        }
    }

    /// The list's rows: one per collapsed thread (its newest message in the folder), or every
    /// message of an expanded one. Single messages are plain rows; a bundle of one is that
    /// message with the bundle's tag.
    static func rows(_ threads: [MessageThread], expanded: Set<String>) -> [(MessageSummary, ThreadRow?)] {
        var rows: [(MessageSummary, ThreadRow?)] = []
        for thread in threads {
            if thread.count == 1 && thread.bundle == nil {
                rows.append((thread.newest, nil))
            } else if thread.count == 1 {
                rows.append((thread.newest, ThreadRow(
                    key: thread.key, count: 1, depth: 0,
                    isCollapsed: false, isFirstOfExpanded: false, isElsewhere: false,
                    hasUnread: thread.hasUnread, hasFlagged: thread.hasFlagged,
                    hasAttachments: thread.hasAttachments, hasInvite: thread.hasInvite, bundle: thread.bundle, isLone: true)))
            } else if expanded.contains(thread.key) {
                for (index, member) in thread.members.enumerated() {
                    rows.append((member.message, ThreadRow(
                        key: thread.key, count: thread.count, depth: member.depth,
                        isCollapsed: false, isFirstOfExpanded: index == 0, isElsewhere: member.isElsewhere,
                        hasUnread: !member.message.isSeen, hasFlagged: member.message.isFlagged,
                        hasAttachments: member.message.hasAttachments, hasInvite: member.message.hasInvite, tree: member.tree, bundle: thread.bundle)))
                }
            } else {
                rows.append((thread.newest, ThreadRow(
                    key: thread.key, count: thread.count, depth: 0,
                    isCollapsed: true, isFirstOfExpanded: false, isElsewhere: false,
                    hasUnread: thread.hasUnread, hasFlagged: thread.hasFlagged,
                    hasAttachments: thread.hasAttachments, hasInvite: thread.hasInvite, bundle: thread.bundle)))
            }
        }
        return rows
    }

    /// The Message-IDs in a header's text ("<a@b> <c@d>"), in order, without the brackets.
    static func ids(in text: String) -> [String] {
        var ids: [String] = []
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">") {
            let id = rest[rest.index(after: open)..<close].filter { !$0.isWhitespace }
            if !id.isEmpty { ids.append(String(id)) }
            rest = rest[rest.index(after: close)...]
        }
        return ids
    }

    /// A message's own ID, as kept (no brackets or spaces).
    static func normalizedID(_ text: String) -> String {
        ids(in: text).first ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The IDs a message refers to, oldest first, ending with the one it directly answers:
    /// References, then In-Reply-To if References didn't already end with it.
    static func parentIDs(references: String, inReplyTo: String) -> [String] {
        var result = ids(in: references)
        for id in ids(in: inReplyTo) where !result.contains(id) { result.append(id) }
        return result
    }
}

/// The last conversations worked out, and what they were made of (`Threading.shape`), so
/// reading, flagging, or labeling a message, opening a conversation out, or sorting doesn't work
/// them all out again. A class, so keeping it doesn't redraw the window.
final class ThreadCache {
    private var shape: Int?
    private var kept: [MessageThread] = []
    /// The lists they were made from, to see which messages have changed since.
    private var lastFolder: [MessageSummary] = []
    private var lastOthers: [MessageSummary] = []
    /// Which conversation each message is in (made the first time one changes).
    private var where_: [MessageRef: Int]?

    func threads(folder: [MessageSummary], others: [MessageSummary], extra: Int, build: () -> [MessageThread]) -> [MessageThread] {
        let now = Threading.shape(folder: folder, others: others, extra: extra)
        guard now == shape else {
            kept = build()
            shape = now
            lastFolder = folder
            lastOthers = others
            where_ = nil
            return kept
        }
        // The same messages in the same order: only those read, flagged, labeled… since need
        // their conversations brought up to date.
        var changed: [MessageSummary] = []
        for (new, old) in zip(folder, lastFolder) where Threading.differs(new, old) { changed.append(new) }
        for (new, old) in zip(others, lastOthers) where Threading.differs(new, old) { changed.append(new) }
        lastFolder = folder
        lastOthers = others
        guard !changed.isEmpty else { return kept }
        if where_ == nil {
            var index: [MessageRef: Int] = [:]
            for (position, thread) in kept.enumerated() {
                for member in thread.members { index[member.message.id] = position }
            }
            where_ = index
        }
        var byThread: [Int: [MessageRef: MessageSummary]] = [:]
        for message in changed {
            guard let position = where_?[message.id] else { continue }
            byThread[position, default: [:]][message.id] = message
        }
        for (position, latest) in byThread {
            kept[position] = Threading.refreshed([kept[position]], from: latest)[0]
        }
        return kept
    }
}

// MARK: - In the main window

extension ContentView {
    /// Conversations are shown everywhere except search results and Drafts (and can be turned
    /// off: Mailbox ▸ Show Conversations).
    var isThreaded: Bool {
        guard showConversations, !isSearching else { return false }
        if isAllInboxes { return true }
        guard let account = currentAccount else { return false }
        return account.draftsFolder.id != currentFolder.id
    }

    /// Where your replies come from: the account's Sent folder, unless that's the one shown.
    var sentContextFolder: Folder? {
        guard isThreaded, let account = currentAccount else { return nil }
        guard account.sentFolder.id != currentFolder.id else { return nil }
        return sentFolderIfKnown(of: account)
    }

    /// An account's Sent folder once the server has said which it is (test server: always).
    func sentFolderIfKnown(of account: AccountSettings) -> Folder? {
        guard account.isTestServer || account.specialFolder(.sent) != nil else { return nil }
        return account.sentFolder
    }

    /// Lays the list out again from the folder's messages (and your Sent replies): one row per
    /// collapsed conversation or bundle, every message of an expanded one, in the column sort
    /// chosen (ListColumns.swift; an expanded conversation's rows stay together).
    func rebuildRows() {
        guard groupsRows else {
            // All Inboxes mixes accounts, whose UIDs don't compare: newest date first.
            let plain = isAllInboxes ? folderMessages.sorted(by: Threading.newerFirst) : folderMessages
            messages = sortedRows(plain, group: { _ in nil }, message: { $0 })
            threadRows = [:]
            threadsByKey = [:]
            return
        }
        var threads = threadCache.threads(folder: folderMessages, others: sentMessages,
                                          extra: (isThreaded ? 1 : 0) + (isAllInboxes ? 2 : 0) + accounts.count * 4) {
            buildThreads()
        }
        // One bundle of each kind, across accounts in All Inboxes (MailBundle.swift).
        if isBundling { threads = bundled(threads) }
        threads = holdPlaces(threads)
        threadsByKey = Dictionary(threads.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        expandedThreads.formIntersection(threadsByKey.keys)
        let rows = sortedRows(Threading.rows(threads, expanded: expandedThreads),
                              group: { $0.1.flatMap { $0.isCollapsed ? nil : $0.key } },
                              message: { $0.0 },
                              place: { threadsByKey[$0]?.place })
        messages = rows.map { $0.0 }
        var info: [MessageRef: ThreadRow] = [:]
        for (message, row) in rows {
            if let row { info[message.id] = row }
        }
        threadRows = info
    }

    /// The folder's conversations (or, with conversations off, each message on its own),
    /// before bundling.
    func buildThreads() -> [MessageThread] {
        var threads: [MessageThread]
        if !isThreaded {
            // Bundles without conversations: every message on its own, then bundled.
            threads = Threading.singles(isAllInboxes ? folderMessages.sorted(by: Threading.newerFirst) : folderMessages)
        } else if isAllInboxes {
            // Each account's conversations on their own (the same message can be in two
            // accounts, and each copy is acted on separately), then merged, newest first.
            threads = accounts.flatMap { account in
                Threading.threads(folder: folderMessages.filter { $0.account == account.id },
                                  others: sentMessages.filter { $0.account == account.id })
                    .map { MessageThread(key: "\(account.id.uuidString):\($0.key)", members: $0.members, newest: $0.newest) }
            }
            .sorted { Threading.newerFirst($0.newest, $1.newest) }
        } else {
            threads = Threading.threads(folder: folderMessages, others: sentMessages)
        }
        return threads
    }

    /// An expanded conversation or bundle stays where it is while you read it. Deleting or
    /// moving its newest message would otherwise drop it to its next newest's place, taking the
    /// rows around the cursor with it. New mail in it still brings it up; folding it up lets
    /// it go, and so does getting down to one message (there's nothing left to fold).
    /// Right after a delete, archive or move, everything holds until you pause (`settleList`).
    func holdPlaces(_ threads: [MessageThread]) -> [MessageThread] {
        // The order the list comes in.
        let newer = Threading.newerFirst
        var held: [String: MessageSummary] = [:]
        var moved = false
        var placed = threads
        let settling = settleTask != nil
        for index in placed.indices where settling || (placed[index].count > 1 && expandedThreads.contains(placed[index].key)) {
            let key = placed[index].key
            if let old = heldPlaces[key], newer(old, placed[index].newest) {
                placed[index].place = old
                held[key] = old
                moved = true
            } else {
                held[key] = placed[index].newest
            }
        }
        heldPlaces = held
        guard moved else { return threads }
        return placed.enumerated().sorted { a, b in
            if newer(a.element.placedBy, b.element.placedBy) { return true }
            if newer(b.element.placedBy, a.element.placedBy) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// How long the list waits after the last delete, archive or move before rows move.
    static let settleDelay = Duration.seconds(2)

    /// Holds every row's place, and lets go once there's been no removal for `settleDelay`;
    /// then the list sorts itself, the cursor staying on its message.
    func settleList() {
        settleTask?.cancel()
        settleTask = Task {
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            settleTask = nil
            if groupsRows && !isSearching { rebuildRows() }
        }
    }

    /// The list's copies of many messages at once, as `summary` finds them one at a time, but
    /// in one pass however many there are (Select All in a big folder, then u, t, v…).
    func summaries(_ ids: [MessageSummary.ID]) -> [MessageSummary.ID: MessageSummary] {
        let wanted = Set(ids)
        var found: [MessageSummary.ID: MessageSummary] = [:]
        found.reserveCapacity(wanted.count)
        for list in [messages, folderMessages, sentMessages] where found.count < wanted.count {
            for message in list where wanted.contains(message.id) && found[message.id] == nil {
                found[message.id] = message
            }
        }
        return found
    }

    /// The same, with the cache for any the list doesn't have (as `knownMessage`).
    func knownMessages(_ ids: [MessageSummary.ID]) -> [MessageSummary.ID: MessageSummary] {
        var found = summaries(ids)
        for id in ids where found[id] == nil {
            if let cached = MailStore.forAccount(id.account).message(uid: id.uid, in: id.folder) { found[id] = cached }
        }
        return found
    }

    /// A message as the list knows it, or else as the cache does (one in a
    /// collapsed conversation, say).
    func knownMessage(_ id: MessageSummary.ID) -> MessageSummary? {
        summary(id) ?? MailStore.forAccount(id.account).message(uid: id.uid, in: id.folder)
    }

    /// Any message the window knows about: a row, or one inside a collapsed conversation.
    func summary(_ id: MessageSummary.ID?) -> MessageSummary? {
        guard let id else { return nil }
        return messages.first { $0.id == id }
            ?? folderMessages.first { $0.id == id }
            ?? sentMessages.first { $0.id == id }
    }

    /// A collapsed conversation's row stands for all of its messages in this folder (your
    /// Sent replies aren't touched); other rows stand for themselves. Order kept, no repeats.
    func expandingThreads(_ ids: [MessageSummary.ID]) -> [MessageSummary.ID] {
        var result: [MessageSummary.ID] = []
        var seen: Set<MessageSummary.ID> = []
        for id in ids {
            if let row = threadRows[id], row.isCollapsed, let thread = threadsByKey[row.key] {
                for message in thread.inFolder where seen.insert(message.id).inserted {
                    result.append(message.id)
                }
            } else if seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    /// Double-click, Return, n, p: a collapsed conversation expands and opens at its first unread
    /// message (or its newest); anything else just opens.
    func openRow(_ id: MessageSummary.ID?) {
        guard let id else { return }
        if let row = threadRows[id], row.isCollapsed, let thread = threadsByKey[row.key] {
            expandedThreads.insert(row.key)
            rebuildRows()
            let target = thread.toOpen.id
            selection = []
            anchorID = target
            Task { await open(target) }
        } else {
            Task { await open(id) }
        }
    }

    /// →: expands the conversation under the cursor.
    func expandThread() {
        guard let id = selectedID, let row = threadRows[id], row.isCollapsed else { return }
        expandedThreads.insert(row.key)
        rebuildRows()
    }

    /// ←: collapses the conversation the cursor is in, leaving the cursor on its row.
    func collapseThread() {
        guard let id = selectedID, let row = threadRows[id], !row.isCollapsed, !row.isLone else { return }
        expandedThreads.remove(row.key)
        rebuildRows()
        if let thread = threadsByKey[row.key] {
            selectedID = thread.newest.id
            anchorID = selectedID
        }
        selection = []
    }

    /// The ▸ / ▾ in a row.
    func toggleThread(_ key: String) {
        if expandedThreads.contains(key) {
            expandedThreads.remove(key)
            rebuildRows()
            if let thread = threadsByKey[key], let selectedID, !messages.contains(where: { $0.id == selectedID }) {
                self.selectedID = thread.newest.id
                anchorID = thread.newest.id
            }
        } else {
            expandedThreads.insert(key)
            rebuildRows()
        }
    }

    /// \ and Mailbox ▸ Collapse All Conversations.
    func collapseAllThreads() {
        guard !expandedThreads.isEmpty else { return }
        let cursorThread = selectedID.flatMap { threadRows[$0] }?.key
        expandedThreads = []
        rebuildRows()
        if let key = cursorThread, let thread = threadsByKey[key] {
            selectedID = thread.newest.id
            anchorID = selectedID
        }
        selection = []
    }

    /// The messages in reading order, top to bottom, with collapsed conversations and bundles
    /// opened out (your Sent replies left out): what Space reads through.
    var readingOrder: [MessageSummary] {
        guard groupsRows else { return messages }
        var order: [MessageSummary] = []
        for row in messages {
            if let info = threadRows[row.id], info.isCollapsed, let thread = threadsByKey[info.key] {
                order += thread.inFolder
            } else if threadRows[row.id]?.isElsewhere != true {
                order.append(row)
            }
        }
        return order
    }

    /// Space: with a message open, scroll it a page (⇧: back); at its end, open the next unread
    /// message below it, expanding its conversation if need be. With nothing open, open the
    /// highlighted row.
    func readOn(backward: Bool) {
        guard openMessage != nil, let current = openedID else {
            if !backward { openRow(selectedID) }
            return
        }
        let scroller = readerScroller
        Task {
            let moved = await scroller.page(backward ? -1 : 1)
            guard !moved, !backward, openedID == current else { return }
            openNextUnread(after: current)
        }
    }

    func openNextUnread(after current: MessageSummary.ID) {
        let order = readingOrder
        let start = (order.firstIndex { $0.id == current } ?? -1) + 1
        guard start < order.count, let next = order[start...].first(where: { !$0.isSeen }) else {
            status = String(localized: "No more unread messages below this one.")
            return
        }
        // Inside a collapsed conversation: open it out first, so the message has a row.
        if let key = threadsByKey.values.first(where: { thread in thread.members.contains { $0.message.id == next.id } })?.key,
           !expandedThreads.contains(key) {
            expandedThreads.insert(key)
            rebuildRows()
        }
        selection = []
        anchorID = next.id
        Task { await open(next.id) }
    }

    /// Mailbox ▸ Show Conversations.
    func toggleConversations() {
        showConversations.toggle()
        expandedThreads = []
        if !isSearching { showCached(currentFolder) }
    }
}
