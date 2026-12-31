import Foundation
import os

/// Vacation replies sent by Gmail or Outlook themselves, for accounts signed in with Google or
/// Microsoft: Settings ▸ Vacation sets the provider's own responder (Gmail's vacation
/// responder through the Gmail API, Outlook's automatic replies through Microsoft Graph), so
/// replies go out even when this Mac is off. The provider then follows its own rules: Gmail
/// answers each sender at most once every 4 days, Outlook once while it's on, and neither
/// takes the "days" setting (Outlook takes no subject either).
///
/// Where setting it fails (no sign-in, a sign-in from before this asked for the permission),
/// dumbmail answers from this Mac as before (Vacation.swift): `isWithProvider` is true only
/// after the provider took the current settings.
nonisolated enum ProviderVacation {
    enum Kind: Sendable {
        case gmail, outlook

        var name: String { self == .gmail ? "Gmail" : "Outlook" }
    }

    static func kind(for account: AccountSettings) -> Kind? {
        switch account.oauthProvider {
        case .google: return .gmail
        case .microsoft: return .outlook
        case nil: return nil
        }
    }

    // MARK: Who's answering

    private static func key(_ account: UUID) -> String { "vacationWithProvider.\(account.uuidString)" }

    /// The provider holds this account's current vacation settings (so this Mac doesn't answer).
    static func isWithProvider(_ account: UUID) -> Bool {
        UserDefaults.standard.bool(forKey: key(account))
    }

    static func setWithProvider(_ held: Bool, for account: UUID) {
        UserDefaults.standard.set(held, forKey: key(account))
    }

    // MARK: Setting and reading

    /// Gives the provider these settings (on or off). On success it answers, not this Mac.
    static func push(_ settings: Vacation.Settings, to account: AccountSettings) async throws {
        guard let kind = kind(for: account) else { return }
        setWithProvider(false, for: account.id)   // until it's taken
        switch kind {
        case .gmail: try await pushGmail(settings, account: account)
        case .outlook: try await pushOutlook(settings, account: account)
        }
        setWithProvider(true, for: account.id)
    }

    /// The provider's current settings (changed in Gmail's or Outlook's own settings, say),
    /// over `local` for what it doesn't keep (the days, and Outlook's subject).
    static func fetch(_ account: AccountSettings, over local: Vacation.Settings) async throws -> Vacation.Settings {
        switch kind(for: account) {
        case .gmail: return try await fetchGmail(account, over: local)
        case .outlook: return try await fetchOutlook(account, over: local)
        case nil: return local
        }
    }

    // MARK: Gmail (users.settings.vacation)

    static let gmailURL = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/settings/vacation")!

    struct GmailVacation: Codable {
        var enableAutoReply: Bool
        var responseSubject: String?
        var responseBodyPlainText: String?
        var responseBodyHtml: String?
        var restrictToContacts: Bool?
        var restrictToDomain: Bool?
        /// Milliseconds since 1970, as a string (int64 in JSON).
        var startTime: String?
        var endTime: String?
    }

    static func gmailBody(_ settings: Vacation.Settings, calendar: Calendar = .current) -> GmailVacation {
        let range = days(settings, calendar: calendar)
        return GmailVacation(
            enableAutoReply: settings.isOn,
            responseSubject: settings.subject,
            responseBodyPlainText: settings.message,
            responseBodyHtml: nil,
            restrictToContacts: false,
            restrictToDomain: false,
            startTime: milliseconds(range.start),
            endTime: range.end.map(milliseconds)
        )
    }

    static func pushGmail(_ settings: Vacation.Settings, account: AccountSettings) async throws {
        let body = try JSONEncoder().encode(gmailBody(settings))
        _ = try await call(.gmail, "PUT", gmailURL, body: body, account: account)
    }

    static func fetchGmail(_ account: AccountSettings, over local: Vacation.Settings) async throws -> Vacation.Settings {
        let data = try await call(.gmail, "GET", gmailURL, body: nil, account: account)
        let gmail = try JSONDecoder().decode(GmailVacation.self, from: data)
        var settings = local
        settings.isOn = gmail.enableAutoReply
        settings.subject = gmail.responseSubject ?? ""
        if let text = gmail.responseBodyPlainText, !text.isEmpty {
            settings.message = text
        } else if let html = gmail.responseBodyHtml, !html.isEmpty {
            settings.message = HTMLText.plainText(fromHTML: html)
        }
        if let start = gmail.startTime.flatMap(date(milliseconds:)) {
            settings.start = Calendar.current.startOfDay(for: start)
        }
        // Gmail's end is the moment after the last day; the last day is the one before it.
        settings.end = gmail.endTime.flatMap(date(milliseconds:)).map { Calendar.current.startOfDay(for: $0.addingTimeInterval(-1)) }
        return settings
    }

    // MARK: Outlook (Microsoft Graph mailboxSettings)

    static let outlookURL = URL(string: "https://graph.microsoft.com/v1.0/me/mailboxSettings")!
    static let outlookReadURL = URL(string: "https://graph.microsoft.com/v1.0/me/mailboxSettings/automaticRepliesSetting")!

    struct GraphTime: Codable {
        var dateTime: String
        var timeZone: String
    }

    struct OutlookReplies: Codable {
        /// "disabled", "alwaysEnabled", or "scheduled".
        var status: String
        var externalAudience: String?
        var internalReplyMessage: String?
        var externalReplyMessage: String?
        var scheduledStartDateTime: GraphTime?
        var scheduledEndDateTime: GraphTime?
    }

    struct OutlookPatch: Codable {
        var automaticRepliesSetting: OutlookReplies
    }

    /// Outlook takes the message as HTML; the plain text, escaped, one line per line.
    static func outlookHTML(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return "<html><body><div>" + escaped.replacingOccurrences(of: "\n", with: "<br>") + "</div></body></html>"
    }

    static func outlookBody(_ settings: Vacation.Settings, now: Date = .now, calendar: Calendar = .current) -> OutlookPatch {
        let message = outlookHTML(settings.message)
        let range = days(settings, calendar: calendar)
        var replies = OutlookReplies(status: "disabled", externalAudience: "all",
                                     internalReplyMessage: message, externalReplyMessage: message)
        if settings.isOn {
            if range.end == nil && range.start <= now {
                replies.status = "alwaysEnabled"
            } else {
                // Scheduled needs an end: with none, one far enough off to mean "until turned off".
                let end = range.end ?? calendar.date(byAdding: .year, value: 10, to: range.start) ?? range.start
                replies.status = "scheduled"
                replies.scheduledStartDateTime = graphTime(range.start)
                replies.scheduledEndDateTime = graphTime(end)
            }
        }
        return OutlookPatch(automaticRepliesSetting: replies)
    }

    static func pushOutlook(_ settings: Vacation.Settings, account: AccountSettings) async throws {
        let body = try JSONEncoder().encode(outlookBody(settings))
        _ = try await call(.outlook, "PATCH", outlookURL, body: body, account: account)
    }

    static func fetchOutlook(_ account: AccountSettings, over local: Vacation.Settings) async throws -> Vacation.Settings {
        let data = try await call(.outlook, "GET", outlookReadURL, body: nil, account: account)
        let replies = try JSONDecoder().decode(OutlookReplies.self, from: data)
        var settings = local
        settings.isOn = replies.status != "disabled"
        if let html = replies.externalReplyMessage ?? replies.internalReplyMessage, !html.isEmpty {
            settings.message = HTMLText.plainText(fromHTML: html).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if replies.status == "scheduled", let start = replies.scheduledStartDateTime.flatMap(date(graph:)) {
            settings.start = Calendar.current.startOfDay(for: start)
            let end = replies.scheduledEndDateTime.flatMap(date(graph:))
            // Ten years or more off is our "until turned off".
            if let end, end.timeIntervalSince(start) < 9 * 365 * 86_400 {
                settings.end = Calendar.current.startOfDay(for: end.addingTimeInterval(-1))
            } else {
                settings.end = nil
            }
        } else if replies.status == "alwaysEnabled" {
            settings.end = nil
        }
        return settings
    }

    // MARK: Calling

    /// One request with the account's token. A refusal of the token or the permission means
    /// the sign-in doesn't cover vacation replies: signing in again asks for it.
    static func call(_ kind: Kind, _ method: String, _ url: URL, body: Data?, account: AccountSettings) async throws -> Data {
        let scope = kind == .outlook ? OAuthProvider.graphMailboxSettingsScope : nil
        let token: String
        do {
            token = try await OAuthTokens.shared.accessToken(for: account, scope: scope)
        } catch let error as OAuthError {
            // Microsoft: a sign-in from before this asked for Graph can't get its token.
            if case .tokenRequestFailed = error { throw ProviderVacationError.permissionNeeded(kind) }
            throw error
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return data }
        // Only a 2xx is success; every other answer is thrown, so nothing is taken as allowed.
        AuthLog.log.error("\(url.host ?? "", privacy: .public) answered \(status) for the vacation responder")
        if status == 401 || status == 403 {
            if status == 401 { await OAuthTokens.shared.invalidate(account) }
            throw ProviderVacationError.permissionNeeded(kind)
        }
        throw ProviderVacationError.refused(kind, status: status, message: errorMessage(data))
    }

    /// Both answer errors as {"error": {"message": …}}.
    static func errorMessage(_ data: Data) -> String {
        struct Answer: Decodable {
            struct Inner: Decodable { var message: String? }
            var error: Inner?
        }
        return (try? JSONDecoder().decode(Answer.self, from: data))?.error?.message
            ?? String(decoding: data.prefix(300), as: UTF8.self)
    }

    // MARK: Dates

    /// The first moment of the start day, and the moment after the last day (if there is one).
    static func days(_ settings: Vacation.Settings, calendar: Calendar) -> (start: Date, end: Date?) {
        let start = calendar.startOfDay(for: settings.start)
        let end = settings.end.flatMap { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0)) }
        return (start, end)
    }

    static func milliseconds(_ date: Date) -> String {
        String(Int64((date.timeIntervalSince1970 * 1000).rounded()))
    }

    static func date(milliseconds: String) -> Date? {
        Int64(milliseconds).map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
    }

    /// Graph times: "2026-10-20T07:00:00" in UTC.
    static func graphTime(_ date: Date) -> GraphTime {
        GraphTime(dateTime: graphFormat.string(from: date), timeZone: "UTC")
    }

    static func date(graph: GraphTime) -> Date? {
        // Graph answers with fractions ("2026-10-20T07:00:00.0000000") and in the zone it was given.
        let trimmed = String(graph.dateTime.prefix(19))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.timeZone = TimeZone(identifier: graph.timeZone) ?? TimeZone(identifier: "UTC")
        return formatter.date(from: trimmed)
    }

    private static let graphFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()
}

nonisolated enum ProviderVacationError: Error, CustomStringConvertible {
    /// The sign-in doesn't allow setting vacation replies (it's from before dumbmail asked).
    case permissionNeeded(ProviderVacation.Kind)
    case refused(ProviderVacation.Kind, status: Int, message: String)

    var description: String {
        switch self {
        case .permissionNeeded(let kind):
            return String(localized: "\(kind.name) needs permission for vacation replies: use Sign In Again… in Settings ▸ Accounts.")
        case .refused(let kind, let status, let message):
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(localized: "\(kind.name) said no (\(status)): \(text)") + (text.hasSuffix(".") ? "" : ".")
        }
    }
}
