# The provider_contacts statements from SQL.swift against SQLite: the table in the schema (and
# so in old caches, by CREATE TABLE IF NOT EXISTS), replacing, reading, and emptying the cache;
# caches from before contacts were kept (October 19 to 26) gaining the person column and
# downloading again; and sender details' lookups (an address's contact and its other
# addresses, mail from an address, mail to it in Sent).
import re, sqlite3, sys
src = open(sys.argv[1]).read()
def stmt(name):
    m = re.search(r'static let ' + name + r' =\s*(?:"""\n(.*?)"""|"((?:[^"\\]|\\.)*)")', src, re.S)
    text = m.group(1) if m.group(1) is not None else m.group(2)
    return text.replace('\\\\', '\\')   # a Swift string's \\ is one backslash
db = sqlite3.connect(":memory:", isolation_level=None)
db.executescript(stmt("schema"))
db.executescript(stmt("schema"))   # opening again changes nothing
fails = 0
def check(ok, what):
    global fails
    print("ok  " if ok else "FAIL", what); fails += 0 if ok else 1
def replace(rows):
    db.execute("BEGIN")
    db.execute(stmt("clearProviderContacts"))
    for r in rows: db.execute(stmt("addProviderContact"), r)
    db.execute("COMMIT")
replace([("a@x.com", "Ann", 1, "people/c1"), ("b@x.com", "", 0, "")])
check(sorted(db.execute(stmt("providerContacts"))) == [("a@x.com", "Ann", 1, "people/c1"), ("b@x.com", "", 0, "")],
      "stored and read, with the contact")
replace([("c@x.com", "Cy", 1, "")])
check(list(db.execute(stmt("providerContacts"))) == [("c@x.com", "Cy", 1, "")], "replaced whole")
check(db.execute(stmt("providerContactCount")).fetchone()[0] == 1, "count")

# Sender details: an address's entry and the other addresses of its contact.
replace([("ann@work.com", "Ann Lee", 1, "people/c1"), ("ann@home.org", "Ann Lee", 1, "people/c1"),
         ("bob@x.com", "Bob", 1, ""), ("cy@x.com", "Cy", 1, "")])
check(db.execute(stmt("providerContact"), ("ann@work.com",)).fetchone() == ("ann@work.com", "Ann Lee", 1, "people/c1"),
      "one address's entry")
check(db.execute(stmt("providerContact"), ("nobody@x.com",)).fetchone() is None, "unknown address: none")
check([r[0] for r in db.execute(stmt("providerPersonAddresses"), ("people/c1",))] == ["ann@work.com", "ann@home.org"],
      "the contact's addresses, in the order given")
check(list(db.execute(stmt("providerPersonAddresses"), ("",))) == [], "no contact: no others (bob and cy aren't one person)")

db.execute(stmt("setMeta"), ("provider_contacts_synced", "1760000000.5"))
db.executescript(stmt("removeEverything"))
check(db.execute(stmt("providerContactCount")).fetchone()[0] == 0, "emptying the cache takes them")
check(db.execute(stmt("metaValue"), ("provider_contacts_synced",)).fetchone() is None, "and when they were downloaded")

old = sqlite3.connect(":memory:", isolation_level=None)
old.execute("CREATE TABLE correspondents (address TEXT PRIMARY KEY)")
old.executescript(stmt("schema"))
check(old.execute(stmt("providerContactCount")).fetchone()[0] == 0, "an older cache gains the table")

# A cache from October 19 to 26: the table without person, already downloaded.
mid = sqlite3.connect(":memory:", isolation_level=None)
mid.executescript("CREATE TABLE provider_contacts (address TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', saved INTEGER NOT NULL DEFAULT 1);"
                  "CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);"
                  "INSERT INTO provider_contacts VALUES ('a@x.com', 'Ann', 1);"
                  "INSERT INTO meta VALUES ('provider_contacts_synced', '1760000000.5');")
