#!/usr/bin/env python3
"""GAPOWRB: upgrade overlay -> standalone turbine building.

Overlay attempts exhausted in this Phobos build (v0.5.0-alpha3):
explicit PowerUpNAnim (level 1 and -1, registered, YSort variants,
exact-file Image) and image-fallback (no PowerUp keys) all draw nothing
while the +100 power always applies. The upgrade-building-as-overlay
path is effectively unwired here, so GAPOWRB becomes a normal standalone
1x1 power building placed next to the plant:
  rules [GAPOWRB]: drop PowersUpBuilding/PowersUpToLevel, Sight 1->4,
    Capturable no->yes, Crewed no->yes (GAPOWR clone values restored);
    Prerequisite=GAPOWR, Cost=400, Power=100, Owner (Allied incl. EU)
    unchanged -- it still requires a plant and generates its own +100.
  art [GAPOWR]: remove the experimental PowerUp1* block entirely.
  art [GAPOWRB]: Foundation 2x2->1x1, add Buildup=GGAPOWR_B (self,
    no separate buildup file exists) and ActiveAnim=GAPOWRB /
    ActiveAnimDamaged=GAPOWRB_D with GAPOWR's ZAdjust/YSort, so the
    32-frame turbine loop plays as the building's active animation.
Registrations (410=GAPOWRB, 1084/1085 anims) and CSF name stay.
Usage: python scripts\\transform_gapowrb_standalone.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]

ACTIVE_LINES = [
    "Buildup=GGAPOWR_B",
    "ActiveAnim=GAPOWRB",
    "ActiveAnimDamaged=GAPOWRB_D",
    "ActiveAnimZAdjust=-32",
    "ActiveAnimYSort=362",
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


def edit_rules(text: str) -> str:
    lines = text.splitlines(True)
    s, e = section_range(lines, "GAPOWRB")
    if "PowersUpBuilding=" not in "".join(lines[s:e]):
        assert "Sight=4" in "".join(lines[s:e]) and "Capturable=true" in "".join(lines[s:e])
        return text  # already standalone
    out = []
    seen = set()
    for ln in lines[s:e]:
        st = ln.strip()
        if st.startswith("PowersUpBuilding=") or st.startswith("PowersUpToLevel="):
            seen.add(st.split("=")[0])
            continue
        if st == "Sight=1":
            ln = ln.replace("Sight=1", "Sight=4", 1); seen.add("sight")
        elif st == "Capturable=no":
            ln = ln.replace("Capturable=no", "Capturable=true", 1); seen.add("capturable")
        elif st == "Crewed=no":
            ln = ln.replace("Crewed=no", "Crewed=yes", 1); seen.add("crewed")
        out.append(ln)
    assert seen == {"PowersUpBuilding", "PowersUpToLevel", "sight", "capturable", "crewed"}, seen
    lines[s:e] = out
    return "".join(lines)


def edit_art(text: str) -> str:
    lines = text.splitlines(True)
    # [GAPOWR]: drop the whole PowerUp1* experiment block
    s, e = section_range(lines, "GAPOWR")
    hits = [i for i in range(s, e) if lines[i].strip().startswith("PowerUp1")]
    for i in reversed(hits):
        del lines[i]
    # [GAPOWRB]: Foundation 1x1 + active anim block after Height line
    s, e = section_range(lines, "GAPOWRB")
    for i in range(s, e):
        if lines[i].strip() == "Foundation=2x2":
            lines[i] = lines[i].replace("Foundation=2x2", "Foundation=1x1", 1)
            break
    if not any(ln.strip().startswith("ActiveAnim=") for ln in lines[s:e]):
        idx = next(i for i in range(s, e) if lines[i].strip() == "Height=4")
        lines[idx + 1:idx + 1] = [ln + "\r\n" for ln in ACTIVE_LINES]
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"]
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"]
    for n in ("gapowr_b.shp", "ggpowr_b.shp"):
        assert os.path.exists(os.path.join(ROOT, n)), f"loose missing: {n}"

    new_art = edit_art(art_data["artmd.ini"].decode("latin-1"))
    new_rules = edit_rules(rules_data["rulesmd.ini"].decode("latin-1"))
    changed = (new_art.encode("latin-1") != art_data["artmd.ini"]
               or new_rules.encode("latin-1") != rules_data["rulesmd.ini"])
    print("changed:", changed)
    al = new_art.splitlines(True)
    s, e = section_range(al, "GAPOWRB")
    print("--- [GAPOWRB] art after transform ---")
    for ln in al[s - 1:e]:
        print(" ", ascii(ln.rstrip()))
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already standalone, nothing to do")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    for n, data in {**art_data, **rules_data}.items():
        bak = os.path.join(BACKUP, n + ".before-gapowrb-standalone")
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
    assert "PowerUp1" not in "".join(al[s:e])
    s, e = section_range(al, "GAPOWRB")
    body = "".join(al[s:e])
    for need in ACTIVE_LINES + ["Foundation=1x1", "Image=GGAPOWR_B"]:
        assert need in body, need
    s, e = section_range(rl, "GAPOWRB")
    body = "".join(rl[s:e])
    assert "PowersUpBuilding" not in body and "PowersUpToLevel" not in body
    for need in ["Prerequisite=GAPOWR", "Cost=400", "Power=100", "Sight=4",
                 "Capturable=true", "Crewed=yes", "Owner=British,French,Germans,Americans,Alliance"]:
        assert need in body, need
    s, e = section_range(rl, "GAPOWR")
    assert "Upgrades=2" in "".join(rl[s:e]) and "Power=200" in "".join(rl[s:e])
    print("verify: OK (standalone GAPOWRB, GAPOWR art clean, twins identical)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
