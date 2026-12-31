# Literals that read like English for people and aren't in the catalog yet, by file.
import json, re, sys, os, collections
catalog = set(json.load(open(sys.argv[1]))['strings'])
lit = re.compile(r'(?<!#)"((?:[^"\\\n]|\\.)*)"')
out = collections.defaultdict(list)
skip_line = re.compile(r'^\s*(///|//)|print\(|static let \w+ =\s*$|forKey:|UserDefaults|keyboardShortcut|systemName:|systemImage:|Notification\.Name\(|query\(|execute\(|\.sql|SQL\.|IMAP|"SELECT|"INSERT|"UPDATE|"DELETE|"CREATE|fatalError|assert|Logger|os_log|accessibilityIdentifier|@AppStorage\(|@SceneStorage|NSPredicate|URL\(string|\.appendingPathComponent|header\(|headers\[|contentType|mimeType|"\\r\\n"')
for path in sorted(sys.argv[2:]):
    text = open(path).read()
    in_sql = False
    for n, line in enumerate(text.split('\n'), 1):
        if skip_line.search(line): continue
        for m in lit.finditer(line):
            s = m.group(1)
            if s in catalog: continue
            letters = re.sub(r'\\\(.*?\)', '', s)
            if not re.search(r'[A-Za-z]{2,}', letters): continue
            if ' ' not in letters.strip() and not re.match(r'^[A-Z][a-z]+[.…]?$', letters): continue   # single lowercase tokens: keys
            if re.search(r'^[a-z_]+[A-Z_]|^[a-z]+\.[a-z]|@|://|^\w+=|^[A-Z_]{3,}$|\.(swift|json|plist|mbox|eml|vcf)\b', letters): continue
            out[os.path.basename(path)].append((n, s))
total = sum(len(v) for v in out.values())
for f, items in sorted(out.items(), key=lambda kv: -len(kv[1])):
    print(f"{len(items):4d} {f}")
print(total, "total")
json.dump({f: items for f, items in out.items()}, open(sys.argv[1] + '.scan.json', 'w'), indent=1)
