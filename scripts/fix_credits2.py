#!/usr/bin/env python3
"""Credits (Mod Haven, Discord) as INI comments: GAAGUN + MCV animations.

Art+rules (both twins, must start identical):
  - [GAAGUN]: replace the generic Made-By credit line with
    "; Allied Anti-tank Turret - QuantumGhost (Mod Haven, Discord)"
  - insert "; Animations over MCV - ppap11404 (Mod Haven, Discord)"
    above [MCVF1] in art and above [MCVF1EFF] in rules.
Wrench (hardcoded WRENCH.SHP, no INI section) and pause backgrounds
(mix files, no INI section) are credited in their docs instead:
docs/WRENCH-REPAIR-ICON-FIX.md and PAUSE-MENU-REPLACEMENT.md in the repo.
Usage: python scripts\\fix_credits2.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
OLD_GAAGUN_CREDIT = "; Gun Turret [GAAGUN] - Made By QuantumGhost (credit required per author)"
NEW_GAAGUN_CREDIT = "; Allied Anti-tank Turret - QuantumGhost (Mod Haven, Discord)"
MCV_CREDIT = "; Animations over MCV - ppap11404 (Mod Haven, Discord)"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def insert_above(lines, header, credit):
    idx = next(i for i, ln in enumerate(lines) if ln.strip() == header)
    if idx > 0 and lines[idx - 1].strip() == credit:
        return False
    lines[idx:idx] = [credit + "\r\n"]
    return True


def edit_art(text: str) -> str:
    assert text.count(OLD_GAAGUN_CREDIT) == 1, "GAAGUN credit not found once in art"
    text = text.replace(OLD_GAAGUN_CREDIT, NEW_GAAGUN_CREDIT, 1)
    lines = text.splitlines(True)
    insert_above(lines, "[MCVF1]", MCV_CREDIT)
    return "".join(lines)


def edit_rules(text: str) -> str:
    assert text.count(OLD_GAAGUN_CREDIT) == 1, "GAAGUN credit not found once in rules"
    text = text.replace(OLD_GAAGUN_CREDIT, NEW_GAAGUN_CREDIT, 1)
    lines = text.splitlines(True)
    insert_above(lines, "[MCVF1EFF]", MCV_CREDIT)
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"]
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"]

    already = NEW_GAAGUN_CREDIT.encode() in art_data["artmd.ini"] and MCV_CREDIT.encode() in art_data["artmd.ini"]
    new_art = edit_art(art_data["artmd.ini"].decode("latin-1")) if not already else art_data["artmd.ini"].decode("latin-1")
    new_rules = edit_rules(rules_data["rulesmd.ini"].decode("latin-1")) if not already else rules_data["rulesmd.ini"].decode("latin-1")
    changed = (new_art.encode("latin-1") != art_data["artmd.ini"]
               or new_rules.encode("latin-1") != rules_data["rulesmd.ini"])
    print("changed:", changed)
    print(f"GAAGUN credit -> {NEW_GAAGUN_CREDIT}")
    print(f"MCV credit    -> {MCV_CREDIT} (above [MCVF1] art / [MCVF1EFF] rules)")
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already present, nothing to do")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    for n, data in {**art_data, **rules_data}.items():
        bak = os.path.join(BACKUP, n + ".before-credits2")
        if not os.path.exists(bak):
            open(bak, "wb").write(data)
            print(f"backup {n} -> {bak}")
    for n in ART_FILES:
        open(os.path.join(ROOT, n), "wb").write(new_art.encode("latin-1"))
    for n in RULES_FILES:
        open(os.path.join(ROOT, n), "wb").write(new_rules.encode("latin-1"))

    a1 = open(os.path.join(ROOT, "artmd.ini"), "rb").read()
    a2 = open(os.path.join(ROOT, "ART_CNCNET.INI"), "rb").read()
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert a1 == a2 and r1 == r2
    for data in (a1, r1):
        assert NEW_GAAGUN_CREDIT.encode() in data
        assert OLD_GAAGUN_CREDIT.encode() not in data
        assert MCV_CREDIT.encode() in data
    assert b"YDrawOffset=-200" in a1 and b"Primary=120mm" in r1
    print("verify: OK (credits in art+rules, twins identical, values untouched)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
