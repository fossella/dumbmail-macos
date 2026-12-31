# Lists what needs translating, numbered, for translating in chunks: each string's English
# (and its one/other forms, or its substitutions), and any comment. Writes JSON.
#   python3 scripts/l10n_export.py CATALOG OUT.json
import json, sys
catalog = json.load(open(sys.argv[1]))
items = []
for key in sorted(catalog["strings"], key=lambda k: k.lower()):
    entry = catalog["strings"][key]
    if entry.get("shouldTranslate") is False:
        continue
    item = {"id": len(items) + 1, "key": key}
    if entry.get("comment"): item["comment"] = entry["comment"]
    en = entry.get("localizations", {}).get("en", {})
    if "variations" in en:
        plural = en["variations"]["plural"]
        item["one"] = plural["one"]["stringUnit"]["value"]
        item["other"] = plural["other"]["stringUnit"]["value"]
    elif "substitutions" in en:
        item["value"] = en["stringUnit"]["value"]
        item["subs"] = {name: {"one": sub["variations"]["plural"]["one"]["stringUnit"]["value"],
                               "other": sub["variations"]["plural"]["other"]["stringUnit"]["value"]}
                        for name, sub in en["substitutions"].items()}
    items.append(item)
json.dump(items, open(sys.argv[2], "w"), ensure_ascii=False, indent=0)
print(len(items), "strings")
