# Merges translation chunks into a catalog. Each chunk is JSON: {"es": {"12": "…", …}, "fr": …}.
# A plain string translates a plain string (or, for a counted one, is its only form, as in
# Japanese, Chinese and Korean); {"one": …, "other": …} gives the plural forms; for strings
# with several counts, {"value": "… %#@arg2@ …", "arg2": {"one": …, "other": …} or "…"}.
# Translations go in as "needs_review": used by the app, flagged until a native speaker
# has read them.
#   python3 scripts/l10n_merge.py CATALOG EXPORT.json CHUNK.json...
import json, re, sys
catalog_path, export_path, chunks = sys.argv[1], sys.argv[2], sys.argv[3:]
catalog = json.load(open(catalog_path))
by_id = {str(item["id"]): item for item in json.load(open(export_path))}
spec = re.compile(r'%(\d+\$)?(lld|ld|d|@|f)|%#@\w+@')

def unit(text):
    return {"stringUnit": {"state": "needs_review", "value": text}}

def plural(forms):
    if isinstance(forms, str):
        return {"plural": {"other": unit(forms)}}
    return {"plural": {k: unit(v) for k, v in forms.items()}}

def placeholders(text):
    return sorted(re.sub(r'%\d+\$', '%', m.group(0)) for m in spec.finditer(text))

problems = 0
for chunk in chunks:
    for language, strings in json.load(open(chunk)).items():
        for number, translation in strings.items():
            item = by_id[number]
            entry = catalog["strings"][item["key"]]
            if "subs" in item and isinstance(translation, dict) and "%#@" not in translation["value"]:
                # No plural forms in this language: one plain sentence with every count in it.
                translation = translation["value"]
            if "subs" in item and isinstance(translation, str):
                localized = unit(translation)
                if placeholders(translation) != placeholders(item["key"]):
                    print(f"{language} #{number}: placeholders differ: {translation!r}"); problems += 1
            elif "subs" in item:
                value = translation["value"]
                localized = {"stringUnit": unit(value)["stringUnit"], "substitutions": {}}
                for name, english in item["subs"].items():
                    sub = translation.get(name, english["other"].replace("%arg", "%arg"))
                    localized["substitutions"][name] = {
                        "argNum": catalog["strings"][item["key"]]["localizations"]["en"]["substitutions"][name]["argNum"],
                        "formatSpecifier": "lld", "variations": plural(sub)}
                if placeholders(value) != placeholders(item["value"]):
                    print(f"{language} #{number}: placeholders differ: {value!r}"); problems += 1
            elif "one" in item:
                localized = {"variations": plural(translation)}
                other = translation if isinstance(translation, str) else translation["other"]
                if placeholders(other) != placeholders(item["other"]):
                    print(f"{language} #{number}: placeholders differ: {other!r}"); problems += 1
            elif isinstance(translation, dict):
                # Plural forms this language needs although English has one form.
                localized = {"variations": plural(translation)}
                if placeholders(translation["other"]) != placeholders(item["key"]):
                    print(f"{language} #{number}: placeholders differ: {translation['other']!r}"); problems += 1
            else:
                localized = unit(translation)
                if placeholders(translation) != placeholders(item["key"]):
                    print(f"{language} #{number}: placeholders differ: {translation!r}"); problems += 1
            entry.setdefault("localizations", {})[language] = localized
json.dump(catalog, open(catalog_path, "w"), ensure_ascii=False, indent=2, separators=(",", " : "))
open(catalog_path, "a").write("\n")
print(f"merged {len(chunks)} chunks; {problems} problems")
