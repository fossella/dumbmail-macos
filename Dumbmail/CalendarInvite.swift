import Foundation
import UniformTypeIdentifiers

/// A calendar invitation carried by a message (an iCalendar part, RFC 5545), read far enough
/// to show what, when, and where. The reader shows it as a card in place of the .ics file,
/// with a link that hands the file to the Mac's calendar app.
nonisolated struct CalendarInvite: Sendable {
    /// What the sender is doing with the event: REQUEST (an invitation or an update), CANCEL,
    /// PUBLISH (just sharing it), REPLY (someone's answer). Uppercased; "" if not given.
    var method: String = ""
    var title: String = ""
    var start: Date?
    var end: Date?
    /// A whole-day event (DTSTART;VALUE=DATE); `end` is then the day after the last day.
    var isAllDay = false
    var location: String = ""
    /// Who sent it: their name if the invitation gives one, else their address.
    var organizer: String = ""
    /// Whether it happens more than once (RRULE).
    var repeats = false
    /// The event's STATUS (CONFIRMED, TENTATIVE, CANCELLED), uppercased; "" if not given.
    var status: String = ""
    var isCanceled: Bool { method == "CANCEL" || status == "CANCELLED" }
    /// The iCalendar file itself, for opening in Calendar.
    var file: Attachment

    /// "Thu, Nov 12, 2026, 3:00 – 4:00 PM", or the days for a whole-day event.
    var when: String {
        guard let start else { return "" }
        if isAllDay {
            // DTEND is exclusive: a one-day event ends at the next midnight.
            let last = end.map { $0.addingTimeInterval(-1) } ?? start
            let style = Date.FormatStyle(date: .complete, time: .omitted)
            return Calendar.current.isDate(start, inSameDayAs: last)
                ? start.formatted(style)
                : (start..<max(last, start)).formatted(.interval.weekday().month().day().year())
        }
        guard let end, end > start else { return start.formatted(date: .complete, time: .shortened) }
        return (start..<end).formatted(.interval.weekday().month().day().year().hour().minute())
    }
}

nonisolated extension MessageParser {

    /// The message's calendar invitation, if it has one: the first text/calendar or
    /// application/ics part (or .ics file) with an event in it. Outlook sends it as an unnamed
    /// part beside the text; Google as both that and an "invite.ics" attachment.
    static func invitation(_ headers: [String: String], _ body: String) -> CalendarInvite? {
        let (type, params) = parseContentType(headers["content-type"])
        if type.hasPrefix("multipart/") {
            guard let boundary = params["boundary"] else { return nil }
            for part in splitMultipart(body, boundary: boundary) {
                let (partHeaders, partBody) = parseEntity(part)
                if let found = invitation(partHeaders, partBody) { return found }
            }
            return nil
        }
        let dispositionParams = parseContentType(headers["content-disposition"] ?? "inline").params
        let name = parameter("filename", in: dispositionParams) ?? parameter("name", in: params)
        guard isCalendar(type: type, filename: name) else { return nil }
        let data = decodeTransferEncoding(body, encoding: headers["content-transfer-encoding"])
        let text = decodeCharset(data, charset: params["charset"] ?? "utf-8")
        let file = Attachment(id: 0, filename: safeFilename(name ?? "invite.ics", mimeType: "text/calendar", number: 1),
                              mimeType: "text/calendar", data: data)
        return CalendarFile.event(in: text, file: file)
    }

    static func isCalendar(type: String, filename: String?) -> Bool {
        type == "text/calendar" || type == "application/ics"
            || (filename?.lowercased().hasSuffix(".ics") ?? false)
    }
}

