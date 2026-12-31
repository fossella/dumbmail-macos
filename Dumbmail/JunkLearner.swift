import SwiftUI

/// The learning half of the junk filter (Thunderbird / SpamBayes style): it learns which words
/// turn up in junk and which in good mail, and moves new inbox mail that reads like junk.
///
/// - Learning: Junk (j) teaches it the message is junk; Not Junk (and moving mail out of the
///   junk folder to the inbox) teaches it the message is good; new mail from people you've
///   written to, and from senders marked Not Junk, is learned as good as it arrives. Settings ▸
///   Junk ▸ Learn from My Mail Now reads the junk folder (junk) and mail from people you've
///   written to (good) to get it started. A message is learned once; marking it the other way
///   later moves it across. Kept per account in its cache (`junk_tokens`, `junk_trained`),
///   which emptying the cache leaves alone.
/// - Judging: once it has learned from at least `minimum` junk and `minimum` good messages,
///   new inbox mail (downloaded first) is scored from 0 (good) to 1 (junk) by Robinson's
///   chi-squared method over its 150 most telling words; at `threshold` or above it moves to
///   the junk folder. Mail from people you've written to and senders marked Not Junk never is,
///   and nothing it moves is learned from (only what you mark).
nonisolated enum JunkLearner {
    /// Messages of each kind it needs before it judges anything.
    static let minimum = 10
    /// Scores at or above this move.
    static let threshold = 0.9
    /// How many of a message's words count (the ones furthest from neutral).
    static let maxClues = 150
    /// Robinson's strength of the prior, and the score of a word never seen.
    static let strength = 0.45
    static let unknown = 0.5
    /// Messages whose bodies are downloaded first, per sync.
    static let downloadLimit = 50

    // MARK: - Words

    /// The words a message is judged by: its subject's words, its sender and their domain, what
    /// its headers say (list, bulk…), and the words and web addresses in its text (plus
    /// attachment names). Prefixed so the same word in a subject and a body counts apart.
    static func tokens(subject: String, sender: String, signals: MailSignals, text: String) -> Set<String> {
        var tokens: Set<String> = []
        for word in subject.lowercased().split(whereSeparator: { $0.isWhitespace }) {
            let clean = trimmed(word)
            if (1...20).contains(clean.count) { tokens.insert("subject:" + clean) }
        }
        let address = sender.lowercased()
        if !address.isEmpty {
            tokens.insert("from:" + address)
            if let at = address.lastIndex(of: "@") {
                let domain = String(address[address.index(after: at)...])
                tokens.insert("from-domain:" + domain)
                tokens.insert("from-org:" + organization(domain))
            }
        }
        if signals.contains(.known) {
            if signals.contains(.listID) { tokens.insert("header:list-id") }
            if signals.contains(.unsubscribe) { tokens.insert("header:unsubscribe") }
            if signals.contains(.bulk) { tokens.insert("header:bulk") }
            if signals.contains(.autoSubmitted) { tokens.insert("header:auto-submitted") }
            if signals.contains(.feedbackID) { tokens.insert("header:feedback-id") }
        }
        for piece in text.prefix(50_000).lowercased().split(whereSeparator: { $0.isWhitespace }) {
            if let host = host(in: piece) {
                tokens.insert("url:" + host)
                tokens.insert("url-org:" + organization(host))
                continue
            }
            let word = trimmed(piece)
            guard !word.isEmpty, !word.allSatisfy(\.isNumber) else { continue }
            if word.count < 3 { continue }
            if word.count > 20 {
                // Long strings (tracking codes, base64) by their first letter and length.
                tokens.insert("long:\(word.first!)\(word.count / 10 * 10)")
                continue
            }
            tokens.insert(word)
        }
        return tokens
    }

    /// A word without the punctuation around it ("free!!!" keeps its "!", "$5" its "$").
    static func trimmed(_ word: Substring) -> String {
        let keep: Set<Character> = ["$", "!", "%", "€", "£"]
        var text = word
        while let c = text.first, !(c.isLetter || c.isNumber || keep.contains(c)) { text = text.dropFirst() }
        while let c = text.last, !(c.isLetter || c.isNumber || keep.contains(c)) { text = text.dropLast() }
        return String(text)
    }

    /// The host of a web address in a piece of text ("https://x.example.com/..." → "x.example.com").
    static func host(in piece: Substring) -> String? {
        var rest: Substring
        if let scheme = piece.range(of: "://") {
            rest = piece[scheme.upperBound...]
        } else if piece.hasPrefix("www.") {
            rest = piece
        } else {
            return nil
        }
        if let end = rest.firstIndex(where: { "/?#:\"'<>)]".contains($0) }) { rest = rest[..<end] }
        if let at = rest.lastIndex(of: "@") { rest = rest[rest.index(after: at)...] }
        let host = rest.trimmingCharacters(in: CharacterSet(charactersIn: ".,;"))
        return host.contains(".") ? host : nil
    }

    /// The last two parts of a domain ("mail.example.com" → "example.com").
    static func organization(_ domain: String) -> String {
        let parts = domain.split(separator: ".")
        return parts.count <= 2 ? domain : parts.suffix(2).joined(separator: ".")
    }

    /// The words of a downloaded message.
    static func tokens(for message: MessageSummary, raw: Data) -> Set<String> {
        tokens(subject: message.subject, sender: message.senderAddress, signals: message.signals,
               text: MessageParser.searchText(raw).body)
    }

    /// What a message is learned under: its Message-ID, else where it is.
    static func key(for message: MessageSummary) -> String {
        message.messageID.isEmpty ? "uid:\(message.folder.displayName):\(message.uid)" : message.messageID
    }

    // MARK: - Judging

    /// 0 (good) to 1 (junk). `counts`: how many junk and good messages each word was in;
    /// `junk` and `good`: how many messages of each kind were learned.
    static func score(_ tokens: Set<String>, counts: [String: (junk: Int, good: Int)], junk: Int, good: Int) -> Double {
        guard junk > 0, good > 0 else { return 0.5 }
        var clues: [Double] = []
        for token in tokens {
            guard let seen = counts[token] else { continue }
            let total = Double(seen.junk + seen.good)
            guard total > 0 else { continue }
            let junkRatio = Double(seen.junk) / Double(junk)
            let goodRatio = Double(seen.good) / Double(good)
            let p = junkRatio + goodRatio > 0 ? junkRatio / (junkRatio + goodRatio) : unknown
            let f = (strength * unknown + total * p) / (strength + total)
            if abs(f - 0.5) >= 0.1 { clues.append(min(max(f, 0.0001), 0.9999)) }
        }
        guard !clues.isEmpty else { return 0.5 }
        let used = clues.sorted { abs($0 - 0.5) > abs($1 - 0.5) }.prefix(maxClues)
        let n = used.count
        let junkiness = 1 - chi2Q(-2 * used.reduce(0) { $0 + log(1 - $1) }, 2 * n)
        let goodness = 1 - chi2Q(-2 * used.reduce(0) { $0 + log($1) }, 2 * n)
        return (junkiness - goodness + 1) / 2
    }

    /// The chance a chi-squared value this big or bigger turns up with `freedom` degrees of
    /// freedom (an even number).
    static func chi2Q(_ x2: Double, _ freedom: Int) -> Double {
        let m = x2 / 2
        var term = exp(-m)
        var sum = term
        if freedom >= 4 {
            for i in 1..<(freedom / 2) {
                term *= m / Double(i)
                sum += term
            }
        }
        return min(sum, 1)
    }
}

