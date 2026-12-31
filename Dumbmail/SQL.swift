import Foundation
import SQLCipher   // SQLite with encryption (Settings ▸ Privacy); without a key, plain SQLite

/// Every SQL statement the cache uses, in one place.
nonisolated enum SQL {
    static let schema = """
        CREATE TABLE IF NOT EXISTS folders (
            name BLOB PRIMARY KEY,
            display_name TEXT NOT NULL,
            uid_validity INTEGER,
            highest_uid INTEGER NOT NULL DEFAULT 0,
            listed INTEGER NOT NULL DEFAULT 1,
            server_count INTEGER,
            kept_since REAL
        );
        CREATE TABLE IF NOT EXISTS messages (
            folder BLOB NOT NULL,
            uid INTEGER NOT NULL,
            sender TEXT NOT NULL,
            subject TEXT NOT NULL,
            date REAL,
            is_seen INTEGER NOT NULL,
            is_flagged INTEGER NOT NULL,
            has_attachments INTEGER,
            has_invite INTEGER,
            size INTEGER,
            sender_address TEXT,
            recipients TEXT,
            message_id TEXT,
            thread_parents TEXT,
            labels TEXT,
            signals INTEGER,
            server_thread TEXT,
            spotlight INTEGER,
            body_trimmed INTEGER,
            held_until REAL,
            PRIMARY KEY (folder, uid)
        );
        CREATE TABLE IF NOT EXISTS bodies (
            folder BLOB NOT NULL,
            uid INTEGER NOT NULL,
            raw BLOB NOT NULL,
            stored_at REAL,
            PRIMARY KEY (folder, uid)
        );
        CREATE TRIGGER IF NOT EXISTS messages_take_bodies AFTER DELETE ON messages BEGIN
            DELETE FROM bodies WHERE folder = old.folder AND uid = old.uid;
        END;
        CREATE TABLE IF NOT EXISTS read_to_end (
            message_id TEXT PRIMARY KEY
        );
        CREATE TABLE IF NOT EXISTS correspondents (
            address TEXT PRIMARY KEY,
            name TEXT NOT NULL DEFAULT '',
            sent_count INTEGER NOT NULL DEFAULT 0,
            received_count INTEGER NOT NULL DEFAULT 0,
            last_used REAL NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS meta (
            key TEXT PRIMARY KEY,
            value TEXT
        );
        CREATE TABLE IF NOT EXISTS junk_tokens (
            token TEXT PRIMARY KEY,
            junk INTEGER NOT NULL DEFAULT 0,
            good INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS junk_trained (
            key TEXT PRIMARY KEY,
            is_junk INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS junk_senders (
            address TEXT PRIMARY KEY,
            is_junk INTEGER NOT NULL,
            marked_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS view_choices (
            message_key TEXT PRIMARY KEY,
            html INTEGER,
            images INTEGER NOT NULL DEFAULT 0,
            chosen_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS unsubscribed (
            list_key TEXT PRIMARY KEY,
            list_name TEXT NOT NULL,
            sender_address TEXT NOT NULL,
            method TEXT NOT NULL,
            unsubscribed_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS snoozes (
            folder BLOB NOT NULL,
            folder_name TEXT NOT NULL,
            uid INTEGER NOT NULL,
            return_folder BLOB NOT NULL,
            return_name TEXT NOT NULL,
            wake_at REAL NOT NULL,
            snoozed_at REAL NOT NULL,
            on_server INTEGER NOT NULL,
            message_id TEXT NOT NULL DEFAULT '',
            subject TEXT NOT NULL DEFAULT '',
            sender TEXT NOT NULL DEFAULT '',
            batch TEXT NOT NULL DEFAULT ''
        );
        CREATE INDEX IF NOT EXISTS snoozes_by_message ON snoozes (folder, uid);
        CREATE TABLE IF NOT EXISTS provider_contacts (
            address TEXT PRIMARY KEY,
            name TEXT NOT NULL DEFAULT '',
            saved INTEGER NOT NULL DEFAULT 1,
            person TEXT NOT NULL DEFAULT ''
        );
        """

    /// Caches made by earlier versions lack the newer columns of `messages`; opening one adds
    /// them (see `addMissingColumns`).
    ///
    /// Downloaded messages used to be kept in `messages.raw`. A message's whole source in the
    /// middle of its row meant reading any later column (labels, signals, ...) paged through it,
    /// so listing a folder with much downloaded mail took seconds. They live in `bodies` now;
    /// opening an older cache moves them there and drops the column, once.
    static let moveBodies = """
        BEGIN;
        INSERT OR IGNORE INTO bodies (folder, uid, raw) SELECT folder, uid, raw FROM messages WHERE raw IS NOT NULL;
        ALTER TABLE messages DROP COLUMN raw;
        COMMIT;
        """
    static let messageColumns =
        "PRAGMA table_info(messages)"
    static let addHasAttachmentsColumn =
        "ALTER TABLE messages ADD COLUMN has_attachments INTEGER"
    /// Whether a message carries a calendar invitation; NULL until the server's been asked.
    static let addHasInviteColumn =
        "ALTER TABLE messages ADD COLUMN has_invite INTEGER"
    static let addSizeColumn =
        "ALTER TABLE messages ADD COLUMN size INTEGER"
    static let addSenderAddressColumn =
        "ALTER TABLE messages ADD COLUMN sender_address TEXT"
    static let addRecipientsColumn =
        "ALTER TABLE messages ADD COLUMN recipients TEXT"
    static let addMessageIDColumn =
        "ALTER TABLE messages ADD COLUMN message_id TEXT"
    static let addThreadParentsColumn =
        "ALTER TABLE messages ADD COLUMN thread_parents TEXT"
    static let addLabelsColumn =
        "ALTER TABLE messages ADD COLUMN labels TEXT"
    /// A message's labels (MailLabel.swift): one per line with a line break at each end
    /// ("\nWork\nTravel\n"), or NULL for none. Gmail label names on Gmail, keywords elsewhere.
    static let setLabels =
        "UPDATE messages SET labels = ? WHERE folder = ? AND uid = ?"
    static let addServerThreadColumn =
        "ALTER TABLE messages ADD COLUMN server_thread TEXT"
    static let addSpotlightColumn =
        "ALTER TABLE messages ADD COLUMN spotlight INTEGER"
    static let addBodyTrimmedColumn =
        "ALTER TABLE messages ADD COLUMN body_trimmed INTEGER"
    static let addHeldUntilColumn =
        "ALTER TABLE messages ADD COLUMN held_until REAL"
    static let bodyColumns =
        "PRAGMA table_info(bodies)"
    static let addStoredAtColumn =
        "ALTER TABLE bodies ADD COLUMN stored_at REAL"
    static let addKeptSinceColumn =
        "ALTER TABLE folders ADD COLUMN kept_since REAL"

    /// Spotlight (MailSpotlight.swift). `messages.spotlight`: NULL, not handed to Spotlight yet;
    /// 0, looked at and left out (Trash, junk); 1, in Spotlight before its text was downloaded
    /// (so it's handed over again once it is); 2, in Spotlight as it will stay. A deleted
    /// message that was in Spotlight is queued in `spotlight_gone` (by trigger, however it went)
    /// until it's taken out.
    /// Run after `addMissingColumns`, since the trigger needs `messages.spotlight`.
    static let spotlightSchema = """
        CREATE TABLE IF NOT EXISTS spotlight_gone (
            folder BLOB NOT NULL,
            uid INTEGER NOT NULL
        );
        CREATE TRIGGER IF NOT EXISTS messages_leave_spotlight AFTER DELETE ON messages WHEN old.spotlight > 0 BEGIN
            INSERT INTO spotlight_gone (folder, uid) VALUES (old.folder, old.uid);
        END;
        """
    static let spotlightPending =
        "SELECT m.folder, f.display_name, m.uid, m.sender, coalesce(m.sender_address, ''), m.subject, m.date, coalesce(m.recipients, ''), coalesce(s.body, '') FROM messages m JOIN folders f ON f.name = m.folder LEFT JOIN search_index s ON s.rowid = m.rowid WHERE m.spotlight IS NULL LIMIT ?"
    /// The same without the search index (a SQLite without FTS5): no text.
    static let spotlightPendingNoText =
        "SELECT m.folder, f.display_name, m.uid, m.sender, coalesce(m.sender_address, ''), m.subject, m.date, coalesce(m.recipients, ''), '' FROM messages m JOIN folders f ON f.name = m.folder WHERE m.spotlight IS NULL LIMIT ?"
    static let setSpotlight =
        "UPDATE messages SET spotlight = ? WHERE folder = ? AND uid = ?"
    /// Its text has just been downloaded: hand it over again, with the text.
    static let spotlightNeedsText =
        "UPDATE messages SET spotlight = NULL WHERE folder = ? AND uid = ? AND spotlight = 1"
    static let spotlightGone =
        "SELECT rowid, folder, uid FROM spotlight_gone ORDER BY rowid LIMIT ?"
    static let forgetSpotlightGone =
        "DELETE FROM spotlight_gone WHERE rowid <= ?"
    /// Spotlight turned off or on, or its settings changed: everything is handed over afresh.
    static let resetSpotlight = """
        UPDATE messages SET spotlight = NULL WHERE spotlight IS NOT NULL;
        DELETE FROM spotlight_gone;
        """
    /// The server's conversation ID ("gm:…" on Gmail; "" for none; NULL: not asked, which only
    /// Gmail folders are).
    static let setServerThread =
        "UPDATE messages SET server_thread = ? WHERE folder = ? AND uid = ?"
    static let missingServerThread =
        "SELECT uid FROM messages WHERE folder = ? AND server_thread IS NULL ORDER BY uid DESC"
    static let addSignalsColumn =
        "ALTER TABLE messages ADD COLUMN signals INTEGER"
    /// What a message's headers say about its sender, for bundles (`MailSignals`: list,
    /// unsubscribe, bulk, sent by a program, through a bulk-mail service). NULL: not looked at yet.
    static let setSignals =
        "UPDATE messages SET signals = ? WHERE folder = ? AND uid = ?"
    static let missingSignals =
        "SELECT uid FROM messages WHERE folder = ? AND signals IS NULL ORDER BY uid DESC"
    /// The Gmail conversations with mail in a folder since a date (`GmailCategories`).
    static let serverThreadsSince =
        "SELECT DISTINCT server_thread FROM messages WHERE folder = ? AND date >= ? AND server_thread IS NOT NULL AND server_thread != ''"
    /// Addresses this account has written to (they're people: their mail stays out of bundles).
    static let writtenTo =
        "SELECT address FROM correspondents WHERE sent_count > 0"
    /// …and of `folders`.
    static let folderColumns =
        "PRAGMA table_info(folders)"
    static let providerContactColumns =
        "PRAGMA table_info(provider_contacts)"
    /// Caches from October 19 to 26 kept no contact for each address: the column is added and
    /// the download marked missing, so the next one fills it in.
    static let addProviderPersonColumn = """
        ALTER TABLE provider_contacts ADD COLUMN person TEXT NOT NULL DEFAULT '';
        UPDATE meta SET value = '' WHERE key = 'provider_contacts_synced';
        """
    static let addServerCountColumn =
        "ALTER TABLE folders ADD COLUMN server_count INTEGER"
    /// How many messages the server has in a folder at or below its highest UID fetched so far,
    /// as of the last sync or Load Older. NULL until then.
    static let setServerCount =
        "UPDATE folders SET server_count = ? WHERE name = ?"
    /// How many of those aren't cached: the older mail Load Older can still fetch. No row (or
    /// NULL) if the folder hasn't been counted yet. None, if everything since the oldest date
    /// kept (the bound value: Settings ▸ General ▸ Mail on This Mac) is here (`kept_since`).
    static let olderOnServer =
        "SELECT CASE WHEN f.kept_since IS NOT NULL AND f.kept_since <= ? THEN 0 ELSE f.server_count - (SELECT COUNT(*) FROM messages m WHERE m.folder = f.name AND m.uid <= f.highest_uid) END FROM folders f WHERE f.name = ? AND f.server_count IS NOT NULL"
    /// Mail on This Mac (MailStorage.swift). `folders.kept_since`: Load Older reached mail older
    /// than this date (the oldest kept, then), so everything since it is here and the rest isn't
    /// kept. `messages.body_trimmed`: its download was dropped for being old (its words stay in
    /// the search index), so search's background downloading leaves it alone. `bodies.stored_at`:
    /// when it was downloaded; ones downloaded lately are kept, however old the message.
    static let setKeptSince =
        "UPDATE folders SET kept_since = ? WHERE name = ?"
    static let keptSince =
        "SELECT kept_since FROM folders WHERE name = ?"
    /// Summaries older than a date, outside the inbox and Drafts, not flagged or snoozed, and
    /// not held (`messages.held_until`: brought in by the Cleaner's Look Through All of Them
    /// from beyond that date, and kept a while so they can be cleaned up).
    static let setHeldUntil =
        "UPDATE messages SET held_until = ? WHERE folder = ? AND uid = ?"
    static let messagesToTrim =
        "SELECT rowid FROM messages WHERE folder <> ? AND folder <> ? AND substr(folder, 1, 1) <> x'00' AND date IS NOT NULL AND date < ? AND is_flagged = 0 AND coalesce(held_until, 0) < ? AND NOT EXISTS (SELECT 1 FROM snoozes s WHERE s.folder = messages.folder AND s.uid = messages.uid) LIMIT ?"
    static let deleteMessageRow =
        "DELETE FROM messages WHERE rowid = ?"
    /// Downloads of messages older than a date (not flagged, not in Drafts) downloaded before
    /// another date.
    static let bodiesToTrim =
        "SELECT b.folder, b.uid FROM bodies b JOIN messages m ON m.folder = b.folder AND m.uid = b.uid WHERE b.folder <> ? AND substr(b.folder, 1, 1) <> x'00' AND m.is_flagged = 0 AND coalesce(m.date, 0) < ? AND coalesce(b.stored_at, 0) < ? LIMIT ?"
    static let deleteBody =
        "DELETE FROM bodies WHERE folder = ? AND uid = ?"
    static let setBodyTrimmed =
        "UPDATE messages SET body_trimmed = 1 WHERE folder = ? AND uid = ?"
    static let bodiesSize =
        "SELECT coalesce(sum(length(raw)), 0), count(*) FROM bodies"
    static let freePages =
        "PRAGMA freelist_count"
    static let pageSize =
        "PRAGMA page_size"
    /// A message's Message-ID and the IDs it refers to (space-separated), for conversations.
    /// "" when it has none, so it isn't asked about again; NULL means not known yet.
    static let setThreading =
        "UPDATE messages SET message_id = ?, thread_parents = ? WHERE folder = ? AND uid = ?"
    static let missingThreading =
        "SELECT uid FROM messages WHERE folder = ? AND message_id IS NULL ORDER BY uid DESC"

    /// The search index: a full-text (FTS5) table with one row per message, sharing its rowid.
    /// Triggers add a row (sender, recipients, subject) when a message is cached and remove it
    /// when the message goes; the body is filled in once the message is downloaded. Kept apart
    /// from `schema` so a SQLite without FTS5 can still open the cache (search then matches
    /// sender and subject only).
    static let searchSchema = """
        CREATE VIRTUAL TABLE IF NOT EXISTS search_index USING fts5(
            sender, recipients, subject, body,
            tokenize = 'unicode61 remove_diacritics 2'
        );
        CREATE TRIGGER IF NOT EXISTS messages_into_search_index AFTER INSERT ON messages BEGIN
            INSERT INTO search_index (rowid, sender, recipients, subject, body)
            VALUES (new.rowid, new.sender || ' ' || coalesce(new.sender_address, ''),
                    coalesce(new.recipients, ''), new.subject, '');
        END;
        CREATE TRIGGER IF NOT EXISTS messages_out_of_search_index AFTER DELETE ON messages BEGIN
            DELETE FROM search_index WHERE rowid = old.rowid;
        END;
        CREATE TRIGGER IF NOT EXISTS sender_address_into_search_index AFTER UPDATE OF sender_address ON messages BEGIN
            UPDATE search_index SET sender = new.sender || ' ' || coalesce(new.sender_address, '')
            WHERE rowid = new.rowid;
        END;
        """
    /// Adds messages cached before the index existed.
    static let indexMissingMessages = """
        INSERT INTO search_index (rowid, sender, recipients, subject, body)
        SELECT rowid, sender || ' ' || coalesce(sender_address, ''), coalesce(recipients, ''), subject, ''
        FROM messages WHERE rowid NOT IN (SELECT rowid FROM search_index)
        """
    /// A downloaded message's text (" " if it has none, so it isn't indexed again) and To/Cc.
    static let indexBody =
        "UPDATE search_index SET body = ?, recipients = ? WHERE rowid = (SELECT rowid FROM messages WHERE folder = ? AND uid = ?)"
    static let saveRecipients =
        "UPDATE messages SET recipients = ? WHERE folder = ? AND uid = ?"
    /// Downloaded messages whose text isn't in the index yet (cached before the index existed).
    static let unindexedBodies =
        "SELECT b.folder, b.uid, b.raw FROM bodies b JOIN messages m ON m.folder = b.folder AND m.uid = b.uid JOIN search_index s ON s.rowid = m.rowid WHERE s.body = '' LIMIT ?"
    /// Merges the index's internal pieces. Besides keeping searches quick, this is what finally
    /// removes the words of deleted messages from the file (until then the index keeps them).
    static let optimizeSearchIndex =
        "INSERT INTO search_index(search_index) VALUES('optimize')"
    /// Messages the server matched for the search being shown (see `rememberServerMatches`).
    static let serverMatchesSchema =
        "CREATE TEMP TABLE IF NOT EXISTS server_matches (folder BLOB NOT NULL, uid INTEGER NOT NULL, PRIMARY KEY (folder, uid))"
    static let addServerMatch =
        "INSERT OR IGNORE INTO temp.server_matches (folder, uid) VALUES (?, ?)"
    /// The start of every search; SearchQuery adds the WHERE clause, order, and limit.
    static let searchSelect =
        "SELECT m.uid, m.folder, f.display_name, m.sender, m.subject, m.date, m.is_seen, m.is_flagged, m.has_attachments, m.size, m.sender_address, m.labels, m.recipients, m.has_invite FROM messages m JOIN folders f ON f.name = m.folder"
    /// Leaves out messages snoozed on this Mac only: hidden from their folder (and its unread
    /// count) until they wake. (A snooze kept on the server has moved the message instead.)
    /// Newest first by the server's date, not UID: a message put back in a folder gets a new,
    /// higher UID but keeps its date (Threading.newerFirst; undated last).
    static let messagesInFolder =
        "SELECT uid, sender, subject, date, is_seen, is_flagged, has_attachments, size, sender_address, message_id, thread_parents, labels, signals, server_thread, recipients, has_invite FROM messages WHERE folder = ? AND NOT EXISTS (SELECT 1 FROM snoozes s WHERE s.folder = messages.folder AND s.uid = messages.uid AND s.on_server = 0) ORDER BY date IS NULL, date DESC, uid DESC"
    /// One message, with the same columns.
    static let messageAt =
        "SELECT uid, sender, subject, date, is_seen, is_flagged, has_attachments, size, sender_address, message_id, thread_parents, labels, signals, server_thread, recipients, has_invite FROM messages WHERE folder = ? AND uid = ?"
    static let folderState =
        "SELECT uid_validity, highest_uid FROM folders WHERE name = ?"
    static let ensureFolder =
        "INSERT INTO folders (name, display_name) VALUES (?, ?) ON CONFLICT(name) DO NOTHING"
    static let resetFolder =
        "INSERT INTO folders (name, display_name, uid_validity, highest_uid) VALUES (?, ?, ?, 0) ON CONFLICT(name) DO UPDATE SET uid_validity = excluded.uid_validity, highest_uid = 0, server_count = NULL, kept_since = NULL"
    static let deleteFolderMessages =
        "DELETE FROM messages WHERE folder = ?"
    static let upsertMessage =
        "INSERT INTO messages (folder, uid, sender, subject, date, is_seen, is_flagged, has_attachments, size, sender_address, recipients, has_invite) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(folder, uid) DO UPDATE SET is_seen = excluded.is_seen, is_flagged = excluded.is_flagged, has_attachments = excluded.has_attachments, has_invite = excluded.has_invite, size = excluded.size, sender_address = coalesce(nullif(excluded.sender_address, ''), messages.sender_address), recipients = coalesce(nullif(excluded.recipients, ''), messages.recipients)"
    static let knownUIDs =
        "SELECT uid FROM messages WHERE folder = ? AND uid <= ?"
    static let updateFlags =
        "UPDATE messages SET is_seen = ?, is_flagged = ? WHERE folder = ? AND uid = ?"
    static let setSeen =
        "UPDATE messages SET is_seen = ? WHERE folder = ? AND uid = ?"
    static let setFlagged =
        "UPDATE messages SET is_flagged = ? WHERE folder = ? AND uid = ?"
    /// Finding a message's other copies by Message-ID (Gmail: the same message in the inbox,
    /// All Mail, and each label). After `addMissingColumns`, which may add the column.
    static let messageIDIndex =
        "CREATE INDEX IF NOT EXISTS messages_by_message_id ON messages (message_id)"
    static let deleteCopies =
        "DELETE FROM messages WHERE message_id = ? AND folder <> ?"
    static let deleteMessage =
        "DELETE FROM messages WHERE folder = ? AND uid = ?"
    static let setHighestUID =
        "UPDATE folders SET highest_uid = ? WHERE name = ?"
    static let raw =
        "SELECT raw FROM bodies WHERE folder = ? AND uid = ?"
    /// Kept only for a message that's cached (one deleted meanwhile is left out).
    static let saveRaw =
        "INSERT INTO bodies (folder, uid, raw, stored_at) SELECT folder, uid, ?, ? FROM messages WHERE folder = ? AND uid = ? ON CONFLICT(folder, uid) DO UPDATE SET raw = excluded.raw, stored_at = excluded.stored_at"
    /// The same, for messages dated on or after a moment (background downloading for search).
    static let missingBodiesSince =
        "SELECT uid FROM messages WHERE folder = ? AND NOT EXISTS (SELECT 1 FROM bodies b WHERE b.folder = messages.folder AND b.uid = messages.uid) AND body_trimmed IS NULL AND (size IS NULL OR size <= ?) AND coalesce(date, 0) >= ? ORDER BY uid DESC LIMIT ?"
    static let missingBodies =
        "SELECT uid FROM messages WHERE folder = ? AND NOT EXISTS (SELECT 1 FROM bodies b WHERE b.folder = messages.folder AND b.uid = messages.uid) AND body_trimmed IS NULL AND (size IS NULL OR size <= ?) ORDER BY uid DESC LIMIT ?"
    static let missingStructure =
        "SELECT uid FROM messages WHERE folder = ? AND (has_attachments IS NULL OR has_invite IS NULL) ORDER BY uid DESC"
    static let setStructure =
        "UPDATE messages SET has_attachments = coalesce(has_attachments, ?), has_invite = ?, size = coalesce(?, size) WHERE folder = ? AND uid = ?"
    static let listedFolders =
        "SELECT name, display_name FROM folders WHERE listed = 1"
    static let unlistAllFolders =
        "UPDATE folders SET listed = 0 WHERE substr(name, 1, 1) <> x'00'"
    static let upsertListedFolder =
        "INSERT INTO folders (name, display_name, listed) VALUES (?, ?, 1) ON CONFLICT(name) DO UPDATE SET display_name = excluded.display_name, listed = 1"
    static let lowestUID =
        "SELECT MIN(uid) FROM messages WHERE folder = ?"
    static let cachedUIDs =
        "SELECT uid FROM messages WHERE folder = ?"
    static let downloadedDates =
        "SELECT m.uid, m.date FROM messages m JOIN bodies b ON b.folder = m.folder AND b.uid = m.uid WHERE m.folder = ?"
    static let messageExists =
        "SELECT 1 FROM messages WHERE folder = ? AND uid = ?"
    /// For the account menus' unread counts (messages snoozed on this Mac don't count).
    static let unreadCount =
        "SELECT COUNT(*) FROM messages WHERE folder = ? AND is_seen = 0 AND NOT EXISTS (SELECT 1 FROM snoozes s WHERE s.folder = messages.folder AND s.uid = messages.uid AND s.on_server = 0)"
    /// A sender's messages in a folder (for archiving them after unsubscribing).
    static let uidsFromAddress =
        "SELECT uid FROM messages WHERE folder = ? AND lower(sender_address) = lower(?)"
    /// Messages whose end has been on screen, by Message-ID, so it holds across folders
    /// (archiving gives a message a new UID) and across launches.
    static let markReadToEnd =
        "INSERT OR IGNORE INTO read_to_end (message_id) VALUES (?)"
    static let isReadToEnd =
        "SELECT 1 FROM read_to_end WHERE message_id = ?"
    /// Lists left with the Unsubscribe button, kept so the app knows if one keeps mailing.
    /// Not cleared with the rest of the cache: they belong to the address, not to what's cached.
    static let recordUnsubscribe =
        "INSERT INTO unsubscribed (list_key, list_name, sender_address, method, unsubscribed_at) VALUES (?, ?, ?, ?, ?) ON CONFLICT(list_key) DO UPDATE SET list_name = excluded.list_name, sender_address = excluded.sender_address, method = excluded.method, unsubscribed_at = excluded.unsubscribed_at"
    static let unsubscribedLists =
        "SELECT list_key, list_name, sender_address, method, unsubscribed_at FROM unsubscribed ORDER BY unsubscribed_at DESC"
    static let forgetUnsubscribe =
        "DELETE FROM unsubscribed WHERE list_key = ?"
    /// Snoozed messages (Snooze.swift): where each is now, where it goes back to, when, how it
    /// was kept (on the server or on this Mac), and what to call it in the list. A message with
    /// a known UID has one snooze at a time; on servers that don't report new UIDs a snooze has
    /// UID 0 and is found by Message-ID when it wakes.
    static let clearSnoozeAt =
        "DELETE FROM snoozes WHERE folder = ? AND uid = ? AND uid > 0"
    static let addSnooze =
        "INSERT INTO snoozes (folder, folder_name, uid, return_folder, return_name, wake_at, snoozed_at, on_server, message_id, subject, sender, batch) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
    static let allSnoozes =
        "SELECT rowid, folder, folder_name, uid, return_folder, return_name, wake_at, snoozed_at, on_server, message_id, subject, sender, batch FROM snoozes ORDER BY wake_at"
    static let dueSnoozes =
        "SELECT rowid, folder, folder_name, uid, return_folder, return_name, wake_at, snoozed_at, on_server, message_id, subject, sender, batch FROM snoozes WHERE wake_at <= ? ORDER BY wake_at"
    static let snoozesInBatch =
        "SELECT rowid, folder, folder_name, uid, return_folder, return_name, wake_at, snoozed_at, on_server, message_id, subject, sender, batch FROM snoozes WHERE batch = ?"
    static let snoozeAt =
        "SELECT rowid, folder, folder_name, uid, return_folder, return_name, wake_at, snoozed_at, on_server, message_id, subject, sender, batch FROM snoozes WHERE folder = ? AND uid = ? AND uid > 0"
    static let setSnoozeWake =
        "UPDATE snoozes SET wake_at = ?, batch = ? WHERE rowid = ?"
    static let removeSnooze =
        "DELETE FROM snoozes WHERE rowid = ?"
    /// A folder starting over (new UIDVALIDITY): its UIDs mean nothing now, snoozes' included.
    static let removeFolderSnoozes =
        "DELETE FROM snoozes WHERE folder = ?"
    static let locallySnoozed =
        "SELECT folder, folder_name, uid FROM snoozes WHERE on_server = 0"
    /// People you write to and hear from, for address suggestions in Compose: how often each
    /// way, and when last. Counts add up; a name, when given, replaces the one kept.
    static let noteCorrespondent =
        "INSERT INTO correspondents (address, name, sent_count, received_count, last_used) VALUES (?, ?, ?, ?, ?) ON CONFLICT(address) DO UPDATE SET name = CASE WHEN excluded.name <> '' THEN excluded.name ELSE correspondents.name END, sent_count = correspondents.sent_count + excluded.sent_count, received_count = correspondents.received_count + excluded.received_count, last_used = max(correspondents.last_used, excluded.last_used)"
    static let correspondents =
        "SELECT address, name, sent_count, received_count, last_used FROM correspondents"
    /// The account's address book at Google or Microsoft (ProviderContacts.swift), as last
    /// downloaded: each address once, lowercased; `saved` 1 for a contact, 0 for one of
    /// Google's "other contacts" (people written to but never saved). Replaced whole each time.
    static let clearProviderContacts =
        "DELETE FROM provider_contacts"
    static let addProviderContact =
        "INSERT OR REPLACE INTO provider_contacts (address, name, saved, person) VALUES (?, ?, ?, ?)"
    static let providerContacts =
        "SELECT address, name, saved, person FROM provider_contacts"
    /// Sender details: one address's entry, and every address of the contact it belongs to.
    static let providerContact =
        "SELECT address, name, saved, person FROM provider_contacts WHERE address = ?"
    static let providerPersonAddresses =
        "SELECT address FROM provider_contacts WHERE person = ? AND person <> '' ORDER BY rowid"
    /// Sender details: the cached messages from an address (lowercased), each once whatever
    /// folders it's in (Gmail's inbox and All Mail), by Message-ID.
    static let messagesFromAddress =
        "SELECT coalesce(nullif(message_id, ''), hex(folder) || ':' || uid), date FROM messages WHERE lower(sender_address) = ?"
    /// …and the messages in Sent whose To / Cc may name it (`?` is a LIKE pattern; the caller
    /// checks the address is really there, not just inside a longer one).
    static let sentMentioning =
        "SELECT coalesce(nullif(message_id, ''), hex(folder) || ':' || uid), date, recipients FROM messages WHERE folder = ? AND recipients LIKE ? ESCAPE '\\'"
    static let providerContactCount =
        "SELECT COUNT(*) FROM provider_contacts"
    /// For caches made before correspondents were kept: who wrote, how often, how lately.
    static let sendersSoFar =
        "SELECT lower(sender_address), sender, COUNT(*), MAX(coalesce(date, 0)) FROM messages WHERE sender_address IS NOT NULL AND sender_address <> '' GROUP BY lower(sender_address)"
    /// …and the To/Cc text of everything in Sent.
    static let recipientsSoFar =
        "SELECT recipients, coalesce(date, 0) FROM messages WHERE folder = ? AND recipients IS NOT NULL AND recipients <> ''"
    static let metaValue =
        "SELECT value FROM meta WHERE key = ?"
    static let setMeta =
        "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value"
    /// How a message was last seen (ViewChoices.swift): html NULL for the usual, 0 plain, 1 HTML.
    /// Kept when the cache is emptied, like junk marks: keyed by Message-ID, they still fit.
    static let viewChoice =
        "SELECT html, images FROM view_choices WHERE message_key = ?"
    static let setViewChoice =
        "INSERT INTO view_choices (message_key, html, images, chosen_at) VALUES (?, ?, ?, ?) ON CONFLICT(message_key) DO UPDATE SET html = excluded.html, images = excluded.images, chosen_at = excluded.chosen_at"
    static let forgetViewChoice =
        "DELETE FROM view_choices WHERE message_key = ?"
    /// Senders marked with Junk (is_junk 1) or Not Junk (0), lowercased. Also kept when the
    /// cache is emptied.
    static let markSender =
        "INSERT INTO junk_senders (address, is_junk, marked_at) VALUES (?, ?, ?) ON CONFLICT(address) DO UPDATE SET is_junk = excluded.is_junk, marked_at = excluded.marked_at"
    static let markedSenders =
        "SELECT address, is_junk, marked_at FROM junk_senders ORDER BY marked_at DESC"
    static let forgetSender =
        "DELETE FROM junk_senders WHERE address = ?"
    static let forgetUnsubscribesFrom =
        "DELETE FROM unsubscribed WHERE sender_address = ?"
    /// (Snoozes go too: a new server or username means they point at someone else's mail.)
    /// The learning junk filter (JunkLearner.swift): how many junk and good messages each word
    /// was in, and which messages were learned as which (by Message-ID). Kept when the cache is
    /// emptied, like the junk senders.
    static let junkTokenCounts =
        "SELECT junk, good FROM junk_tokens WHERE token = ?"
    static let ensureJunkToken =
        "INSERT OR IGNORE INTO junk_tokens (token) VALUES (?)"
    /// Adds to (or, unlearning, takes from) a word's counts, never below zero.
    static let addJunkTokenCounts =
        "UPDATE junk_tokens SET junk = max(0, junk + ?), good = max(0, good + ?) WHERE token = ?"
    static let junkTrainedAs =
        "SELECT is_junk FROM junk_trained WHERE key = ?"
    static let setJunkTrained =
        "INSERT INTO junk_trained (key, is_junk) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET is_junk = excluded.is_junk"
    static let junkTrainingCounts =
        "SELECT coalesce(sum(is_junk), 0), coalesce(sum(1 - is_junk), 0) FROM junk_trained"
    static let forgetJunkLearning = """
        DELETE FROM junk_tokens;
        DELETE FROM junk_trained;
        """
    static let removeEverything = """
        DELETE FROM bodies WHERE substr(folder, 1, 1) <> x'00';
        DELETE FROM messages WHERE substr(folder, 1, 1) <> x'00';
        DELETE FROM folders WHERE substr(name, 1, 1) <> x'00';
        DELETE FROM read_to_end;
        DELETE FROM correspondents;
        DELETE FROM provider_contacts;
        DELETE FROM meta;
        DELETE FROM snoozes;
        """
}

