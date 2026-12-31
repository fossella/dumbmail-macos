"""Port of SearchQuery.swift (reading what's typed, building the SQL) run against a real SQLite
FTS5 index made from the schema, triggers, and statements in SQL.swift; plus the cache's
search-index upkeep (triggers, backfill, body indexing) and the folder grouping used by triage."""
import re, sqlite3, sys
from datetime import datetime, timedelta

src = open(sys.argv[1] if len(sys.argv) > 1 else 'SQL.swift').read()
sql = {}
for name, body in re.findall(r'static let (\w+) = """(.*?)"""', src, re.S): sql[name] = body
for name, body in re.findall(r'static let (\w+) =\s*\n\s*"((?:[^"\\]|\\.)*)"', src): sql[name] = body

# ---------------- port of SearchQuery ----------------
OPERATORS = {"from", "to", "subject", "has", "is", "in", "before", "after"}

def tokens(text):
    out, i = [], 0
    while i < len(text):
        if text[i].isspace(): i += 1; continue
        excluded = False
        if text[i] == "-" and i + 1 < len(text) and not text[i + 1].isspace(): excluded = True; i += 1
        key, j = None, i
        while j < len(text) and text[j].isalpha(): j += 1
        if j > i and j < len(text) and text[j] == ":" and text[i:j].lower() in OPERATORS:
            key = text[i:j].lower(); i = j + 1
        value, quoted = "", False
        if i < len(text) and text[i] == '"':
            i += 1
            while i < len(text) and text[i] != '"': value += text[i]; i += 1
            quoted = i < len(text); i += 1
        else:
            while i < len(text) and not text[i].isspace(): value += text[i]; i += 1
        out.append(dict(key=key, value=value, quoted=quoted, excluded=excluded))
    return out

def has_words(t): return any(c.isalnum() for c in t)

def parse_day(t):
    parts = re.split(r"[-/]", t)
    if len(parts) != 3 or len(parts[0]) != 4: return None
    try: return datetime(int(parts[0]), int(parts[1]), int(parts[2]))
    except ValueError: return None

def parse(text):
    q = dict(terms=[], has=None, unread=None, flagged=None, folder=None, before=None, after=None)
    for t in tokens(text):
        v, ex, key = t["value"], t["excluded"], t["key"]
        if key:
            if key in ("from", "to", "subject"):
                if not v: continue
                q["terms"].append(dict(field=key, text=v, phrase=t["quoted"], excluded=ex)); continue
            if key == "has":
                if v.lower() in ("attachment", "attachments"): q["has"] = not ex; continue
                if not v: continue
            if key == "is":
                lv = v.lower()
                if lv == "unread": q["unread"] = not ex; continue
                if lv == "read": q["unread"] = ex; continue
                if lv in ("flagged", "starred"): q["flagged"] = not ex; continue
                if lv == "": continue
            if key == "in":
                if not v: continue
                if not ex: q["folder"] = v; continue
            if key in ("before", "after"):
                if not v: continue
                d = parse_day(v)
                if d:
                    if key == "before": q["before"] = d
                    else: q["after"] = d + timedelta(days=1)
                    continue
        text_ = f"{key}:{v}" if key else v
        if not has_words(text_): continue
        q["terms"].append(dict(field="anywhere", text=text_, phrase=t["quoted"], excluded=ex))
    return q

def fts_expression(t):
    quoted = '"' + t["text"].replace('"', '""') + '"'
    phrase = quoted if t["phrase"] else quoted + "*"
    return {"anywhere": phrase, "from": "sender : " + phrase, "to": "recipients : " + phrase,
            "subject": "subject : " + phrase}[t["field"]]

def escape_like(t): return t.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")

