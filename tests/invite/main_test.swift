import Foundation

// CalendarInvite.swift: the invitation a message carries, and the .ics left out of its attachments.
var failures = 0
func check<T: Equatable>(_ got: T, _ want: T, _ what: String) {
    let ok = got == want
    print((ok ? "ok   " : "FAIL ") + what + (ok ? "" : "\n---- got\n\(got)\n---- wanted\n\(want)\n----"))
    if !ok { failures += 1 }
}
func parse(_ text: String) -> ParsedMessage { MessageParser.parse(Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8)) }
func utc(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

let ics = """
BEGIN:VCALENDAR
PRODID:-//Google Inc//Google Calendar 70.9054//EN
METHOD:REQUEST
BEGIN:VTIMEZONE
TZID:America/New_York
END:VTIMEZONE
BEGIN:VEVENT
DTSTART;TZID=America/New_York:20261112T150000
DTEND;TZID=America/New_York:20261112T160000
ORGANIZER;CN="Ann Lee":mailto:ann@example.com
SUMMARY:Planning\\, Q1 roadmap
LOCATION:Room 4\\; 2nd floor
RRULE:FREQ=WEEKLY
DESCRIPTION:A long description that is folded onto
  a second line
END:VEVENT
END:VCALENDAR
"""

// Google: text/calendar in the alternative, plus the same as an invite.ics attachment, plus a PDF.
let google = parse("""
From: Ann <ann@example.com>
Subject: Invitation: Planning
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="mixed"

--mixed
Content-Type: multipart/alternative; boundary="alt"

--alt
Content-Type: text/plain; charset="UTF-8"

You have been invited.
--alt
Content-Type: text/calendar; charset="UTF-8"; method=REQUEST
Content-Transfer-Encoding: 7bit

\(ics)
--alt--
--mixed
Content-Type: application/ics; name="invite.ics"
Content-Disposition: attachment; filename="invite.ics"
Content-Transfer-Encoding: base64

\(Data(ics.utf8).base64EncodedString(options: .lineLength76Characters))
--mixed
Content-Type: application/pdf; name="agenda.pdf"
Content-Disposition: attachment; filename="agenda.pdf"
Content-Transfer-Encoding: base64

JVBERi0=
--mixed--
""")
check(google.invite?.method, "REQUEST", "google: method")
check(google.invite?.title, "Planning, Q1 roadmap", "google: title unescaped")
check(google.invite?.location, "Room 4; 2nd floor", "google: location unescaped")
check(google.invite?.organizer, "Ann Lee", "google: organizer's name")
check(google.invite?.start, utc(2026, 11, 12, 20), "google: start in its zone")
check(google.invite?.end, utc(2026, 11, 12, 21), "google: end")
check(google.invite?.repeats, true, "google: repeats")
check(google.invite?.isAllDay, false, "google: not all day")
check(google.attachments.map(\.filename), ["agenda.pdf"], "google: invite.ics left out, the PDF kept")
check(google.body.trimmingCharacters(in: .whitespacesAndNewlines), "You have been invited.", "google: text unchanged")

// Outlook: an unnamed text/calendar part, base64, Windows zone name; a cancellation.
let outlookICS = """
BEGIN:VCALENDAR
METHOD:CANCEL
BEGIN:VEVENT
ORGANIZER:mailto:bob@example.com
DTSTART;TZID=Pacific Standard Time:20260701T090000
DURATION:PT1H30M
SUMMARY;LANGUAGE=en-US:Standup
STATUS:CANCELLED
END:VEVENT
END:VCALENDAR
"""
let outlook = parse("""
From: Bob <bob@example.com>
Subject: Canceled: Standup
Content-Type: multipart/alternative; boundary="b"

--b
Content-Type: text/plain; charset="us-ascii"

Canceled.
--b
Content-Type: text/calendar; charset="utf-8"; method=CANCEL
Content-Transfer-Encoding: base64

\(Data(outlookICS.utf8).base64EncodedString(options: .lineLength76Characters))
--b--
""")
check(outlook.invite?.title, "Standup", "outlook: title with a parameter")
check(outlook.invite?.isCanceled, true, "outlook: canceled")
check(outlook.invite?.organizer, "bob@example.com", "outlook: organizer's address when no name")
check(outlook.invite?.start, utc(2026, 7, 1, 16), "outlook: Windows zone name (PDT)")
check(outlook.invite?.end, utc(2026, 7, 1, 17, 30), "outlook: end from DURATION")
check(outlook.attachments.count, 0, "outlook: nothing listed as an attachment")

// An all-day event; a broken .ics stays an ordinary attachment.
let allDay = CalendarFile.event(in: "BEGIN:VEVENT\nDTSTART;VALUE=DATE:20261224\nDTEND;VALUE=DATE:20261226\nSUMMARY:Holiday\nEND:VEVENT",
                                file: Attachment(id: 0, filename: "a.ics", mimeType: "text/calendar", data: Data()))
check(allDay?.isAllDay, true, "all day")
check(allDay?.when.isEmpty, false, "all day: has a when")
let broken = parse("""
Subject: x
Content-Type: multipart/mixed; boundary="m"

--m
Content-Type: text/plain

Hi
--m
Content-Type: text/calendar; name="x.ics"
Content-Disposition: attachment; filename="x.ics"

not a calendar
--m--
""")
check(broken.invite == nil, true, "broken: no invite")
check(broken.attachments.map(\.filename), ["x.ics"], "broken: the file stays an attachment")
print("when: \(google.invite?.when ?? "")")

if failures > 0 { print("\(failures) failed"); exit(1) }
print("all passed")
