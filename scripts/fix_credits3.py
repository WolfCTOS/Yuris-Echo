#!/usr/bin/env python3
"""Mod Haven credits as INI comments (batch 3).

Art (both twins), inserted above the first section of each item:
  [CLG]     -> Challenger 1 & Challenger 2 MBT - mingyue (Mod Haven, Discord)
  [AMX50B]  -> AMX 50B - Voxel=yes (Mod Haven, Discord)
  [YAPOC]   -> Yuri's Apocalypse - Elevated One (Mod Haven, Discord)
  [HUMVEE]  -> Humvee - WarPhan (Mod Haven, Discord)
  [M1]      -> Allied Armaments - lmss22 (Mod Haven, Discord)
Rules (both twins), where a rules section exists:
  [CLG1] Challenger credit, [HUMVEE] Humvee credit, [AM1] Allied Armaments credit.
AMX50B and YAPOC have no rules sections under those names in this install
(art-only voxel variants), so they are credited in art only.
Comments only -- no values change. Idempotent per placement.
Usage: python scripts\\fix_credits3.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]

CREDITS = {
    "CLG": "; Challenger 1 & Challenger 2 MBT - mingyue (Mod Haven, Discord)",
    "AMX50B": "; AMX 50B - Voxel=yes (Mod Haven, Discord)",
    "YAPOC": "; Yuri's Apocalypse - Elevated One (Mod Haven, Discord)",
    "HUMVEE": "; Humvee - WarPhan (Mod Haven, Discord)",
    "M1": "; Allied Armaments - lmss22 (Mod Haven, Discord)",
}
RULES_CREDITS = {
    "CLG1": CREDITS["CLG"],
    "HUMVEE": CREDITS["HUMVEE"],
    "AM1": CREDITS["M1"],
}


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def insert_above(lines, header, credit):
    def is_header(ln):
        s = ln.strip()
        return s == header or s.startswith(header + " ") or s.startswith(header + ";") or s.startswith(header + "\t")
    idx = next(i for i, ln in enumerate(lines) if is_header(ln))
    if idx > 0 and lines[idx - 1].strip() == credit:
        return False
    lines[idx:idx] = [credit + "\r\n"]
    return True


def edit(text: str, mapping: dict) -> str:
    lines = text.splitlines(True)
    for sec, credit in mapping.items():
        insert_above(lines, f"[{sec}]", credit)
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"], "art twins differ before edit"
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"], "rules twins differ before edit"

    new_art = edit(art_data["artmd.ini"].decode("latin-1"), CREDITS)
    new_rules = edit(rules_data["rulesmd.ini"].decode("latin-1"), RULES_CREDITS)
    changed = (new_art.encode("latin-1") != art_data["artmd.ini"]
               or new_rules.encode("latin-1") != rules_data["rulesmd.ini"])
    print("changed:", changed)
    for sec, credit in CREDITS.items():
        print(f"art above [{sec}]: {credit}")
    for sec, credit in RULES_CREDITS.items():
        print(f"rules above [{sec}]: {credit}")
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already present, nothing to do")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    for n, data in {**art_data, **rules_data}.items():
        bak = os.path.join(BACKUP, n + ".before-credits3")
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
    for data, mapping in [(a1, CREDITS), (r1, RULES_CREDITS)]:
        for credit in mapping.values():
            assert credit.encode() in data, credit
    assert b"Primary=AM1Gun" in r1 and b"Voxel=yes" in a1
    print("verify: OK (all credits present in art+rules, twins identical)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
