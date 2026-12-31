import Foundation
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }

// MARK: Quick paths give what the slow ones give

func slowWords(_ text: String) -> String {
    let pieces = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
    return " " + pieces.joined(separator: " ") + " "
}
let samples = ["Re: Budget", "RE:  re: Fwd: [list] Lunch   plans ", "Fwd: Re: x", "Re[2]: Hello", "AW: Termin", "re (3): numbers",
               "Re :spaced", "[ext] [list] Re: tags", "", "   ", "Re:", "Re: (no subject)", "Your order #12345 has shipped!",
               "50% off — today only", "Café menu", "Ré: accents", "Re:\ttabs\nand lines", "ref:abc", "Re[x]: not a count",
               "fw:fw:fw: deep", "R: italian", "Antw: Dutch", "Re(2): paren", "RE[12]:x", "[unclosed Re: x", "re:re",
               "Sv: Swedish", "Bordercrossing order", "a-b_c.d/e", "Re：full-width colon", "日本語の件名", "Re: 日本語"]
var random = SystemRandomNumberGenerator()
let alphabet = Array("ReFwdAWsvrtx:[]() \t0123456789abcXYZ-_,.!%#é")
var all = samples
for _ in 0..<20_000 {
    all.append(String((0..<Int.random(in: 0..<24, using: &random)).map { _ in alphabet.randomElement(using: &random)! }))
}
var differences: [String] = []
let phrases = ["order", "has shipped", "re", "x", "off", "today only", "a b", "plans", "123"]
for subject in all {
    let quick = Threading.baseSubject(subject), slow = Threading.unicodeBaseSubject(subject)
    if quick.base != slow.base || quick.isReply != slow.isReply { differences.append("baseSubject \(subject.debugDescription)") }
    let words = MailBundles.words(subject)
    if words != slowWords(subject) { differences.append("words \(subject.debugDescription)") }
    if MailBundles.contains(words, anyOf: phrases) != phrases.contains(where: { words.contains(" " + $0 + " ") }) {
        differences.append("contains \(subject.debugDescription)")
    }
    let lower = subject.lowercased()
    for part in ["re", "x", "fw", ":"] where MailBundles.has(lower, part: part) != lower.contains(part) {
        differences.append("has \(part) in \(subject.debugDescription)")
    }
}
check(differences.isEmpty, "quick paths the same as the slow ones on \(all.count) subjects \(differences.prefix(5))")

// MARK: A synthetic folder

func make(_ n: Int) -> (folder: [MessageSummary], sent: [MessageSummary]) {
    var folder: [MessageSummary] = [], sent: [MessageSummary] = []
    let inbox = Folder.named("INBOX"), sentFolder = Folder.named("Sent")
    var uid: UInt32 = 1, thread = 0
    var generator = SystemRandomNumberGenerator()
    while folder.count < n {
        let size = Int.random(in: 0..<10, using: &generator) < 7 ? 1 : Int.random(in: 2...8, using: &generator)
        var previous: String? = nil
        for k in 0..<size {
            var message = MessageSummary(uid: uid, folder: k % 3 == 2 ? sentFolder : inbox, from: "Person \(thread % 700)",
                                         subject: (k == 0 ? "" : "Re: ") + "Topic \(thread) and more words",
                                         date: Date(timeIntervalSince1970: 1.7e9 + Double(uid) * 600), isSeen: uid % 3 != 0, isFlagged: false)
            message.messageID = "m\(uid)@x.com"
            if let previous, uid % 11 != 0 { message.parentIDs = [previous] }   // some replies only by subject
            message.senderAddress = "p\(thread % 700)@x.com"
            if k % 3 == 2 { sent.append(message) } else { folder.append(message) }
            previous = message.messageID
            uid += 1
        }
        thread += 1
    }
    return (folder.reversed(), sent)
}

