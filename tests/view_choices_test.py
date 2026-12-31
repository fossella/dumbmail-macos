# The view_choices statements from SQL.swift (Pass 14, step 4) against SQLite: the table in
# the schema (and so in old caches), remembering HTML / plain / images, changing a choice,
# forgetting it, and keeping choices when the cache is emptied.
#   python3 -I tests/view_choices_test.py Dumbmail/SQL.swift
import re, sqlite3, sys
src = open(sys.argv[1]).read()
def stmt(name):
    m = re.search(r'static let ' + name + r' =\s*(?:"""\n(.*?)"""|"((?:[^"\\]|\\.)*)")', src, re.S)
    text = m.group(1) if m.group(1) is not None else m.group(2)
    return text.replace('\\\\', '\\')
fails = 0
def check(ok, what):
    global fails
    print("ok  " if ok else "FAIL", what); fails += 0 if ok else 1
db = sqlite3.connect(":memory:", isolation_level=None)
db.executescript(stmt("schema")); db.executescript(stmt("schema"))
def get(key): return db.execute(stmt("viewChoice"), (key,)).fetchone()
check(get("id:a@x") is None, "nothing remembered: none")
db.execute(stmt("setViewChoice"), ("id:a@x", 1, 0, 100.0))
db.execute(stmt("setViewChoice"), ("id:b@x", 0, 0, 100.0))
db.execute(stmt("setViewChoice"), ("uid:494e424f58:7", None, 1, 100.0))
check(get("id:a@x") == (1, 0) and get("id:b@x") == (0, 0), "HTML, and plain text")
check(get("uid:494e424f58:7") == (None, 1), "images with the usual version (NULL kept)")
db.execute(stmt("setViewChoice"), ("id:a@x", 1, 1, 200.0))
check(get("id:a@x") == (1, 1) and db.execute("SELECT COUNT(*) FROM view_choices").fetchone()[0] == 3, "changed in place")
db.execute(stmt("forgetViewChoice"), ("id:b@x",))
check(get("id:b@x") is None, "forgotten")
db.executescript(stmt("removeEverything"))
check(get("id:a@x") == (1, 1), "kept when the cache is emptied")
old = sqlite3.connect(":memory:", isolation_level=None)
old.execute("CREATE TABLE messages (folder BLOB, uid INTEGER)")
old.executescript(stmt("schema"))
check(old.execute(stmt("viewChoice"), ("id:a@x",)).fetchone() is None, "an older cache gains the table")
print("ALL PASSED" if fails == 0 else f"{fails} FAILED"); sys.exit(1 if fails else 0)