mid.executescript(stmt("schema"))
columns = {r[1] for r in mid.execute(stmt("providerContactColumns"))}
check("person" not in columns, "schema alone doesn't add the column")
mid.executescript(stmt("addProviderPersonColumn"))
check(mid.execute(stmt("providerContacts")).fetchall() == [("a@x.com", "Ann", 1, "")], "column added, old entries kept")
synced = mid.execute(stmt("metaValue"), ("provider_contacts_synced",)).fetchone()[0]
check(synced == "", "marked for downloading again (the app reads '' as never)")

# Sender details: mail from an address, each message once.
inbox, allmail, sent = b"INBOX", b"[Gmail]/All Mail", b"[Gmail]/Sent Mail"
def msg(folder, uid, sender, date, mid, recipients=None):
    db.execute("INSERT INTO messages (folder, uid, sender, subject, date, is_seen, is_flagged, sender_address, recipients, message_id) "
               "VALUES (?, ?, '', '', ?, 1, 0, ?, ?, ?)", (folder, uid, date, sender, recipients, mid))
msg(inbox, 1, "Ann@Work.com", 100.0, "<1@x>")
msg(allmail, 11, "ann@work.com", 100.0, "<1@x>")      # the same message in All Mail
msg(inbox, 2, "ann@work.com", 300.0, "<2@x>")
msg(inbox, 3, "ann@work.com", None, "")             # no Message-ID, no date
msg(allmail, 13, "ann@work.com", 200.0, None)
msg(inbox, 4, "joann@work.com", 900.0, "<4@x>")     # someone else
from_ann = list(db.execute(stmt("messagesFromAddress"), ("ann@work.com",)))
check(len({r[0] for r in from_ann}) == 4, f"from her: 4 messages, the All Mail copy once ({len({r[0] for r in from_ann})})")
check(max(r[1] or 0 for r in from_ann) == 300.0, "the latest")
check(len({r[0] for r in db.execute(stmt("messagesFromAddress"), ("joann@work.com",))}) == 1, "a longer address isn't hers")

# …and mail to it in Sent; the pattern is escaped as SQL.swift does it, and the caller checks
# the address is really there.
def pattern(address):
    return "%" + address.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
msg(sent, 1, "me@gmail.com", 150.0, "<s1@x>", "Ann Lee ann@work.com Bob bob@x.com")
msg(sent, 2, "me@gmail.com", 250.0, "<s2@x>", "joann@work.com")
msg(sent, 3, "me@gmail.com", 350.0, "<s3@x>", "ANN@WORK.COM")
msg(inbox, 9, "me@gmail.com", 450.0, "<s4@x>", "ann@work.com")   # not in Sent
msg(sent, 4, "me@gmail.com", 450.0, "<s5@x>", "a_b@x.com")
msg(sent, 5, "me@gmail.com", 450.0, "<s6@x>", "axb@x.com")
rows = list(db.execute(stmt("sentMentioning"), (sent, pattern("ann@work.com"))))
check(sorted(r[0] for r in rows) == ["<s1@x>", "<s2@x>", "<s3@x>"], "Sent only; LIKE also finds joann (left to the caller) and any case")
def addresses(text):   # Correspondent.addresses(inText:)
    words = re.split(r'[ ,<>;]', text)
    words = [w.strip("\"'()").lower() for w in words]
    return [w for w in words if len(w.split("@")) == 2 and w.split("@")[0] and "." in w.split("@")[1]]
kept = [r[0] for r in rows if "ann@work.com" in addresses(r[2])]
check(sorted(kept) == ["<s1@x>", "<s3@x>"], "after the caller's check: not joann")
underscored = [r[0] for r in db.execute(stmt("sentMentioning"), (sent, pattern("a_b@x.com")))]
check(underscored == ["<s5@x>"], f"_ matched literally ({underscored})")
print("ALL PASSED" if fails == 0 else f"{fails} FAILED"); sys.exit(1 if fails else 0)
