import re, sqlite3, sys
# The SQL comes straight out of SQL.swift. Pass its path, or run from the folder it's in.
src = open(sys.argv[1] if len(sys.argv) > 1 else 'SQL.swift').read()
sql = {}
for name, body in re.findall(r'static let (\w+) = """(.*?)"""', src, re.S): sql[name] = body
for name, body in re.findall(r'static let (\w+) =\s*\n\s*"((?:[^"\\]|\\.)*)"', src):
    sql[name] = body
print(len(sql), "statements:", ", ".join(sorted(sql)))
db = sqlite3.connect(":memory:")
db.executescript(sql['schema'])
F = b"INBOX"
def q(name, *params): return db.execute(sql[name], params).fetchall()

# port of MailStore methods
def messages(f): return q('messagesInFolder', f)
def folder_state(f):
    r = q('folderState', f); return (r[0][0], r[0][1]) if r else (None, 0)
def reset(f, v):
    db.execute("BEGIN"); q('deleteFolderMessages', f); q('resetFolder', f, f.decode(), v); db.execute("COMMIT")
def apply_sync(f, new, flags, prev, newhigh):
    db.execute("BEGIN"); q('ensureFolder', f, f.decode())
    for (uid, sender, subj, date, seen, flagged, *rest) in new:
        has_att, size = (rest + [0, None])[:2] if rest else (0, None)
        q('upsertMessage', f, uid, sender, subj, date, seen, flagged, has_att, size, '', '')
    if prev > 0:
        for (uid,) in q('knownUIDs', f, prev):
            if uid in flags: q('updateFlags', flags[uid][0], flags[uid][1], f, uid)
            else: q('deleteMessage', f, uid)
    q('setHighestUID', newhigh, f); db.execute("COMMIT")
db.isolation_level = None  # manual transactions like the Swift code

# simulated server
server = {}  # uid -> [seen, flagged]
validity = 111
def add_server(uid): server[uid] = [0, 0]
def sync(f=F):
    v, high = folder_state(f)
    if validity != v: reset(f, validity); v, high = validity, 0
    new = [(u, "a@x", f"subj {u}", 1000.0 + u, s[0], s[1]) for u, s in sorted(server.items()) if u > high]
    flags = {u: tuple(s) for u, s in server.items() if u <= high} if high > 0 else {}
    apply_sync(f, new, flags, high, max([high] + [n[0] for n in new]))

for u in (1, 2, 3): add_server(u)
sync(); assert [m[0] for m in messages(F)] == [3, 2, 1], messages(F)
assert folder_state(F) == (111, 3)
# new mail + flag change + deletion elsewhere
add_server(4); server[1][0] = 1; server[2][1] = 1; del server[3]
sync(); m = {r[0]: r for r in messages(F)}
assert sorted(m) == [1, 2, 4], m
assert m[1][4] == 1 and m[2][5] == 1 and m[4][4] == 0
assert folder_state(F) == (111, 4)
# raw body caching + missing bodies list
q('saveRaw', b"raw-4", F, 4)
assert q('raw', F, 4) == [(b"raw-4",)]
assert [r[0] for r in q('missingBodies', F, 5_000_000, 50)] == [2, 1]
# local flag + local delete
q('setSeen', 1, F, 2); q('setFlagged', 0, F, 2); q('deleteMessage', F, 1)
assert [(r[0], r[4], r[5]) for r in messages(F)] == [(4, 0, 0), (2, 1, 0)]
# UIDVALIDITY change wipes the folder
validity = 222; server = {}; add_server(1)
sync(); assert [r[0] for r in messages(F)] == [1] and folder_state(F) == (222, 1)
# reset with NULL validity forces a full refetch on next sync
reset(F, None); assert messages(F) == [] and folder_state(F) == (None, 0)
sync(); assert [r[0] for r in messages(F)] == [1]
# folder list caching
db.execute("BEGIN"); db.execute(sql['unlistAllFolders'])
for name in (b"INBOX", b"Archive", b"Trash"): q('upsertListedFolder', name, name.decode())
db.execute("COMMIT")
db.execute("BEGIN"); db.execute(sql['unlistAllFolders'])
for name in (b"INBOX", b"Archive"): q('upsertListedFolder', name, name.decode())
db.execute("COMMIT")
assert sorted(r[1] for r in q('listedFolders')) == ["Archive", "INBOX"]
# folder state survives relisting
assert folder_state(F) == (222, 1)
print("all cache scenarios OK")

