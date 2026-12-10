#!/usr/bin/env python3
"""Phobos SuperWeapon Sidebar: swside03 (Allied/EU) + swside04 (Soviet/Yuri).

Sprites swside03*.pcx / swside04*.pcx already sit in expandmd07.mix
(user-placed via XCC). This script builds expandmd09.mix containing only a
modified uimd.ini: the stock file from ra2md.mix/localmd.mix (885 bytes,
AdvancedCommandBar sections preserved verbatim) plus appended Phobos
sections:
  [GlobalControls] SuperWeaponSidebarKeysEnabled=true
  [AudioVisual]    SuperWeaponSidebar.AllowByDefault=true
  [GDI]       (Allied side, incl. European houses) -> swside03*
  [Nod]       (Soviet side)                        -> swside04*
  [ThirdSide] (Yuri side)                          -> swside04*
expandmd09 uimd.ini shadows the stock one by normal mix priority, like
expandmd01 rulesmd.ini shadows localmd rules. expandmd07.mix is read-only.
Usage: python scripts\\add_swside_sidebar.py [--dry-run]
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
DST = os.path.join(ROOT, "expandmd09.mix")
SETS = {
    "GDI": "03",
    "Nod": "04",
    "ThirdSide": "04",
}
PARTS = ["on", "off", "top", "center", "bottom"]


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def build_uimd(stock_bytes: bytes) -> str:
    text = stock_bytes.decode("latin-1")
    if "SuperWeaponSidebar" in text:
        return text
    if not text.endswith("\r\n"):
        text += "\r\n"
    lines = [
        "",
        "; SuperWeapon Sidebar (Phobos) - sprites swside03/04 in expandmd07.mix",
        "[GlobalControls]",
        "SuperWeaponSidebarKeysEnabled=true",
        "",
        "[AudioVisual]",
        "SuperWeaponSidebar.AllowByDefault=true",
    ]
    for side, num in SETS.items():
        lines += ["", f"[{side}]"]
        for part in PARTS:
            key = {"on": "OnPCX", "off": "OffPCX", "top": "TopPCX",
                   "center": "CenterPCX", "bottom": "BottomPCX"}[part]
            lines.append(f"SuperWeaponSidebar.{key}=swside{num}{part}.pcx")
    lines.append("")
    return text + "\r\n".join(lines) + "\r\n"


def main() -> int:
    dry = "--dry-run" in sys.argv
    mix07 = os.path.join(ROOT, "expandmd07.mix")
    mix07_sha = sha256(open(mix07, "rb").read())
    fm07 = ra2mix.read(mix07)
    inventory = []
    for num in ("03", "04"):
        for part in PARTS:
            name = f"swside{num}{part}.pcx"
            assert name in fm07, f"missing in expandmd07.mix: {name}"
            im = Image.open(io.BytesIO(fm07[name]))
            inventory.append((name, len(fm07[name]), im.size))
    fm_md = ra2mix.read(os.path.join(ROOT, "ra2md.mix"))
    loc = ra2mix.read(mix_data=fm_md["localmd.mix"])
    stock_uimd = loc["uimd.ini"]
    new_text = build_uimd(stock_uimd)
    new_bytes = new_text.encode("latin-1")

    print("--- sprite inventory in expandmd07.mix ---")
    for name, size, dims in inventory:
        print(f"  {name:22} {size:6} bytes  {dims}")
    print("--- appended uimd.ini sections ---")
    for ln in new_text.splitlines():
        if "SuperWeaponSidebar" in ln or ln.strip() in ("[GlobalControls]", "[AudioVisual]", "[GDI]", "[Nod]", "[ThirdSide]"):
            print(" ", ln.strip())
    assert "[AdvancedCommandBar]" in new_text and "ButtonList=Team01,Team02,TypeSelect,Deploy,Guard,PlanningMode,Beacon" in new_text

    if dry:
        print("\n[dry-run] expandmd09.mix NOT written")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    stock_copy = os.path.join(BACKUP, "uimd.ini.stock")
    if not os.path.exists(stock_copy):
        open(stock_copy, "wb").write(stock_uimd)
        print(f"stock uimd.ini saved -> {stock_copy}")
    if os.path.exists(DST):
        bak = os.path.join(BACKUP, "expandmd09.mix.before-swside")
        if not os.path.exists(bak):
            open(bak, "wb").write(open(DST, "rb").read())
            print(f"previous expandmd09.mix backed up -> {bak}")

    ra2mix.write(DST, file_map={"uimd.ini": new_bytes})
    print(f"expandmd09.mix written ({os.path.getsize(DST)} bytes)")

    # verify
    fm09 = ra2mix.read(DST)
    assert "uimd.ini" in fm09
    got = fm09["uimd.ini"].decode("latin-1")
    assert got == new_text
    for side, num in SETS.items():
        for part in PARTS:
            assert f"swside{num}{part}.pcx" in got
    assert sha256(open(mix07, "rb").read()) == mix07_sha
    print("verify: OK (expandmd09 uimd.ini sections, stock AdvancedCommandBar intact, expandmd07 unchanged)")
    print("backup dir:", BACKUP)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
