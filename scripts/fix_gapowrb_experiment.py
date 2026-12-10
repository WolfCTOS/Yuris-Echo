#!/usr/bin/env python3
"""GAPOWRB overlay experiment: GAPLUG-style PowerUp keys on [GAPOWR].

Current state (fallback): no PowerUp keys on [GAPOWR], GAPOWRB level=-1,
sprite still not drawn. This restores explicit anims with the values used
by the in-file [GAPLUG] example (LocZZ=-30), leaves YSort unset (engine
default sorting), and adds PowerUp1Powered=no (draw regardless of the
parent's powered state; GAPOWR_A smoke uses ActiveAnimPowered=false the
same way). Rules/art [GAPOWRB] sections untouched.
Usage: python scripts\\fix_gapowrb_experiment.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
LINES = [
    "PowerUp1Anim=GAPOWRB",
    "PowerUp1AnimDamaged=GAPOWRB_D",
    "PowerUp1LocXX=0",
    "PowerUp1LocYY=0",
    "PowerUp1LocZZ=-30",
    "PowerUp1Powered=no",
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
    s, e = section_range(lines, "GAPOWR")
    if any(ln.strip().startswith("PowerUp1Anim=") for ln in lines[s:e]):
        # already explicit: verify LocZZ/Powered values, fix them in place
        for i in range(s, e):
            st = lines[i].strip()
            if st.startswith("PowerUp1LocZZ="):
                lines[i] = lines[i].replace(st, "PowerUp1LocZZ=-30", 1)
            if st.startswith("PowerUp1YSort="):
                lines[i] = ""
        if not any(ln.strip() == "PowerUp1Powered=no" for ln in lines[s:e]):
            idx = next(i for i in range(s, e) if lines[i].strip() == "PowerUp1LocZZ=-30")
            lines[idx + 1:idx + 1] = ["PowerUp1Powered=no\r\n"]
        return "".join(lines)
    at = e
    while at > s and not lines[at - 1].strip():
        at -= 1
    lines[at:at] = [ln + "\r\n" for ln in LINES]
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
    al = new_text.splitlines(True)
    s, e = section_range(al, "GAPOWR")
    for ln in al[s:e]:
        if "PowerUp" in ln:
            print(" ", ln.strip())
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already in experiment config, nothing to do")
        return 0
    os.makedirs(BACKUP, exist_ok=True)
    for n in ART_FILES:
        bak = os.path.join(BACKUP, n + ".before-gapowrb-experiment")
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
    for need in LINES:
        assert need in body, need
    assert "PowerUp1YSort" not in body
    print("verify: OK (PowerUp block restored with LocZZ=-30/Powered=no, no YSort, rules untouched)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
