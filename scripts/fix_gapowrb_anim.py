#!/usr/bin/env python3
"""Fix missing Power Turbine overlay sprite on [GAPOWR].

Root cause (verified in game): the upgrade itself works (power +100 is
applied, debug.log shows Power Turbine production), but the overlay anim
never renders because GAPOWRB was registered only in [BuildingTypes],
never in [Animations] -- the engine looks up PowerUp1Anim by AnimType
name there (compare GAPOWR_A/GAPOWR_AD at Animations 82/83).
Fix (both twins):
  rules: append GAPOWRB and GAPOWRB_D to [Animations] (next free indexes),
  art:   [GAPOWR] += PowerUp1AnimDamaged=GAPOWRB_D after PowerUp1Anim,
         new [GAPOWRB_D] anim section after [GAPOWRB]
         (same Image=GAPOWR_B frames; the model is a single 32-frame loop,
         no separate damaged frame set exists).
No values change. Usage: python scripts\\fix_gapowrb_anim.py [--dry-run]
"""
import hashlib
import os
import re
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]

DAMAGED_BODY = [
    "Image=GAPOWR_B",
    "Normalized=yes",
    "NewTheater=yes",
    "Layer=ground",
    "Start=0",
    "LoopStart=0",
    "LoopEnd=31",
    "LoopCount=-1",
    "Rate=220",
]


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


def section_exists(lines, name):
    return any(ln.strip() == f"[{name}]" for ln in lines)


def append_registration(lines, tag):
    s, e = section_range(lines, "Animations")
    entries = []
    for i in range(s, e):
        m = re.match(r"\s*(\d+)=(\S+)", lines[i])
        if m:
            entries.append((int(m.group(1)), m.group(2), i))
    if any(t == tag for _, t, _ in entries):
        return None
    mx, _, idx = max(entries)
    lines[idx + 1:idx + 1] = [f"{mx + 1}={tag}\r\n"]
    return mx + 1


def edit_rules(text: str) -> str:
    lines = text.splitlines(True)
    got = []
    for tag in ("GAPOWRB", "GAPOWRB_D"):
        n = append_registration(lines, tag)
        if n is not None:
            got.append(f"{n}={tag}")
    if got:
        print("Animations appended:", got)
    return "".join(lines)


def edit_art(text: str) -> str:
    lines = text.splitlines(True)
    s, e = section_range(lines, "GAPOWR")
    if not any(ln.strip().startswith("PowerUp1AnimDamaged=") for ln in lines[s:e]):
        idx = next(i for i in range(s, e) if lines[i].strip() == "PowerUp1Anim=GAPOWRB")
        lines[idx + 1:idx + 1] = ["PowerUp1AnimDamaged=GAPOWRB_D\r\n"]
    if not section_exists(lines, "GAPOWRB_D"):
        s, e = section_range(lines, "GAPOWRB")
        ins = ["\r\n", "[GAPOWRB_D]\r\n"] + [ln + "\r\n" for ln in DAMAGED_BODY] + ["\r\n"]
        lines[e:e] = ins
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"]
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"]

    # sanity: the pattern we mirror must hold in Animations (GAPOWR_A/AD)
    rules_text = rules_data["rulesmd.ini"].decode("latin-1")
    assert "=GAPOWR_A" in rules_text and "=GAPOWR_AD" in rules_text

    new_art = edit_art(art_data["artmd.ini"].decode("latin-1"))
    new_rules = edit_rules(rules_text)
    changed = (new_art.encode("latin-1") != art_data["artmd.ini"]
               or new_rules.encode("latin-1") != rules_data["rulesmd.ini"])
    print("changed:", changed)
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already fixed, nothing to do")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    for n, data in {**art_data, **rules_data}.items():
        bak = os.path.join(BACKUP, n + ".before-gapowrb-anim")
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
    s, e = section_range(al, "GAPOWR")
    body = "".join(al[s:e])
    assert "PowerUp1Anim=GAPOWRB" in body and "PowerUp1AnimDamaged=GAPOWRB_D" in body
    assert section_exists(al, "GAPOWRB_D")
    s, e = section_range(rl, "Animations")
    tags = [ln.strip() for ln in rl[s:e] if re.match(r"\s*\d+=", ln)]
    assert any(t.endswith("=GAPOWRB") for t in tags)
    assert any(t.endswith("=GAPOWRB_D") for t in tags)
    assert any(t.endswith("=GAPOWR_A") for t in tags)
    s, e = section_range(rl, "GAPOWRB")
    assert "Power=100" in "".join(rl[s:e]) and "PowersUpBuilding=GAPOWR" in "".join(rl[s:e])
    print("verify: OK (GAPOWRB+GAPOWRB_D registered, PowerUp1AnimDamaged wired, twins identical)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
