import Foundation

/// A search as typed in the toolbar field: words and phrases, plus Gmail-style operators.
///
/// - `word`, `"exact phrase"`: anywhere (sender, recipients, subject, text). Words match as
///   prefixes ("inv" finds "invoice"), so results appear as you type.
/// - `from:`, `to:`, `subject:` followed by a word or "phrase": only there. (`to:` covers Cc.)
/// - `-word`, `-from:someone`: leave those out.
/// - `has:attachment` (or `-has:attachment`)
/// - `is:unread`, `is:read`, `is:flagged` (or `-is:flagged`)
/// - `in:inbox`, `in:"sent mail"`: one folder, by its name or the last part of it.
/// - `label:receipts`, `label:"travel plans"` (or `-label:`): messages with that label.
/// - `before:2026-10-01`, `after:2026-09-15`: dates as year-month-day.
///
/// Anything else containing a colon (a web address, "re:") is an ordinary word.
nonisolated struct SearchQuery: Equatable, Sendable {
    enum Field: Equatable, Sendable {
        case anywhere, from, to, subject
    }

    struct Term: Equatable, Sendable {
        var field: Field
        var text: String
        var isPhrase: Bool
        var isExcluded: Bool
    }

    /// `label:name` (or `-label:name`).
    struct LabelTerm: Equatable, Sendable {
        var name: String
        var isExcluded: Bool
    }

    var terms: [Term] = []
    var hasAttachment: Bool?
    var isUnread: Bool?
    var isFlagged: Bool?
    var folder: String?
    var labels: [LabelTerm] = []
    /// Only messages dated before this moment (the start of the `before:` day).
    var before: Date?
    /// Only messages dated at or after this moment (the start of the day after `after:`).
    var after: Date?

    var isEmpty: Bool {
        terms.isEmpty && hasAttachment == nil && isUnread == nil && isFlagged == nil
            && folder == nil && labels.isEmpty && before == nil && after == nil
    }

    // MARK: - Reading what was typed

    static let operators: Set<String> = ["from", "to", "subject", "has", "is", "in", "label", "before", "after"]

    struct Token: Equatable {
        var key: String?
        var value: String
        /// In quotes, with the closing quote typed. (An unfinished quote is a phrase still being
        /// typed, so its last word matches as a prefix.)
        var isQuoted: Bool
        var isExcluded: Bool
    }

    /// Splits typed text into words, "quoted phrases", and key:value operators, each possibly
    /// preceded by "-".
    static func tokens(in text: String) -> [Token] {
        let characters = Array(text)
        var result: [Token] = []
        var i = 0
        while i < characters.count {
            if characters[i].isWhitespace {
                i += 1
                continue
            }
            var excluded = false
            if characters[i] == "-", i + 1 < characters.count, !characters[i + 1].isWhitespace {
                excluded = true
                i += 1
            }
            var key: String?
            var j = i
            while j < characters.count, characters[j].isLetter { j += 1 }
            if j > i, j < characters.count, characters[j] == ":" {
                let word = String(characters[i..<j]).lowercased()
                if operators.contains(word) {
                    key = word
                    i = j + 1
                }
            }
            var value = ""
            var quoted = false
            if i < characters.count, characters[i] == "\"" {
                i += 1
                while i < characters.count, characters[i] != "\"" {
                    value.append(characters[i])
                    i += 1
                }
                quoted = i < characters.count   // the closing quote is there
                i += 1
            } else {
                while i < characters.count, !characters[i].isWhitespace {
                    value.append(characters[i])
                    i += 1
                }
            }
            result.append(Token(key: key, value: value, isQuoted: quoted, isExcluded: excluded))
        }
        return result
    }

    static func parse(_ text: String, calendar: Calendar = .current) -> SearchQuery {
        var query = SearchQuery()
        for token in tokens(in: text) {
            let value = token.value
            let excluded = token.isExcluded
            if let key = token.key {
                switch key {
                case "from", "to", "subject":
                    // A bare "from:" while still typing adds nothing yet.
                    guard !value.isEmpty else { continue }
                    let field: Field = key == "from" ? .from : (key == "to" ? .to : .subject)
                    query.terms.append(Term(field: field, text: value, isPhrase: token.isQuoted, isExcluded: excluded))
                    continue
                case "has":
                    if ["attachment", "attachments"].contains(value.lowercased()) {
                        query.hasAttachment = !excluded
                        continue
                    }
                    if value.isEmpty { continue }
                case "is":
                    switch value.lowercased() {
                    case "unread":
                        query.isUnread = !excluded
                        continue
                    case "read":
                        query.isUnread = excluded
                        continue
                    case "flagged", "starred":
                        query.isFlagged = !excluded
                        continue
                    case "":
                        continue
                    default:
                        break
                    }
                case "in":
                    if value.isEmpty { continue }
                    if !excluded {
                        query.folder = value
                        continue
                    }
                case "label":
                    // A bare "label:" while still typing adds nothing yet.
                    guard !value.isEmpty else { continue }
                    query.labels.append(LabelTerm(name: value, isExcluded: excluded))
                    continue
                case "before", "after":
                    if value.isEmpty { continue }
                    if let day = parseDay(value, calendar: calendar) {
                        if key == "before" {
                            query.before = day
                        } else {
                            query.after = calendar.date(byAdding: .day, value: 1, to: day)
                        }
                        continue
                    }
                default:
                    break
                }
            }
            // An ordinary word or phrase, including an operator it didn't understand ("is:soon").
            let text = token.key.map { "\($0):\(value)" } ?? value
            guard hasWords(text) else { continue }
            query.terms.append(Term(field: .anywhere, text: text, isPhrase: token.isQuoted, isExcluded: excluded))
        }
        return query
    }

    /// "2026-10-01", "2026/10/1", and the like, as the start of that day.
    static func parseDay(_ text: String, calendar: Calendar) -> Date? {
        let parts = text.split(whereSeparator: { $0 == "-" || $0 == "/" }).map(String.init)
        guard parts.count == 3, parts[0].count == 4,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components),
              calendar.component(.day, from: date) == day else { return nil }   // no "Feb 31"
        return date
    }

    /// Whether there's anything to look for (not just punctuation).
    static func hasWords(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    // MARK: - Asking the cache

    enum SQLValue: Equatable, Sendable {
        case text(String)
        case double(Double)
        case int(Int64)
    }

    /// The SQL for this search and the values to bind, newest first. With the full-text index,
    /// words go through FTS5 (all values bound, never pasted into the SQL); without it, words
    /// match sender, recipients, and subject with LIKE. `labelKeys` gives the keys a `label:`
    /// name stands for on messages (its Gmail name and its keyword). With `serverMatches`, the
    /// messages listed in `temp.server_matches` count as matching the words too (the server
    /// found the words in text this Mac hasn't downloaded); everything else still applies.
    func sql(fullText: Bool, limit: Int, serverMatches: Bool = false,
             labelKeys: (String) -> [String] = { MailLabels.searchKeys(for: $0) }) -> (sql: String, values: [SQLValue]) {
        var clauses: [String] = []
        var values: [SQLValue] = []
        let usable = terms.filter { Self.hasWords($0.text) }

        if fullText {
            let included = usable.filter { !$0.isExcluded }
            if !included.isEmpty {
                clauses.append("m.rowid IN (SELECT rowid FROM search_index WHERE search_index MATCH ?)")
                values.append(.text(included.map(Self.ftsExpression).joined(separator: " AND ")))
            }
            for term in usable where term.isExcluded {
                clauses.append("m.rowid NOT IN (SELECT rowid FROM search_index WHERE search_index MATCH ?)")
                values.append(.text(Self.ftsExpression(term)))
            }
        } else {
            for term in usable {
                let columns: [String]
                switch term.field {
                case .anywhere: columns = ["m.sender", "m.sender_address", "m.recipients", "m.subject"]
                case .from: columns = ["m.sender", "m.sender_address"]
                case .to: columns = ["m.recipients"]
                case .subject: columns = ["m.subject"]
                }
                let match = "(" + columns.map { "coalesce(\($0), '') LIKE ? ESCAPE '\\'" }.joined(separator: " OR ") + ")"
                clauses.append(term.isExcluded ? "NOT " + match : match)
                values += Array(repeating: .text("%" + Self.escapeLike(term.text) + "%"), count: columns.count)
            }
        }
        if serverMatches, !clauses.isEmpty {
            clauses = ["((" + clauses.joined(separator: " AND ")
                       + ") OR (m.folder, m.uid) IN (SELECT folder, uid FROM temp.server_matches))"]
        }

        if let hasAttachment {
            clauses.append("coalesce(m.has_attachments, 0) = ?")
            values.append(.int(hasAttachment ? 1 : 0))
        }
        if let isUnread {
            clauses.append("m.is_seen = ?")
            values.append(.int(isUnread ? 0 : 1))
        }
        if let isFlagged {
            clauses.append("m.is_flagged = ?")
            values.append(.int(isFlagged ? 1 : 0))
        }
        if let folder {
            // The whole name ("INBOX") or its last part ("Sent Mail" in "[Gmail]/Sent Mail").
            clauses.append("(f.display_name = ? COLLATE NOCASE OR f.display_name LIKE ? ESCAPE '\\')")
            values += [.text(folder), .text("%/" + Self.escapeLike(folder))]
        }
        for label in labels {
            // Labels are kept one per line ("\nWork\nTravel\n"), so a whole line is looked for.
            let keys = labelKeys(label.name)
            guard !keys.isEmpty else { continue }
            let match = "(" + keys.map { _ in "lower(coalesce(m.labels, '')) LIKE ? ESCAPE '\\'" }.joined(separator: " OR ") + ")"
            clauses.append(label.isExcluded ? "NOT " + match : match)
            values += keys.map { .text("%\n" + Self.escapeLike($0.lowercased()) + "\n%") }
        }
        if let before {
            clauses.append("m.date < ?")
            values.append(.double(before.timeIntervalSince1970))
        }
        if let after {
            clauses.append("m.date >= ?")
            values.append(.double(after.timeIntervalSince1970))
        }

        var sql = SQL.searchSelect
        if !clauses.isEmpty {
            sql += " WHERE " + clauses.joined(separator: " AND ")
        }
        sql += " ORDER BY m.date DESC LIMIT ?"
        values.append(.int(Int64(limit)))
        return (sql, values)
    }

    /// One term in FTS5's query language: a quoted string (so nothing typed can be read as
    /// an FTS5 operator), a prefix match unless it's a quoted phrase, limited to a column if asked.
    static func ftsExpression(_ term: Term) -> String {
        let quoted = "\"" + term.text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        let phrase = term.isPhrase ? quoted : quoted + "*"
        switch term.field {
        case .anywhere: return phrase
        case .from: return "sender : " + phrase
        case .to: return "recipients : " + phrase
        case .subject: return "subject : " + phrase
        }
    }

    /// Makes %, _, and \ match themselves in a LIKE pattern.
    static func escapeLike(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
