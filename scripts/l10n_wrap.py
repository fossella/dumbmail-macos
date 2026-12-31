# wrap.py FILE SPEC...: on each line in SPEC (12, 14-20), wraps string literals that read like
# English (as scan.py judges) in String(localized: …). Skips literals already inside
# String(localized:, LocalizedStringKey contexts are left to the caller. Prints what it did.
import re, sys
path = sys.argv[1]
lines = open(path).read().split('\n')
wanted = set()
for spec in sys.argv[2:]:
    if '-' in spec:
        a, b = spec.split('-'); wanted.update(range(int(a), int(b) + 1))
    else:
        wanted.add(int(spec))
lit = re.compile(r'(?<![#\\])"((?:[^"\\\n]|\\.)*)"')
def english(s):
    letters = re.sub(r'\\\(.*?\)', '', s)
    return re.search(r'[A-Za-z]{2,}', letters) is not None
changed = 0
nested = re.compile(r'\\\([^)]*"')
for n in sorted(wanted):
    line = lines[n - 1]
    if nested.search(line):
        print(f"  line {n}: a literal inside an interpolation; do it by hand: {line.strip()[:100]}")
        continue
    out, last = [], 0
    for m in lit.finditer(line):
        before = line[:m.start()]
        if not english(m.group(1)) or before.rstrip().endswith('String(localized:') or before.rstrip().endswith('LocalizedStringResource('):
            continue
        # Inside an interpolation \( … "x" … ) of another literal: leave it.
        if before.count('"') % 2 == 1:
            continue
        out.append(line[last:m.start()]); out.append('String(localized: ' + m.group(0) + ')'); last = m.end()
        changed += 1
    out.append(line[last:])
    lines[n - 1] = ''.join(out)
open(path, 'w').write('\n'.join(lines))
print(f"{path}: {changed} wrapped")