# ---- capped first sync, flag sync over the cached range only ----
LIMIT = 1000
def lowest(f):
    r = q('lowestUID', f); return r[0][0]
def sync2(f):
    v, high = folder_state(f)
    if validity != v: reset(f, validity); v, high = validity, 0
    uids = sorted(server)
    count = len(uids)
    new, flags = [], {}
    if count > 0:
        if high == 0 and count > LIMIT:
            picked = uids[count - LIMIT:]          # by sequence number: positions count-LIMIT+1 ... count
            new = [(u, "a@x", f"s{u}", 0.0, *server[u]) for u in picked]
        else:
            new = [(u, "a@x", f"s{u}", 0.0, *server[u]) for u in uids if u > high]
            lo = lowest(f)
            if high > 0 and lo is not None and lo <= high:
                flags = {u: tuple(server[u]) for u in uids if lo <= u <= high}
    apply_sync(f, new, flags, high, max([high] + [n[0] for n in new]))

G = b"[Gmail]/All Mail"
validity = 7; server = {u: [1, 0] for u in range(1, 5001)}   # 5,000 messages
sync2(G)
rows = messages(G)
assert len(rows) == 1000 and rows[0][0] == 5000 and rows[-1][0] == 4001, (len(rows), rows[0][0], rows[-1][0])
assert lowest(G) == 4001 and folder_state(G) == (7, 5000)
# new mail arrives, an old cached one is deleted elsewhere, a flag changes; uncached old mail is ignored
server[5001] = [0, 0]; del server[4500]; server[4001][1] = 1; del server[10]
sync2(G)
rows = {r[0]: r for r in messages(G)}
assert len(rows) == 1000 and 5001 in rows and 4500 not in rows and rows[4001][5] == 1
assert folder_state(G) == (7, 5001)
# changing an account's server or username empties that account's cache
db.executescript(sql['removeEverything'])
assert messages(G) == [] and messages(F) == [] and q('listedFolders') == []
print("capped first sync + account reset OK")

# ---- multiple accounts: one database each, so the same folder name never mixes ----
work = sqlite3.connect(":memory:"); home = sqlite3.connect(":memory:")
for d in (work, home):
    d.isolation_level = None; d.executescript(sql['schema'])
work.execute(sql['ensureFolder'], (F, "INBOX"))
work.execute(sql['upsertMessage'], (F, 1, "boss@work", "Q3", 0.0, 0, 0, 0, None, "", ""))
home.execute(sql['ensureFolder'], (F, "INBOX"))
home.execute(sql['upsertMessage'], (F, 1, "mom@home", "Dinner", 0.0, 0, 0, 0, None, "", ""))
assert work.execute(sql['messagesInFolder'], (F,)).fetchall()[0][1] == "boss@work"
assert home.execute(sql['messagesInFolder'], (F,)).fetchall()[0][1] == "mom@home"
work.executescript(sql['removeEverything'])
assert work.execute(sql['messagesInFolder'], (F,)).fetchall() == []
assert len(home.execute(sql['messagesInFolder'], (F,)).fetchall()) == 1
print("per-account caches stay separate OK")

# ---- attachments step: paperclip + size columns, big messages skipped by prefetch, old caches upgraded ----
db = sqlite3.connect(":memory:"); db.isolation_level = None; db.executescript(sql['schema'])
def q(name, *params): return db.execute(sql[name], params).fetchall()
def columns(): return {r[1] for r in q('messageColumns')}
def add_missing_columns():                      # port of MailStore.addMissingColumns
    cols = columns()
    if "has_attachments" not in cols: db.execute(sql['addHasAttachmentsColumn'])
    if "size" not in cols: db.execute(sql['addSizeColumn'])
