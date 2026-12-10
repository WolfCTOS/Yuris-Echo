#!/usr/bin/env python3
"""Revert [GAPOWR] Upgrades=GAPOWRB -> Upgrades=2 (crash fix).

Crash evidence: debug/snapshot-20261210-153946/except.txt --
EXCEPTION_ACCESS_VIOLATION in Phobos BuildingClass_Unlimbo_UpgradeAnims
when placing Power Turbine, immediately after the Upgrades= list-form
change. Before that change purchases worked (power applied, no crash).
Restore the vanilla count form; upgrade power behavior is unchanged
(PowersUpBuilding on [GAPOWRB] stays). Art/rules otherwise untouched.
Usage: python scripts\\revert_gapowrb_upgrades.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def section_range(lines, name):
    hdr = f"[{name}]"
    start = None
    for i, ln in enumerate(lines):
        if ln.strip() == hdr:
            start = i + 1
        elif start is not None and ln.strip().startswith("["):
            return start, i
    assert start is not None, f"[{name}] not found"
    return start, len(lines)


def edit_rules(text: str) -> str:
    lines = text.splitlines(True)
    s, e = section_range(lines, "GAPOWR")
    hits = [i for i in range(s, e) if lines[i].strip().startswith("Upgrades=")]
    assert len(hits) == 1, hits
    i = hits[0]
    if lines[i].strip() == "Upgrades=2":
        return text
    assert lines[i].strip() == "Upgrades=GAPOWRB", lines[i]
    lines[i] = lines[i].replace("Upgrades=GAPOWRB", "Upgrades=2", 1)
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    art_sha = {n: sha256(open(os.path.join(ROOT, n), "rb").read())
               for n in ["artmd.ini", "ART_CNCNET.INI"]}
    data = {n: open(os.path.join(ROOT, n), "rb").read() for n in FILES}
    assert data["rulesmd.ini"] == data["RULES_CNCNET.INI"]
    new_text = edit_rules(data["rulesmd.ini"].decode("latin-1"))
    changed = new_text.encode("latin-1") != data["rulesmd.ini"]
    print("changed:", changed)
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already Upgrades=2, nothing to do")
        return 0
    os.makedirs(BACKUP, exist_ok=True)
    for n in FILES:
        bak = os.path.join(BACKUP, n + ".before-upgrades-revert")
        if not os.path.exists(bak):
            open(bak, "wb").write(data[n])
            print(f"backup {n} -> {bak}")
        open(os.path.join(ROOT, n), "wb").write(new_text.encode("latin-1"))
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert r1 == r2 == new_text.encode("latin-1")
    for n, h in art_sha.items():
        assert sha256(open(os.path.join(ROOT, n), "rb").read()) == h, f"{n} changed!"
    rl = r1.decode("latin-1").splitlines(True)
    s, e = section_range(rl, "GAPOWR")
    assert "Upgrades=2" in "".join(rl[s:e])
    s, e = section_range(rl, "GAPOWRB")
    body = "".join(rl[s:e])
    assert "PowersUpBuilding=GAPOWR" in body and "Power=100" in body and "Cost=400" in body
    print("verify: OK ([GAPOWR] Upgrades=2 restored, [GAPOWRB] intact, art untouched)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
