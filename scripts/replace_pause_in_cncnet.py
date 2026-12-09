#!/usr/bin/env python3
"""Pause-menu replacement, step 3: patch nested sidecXX inside cncnet.mix.

In-game result of step 2 (expandmd08.mix with nested sidec01/02):
Allied/Soviet showed vanilla RA2 backgrounds, Yuri (loose y-files) worked.
So the side mix actually served in the Yuri's Echo / CnCNet spawner launch
comes from cncnet.mix, outranking expandmd08. This script replaces only
the bkgd* entries (+ pals) inside cncnet.mix -> sidec01/02/03.mix:
  sidec01 (Allied): plain = expandmd01 Allied set (== expandmd07 abkg art)
  sidec02 (Soviet): plain = expandmd07 Soviet set, y = expandmd07 Yuri set
  sidec03 (Yuri):   plain = Soviet set (cncnet clones sidec02), y = Yuri set
Every other entry, top-level and nested, is kept byte-identical
(except the XCC 'local mix database.dat' index inside rewritten nested
mixes, which the engine ignores).

cncnet.mix is backed up first to _backup_pause_cncnet_20261209\\cncnet.mix.orig
Re-run after any CnCNet client update that overwrites cncnet.mix.
Usage: python scripts\\replace_pause_in_cncnet.py [--dry-run]
"""
import hashlib
import os
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_pause_cncnet_20261209")
EXTRACT07 = os.path.join(ROOT, "_backup_pause_allied_20261209", "expandmd07_extract")
CNC = os.path.join(ROOT, "cncnet.mix")

PLAIN = ["bkgdlg.shp", "bkgdmd.shp", "bkgdsm.shp", "uibkgd.pal"]
YSET = ["bkgdlgy.shp", "bkgdmdy.shp", "bkgdsmy.shp", "uibkgdy.pal"]
DBDAT = "local mix database.dat"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_file(path: str) -> bytes:
    return open(path, "rb").read()


def main() -> int:
    dry = "--dry-run" in sys.argv
    fm01 = ra2mix.read(os.path.join(ROOT, "expandmd01.mix"))
    allied = {n: fm01[n] for n in PLAIN}
    soviet = {n: read_file(os.path.join(EXTRACT07, n)) for n in PLAIN}
    yuri = {n: read_file(os.path.join(EXTRACT07, n)) for n in YSET}
    want = {
        "sidec01.mix": allied,
        "sidec02.mix": {**soviet, **yuri},
        "sidec03.mix": {**soviet, **yuri},
    }

    orig_sha = sha256(read_file(CNC))
    orig = ra2mix.read(CNC)
    orig_nested = {}
    for side in want:
        orig_nested[side] = ra2mix.read(mix_data=orig[side])
        missing = [k for k in want[side] if k not in orig_nested[side]]
        assert not missing, f"{side} missing {missing}"

    already = all(
        sha256(orig_nested[side][k]) == sha256(v)
        for side, reps in want.items() for k, v in reps.items()
    )
    if already:
        print(f"cncnet.mix already patched (sha256 {orig_sha[:16]}...), nothing to do")
        return 0

    new = dict(orig)
    for side, reps in want.items():
        mod = dict(orig_nested[side])
        mod.update(reps)
        new[side] = ra2mix.write(None, file_map=mod)

    tmp = os.path.join(ROOT, "cncnet.mix.pause_newtmp")
    ra2mix.write(tmp, file_map=new)

    def verify(path: str, label: str):
        got = ra2mix.read(path)
        assert set(got) == set(orig), f"{label}: top-level keys differ"
        for k in orig:
            if k in want or k == DBDAT:
                continue
            assert sha256(got[k]) == sha256(orig[k]), f"{label}: top entry {k} changed"
        for side, reps in want.items():
            g = ra2mix.read(mix_data=got[side])
            for k, v in reps.items():
                assert sha256(g[k]) == sha256(v), f"{label}: {side}/{k} mismatch"
            for k, v in orig_nested[side].items():
                if k in reps or k == DBDAT:
                    continue
                assert sha256(g[k]) == sha256(v), f"{label}: {side}/{k} changed"
        print(f"verify {label}: OK")

    verify(tmp, "temp build")
    print(f"cncnet.mix before: sha256 {orig_sha} size {os.path.getsize(CNC)}")
    print(f"new cncnet size: {os.path.getsize(tmp)}")
    if dry:
        os.remove(tmp)
        print("\n[dry-run] cncnet.mix NOT modified")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    bak = os.path.join(BACKUP, "cncnet.mix.orig")
    if not os.path.exists(bak):
        with open(bak, "wb") as f:
            f.write(read_file(CNC))
    assert sha256(read_file(bak)) == orig_sha, "backup hash mismatch"
    print(f"backup: {bak}")

    os.replace(tmp, CNC)
    verify(CNC, "installed cncnet.mix")
    print(f"cncnet.mix after: sha256 {sha256(read_file(CNC))} size {os.path.getsize(CNC)}")
    print("backup of stock cncnet.mix:", BACKUP)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
