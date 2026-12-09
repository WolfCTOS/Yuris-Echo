#!/usr/bin/env python3
"""GAAGUN fix: enable turret + 120mm cannon instead of Vulcan2.

Root causes found by comparing with working turret buildings
([GTGCAN]/[YAGGUN] both have active Turret=yes):
  1. [GAAGUN] inherited GAPILL's commented-out ";Turret=yes" line, so the
     engine never drew/rotated the SHP turret anim.
  2. Primary=Vulcan2 (GAPILL clone) is a rapid minigun ("pif-pif-pif");
     the author FLH (220) and user request call for a single-shot cannon.
Fix inside [GAAGUN] only (both rules twins):
  ;Turret=yes -> Turret=yes, Primary=Vulcan2 -> Primary=120mm,
  + ElitePrimary=120mmE after Primary.
[120mm] is the existing Rhino tank cannon (Damage=90, ROF=65, Range=5.75).
Usage: python scripts\\fix_gaagun_turret_weapon.py [--dry-run]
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
            assert start is None, f"duplicate [{name}]"
            start = i + 1
        elif start is not None and ln.strip().startswith("["):
            return start, i
    assert start is not None, f"[{name}] not found"
    return start, len(lines)


def fix_rules(text: str) -> str:
    lines = text.splitlines(True)
    s, e = section_range(lines, "GAAGUN")
    turret_done = primary_done = elite_done = False
    for i in range(s, e):
        st = lines[i].strip()
        if st == ";Turret=yes":
            lines[i] = lines[i].replace(";Turret=yes", "Turret=yes", 1)
            turret_done = True
        elif st == "Turret=yes":
            turret_done = True
        elif st == "Primary=Vulcan2":
            lines[i] = lines[i].replace("Primary=Vulcan2", "Primary=120mm", 1)
            primary_done = True
        elif st == "Primary=120mm":
            primary_done = True
        elif st == "ElitePrimary=120mmE":
            elite_done = True
    assert turret_done and primary_done, (turret_done, primary_done)
    if not elite_done:
        s, e = section_range(lines, "GAAGUN")
        idx = next(i for i in range(s, e) if lines[i].strip() == "Primary=120mm")
        lines[idx + 1:idx + 1] = ["ElitePrimary=120mmE\r\n"]
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    data = {n: open(os.path.join(ROOT, n), "rb").read() for n in FILES}
    assert data["rulesmd.ini"] == data["RULES_CNCNET.INI"], "rules twins differ before edit"
    text = data["rulesmd.ini"].decode("latin-1")
    assert "[120mm]" in text and "[120mmE]" in text, "120mm weapon sections missing"
    new_text = fix_rules(text)
    changed = new_text != text
    lines = new_text.splitlines(True)
    s, e = section_range(lines, "GAAGUN")
    print("--- [GAAGUN] turret/weapon lines after fix ---")
    for ln in lines[s:e]:
        if any(k in ln for k in ("Turret", "Primary")):
            print(" ", ln.rstrip())
    print("changed:", changed)
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already fixed, nothing to do")
        return 0
    os.makedirs(BACKUP, exist_ok=True)
    for n in FILES:
        bak = os.path.join(BACKUP, n + ".before-turretfix")
        if not os.path.exists(bak):
            open(bak, "wb").write(data[n])
            print(f"backup {n} -> {bak}")
        open(os.path.join(ROOT, n), "wb").write(new_text.encode("latin-1"))
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert r1 == r2 == new_text.encode("latin-1")
    lines = r1.decode("latin-1").splitlines(True)
    s, e = section_range(lines, "GAAGUN")
    body = "".join(lines[s:e])
    assert "\nTurret=yes" in body or body.startswith("Turret=yes")
    assert "Primary=120mm" in body and "ElitePrimary=120mmE" in body
    assert "Vulcan2" not in body
    s, e = section_range(lines, "GAPILL")
    assert "Primary=Vulcan2" in "".join(lines[s:e]), "GAPILL accidentally changed!"
    print("verify: OK ([GAAGUN] Turret=yes + 120mm, GAPILL untouched, twins identical)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