/// Conversations as comparable text: each one's key, newest, and members with their state.
func describe(_ threads: [MessageThread]) -> [String] {
    threads.map { thread in
        thread.key + "|" + String(thread.newest.uid) + "|" + thread.members.map {
            "\($0.message.uid):\($0.depth):\($0.message.isSeen):\($0.message.isFlagged):\($0.message.labels):\($0.tree)"
        }.joined(separator: ",")
    }
}

// MARK: Kept conversations give what working them out again gives

do {
    let (folder, sent) = make(5_000)
    let cache = ThreadCache()
    _ = cache.threads(folder: folder, others: sent, extra: 1) { Threading.threads(folder: folder, others: sent) }
    var changed = folder
    changed[3].isSeen.toggle(); changed[40].isFlagged = true; changed[41].labels = ["Work"]
    var rebuilt = false
    let kept = cache.threads(folder: changed, others: sent, extra: 1) { rebuilt = true; return Threading.threads(folder: changed, others: sent) }
    check(!rebuilt, "read, flagged, labeled: kept, not worked out again")
    check(describe(kept) == describe(Threading.threads(folder: changed, others: sent)), "and the same as working them out again")
    var fewer = changed; fewer.remove(at: 10)
    _ = cache.threads(folder: fewer, others: sent, extra: 1) { rebuilt = true; return Threading.threads(folder: fewer, others: sent) }
    check(rebuilt, "a message gone: worked out again")
    rebuilt = false
    _ = cache.threads(folder: fewer, others: sent, extra: 2) { rebuilt = true; return [] }
    check(rebuilt, "conversations switched off or on (extra): worked out again")
}

// MARK: Timings (optimized build)

func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}
for n in [10_000, 50_000, 100_000] {
    let (folder, sent) = make(n)
    var started = ContinuousClock.now
    let threads = Threading.threads(folder: folder, others: sent)
    let working = seconds(ContinuousClock.now - started)
    let cache = ThreadCache()
    _ = cache.threads(folder: folder, others: sent, extra: 1) { threads }
    var read = folder
    read[5].isSeen.toggle()
    _ = cache.threads(folder: read, others: sent, extra: 1) { threads }   // makes the index
    read[50].isFlagged.toggle()
    started = ContinuousClock.now
    _ = cache.threads(folder: read, others: sent, extra: 1) { threads }
    let keeping = seconds(ContinuousClock.now - started)
    print(String(format: "     %6d messages: conversations worked out in %.3f s; kept after a flag in %.3f s", n, working, keeping))
    if n == 100_000 {
        // About 0.5 s and 0.05 s on the developer's Mac when written (they were 0.9 s and 0.9 s).
        check(working < 2.0 && keeping < 0.3, "100,000 messages: not far slower than when written")
    }
}
do {
    let subjects = ["Your order #12345 has shipped", "Weekly digest: 10 new posts", "50% off everything this weekend only",
                    "Your flight to Paris is confirmed", "Security alert: new sign-in", "Lunch tomorrow?", "Invoice for October"]
    let senders = ["noreply@amazon.com", "news@substack.com", "deals@shop.com", "ann@x.com", "alerts@bank.com", "notifications@github.com"]
    let messages = (0..<20_000).map { i -> MessageSummary in
        var message = MessageSummary(uid: UInt32(i), folder: .named("INBOX"), from: "x", subject: subjects[i % subjects.count] + " \(i)",
                                     date: nil, isSeen: true, isFlagged: false)
        message.senderAddress = senders[i % senders.count]
        message.signals = i % 2 == 0 ? [.listID, .unsubscribe] : []
        return message
    }
    let started = ContinuousClock.now
    for message in messages { _ = MailBundles.bundle(for: message, settings: BundleSettings(), labels: [], gmail: true, people: ["ann@x.com"]) }
    let elapsed = seconds(ContinuousClock.now - started)
    print(String(format: "     20,000 inbox messages sorted into bundles in %.3f s", elapsed))
    // About 0.09 s when written (it was 1.0 s).
    check(elapsed < 0.5, "bundles: not far slower than when written")
}

print(fails == 0 ? "ALL PASSED" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
