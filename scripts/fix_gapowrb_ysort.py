#!/usr/bin/env python3
"""Fix invisible Power Turbine overlay: PowerUp1YSort -5 -> 362.

The GAPOWR-B overlay (44x83@48,14 on the same 142x110 canvas) sits entirely
inside the base GAPOWR sprite bbox (84x92@28,14). With the forum example's
PowerUp1YSort=-5 (ground cells beside a plant) the engine draws the overlay
under the base sprite -- only the dome peeks above the roof, which reads as
"no new sprite" in game. Raising it to GAPOWR's own ActiveAnimYSort (362)
draws the overlay in the top anim layer, over the base, as the model intends.
Art twins only; rules untouched. Idempotent.
Usage: python scripts\\fix_gapowrb_ysort.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]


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
    hits = [i for i in range(s, e) if lines[i].strip().startswith("PowerUp1YSort=")]
    assert len(hits) == 1, hits
    i = hits[0]
    if lines[i].strip() == "PowerUp1YSort=362":
        return text
    assert lines[i].strip() == "PowerUp1YSort=-5", lines[i]
    lines[i] = lines[i].replace("PowerUp1YSort=-5", "PowerUp1YSort=362", 1)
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
        print("already 362, nothing to do")
        return 0
    os.makedirs(BACKUP, exist_ok=True)
    for n in ART_FILES:
        bak = os.path.join(BACKUP, n + ".before-gapowrb-ysort")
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
    assert "PowerUp1YSort=362" in "".join(al[s:e])
    print("verify: OK (PowerUp1YSort=362 in both art twins, rules untouched)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
