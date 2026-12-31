import Foundation
var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 0) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day, hour: h))! }
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails += 1 } }
var s = Vacation.Settings(isOn: true, start: d(2026,10,20,15), end: d(2026,10,24,9), subject: "Away", message: "Back <soon> & well\nJ")
let g = ProviderVacation.gmailBody(s, calendar: cal)
check(g.startTime == ProviderVacation.milliseconds(d(2026,10,20)), "gmail start = start of first day")
check(g.endTime == ProviderVacation.milliseconds(d(2026,10,25)), "gmail end = start of day after last")
let o = ProviderVacation.outlookBody(s, now: d(2026,10,18), calendar: cal).automaticRepliesSetting
check(o.status == "scheduled", "outlook scheduled with dates")
check(o.scheduledStartDateTime?.dateTime == "2026-10-20T04:00:00" && o.scheduledStartDateTime?.timeZone == "UTC", "outlook start in UTC (EDT +4) \(o.scheduledStartDateTime!.dateTime)")
check(o.scheduledEndDateTime?.dateTime == "2026-10-25T04:00:00", "outlook end next midnight UTC \(o.scheduledEndDateTime!.dateTime)")
check(o.externalReplyMessage!.contains("Back &lt;soon&gt; &amp; well<br>J"), "outlook html escaped")
s.end = nil
check(ProviderVacation.outlookBody(s, now: d(2026,10,21), calendar: cal).automaticRepliesSetting.status == "alwaysEnabled", "started, no end: alwaysEnabled")
let fut = ProviderVacation.outlookBody(s, now: d(2026,10,18), calendar: cal).automaticRepliesSetting
check(fut.status == "scheduled" && fut.scheduledEndDateTime != nil, "future, no end: scheduled far end")
s.isOn = false
check(ProviderVacation.outlookBody(s, calendar: cal).automaticRepliesSetting.status == "disabled", "off: disabled")
check(ProviderVacation.gmailBody(s, calendar: cal).enableAutoReply == false, "gmail off")
// Round trip of Graph times and ms
let back = ProviderVacation.date(graph: .init(dateTime: "2026-10-25T04:00:00.0000000", timeZone: "UTC"))
check(back == d(2026,10,25), "graph time with fractions parses")
check(ProviderVacation.date(milliseconds: ProviderVacation.milliseconds(d(2026,10,20))) == d(2026,10,20), "ms round trip")
let json = String(data: try! JSONEncoder().encode(g), encoding: .utf8)!
check(json.contains("\"startTime\":\"") , "gmail times are JSON strings: \(json.prefix(120))")
print(fails == 0 ? "ALL PASSED" : "\(fails) FAILED")
