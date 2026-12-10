#!/usr/bin/env python3
"""GAPOWRB overlay experiment: explicit PowerUp anims + level -1.

Tested so far in this Phobos build (all invisible, power always worked):
  explicit anims + level 1, with/without Animations registration,
  YSort 362, exact-file Image -- invisible;
  fallback (no PowerUp keys) + level 1 / level -1, Foundation on/off --
  invisible.
Only remaining documented combination: explicit PowerUpNAnim with
PowersUpToLevel=-1 (the vanilla forum-proven combo). Restore the
PowerUp1 block on [GAPOWR] (Anim/Damaged/Loc/YSort=362, registrations
1084/1085 already present) and align [GAPOWRB]/[GAPOWRB_D] anim sections
to the working [GAPOWR_A] pattern (DetailLevel=2; Foundation/Height on
[GAPOWRB] kept for building-art completeness). Rules untouched (already
PowersUpToLevel=-1 from the fallback step).
Usage: python scripts\\fix_gapowrb_explicit.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
POWERUP_LINES = [
    "PowerUp1Anim=GAPOWRB",
    "PowerUp1AnimDamaged=GAPOWRB_D",
    "PowerUp1LocXX=0",
    "PowerUp1LocYY=0",
    "PowerUp1LocZZ=0",
    "PowerUp1YSort=362",
]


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
    # [GAPOWR]: insert PowerUp block at end of section body if absent
    s, e = section_range(lines, "GAPOWR")
    if not any(ln.strip().startswith("PowerUp1Anim=") for ln in lines[s:e]):
        at = e
        while at > s and not lines[at - 1].strip():
            at -= 1
        lines[at:at] = [ln + "\r\n" for ln in POWERUP_LINES]
    # [GAPOWRB]/[GAPOWRB_D]: DetailLevel=2 like [GAPOWR_A]
    for sec in ("GAPOWRB", "GAPOWRB_D"):
        s, e = section_range(lines, sec)
        if not any(ln.strip().startswith("DetailLevel=") for ln in lines[s:e]):
            at = e
            while at > s and not lines[at - 1].strip():
                at -= 1
            lines[at:at] = ["DetailLevel=2\r\n"]
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"]
    rules_sha = {n: sha256(open(os.path.join(ROOT, n), "rb").read())
                 for n in ["rulesmd.ini", "RULES_CNCNET.INI"]}
    rules_text = open(os.path.join(ROOT, "rulesmd.ini"), encoding="latin-1").read()
    assert "PowersUpToLevel=-1" in rules_text, "expected level -1 from fallback2 step"

    text = art_data["artmd.ini"].decode("latin-1")
    new_text = edit_art(text)
    changed = new_text != text
    print("changed:", changed)
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already explicit, nothing to do")
        return 0
    os.makedirs(BACKUP, exist_ok=True)
    for n in ART_FILES:
        bak = os.path.join(BACKUP, n + ".before-gapowrb-explicit")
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
    body = "".join(al[s:e])
    for need in POWERUP_LINES:
        assert need in body, need
    for sec in ("GAPOWRB", "GAPOWRB_D"):
        s, e = section_range(al, sec)
        assert "DetailLevel=2" in "".join(al[s:e]), sec
    print("verify: OK (explicit PowerUp block restored, DetailLevel aligned, rules untouched)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
