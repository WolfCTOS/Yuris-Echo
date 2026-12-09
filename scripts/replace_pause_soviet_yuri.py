#!/usr/bin/env python3
"""Pause-menu replacement, step 2: Soviet + Yuri (Allied stays via sidec01).

Step 1 (replace_pause_allied.py) proved loose bkgdlg.shp wins in-game, but
loose plain names are global: Allied and Soviet share bkgdlg/bkgdmd/bkgdsm.
Correct coexistence is the stock mechanism: side-specific mixes.
  Allied -> sidec01.mix plain set
  Soviet -> sidec02.mix plain set
  Yuri   -> sidec03.mix / sidec02md.mix y-set (bkgdlgy/bkgdmdy/bkgdsmy)

This script builds expandmd08.mix containing nested sidec01/02/03/sidec02md
(copied entry-for-entry from cncnet.mix / ra2md.mix, only bkgd* + pals
replaced) plus top-level Yuri y-files, installs loose Yuri y-files, and
removes the loose plain Allied files (backed up first) so the sidec
mechanism is what the in-game test actually measures.

Art sources (compiled in expandmd07.mix, extracted in step 1):
  Soviet plain set: bkgdlg/bkgdmd/bkgdsm.shp + uibkgd.pal
  Yuri y-set:       bkgdlgy/bkgdmdy/bkgdsmy.shp + uibkgdy.pal
  Allied plain set: expandmd01 bkgdlg/bkgdmd/bkgdsm + uibkgd.pal
                    (== expandmd07 abkgdlgy.pcx art, verified in step 1)

expandmd07.mix and cncnet.mix are read-only here and must not change.
Usage: python scripts\\replace_pause_soviet_yuri.py [--dry-run]
"""
import hashlib
import os
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_pause_soviet_yuri_20261209")
EXTRACT07 = os.path.join(ROOT, "_backup_pause_allied_20261209", "expandmd07_extract")

PLAIN = ["bkgdlg.shp", "bkgdmd.shp", "bkgdsm.shp", "uibkgd.pal"]
YSET = ["bkgdlgy.shp", "bkgdmdy.shp", "bkgdsmy.shp", "uibkgdy.pal"]


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_file(path: str) -> bytes:
    return open(path, "rb").read()


def nested(mod: dict, base: dict, replacements: dict) -> bytes:
    out = dict(base)
    for k, v in replacements.items():
        assert k in out, f"base mix has no {k}"
        out[k] = v
    return ra2mix.write(None, file_map=out)


def main() -> int:
    dry = "--dry-run" in sys.argv
    exp07_sha = sha256(read_file(os.path.join(ROOT, "expandmd07.mix")))
    cnc_sha = sha256(read_file(os.path.join(ROOT, "cncnet.mix")))

    allied = {n: ra2mix.read(os.path.join(ROOT, "expandmd01.mix"))[n] for n in PLAIN}
    soviet = {n: read_file(os.path.join(EXTRACT07, n)) for n in PLAIN}
    yuri = {n: read_file(os.path.join(EXTRACT07, n)) for n in YSET}

    fm_cnc = ra2mix.read(os.path.join(ROOT, "cncnet.mix"))
    fm_md = ra2mix.read(os.path.join(ROOT, "ra2md.mix"))
    sidec01_base = ra2mix.read(mix_data=fm_cnc["sidec01.mix"])
    sidec02_base = ra2mix.read(mix_data=fm_cnc["sidec02.mix"])
    sidec03_base = ra2mix.read(mix_data=fm_cnc["sidec03.mix"])
    sidec02md_base = ra2mix.read(mix_data=fm_md["sidec02md.mix"])

    sov_and_yuri = {**soviet, **yuri}
    top = {
        "sidec01.mix": nested(None, sidec01_base, allied),
        "sidec02.mix": nested(None, sidec02_base, sov_and_yuri),
        "sidec03.mix": nested(None, sidec03_base, sov_and_yuri),
        "sidec02md.mix": nested(None, sidec02md_base, yuri),
        **yuri,
    }
    print("expandmd08 top-level entries:")
    for k in sorted(top):
        print(f"  {k:16} {len(top[k]):8} sha256 {sha256(top[k])[:16]}")

    # verify nested contents before writing anything anywhere
    checks = [
        ("sidec01.mix", allied), ("sidec02.mix", soviet),
        ("sidec03.mix", yuri), ("sidec02md.mix", yuri),
    ]
    for entry, want in checks:
        got = ra2mix.read(mix_data=top[entry])
        for k, v in want.items():
            assert sha256(got[k]) == sha256(v), f"{entry}/{k} mismatch"
        print(f"verify nested {entry}: OK ({len(got)} entries)")

    if dry:
        print("\n[dry-run] expandmd08 + loose changes NOT installed")
        return 0

    os.makedirs(BACKUP, exist_ok=True)

    # 1) back up current loose plain (Allied, step 1), then remove them
    loose_bak = os.path.join(BACKUP, "loose_allied_before_soviet")
    for n in PLAIN:
        p = os.path.join(ROOT, n)
        if os.path.exists(p):
            os.makedirs(loose_bak, exist_ok=True)
            data = read_file(p)
            with open(os.path.join(loose_bak, n), "wb") as f:
                f.write(data)
            os.remove(p)
            print(f"loose {n} backed up + removed")

    # 2) install loose Yuri y-files (unique names, no side conflict)
    for n in YSET:
        p = os.path.join(ROOT, n)
        if os.path.exists(p) and sha256(read_file(p)) == sha256(yuri[n]):
            print(f"loose {n}: already installed, skip")
            continue
        if os.path.exists(p):
            with open(os.path.join(BACKUP, f"loose_before_{n}"), "wb") as f:
                f.write(read_file(p))
        with open(p, "wb") as f:
            f.write(yuri[n])
        print(f"loose {n}: written ({len(yuri[n])} bytes)")

    # 3) write expandmd08.mix
    dst08 = os.path.join(ROOT, "expandmd08.mix")
    if os.path.exists(dst08):
        with open(os.path.join(BACKUP, "expandmd08_before.mix"), "wb") as f:
            f.write(read_file(dst08))
        print("previous expandmd08.mix backed up")
    ra2mix.write(dst08, file_map=top)
    print(f"expandmd08.mix written ({os.path.getsize(dst08)} bytes)")

    # 4) final verification
    fm08 = ra2mix.read(dst08)
    for entry, want in checks:
        got = ra2mix.read(mix_data=fm08[entry])
        for k, v in want.items():
            assert sha256(got[k]) == sha256(v)
    for n in YSET:
        assert sha256(read_file(os.path.join(ROOT, n))) == sha256(yuri[n])
    for n in PLAIN:
        assert not os.path.exists(os.path.join(ROOT, n)), f"loose plain {n} still present"
    assert sha256(read_file(os.path.join(ROOT, "expandmd07.mix"))) == exp07_sha
    assert sha256(read_file(os.path.join(ROOT, "cncnet.mix"))) == cnc_sha
    print("verify all: OK; expandmd07.mix + cncnet.mix unchanged: OK")
    print("backup dir:", BACKUP)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