add_missing_columns()                           # a new cache already has them: nothing to do
assert {"has_attachments", "size"} <= columns()
q('ensureFolder', F, "INBOX")
q('upsertMessage', F, 1, "a", "small", 0.0, 0, 0, 0, 2_000, '', '')
q('upsertMessage', F, 2, "b", "with pdf", 0.0, 0, 0, 1, 9_000_000, '', '')
q('upsertMessage', F, 3, "c", "medium", 0.0, 0, 0, 1, 5_000_000, '', '')
rows = {r[0]: r for r in q('messagesInFolder', F)}
assert rows[2][6] == 1 and rows[2][7] == 9_000_000 and rows[1][6] == 0
assert [r[0] for r in q('missingBodies', F, 5_000_000, 50)] == [3, 1]     # the 9 MB one waits until opened
print("paperclip and size stored; prefetch skips messages over the limit")
# a sync that sees the message again updates its flags without losing anything
q('upsertMessage', F, 2, "b", "with pdf", 0.0, 1, 0, 1, 9_000_000, '', '')
assert q('messagesInFolder', F)[1][4:] == (1, 0, 1, 9_000_000)

# an old cache: messages table without the new columns, with mail in it
old = sqlite3.connect(":memory:"); old.isolation_level = None
old_schema = sql['schema'].replace("            has_attachments INTEGER,\n            size INTEGER,\n", "")
assert "has_attachments" not in old_schema
old.executescript(old_schema)
old.execute("INSERT INTO messages (folder, uid, sender, subject, date, is_seen, is_flagged, raw) VALUES (?,?,?,?,?,?,?,?)",
            (F, 7, "x", "old one", 0.0, 1, 0, b"raw"))
db = old
add_missing_columns()
assert {"has_attachments", "size"} <= columns()
row = q('messagesInFolder', F)[0]
assert row[:6] == (7, "x", "old one", 0.0, 1, 0) and row[6] is None and row[7] is None
assert q('raw', F, 7) == [(b"raw",)]                  # downloaded mail survives the upgrade
assert [r[0] for r in q('missingStructure', F)] == [7]
assert [r[0] for r in q('missingBodies', F, 5_000_000, 50)] == []   # already downloaded
db.execute("BEGIN"); q('setStructure', 1, 12345, F, 7); db.execute("COMMIT")
assert q('missingStructure', F) == [] and q('messagesInFolder', F)[0][6:] == (1, 12345)
add_missing_columns()                                 # running it again is harmless
print("old caches gain the columns, keep their mail, and get filled in once from the server")

# ---- read to the end, by Message-ID (for the forwarding-unread check) ----
db = sqlite3.connect(":memory:"); db.isolation_level = None; db.executescript(sql['schema'])
def q(name, *params): return db.execute(sql[name], params).fetchall()
def mark(mid):                                   # port of MailStore.markReadToEnd
    mid = mid.strip()
    if mid: q('markReadToEnd', mid)
def has(mid):                                    # port of MailStore.hasReadToEnd
    mid = mid.strip()
    return bool(mid) and bool(q('isReadToEnd', mid))
assert not has("<a@x>")
mark("<a@x>"); mark("<a@x>")                     # twice is fine
assert has("<a@x>") and has(" <a@x>\n") and not has("<b@x>")
assert not has("") and (mark("") or True) and not has("")   # no Message-ID never counts as read
# holds when the folder is rebuilt (UIDVALIDITY change), since it's not tied to UIDs
q('ensureFolder', F, "INBOX"); db.execute("BEGIN"); q('deleteFolderMessages', F); db.execute("COMMIT")
assert has("<a@x>")
# an existing cache gains the table just by opening (CREATE TABLE IF NOT EXISTS)
old = sqlite3.connect(":memory:"); old.executescript(sql['schema'].split("CREATE TABLE IF NOT EXISTS read_to_end")[0])
old.executescript(sql['schema']); assert old.execute(sql['isReadToEnd'], ("<a@x>",)).fetchall() == []
# changing the account's server forgets it along with everything else
db.executescript(sql['removeEverything']); assert not has("<a@x>")
print("read-to-end kept by Message-ID: survives folder rebuilds, added to old caches, cleared with the account's cache")
