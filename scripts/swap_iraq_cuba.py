#!/usr/bin/env python3
"""Swap Iraq and Cuba positions in the lobby side dropdown.

GameOptions.ini Sides: ...,Libya,Iraq,Cuba,Russia,... becomes
...,Libya,Cuba,Iraq,Russia,... so the HP countries (Libya, Cuba) are
adjacent. [RandomSelectors] indices are remapped:
  Allied=0,1,2,3,4   unchanged (positions before Libya unaffected)
  Soviet=5,6,7,8     unchanged as a set (Libya/Cuba/Iraq/Russia swap
                     inside the same 5..8 range)
  Ladder=0,1,2,4,6,6,6,6,9,9,9,9 -> 0,1,2,4,7,7,7,7,9,9,9,9
                     (Iraq weight entries 6 -> 7, its new position)
Usage: python scripts\\swap_iraq_cuba.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
GO = os.path.join(ROOT, "Resources", "GameOptions.ini")
BACKUP = os.path.join(ROOT, "_backup_eu_header_20261210")

OLD_SIDES = "Sides=America,Korea,France,Germany,Great Britain,Libya,Iraq,Cuba,Russia,Yuri"
NEW_SIDES = "Sides=America,Korea,France,Germany,Great Britain,Libya,Cuba,Iraq,Russia,Yuri"
OLD_LADDER = "Ladder=0,1,2,4,6,6,6,6,9,9,9,9"
NEW_LADDER = "Ladder=0,1,2,4,7,7,7,7,9,9,9,9"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def main() -> int:
    dry = "--dry-run" in sys.argv
    data = open(GO, "rb").read()
    try:
        text = data.decode("utf-8")
        enc = "utf-8"
    except UnicodeDecodeError:
        text = data.decode("latin-1")
        enc = "latin-1"
    if NEW_SIDES in text:
        assert OLD_SIDES not in text
        print("already swapped, nothing to do")
        return 0
    assert text.count(OLD_SIDES) == 1, "Sides line not found as expected"
    assert text.count(OLD_LADDER) == 1, "Ladder line not found as expected"
    new_text = text.replace(OLD_SIDES, NEW_SIDES, 1).replace(OLD_LADDER, NEW_LADDER, 1)
    print("Sides -> ...Libya,Cuba,Iraq,Russia,Yuri")
    print(f"Ladder -> {NEW_LADDER}")
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    os.makedirs(BACKUP, exist_ok=True)
    bak = os.path.join(BACKUP, "GameOptions.ini.before-iraq-cuba-swap")
    if not os.path.exists(bak):
        open(bak, "wb").write(data)
        print(f"backup -> {bak}")
    open(GO, "wb").write(new_text.encode(enc))
    got = open(GO, "rb").read().decode(enc)
    assert NEW_SIDES in got and NEW_LADDER in got
    assert "Allied=0,1,2,3,4" in got and "Soviet=5,6,7,8" in got
    print("verify: OK (Iraq/Cuba swapped, selectors remapped)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
