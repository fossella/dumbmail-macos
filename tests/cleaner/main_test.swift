import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, _ detail: String = "") { print((ok ? "ok   " : "FAIL ") + what + (ok || detail.isEmpty ? "" : "\n     " + detail)); if !ok { failures += 1 } }

let account = UUID()
let now = Date(timeIntervalSince1970: 1_792_000_000)   // October 2026
var nextUID: UInt32 = 1
let list: MailSignals = [.known, .listID, .unsubscribe, .bulk]
let auto: MailSignals = [.known, .autoSubmitted]
let plain: MailSignals = [.known]
func mail(_ from: String, _ subject: String, daysAgo: Double, signals: MailSignals = list, seen: Bool = true,
          flagged: Bool = false, attachments: Bool = false, size: Int = 40_000, labels: [String] = [],
          folder: Folder = .inbox, messageID: String? = nil) -> MessageSummary {
    nextUID += 1
    let address = from.split(separator: "<").last.map { $0.replacingOccurrences(of: ">", with: "").trimmingCharacters(in: .whitespaces) } ?? from
    var m = MessageSummary(uid: nextUID, folder: folder, from: from, subject: subject, date: now.addingTimeInterval(-daysAgo * 86_400),
                           isSeen: seen, isFlagged: flagged)
    m.senderAddress = address
    m.account = account
    m.hasAttachments = attachments
    m.size = size
    m.signals = signals
    m.labels = labels
    m.messageID = messageID ?? "m\(nextUID)@example.com"
    return m
}
func group(_ m: MessageSummary, _ context: CleanerContext = CleanerContext()) -> CleanerGroup? { Cleaner.group(for: m, context: context) }

// Which group realistic mail falls in.
let cases: [(MessageSummary, CleanerGroup?, String)] = [
    (mail("Delta <deltaairlines@t.delta.com>", "Your boarding pass for Atlanta", daysAgo: 400), .travel, "boarding pass"),
    (mail("Airbnb <automated@airbnb.com>", "Reservation confirmed - your stay in Lisbon", daysAgo: 300, signals: plain), .travel, "Airbnb booking"),
    (mail("Amazon.com <shipment-tracking@amazon.com>", "Your package has shipped", daysAgo: 200), .shipping, "shipped"),
    (mail("UPS <mcinfo@ups.com>", "UPS Update: Out for delivery today", daysAgo: 120, signals: auto), .shipping, "out for delivery (a notice)"),
    (mail("Grandin Road <grandinroad@grandinroad-email.com>", "25% Off Sitewide + $79 Delivery!", daysAgo: 200, seen: false), .unopened, "a sale mentioning delivery: an unread promotion, not shipping"),
    (mail("Grandin Road <grandinroad@grandinroad-email.com>", "LAST CHANCE! $79 Furniture Delivery", daysAgo: 200, seen: true), nil, "the same, read: kept"),
    (mail("Etsy <no-reply@account.etsy.com>", "It's here! Your order has been delivered.", daysAgo: 200), .shipping, "delivered"),
    (mail("Amazon.com <auto-confirm@amazon.com>", "Your Amazon.com order #112-334", daysAgo: 1500), .receipts, "order confirmation"),
    (mail("Apple <no_reply@email.apple.com>", "Your receipt from Apple.", daysAgo: 1200), .receipts, "Apple receipt"),
    (mail("The Morning <nytdirect@nytimes.com>", "The Morning: what to know today", daysAgo: 90, seen: false), .unopened, "unread newsletter"),
    (mail("The Morning <nytdirect@nytimes.com>", "The Morning: what to know today", daysAgo: 90, seen: true), nil, "read newsletter: kept"),
    (mail("Old Navy <oldnavy@email.oldnavy.com>", "50% off everything today only", daysAgo: 60, seen: false), .unopened, "unread promotion"),
    (mail("GitHub <noreply@github.com>", "[GitHub] A new sign-in code: 482913", daysAgo: 30, signals: auto), .codes, "code with digits"),
    (mail("Slack <no-reply@slack.com>", "Slack confirmation code: QWE-RTY", daysAgo: 30, signals: auto), .codes, "confirmation code"),
    (mail("Dropbox <no-reply@dropbox.com>", "Reset your Dropbox password", daysAgo: 30, signals: auto), .codes, "password reset"),
    (mail("Dr. Lee's Office <noreply@zocdoc.com>", "Appointment reminder: Tuesday 3pm", daysAgo: 30, signals: auto), .codes, "appointment reminder"),
    (mail("Slack <no-reply@slack.com>", "Confirm your new Slack account", daysAgo: 30, signals: auto), .codes, "confirm account (words apart)"),
    (mail("Chase <no.reply.alerts@chase.com>", "Your password was changed", daysAgo: 30, signals: auto), .codes, "password changed notice"),
    (mail("LinkedIn <messages-noreply@linkedin.com>", "Ann commented on your post", daysAgo: 400), .notifications, "social notice"),
    (mail("Zillow <alerts@zillow.com>", "New listings that match your search", daysAgo: 400), .notifications, "alert"),
    // Never proposed.
    (mail("Ann Lee <ann@example.com>", "Lunch on Friday?", daysAgo: 900, signals: plain), nil, "a person"),
    (mail("IRS <noreply@irs.gov>", "Your tax documents are ready", daysAgo: 900, signals: auto), nil, "taxes"),
    (mail("Chase <no.reply.alerts@chase.com>", "Your statement is ready", daysAgo: 1500, signals: auto), nil, "a statement"),
    (mail("Geico <geico@email.geico.com>", "Your policy renewal", daysAgo: 1500), nil, "insurance policy"),
    (mail("Delta <deltaairlines@t.delta.com>", "Your boarding pass", daysAgo: 400, flagged: true), nil, "flagged"),
    (mail("Delta <deltaairlines@t.delta.com>", "Your e-ticket receipt", daysAgo: 400, attachments: true), nil, "attachment (group doesn't take them)"),
    (mail("Delta <deltaairlines@t.delta.com>", "Your boarding pass", daysAgo: 400, labels: ["Trips"]), nil, "has one of your labels"),
]
var labelled = CleanerContext()
labelled.labelKeys = ["Trips"]
for (message, expected, what) in cases {
    let got = message.labels.isEmpty ? group(message) : group(message, labelled)
    check(got == expected, "\(what) → \(expected?.rawValue ?? "never")", "got \(got?.rawValue ?? "never")")
}

