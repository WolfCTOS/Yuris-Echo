#!/usr/bin/env python3
"""Raise faction icon above deployed Construction Yards by 20px.

Only the floating attach icon over a deployed CY ([MCVF1B]/[MCVF2B]/[MCVF3B]
in art, used by the MCVFB effects): YDrawOffset=-180 -> -200 in both art
twins. Undeployed-MCV icons ([MCVF1/2/3], -140) and the base slot logo
([MCVB1/2/3], SHP frame_y) are deliberately untouched -- same SHP files
serve all three roles, so no SHP edit is made here.
Usage: python scripts\\raise_mcvfb_icon.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
FILES = ["artmd.ini", "ART_CNCNET.INI"]
SECTIONS = ["MCVF1B", "MCVF2B", "MCVF3B"]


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


def edit_art(text: str) -> str:
    lines = text.splitlines(True)
    for sec in SECTIONS:
        s, e = section_range(lines, sec)
        hits = [i for i in range(s, e) if lines[i].strip().startswith("YDrawOffset=")]
        assert len(hits) == 1, (sec, hits)
        i = hits[0]
        if lines[i].strip() == "YDrawOffset=-200":
            continue
        assert lines[i].strip() == "YDrawOffset=-180", (sec, lines[i])
        lines[i] = lines[i].replace("YDrawOffset=-180", "YDrawOffset=-200", 1)
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    data = {n: open(os.path.join(ROOT, n), "rb").read() for n in FILES}
    assert data["artmd.ini"] == data["ART_CNCNET.INI"], "art twins differ before edit"
    rules_sha = {n: sha256(open(os.path.join(ROOT, n), "rb").read())
                 for n in ["rulesmd.ini", "RULES_CNCNET.INI"]}
    text = data["artmd.ini"].decode("latin-1")
    new_text = edit_art(text)
    changed = new_text != text
    lines = new_text.splitlines(True)
    for sec in SECTIONS + ["MCVF1", "MCVF2", "MCVF3"]:
        s, e = section_range(lines, sec)
        val = next(ln.strip() for ln in lines[s:e] if ln.strip().startswith("YDrawOffset="))
        print(f"[{sec}] {val}")
    print("changed:", changed)
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already -200, nothing to do")
        return 0
    os.makedirs(BACKUP, exist_ok=True)
    for n in FILES:
        bak = os.path.join(BACKUP, n + ".before-mcvfb-raise")
        if not os.path.exists(bak):
            open(bak, "wb").write(data[n])
            print(f"backup {n} -> {bak}")
        open(os.path.join(ROOT, n), "wb").write(new_text.encode("latin-1"))
    a1 = open(os.path.join(ROOT, "artmd.ini"), "rb").read()
    a2 = open(os.path.join(ROOT, "ART_CNCNET.INI"), "rb").read()
    assert a1 == a2 == new_text.encode("latin-1")
    for n, h in rules_sha.items():
        assert sha256(open(os.path.join(ROOT, n), "rb").read()) == h, f"{n} changed!"
    print("verify: OK (MCVFB sections -200, MCVF unchanged -140, twins identical, rules untouched)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
