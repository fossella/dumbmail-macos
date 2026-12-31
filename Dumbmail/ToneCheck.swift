import Foundation

/// A modern MoodWatch: before a message goes out, a look at your own words (not the quoted
/// ones, not the signature) for things that tend to read as heated. Rule-based and local:
/// word lists and simple patterns, nothing sent anywhere. Edit ▸ Check Tone Before Sending
/// turns it off.
///
/// Two levels, as MoodWatch had chili peppers:
/// - **heated**: insults or swearing, or three or more of the warning signs below;
/// - **warm**: one or two warning signs: phrases that tend to sting ("per my last email",
///   "you always", "how dare"), milder swearing ("damn", "crap"), shouting (three or more
///   words in capitals, acronyms aside), and piled-up punctuation ("!!", "?!").
/// Compose shows the level as you type, in a strip under the text (Edit ▸ Check Tone While
/// Writing, on by default). Send asks once only when Settings ▸ Tone Check ▸ Warn before
/// sending says to (`warnKey`: off by default).
nonisolated enum ToneCheck {
    /// Showing the strip in Compose. (The key is from when it also asked at Send.)
    static let settingKey = "checkToneBeforeSending"
    /// The level at which Send asks first: a `Level`'s raw value, or 0 (calm) for never.
    static let warnKey = "toneWarnBeforeSending"

    /// The level at which Send asks first, or nil for never.
    static var warnLevel: Level? {
        Level(rawValue: UserDefaults.standard.integer(forKey: warnKey)).flatMap { $0 == .calm ? nil : $0 }
    }

    enum Level: Int, Comparable, Sendable {
        case calm = 0, warm, heated
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    struct Result: Hashable, Sendable {
        let level: Level
        /// What was found, as quoted ("“how dare”", "words in capitals", "“!!”"), in order.
        let findings: [String]
    }

    // The lists as they came; `ToneWords` has them as edited (Settings ▸ Tone Check).

    /// Insults and swearing: any one makes a message heated. Matched as whole words (spellings
    /// with "*" in them, like "f*ck", are listed as they're typed).
    static let insults = ["idiot", "idiots", "idiotic", "stupid", "stupidity", "moron", "morons", "moronic",
                          "incompetent", "incompetence", "pathetic", "imbecile", "loser", "losers", "jerk",
                          "asshole", "assholes", "bullshit", "shit", "shitty", "fuck", "fucking", "fucked",
                          "f*ck", "f*cking", "fck", "wtf", "stfu", "goddamn", "screw you", "shut up", "piss off",
                          "pissed off", "disgrace", "disgraceful", "liar"]

    /// Phrases that tend to read as passive-aggressive or angry: each one is a warning sign.
    static let warningPhrases = ["how dare", "are you kidding", "are you serious", "what were you thinking",
                                 "unacceptable", "i can't believe", "i cannot believe", "fed up", "sick of",
                                 "sick and tired", "for the last time", "as i already said", "as i said before",
                                 "as i've said", "as previously stated", "as previously mentioned",
                                 "per my last email", "per my previous email", "as per my last", "obviously",
                                 "clearly you", "you always", "you never", "your fault", "no offense",
                                 "with all due respect", "frankly", "whatever", "ridiculous", "absurd",
                                 "outrageous", "furious", "livid", "seriously?", "do your job", "not my problem",
                                 "you people", "i shouldn't have to", "i should not have to", "once again",
                                 "yet again", "how many times", "this is the last time", "waste of time",
                                 "makes no sense", "zero sense", "don't bother", "thanks for nothing",
                                 "damn", "crap", "crappy", "useless", "dumb", "clueless"]

    /// Capitalized words that aren't shouting.
    static let acronyms: Set<String> = ["ASAP", "FYI", "HTML", "HTTP", "HTTPS", "URL", "USA", "NASA", "PDF", "CEO",
                                        "CTO", "CFO", "COO", "API", "SDK", "JSON", "SQL", "IMAP", "SMTP", "NYC",
                                        "EOD", "EOW", "ETA", "TBD", "TBA", "RSVP", "NOTE", "FAQ", "LLC", "INC",
                                        "UTC", "GMT", "PST", "EST", "CEST", "UCLA", "NYU", "MIT", "IBM", "AWS",
                                        "IOS", "MACOS", "IPAD", "IPHONE", "OK", "TODO", "README", "AM", "PM"]

    /// How a message reads: its subject and your own words in the body.
    static func check(subject: String, ownText: String, lists: ToneWords = .current) -> Result {
        let text = subject + "\n" + ownText
        let lower = " " + words(text).joined(separator: " ") + " "
        var findings: [String] = []

        var insultCount = 0
        for insult in lists.insults where matches(insult, in: lower) {
            insultCount += 1
            findings.append("\u{201C}\(insult)\u{201D}")
        }
        for phrase in lists.warningPhrases where matches(phrase, in: lower) {
            findings.append("\u{201C}\(phrase.replacingOccurrences(of: "?", with: ""))\u{201D}")
        }
        if shoutedWords(in: text, acronyms: lists.acronyms) >= 3 { findings.append(String(localized: "words in capitals")) }
        if let mark = ["!!", "?!", "!?"].first(where: { text.contains($0) }) {
            findings.append("\u{201C}\(mark)\u{201D}")
        }
        let warnings = findings.count - insultCount
        let level: Level = insultCount > 0 || warnings >= 3 ? .heated : (warnings > 0 ? .warm : .calm)
        return Result(level: level, findings: findings)
    }

    /// The text as lowercased words (letters, digits, apostrophes, "*", and a "?" right after a
    /// word kept, so "seriously?" can match), with typographic apostrophes made plain.
    static func words(_ text: String) -> [String] {
        let plain = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        var result: [String] = []
        var current = ""
        for character in plain {
            if character.isLetter || character.isNumber || character == "'" || character == "*" {
                current.append(character)
            } else {
                if character == "?", !current.isEmpty { current.append("?") }
                if !current.isEmpty { result.append(current) }
                current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Whether a word or phrase is in `lower` (words joined by single spaces, padded), as whole
    /// words. A "?" in the phrase must be there too; one at the end of a word in the text
    /// doesn't stop a plain phrase from matching.
    static func matches(_ phrase: String, in lower: String) -> Bool {
        if lower.contains(" " + phrase + " ") { return true }
        if !phrase.hasSuffix("?"), lower.contains(" " + phrase + "? ") { return true }
        return false
    }

    /// Words of three or more letters in capitals (not known acronyms, not words with digits).
    static func shoutedWords(in text: String, acronyms: Set<String>) -> Int {
        var count = 0
        for piece in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let word = String(piece)
            guard word.count >= 3, word.allSatisfy(\.isLetter), word == word.uppercased(),
                  word != word.lowercased(), !acronyms.contains(word) else { continue }
            count += 1
        }
        return count
    }

    /// "“how dare”, “!!”, and words in capitals".
    static func listed(_ findings: [String]) -> String {
        switch findings.count {
        case 0: return ""
        case 1: return findings[0]
        default:
            let shown = Array(findings.prefix(5))
            let rest = findings.count - shown.count
            if rest == 0 { return shown.formatted(.list(type: .and)) }
            return String(localized: "\(shown.joined(separator: ", ")), and \(rest) more", comment: "Tone findings: the first five, then how many more")
        }
    }
}

/// The tone check's lists, editable in Settings ▸ Tone Check.
nonisolated enum ToneList: String, CaseIterable, Sendable {
    case insults, warningPhrases, acronyms

    /// The list as it came.
    var defaults: [String] {
        switch self {
        case .insults: return ToneCheck.insults
        case .warningPhrases: return ToneCheck.warningPhrases
        case .acronyms: return ToneCheck.acronyms.sorted()
        }
    }

    /// A term as typed, as it's matched: words and phrases as `ToneCheck.words` makes the
    /// text (lowercased, typographic apostrophes made plain), acronyms in capitals.
    func normalize(_ term: String) -> String {
        switch self {
        case .insults, .warningPhrases: return ToneCheck.words(term).joined(separator: " ")
        case .acronyms: return term.uppercased().filter { $0.isLetter }
        }
    }

    /// The list now (as edited, or as it came).
    var terms: [String] { ToneWords.store.edited[rawValue] ?? defaults }

    var isEdited: Bool { ToneWords.store.edited[rawValue] != nil }
}

/// The tone check's lists as edited, stored under `toneWords` (only the ones changed).
nonisolated struct ToneWords: Sendable {
    let insults: [String]
    let warningPhrases: [String]
    let acronyms: Set<String>

    init(edited: [String: [String]]) {
        func list(_ list: ToneList) -> [String] { edited[list.rawValue] ?? list.defaults }
        insults = list(.insults)
        warningPhrases = list(.warningPhrases)
        acronyms = Set(list(.acronyms))
    }

    static let store = EditedWordLists(key: "toneWords") { ToneWords(edited: $0) }

    static var current: ToneWords { store.value }
}