def build(q, full_text=True, limit=500, server_matches=False):
    clauses, values = [], []
    usable = [t for t in q["terms"] if has_words(t["text"])]
    if full_text:
        inc = [t for t in usable if not t["excluded"]]
        if inc:
            clauses.append("m.rowid IN (SELECT rowid FROM search_index WHERE search_index MATCH ?)")
            values.append(" AND ".join(fts_expression(t) for t in inc))
        for t in usable:
            if t["excluded"]:
                clauses.append("m.rowid NOT IN (SELECT rowid FROM search_index WHERE search_index MATCH ?)")
                values.append(fts_expression(t))
    else:
        for t in usable:
            cols = {"anywhere": ["m.sender", "m.sender_address", "m.recipients", "m.subject"],
                    "from": ["m.sender", "m.sender_address"], "to": ["m.recipients"], "subject": ["m.subject"]}[t["field"]]
            match = "(" + " OR ".join(f"coalesce({c}, '') LIKE ? ESCAPE '\\'" for c in cols) + ")"
            clauses.append("NOT " + match if t["excluded"] else match)
            values += ["%" + escape_like(t["text"]) + "%"] * len(cols)
    if server_matches and clauses:
        clauses = ["((" + " AND ".join(clauses) + ") OR (m.folder, m.uid) IN (SELECT folder, uid FROM temp.server_matches))"]
    if q["has"] is not None: clauses.append("coalesce(m.has_attachments, 0) = ?"); values.append(1 if q["has"] else 0)
    if q["unread"] is not None: clauses.append("m.is_seen = ?"); values.append(0 if q["unread"] else 1)
    if q["flagged"] is not None: clauses.append("m.is_flagged = ?"); values.append(1 if q["flagged"] else 0)
    if q["folder"]:
        clauses.append("(f.display_name = ? COLLATE NOCASE OR f.display_name LIKE ? ESCAPE '\\')")
        values += [q["folder"], "%/" + escape_like(q["folder"])]
    if q["before"]: clauses.append("m.date < ?"); values.append(q["before"].timestamp())
    if q["after"]: clauses.append("m.date >= ?"); values.append(q["after"].timestamp())
    s = sql["searchSelect"]
    if clauses: s += " WHERE " + " AND ".join(clauses)
    s += " ORDER BY m.date DESC LIMIT ?"; values.append(limit)
    return s, values

# ---------------- a cache with the real schema, triggers and statements ----------------
db = sqlite3.connect(":memory:"); db.isolation_level = None
db.executescript(sql["schema"]); db.executescript(sql["searchSchema"])
def q(name, *p): return db.execute(sql[name], p).fetchall()
INBOX, SENT, ARCHIVE = b"INBOX", b"[Gmail]/Sent Mail", b"[Gmail]/All Mail"
for f, n in ((INBOX, "INBOX"), (SENT, "[Gmail]/Sent Mail"), (ARCHIVE, "[Gmail]/All Mail")): q("ensureFolder", f, n)
def day(s): return datetime.strptime(s, "%Y-%m-%d").timestamp()
def add(folder, uid, sender, addr, subject, date, seen=1, flagged=0, att=0, rcpt=""):
    q("upsertMessage", folder, uid, sender, subject, day(date), seen, flagged, att, 1000, addr, rcpt)
def body(folder, uid, text, rcpt=""):
    q("indexBody", text or " ", rcpt, folder, uid); q("saveRecipients", rcpt, folder, uid)
add(INBOX, 1, "Ann Lee", "ann@acme.com", "Invoice for September", "2026-09-30", seen=0, att=1, rcpt="Me me@x.com")
add(INBOX, 2, "Bob", "bob@shop.example", "Your order has shipped", "2026-10-02")
add(INBOX, 3, "Ann Lee", "ann@acme.com", "Lunch?", "2026-10-05", flagged=1)
add(SENT, 1, "Me", "me@x.com", "Re: Invoice for September", "2026-10-01", rcpt="Ann Lee ann@acme.com")
add(ARCHIVE, 7, "Zoë Müller", "zoe@example.de", "Café plans", "2026-08-15")
body(INBOX, 1, "Please find the invoice attached. Total due: $1,200.\ninvoice-sept.pdf", "Me me@x.com")
body(INBOX, 3, "Tacos at noon? The new place on 5th.")
body(ARCHIVE, 7, "Wir treffen uns im Café um drei.")

def search(text, full_text=True):
    s, v = build(parse(text), full_text)
    return [(r[2], r[0]) for r in db.execute(s, v).fetchall()]   # (folder display name, uid)

# 1. words anywhere, as prefixes, across folders, newest first
assert search("invoice") == [("[Gmail]/Sent Mail", 1), ("INBOX", 1)], search("invoice")
assert search("inv") == search("invoice")
assert search("tacos") == [("INBOX", 3)]                       # body text of a downloaded message
assert search("invoice-sept") == [("INBOX", 1)]                 # attachment names are indexed
print("1 ok: words match sender, subject, recipients and downloaded text, as prefixes, newest first")

# 2. operators
assert search("from:ann") == [("INBOX", 3), ("INBOX", 1)]
assert search("from:ann@acme.com") == [("INBOX", 3), ("INBOX", 1)]   # by address even though the list shows the name
assert search("to:ann") == [("[Gmail]/Sent Mail", 1)]
assert search("subject:lunch") == [("INBOX", 3)]
assert search("has:attachment") == [("INBOX", 1)]
assert search("is:unread") == [("INBOX", 1)] and search("is:flagged") == [("INBOX", 3)]
assert len(search("-has:attachment")) == 4 and len(search("is:read")) == 4
assert search("in:inbox from:ann") == [("INBOX", 3), ("INBOX", 1)]
assert search('in:"sent mail"') == [("[Gmail]/Sent Mail", 1)]        # last part of "[Gmail]/Sent Mail"
assert search("before:2026-10-01") == [("INBOX", 1), ("[Gmail]/Archive" if False else "[Gmail]/All Mail", 7)]
assert search("after:2026-10-01") == [("INBOX", 3), ("INBOX", 2)]    # after Oct 1 means from Oct 2 on
assert search("after:2026-09-29 before:2026-10-02") == [("[Gmail]/Sent Mail", 1), ("INBOX", 1)]
print("2 ok: from:, to:, subject:, has:, is:, in:, before:, after:")

