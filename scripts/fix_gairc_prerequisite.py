#!/usr/bin/env python3
"""GAAIRC prerequisite fix: Soviets/Yuri could not build the airfield.

[GAAIRC] had Prerequisite=GAREFN,GACNST (Allied refinery + Allied CC,
literal tags also present in stock Westwood rules). In this install
(CnCNet rules + Phobos/Yuri's Echo) that check is not satisfied by
NAREFN/NACNST or YAREFN/YACNST, so Soviet/Yuri sidebars never showed
the airfield, despite Owner= listing Russians and YuriCountry and despite
there being no separate Soviet/Yuri airfield BuildingType.

Fix: Prerequisite=PROC. PROC is a Westwood prerequisite category defined
in [General] (PrerequisiteProc=GAREFN,NAREFN,YAREFN), satisfied by any
side's refinery. The dropped CC prerequisite is redundant in practice:
every refinery already requires its house CC. Applied to [GAAIRC] and
[AMRADR] (same art/prerequisite pattern) in both rules twins.
Usage: python scripts\\fix_gairc_prerequisite.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
SECTIONS = ["GAAIRC", "AMRADR"]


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
    for sec in SECTIONS:
        s, e = section_range(lines, sec)
        done = False
        for i in range(s, e):
            if lines[i].strip() == "Prerequisite=PROC":
                done = True
                break
            if lines[i].strip() == "Prerequisite=GAREFN,GACNST":
                indent = lines[i][:len(lines[i]) - len(lines[i].lstrip())]
                lines[i] = f"{indent}Prerequisite=PROC\r\n"
                done = True
                break
        assert done, f"[{sec}] Prerequisite line not found / not PROC"
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    data = {n: open(os.path.join(ROOT, n), "rb").read() for n in FILES}
    assert data["rulesmd.ini"] == data["RULES_CNCNET.INI"], "rules twins differ before edit"
    text = data["rulesmd.ini"].decode("latin-1")
    new_text = fix_rules(text)
    changed = new_text != text
    print("changed:", changed)
    for sec in SECTIONS:
        s, e = section_range(new_text.splitlines(True), sec)
        for ln in new_text.splitlines(True)[s:e]:
            if ln.strip().startswith("Prerequisite="):
                print(f"[{sec}] {ln.strip()}")
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already PROC, nothing to do")
        return 0
    os.makedirs(BACKUP, exist_ok=True)
    for n in FILES:
        bak = os.path.join(BACKUP, n + ".before-prereq-fix")
        if not os.path.exists(bak):
            open(bak, "wb").write(data[n])
            print(f"backup {n} -> {bak}")
        open(os.path.join(ROOT, n), "wb").write(new_text.encode("latin-1"))
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert r1 == r2 == new_text.encode("latin-1")
    assert sha256(r1) == sha256(new_text.encode("latin-1"))
    print("verify: OK (twins identical, Prerequisite=PROC in GAAIRC+AMRADR)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
