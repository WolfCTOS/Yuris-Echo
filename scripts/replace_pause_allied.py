#!/usr/bin/env python3
"""Pause-menu replacement, step 1: Allied.

Source art lives in expandmd07.mix (abkgdlgy.pcx, 856x736).
That PCX is byte-identical to the one in stock expandmd01.mix, and the
Westwood-compiled SHPs in expandmd01.mix decode pixel-identically to it
(verified: only 4 pixels differ by >8/255, 6-bit palette rounding).
So the Allied compiled set is taken from expandmd01.mix:
  bkgdlg.shp (1024+, 856x736), bkgdmd.shp (800x600), bkgdsm.shp (640x480),
  uibkgd.pal
and installed as LOOSE files in the game root. Rationale (MCVF precedent,
docs/MCVF-LOGO-FIX.md): in this install the engine takes SHPs from loose
root files, not from expandmd07.mix. expandmd07.mix itself is NOT touched
(XCC Mixer may hold it open; replacing it under XCC can lose work).

Before installing, every bkgd* entry of expandmd07.mix is extracted
(read-only) into _backup_pause_allied_20261209\\expandmd07_extract\\ so the
Soviet (plain bkgdlg/bkgdmd/bkgdsm) and Yuri (bkgdlgy/bkgdmdy/bkgdsmy)
sets already compiled there survive for the following steps.

Temporary side effect: loose bkgdlg.shp is global, so Soviet pause will
show the Allied eagle until the Soviet step. Yuri uses *-y names, unaffected.

Usage: python scripts\\replace_pause_allied.py [--dry-run]
"""
import hashlib
import os
import statistics
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_pause_allied_20261209")
EXTRACT = os.path.join(BACKUP, "expandmd07_extract")

ALLIED_FILES = ["bkgdlg.shp", "bkgdmd.shp", "bkgdsm.shp", "uibkgd.pal"]
EXPAND07_BKGD = [
    "abkgdlgy.pcx", "sbkgdlgy.pcx", "ybkgdlgy.pcx",
    "bkgdlg.shp", "bkgdmd.shp", "bkgdsm.shp", "uibkgd.pal",
    "bkgdlgy.shp", "bkgdmdy.shp", "bkgdsmy.shp", "uibkgdy.pal",
]


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def main() -> int:
    dry = "--dry-run" in sys.argv
    exp07_path = os.path.join(ROOT, "expandmd07.mix")
    exp01_path = os.path.join(ROOT, "expandmd01.mix")
    mix_sha_before = sha256(open(exp07_path, "rb").read())

    fm07 = ra2mix.read(exp07_path)
    fm01 = ra2mix.read(exp01_path)

    print(f"expandmd07.mix sha256 (must not change): {mix_sha_before}")
    print("\n--- expandmd07 bkgd* extraction (read-only) ---")
    for name in EXPAND07_BKGD:
        data = fm07[name]
        print(f"  {name:16} {len(data):7}  sha256 {sha256(data)[:16]}")
        if not dry:
            os.makedirs(EXTRACT, exist_ok=True)
            with open(os.path.join(EXTRACT, name), "wb") as f:
                f.write(data)

    print("\n--- Allied compiled set from expandmd01 (== expandmd07 abkgdlgy.pcx art) ---")
    for name in ALLIED_FILES:
        data = fm01[name]
        print(f"  {name:16} {len(data):7}  sha256 {sha256(data)[:16]}")

    if dry:
        print("\n[dry-run] no loose files written")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    print("\n--- installing loose files in game root ---")
    changed = []
    for name in ALLIED_FILES:
        data = fm01[name]
        dst = os.path.join(ROOT, name)
        if os.path.exists(dst):
            old = open(dst, "rb").read()
            if sha256(old) == sha256(data):
                print(f"  {name}: already installed, skip")
                continue
            bak = os.path.join(BACKUP, f"loose_before_allied_{name}")
            with open(bak, "wb") as f:
                f.write(old)
            print(f"  {name}: existing loose backed up -> {bak}")
        with open(dst, "wb") as f:
            f.write(data)
        changed.append(name)
        print(f"  {name}: written ({len(data)} bytes)")

    # verify
    for name in ALLIED_FILES:
        got = sha256(open(os.path.join(ROOT, name), "rb").read())
        want = sha256(fm01[name])
        status = "OK" if got == want else "MISMATCH"
        print(f"verify {name}: {status}")
        assert got == want

    mix_sha_after = sha256(open(exp07_path, "rb").read())
    print(f"\nexpandmd07.mix sha256 after:  {mix_sha_after}")
    assert mix_sha_after == mix_sha_before, "expandmd07.mix changed!"
    print("expandmd07.mix unchanged: OK")
    print("backup/extract dir:", BACKUP)
    print("installed:", changed or "(nothing new)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
