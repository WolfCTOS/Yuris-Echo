#!/usr/bin/env python3
"""GAPOWRB overlay fallback: remove explicit PowerUp anims from [GAPOWR].

Diagnosis: upgrade power works, explicit PowerUp1Anim=GAPOWRB overlay
never draws in this Phobos build (v0.5.0-alpha3) despite AnimType
registration, YSort=362 and exact-file Image. Phobos docs (build 48+):
"PowerUpNAnim is now used instead of the upgrade building's image file
for upgrade animation if set" -- i.e. without PowerUpNAnim keys the
engine falls back to drawing the upgrade building's own image
([GAPOWRB] Image=GGAPOWR_B, loose ggpowr_b.shp). Tradeoff: fallback
draws a static frame instead of the looping anim.
[POWERSUP] lines removed from [GAPOWR] art only (both twins);
[GAPOWRB] rules/art and Animations registrations stay untouched.
Usage: python scripts\\fix_gapowrb_fallback.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
EXPECTED = 6  # Anim, AnimDamaged, LocXX, LocYY, LocZZ, YSort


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
    s, e = section_range(lines, "GAPOWR")
    hits = [i for i in range(s, e) if lines[i].strip().startswith("PowerUp1")]
    if not hits:
        return text
    assert len(hits) == EXPECTED, (len(hits), [lines[i].strip() for i in hits])
    for i in reversed(hits):
        del lines[i]
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"]
    rules_sha = {n: sha256(open(os.path.join(ROOT, n), "rb").read())
                 for n in ["rulesmd.ini", "RULES_CNCNET.INI"]}
    text = art_data["artmd.ini"].decode("latin-1")
    new_text = edit_art(text)
    changed = new_text != text
    print("changed:", changed)
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already no PowerUp lines, nothing to do")
        return 0
    os.makedirs(BACKUP, exist_ok=True)
    for n in ART_FILES:
        bak = os.path.join(BACKUP, n + ".before-gapowrb-fallback")
        if not os.path.exists(bak):
            open(bak, "wb").write(art_data[n])
            print(f"backup {n} -> {bak}")
        open(os.path.join(ROOT, n), "wb").write(new_text.encode("latin-1"))
    a1 = open(os.path.join(ROOT, "artmd.ini"), "rb").read()
    a2 = open(os.path.join(ROOT, "ART_CNCNET.INI"), "rb").read()
    assert a1 == a2 == new_text.encode("latin-1")
    for n, h in rules_sha.items():
        assert sha256(open(os.path.join(ROOT, n), "rb").read()) == h, f"{n} changed!"
    al = a1.decode("latin-1").splitlines(True)
    s, e = section_range(al, "GAPOWR")
    assert "PowerUp1" not in "".join(al[s:e])
    s, e = section_range(al, "GAPOWRB")
    assert "Image=GGAPOWR_B" in "".join(al[s:e])
    print("verify: OK (PowerUp1 lines removed from [GAPOWR], GAPOWRB art intact, rules untouched)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
