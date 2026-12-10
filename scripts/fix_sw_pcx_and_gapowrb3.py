#!/usr/bin/env python3
"""SW PCX loose copies (indexed) + GAPOWRB parent Upgrades list form.

SW sidebar: Phobos PCX loader reported "PCX file not found" for every
swside04*.pcx (debug.log) although the files sit in expandmd07.mix --
in the spawner launch that mix is apparently not visible to the PCX
loader (all previously working custom assets also exist loose in root).
Fix: convert the 10 swside PCXs from expandmd07 (24-bit RGB) to indexed
8-bit PCX (256-color, dimensions unchanged) and write them loose in the
game root, where any loader path finds them.

Power Turbine overlay: power bonus works (Phobos enhancer adds
PowersUpBuilding power) but nothing draws. Phobos' current upgrade
drawing expects the parent's Upgrades= to list upgrade tags (Ares/Phobos
semantics), while GAPOWR still has the vanilla count form Upgrades=2.
Switch [GAPOWR] to Upgrades=GAPOWRB in both rules twins; keep
PowersUpBuilding=GAPOWR / PowersUpToLevel=1 on [GAPOWRB] untouched.
Usage: python scripts\\fix_sw_pcx_and_gapowrb3.py [--dry-run]
"""
import hashlib
import io
import os
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402
from PIL import Image  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_swside_20261210")
BACKUP2 = os.path.join(ROOT, "_backup_gairc_20261209")
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
PCX_NAMES = [f"swside{n}{p}.pcx" for n in ("03", "04")
             for p in ("on", "off", "top", "center", "bottom")]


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
    s, e = section_range(lines, "GAPOWR")
    hits = [i for i in range(s, e) if lines[i].strip() == "Upgrades=2"]
    if hits:
        assert len(hits) == 1
        lines[hits[0]] = lines[hits[0]].replace("Upgrades=2", "Upgrades=GAPOWRB", 1)
    else:
        assert any(ln.strip() == "Upgrades=GAPOWRB" for ln in lines[s:e]), "GAPOWR Upgrades line missing"
    return "".join(lines)


def to_indexed_pcx(rgb_bytes: bytes) -> bytes:
    im = Image.open(io.BytesIO(rgb_bytes)).convert("RGB")
    pal = im.convert("P", palette=Image.ADAPTIVE, colors=256)
    buf = io.BytesIO()
    pal.save(buf, format="PCX")
    return buf.getvalue()


def main() -> int:
    dry = "--dry-run" in sys.argv
    mix07 = os.path.join(ROOT, "expandmd07.mix")
    mix07_sha = sha256(open(mix07, "rb").read())
    fm07 = ra2mix.read(mix07)

    converted = {}
    for n in PCX_NAMES:
        assert n in fm07, f"missing in expandmd07.mix: {n}"
        idx = to_indexed_pcx(fm07[n])
        im = Image.open(io.BytesIO(idx))
        src = Image.open(io.BytesIO(fm07[n]))
        assert im.size == src.size and im.mode == "P", (n, im.size, im.mode)
        assert idx[3] == 8 and idx[65] == 1, (n, idx[3], idx[65])
        converted[n] = idx
        print(f"{n}: {len(fm07[n])} (RGB) -> {len(idx)} (indexed) {im.size}")

    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"]
    new_rules = edit_rules(rules_data["rulesmd.ini"].decode("latin-1"))

    if dry:
        print("\n[dry-run] nothing written")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    os.makedirs(BACKUP2, exist_ok=True)
    changed = new_rules.encode("latin-1") != rules_data["rulesmd.ini"]
    if changed:
        for n in RULES_FILES:
            bak = os.path.join(BACKUP2, n + ".before-swfix3")
            if not os.path.exists(bak):
                open(bak, "wb").write(rules_data[n])
                print(f"backup {n} -> {bak}")
            open(os.path.join(ROOT, n), "wb").write(new_rules.encode("latin-1"))
        print("rules twins: [GAPOWR] Upgrades=2 -> Upgrades=GAPOWRB")
    else:
        print("rules already in list form, skip")

    for n, data in converted.items():
        dst = os.path.join(ROOT, n)
        if os.path.exists(dst) and sha256(open(dst, "rb").read()) == sha256(data):
            print(f"loose {n}: already identical, skip")
            continue
        if os.path.exists(dst):
            open(os.path.join(BACKUP, f"loose_before_{n}"), "wb").write(open(dst, "rb").read())
        open(dst, "wb").write(data)
        print(f"loose {n}: written (indexed)")

    # verify
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert r1 == r2
    rl = r1.decode("latin-1").splitlines(True)
    s, e = section_range(rl, "GAPOWR")
    assert "Upgrades=GAPOWRB" in "".join(rl[s:e])
    s, e = section_range(rl, "GAPOWRB")
    body = "".join(rl[s:e])
    assert "PowersUpBuilding=GAPOWR" in body and "Power=100" in body and "Cost=400" in body
    for n, data in converted.items():
        got = open(os.path.join(ROOT, n), "rb").read()
        assert sha256(got) == sha256(data) and got[65] == 1 and got[3] == 8
    assert sha256(open(mix07, "rb").read()) == mix07_sha
    loose_uimd = open(os.path.join(ROOT, "uimd.ini"), "rb").read()
    assert b"SuperWeaponSidebar=true" in loose_uimd
    print("verify: OK (indexed loose PCXs, GAPOWR Upgrades list form, twins identical)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
