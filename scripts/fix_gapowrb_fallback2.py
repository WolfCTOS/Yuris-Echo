#!/usr/bin/env python3
"""GAPOWRB fallback draw, part 2: building art completeness + level -1.

Previous step removed explicit [GAPOWR] PowerUp1Anim keys so the engine
would fall back to drawing the upgrade building's own image -- but the
sprite still did not appear (no load errors in debug.log). Two remaining
mismatches vs the documented Phobos fallback configuration:
  1. [GAPOWRB] art had Foundation/Height removed (anim-only shape); as a
     *building* image fallback source it needs complete building art.
     Restore Foundation=2x2 / Height=4 (matching GAPOWR).
  2. PowersUpToLevel=1 relies on the explicit PowerUpNAnim path, which
     does not draw in this Phobos build (v0.5.0-alpha3). Phobos docs:
     "PowersUpToLevel=-1 upgrades still do not work correctly with
     PowerUpNAnim and such buildings should forgo using explicit upgrade
     animations" -- i.e. -1 + fallback image is the supported combo.
     Tradeoff: with parent Upgrades=2 the turbine becomes stackable
     (up to 2 per plant, +100 each -- same $/power ratio as the base plant).
Usage: python scripts\\fix_gapowrb_fallback2.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]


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


def edit_art(text: str) -> str:
    lines = text.splitlines(True)
    s, e = section_range(lines, "GAPOWRB")
    if any(ln.strip().startswith("Foundation=") for ln in lines[s:e]):
        return text
    idx = next(i for i in range(s, e) if lines[i].strip() == "NewTheater=no")
    lines[idx + 1:idx + 1] = ["Foundation=2x2\r\n", "Height=4\r\n"]
    return "".join(lines)


def edit_rules(text: str) -> str:
    lines = text.splitlines(True)
    s, e = section_range(lines, "GAPOWRB")
    hits = [i for i in range(s, e) if lines[i].strip() == "PowersUpToLevel=1"]
    if not hits:
        assert any(lines[i].strip() == "PowersUpToLevel=-1" for i in range(s, e))
        return text
    assert len(hits) == 1
    lines[hits[0]] = lines[hits[0]].replace("PowersUpToLevel=1", "PowersUpToLevel=-1", 1)
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"]
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"]
    # preconditions from previous steps must hold
    al = art_data["artmd.ini"].decode("latin-1").splitlines(True)
    s, e = section_range(al, "GAPOWR")
    assert "PowerUp1" not in "".join(al[s:e]), "GAPOWR still has PowerUp lines (fallback step missing)"

    new_art = edit_art(art_data["artmd.ini"].decode("latin-1"))
    new_rules = edit_rules(rules_data["rulesmd.ini"].decode("latin-1"))
    changed = (new_art.encode("latin-1") != art_data["artmd.ini"]
               or new_rules.encode("latin-1") != rules_data["rulesmd.ini"])
    print("changed:", changed)
    al = new_art.splitlines(True)
    s, e = section_range(al, "GAPOWRB")
    print("--- [GAPOWRB] art after fix ---")
    for ln in al[s - 1:e]:
        print(" ", ascii(ln.rstrip()))
    rl = new_rules.splitlines(True)
    s, e = section_range(rl, "GAPOWRB")
    for ln in rl[s:e]:
        if "PowersUp" in ln or "Power=" in ln or "Cost=" in ln:
            print("rules:", ln.strip())
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already in fallback2 config, nothing to do")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    for n, data in {**art_data, **rules_data}.items():
        bak = os.path.join(BACKUP, n + ".before-gapowrb-fallback2")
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
    al = a1.decode("latin-1").splitlines(True)
    rl = r1.decode("latin-1").splitlines(True)
    s, e = section_range(al, "GAPOWRB")
    body = "".join(al[s:e])
    assert "Foundation=2x2" in body and "Height=4" in body and "Image=GGAPOWR_B" in body
    s, e = section_range(rl, "GAPOWRB")
    body = "".join(rl[s:e])
    assert "PowersUpToLevel=-1" in body and "Power=100" in body and "Cost=400" in body
    s, e = section_range(al, "GAPOWR")
    assert "PowerUp1" not in "".join(al[s:e])
    print("verify: OK (building art complete, level=-1 fallback combo, twins identical)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
