# show.py FILE: the scan's candidate lines in FILE (fresh scan), with their code.
import json, re, subprocess, sys, os
path = sys.argv[1]
catalog = set(json.load(open(sys.argv[2]))['strings'])
lit = re.compile(r'(?<!#)"((?:[^"\\\n]|\\.)*)"')
skip_line = re.compile(r'^\s*(///|//)|print\(|forKey:|UserDefaults|keyboardShortcut|systemName:|systemImage:|Notification\.Name\(|query\(|execute\(|SQL\.|"SELECT|"INSERT|"UPDATE|"DELETE|"CREATE|fatalError|accessibilityIdentifier|@AppStorage\(|String\(localized:')
for n, line in enumerate(open(path).read().split('\n'), 1):
    if skip_line.search(line): continue
    hits = []
    for m in lit.finditer(line):
        s = m.group(1)
        if s in catalog: continue
        letters = re.sub(r'\\\(.*?\)', '', s)
        if not re.search(r'[A-Za-z]{2,}', letters): continue
        if ' ' not in letters.strip() and not re.match(r'^[A-Z][a-z]+[.…]?$', letters): continue
        if re.search(r'^[a-z_]+[A-Z_]|^[a-z]+\.[a-z]|://|^\w+=|^[A-Z_]{3,}$', letters): continue
        hits.append(s)
    if hits: print(f"{n}: {line.strip()[:170]}")
