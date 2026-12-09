#!/usr/bin/env python3
"""GAAIRC remodel (QuantumGhost, ex DD_DiamondDog Yuri airfield model).

Art files ggairc*.shp already sit in expandmd07.mix (read-only here; XCC
Mixer may hold that mix open). This script:
  1. backs up artmd.ini / ART_CNCNET.INI / rulesmd.ini / RULES_CNCNET.INI
     to _backup_gairc_20261209\\*.orig (twins must start byte-identical),
  2. rewrites art sections [GAAIRC] (Image=GGAIRC, Foundation=5x3,
     docking offsets +-400, Buildup=GGAIRCMK, Occupies, DamageFireOffsets),
     [GAAIRCBB] (+Image=GGAIRCBB, Shadow=yes), [GAAIRC_A] / [GAAIRC_B]
     (Image=GGAIRC_A/B, Normalized=no, UseNormalLight=true, LoopEnd 16/31,
     Rate=220) -- section bodies are replaced, all other bytes untouched,
     CRLF preserved (latin-1 round trip),
  3. adds AircraftDockingDir0..3 = 224,160,32,96 to rules [GAAIRC] and
     [AMRADR] (AMRADR reuses the [GAAIRC] art via Image=GAAIRC),
  4. installs loose copies of ggairc*.shp from expandmd07.mix in game root
     (verified byte-identical to the mix entries).
expandmd07.mix itself is never written. Idempotent: sections already in
target form are left alone.
Usage: python scripts\\replace_gairc_art.py [--dry-run]
"""
import hashlib
import os
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
LOOSE = ["ggairc.shp", "ggairc_a.shp", "ggairc_b.shp", "ggaircbb.shp", "ggaircmk.shp"]
DIRS = ["AircraftDockingDir0=224", "AircraftDockingDir1=160",
        "AircraftDockingDir2=32", "AircraftDockingDir3=96"]

NEW_SECTIONS = {
    "GAAIRC": [
        "Image=GGAIRC",
        "Remapable=yes",
        "Cameo=HELIICON",
        "Foundation=5x3",
        "Height=7",
        "Flat=yes ; while this is a valid BuilType flag, it does nothing.",
        "Buildup=GGAIRCMK",
        "BibShape=GAAIRCBB",
        "ZShapePointMove=100,50",
        "DemandLoadBuildup=true",
        "FreeBuildup=true",
        "NewTheater=yes",
        "DockingOffset0=-400,-320,0",
        "DockingOffset1=-400,130,0",
        "DockingOffset2=400,-320,0",
        "DockingOffset3=400,130,0",
        "ActiveAnim=GAAIRC_A",
        "ActiveAnimDamaged=GAAIRC_A",
        "ActiveAnimZAdjust=-50",
        "ActiveAnimYSort=362",
        "ActiveAnimPowered=no",
        "ActiveAnimPoweredLight=yes",
        "ActiveAnimTwo=GAAIRC_B",
        "ActiveAnimTwoDamaged=GAAIRC_B",
        "ActiveAnimTwoZAdjust=-50",
        "ActiveAnimTwoYSort=362",
        "ActiveAnimTwoPowered=no",
        "ActiveAnimTwoPoweredLight=yes",
        "CanHideThings=True",
        "CanBeHidden=False",
        "OccupyHeight=2",
        "AddOccupy1=-1,-1",
        "AddOccupy2=-1,0",
        "AddOccupy3=-2,-1",
        "AddOccupy4=-3,-2",
        "RemoveOccupy1=1,0",
        "RemoveOccupy2=2,0",
        "RemoveOccupy3=1,1",
        "RemoveOccupy4=2,2",
        "DamageFireOffset0=39,57",
        "DamageFireOffset1=-20,71",
    ],
    "GAAIRCBB": [
        "Image=GGAIRCBB",
        "Layer=ground",
        "Shadow=yes",
    ],
    "GAAIRC_A": [
        "Image=GGAIRC_A",
        "Normalized=no",
        "UseNormalLight=true",
        "LoopStart=0",
        "LoopEnd=16",
        "LoopCount=-1",
        "Rate=220",
        "Layer=ground",
    ],
    "GAAIRC_B": [
        "Image=GGAIRC_B",
        "Normalized=no",
        "UseNormalLight=true",
        "LoopStart=0",
        "LoopEnd=31",
        "LoopCount=-1",
        "Rate=220",
        "Layer=ground",
    ],
}


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def find_section(lines, name):
    """Return (start, end) line indexes of [name] body (excluding header)."""
    hdr = f"[{name}]"
    start = None
    for i, ln in enumerate(lines):
        if ln.strip() == hdr:
            assert start is None, f"duplicate section {name}"
            start = i + 1
        elif start is not None and ln.strip().startswith("["):
            return start, i
    assert start is not None, f"section {name} not found"
    return start, len(lines)


