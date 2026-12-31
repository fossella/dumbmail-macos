import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, _ detail: String = "") { print((ok ? "ok   " : "FAIL ") + what + (ok || detail.isEmpty ? "" : "\n     " + detail)); if !ok { failures += 1 } }
func same<T: Equatable>(_ got: T, _ want: T, _ what: String) { check(got == want, what, "got \(got), want \(want)") }

// MARK: Terms as typed

same(parseTerms(" sale,  deal\nOffer,, \n,sale ", normalize: { $0.lowercased() }), ["sale", "deal", "offer"],
     "commas and new lines separate; blanks and repeats dropped")
same(parseTerms("", normalize: { $0 }), [], "nothing typed: an empty list")
same(BundleList.promotionPhrases.normalize("Don\u{2019}t Miss!"), "don t miss", "a subject phrase as subjects are made into words")
same(BundleList.promotionPhrases.normalize("50% OFF"), "50 off", "punctuation in a phrase is a space")
same(BundleList.promotionParts.normalize(" Promo Team "), "promoteam", "a sender name lowercased, without spaces")
same(BundleList.travelDomains.normalize("@Trains.Example.com"), "trains.example.com", "a domain without its @, lowercased")
same(BundleList.socialDomains.normalize(".example.net"), "example.net", "a domain without a leading dot")
same(ToneList.warningPhrases.normalize("Per My Last  Email"), "per my last email", "a tone phrase lowercased, spaces single")
same(ToneList.warningPhrases.normalize("Seriously?"), "seriously?", "a question mark after a word stays")
same(ToneList.insults.normalize("F*ck"), "f*ck", "a starred spelling stays")
same(ToneList.warningPhrases.normalize("don\u{2019}t bother"), "don't bother", "a typographic apostrophe made plain")
same(ToneList.acronyms.normalize("wwdc"), "WWDC", "an acronym in capitals")

// MARK: Defaults

let stock = BundleWords(edited: [:])
same(stock.promotionPhrases, MailBundles.promotionPhrases, "nothing edited: the lists as they came")
same(stock.automatedNames, MailBundles.automatedNames, "nothing edited: program sender names as they came")
same(ToneWords(edited: [:]).acronyms, ToneCheck.acronyms, "nothing edited: acronyms as they came")
for list in BundleList.allCases {
    same(parseTerms(list.defaults.joined(separator: ", "), normalize: list.normalize), list.defaults,
         "\(list.rawValue): the defaults, shown and read back, are unchanged")
}
for list in ToneList.allCases {
    same(parseTerms(list.defaults.joined(separator: ", "), normalize: list.normalize), list.defaults,
         "\(list.rawValue): the defaults, shown and read back, are unchanged")
}

// MARK: Kept, read back, restored