# 3. phrases, exclusions, accents, and typing in progress
assert search('"invoice for"') == [("[Gmail]/Sent Mail", 1), ("INBOX", 1)]
assert search('"for invoice"') == []
assert search("invoice -re") == [("INBOX", 1)]
assert search("-from:ann") == [("INBOX", 2), ("[Gmail]/Sent Mail", 1), ("[Gmail]/All Mail", 7)]
assert search("cafe") == [("[Gmail]/All Mail", 7)] and search("muller") == [("[Gmail]/All Mail", 7)]   # accents ignored
assert search("from:") == search("") and search('"inv') == search("inv")   # half-typed operators and quotes
assert search('"invoice fo') == search('"invoice for"')                       # an unfinished phrase grows as you type
print("3 ok: phrases, -exclusions, accent-insensitive matching, half-typed input")

# 4. nothing typed can break the query or reach the SQL: FTS5 syntax and SQL are just text
for nasty in ['" OR 1=1 --', "a AND", "NEAR(", "*", "sender:", "'); DROP TABLE messages; --", 'x"y', "%_\\", "^start"]:
    search(nasty)        # must not raise
assert db.execute("SELECT count(*) FROM messages").fetchone()[0] == 5
assert search('"$1,200"') == [("INBOX", 1)]
print("4 ok: operators, quotes and SQL in the search box are only ever searched for")

# 5. unknown operators and web addresses are ordinary words
assert parse("re:invoice")["terms"][0]["text"] == "re:invoice"
assert parse("is:soon")["terms"][0]["text"] == "is:soon"
assert parse("http://x.com")["terms"][0]["text"] == "http://x.com"
assert parse("before:yesterday")["terms"][0]["text"] == "before:yesterday"
assert parse("before:2026-02-31")["before"] is None
print("5 ok: anything it doesn't understand is searched for as written")

# 6. without FTS5 (plain LIKE on sender, address, recipients, subject; no body text)
assert search("invoice", full_text=False) == [("[Gmail]/Sent Mail", 1), ("INBOX", 1)]
assert search("from:ann@acme", full_text=False) == [("INBOX", 3), ("INBOX", 1)]
assert search("100%", full_text=False) == [] and search("tacos", full_text=False) == []
print("6 ok: the LIKE fallback works on headers, with % and _ taken literally")

# 6b. messages the server matched on text this Mac hasn't downloaded (Bob's order, by its body)
db.execute(sql["serverMatchesSchema"])
db.execute(sql["addServerMatch"], (INBOX, 2)); db.execute(sql["addServerMatch"], (INBOX, 99))   # 99: never fetched
def search_with_server(text, full_text=True):
    s, v = build(parse(text), full_text, server_matches=True)
    return [(r[2], r[0]) for r in db.execute(s, v).fetchall()]
assert search("tracking") == []
assert search_with_server("tracking") == [("INBOX", 2)]
assert search_with_server("tracking", full_text=False) == [("INBOX", 2)]
assert search_with_server("tracking has:attachment") == []           # the cache's own filters still apply
assert search_with_server("tracking after:2026-10-03") == []
assert search_with_server("invoice") == [("INBOX", 2), ("[Gmail]/Sent Mail", 1), ("INBOX", 1)]
db.execute("DELETE FROM temp.server_matches")
print("6b ok: server matches show alongside the cache's, filtered like them")

# ---------------- index upkeep ----------------
# 7. deleting a message (or rebuilding a folder) takes it out of the index; a new one goes in
q("deleteMessage", INBOX, 3)
assert search("tacos") == [] and db.execute("SELECT count(*) FROM search_index").fetchone()[0] == 4
q("deleteFolderMessages", ARCHIVE); assert search("cafe") == []
add(INBOX, 9, "Carol", "carol@x.com", "Tacos again", "2026-10-06"); assert search("tacos") == [("INBOX", 9)]
print("7 ok: triggers keep the index in step as messages come and go")