def replace_sections(text: str, sections: dict) -> str:
    lines = text.splitlines(True)
    for name, body in sections.items():
        s, e = find_section(lines, name)
        nl = "\r\n"
        new = [ln + nl for ln in body]
        lines[s:e] = new
    return "".join(lines)


def add_docking_dirs(text: str) -> str:
    lines = text.splitlines(True)
    for sec in ("GAAIRC", "AMRADR"):
        s, e = find_section(lines, sec)
        if any("AircraftDockingDir0" in ln for ln in lines[s:e]):
            continue
        idx = next(i for i in range(s, e) if lines[i].strip() == "NumberOfDocks=4")
        lines[idx + 1:idx + 1] = [d + "\r\n" for d in DIRS]
    return "".join(lines)


def section_text(text: str, name: str) -> str:
    lines = text.splitlines(True)
    s, e = find_section(lines, name)
    return "".join(lines[s:e])


def main() -> int:
    dry = "--dry-run" in sys.argv
    mix_path = os.path.join(ROOT, "expandmd07.mix")
    mix_sha_before = sha256(open(mix_path, "rb").read())

    art_bytes = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_bytes = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_bytes["artmd.ini"] == art_bytes["ART_CNCNET.INI"], "art twins differ before edit"
    assert rules_bytes["rulesmd.ini"] == rules_bytes["RULES_CNCNET.INI"], "rules twins differ before edit"

    art_text = art_bytes["artmd.ini"].decode("latin-1")
    rules_text = rules_bytes["rulesmd.ini"].decode("latin-1")

    already = "Foundation=5x3" in section_text(art_text, "GAAIRC")
    if already:
        print("[GAAIRC] already Foundation=5x3, art sections left as-is")
        new_art, new_rules = art_text, rules_text
    else:
        new_art = replace_sections(art_text, NEW_SECTIONS)
        new_rules = add_docking_dirs(rules_text)

    fm = ra2mix.read(mix_path)
    print("--- planned sections (art) ---")
    for name in NEW_SECTIONS:
        print(f"[{name}]")
        for ln in NEW_SECTIONS[name]:
            print(f"  {ln}")
    print("--- rules AircraftDockingDir ---")
    for d in DIRS:
        print(f"  {d}")
    print("--- loose files from expandmd07.mix ---")
    for n in LOOSE:
        print(f"  {n:16} {len(fm[n]):8} sha256 {sha256(fm[n])[:16]}")

    if dry:
        print("\n[dry-run] nothing written")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    for n, data in {**art_bytes, **rules_bytes}.items():
        bak = os.path.join(BACKUP, n + ".orig")
        if not os.path.exists(bak):
            open(bak, "wb").write(data)
            print(f"backup {n} -> {bak}")

    for n in ART_FILES:
        open(os.path.join(ROOT, n), "wb").write(new_art.encode("latin-1"))
    for n in RULES_FILES:
        open(os.path.join(ROOT, n), "wb").write(new_rules.encode("latin-1"))
    print("INI twins written (identical bytes to both)")

    for n in LOOSE:
        dst = os.path.join(ROOT, n)
        if os.path.exists(dst) and sha256(open(dst, "rb").read()) == sha256(fm[n]):
            print(f"loose {n}: already identical, skip")
            continue
        if os.path.exists(dst):
            open(os.path.join(BACKUP, f"loose_before_{n}"), "wb").write(open(dst, "rb").read())
            print(f"loose {n}: previous backed up")
        open(dst, "wb").write(fm[n])
        print(f"loose {n}: written")

    # verify
    a1 = open(os.path.join(ROOT, "artmd.ini"), "rb").read()
    a2 = open(os.path.join(ROOT, "ART_CNCNET.INI"), "rb").read()
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert a1 == a2 and r1 == r2, "twins diverged"
    at, rt = a1.decode("latin-1"), r1.decode("latin-1")
    for name, body in NEW_SECTIONS.items():
        got = section_text(at, name)
        for ln in body:
            assert ln.strip() in got, f"[{name}] missing {ln}"
    for sec in ("GAAIRC", "AMRADR"):
        got = section_text(rt, sec)
        for d in DIRS:
            assert d in got, f"rules [{sec}] missing {d}"
    assert "ActiveAnimThree" not in section_text(at, "GAAIRC")
    for n in LOOSE:
        assert sha256(open(os.path.join(ROOT, n), "rb").read()) == sha256(fm[n])
    assert sha256(open(mix_path, "rb").read()) == mix_sha_before
    print("verify: OK (sections, docking dirs, loose==mix, twins identical, expandmd07 unchanged)")
    print("backup dir:", BACKUP)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