/// One account's local cache: each folder's message list and flags, plus the full source of
/// messages that have been downloaded. Each account has its own SQLite database in the app's
/// Application Support folder (cache-<account id>.sqlite), so removing an account is just
/// deleting its file. Every method takes a lock, so a cache can be used from any task.
nonisolated final class MailStore: @unchecked Sendable {

    // MARK: - Finding an account's cache

    /// The cache for an account, opened on first use and kept open.
    static func forAccount(_ id: UUID) -> MailStore {
        openStores.store(for: id)
    }

    /// The current account's cache.
    static var current: MailStore { forAccount(Accounts.currentID) }

    private static let openStores = OpenStores()

    /// Where the caches live. Left out of Time Machine and other backups: everything in it can
    /// be downloaded again, and a backup would be one more copy of your mail to look after.
    static func supportFolder() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var folder = support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Mail", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }

    static func databaseURL(for id: UUID) -> URL {
        supportFolder().appendingPathComponent("cache-\(id.uuidString).sqlite")
    }

    /// The single-account version's database.
    static func legacyDatabaseURL() -> URL {
        supportFolder().appendingPathComponent("cache.sqlite")
    }

    /// SQLite keeps a database in up to three files: the database and, in WAL mode, two more.
    private static let fileSuffixes = ["", "-wal", "-shm"]

    /// Renames the single-account version's cache so it becomes this account's, keeping the
    /// mail already downloaded. Called once, before any cache is opened.
    static func adoptLegacyDatabase(for id: UUID) {
        let manager = FileManager.default
        let old = legacyDatabaseURL().path
        let new = databaseURL(for: id).path
        guard manager.fileExists(atPath: old), !manager.fileExists(atPath: new) else { return }
        for suffix in fileSuffixes where manager.fileExists(atPath: old + suffix) {
            try? manager.moveItem(atPath: old + suffix, toPath: new + suffix)
        }
    }

    /// Closes an account's cache, if open, and deletes its files.
    static func deleteDatabase(for id: UUID) {
        openStores.remove(id)?.close()
        let path = databaseURL(for: id).path
        for suffix in fileSuffixes {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }

    // MARK: - Opening

    private var db: OpaquePointer?
    private let lock = NSLock()
    /// The account this cache belongs to; every message read from it carries it.
    let accountID: UUID
    private let path: String

    fileprivate init(url: URL, accountID: UUID) {
        self.accountID = accountID
        path = url.path
        openEncryptedOrNot()
        prepareConnection()
        execute(SQL.schema)
        addMissingColumns()
        execute(SQL.spotlightSchema)
        execute(SQL.messageIDIndex)
        hasSearchIndex = execute(SQL.searchSchema)
        if hasSearchIndex {
            execute(SQL.indexMissingMessages)
        } else {
            print("This SQLite has no full-text search (FTS5); search will match senders and subjects only.")
        }
    }

    /// Settings for every connection: WAL, and deleted messages overwritten with zeros rather
    /// than left readable in the file's free space until it's reused. (Each time it's opened.)
    private func prepareConnection() {
        execute("PRAGMA journal_mode = WAL")
        execute("PRAGMA secure_delete = ON")
    }

    // MARK: - Encryption (CacheEncryption)

    /// Opens the file as the setting says (with the key when encryption is on). A file in the
    /// other state (the setting just changed, or the app quit mid-conversion) is opened that way
    /// and converted. One that opens neither way (encrypted, and the key is gone from the
    /// Keychain) is set aside and a fresh cache started: its mail downloads again.
    private func openEncryptedOrNot() {
        let wanted = CacheEncryption.isOn ? CacheEncryption.key(creating: true) : nil
        if open(key: wanted) { return }
        let other = wanted == nil ? CacheEncryption.key(creating: false) : nil
        if open(key: other) {
            if !convertOpen(to: wanted) { print("Couldn't \(wanted == nil ? "decrypt" : "encrypt") the cache at \(path); left as it was.") }
            return
        }
        let aside = path + ".unreadable-\(Int(Date().timeIntervalSince1970))"
        try? FileManager.default.moveItem(atPath: path, toPath: aside)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        print("Couldn't read the cache at \(path) (encrypted with a key that's gone?); moved it to \(aside) and starting afresh.")
        if !open(key: wanted) {
            print("Couldn't open a cache at \(path); using a temporary in-memory cache instead.")
            sqlite3_open(":memory:", &db)
        }
    }

    /// Opens the file with `key` (hex) or none; true if it can be read that way.
    private func open(key: String?) -> Bool {
        if db != nil { sqlite3_close_v2(db); db = nil }
        guard sqlite3_open(path, &db) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            return false
        }
        if let key { execute("PRAGMA key = \"x'\(key)'\"", holdsKey: true) }
        // A wrong key (or a key on a plain file, or none on an encrypted one) shows here.
        var readable = false
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT count(*) FROM sqlite_master", -1, &statement, nil) == SQLITE_OK,
           sqlite3_step(statement) == SQLITE_ROW {
            readable = true
        }
        sqlite3_finalize(statement)
        if !readable {
            sqlite3_close_v2(db)
            db = nil
        }
        return readable
    }

    /// Rewrites the open cache encrypted with `key` (hex), or plain (nil), with SQLCipher's
    /// export, then reopens it that way. The new file is written beside the old one and only
    /// replaces it once complete. It comes out compacted, too. Call with the lock held (or from init).
    private func convertOpen(to key: String?) -> Bool {
        guard db != nil else { return false }
        let fileManager = FileManager.default
        let temporary = path + ".converting"
        for suffix in ["", "-wal", "-shm", "-journal"] { try? fileManager.removeItem(atPath: temporary + suffix) }
        execute("PRAGMA wal_checkpoint(TRUNCATE)")
        let quotedPath = "'" + temporary.replacingOccurrences(of: "'", with: "''") + "'"
        let keyClause = key.map { "\"x'\($0)'\"" } ?? "''"
        guard execute("ATTACH DATABASE \(quotedPath) AS converted KEY \(keyClause)", holdsKey: true) else { return false }
        let exported = execute("SELECT sqlcipher_export('converted')")
        execute("DETACH DATABASE converted")
        guard exported else {
            try? fileManager.removeItem(atPath: temporary)
            return false
        }
        sqlite3_close_v2(db)
        db = nil
        for suffix in ["-wal", "-shm"] { try? fileManager.removeItem(atPath: path + suffix) }
        do {
            _ = try fileManager.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: temporary))
        } catch {
            print("Couldn't swap in the converted cache at \(path): \(error)")
        }
        return open(key: key) || open(key: key == nil ? CacheEncryption.key(creating: false) : nil)
    }

    /// Encrypts this cache with the key (on) or decrypts it (off). Others wait meanwhile.
    func setEncrypted(_ on: Bool) -> Bool {
        locked {
            let key = on ? CacheEncryption.key(creating: true) : nil
            if on && key == nil { return false }
            let done = convertOpen(to: key)
            if db != nil { prepareConnection() }
            return done
        }
    }

    /// Whether the open file is encrypted (it doesn't read without a key).
    var isEncrypted: Bool {
        locked {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            var plain: OpaquePointer?
            guard sqlite3_open_v2(path, &plain, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(plain); return false }
            defer { sqlite3_close_v2(plain) }
            let readable = sqlite3_prepare_v2(plain, "SELECT count(*) FROM sqlite_master", -1, &statement, nil) == SQLITE_OK
                && sqlite3_step(statement) == SQLITE_ROW
            return !readable
        }
    }

    /// Whether the full-text search index is available (it always should be on macOS).
    private(set) var hasSearchIndex = false

    /// Brings a cache made by an earlier version up to date. The new columns start out empty
    /// (NULL), which the next sync of each folder fills in from the server.
    private func addMissingColumns() {
        var columns: Set<String> = []
        query(SQL.messageColumns) { row in
            columns.insert(Self.text(row, 1))   // table_info rows: cid, name, type, ...
        }
        if !columns.contains("has_attachments") { execute(SQL.addHasAttachmentsColumn) }
        if !columns.contains("has_invite") { execute(SQL.addHasInviteColumn) }
        if !columns.contains("size") { execute(SQL.addSizeColumn) }
        if !columns.contains("sender_address") { execute(SQL.addSenderAddressColumn) }
        if !columns.contains("recipients") { execute(SQL.addRecipientsColumn) }
        if !columns.contains("message_id") { execute(SQL.addMessageIDColumn) }
        if !columns.contains("thread_parents") { execute(SQL.addThreadParentsColumn) }
        if !columns.contains("labels") { execute(SQL.addLabelsColumn) }
        if !columns.contains("signals") { execute(SQL.addSignalsColumn) }
        if !columns.contains("server_thread") { execute(SQL.addServerThreadColumn) }
        if !columns.contains("spotlight") { execute(SQL.addSpotlightColumn) }
        if !columns.contains("body_trimmed") { execute(SQL.addBodyTrimmedColumn) }
        if !columns.contains("held_until") { execute(SQL.addHeldUntilColumn) }
        if columns.contains("raw") {
            let started = Date()
            if !execute(SQL.moveBodies) { execute("ROLLBACK") }
            print("Moving downloaded messages into their own table took \(Date().timeIntervalSince(started)) s")
        }

        var folderColumns: Set<String> = []
        query(SQL.folderColumns) { row in
            folderColumns.insert(Self.text(row, 1))
        }
        if !folderColumns.contains("server_count") { execute(SQL.addServerCountColumn) }
        if !folderColumns.contains("kept_since") { execute(SQL.addKeptSinceColumn) }

        var contactColumns: Set<String> = []
        query(SQL.providerContactColumns) { row in
            contactColumns.insert(Self.text(row, 1))
        }
        if !contactColumns.contains("person") { execute(SQL.addProviderPersonColumn) }

        var bodyColumns: Set<String> = []
        query(SQL.bodyColumns) { row in
            bodyColumns.insert(Self.text(row, 1))
        }
        if !bodyColumns.contains("stored_at") { execute(SQL.addStoredAtColumn) }
    }

    /// Closes the database. Anything asked of this cache afterwards does nothing.
    fileprivate func close() {
        locked {
            sqlite3_close_v2(db)
            db = nil
        }
    }

    // MARK: - Reading

    /// A folder's cached messages, newest first (leaving out any snoozed on this Mac).
    func messages(in folder: Folder) -> [MessageSummary] {
        locked {
            var result: [MessageSummary] = []
            query(SQL.messagesInFolder, [.blob(Data(folder.id))]) { row in
                result.append(summary(row, in: folder))
            }
            return result
        }
    }

    /// One cached message (snoozed or not), or nil if it isn't cached.
    func message(uid: UInt32, in folder: Folder) -> MessageSummary? {
        locked {
            var result: MessageSummary?
            query(SQL.messageAt, [.blob(Data(folder.id)), .int(Int64(uid))]) { row in
                result = summary(row, in: folder)
            }
            return result
        }
    }

    /// A row of `SQL.messagesInFolder` or `SQL.messageAt`.
    private func summary(_ row: OpaquePointer, in folder: Folder) -> MessageSummary {
        let hasDate = sqlite3_column_type(row, 3) != SQLITE_NULL
        return MessageSummary(
            uid: UInt32(sqlite3_column_int64(row, 0)),
            folder: folder,
            from: Self.text(row, 1),
            subject: Self.text(row, 2),
            date: hasDate ? Date(timeIntervalSince1970: sqlite3_column_double(row, 3)) : nil,
            isSeen: sqlite3_column_int64(row, 4) != 0,
            isFlagged: sqlite3_column_int64(row, 5) != 0,
            hasAttachments: sqlite3_column_int64(row, 6) != 0,
            hasInvite: sqlite3_column_int64(row, 15) != 0,
            size: sqlite3_column_type(row, 7) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(row, 7)),
            senderAddress: Self.text(row, 8),
            recipients: Self.text(row, 14),
            messageID: Self.text(row, 9),
            parentIDs: Self.text(row, 10).split(separator: " ").map(String.init),
            account: accountID,
            labels: MailLabels.decode(Self.text(row, 11)),
            signals: MailSignals(rawValue: Int(sqlite3_column_int64(row, 12))),
            serverThread: Self.text(row, 13)
        )
    }

    /// The folder's UIDVALIDITY when it was last synced, and the highest UID fetched so far.
    func folderState(_ folder: Folder) -> (uidValidity: Int64?, highestUID: UInt32) {
        locked {
            var state: (uidValidity: Int64?, highestUID: UInt32) = (nil, 0)
            query(SQL.folderState, [.blob(Data(folder.id))]) { row in
                let validity: Int64? = sqlite3_column_type(row, 0) == SQLITE_NULL ? nil : sqlite3_column_int64(row, 0)
                state = (validity, UInt32(sqlite3_column_int64(row, 1)))
            }
            return state
        }
    }

    /// How many older messages the server has in a folder that aren't cached (what Load Older
    /// can still fetch), as of the last sync. Nil if the folder hasn't been counted yet.
    /// None once everything Mail on This Mac keeps is here, unless `beyondKept` (the Cleaner's
    /// Look Through All of Them, which looks at all of it).
    func olderOnServer(in folder: Folder, beyondKept: Bool = false) -> Int? {
        locked {
            var older: Int?
            // (Everything kept, or beyond it: no date counts as "everything since it is here".)
            let cutoff = (beyondKept ? nil : MailStorage.mailCutoff(for: accountID))?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude
            query(SQL.olderOnServer, [.double(cutoff), .blob(Data(folder.id))]) { row in
                if sqlite3_column_type(row, 0) != SQLITE_NULL {
                    older = max(0, Int(sqlite3_column_int64(row, 0)))
                }
            }
            return older
        }
    }

    /// The downloaded source of a message, if it has been downloaded.
    func raw(uid: UInt32, in folder: Folder) -> Data? {
        locked {
            var data: Data?
            query(SQL.raw, [.blob(Data(folder.id)), .int(Int64(uid))]) { row in
                data = Self.blob(row, 0)
            }
            return data
        }
    }

    /// Whether a message is in the cache.
    func hasMessage(uid: UInt32, in folder: Folder) -> Bool {
        locked {
            var found = false
            query(SQL.messageExists, [.blob(Data(folder.id)), .int(Int64(uid))]) { _ in found = true }
            return found
        }
    }

    /// The newest messages whose source hasn't been downloaded yet, leaving out any bigger
    /// than `maxSize` bytes (those download when opened).
    /// Messages not downloaded yet, newest first, dated on or after `since` (nil: any date).
    func uidsMissingBodies(in folder: Folder, since: Date?, limit: Int, maxSize: Int) -> [UInt32] {
        guard let since else { return uidsMissingBodies(in: folder, limit: limit, maxSize: maxSize) }
        return locked {
            var uids: [UInt32] = []
            query(SQL.missingBodiesSince, [.blob(Data(folder.id)), .int(Int64(maxSize)),
                                           .double(since.timeIntervalSince1970), .int(Int64(limit))]) { row in
                uids.append(UInt32(sqlite3_column_int64(row, 0)))
            }
            return uids
        }
    }

    func uidsMissingBodies(in folder: Folder, limit: Int, maxSize: Int) -> [UInt32] {
        locked {
            var uids: [UInt32] = []
            query(SQL.missingBodies, [.blob(Data(folder.id)), .int(Int64(maxSize)), .int(Int64(limit))]) { row in
                uids.append(UInt32(sqlite3_column_int64(row, 0)))
            }
            return uids
        }
    }

    /// Messages cached before attachments were tracked, newest first.
    func uidsMissingStructure(in folder: Folder) -> [UInt32] {
        locked {
            var uids: [UInt32] = []
            query(SQL.missingStructure, [.blob(Data(folder.id))]) { row in
                uids.append(UInt32(sqlite3_column_int64(row, 0)))
            }
            return uids
        }
    }

    /// The lowest UID cached for a folder, or nil if nothing is cached.
    func lowestUID(in folder: Folder) -> UInt32? {
        locked {
            var lowest: UInt32?
            query(SQL.lowestUID, [.blob(Data(folder.id))]) { row in
                if sqlite3_column_type(row, 0) != SQLITE_NULL {
                    lowest = UInt32(sqlite3_column_int64(row, 0))
                }
            }
            return lowest
        }
    }

    /// Empties this account's cache, e.g. when its server or username changes.
    func removeEverything() {
        locked {
            execute(SQL.removeEverything)
        }
    }

    /// The folder list as of the last time it was fetched, sorted for display.
    func cachedFolders() -> [Folder] {
        locked {
            var folders: [Folder] = []
            query(SQL.listedFolders) { row in
                folders.append(Folder(id: [UInt8](Self.blob(row, 0) ?? Data()), displayName: Self.text(row, 1)))
            }
            return Folder.sortedForDisplay(folders)
        }
    }

    // MARK: - Writing

    /// Forgets everything cached for a folder, e.g. when the server's UIDVALIDITY changes,
    /// which means its old UIDs no longer refer to the same messages (snoozes there included).
    func resetFolder(_ folder: Folder, uidValidity: Int64?) {
        locked {
            let key = Data(folder.id)
            execute("BEGIN")
            query(SQL.deleteFolderMessages, [.blob(key)])
            query(SQL.removeFolderSnoozes, [.blob(key)])
            query(SQL.resetFolder, [.blob(key), .text(folder.displayName), uidValidity.map { Value.int($0) } ?? Value.null])
            execute("COMMIT")
        }
    }

    /// Records the results of a sync in one transaction: adds new messages, updates flags,
    /// and removes messages the server no longer has.
    ///
    /// - Parameters:
    ///   - newMessages: Messages with UIDs above `previousHighest`.
    ///   - serverFlags: Flags for every message the server still has at or below `previousHighest`.
    ///   - serverCount: How many messages the server has in the folder (from SELECT).
    func applySync(folder: Folder, newMessages: [MessageSummary], serverFlags: [UInt32: ServerFlags],
                   previousHighest: UInt32, newHighest: UInt32, serverCount: Int) {
        locked {
            let key = Data(folder.id)
            execute("BEGIN")
            query(SQL.ensureFolder, [.blob(key), .text(folder.displayName)])

            for message in newMessages {
                query(SQL.upsertMessage, [
                    .blob(key),
                    .int(Int64(message.uid)),
                    .text(message.from),
                    .text(message.subject),
                    message.date.map { Value.double($0.timeIntervalSince1970) } ?? Value.null,
                    .int(message.isSeen ? 1 : 0),
                    .int(message.isFlagged ? 1 : 0),
                    .int(message.hasAttachments ? 1 : 0),
                    message.size.map { Value.int(Int64($0)) } ?? Value.null,
                    .text(message.senderAddress),
                    .text(message.recipients),
                    .int(message.hasInvite ? 1 : 0),
                ])
                saveThreading(message, folderKey: key)
                saveLabels(message.labels, uid: message.uid, folderKey: key)
                saveSignals(message.signals, uid: message.uid, folderKey: key)
                if !message.serverThread.isEmpty {
                    query(SQL.setServerThread, [.text(message.serverThread), .blob(key), .int(Int64(message.uid))])
                }
            }

            if previousHighest > 0 {
                var known: [UInt32] = []
                query(SQL.knownUIDs, [.blob(key), .int(Int64(previousHighest))]) { row in
                    known.append(UInt32(sqlite3_column_int64(row, 0)))
                }
                for uid in known {
                    if let flags = serverFlags[uid] {
                        query(SQL.updateFlags, [.int(flags.isSeen ? 1 : 0), .int(flags.isFlagged ? 1 : 0),
                                                .blob(key), .int(Int64(uid))])
                        saveLabels(flags.labels, uid: uid, folderKey: key)
                    } else {
                        query(SQL.deleteMessage, [.blob(key), .int(Int64(uid))])
                    }
                }
            }

            query(SQL.setHighestUID, [.int(Int64(newHighest)), .blob(key)])
            query(SQL.setServerCount, [.int(Int64(serverCount)), .blob(key)])
            execute("COMMIT")
        }
    }

    /// Records how many messages the server has at or below the folder's highest UID (Load
    /// Older counts them exactly).
    func setServerCount(_ count: Int, in folder: Folder) {
        locked {
            query(SQL.setServerCount, [.int(Int64(count)), .blob(Data(folder.id))])
        }
    }

    /// Remembers that a message (by Message-ID) has been read to the end.
    func markReadToEnd(messageID: String) {
        let id = messageID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        locked {
            query(SQL.markReadToEnd, [.text(id)])
        }
    }

    /// Whether a message (by Message-ID) has been read to the end. A message without a
    /// Message-ID never counts as read.
    func hasReadToEnd(messageID: String) -> Bool {
        let id = messageID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return false }
        return locked {
            var found = false
            query(SQL.isReadToEnd, [.text(id)]) { _ in found = true }
            return found
        }
    }

    /// How many cached messages in a folder are unread (not counting any snoozed on this Mac).
    func unreadCount(in folder: Folder) -> Int {
        locked {
            var count = 0
            query(SQL.unreadCount, [.blob(Data(folder.id))]) { row in
                count = Int(sqlite3_column_int64(row, 0))
            }
            return count
        }
    }

    /// Every downloaded message in a folder (its text is here), with the server's date for it.
    /// Automatic backups group them by month without reading any text.
    func downloadedDates(in folder: Folder) -> [(uid: UInt32, date: Date?)] {
        locked {
            var found: [(uid: UInt32, date: Date?)] = []
            query(SQL.downloadedDates, [.blob(Data(folder.id))]) { row in
                let seconds = sqlite3_column_type(row, 1) == SQLITE_NULL ? 0 : sqlite3_column_double(row, 1)
                found.append((UInt32(sqlite3_column_int64(row, 0)), seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil))
            }
            return found
        }
    }

    /// Every UID cached for a folder.
    func cachedUIDs(in folder: Folder) -> Set<UInt32> {
        locked {
            var uids: Set<UInt32> = []
            query(SQL.cachedUIDs, [.blob(Data(folder.id))]) { row in
                uids.insert(UInt32(sqlite3_column_int64(row, 0)))
            }
            return uids
        }
    }

    /// The UIDs of every cached message in a folder from one sender address (any capitalization).
    func uids(fromAddress address: String, in folder: Folder) -> [UInt32] {
        let address = address.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty else { return [] }
        return locked {
            var uids: [UInt32] = []
            query(SQL.uidsFromAddress, [.blob(Data(folder.id)), .text(address)]) { row in
                uids.append(UInt32(sqlite3_column_int64(row, 0)))
            }
            return uids
        }
    }

    // MARK: - Lists left

    /// Remembers that a list was left (again, if it already was: the date moves to now).
    func recordUnsubscribe(_ list: LeftList) {
        locked {
            query(SQL.recordUnsubscribe, [
                .text(list.key), .text(list.name), .text(list.senderAddress.lowercased()),
                .text(list.method), .double(list.date.timeIntervalSince1970),
            ])
        }
    }

    /// Every list left from this account, most recent first.
    func leftLists() -> [LeftList] {
        locked {
            var lists: [LeftList] = []
            query(SQL.unsubscribedLists) { row in
                lists.append(LeftList(
                    key: Self.text(row, 0),
                    name: Self.text(row, 1),
                    senderAddress: Self.text(row, 2),
                    method: Self.text(row, 3),
                    date: Date(timeIntervalSince1970: sqlite3_column_double(row, 4))
                ))
            }
            return lists
        }
    }

    /// Stops treating a list as left (after signing up again, say).
    func forgetLeftList(key: String) {
        locked {
            query(SQL.forgetUnsubscribe, [.text(key)])
        }
    }

    // MARK: - Snoozes

    /// Records messages just snoozed until `wakeAt`, all as one snooze (`batch`, for Undo).
    func addSnoozes(_ records: [Snooze.NewRecord], wakeAt: Date, snoozedAt: Date, batch: String) {
        guard !records.isEmpty else { return }
        locked {
            execute("BEGIN")
            for record in records {
                let folderKey = Data(record.folder.id)
                query(SQL.clearSnoozeAt, [.blob(folderKey), .int(Int64(record.uid))])
                query(SQL.addSnooze, [
                    .blob(folderKey), .text(record.folder.displayName), .int(Int64(record.uid)),
                    .blob(Data(record.returnFolder.id)), .text(record.returnFolder.displayName),
                    .double(wakeAt.timeIntervalSince1970), .double(snoozedAt.timeIntervalSince1970),
                    .int(record.onServer ? 1 : 0), .text(record.messageID), .text(record.subject),
                    .text(record.sender), .text(batch),
                ])
            }
            execute("COMMIT")
        }
    }

    /// Every snoozed message, soonest to wake first.
    func snoozes() -> [Snooze.Record] {
        readSnoozes(SQL.allSnoozes, [])
    }

    /// Snoozes whose time has come.
    func dueSnoozes(now: Date) -> [Snooze.Record] {
        readSnoozes(SQL.dueSnoozes, [.double(now.timeIntervalSince1970)])
    }

    /// The messages snoozed together (for Undo).
    func snoozes(batch: String) -> [Snooze.Record] {
        readSnoozes(SQL.snoozesInBatch, [.text(batch)])
    }

    /// The snooze of the message at this UID, if it's snoozed.
    func snooze(in folder: Folder, uid: UInt32) -> Snooze.Record? {
        readSnoozes(SQL.snoozeAt, [.blob(Data(folder.id)), .int(Int64(uid))]).first
    }

    func setSnoozeWake(_ id: Int64, wakeAt: Date, batch: String) {
        locked {
            query(SQL.setSnoozeWake, [.double(wakeAt.timeIntervalSince1970), .text(batch), .int(id)])
        }
    }

    func removeSnooze(_ id: Int64) {
        locked {
            query(SQL.removeSnooze, [.int(id)])
        }
    }

    /// The messages snoozed on this Mac only (hidden from lists and search until they wake).
    func locallySnoozed() -> Set<MessageRef> {
        locked {
            var refs: Set<MessageRef> = []
            query(SQL.locallySnoozed) { row in
                let folder = Folder(id: [UInt8](Self.blob(row, 0) ?? Data()), displayName: Self.text(row, 1))
                refs.insert(MessageRef(account: accountID, folder: folder, uid: UInt32(sqlite3_column_int64(row, 2))))
            }
            return refs
        }
    }

    private func readSnoozes(_ sql: String, _ values: [Value]) -> [Snooze.Record] {
        locked {
            var records: [Snooze.Record] = []
            query(sql, values) { row in
                records.append(Snooze.Record(
                    id: sqlite3_column_int64(row, 0),
                    account: accountID,
                    folder: Folder(id: [UInt8](Self.blob(row, 1) ?? Data()), displayName: Self.text(row, 2)),
                    uid: UInt32(sqlite3_column_int64(row, 3)),
                    returnFolder: Folder(id: [UInt8](Self.blob(row, 4) ?? Data()), displayName: Self.text(row, 5)),
                    wakeAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 6)),
                    snoozedAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 7)),
                    onServer: sqlite3_column_int64(row, 8) != 0,
                    messageID: Self.text(row, 9),
                    subject: Self.text(row, 10),
                    sender: Self.text(row, 11),
                    batch: Self.text(row, 12)
                ))
            }
            return records
        }
    }

    // MARK: - Correspondents (for address suggestions)

    /// Counts the people in newly arrived messages: who wrote to you (anywhere but Sent), and
    /// whom you wrote to (what lands in Sent). Your own addresses are left out.
    func noteCorrespondents(from messages: [MessageSummary], isSentFolder: Bool, ownAddresses: Set<String>) {
        var entries: [(address: String, name: String, sent: Int, received: Int, date: Double)] = []
        for message in messages {
            let date = message.date?.timeIntervalSince1970 ?? 0
            if isSentFolder {
                for person in message.recipientList {
                    entries.append((person.address.lowercased(), person.name, 1, 0, date))
                }
            } else if !message.senderAddress.isEmpty {
                entries.append((message.senderAddress.lowercased(), message.senderName, 0, 1, date))
            }
        }
        noteCorrespondents(entries.filter { !$0.address.isEmpty && !ownAddresses.contains($0.address) })
    }

    /// Records people with counts to add (0 just keeps the name and date fresh, as when sending).
    func noteCorrespondents(_ entries: [(address: String, name: String, sent: Int, received: Int, date: Double)]) {
        guard !entries.isEmpty else { return }
        locked {
            execute("BEGIN")
            for entry in entries {
                query(SQL.noteCorrespondent, [.text(entry.address), .text(entry.name), .int(Int64(entry.sent)),
                                              .int(Int64(entry.received)), .double(entry.date)])
            }
            execute("COMMIT")
        }
    }

    /// Everyone this account has corresponded with.
    func correspondents() -> [Correspondent] {
        locked {
            var people: [Correspondent] = []
            query(SQL.correspondents) { row in
                people.append(Correspondent(
                    address: Self.text(row, 0),
                    name: Self.text(row, 1),
                    sentCount: Int(sqlite3_column_int64(row, 2)),
                    receivedCount: Int(sqlite3_column_int64(row, 3)),
                    lastUsed: Date(timeIntervalSince1970: sqlite3_column_double(row, 4)),
                    account: accountID
                ))
            }
            return people
        }
    }

    // MARK: - Google / Microsoft contacts

    /// Replaces the address book downloaded from Google or Microsoft, and notes when.
    func replaceProviderContacts(_ contacts: [ProviderContact], syncedAt: Date) {
        locked {
            execute("BEGIN")
            query(SQL.clearProviderContacts)
            for contact in contacts {
                query(SQL.addProviderContact, [.text(contact.address), .text(contact.name), .int(contact.saved ? 1 : 0),
                                               .text(contact.person)])
            }
            query(SQL.setMeta, [.text("provider_contacts_synced"), .text(String(syncedAt.timeIntervalSince1970))])
            execute("COMMIT")
        }
    }

    /// Turned off in Settings: the downloaded copy goes.
    func forgetProviderContacts() {
        locked {
            query(SQL.clearProviderContacts)
            query(SQL.setMeta, [.text("provider_contacts_synced"), .text("")])
        }
    }

    func providerContacts() -> [ProviderContact] {
        locked {
            var contacts: [ProviderContact] = []
            query(SQL.providerContacts) { row in
                contacts.append(ProviderContact(address: Self.text(row, 0), name: Self.text(row, 1),
                                                saved: sqlite3_column_int64(row, 2) != 0, person: Self.text(row, 3)))
            }
            return contacts
        }
    }

    /// Sender details: this account's Google or Microsoft entry for an address (lowercased),
    /// and the other addresses of the same contact.
    func providerContact(for address: String) -> (contact: ProviderContact, otherAddresses: [String])? {
        locked {
            var found: ProviderContact?
            query(SQL.providerContact, [.text(address)]) { row in
                found = ProviderContact(address: Self.text(row, 0), name: Self.text(row, 1),
                                        saved: sqlite3_column_int64(row, 2) != 0, person: Self.text(row, 3))
            }
            guard let found else { return nil }
            var others: [String] = []
            query(SQL.providerPersonAddresses, [.text(found.person)]) { row in
                let other = Self.text(row, 0)
                if other != address { others.append(other) }
            }
            return (found, others)
        }
    }

    /// Sender details: how much mail this cache holds from any of `addresses` (lowercased) and
    /// from you to them (in `sentFolder`), each message once, with the newest of each.
    func exchanges(with addresses: [String], sentFolder: Folder?) -> SenderDetails.Exchange {
        locked {
            var received: [String: Double] = [:]
            var sent: [String: Double] = [:]
            for address in addresses {
                query(SQL.messagesFromAddress, [.text(address)]) { row in
                    received[Self.text(row, 0)] = sqlite3_column_double(row, 1)
                }
                guard let sentFolder else { continue }
                let pattern = "%" + address.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
                query(SQL.sentMentioning, [.blob(Data(sentFolder.id)), .text(pattern)]) { row in
                    guard Correspondent.addresses(inText: Self.text(row, 2)).contains(address) else { return }
                    sent[Self.text(row, 0)] = sqlite3_column_double(row, 1)
                }
            }
            func newest(_ dates: [String: Double]) -> Date? {
                dates.values.filter { $0 > 0 }.max().map { Date(timeIntervalSince1970: $0) }
            }
            return SenderDetails.Exchange(account: accountID, fromThem: received.count, lastFromThem: newest(received),
                                          toThem: sent.count, lastToThem: newest(sent))
        }
    }

    /// How many there are, and when they were downloaded (nil: never, or forgotten).
    func providerContactsStatus() -> (count: Int, syncedAt: Date?) {
        locked {
            var count = 0
            var synced: Date?
            query(SQL.providerContactCount) { row in count = Int(sqlite3_column_int64(row, 0)) }
            query(SQL.metaValue, [.text("provider_contacts_synced")]) { row in
                synced = Double(Self.text(row, 0)).map { Date(timeIntervalSince1970: $0) }
            }
            return (count, synced)
        }
    }

    /// Once per cache: fills `correspondents` from the mail already cached (senders, with their
    /// names; and the addresses in Sent's To/Cc, whose names weren't kept).
    func backfillCorrespondentsIfNeeded(sentFolder: Folder?, ownAddresses: Set<String>) {
        let done: Bool = locked {
            var value: String?
            query(SQL.metaValue, [.text("correspondents_backfilled")]) { row in value = Self.text(row, 0) }
            return value != nil
        }
        guard !done else { return }
        var entries: [(address: String, name: String, sent: Int, received: Int, date: Double)] = []
        locked {
            query(SQL.sendersSoFar) { row in
                let address = Self.text(row, 0)
                let shown = Self.text(row, 1)
                let name = shown.lowercased() == address || shown.contains("@") ? "" : shown
                entries.append((address, name, 0, Int(sqlite3_column_int64(row, 2)), sqlite3_column_double(row, 3)))
            }
            if let sentFolder {
                query(SQL.recipientsSoFar, [.blob(Data(sentFolder.id))]) { row in
                    let date = sqlite3_column_double(row, 1)
                    for address in Correspondent.addresses(inText: Self.text(row, 0)) {
                        entries.append((address, "", 1, 0, date))
                    }
                }
            }
        }
        noteCorrespondents(entries.filter { !ownAddresses.contains($0.address) })
        locked {
            query(SQL.setMeta, [.text("correspondents_backfilled"), .text("1")])
        }
    }

    // MARK: - Backup

    /// Every row of one of `Backup.learnedTables`, as JSON-ready values (BLOBs, which are
    /// folder names, as {"$hex": …}). Empty for any other name.
    func tableRows(_ table: String) -> [[String: Any]] {
        guard Backup.learnedTables.contains(table) else { return [] }
        return locked {
            var rows: [[String: Any]] = []
            query("SELECT * FROM " + table) { row in
                var values: [String: Any] = [:]
                for column in 0..<sqlite3_column_count(row) {
                    let name = String(cString: sqlite3_column_name(row, column))
                    switch sqlite3_column_type(row, column) {
                    case SQLITE_INTEGER: values[name] = sqlite3_column_int64(row, column)
                    case SQLITE_FLOAT: values[name] = sqlite3_column_double(row, column)
                    case SQLITE_TEXT: values[name] = Self.text(row, column)
                    case SQLITE_BLOB:
                        let bytes = Self.blob(row, column) ?? Data()
                        values[name] = ["$hex": bytes.map { String(format: "%02x", $0) }.joined()]
                    default: values[name] = NSNull()
                    }
                }
                rows.append(values)
            }
            return rows
        }
    }

    /// Restore: rows from a backup's learned.json put back (replacing rows with the same key;
    /// a snooze replaces the one for the same message). Only columns the table has are used.
    /// Returns how many rows went in.
    @discardableResult
    func restoreRows(_ table: String, _ rows: [[String: Any]]) -> Int {
        guard Backup.learnedTables.contains(table), !rows.isEmpty else { return 0 }
        return locked {
            var columns: Set<String> = []
            query("PRAGMA table_info(" + table + ")") { row in columns.insert(Self.text(row, 1)) }
            var count = 0
            execute("BEGIN")
            for row in rows {
                let names = row.keys.filter(columns.contains).sorted()
                guard !names.isEmpty else { continue }
                if table == "snoozes", let folder = row["folder"], let uid = row["uid"] {
                    query("DELETE FROM snoozes WHERE folder = ? AND uid = ?", [Self.backupValue(folder), Self.backupValue(uid)])
                }
                let marks = Array(repeating: "?", count: names.count).joined(separator: ", ")
                query("INSERT OR REPLACE INTO " + table + " (" + names.joined(separator: ", ") + ") VALUES (" + marks + ")",
                      names.map { Self.backupValue(row[$0] as Any) })
                count += 1
            }
            execute("COMMIT")
            return count
        }
    }

    /// A value from learned.json as SQLite takes it.
    private static func backupValue(_ value: Any) -> Value {
        switch value {
        case let number as NSNumber:
            return CFNumberIsFloatType(number) ? .double(number.doubleValue) : .int(number.int64Value)
        case let text as String:
            return .text(text)
        case let wrapped as [String: Any]:
            guard let hex = wrapped["$hex"] as? String else { return .null }
            var bytes: [UInt8] = []
            var index = hex.startIndex
            while index < hex.endIndex, let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) {
                if let byte = UInt8(hex[index..<next], radix: 16) { bytes.append(byte) }
                index = next
            }
            return .blob(Data(bytes))
        default:
            return .null
        }
    }

    // MARK: - How messages were seen

    func viewChoice(for key: String) -> ViewChoice? {
        locked {
            var found: ViewChoice?
            query(SQL.viewChoice, [.text(key)]) { row in
                let html: Bool? = sqlite3_column_type(row, 0) == SQLITE_NULL ? nil : sqlite3_column_int64(row, 0) != 0
                found = ViewChoice(html: html, images: sqlite3_column_int64(row, 1) != 0)
            }
            return found
        }
    }

    func setViewChoice(_ choice: ViewChoice, for key: String) {
        locked {
            if choice.isUsual {
                query(SQL.forgetViewChoice, [.text(key)])
            } else {
                query(SQL.setViewChoice, [.text(key), choice.html.map { .int($0 ? 1 : 0) } ?? .null,
                                          .int(choice.images ? 1 : 0), .double(Date.now.timeIntervalSince1970)])
            }
        }
    }

    // MARK: - Junk senders

    /// Marks senders as junk (or not junk), replacing any earlier mark.
    func markSenders(_ addresses: [String], junk: Bool) {
        let now = Date.now.timeIntervalSince1970
        locked {
            execute("BEGIN")
            for address in addresses where !address.isEmpty {
                query(SQL.markSender, [.text(address.lowercased()), .int(junk ? 1 : 0), .double(now)])
            }
            execute("COMMIT")
        }
    }

    /// Every sender marked Junk or Not Junk in this account, most recent first.
    func markedSenders() -> [MarkedSender] {
        locked {
            var senders: [MarkedSender] = []
            query(SQL.markedSenders) { row in
                senders.append(MarkedSender(
                    address: Self.text(row, 0),
                    isJunk: sqlite3_column_int64(row, 1) != 0,
                    date: Date(timeIntervalSince1970: sqlite3_column_double(row, 2))
                ))
            }
            return senders
        }
    }

    func forgetSender(_ address: String) {
        locked {
            query(SQL.forgetSender, [.text(address.lowercased())])
        }
    }

    /// Forgets unsubscribing from any list with this sender address (after "Not Junk").
    func forgetLeftLists(from address: String) {
        locked {
            query(SQL.forgetUnsubscribesFrom, [.text(address.lowercased())])
        }
    }

    /// Adds messages found by searching the server, or fetched by Load Older (usually older
    /// than what sync fetched). The folder's sync state is left alone; the next sync checks
    /// their flags like any others (it refreshes everything from the lowest cached UID up).
    func addFound(_ found: [MessageSummary], in folder: Folder) {
        guard !found.isEmpty else { return }
        locked {
            let key = Data(folder.id)
            execute("BEGIN")
            query(SQL.ensureFolder, [.blob(key), .text(folder.displayName)])
            for message in found {
                query(SQL.upsertMessage, [
                    .blob(key),
                    .int(Int64(message.uid)),
                    .text(message.from),
                    .text(message.subject),
                    message.date.map { Value.double($0.timeIntervalSince1970) } ?? Value.null,
                    .int(message.isSeen ? 1 : 0),
                    .int(message.isFlagged ? 1 : 0),
                    .int(message.hasAttachments ? 1 : 0),
                    message.size.map { Value.int(Int64($0)) } ?? Value.null,
                    .text(message.senderAddress),
                    .text(message.recipients),
                    .int(message.hasInvite ? 1 : 0),
                ])
                saveThreading(message, folderKey: key)
                saveLabels(message.labels, uid: message.uid, folderKey: key)
                saveSignals(message.signals, uid: message.uid, folderKey: key)
                if !message.serverThread.isEmpty {
                    query(SQL.setServerThread, [.text(message.serverThread), .blob(key), .int(Int64(message.uid))])
                }
            }
            execute("COMMIT")
        }
    }

    /// Stores what a fetched message's headers say (if they were looked at). Call with the lock held.
    private func saveSignals(_ signals: MailSignals, uid: UInt32, folderKey: Data) {
        guard signals.contains(.known) else { return }
        query(SQL.setSignals, [.int(Int64(signals.rawValue)), .blob(folderKey), .int(Int64(uid))])
    }

    // MARK: - The learning junk filter

    /// Learns a message's words as junk or good. A message already learned the same way is
    /// left alone (returns false); one learned the other way is moved across.
    @discardableResult
    func trainJunk(_ tokens: Set<String>, key: String, isJunk: Bool) -> Bool {
        locked {
            var previous: Bool?
            query(SQL.junkTrainedAs, [.text(key)]) { row in previous = sqlite3_column_int64(row, 0) != 0 }
            guard previous != isJunk else { return false }
            let junkDelta = (isJunk ? 1 : 0) - (previous == true ? 1 : 0)
            let goodDelta = (isJunk ? 0 : 1) - (previous == false ? 1 : 0)
            execute("BEGIN")
            for token in tokens {
                query(SQL.ensureJunkToken, [.text(token)])
                query(SQL.addJunkTokenCounts, [.int(Int64(junkDelta)), .int(Int64(goodDelta)), .text(token)])
            }
            query(SQL.setJunkTrained, [.text(key), .int(isJunk ? 1 : 0)])
            execute("COMMIT")
            return true
        }
    }

    /// How many junk and good messages each of these words was in (words never seen left out).
    func junkTokenCounts(_ tokens: Set<String>) -> [String: (junk: Int, good: Int)] {
        locked {
            var counts: [String: (junk: Int, good: Int)] = [:]
            for token in tokens {
                query(SQL.junkTokenCounts, [.text(token)]) { row in
                    counts[token] = (Int(sqlite3_column_int64(row, 0)), Int(sqlite3_column_int64(row, 1)))
                }
            }
            return counts
        }
    }

    /// How many messages were learned as junk and as good.
    func junkTrainingCounts() -> (junk: Int, good: Int) {
        locked {
            var counts = (junk: 0, good: 0)
            query(SQL.junkTrainingCounts) { row in
                counts = (Int(sqlite3_column_int64(row, 0)), Int(sqlite3_column_int64(row, 1)))
            }
            return counts
        }
    }

    /// Settings ▸ Junk ▸ Forget What It Learned.
    func forgetJunkLearning() {
        locked { _ = execute(SQL.forgetJunkLearning) }
    }

    /// Gmail messages cached before its conversation IDs were used, newest first.
    func uidsMissingServerThread(in folder: Folder) -> [UInt32] {
        locked {
            var uids: [UInt32] = []
            query(SQL.missingServerThread, [.blob(Data(folder.id))]) { row in
                uids.append(UInt32(sqlite3_column_int64(row, 0)))
            }
            return uids
        }
    }

    /// Records conversation IDs fetched for older Gmail messages ("" for none).
    func setServerThreads(_ found: [UInt32: String], in folder: Folder) {
        locked {
            let key = Data(folder.id)
            execute("BEGIN")
            for (uid, thread) in found {
                query(SQL.setServerThread, [.text(thread), .blob(key), .int(Int64(uid))])
            }
            execute("COMMIT")
        }
    }

    /// Messages cached before bundles, whose headers haven't been looked at, newest first.
    func uidsMissingSignals(in folder: Folder) -> [UInt32] {
        locked {
            var uids: [UInt32] = []
            query(SQL.missingSignals, [.blob(Data(folder.id))]) { row in
                uids.append(UInt32(sqlite3_column_int64(row, 0)))
            }
            return uids
        }
    }

    /// Records header signals fetched for older messages.
    func setSignals(_ found: [UInt32: MailSignals], in folder: Folder) {
        locked {
            let key = Data(folder.id)
            execute("BEGIN")
            for (uid, signals) in found {
                saveSignals(signals, uid: uid, folderKey: key)
            }
            execute("COMMIT")
        }
    }

    /// The Gmail conversations ("gm:<X-GM-THRID>") with mail in a folder since a date.
    func serverThreads(in folder: Folder, since date: Date) -> Set<String> {
        locked {
            var threads: Set<String> = []
            query(SQL.serverThreadsSince, [.blob(Data(folder.id)), .double(date.timeIntervalSince1970)]) { row in
                threads.insert(Self.text(row, 0))
            }
            return threads
        }
    }

    /// Everyone this account has written to (lowercased).
    func writtenTo() -> Set<String> {
        locked {
            var people: Set<String> = []
            query(SQL.writtenTo) { row in people.insert(Self.text(row, 0).lowercased()) }
            return people
        }
    }

    /// Stores a message's labels as the server has them. Call with the lock held.
    private func saveLabels(_ labels: [String], uid: UInt32, folderKey: Data) {
        query(SQL.setLabels, [MailLabels.encode(labels).map { Value.text($0) } ?? Value.null,
                              .blob(folderKey), .int(Int64(uid))])
    }

    /// Changes a message's labels here (labeling with t, or rules), ahead of the server.
    /// Many messages' labels at once (each folder's in one transaction).
    func setLabels(_ changes: [(uid: UInt32, folder: Folder, labels: [String])]) {
        guard !changes.isEmpty else { return }
        locked {
            if changes.count > 1 { execute("BEGIN") }
            for change in changes { saveLabels(change.labels, uid: change.uid, folderKey: Data(change.folder.id)) }
            if changes.count > 1 { execute("COMMIT") }
        }
    }

    func setLabels(_ labels: [String], uid: UInt32, in folder: Folder) {
        locked {
            saveLabels(labels, uid: uid, folderKey: Data(folder.id))
        }
    }

    /// Stores a fetched message's conversation headers. Call with the lock held.
    private func saveThreading(_ message: MessageSummary, folderKey: Data) {
        query(SQL.setThreading, [.text(message.messageID), .text(message.parentIDs.joined(separator: " ")),
                                 .blob(folderKey), .int(Int64(message.uid))])
    }

    /// Messages cached before conversations were tracked, newest first.
    func uidsMissingThreading(in folder: Folder) -> [UInt32] {
        locked {
            var uids: [UInt32] = []
            query(SQL.missingThreading, [.blob(Data(folder.id))]) { row in
                uids.append(UInt32(sqlite3_column_int64(row, 0)))
            }
            return uids
        }
    }

    /// Records conversation headers fetched for older messages (UID → Message-ID, parents).
    func setThreading(_ found: [UInt32: (id: String, parents: [String])], in folder: Folder) {
        locked {
            let key = Data(folder.id)
            execute("BEGIN")
            for (uid, threading) in found {
                query(SQL.setThreading, [.text(threading.id), .text(threading.parents.joined(separator: " ")),
                                         .blob(key), .int(Int64(uid))])
            }
            execute("COMMIT")
        }
    }

    /// Records what the server said about messages' structure, in one transaction.
    func setStructure(_ structures: [UInt32: MessageStructure], in folder: Folder) {
        locked {
            let key = Data(folder.id)
            execute("BEGIN")
            for (uid, structure) in structures {
                query(SQL.setStructure, [
                    .int(structure.hasAttachments ? 1 : 0),
                    .int(structure.hasInvite ? 1 : 0),
                    structure.size.map { Value.int(Int64($0)) } ?? Value.null,
                    .blob(key),
                    .int(Int64(uid)),
                ])
            }
            execute("COMMIT")
        }
    }

    func setFlag(_ flag: MessageFlag, to isOn: Bool, uid: UInt32, in folder: Folder) {
        setFlag(flag, to: isOn, uids: [uid], in: folder)
    }

    /// The same for many messages in one folder, in one transaction.
    func setFlag(_ flag: MessageFlag, to isOn: Bool, uids: [UInt32], in folder: Folder) {
        guard !uids.isEmpty else { return }
        locked {
            let sql = flag == .seen ? SQL.setSeen : SQL.setFlagged
            let key = Data(folder.id)
            if uids.count > 1 { execute("BEGIN") }
            for uid in uids { query(sql, [.int(isOn ? 1 : 0), .blob(key), .int(Int64(uid))]) }
            if uids.count > 1 { execute("COMMIT") }
        }
    }

    /// Removes every cached copy of these messages (by Message-ID) outside `folder`. On Gmail,
    /// a message moved to Trash leaves All Mail and its labels at once, but those folders'
    /// caches only notice when they're next synced.
    func deleteCopies(of messageIDs: [String], except folder: Folder) {
        let ids = messageIDs.filter { !$0.isEmpty }
        guard !ids.isEmpty else { return }
        locked {
            execute("BEGIN")
            for id in ids { query(SQL.deleteCopies, [.text(id), .blob(Data(folder.id))]) }
            execute("COMMIT")
        }
    }

    /// Removes many messages at once, in one transaction.
    func deleteMessages(uids: [UInt32], in folder: Folder) {
        guard !uids.isEmpty else { return }
        locked {
            let key = Data(folder.id)
            execute("BEGIN")
            for uid in uids { query(SQL.deleteMessage, [.blob(key), .int(Int64(uid))]) }
            execute("COMMIT")
        }
    }

    /// The Message-IDs of these messages (those that have one).
    func messageIDs(uids: [UInt32], in folder: Folder) -> [String] {
        uids.compactMap { message(uid: $0, in: folder)?.messageID }.filter { !$0.isEmpty }
    }

    func deleteMessage(uid: UInt32, in folder: Folder) {
        locked {
            query(SQL.deleteMessage, [.blob(Data(folder.id)), .int(Int64(uid))])
        }
    }

    /// Saves a downloaded message and adds its text to the search index.
    func saveRaw(_ data: Data, uid: UInt32, in folder: Folder) {
        let words = MessageParser.searchText(data)   // outside the lock: parsing takes a moment
        locked {
            query(SQL.saveRaw, [.blob(data), .double(Date().timeIntervalSince1970), .blob(Data(folder.id)), .int(Int64(uid))])
            index(words, uid: uid, folderKey: Data(folder.id))
        }
    }

    /// Puts a message's text and recipients in the search index. Call with the lock held.
    private func index(_ words: (body: String, recipients: String), uid: UInt32, folderKey: Data) {
        guard hasSearchIndex else { return }
        query(SQL.indexBody, [
            .text(words.body.isEmpty ? " " : words.body),   // " ": indexed, but no words
            .text(words.recipients),
            .blob(folderKey),
            .int(Int64(uid)),
        ])
        query(SQL.saveRecipients, [.text(words.recipients), .blob(folderKey), .int(Int64(uid))])
        query(SQL.spotlightNeedsText, [.blob(folderKey), .int(Int64(uid))])
    }

    // MARK: - Spotlight

    /// Up to `limit` messages not yet looked at for Spotlight, with their text when downloaded.
    func spotlightPending(limit: Int) -> [SpotlightEntry] {
        locked {
            var result: [SpotlightEntry] = []
            query(hasSearchIndex ? SQL.spotlightPending : SQL.spotlightPendingNoText, [.int(Int64(limit))]) { row in
                let hasDate = sqlite3_column_type(row, 6) != SQLITE_NULL
                let text = Self.text(row, 8)
                result.append(SpotlightEntry(
                    ref: MessageRef(account: accountID,
                                    folder: Folder(id: [UInt8](Self.blob(row, 0) ?? Data()), displayName: Self.text(row, 1)),
                                    uid: UInt32(sqlite3_column_int64(row, 2))),
                    sender: Self.text(row, 3),
                    senderAddress: Self.text(row, 4),
                    subject: Self.text(row, 5),
                    date: hasDate ? Date(timeIntervalSince1970: sqlite3_column_double(row, 6)) : nil,
                    recipients: Self.text(row, 7),
                    // The index holds " " for a downloaded message with no words, "" for one not downloaded.
                    text: text.isEmpty ? nil : text.trimmingCharacters(in: .whitespacesAndNewlines)
                ))
            }
            return result
        }
    }

    /// Records what was done with each (see `SQL.spotlightPending`).
    func setSpotlight(_ states: [(ref: MessageRef, state: Int)]) {
        locked {
            execute("BEGIN")
            for item in states {
                query(SQL.setSpotlight, [.int(Int64(item.state)), .blob(Data(item.ref.folder.id)), .int(Int64(item.ref.uid))])
            }
            execute("COMMIT")
        }
    }

    /// Messages deleted since they were handed to Spotlight: (queue position, folder, UID).
    func spotlightGone(limit: Int) -> [(position: Int64, folder: [UInt8], uid: UInt32)] {
        locked {
            var result: [(position: Int64, folder: [UInt8], uid: UInt32)] = []
            query(SQL.spotlightGone, [.int(Int64(limit))]) { row in
                result.append((sqlite3_column_int64(row, 0), [UInt8](Self.blob(row, 1) ?? Data()),
                               UInt32(sqlite3_column_int64(row, 2))))
            }
            return result
        }
    }

    /// Those up to `position` have been taken out of Spotlight.
    func forgetSpotlightGone(through position: Int64) {
        locked {
            query(SQL.forgetSpotlightGone, [.int(position)])
        }
    }

    /// Everything is to be handed to Spotlight afresh (after it was cleared there).
    func resetSpotlight() {
        locked {
            execute(SQL.resetSpotlight)
        }
    }

    /// Indexes the text of up to `limit` downloaded messages that were cached before the search
    /// index existed. Returns how many it did; call again until it returns 0.
    @discardableResult
    func indexDownloadedBodies(limit: Int = 100) -> Int {
        guard hasSearchIndex else { return 0 }
        var pending: [(folder: Data, uid: UInt32, raw: Data)] = []
        locked {
            query(SQL.unindexedBodies, [.int(Int64(limit))]) { row in
                if let folder = Self.blob(row, 0), let raw = Self.blob(row, 2) {
                    pending.append((folder, UInt32(sqlite3_column_int64(row, 1)), raw))
                }
            }
        }
        // Parse outside the lock, so the window can keep reading the cache meanwhile.
        let indexed = pending.map { (folder: $0.folder, uid: $0.uid, words: MessageParser.searchText($0.raw)) }
        locked {
            execute("BEGIN")
            for item in indexed {
                index(item.words, uid: item.uid, folderKey: item.folder)
            }
            execute("COMMIT")
        }
        return indexed.count
    }

    private var optimizedThisLaunch = false

    /// Tidies the search index once per launch (see `SQL.optimizeSearchIndex`). Takes a moment
    /// on a large cache, so it's run in the background.
    func optimizeSearchIndexOnce() {
        guard hasSearchIndex else { return }
        locked {
            guard !optimizedThisLaunch else { return }
            optimizedThisLaunch = true
            execute(SQL.optimizeSearchIndex)
        }
    }

    /// The search the server matches in `temp.server_matches` belong to (nil: none kept).
    private var serverMatchQuery: SearchQuery?

    /// Keeps the messages the server said match `search`, so searching the cache for it shows
    /// them even when the words are only in text this Mac hasn't downloaded. Matches for any
    /// other search are dropped first. (A temporary table: gone when the app quits.)
    func rememberServerMatches(_ uids: [UInt32], in folder: Folder, for search: SearchQuery) {
        locked {
            execute(SQL.serverMatchesSchema)
            if serverMatchQuery != search {
                execute("DELETE FROM temp.server_matches")
                serverMatchQuery = search
            }
            guard !uids.isEmpty else { return }
            let key = Data(folder.id)
            execute("BEGIN")
            for uid in uids {
                query(SQL.addServerMatch, [.blob(key), .int(Int64(uid))])
            }
            execute("COMMIT")
        }
    }

    /// Messages in this account's cache matching a search, newest first.
    func search(_ search: SearchQuery, limit: Int = 500) -> [MessageSummary] {
        let serverMatches = locked { serverMatchQuery == search }
        let built = search.sql(fullText: hasSearchIndex, limit: limit, serverMatches: serverMatches)
        let values: [Value] = built.values.map { value in
            switch value {
            case .text(let text): return .text(text)
            case .double(let number): return .double(number)
            case .int(let number): return .int(number)
            }
        }
        return locked {
            var results: [MessageSummary] = []
            query(built.sql, values) { row in
                let hasDate = sqlite3_column_type(row, 5) != SQLITE_NULL
                results.append(MessageSummary(
                    uid: UInt32(sqlite3_column_int64(row, 0)),
                    folder: Folder(id: [UInt8](Self.blob(row, 1) ?? Data()), displayName: Self.text(row, 2)),
                    from: Self.text(row, 3),
                    subject: Self.text(row, 4),
                    date: hasDate ? Date(timeIntervalSince1970: sqlite3_column_double(row, 5)) : nil,
                    isSeen: sqlite3_column_int64(row, 6) != 0,
                    isFlagged: sqlite3_column_int64(row, 7) != 0,
                    hasAttachments: sqlite3_column_int64(row, 8) != 0,
                    hasInvite: sqlite3_column_int64(row, 13) != 0,
                    size: sqlite3_column_type(row, 9) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(row, 9)),
                    senderAddress: Self.text(row, 10),
                    recipients: Self.text(row, 12),
                    account: accountID,
                    labels: MailLabels.decode(Self.text(row, 11))
                ))
            }
            return results
        }
    }

    /// Replaces the cached folder list.
    func saveFolders(_ folders: [Folder]) {
        locked {
            execute("BEGIN")
            execute(SQL.unlistAllFolders)
            for folder in folders {
                query(SQL.upsertListedFolder, [.blob(Data(folder.id)), .text(folder.displayName)])
            }
            execute("COMMIT")
        }
    }

    // MARK: - Mail on This Mac (MailStorage.swift)

    /// Load Older reached mail older than `date`, the oldest date kept: everything since is here.
    func setKeptSince(_ date: Date, in folder: Folder) {
        locked {
            query(SQL.setKeptSince, [.double(date.timeIntervalSince1970), .blob(Data(folder.id))])
        }
    }

    /// Keeps these summaries until `date`, whatever Mail on This Mac says.
    func hold(_ uids: [UInt32], in folder: Folder, until date: Date) {
        guard !uids.isEmpty else { return }
        locked {
            execute("BEGIN")
            for uid in uids {
                query(SQL.setHeldUntil, [.double(date.timeIntervalSince1970), .blob(Data(folder.id)), .int(Int64(uid))])
            }
            execute("COMMIT")
        }
    }

    /// The date everything since is here (if Load Older reached mail older than the oldest date
    /// kept), or nil.
    func keptSince(in folder: Folder) -> Date? {
        locked {
            var date: Date?
            query(SQL.keptSince, [.blob(Data(folder.id))]) { row in
                if sqlite3_column_type(row, 0) != SQLITE_NULL {
                    date = Date(timeIntervalSince1970: sqlite3_column_double(row, 0))
                }
            }
            return date
        }
    }

    /// Drops summaries dated before `date` (their downloads, search entries, and Spotlight
    /// entries go with them, by trigger), except in the inbox and `drafts`, flagged, or snoozed.
    /// A batch at a time, so the cache isn't held for long. Returns how many went.
    func trimMessages(before date: Date, drafts: Folder) -> Int {
        var total = 0
        while true {
            let removed: Int = locked {
                var rows: [Int64] = []
                query(SQL.messagesToTrim, [.blob(Data(Folder.inbox.id)), .blob(Data(drafts.id)),
                                           .double(date.timeIntervalSince1970), .double(Date().timeIntervalSince1970),
                                           .int(500)]) { row in
                    rows.append(sqlite3_column_int64(row, 0))
                }
                guard !rows.isEmpty else { return 0 }
                execute("BEGIN")
                for row in rows { query(SQL.deleteMessageRow, [.int(row)]) }
                execute("COMMIT")
                return rows.count
            }
            total += removed
            if removed < 500 { return total }
        }
    }

    /// Drops the downloads of messages dated before `date` that were downloaded before
    /// `storedBefore`, except flagged ones and Drafts. Their summaries and searchable words
    /// stay; opening one downloads it again. Returns how many went.
    func trimBodies(before date: Date, storedBefore: Date, drafts: Folder) -> Int {
        var total = 0
        while true {
            let removed: Int = locked {
                var found: [(folder: Data, uid: Int64)] = []
                query(SQL.bodiesToTrim, [.blob(Data(drafts.id)), .double(date.timeIntervalSince1970),
                                         .double(storedBefore.timeIntervalSince1970), .int(200)]) { row in
                    found.append((Self.blob(row, 0) ?? Data(), sqlite3_column_int64(row, 1)))
                }
                guard !found.isEmpty else { return 0 }
                execute("BEGIN")
                for body in found {
                    query(SQL.setBodyTrimmed, [.blob(body.folder), .int(body.uid)])
                    query(SQL.deleteBody, [.blob(body.folder), .int(body.uid)])
                }
                execute("COMMIT")
                return found.count
            }
            total += removed
            if removed < 200 { return total }
        }
    }

    /// How much room the cache takes: its files, the downloads in it, and free space inside
    /// (left by what was removed; used again before the file grows; Compact gives it back).
    func usage() -> MailStorage.Usage {
        let manager = FileManager.default
        let file = ["", "-wal"].reduce(0) { sum, suffix in
            sum + ((try? manager.attributesOfItem(atPath: path + suffix)[.size] as? Int) ?? 0)
        }
        return locked {
            var bodies = 0, downloaded = 0, freePages = 0, pageSize = 0
            query(SQL.bodiesSize) { row in
                bodies = Int(sqlite3_column_int64(row, 0))
                downloaded = Int(sqlite3_column_int64(row, 1))
            }
            query(SQL.freePages) { row in freePages = Int(sqlite3_column_int64(row, 0)) }
            query(SQL.pageSize) { row in pageSize = Int(sqlite3_column_int64(row, 0)) }
            return MailStorage.Usage(file: file, downloads: bodies, downloaded: downloaded, free: freePages * pageSize)
        }
    }

    /// Rewrites the file without its free space. Everything else waits meanwhile.
    func compact() {
        locked {
            execute("PRAGMA wal_checkpoint(TRUNCATE)")
            execute("VACUUM")
            execute("PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    // MARK: - SQLite plumbing

    private enum Value {
        case int(Int64)
        case double(Double)
        case text(String)
        case blob(Data)
        case null
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Tells SQLite to copy bound strings and data, since Swift may move them afterward.
    private var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    /// Runs one or more statements that return no rows. Returns whether they all worked.
    @discardableResult
    /// `holdsKey`: the statement contains the cache key, so a failure doesn't print it (or
    /// SQLite's message, which can quote part of it).
    private func execute(_ sql: String, holdsKey: Bool = false) -> Bool {
        guard let db else { return false }   // closed: the account was removed
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
            print(holdsKey ? "Cache error in a statement with the cache key"
                  : "Cache error: \(error.map { String(cString: $0) } ?? "unknown") in \(sql)")
            sqlite3_free(error)
            return false
        }
        return true
    }

    /// Runs one statement with bound values, calling `row` for each result row.
    private func query(_ sql: String, _ values: [Value] = [], row: (OpaquePointer) -> Void = { _ in }) {
        guard let db else { return }   // closed: the account was removed
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            print("Cache error: \(String(cString: sqlite3_errmsg(db))) in \(sql)")
            return
        }
        defer { sqlite3_finalize(statement) }

        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .int(let number):
                sqlite3_bind_int64(statement, index, number)
            case .double(let number):
                sqlite3_bind_double(statement, index, number)
            case .text(let string):
                sqlite3_bind_text(statement, index, string, -1, transient)
            case .blob(let data):
                _ = data.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(statement, index, bytes.baseAddress, Int32(bytes.count), transient)
                }
            case .null:
                sqlite3_bind_null(statement, index)
            }
        }

        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_ROW {
                row(statement)
            } else {
                if result != SQLITE_DONE {
                    print("Cache error: \(String(cString: sqlite3_errmsg(db))) in \(sql)")
                }
                break
            }
        }
    }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String {
        guard let characters = sqlite3_column_text(row, column) else { return "" }
        return String(cString: characters)
    }

    private static func blob(_ row: OpaquePointer, _ column: Int32) -> Data? {
        guard sqlite3_column_type(row, column) != SQLITE_NULL,
              let bytes = sqlite3_column_blob(row, column) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, column)))
    }
}