/// Just enough iCalendar (RFC 5545) to read an invitation's first event.
nonisolated enum CalendarFile {

    static func event(in text: String, file: Attachment) -> CalendarInvite? {
        var invite = CalendarInvite(file: file)
        var inEvent = false
        var sawEvent = false
        for line in unfolded(text) {
            let (name, params, value) = split(line)
            switch name {
            case "BEGIN" where value.uppercased() == "VEVENT":
                if sawEvent { return invite }      // only the first event (later ones are exceptions)
                inEvent = true; sawEvent = true
            case "END" where value.uppercased() == "VEVENT":
                inEvent = false
            case "METHOD" where !inEvent:
                invite.method = value.uppercased()
            case "SUMMARY" where inEvent:
                invite.title = unescaped(value)
            case "LOCATION" where inEvent:
                invite.location = unescaped(value)
            case "STATUS" where inEvent:
                invite.status = value.uppercased()
            case "RRULE" where inEvent:
                invite.repeats = true
            case "ORGANIZER" where inEvent:
                let address = value.replacingOccurrences(of: "mailto:", with: "", options: [.caseInsensitive, .anchored])
                let name = (params["CN"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                invite.organizer = name.isEmpty ? address : name
            case "DTSTART" where inEvent:
                invite.isAllDay = params["VALUE"]?.uppercased() == "DATE" || value.count == 8
                invite.start = date(value, timeZone: params["TZID"])
            case "DTEND" where inEvent:
                invite.end = date(value, timeZone: params["TZID"])
            case "DURATION" where inEvent:
                if let start = invite.start, invite.end == nil, let seconds = duration(value) {
                    invite.end = start.addingTimeInterval(seconds)
                }
            default:
                break
            }
        }
        return sawEvent && invite.start != nil ? invite : nil
    }

    /// The content lines, with folded continuation lines (starting with a space or tab) joined back on.
    static func unfolded(_ text: String) -> [String] {
        var lines: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if let first = raw.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1] += raw.dropFirst()
            } else {
                lines.append(String(raw))
            }
        }
        return lines
    }

    /// `NAME;PARAM=x;PARAM="y:z":value` → ("NAME", [PARAM: x, …], "value"). Names and
    /// parameter names uppercased.
    static func split(_ line: String) -> (name: String, params: [String: String], value: String) {
        var inQuotes = false
        var colon: String.Index?
        for index in line.indices {
            if line[index] == "\"" { inQuotes.toggle() }
            if line[index] == ":" && !inQuotes { colon = index; break }
        }
        guard let colon else { return (line.uppercased(), [:], "") }
        let value = String(line[line.index(after: colon)...])
        var pieces = line[..<colon].split(separator: ";").map(String.init)
        let name = pieces.isEmpty ? "" : pieces.removeFirst().uppercased()
        var params: [String: String] = [:]
        for piece in pieces {
            guard let equals = piece.firstIndex(of: "=") else { continue }
            params[piece[..<equals].uppercased()] = piece[piece.index(after: equals)...]
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return (name, params, value)
    }

    /// TEXT values escape commas, semicolons, backslashes, and line breaks.
    static func unescaped(_ value: String) -> String {
        var result = ""
        var escaping = false
        for character in value {
            if escaping {
                result.append(character == "n" || character == "N" ? "\n" : character)
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                result.append(character)
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "20261112" (a day), "20261112T150000Z" (UTC), or "20261112T150000" in the TZID's zone
    /// (or the Mac's own when there's none, a "floating" time).
    static func date(_ value: String, timeZone tzid: String?) -> Date? {
        let digits = value.filter(\.isNumber)
        guard digits.count == 8 || digits.count == 14 else { return nil }
        let numbers = Array(digits).map { Int(String($0))! }
        func number(_ range: Range<Int>) -> Int { numbers[range].reduce(0) { $0 * 10 + $1 } }
        var components = DateComponents(year: number(0..<4), month: number(4..<6), day: number(6..<8))
        if digits.count == 14 {
            components.hour = number(8..<10); components.minute = number(10..<12); components.second = number(12..<14)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = value.hasSuffix("Z") ? TimeZone(identifier: "UTC")! : (tzid.flatMap(zone) ?? .current)
        return calendar.date(from: components)
    }

    /// A TZID as a time zone: usually an IANA name ("America/New_York", sometimes with a
    /// prefix like "/mozilla.org/…/"), but Outlook uses Windows names.
    static func zone(_ tzid: String) -> TimeZone? {
        if let zone = TimeZone(identifier: tzid) { return zone }
        if let windows = windowsZones[tzid], let zone = TimeZone(identifier: windows) { return zone }
        // "/citadel.org/20190914_1/Europe/London" and the like: try the last two parts.
        let parts = tzid.split(separator: "/")
        if parts.count >= 2, let zone = TimeZone(identifier: parts.suffix(2).joined(separator: "/")) { return zone }
        return nil
    }

    /// The Windows time zone names Outlook and Exchange invitations use most.
    static let windowsZones: [String: String] = [
        "Eastern Standard Time": "America/New_York",
        "Central Standard Time": "America/Chicago",
        "Mountain Standard Time": "America/Denver",
        "US Mountain Standard Time": "America/Phoenix",
        "Pacific Standard Time": "America/Los_Angeles",
        "Alaskan Standard Time": "America/Anchorage",
        "Hawaiian Standard Time": "Pacific/Honolulu",
        "Atlantic Standard Time": "America/Halifax",
        "Newfoundland Standard Time": "America/St_Johns",
        "Canada Central Standard Time": "America/Regina",
        "Mexico Standard Time": "America/Mexico_City",
        "SA Pacific Standard Time": "America/Bogota",
        "E. South America Standard Time": "America/Sao_Paulo",
        "Argentina Standard Time": "America/Argentina/Buenos_Aires",
        "UTC": "UTC",
        "GMT Standard Time": "Europe/London",
        "Greenwich Standard Time": "Atlantic/Reykjavik",
        "W. Europe Standard Time": "Europe/Berlin",
        "Romance Standard Time": "Europe/Paris",
        "Central Europe Standard Time": "Europe/Budapest",
        "Central European Standard Time": "Europe/Warsaw",
        "E. Europe Standard Time": "Europe/Chisinau",
        "FLE Standard Time": "Europe/Kiev",
        "GTB Standard Time": "Europe/Bucharest",
        "Israel Standard Time": "Asia/Jerusalem",
        "Russian Standard Time": "Europe/Moscow",
        "South Africa Standard Time": "Africa/Johannesburg",
        "Arabian Standard Time": "Asia/Dubai",
        "India Standard Time": "Asia/Kolkata",
        "SE Asia Standard Time": "Asia/Bangkok",
        "China Standard Time": "Asia/Shanghai",
        "Singapore Standard Time": "Asia/Singapore",
        "Taipei Standard Time": "Asia/Taipei",
        "Tokyo Standard Time": "Asia/Tokyo",
        "Korea Standard Time": "Asia/Seoul",
        "AUS Eastern Standard Time": "Australia/Sydney",
        "E. Australia Standard Time": "Australia/Brisbane",
        "Cen. Australia Standard Time": "Australia/Adelaide",
        "W. Australia Standard Time": "Australia/Perth",
        "New Zealand Standard Time": "Pacific/Auckland",
    ]

    /// "PT1H30M", "P1D", "P2W" → seconds.
    static func duration(_ value: String) -> TimeInterval? {
        var total: TimeInterval = 0
        var number = ""
        var sign: TimeInterval = 1
        for character in value.uppercased() {
            switch character {
            case "-": sign = -1
            case "+", "P", "T": break
            case _ where character.isNumber: number.append(character)
            default:
                guard let amount = Double(number) else { return nil }
                switch character {
                case "W": total += amount * 604_800
                case "D": total += amount * 86_400
                case "H": total += amount * 3_600
                case "M": total += amount * 60
                case "S": total += amount
                default: return nil
                }
                number = ""
            }
        }
        return sign * total
    }
}
