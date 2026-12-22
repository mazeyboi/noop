"""Frida 5.5 (DTU Foedevareinstituttet, CC-BY 4.0, doi 10.11583/DTU.29500682) -> frida_foods.json.
Usage: python -X utf8 -I Packages/NOOPExtras/Tools/build_frida_foods.py Frida_5.5_Dataset.xlsx Packages/NOOPExtras/Sources/NOOPExtras/Resources/frida_foods.json
Per 100 g. Keys: i id, n Danish name, e English name, k kcal, p protein, c available carbs, f fat, fi fibre,
s sugars, sa salt, al alcohol, ca caffeine mg."""
import json, sys, openpyxl

COLS = {"k": "Energy (kcal)", "p": "Protein", "c": "Available carbohydrates", "f": "Fat", "fi": "Dietary fibre",
        "s": "Sum sugars", "sa": "Salt labelling", "al": "Alcohol", "ca": "Caffeine"}
UNITS = {"Energy (kcal)": "kcal/100 g", "Caffeine": "mg/100g"}

def convert(src):
    rows = list(openpyxl.load_workbook(src, read_only=True)["Data_Table"].iter_rows(values_only=True))
    en, units = rows[1], rows[2]
    ix = {k: en.index(v) for k, v in COLS.items()}
    for k, i in ix.items():
        want = UNITS.get(COLS[k], "g/100g")
        assert units[i] == want, (COLS[k], units[i])
    out = []
    for r in rows[4:]:
        if not r[0] or r[ix["k"]] in (None, ""):
            continue
        row = {"i": int(r[2]), "n": r[0].strip()}
        if r[1]: row["e"] = r[1].strip()
        for k, i in ix.items():
            v = r[i]
            if isinstance(v, (int, float)) and (v or k in "kpcf"):
                row[k] = round(float(v), 2)
        out.append(row)
    return out

if __name__ == "__main__":
    foods = convert(sys.argv[1])
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        json.dump(foods, f, ensure_ascii=False, separators=(",", ":"))
    print(len(foods), "foods")
