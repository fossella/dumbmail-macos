import Foundation
import CryptoKit

/// Back Up Everything (Pass 14, step 7): one folder holding all of dumbmail's data in open
/// formats, readable without dumbmail: mail as mbox, contacts as vCard, keys ASCII-armored,
/// everything else JSON, and a README saying what each file is. This file is the format (Foundation
/// only, so tests can build it alone); BackupRunner.swift writes it, BackupWindow.swift asks.
///
///     dumbmail Backup 2026-10-26 1432/
///       README.txt
///       backup.json                    what's here, when, from which version
///       preferences.json               every setting: accounts (no passwords), identities,
///                                      rules, labels, bundles, groups, saved searches, …
///       address-book.vcf               your own address book
///       scheduled/<id>.json            Send Later messages waiting to go
///       keys/                          PGP public keys (yours and others'), S/MIME
///                                      certificates learned; private keys only if chosen
///       accounts/<address>/
///         learned.json                 junk learning and senders, lists left, snoozes,
///                                      suggestions, how messages were seen, …
///         google-or-outlook-contacts.vcf
///         mail/<folder>.mbox           one per folder
///
/// Automatic backups (AutoBackup.swift) split the mail by month instead, so a month that hasn't
/// changed can be shared with the backup before (see "Month by month" below):
///
///         mail/<folder>/2026-10.mbox
///
/// and, sealed with a passphrase, are a folder of encrypted pieces rather than one archive:
///
///     dumbmail Backup 2026-11-04 0300/
///       README.txt                     how to open it (no names in it)
///       backup.tar.gpg                 all of the above but the mail; its README lists the mail
///       mail/0001-0042.mbox.gpg        one folder's month each
nonisolated enum Backup {
    /// Bumped when the layout changes in a way Restore must know about.
    static let formatVersion = 1

    /// What the backup takes from each account's cache (BackupRunner, `MailStore.tableRows`).
    /// The message lists and downloaded text aren't here: the mbox files are the mail.
    static let learnedTables = ["correspondents", "read_to_end", "junk_tokens", "junk_trained", "junk_senders",
                                "view_choices", "unsubscribed", "snoozes", "provider_contacts"]

    /// How much mail goes in.
    enum MailChoice: String, Codable, CaseIterable, Identifiable, Sendable {
        /// Every message on the server (downloaded for the backup where it isn't here).
        case everything
        /// Only what's downloaded to this Mac.
        case here
        /// No mail: settings, contacts, and what's been learned.
        case none
        var id: String { rawValue }
    }

    /// backup.json.
    struct Manifest: Codable, Equatable, Sendable {
        var format = Backup.formatVersion
        var created: Date
        var appVersion: String
        var mail: MailChoice
        var includesPrivateKeys: Bool
        var accounts: [AccountEntry]
        /// Anything that couldn't be backed up ("Couldn't reach imap.example.com: …").
        var problems: [String] = []
        /// Sealed with a passphrase (7c), and how many S/MIME identities went in with it. Nil in
        /// backups made before.
        var encrypted: Bool? = nil
        var smimeIdentities: Int? = nil
        /// Mail split by month (an automatic backup).
        var isMonthly: Bool { accounts.contains { $0.mailFiles.contains { $0.month != nil } } }
        /// The mail is sealed month by month beside backup.tar.gpg (an encrypted automatic
        /// backup), its paths relative to that folder. Nil in other backups.
        var sealedMail: Bool? = nil

        struct AccountEntry: Codable, Equatable, Sendable {
            var id: UUID
            var address: String
            /// Its folder under accounts/.
            var folder: String
            /// mail/ file → the server's folder name, and how many messages went in.
            var mailFiles: [MailFile] = []
        }

        struct MailFile: Codable, Equatable, Sendable {
            var path: String
            var serverFolder: String
            var messages: Int
            /// Automatic backups: the month ("2026-10"), what was in it (`fingerprint`), and the
            /// folder's name as shown (the sealed pieces' names don't say).
            var month: String? = nil
            var fingerprint: String? = nil
            var title: String? = nil
        }
    }

    // MARK: - Names

    /// "dumbmail Backup 2026-10-26 1432".
    static func folderName(at date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "dumbmail Backup %04d-%02d-%02d %02d%02d",
                      parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
    }

    /// One part of a path, safe on any disk: no slashes or colons, no leading dot, not empty,
    /// not too long.
    static func safeName(_ name: String) -> String {
        var cleaned = String(name.map { "/:\\\0".contains($0) || $0.isNewline ? "-" : $0 })
            .trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.isEmpty { cleaned = "Untitled" }
        return String(cleaned.prefix(120))
    }

    /// A folder's mbox path under mail/, keeping its place in the hierarchy ("Work/2024" →
    /// "Work/2024.mbox"), each part made safe.
    static func mailPath(for displayName: String) -> String {
        let parts = displayName.split(separator: "/", omittingEmptySubsequences: true).map { safeName(String($0)) }
        return (parts.isEmpty ? ["Untitled"] : parts).joined(separator: "/") + ".mbox"
    }

    /// Paths made unique ("Inbox.mbox", "Inbox 2.mbox"), case-insensitively, since most Mac
    /// disks don't tell "INBOX" from "Inbox".
    static func uniquePaths(_ paths: [String]) -> [String] {
        var used: Set<String> = []
        return paths.map { path in
            var candidate = path
            var number = 2
            let base = path.hasSuffix(".mbox") ? String(path.dropLast(5)) : path
            let ext = path.hasSuffix(".mbox") ? ".mbox" : ""
            while used.contains(candidate.lowercased()) {
                candidate = "\(base) \(number)\(ext)"
                number += 1
            }
            used.insert(candidate.lowercased())
            return candidate
        }
    }

    // MARK: - Month by month (automatic backups)

    /// "2026-10", the month of the server's date for a message (INTERNALDATE), in UTC so a
    /// trip to another time zone doesn't move mail between months; "undated" without one.
    static func month(of date: Date?) -> String {
        guard let date else { return "undated" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    /// Messages grouped by month, oldest first (undated ones last), UIDs in order.
    static func byMonth(_ messages: [(uid: UInt32, date: Date?)]) -> [(month: String, uids: [UInt32])] {
        var months: [String: [UInt32]] = [:]
        for message in messages { months[month(of: message.date), default: []].append(message.uid) }
        return months.keys.sorted().map { ($0, months[$0]!.sorted()) }
    }

    /// What a month holds. IMAP never changes a message, so the same UIDs under the same
    /// UIDVALIDITY are the same mail, byte for byte.
    static func fingerprint(uidValidity: Int64?, uids: [UInt32]) -> String {
        let text = "\(uidValidity.map(String.init) ?? "-"):" + uids.map(String.init).joined(separator: ",")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// A month's mbox in a plain backup, under the folder's own path ("Work/2024.mbox" →
    /// "Work/2024/2026-10.mbox").
    static func monthPath(folderPath: String, month: String) -> String {
        (folderPath.hasSuffix(".mbox") ? String(folderPath.dropLast(5)) : folderPath) + "/" + month + ".mbox"
    }

    /// A sealed month's name, saying nothing about what's in it: the folder's number in the
    /// backup and the month's number in the folder.
    static func sealedMonthPath(folder: Int, month: Int) -> String {
        String(format: "mail/%04d-%04d.mbox.gpg", folder, month)
    }

    /// The months the last automatic backup holds, kept on this Mac (a sealed backup can't be
    /// read without the passphrase), so the next one knows which it can share.
    struct MonthIndex: Codable, Equatable, Sendable {
        /// That backup's name in the backup folder.
        var backup: String
        var sealed: Bool
        var months: [String: Entry] = [:]

        struct Entry: Codable, Equatable, Sendable {
            var fingerprint: String
            /// Inside that backup.
            var path: String
            var size: Int64
        }

        static func key(account: UUID, serverFolder: String, month: String) -> String {
            account.uuidString + "\n" + serverFolder + "\n" + month
        }

        /// The earlier copy of a month, if `previous` is the backup this describes, it was
        /// sealed (or not) the same way, and the month held the same mail then.
        func reusable(_ key: String, fingerprint: String, previous: String?, sealed: Bool) -> Entry? {
            guard previous == backup, sealed == self.sealed, let entry = months[key], entry.fingerprint == fingerprint
            else { return nil }
            return entry
        }
    }

    // MARK: - Preferences

    /// Preferences left out: the system's and window positions, which belong to this Mac.
    static func keepsPreference(_ key: String) -> Bool {
        let systemPrefixes = ["NS", "Apple", "com.apple.", "WebKit", "MSApp", "_"]
        return !systemPrefixes.contains { key.hasPrefix($0) }
    }

    /// Preferences as JSON anyone can read: plain values as they are, a setting kept as JSON
    /// data (most of dumbmail's) as that JSON under "$json", other data as base64 under
    /// "$data", dates under "$date". Keys sorted.
    static func encodePreferences(_ domain: [String: Any]) -> Data {
        var out: [String: Any] = [:]
        for (key, value) in domain where keepsPreference(key) {
            if let encoded = encodeValue(value) { out[key] = encoded }
        }
        return (try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
    }

    /// preferences.json back into values for UserDefaults.
    static func decodePreferences(_ data: Data) -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: Any] = [:]
        for (key, value) in object where keepsPreference(key) {
            if let decoded = decodeValue(value) { out[key] = decoded }
        }
        return out
    }

    private static let isoDates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private static func encodeValue(_ value: Any) -> Any? {
        switch value {
        case let data as Data:
            if let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
               !(json is NSNull) {
                return ["$json": json]
            }
            return ["$data": data.base64EncodedString()]
        case let date as Date:
            return ["$date": isoDates.format(date)]
        case let number as NSNumber:
            // A Bool stays a Bool (true / false in the JSON).
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? number.boolValue as Any : number
        case let string as String:
            return string
        case let array as [Any]:
            return array.compactMap { encodeValue($0) }
        case let dictionary as [String: Any]:
            var out: [String: Any] = [:]
            for (key, inner) in dictionary { if let encoded = encodeValue(inner) { out[key] = encoded } }
            return out
        default:
            return nil
        }
    }

    private static func decodeValue(_ value: Any) -> Any? {
        switch value {
        case let dictionary as [String: Any]:
            if dictionary.count == 1, let json = dictionary["$json"] {
                return try? JSONSerialization.data(withJSONObject: json, options: [.fragmentsAllowed, .sortedKeys])
            }
            if dictionary.count == 1, let base64 = dictionary["$data"] as? String { return Data(base64Encoded: base64) }
            if dictionary.count == 1, let text = dictionary["$date"] as? String { return try? isoDates.parse(text) }
            var out: [String: Any] = [:]
            for (key, inner) in dictionary { if let decoded = decodeValue(inner) { out[key] = decoded } }
            return out
        case let array as [Any]:
            return array.compactMap { decodeValue($0) }
        case is NSNull:
            return nil
        default:
            return value
        }
    }

    // MARK: - Restoring

    /// Never set by Restore: the cache's encryption (its key is in this Mac's Keychain), your
    /// PGP keys' list (rebuilt from the private keys, which go in the Keychain), and which
    /// account was on screen.
    static let notRestored: Set<String> = ["encryptCache", "pgpOwnKeys", "currentAccountID"]
    /// Your address book, groups, and forgotten suggestions: a choice of their own.
    static let addressKeys: Set<String> = ["privateContacts", "nicknames", "forgottenAddresses"]
    /// Lists kept as JSON, merged rather than replaced, so nothing made here since is lost.
    static let mergedKeys: Set<String> = ["accounts", "privateContacts", "nicknames", "forgottenAddresses"]

    /// What Restore sets in preferences: the backup's settings (all but the address book's
    /// when `settings`; the address book's when `addresses`), lists in `mergedKeys` merged
    /// with what's here.
    static func preferencesToRestore(backup: [String: Any], current: [String: Any],
                                     settings: Bool, addresses: Bool) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in backup where !notRestored.contains(key) {
            let isAddress = addressKeys.contains(key)
            guard isAddress ? addresses : settings else { continue }
            if mergedKeys.contains(key), let incoming = value as? Data, let here = current[key] as? Data {
                out[key] = merged(here: here, backup: incoming, sameAccount: key == "accounts")
            } else {
                out[key] = value
            }
        }
        return out
    }

    /// Two JSON lists made one. Objects with an "id": the backup's in its order, then those
    /// only here (an account here for the same server and user as one in the backup is that
    /// account, so it goes). Strings: both, once each. Anything else: the backup's.
    static func merged(here: Data, backup: Data, sameAccount: Bool) -> Data {
        let mine = try? JSONSerialization.jsonObject(with: here)
        let theirs = try? JSONSerialization.jsonObject(with: backup)
        if let mine = mine as? [[String: Any]], let theirs = theirs as? [[String: Any]] {
            func id(_ item: [String: Any]) -> String? { item["id"] as? String }
            func server(_ item: [String: Any]) -> String? {
                guard sameAccount, let host = item["imapHost"] as? String else { return nil }
                return host.lowercased() + "\n" + ((item["username"] as? String) ?? "").lowercased()
            }
            let ids = Set(theirs.compactMap(id))
            let servers = Set(theirs.compactMap(server))
            let kept = mine.filter { item in
                !(id(item).map(ids.contains) ?? false) && !(server(item).map(servers.contains) ?? false)
            }
            return (try? JSONSerialization.data(withJSONObject: theirs + kept, options: [.sortedKeys])) ?? backup
        }
        if let mine = mine as? [String], let theirs = theirs as? [String] {
            var seen: Set<String> = []
            let both = (theirs + mine).filter { seen.insert($0.lowercased()).inserted }
            return (try? JSONSerialization.data(withJSONObject: both)) ?? backup
        }
        return backup
    }

    /// The private keys in an .asc file (several blocks, one after another).
    static func armoredBlocks(_ text: String, kind: String = "PGP PRIVATE KEY BLOCK") -> [String] {
        let begin = "-----BEGIN \(kind)-----", end = "-----END \(kind)-----"
        var blocks: [String] = []
        var rest = Substring(text)
        while let start = rest.range(of: begin), let stop = rest.range(of: end, range: start.upperBound..<rest.endIndex) {
            blocks.append(String(rest[start.lowerBound..<stop.upperBound]) + "\n")
            rest = rest[stop.upperBound...]
        }
        return blocks
    }

    // MARK: - vCard

    /// One vCard 3.0 (what Contacts, Google, and Outlook import): a name, email addresses, notes.
    static func vCard(name: String, addresses: [String], notes: String = "") -> String {
        var lines = ["BEGIN:VCARD", "VERSION:3.0"]
        let shown = name.isEmpty ? (addresses.first ?? "") : name
        lines.append("FN:" + escapeVCard(shown))
        lines.append("N:" + structuredName(name))
        for address in addresses { lines.append("EMAIL;TYPE=INTERNET:" + escapeVCard(address)) }
        if !notes.isEmpty { lines.append("NOTE:" + escapeVCard(notes)) }
        lines.append("END:VCARD")
        return lines.map(foldVCard).joined(separator: "\r\n") + "\r\n"
    }

    /// "Ann Lee" → "Lee;Ann;;;"; "Lee, Ann" the same; one word is the family name.
    static func structuredName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return ";;;;" }
        if let comma = trimmed.firstIndex(of: ",") {
            let family = trimmed[..<comma].trimmingCharacters(in: .whitespaces)
            let given = trimmed[trimmed.index(after: comma)...].trimmingCharacters(in: .whitespaces)
            return escapeVCard(family) + ";" + escapeVCard(given) + ";;;"
        }
        let words = trimmed.split(separator: " ").map(String.init)
        guard words.count > 1, let family = words.last else { return escapeVCard(trimmed) + ";;;;" }
        return escapeVCard(family) + ";" + escapeVCard(words.dropLast().joined(separator: " ")) + ";;;"
    }

    static func escapeVCard(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: ";", with: "\\;")
    }

    /// Lines longer than 75 bytes go on in continuation lines starting with a space (RFC 6350),
    /// never splitting a character.
    static func foldVCard(_ line: String) -> String {
        guard line.utf8.count > 75 else { return line }
        var pieces: [String] = []
        var current = ""
        var limit = 75
        for character in line {
            if current.utf8.count + String(character).utf8.count > limit {
                pieces.append(current)
                current = ""
                limit = 74   // the leading space counts
            }
            current.append(character)
        }
        pieces.append(current)
        return pieces.joined(separator: "\r\n ")
    }

    // MARK: - README

    private static func mailLines(_ manifest: Manifest) -> String {
        if manifest.sealedMail == true {
            return """
                mail           Beside the backup.tar.gpg this came out of, in its mail folder:
                               one file per folder and month, each locked with the same
                               passphrase (gpg --decrypt 0001-0001.mbox.gpg > 0001-0001.mbox).
                               Which is which is listed at the end.
            """
        }
        if manifest.isMonthly {
            return """
                mail/          One mbox file per folder and month (the "mboxrd" kind), as
                               mail/Inbox/2026-10.mbox. Apple Mail (File > Import Mailboxes),
                               Thunderbird, and mutt read them.
            """
        }
        return """
            mail/          One mbox file per folder (the "mboxrd" kind). Apple Mail
                           (File > Import Mailboxes), Thunderbird, and mutt read them.
        """
    }

    /// An encrypted automatic backup's README.txt, outside the archive, so it names nothing.
    static func sealedReadme(_ manifest: Manifest) -> String {
        let date = manifest.created.formatted(date: .long, time: .shortened)
        return """
        dumbmail backup, locked with a passphrase
        =========================================

        Made \(date) by dumbmail \(manifest.appVersion). To bring it back, use File > Restore
        from Backup... in dumbmail and choose this folder.

        backup.tar.gpg
            Settings, contacts, keys, and what dumbmail learned: everything but the mail. Its
            README.txt says what each file is. Without dumbmail:
                gpg --decrypt backup.tar.gpg | tar -x

        mail/
            The mail, one file per folder and month, each locked with the same passphrase:
                gpg --decrypt mail/0001-0001.mbox.gpg > 0001-0001.mbox
            gives an mbox file Apple Mail, Thunderbird, and mutt read. The README.txt inside
            backup.tar.gpg lists which file is which folder and month.

        A month that hadn't changed since the backup before is shared with it (on disks that
        allow it), so each backup takes little more space than the mail that changed. Deleting
        one backup never affects another.

        """
    }

    static func readme(_ manifest: Manifest) -> String {
        let date = manifest.created.formatted(date: .long, time: .shortened)
        let mail: String
        switch manifest.mail {
        case .everything: mail = "every message on the server in each folder (Trash and Junk left out; on Gmail, All Mail, which holds every message once)"
        case .here: mail = "the messages that were downloaded to this Mac (Trash and Junk left out; on Gmail, All Mail)"
        case .none: mail = "no mail (settings, contacts, and what dumbmail had learned only)"
        }
        let monthNote = manifest.isMonthly ? """


            The mail is split by month. A month that hadn't changed since the backup before is
            shared with it (on disks that allow it); deleting one backup never affects another.
            """ : ""
        var text = """
        dumbmail backup
        ===============

        Made \(date) by dumbmail \(manifest.appVersion). Everything here is in an open format, so you
        can read it without dumbmail. To bring it back, use File > Restore from Backup... in dumbmail.

        Mail: \(mail).\(monthNote)

        What each file is
        -----------------

        backup.json
            What this backup holds: when it was made, which accounts, which folder each
            mail file came from and how many messages it has.

        preferences.json
            Every dumbmail setting, as JSON: accounts (servers and user names; no passwords),
            identities and signatures, rules, labels, bundles and the senders you sorted into
            them, groups (short names for addresses), saved searches, trusted image senders,
            office hours, Snooze, Cleaner and vacation settings, canned responses, PGP public keys
            from others, and so on. A setting dumbmail keeps as JSON appears under "$json".

        address-book.vcf
            Your own address book (people you added in Window > Address Book), as vCards.
            Contacts, Google Contacts, and Outlook import it.

        scheduled/
            Messages waiting for Send Later, one JSON file each (recipients, subject, text,
            attachments in base64). Each also waits as a draft in its account's Drafts folder.

        keys/
            PGP public keys (yours and other people's), ASCII-armored; S/MIME certificates
            learned from signed mail (PEM).
        """
        if manifest.includesPrivateKeys && manifest.encrypted == true {
            text += """

            your-pgp-private-keys.asc holds your PGP private keys. This folder came out of an
            archive locked with your passphrase; opened like this, the keys aren't protected:
            anyone with this folder can read your encrypted mail and sign as you. Delete it when
            you're done with it.
        """
            if let count = manifest.smimeIdentities, count > 0 {
                text += """

                your-smime-identities.p12 holds \(count) S/MIME certificate\(count == 1 ? "" : "s") with
                private keys, locked with the backup's passphrase. Keychain Access imports it.
            """
            }
        } else {
            text += manifest.includesPrivateKeys ? """

            your-pgp-private-keys.asc holds your PGP private keys, unprotected: anyone with
            this file can read your encrypted mail and sign as you. Keep it safe, or delete it.
            (S/MIME private keys go in only with a passphrase; otherwise they stay in your Keychain.)
        """ : """

            Private keys were left out. (Your S/MIME private keys are in your Keychain; tick
            "Include my private keys" when backing up to keep your PGP ones too, and with a
            passphrase your S/MIME ones.)
        """
        }
        text += """


        accounts/<address>/
            learned.json   What dumbmail learned in this account: the junk filter's word
                           counts and the messages it was taught with, senders marked Junk or
                           Not Junk, mailing lists you left, snoozed messages, the people you
                           write to (for address suggestions), which messages you chose to see as
                           HTML or with images, which you read to the end.
            *-contacts.vcf Contacts downloaded from Google or Outlook for this account.
        \(mailLines(manifest))

        Not included
        ------------

        Passwords and sign-ins (you sign in again after restoring), and dumbmail's copy of
        your mail on this Mac (it downloads again from the server).
        """
        if manifest.sealedMail == true {
            text += "\n\nWhich mail file is which\n------------------------\n\n"
            for account in manifest.accounts {
                for file in account.mailFiles {
                    let folder = file.title ?? file.serverFolder
                    text += "\(file.path)  \(account.address): \(folder), \(file.month ?? "?"), \(file.messages) message\(file.messages == 1 ? "" : "s")\n"
                }
            }
        }
        if !manifest.problems.isEmpty {
            text += "\n\nProblems while backing up\n-------------------------\n\n"
                + manifest.problems.map { "- " + $0 }.joined(separator: "\n") + "\n"
        }
        return text + "\n"
    }
}