extension Notification.Name {
    /// Settings ▸ Junk ▸ Learn from My Mail Now.
    static let learnJunkNow = Notification.Name("learnJunkNow")
    /// What the junk filter has learned changed (Settings shows the counts).
    static let junkLearningDidChange = Notification.Name("junkLearningDidChange")
}

extension ContentView {
    // MARK: - Learning

    /// Junk / Not Junk: learns the messages as junk or good (downloading up to 20 that aren't
    /// here yet). Done before they move, while their UIDs still hold.
    func teachJunkFilter(_ ids: [MessageSummary.ID], isJunk: Bool) async {
        guard learnsJunk else { return }
        var downloads = 0
        var changed = false
        for id in ids.prefix(200) {
            guard let message = summary(id) else { continue }
            let store = MailStore.forAccount(id.account)
            var raw = store.raw(uid: id.uid, in: id.folder)
            if raw == nil, downloads < 20, (message.size ?? 0) <= MailClient.prefetchSizeLimit {
                downloads += 1
                if let fetched = try? await MailClient.fetchRaw(uid: id.uid, in: id.folder, account: id.account), !fetched.isEmpty {
                    store.saveRaw(fetched, uid: id.uid, in: id.folder)
                    raw = fetched
                }
            }
            guard let raw else { continue }
            if store.trainJunk(JunkLearner.tokens(for: message, raw: raw), key: JunkLearner.key(for: message), isJunk: isJunk) {
                changed = true
            }
        }
        if changed { NotificationCenter.default.post(name: .junkLearningDidChange, object: nil) }
    }

