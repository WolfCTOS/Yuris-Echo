#!/usr/bin/env python3
"""Patch cncnet.mix uimd.ini with SuperWeapon Sidebar sections.

Diagnosis (in-game test failed): Phobos SW sidebar keys in expandmd09.mix
uimd.ini were never read in the Yuri's Echo/CnCNet spawner launch, because
cncnet.mix carries its own top-level uimd.ini (517 bytes, [VersionInfo]/
[AdvancedCommandBar]/[Sidebar]/[ToolTips], no SuperWeaponSidebar keys) and
the spawner serves that one -- same priority trap as the pause-menu sidec
mixes. Fix: append the SW sections to the *cncnet* uimd.ini content
(preserving all CnCNet/Phobos keys already there), rewrite cncnet.mix via
temp->verify->replace (all other entries byte-identical except the XCC
database.dat index), and sync the same merged uimd.ini into expandmd09.mix
so whichever file wins in a given launch path, the config is correct.
Usage: python scripts\\fix_swside_cncnet_uimd.py [--dry-run]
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
DBDAT = "local mix database.dat"

SW_BLOCK = [
    "",
    "; SuperWeapon Sidebar (Phobos) - sprites swside03/04 in expandmd07.mix",
    "[GlobalControls]",
    "SuperWeaponSidebarKeysEnabled=true",
    "",
    "[AudioVisual]",
    "SuperWeaponSidebar.AllowByDefault=true",
    "",
    "[GDI]",
    "SuperWeaponSidebar.OnPCX=swside03on.pcx",
    "SuperWeaponSidebar.OffPCX=swside03off.pcx",
    "SuperWeaponSidebar.TopPCX=swside03top.pcx",
    "SuperWeaponSidebar.CenterPCX=swside03center.pcx",
    "SuperWeaponSidebar.BottomPCX=swside03bottom.pcx",
    "",
    "[Nod]",
    "SuperWeaponSidebar.OnPCX=swside04on.pcx",
    "SuperWeaponSidebar.OffPCX=swside04off.pcx",
    "SuperWeaponSidebar.TopPCX=swside04top.pcx",
    "SuperWeaponSidebar.CenterPCX=swside04center.pcx",
    "SuperWeaponSidebar.BottomPCX=swside04bottom.pcx",
    "",
    "[ThirdSide]",
    "SuperWeaponSidebar.OnPCX=swside04on.pcx",
    "SuperWeaponSidebar.OffPCX=swside04off.pcx",
    "SuperWeaponSidebar.TopPCX=swside04top.pcx",
    "SuperWeaponSidebar.CenterPCX=swside04center.pcx",
    "SuperWeaponSidebar.BottomPCX=swside04bottom.pcx",
    "",
]


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def holders(path):
    # Name-filtered only: scanning open_files() of every process on Windows
    # can stall for minutes (observed 2026-12-10 with the game running).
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


def merged_uimd(cnc_bytes: bytes) -> bytes:
    text = cnc_bytes.decode("latin-1")
    if "SuperWeaponSidebar" in text:
        for need in ["SuperWeaponSidebar.AllowByDefault=true",
                     "SuperWeaponSidebar.OnPCX=swside03on.pcx",
                     "SuperWeaponSidebar.OnPCX=swside04on.pcx"]:
            assert need in text, need
        return cnc_bytes
    assert "CenterPauseMenuBackground" in text, "unexpected cncnet uimd.ini (no [Sidebar] keys)"
    if not text.endswith("\r\n"):
        text += "\r\n"
    return (text + "\r\n".join(SW_BLOCK) + "\r\n").encode("latin-1")


def verify_mix(path, orig, changed_key):
    got = ra2mix.read(path)
    assert set(got) == set(orig), "top-level keys differ"
    for k in orig:
        if k == changed_key or k == DBDAT:
            continue
        assert sha256(got[k]) == sha256(orig[k]), f"entry changed: {k}"
    return got


def main() -> int:
    dry = "--dry-run" in sys.argv
    for p in (CNC, EXP09):
        h = holders(p)
        assert not h, f"{os.path.basename(p)} held by {h} -- close game/XCC first"
    fm07_sha = sha256(open(os.path.join(ROOT, "expandmd07.mix"), "rb").read())

    orig = ra2mix.read(CNC)
    merged = merged_uimd(orig["uimd.ini"])
    print(f"cncnet uimd.ini: {len(orig['uimd.ini'])} -> {len(merged)} bytes")
    assert b"CenterPauseMenuBackground" in merged
    assert b"swside03center.pcx" in merged and b"swside04center.pcx" in merged

    if dry:
        print("\n[dry-run] cncnet.mix NOT modified")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    bak = os.path.join(BACKUP, "cncnet.mix.before-swside")
    if not os.path.exists(bak):
        open(bak, "wb").write(open(CNC, "rb").read())
        print(f"backup cncnet.mix -> {bak}")

    if sha256(merged) != sha256(orig["uimd.ini"]):
        new_map = dict(orig)
        new_map["uimd.ini"] = merged
        tmp = CNC + ".swside_newtmp"
        ra2mix.write(tmp, file_map=new_map)
        verify_mix(tmp, orig, "uimd.ini")
        # pause-patch preservation spot-check: sidec01 bkgdlg is the Allied
        # YR file (621216 bytes), not the RA2 stock (630048)
        got = ra2mix.read(tmp)
        sidec01 = ra2mix.read(mix_data=got["sidec01.mix"])
        assert len(sidec01["bkgdlg.shp"]) == 621216, len(sidec01["bkgdlg.shp"])
        os.replace(tmp, CNC)
        print("cncnet.mix patched (uimd.ini merged, pause sidec intact)")
    else:
        print("cncnet uimd.ini already has SW sections, cncnet.mix untouched")

    # sync expandmd09 uimd.ini to the same merged content
    if os.path.exists(EXP09):
        fm09 = ra2mix.read(EXP09)
        if sha256(fm09.get("uimd.ini", b"")) != sha256(merged):
            bak09 = os.path.join(BACKUP, "expandmd09.mix.before-merge")
            if not os.path.exists(bak09):
                open(bak09, "wb").write(open(EXP09, "rb").read())
                print(f"backup expandmd09 -> {bak09}")
            fm09["uimd.ini"] = merged
            tmp09 = EXP09 + ".swside_newtmp"
            ra2mix.write(tmp09, file_map=fm09)
            got09 = ra2mix.read(tmp09)
            assert got09["uimd.ini"] == merged
            os.replace(tmp09, EXP09)
            print("expandmd09 uimd.ini synced to merged content")
        else:
            print("expandmd09 uimd.ini already merged")

    for p in (CNC, EXP09):
        fm = ra2mix.read(p)
        assert fm["uimd.ini"] == merged, p
    assert sha256(open(os.path.join(ROOT, "expandmd07.mix"), "rb").read()) == fm07_sha
    print("verify: OK (both uimd.ini sources carry SW sections + CnCNet [Sidebar] keys, expandmd07 unchanged)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
