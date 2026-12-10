#!/usr/bin/env python3
"""SW sidebar toggle visibility: SuperWeaponSidebar.Interval=12.

Phobos draws the on/off toggle tab immediately right of the last column
(ToggleSWButtonClass::UpdatePosition: X = backColumn.X + backColumn.Width),
and column width = 60 + Interval. With Interval unset (0) the column is
60px wide -- the 72px center PCX is cropped and the 10px toggle tab sits
flush against the cropped frame, easily missed. Interval=12 makes the
column exactly the author sprite width (72px: center 72 + top/bottom caps),
so the full frame renders and the toggle tab (green triangle strip) is
visible at x=72..82, clickable to collapse/expand the column.
Applied to the merged uimd.ini in all three sources (loose root file,
cncnet.mix entry, expandmd09.mix entry), identical bytes everywhere.
Usage: python scripts\\fix_sw_toggle_interval.py [--dry-run]
"""
import hashlib
import os
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_swside_20261210")
CNC = os.path.join(ROOT, "cncnet.mix")
EXP09 = os.path.join(ROOT, "expandmd09.mix")
LOOSE = os.path.join(ROOT, "uimd.ini")
DBDAT = "local mix database.dat"
ANCHOR = "SuperWeaponSidebar.CameoHeight=50"
NEW_LINE = "SuperWeaponSidebar.Interval=12"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def holders(path):
    import psutil
    out = []
    for p in psutil.process_iter(["pid", "name"]):
        nm = (p.info["name"] or "").lower()
        if p.info["pid"] == os.getpid() or not any(
                x in nm for x in ("gamemd", "ra2md", "xcc", "yuri", "cncnet", "syringe")):
            continue
        try:
            for f in p.open_files():
                if os.path.abspath(f.path) == os.path.abspath(path):
                    out.append((p.info["pid"], p.info["name"]))
        except Exception:
            pass
    return out


def add_interval(uimd_bytes: bytes) -> bytes:
    text = uimd_bytes.decode("latin-1")
    if NEW_LINE in text:
        return uimd_bytes
    assert ANCHOR in text, "CameoHeight anchor missing in uimd.ini"
    return text.replace(ANCHOR, ANCHOR + "\r\n" + NEW_LINE, 1).encode("latin-1")


def patch_mix(path, merged, backup_name):
    orig = ra2mix.read(path)
    if sha256(orig["uimd.ini"]) == sha256(merged):
        print(f"{os.path.basename(path)}: uimd.ini already merged, skip")
        return
    bak = os.path.join(BACKUP, backup_name)
    if not os.path.exists(bak):
        open(bak, "wb").write(open(path, "rb").read())
        print(f"backup {os.path.basename(path)} -> {bak}")
    new_map = dict(orig)
    new_map["uimd.ini"] = merged
    tmp = path + ".swtoggle_newtmp"
    ra2mix.write(tmp, file_map=new_map)
    got = ra2mix.read(tmp)
    assert set(got) == set(orig)
    for k in orig:
        if k in ("uimd.ini", DBDAT):
            continue
        assert sha256(got[k]) == sha256(orig[k]), f"{path}: entry changed unexpectedly: {k}"
    if os.path.basename(path) == "cncnet.mix":
        sidec01 = ra2mix.read(mix_data=got["sidec01.mix"])
        assert len(sidec01["bkgdlg.shp"]) == 621216, "pause patch lost!"
    os.replace(tmp, path)
    print(f"{os.path.basename(path)}: uimd.ini patched ({len(merged)} bytes)")


def main() -> int:
    dry = "--dry-run" in sys.argv
    for p in (CNC, EXP09):
        h = holders(p)
        assert not h, f"{os.path.basename(p)} held by {h} -- close game/XCC first"
    mix07_sha = sha256(open(os.path.join(ROOT, "expandmd07.mix"), "rb").read())

    loose = open(LOOSE, "rb").read()
    merged = add_interval(loose)
    assert b"SuperWeaponSidebar=true" in merged and NEW_LINE.encode() in merged

    if dry:
        print(f"merged uimd.ini would be {len(merged)} bytes (loose {len(loose)}), Interval=12")
        print("\n[dry-run] nothing written")
        return 0

    if sha256(merged) != sha256(loose):
        bak = os.path.join(BACKUP, "uimd.ini.before-interval")
        if not os.path.exists(bak):
            open(bak, "wb").write(loose)
            print(f"backup loose uimd.ini -> {bak}")
        open(LOOSE, "wb").write(merged)
        print(f"loose uimd.ini: Interval added ({len(merged)} bytes)")
    else:
        print("loose uimd.ini already has Interval=12")

    patch_mix(CNC, merged, "cncnet.mix.before-interval")
    if os.path.exists(EXP09):
        patch_mix(EXP09, merged, "expandmd09.mix.before-interval")

    assert open(LOOSE, "rb").read() == merged
    for p in (CNC, EXP09):
        assert ra2mix.read(p)["uimd.ini"] == merged, p
    assert sha256(open(os.path.join(ROOT, "expandmd07.mix"), "rb").read()) == mix07_sha
    print("verify: OK (merged uimd identical in loose+cncnet+expandmd09, expandmd07 unchanged)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