    /// After the inbox syncs: new mail from people you've written to (or senders marked Not
    /// Junk) is learned as good; the rest is scored, and what reads like junk is returned.
    /// Bodies are downloaded first (they would be next anyway).
    func learnedJunk(_ messages: [MessageSummary], in folder: Folder, account: UUID) async -> [(MessageSummary, JunkFilter.Reason)] {
        guard learnsJunk, !messages.isEmpty else { return [] }
        let store = MailStore.forAccount(account)
        let missing = messages.filter { store.raw(uid: $0.uid, in: folder) == nil && ($0.size ?? 0) <= MailClient.prefetchSizeLimit }
            .prefix(JunkLearner.downloadLimit).map(\.uid)
        if !missing.isEmpty {
            try? await MailClient.downloadBodies(Array(missing), in: folder, account: account)
        }
        let people = store.writtenTo()
        let notJunk = Set((markedSendersByAccount[account] ?? []).filter { !$0.isJunk }.map { $0.address.lowercased() })
        let counts = store.junkTrainingCounts()
        let ready = counts.junk >= JunkLearner.minimum && counts.good >= JunkLearner.minimum
        var caught: [(MessageSummary, JunkFilter.Reason)] = []
        var learned = false
        for message in messages {
            guard let raw = store.raw(uid: message.uid, in: folder) else { continue }
            let tokens = JunkLearner.tokens(for: message, raw: raw)
            let sender = message.senderAddress.lowercased()
            if !sender.isEmpty, people.contains(sender) || notJunk.contains(sender) {
                if store.trainJunk(tokens, key: JunkLearner.key(for: message), isJunk: false) { learned = true }
                continue
            }
            guard ready else { continue }
            let score = JunkLearner.score(tokens, counts: store.junkTokenCounts(tokens), junk: counts.junk, good: counts.good)
            if score >= JunkLearner.threshold { caught.append((message, .looksLikeJunk(score))) }
        }
        if learned { NotificationCenter.default.post(name: .junkLearningDidChange, object: nil) }
        return caught
    }

    /// Settings ▸ Junk ▸ Learn from My Mail Now: for each account, the newest 200 messages in
    /// its junk folder are learned as junk (except from people you've written to and senders
    /// marked Not Junk), and the newest 300 inbox messages from those people as good.
    func learnJunkNow() {
        Task {
            var said: [String] = []
            for account in accounts where specialFoldersKnown(for: account) {
                let store = MailStore.forAccount(account.id)
                let people = store.writtenTo()
                let notJunk = Set(store.markedSenders().filter { !$0.isJunk }.map { $0.address.lowercased() })
                func trusted(_ message: MessageSummary) -> Bool {
                    let sender = message.senderAddress.lowercased()
                    return !sender.isEmpty && (people.contains(sender) || notJunk.contains(sender))
                }
                status = String(localized: "Learning from \(account.label)'s junk folder…")
                var junk = 0, good = 0
                do {
                    let junkFolder = account.junkFolder
                    try await MailClient.sync(junkFolder, account: account.id)
                    let junkMessages = Array(store.messages(in: junkFolder).filter { !trusted($0) }.prefix(200))
                    junk = try await learn(junkMessages, in: junkFolder, account: account.id, isJunk: true)
                    status = String(localized: "Learning from \(account.label)'s inbox…")
                    let goodMessages = Array(store.messages(in: .inbox).filter(trusted).prefix(300))
                    good = try await learn(goodMessages, in: .inbox, account: account.id, isJunk: false)
                } catch {
                    postNotice(String(localized: "Couldn't finish learning from \(account.label)'s mail. \(friendlyDescription(of: error))"),
                               account: account.id)
                }
                let total = store.junkTrainingCounts()
                let learned = String(localized: "learned \(junk) junk and \(good) good (\(total.junk) and \(total.good) in all)")
                said.append(accounts.count > 1 ? String(localized: "\(account.label): \(learned)", comment: "An account, then what was learned") : learned)
            }
            NotificationCenter.default.post(name: .junkLearningDidChange, object: nil)
            status = said.isEmpty ? String(localized: "Nothing to learn from yet.") : said.joined(separator: "  ·  ") + "."
        }
    }

    /// Downloads what isn't here (not big messages) and learns each. Returns how many were new.
    private func learn(_ messages: [MessageSummary], in folder: Folder, account: UUID, isJunk: Bool) async throws -> Int {
        let store = MailStore.forAccount(account)
        let missing = messages.filter { store.raw(uid: $0.uid, in: folder) == nil && ($0.size ?? 0) <= MailClient.prefetchSizeLimit }
            .map(\.uid)
        if !missing.isEmpty { try await MailClient.downloadBodies(missing, in: folder, account: account) }
        var count = 0
        for message in messages {
            guard let raw = store.raw(uid: message.uid, in: folder) else { continue }
            if store.trainJunk(JunkLearner.tokens(for: message, raw: raw), key: JunkLearner.key(for: message), isJunk: isJunk) {
                count += 1
            }
        }
        return count
    }
}