# 8. an existing cache: columns added, index built from what's cached, bodies indexed later
old = sqlite3.connect(":memory:"); old.isolation_level = None
old_schema = sql["schema"].replace("            sender_address TEXT,\n            recipients TEXT,\n", "").replace("            has_attachments INTEGER,\n            size INTEGER,\n", "")
assert "recipients" not in old_schema
old.executescript(old_schema)
old.execute("INSERT INTO folders (name, display_name) VALUES (?, ?)", (INBOX, "INBOX"))
old.execute("INSERT INTO messages (folder, uid, sender, subject, date, is_seen, is_flagged, raw) VALUES (?,?,?,?,?,?,?,?)",
            (INBOX, 5, "Dana", "Quarterly numbers", day("2026-07-01"), 1, 0, b"raw"))
db = old
cols = {r[1] for r in db.execute(sql["messageColumns"])}
for col, stmt in (("has_attachments", "addHasAttachmentsColumn"), ("size", "addSizeColumn"),
                  ("sender_address", "addSenderAddressColumn"), ("recipients", "addRecipientsColumn")):
    if col not in cols: db.execute(sql[stmt])
db.executescript(sql["searchSchema"]); db.execute(sql["indexMissingMessages"])
assert search("quarterly") == [("INBOX", 5)]
assert [r[1] for r in db.execute(sql["unindexedBodies"], (100,))] == [5]      # has raw, body not indexed
body(INBOX, 5, "Revenue up 12%")
assert search("revenue") == [("INBOX", 5)] and db.execute(sql["unindexedBodies"], (100,)).fetchall() == []
db.execute(sql["indexMissingMessages"])                                      # running it again adds nothing
assert db.execute("SELECT count(*) FROM search_index").fetchone()[0] == 1
print("8 ok: older caches are indexed on open, and downloaded text is indexed in the background")

# 9. a message with no text is marked indexed (" "), so it isn't parsed again and again
db.execute("INSERT INTO messages (folder, uid, sender, subject, date, is_seen, is_flagged, raw) VALUES (?,?,?,?,?,?,?,?)",
           (INBOX, 6, "Eve", "(no subject)", day("2026-07-02"), 1, 0, b"raw"))
body(INBOX, 6, "")
assert [r[1] for r in db.execute(sql["unindexedBodies"], (100,))] == []
print("9 ok: empty messages aren't re-indexed")

# ---------------- triage grouping (port of groupedByFolder) ----------------
def grouped(refs):
    order, uids = [], {}
    for folder, uid in refs:
        if folder not in uids: order.append(folder); uids[folder] = []
        uids[folder].append(uid)
    return [(f, uids[f]) for f in order]
assert grouped([("INBOX", 3), ("Sent", 1), ("INBOX", 1)]) == [("INBOX", [3, 1]), ("Sent", [1])]
print("10 ok: search results from several folders are triaged one folder at a time")
print("all search scenarios passed")

# ---------------- port of MailClient.serverSearchKey ----------------
def server_key(text, gmail=False):
    query = parse(text); keys = []
    for t in query["terms"]:
        if not has_words(t["text"]): continue
        key = {"anywhere": f'TEXT "{t["text"]}"', "from": f'FROM "{t["text"]}"',
               "to": f'OR TO "{t["text"]}" CC "{t["text"]}"', "subject": f'SUBJECT "{t["text"]}"'}[t["field"]]
        keys.append("NOT " + key if t["excluded"] else key)
    if query["unread"] is not None: keys.append("UNSEEN" if query["unread"] else "SEEN")
    if query["flagged"] is not None: keys.append("FLAGGED" if query["flagged"] else "UNFLAGGED")
    if query["before"]: keys.append("BEFORE " + query["before"].strftime("%d-%b-%Y"))
    if query["after"]: keys.append("SINCE " + query["after"].strftime("%d-%b-%Y"))
    if query["has"] and not gmail: keys.append('HEADER Content-Type "multipart/mixed"')
    if not keys: return None
    return keys[0] if len(keys) == 1 else "(" + " ".join(keys) + ")"
assert server_key("invoice") == 'TEXT "invoice"'
assert server_key("from:ann is:unread -spam") == '(FROM "ann" NOT TEXT "spam" UNSEEN)'
assert server_key("to:bob") == 'OR TO "bob" CC "bob"'
assert server_key("after:2026-09-30 before:2026-10-03") == "(BEFORE 03-Oct-2026 SINCE 01-Oct-2026)"
assert server_key("in:inbox") is None and server_key("has:attachment", gmail=True) is None   # nothing for the server to look for
assert server_key("has:attachment") == 'HEADER Content-Type "multipart/mixed"'
assert server_key("ann has:attachment") == '(TEXT "ann" HEADER Content-Type "multipart/mixed")'
assert server_key("-has:attachment") is None
print("11 ok: searches become IMAP SEARCH keys; has:attachment narrows by Content-Type; in: is applied to what comes back")
print("all server-search scenarios passed")
