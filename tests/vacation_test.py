"""Vacation.swift, ported: who gets an answer, and the Sieve the server gets (checked by sievelib)."""
import re, sys, datetime as dt
from sievelib.parser import Parser

swift = open(sys.argv[1]).read()
robots = re.findall(r'"([^"]+)"', re.search(r'static let robotNames = \[(.*?)\]', swift, re.S).group(1))
assert len(robots) >= 15, robots

def is_robot(address):
    local = address.lower().split("@")[0]
    for name in robots:
        if name.startswith("-"):
            if local.endswith(name): return True
        elif name.endswith("-"):
            if local.startswith(name): return True
        elif local == name or local.startswith(name + "+") or local.startswith(name + "."):
            return True
    return False

for a in ["noreply@x.com", "no-reply@x.com", "NoReply@X.com", "mailer-daemon@x", "postmaster@x", "owner-list@x",
          "list-request@x", "news-bounces@x", "noreply+abc@x", "notifications@github.com", "donotreply@bank"]:
    assert is_robot(a), a
for a in ["ann@x.com", "noreen@x.com", "bounceback.fan@x", "replyguy@x", "postmasterful@x", "notify-me-ann@x"]:
    assert not is_robot(a), a

KNOWN, LIST, UNSUB, BULK, AUTO, FEEDBACK = 1, 2, 4, 8, 16, 32
DAY = 86400
def reason(m, own, s, replied_at, now):
    sender = m["sender"].lower()
    if not sender: return "no sender"
    if sender in own: return "from you"
    if is_robot(sender): return "not a person"
    if not m["signals"] & KNOWN: return "headers not known yet"
    if m["signals"] & (LIST | BULK | AUTO | FEEDBACK | UNSUB): return "list or automatic mail"
    rec = {r.lower() for r in m["recipients"]}
    if rec and not (rec & own): return "not addressed to you"
    since = max(s.get("turned_on") or s["start"], s["start"])
    if m["date"] is not None and m["date"] < since: return "older than the vacation"
    if replied_at is not None and now - replied_at < s["days"] * DAY: return "answered recently"
    return None

own = {"me@x.com", "alias@x.com"}
now = 1_000_000_000
s = {"start": now - 5 * DAY, "turned_on": now - 2 * DAY, "days": 4}
base = {"sender": "ann@y.com", "signals": KNOWN, "recipients": ["me@x.com"], "date": now - 60}
assert reason(base, own, s, None, now) is None
assert reason({**base, "recipients": ["alias@x.com", "bob@z"]}, own, s, None, now) is None
assert reason({**base, "recipients": []}, own, s, None, now) is None       # recipients unknown: allowed
assert reason({**base, "recipients": ["team@list.org"]}, own, s, None, now) == "not addressed to you"
assert reason({**base, "sender": "Me@X.com"}, own, s, None, now) == "from you"
assert reason({**base, "signals": 0}, own, s, None, now) == "headers not known yet"
for bit in (LIST, UNSUB, BULK, AUTO, FEEDBACK):
    assert reason({**base, "signals": KNOWN | bit}, own, s, None, now) == "list or automatic mail", bit
assert reason({**base, "date": now - 3 * DAY}, own, s, None, now) == "older than the vacation"   # before turned on
assert reason({**base, "date": None}, own, s, None, now) is None
assert reason(base, own, s, now - 3 * DAY, now) == "answered recently"
assert reason(base, own, s, now - 5 * DAY, now) is None
assert reason({**base, "sender": ""}, own, s, None, now) == "no sender"
print("who gets an answer: ok")

def quote(t): return '"' + t.replace("\\", "\\\\").replace('"', '\\"') + '"'

def sieve(settings, addresses, exts, active_now=True):
    if not settings["on"] or "vacation" not in exts: return None
    dates = "date" in exts and "relational" in exts
    if not dates and not active_now: return None
    req = {"vacation"}
    opts = ":days %d" % max(1, settings["days"])
    subj = settings["subject"].strip()
    if subj: opts += " :subject " + quote(subj)
    if addresses: opts += " :addresses [" + ", ".join(map(quote, addresses)) + "]"
    action = "vacation %s %s;" % (opts, quote(settings["message"]))
    if not dates: return req, "# Vacation reply (Settings > Vacation)\n" + action
    req |= {"date", "relational"}
    tests = ['currentdate :value "ge" "date" ' + quote(settings["start"])]
    if settings.get("end"): tests.append('currentdate :value "le" "date" ' + quote(settings["end"]))
    test = tests[0] if len(tests) == 1 else "allof(" + ", ".join(tests) + ")"
    return req, "# Vacation reply (Settings > Vacation)\nif %s {\n    %s\n}" % (test, action)

# The swift has the same shape (spot-check the strings it builds).
for piece in ['":days \\(max(1, settings.days))"', '" :subject "', '" :addresses ["', 'currentdate :value \\"ge\\" \\"date\\"',
              'currentdate :value \\"le\\" \\"date\\"', '"allof("', '["vacation"]', '["date", "relational"]']:
    assert piece in swift, piece

def full(vac, rules_block=None):
    req, block = vac
    blocks = [block] + ([rules_block[1]] if rules_block else [])
    req = set(req) | (rules_block[0] if rules_block else set())
    text = "# Made by dumbmail from its rules (Settings > Rules). Changes made here are replaced.\n"
    text += "require [" + ", ".join(map(quote, sorted(req))) + "];\n\n" + "\n\n".join(blocks) + "\n"
    return text

messages = ["I'm away until Monday.", 'Back on the 20th.\nFor urgent things, call "Sam" at x123.\n\\o/ Thanks!',
            "Ünïcödé: café, 日本語", "Line with a trailing backslash \\", ""]
subjects = ["", "Out of office", 'Away: "really"']
count = 0
for exts in [{"vacation"}, {"vacation", "date", "relational"}, {"vacation", "fileinto", "date", "relational", "imap4flags"}]:
    for msg in messages:
        for subj in subjects:
            for end in [None, "2026-10-20"]:
                st = {"on": True, "days": 4, "subject": subj, "message": msg, "start": "2026-10-12", "end": end}
                vac = sieve(st, ["me@x.com", "alias@x.com"], exts)
                rules = ({"fileinto"}, '# News\nif header :contains "subject" "news" {\n    fileinto "News";\n}') if "fileinto" in exts else None
                text = full(vac, rules)
                p = Parser()
                assert p.parse(text), (p.error, text)
                count += 1
assert sieve({"on": False, "days": 4, "subject": "", "message": "x", "start": "2026-10-12"}, [], {"vacation"}) is None
assert sieve({"on": True, "days": 4, "subject": "", "message": "x", "start": "2026-10-12"}, [], {"fileinto"}) is None
assert sieve({"on": True, "days": 4, "subject": "", "message": "x", "start": "2026-10-12"}, [], {"vacation"}, active_now=False) is None
assert sieve({"on": True, "days": 0, "subject": "", "message": "x", "start": "2026-10-12"}, [], {"vacation"})[1].count(":days 1") == 1
print("sieve scripts: %d parsed by sievelib" % count)
print("all checks passed")