// Context: people, kept, taught, left lists, snoozed.
let delta = mail("Delta <deltaairlines@t.delta.com>", "Your boarding pass", daysAgo: 400)
var context = CleanerContext()
context.people = ["deltaairlines@t.delta.com"]
check(group(delta, context) == nil, "someone you've written to: never")
context = CleanerContext(); context.kept = ["deltaairlines@t.delta.com"]
check(group(delta, context) == nil, "a kept sender: never")
context = CleanerContext(); context.taught = ["deltaairlines@t.delta.com": "people"]
check(group(delta, context) == nil, "taught as People: never")
let ann = mail("Ann's Bakery <ann@bakery.example>", "This week's bread", daysAgo: 100, signals: plain, seen: false)
check(group(ann) == nil, "a person-looking sender with no list headers: never")
context = CleanerContext(); context.taught = ["ann@bakery.example": "newsletters"]
check(group(ann, context) == .unopened, "taught as Newsletters: unread → proposed")
context = CleanerContext(); context.leftListSenders = ["ann@bakery.example"]
check(group(mail("Ann's Bakery <ann@bakery.example>", "This week's bread", daysAgo: 3, signals: plain, seen: true), context) == .leftLists, "a list you've left: proposed, read or not")
context = CleanerContext(); context.snoozed = [delta.id]
check(group(delta, context) == nil, "snoozed: never")

// Ages, attachments, Gmail's second copy, sender order.
var settings = CleanerSettings()
let young = mail("Delta <deltaairlines@t.delta.com>", "Your boarding pass", daysAgo: 20)
let receipt2y = mail("Apple <no_reply@email.apple.com>", "Your receipt from Apple.", daysAgo: 730)
let withPDF = mail("Delta <deltaairlines@t.delta.com>", "Your e-ticket receipt", daysAgo: 400, attachments: true, size: 2_000_000)
let inboxCopy = mail("UPS <mcinfo@ups.com>", "UPS Update: Delivered", daysAgo: 150, signals: auto, folder: .inbox, messageID: "same@ups.com")
let allMailCopy = mail("UPS <mcinfo@ups.com>", "UPS Update: Delivered", daysAgo: 150, signals: auto, folder: .named("[Gmail]/All Mail"), messageID: "same@ups.com")
let pile = [delta, young, receipt2y, withPDF, inboxCopy, allMailCopy] + (0..<3).map { _ in mail("Zillow <alerts@zillow.com>", "New listings that match your search", daysAgo: 400) }
var proposals = Cleaner.proposals(for: pile, context: CleanerContext(), settings: settings, now: now)
func ids(_ group: CleanerGroup) -> [UInt32] { proposals.first { $0.group == group }?.messages.map(\.uid) ?? [] }
check(ids(.travel) == [delta.uid], "travel: 400 days old in, 20 days old out (2 months)", "\(ids(.travel))")
check(ids(.receipts).isEmpty, "a 2-year-old receipt: kept by default (3 years)")
check(ids(.shipping) == [inboxCopy.uid], "Gmail's inbox and All Mail copies: counted once, the inbox copy", "\(ids(.shipping))")
settings.ages[CleanerGroup.receipts.rawValue] = 365
settings.includesAttachments = [CleanerGroup.travel.rawValue]
proposals = Cleaner.proposals(for: pile, context: CleanerContext(), settings: settings, now: now)
check(ids(.receipts) == [receipt2y.uid], "receipts at 1 year: the 2-year-old one comes in")
check(Set(ids(.travel)) == [delta.uid, withPDF.uid], "travel taking attachments: the e-ticket comes in")
check(proposals.first { $0.group == .travel }?.size == 2_040_000, "sizes add up")
check(proposals.map(\.group) == proposals.map(\.group).sorted { CleanerGroup.allCases.firstIndex(of: $0)! < CleanerGroup.allCases.firstIndex(of: $1)! }, "groups in their fixed order")
check(proposals.first { $0.group == .notifications }?.senders.first?.messages.count == 3, "senders with the most first")
settings.ages[CleanerGroup.leftLists.rawValue] = 0
check(CleanerGroup.ageLabel(3 * 365) == "3 years" && CleanerGroup.ageLabel(0) == "any age" && CleanerGroup.ageLabel(60) == "2 months", "age labels")

// Settings survive a round trip.
let data = try! JSONEncoder().encode(settings)
check((try? JSONDecoder().decode(CleanerSettings.self, from: data)) == settings, "settings encode and decode")

print(failures == 0 ? "all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
