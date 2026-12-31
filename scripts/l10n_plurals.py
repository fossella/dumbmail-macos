# Gives every catalog string with a count before a noun ("%lld messages") English one/other
# forms, the way Xcode's "Vary by Plural" writes them: one count, plural variations on the
# string; several counts, a substitution per counted noun. Run after syncing; strings that
# already have English variations are left alone.
#   python3 scripts/l10n_plurals.py Dumbmail/Localizable.xcstrings
import json, re, sys
path = sys.argv[1]
catalog = json.load(open(path))
SINGULAR = {"messages": "message", "Messages": "Message", "accounts": "account", "addresses": "address",
            "attachments": "attachment", "rules": "rule", "days": "day", "years": "year", "months": "month",
            "minutes": "minute", "hours": "hour", "senders": "sender", "keys": "key", "certificates": "certificate",
            "conversations": "conversation", "checks": "check", "files": "file", "People": "Person", "people": "person",
            "trackers": "tracker", "replies": "reply", "words": "word"}
ADJECTIVES = {"older", "new", "snoozed", "likely", "misspelled", "PGP", "private", "S/MIME", "vacation"}
AGREEMENT = [("are back", "is back"), ("are never suggested", "is never suggested"),
             ("with their private keys", "with its private key")]
spec = re.compile(r'%(\d+\$)?(lld|ld|d|@|f|\.\d+f)')

def counted(rest):
    """The noun phrase after a count, and its singular, or None."""
    words = rest.split(' ')
    phrase = []
    for word in words[1:6]:
        bare = word.rstrip('.,:;?!…)')
        phrase.append(word)
        if bare in SINGULAR:
            # Punctuation after the noun stays in the sentence, not in the counted phrase.
            text = ' '.join(phrase[:-1] + [bare])
            one = ' '.join(phrase[:-1] + [SINGULAR[bare]])
            return text, one
        if bare not in ADJECTIVES:
            return None
    return None

changed = 0
for key, entry in catalog["strings"].items():
    if "%lld" not in key or entry.get("shouldTranslate") is False:
        continue
    en = entry.setdefault("localizations", {}).get("en", {})
    if "variations" in en or "substitutions" in en:
        continue
    specs = list(spec.finditer(key))
    plurals = []   # (spec match, phrase, singular phrase)
    for m in specs:
        if m.group(2) != "lld":
            continue
        found = counted(key[m.end():])
        if found:
            plurals.append((m, *found))
    if not plurals:
        continue
    def agree(text):
        for many, one in AGREEMENT:
            text = text.replace(many, one)
        return text
    if len(specs) == 1:
        m, phrase, one = plurals[0]
        singular = agree(key[:m.end()] + key[m.end():].replace(phrase, one, 1))
        en = {"variations": {"plural": {
            "one": {"stringUnit": {"state": "translated", "value": singular}},
            "other": {"stringUnit": {"state": "translated", "value": key}}}}}
    else:
        # Several arguments: number them, and put each counted noun in a substitution.
        value, last, subs = "", 0, {}
        for number, m in enumerate(specs, 1):
            value += key[last:m.start()]
            match = next((p for p in plurals if p[0] is m), None)
            if match:
                _, phrase, one = match
                name = f"arg{number}"
                subs[name] = {"argNum": number, "formatSpecifier": "lld", "variations": {"plural": {
                    "one": {"stringUnit": {"state": "translated", "value": "%arg " + agree(one)}},
                    "other": {"stringUnit": {"state": "translated", "value": "%arg " + phrase}}}}}
                value += f"%#@{name}@"
                last = m.end() + 1 + len(phrase)
            else:
                value += f"%{number}${m.group(2)}"
                last = m.end()
        value += key[last:]
        en = {"stringUnit": {"state": "translated", "value": value}, "substitutions": subs}
    entry["localizations"]["en"] = en
    changed += 1
json.dump(catalog, open(path, "w"), ensure_ascii=False, indent=2, separators=(",", " : "))
open(path, "a").write("\n")
print(f"{path}: plural forms for {changed} strings")