/// The caches opened so far, one per account.
private nonisolated final class OpenStores: @unchecked Sendable {
    private let lock = NSLock()
    private var stores: [UUID: MailStore] = [:]

    func store(for id: UUID) -> MailStore {
        lock.lock()
        defer { lock.unlock() }
        if let store = stores[id] { return store }
        let store = MailStore(url: MailStore.databaseURL(for: id), accountID: id)
        stores[id] = store
        return store
    }

    func remove(_ id: UUID) -> MailStore? {
        lock.lock()
        defer { lock.unlock() }
        return stores.removeValue(forKey: id)
    }
}

// MARK: - Mail kept on this Mac only (LocalMail.swift)

extension MailStore {
    /// Lists a local folder (with nothing in it yet, if it's new).
    func ensureLocalFolder(_ folder: Folder) {
        locked {
            query(SQL.upsertListedFolder, [.blob(Data(folder.id)), .text(folder.displayName)])
        }
    }

    /// Puts messages into a local folder under new UIDs, each with its source, flags, labels,
    /// and threading; then reads each source back and keeps only those that came back whole.
    /// Returns the (old UID, new UID) of each kept. Nothing is removed from anywhere here.
    func insertLocal(_ items: [(summary: MessageSummary, raw: Data)], into folder: Folder) -> [(from: UInt32, to: UInt32)] {
        guard !items.isEmpty else { return [] }
        let words = items.map { MessageParser.searchText($0.raw) }   // outside the lock: parsing takes a moment
        return locked {
            let key = Data(folder.id)
            execute("BEGIN")
            query(SQL.upsertListedFolder, [.blob(key), .text(folder.displayName)])
            var highest: UInt32 = 0
            query(SQL.folderState, [.blob(key)]) { row in highest = UInt32(sqlite3_column_int64(row, 1)) }
            var placed: [(from: UInt32, to: UInt32, raw: Data)] = []
            for (position, item) in items.enumerated() {
                highest += 1
                let message = item.summary
                query(SQL.upsertMessage, [
                    .blob(key), .int(Int64(highest)), .text(message.from), .text(message.subject),
                    message.date.map { Value.double($0.timeIntervalSince1970) } ?? Value.null,
                    .int(message.isSeen ? 1 : 0), .int(message.isFlagged ? 1 : 0),
                    .int(message.hasAttachments ? 1 : 0),
                    message.size.map { Value.int(Int64($0)) } ?? Value.null,
                    .text(message.senderAddress), .text(message.recipients),
                    .int(message.hasInvite ? 1 : 0),
                ])
                let moved = MessageSummary(uid: highest, folder: folder, from: message.from, subject: message.subject,
                                           date: message.date, isSeen: message.isSeen, isFlagged: message.isFlagged,
                                           hasAttachments: message.hasAttachments, hasInvite: message.hasInvite, size: message.size,
                                           senderAddress: message.senderAddress, recipients: message.recipients,
                                           messageID: message.messageID, parentIDs: message.parentIDs,
                                           labels: message.labels, signals: message.signals, serverThread: message.serverThread)
                saveThreading(moved, folderKey: key)
                saveLabels(moved.labels, uid: highest, folderKey: key)
                if moved.signals.contains(.known) {
                    query(SQL.setSignals, [.int(Int64(moved.signals.rawValue)), .blob(key), .int(Int64(highest))])
                }
                if !moved.serverThread.isEmpty {
                    query(SQL.setServerThread, [.text(moved.serverThread), .blob(key), .int(Int64(highest))])
                }
                query(SQL.saveRaw, [.blob(item.raw), .double(Date().timeIntervalSince1970), .blob(key), .int(Int64(highest))])
                index(words[position], uid: highest, folderKey: key)
                placed.append((message.uid, highest, item.raw))
            }
            query(SQL.setHighestUID, [.int(Int64(highest)), .blob(key)])
            guard execute("COMMIT") else {
                execute("ROLLBACK")
                return []
            }
            // Read back: only what's really here counts as kept.
            var kept: [(from: UInt32, to: UInt32)] = []
            for entry in placed {
                var stored: Data?
                query(SQL.raw, [.blob(key), .int(Int64(entry.to))]) { row in stored = Self.blob(row, 0) }
                if stored == entry.raw {
                    kept.append((entry.from, entry.to))
                } else {
                    query(SQL.deleteMessage, [.blob(key), .int(Int64(entry.to))])
                }
            }
            return kept
        }
    }

    /// Writes everything to the database file itself (out of the write-ahead log), before the
    /// server's copies are deleted.
    func flushToDisk() {
        locked { _ = execute("PRAGMA wal_checkpoint(FULL)") }
    }

    /// How many messages are kept on this Mac only, in all its local folders.
    func localMessageCount() -> Int {
        locked {
            var count = 0
            query("SELECT COUNT(*) FROM messages WHERE substr(folder, 1, 1) = x'00'") { row in
                count = Int(sqlite3_column_int64(row, 0))
            }
            return count
        }
    }
}