let suite = "dumbmail-wordlists-test-\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
let store = EditedWordLists(key: "bundleWords", defaults: defaults) { BundleWords(edited: $0) }
let promos = BundleList.promotionPhrases
store.set(promos.rawValue, to: promos.defaults, defaults: promos.defaults)
check(store.edited.isEmpty && defaults.data(forKey: "bundleWords") == nil, "a list set to its defaults isn't stored")
store.set(promos.rawValue, to: ["sale", "megadeal"], defaults: promos.defaults)
same(store.edited, [promos.rawValue: ["sale", "megadeal"]], "an edited list is stored")
same(store.value.promotionPhrases, ["sale", "megadeal"], "and used at once")
same(store.value.travelPhrases, MailBundles.travelPhrases, "the other lists stay as they came")
let reopened = EditedWordLists(key: "bundleWords", defaults: defaults) { BundleWords(edited: $0) }
same(reopened.value.promotionPhrases, ["sale", "megadeal"], "read back after quitting")
store.set(promos.rawValue, to: [], defaults: promos.defaults)
same(store.value.promotionPhrases, [], "a list emptied stays empty (not back to the defaults)")
store.restoreDefaults()
check(store.edited.isEmpty && defaults.data(forKey: "bundleWords") == nil, "Restore Default Lists: nothing stored")
same(store.value.promotionPhrases, MailBundles.promotionPhrases, "Restore Default Lists: the lists as they came")
defaults.removePersistentDomain(forName: suite)
// The suite's file stays behind, emptied, unless removed too.
try? FileManager.default.removeItem(at: FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Preferences/\(suite).plist"))

// MARK: Bundle guesses follow edited lists

let list: MailSignals = [.known, .listID, .unsubscribe, .bulk]
let plain: MailSignals = [.known]
func guess(_ from: String, _ subject: String, _ signals: MailSignals = list, _ edited: [BundleList: [String]] = [:]) -> MailBundle? {
    MailBundles.guess(signals: signals, address: from, subject: subject,
                      lists: BundleWords(edited: Dictionary(uniqueKeysWithValues: edited.map { ($0.key.rawValue, $0.value) })))
}
same(guess("hello@shop.example", "Spring catalog", plain), nil, "a sender named hello, no list headers: a person")
same(guess("hello@shop.example", "Spring catalog", plain, [.automatedNames: BundleList.automatedNames.defaults + ["hello"]]),
     .notifications, "hello added to program senders: guessed at (Notifications, with nothing else to go on)")
same(guess("news@rail.example", "Your booking"), .travel, "a booking: Travel")
same(guess("news@rail.example", "Your booking", list, [.travelPhrases: ["boarding pass"]]), .newsletters,
     "booking taken out of travel phrases: no longer Travel")
same(guess("deals@rail.example", "Timetable change", list, [.travelDomains: ["rail.example"]]), .travel,
     "a domain added to travel: Travel")
same(guess("deals@x.rail.example", "Timetable change", list, [.travelDomains: ["rail.example"]]), .travel,
     "and its subdomains")
same(guess("team@shop.example", "Weekly sale"), .newsletters, "\u{201C}weekly\u{201D}: Newsletters, ahead of Promotions")
same(guess("team@shop.example", "Weekly sale", list,
           [.newsletterPhrases: BundleList.newsletterPhrases.defaults.filter { $0 != "weekly" }]), .promotions,
     "weekly taken out of newsletter phrases: Promotions")
same(guess("bot@club.example", "Your megadeal inside", plain, [.automatedParts: ["bot"], .promotionPhrases: ["megadeal"]]),
     .promotions, "a phrase added to promotions: Promotions")
same(guess("bot@club.example", "Don\u{2019}t miss this", plain,
           [.automatedParts: ["bot"], .promotionPhrases: [BundleList.promotionPhrases.normalize("Don't miss")]]),
     .promotions, "a phrase typed with an apostrophe matches a subject with a typographic one")
same(guess("alerts@club.example", "Weekly digest", list, [.notificationParts: ["alerts"]]), .notifications,
     "a sender name added to notifications: Notifications")

// MARK: The tone check follows edited lists

func tone(_ text: String, _ edited: [ToneList: [String]] = [:]) -> ToneCheck.Level {
    ToneCheck.check(subject: "", ownText: text,
                    lists: ToneWords(edited: Dictionary(uniqueKeysWithValues: edited.map { ($0.key.rawValue, $0.value) }))).level
}
same(tone("Frankly, that works."), .warm, "\u{201C}frankly\u{201D}: warm")
same(tone("Frankly, that works.", [.warningPhrases: ToneList.warningPhrases.defaults.filter { $0 != "frankly" }]), .calm,
     "frankly taken out of the warning phrases: calm")
same(tone("That is nonsense."), .calm, "\u{201C}nonsense\u{201D}: calm")
same(tone("That is nonsense.", [.warningPhrases: ["nonsense"]]), .warm, "nonsense added: warm")
same(tone("You absolute muppet.", [.insults: ["muppet"]]), .heated, "an insult added: heated")
same(tone("You idiot.", [.insults: []]), .calm, "the insults emptied: calm")
same(tone("Ask NASA, IBM and AWS."), .calm, "known acronyms aren\u{2019}t shouting")
same(tone("Ask NASA, IBM and AWS.", [.acronyms: []]), .warm, "the acronyms emptied: three words in capitals are shouting")
same(tone("See you at WWDC, LOL, BRB."), .warm, "unknown capitals: shouting")
same(tone("See you at WWDC, LOL, BRB.", [.acronyms: ["WWDC", "LOL", "BRB"]]), .calm, "those added to the acronyms: calm")

print(failures == 0 ? "all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
