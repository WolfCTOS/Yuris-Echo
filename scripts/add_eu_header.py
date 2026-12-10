#!/usr/bin/env python3
"""Insert 'European Union' header into the lobby side dropdown.

Resources/GameOptions.ini [General] Sides list drives the CnCNet/Yuri's
Echo lobby side dropdown. Inserting 'European Union' between Korea and
France shifts every later position by +1, so [RandomSelectors] indexes
are remapped in the same edit:
  Allied (America,Korea,France,Germany,Great Britain): 0,1,2,3,4 -> 0,1,3,4,5
  Soviet (Libya,Iraq,Cuba,Russia):                     5,6,7,8   -> 6,7,8,9
  Ladder (0,1,2,4,6x4,9x4):                            -> 0,1,3,5,9x4,10x4
Russian translation INI:Sides:European Union=Евросоюз is added after the
France line in Resources/Translations/ru/Translation.ini (other
languages fall back to the English name).
WARNING: whether the client renders a list entry as a non-selectable
header or as a normal selectable side is client-code behavior -- test in
the lobby first and do not launch a game with the header selected.
Usage: python scripts\\add_eu_header.py [--dry-run]
"""
import os
import re
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_eu_header_20261210")
GO = os.path.join(ROOT, "Resources", "GameOptions.ini")
RU = os.path.join(ROOT, "Resources", "Translations", "ru", "Translation.ini")

OLD_SIDES = "Sides=America,Korea,France,Germany,Great Britain,Libya,Iraq,Cuba,Russia,Yuri"
NEW_SIDES = "Sides=America,Korea,European Union,France,Germany,Great Britain,Libya,Iraq,Cuba,Russia,Yuri"
SELECTORS = [
    ("Allied=0,1,2,3,4", "Allied=0,1,3,4,5"),
    ("Soviet=5,6,7,8", "Soviet=6,7,8,9"),
    ("Ladder=0,1,2,4,6,6,6,6,9,9,9,9", "Ladder=0,1,3,5,9,9,9,9,10,10,10,10"),
]
RU_LINE = "INI:Sides:European Union=\u0415\u0432\u0440\u043e\u0441\u043e\u044e\u0437 ; European Union"


def edit_gameoptions(text: str) -> str:
    if NEW_SIDES in text:
        return text
    assert text.count(OLD_SIDES) == 1, "Sides line not found as expected"
    text = text.replace(OLD_SIDES, NEW_SIDES, 1)
    for old, new in SELECTORS:
        if text.count(old) == 1:
            text = text.replace(old, new, 1)
        else:
            assert new in text, f"selector neither old nor new: {old}"
    return text


def edit_ru(data: bytes) -> bytes:
    for enc in ("utf-8", "cp1251"):
        try:
            text = data.decode(enc)
            break
        except UnicodeDecodeError:
            continue
    else:
        raise AssertionError("ru Translation.ini: unknown encoding")
    if "INI:Sides:European Union=" in text:
        return data
    m = re.search(r"(?m)^INI:Sides:France=.*$", text)
    assert m, "France line not found in ru Translation.ini"
    nl = "\r\n" if "\r\n" in text else "\n"
    text = text[:m.end()] + nl + RU_LINE + text[m.end():]
    return text.encode(enc)


def main() -> int:
    dry = "--dry-run" in sys.argv
    go_data = open(GO, "rb").read()
    ru_data = open(RU, "rb").read()
    try:
        go_text = go_data.decode("utf-8")
        enc_go = "utf-8"
    except UnicodeDecodeError:
        go_text = go_data.decode("latin-1")
        enc_go = "latin-1"
    new_go = edit_gameoptions(go_text)
    new_ru = edit_ru(ru_data)
    changed = new_go.encode(enc_go) != go_data or new_ru != ru_data
    print("changed:", changed)
    for ln in new_go.splitlines():
        if ln.startswith(("Sides=", "Allied=", "Soviet=", "Ladder=")):
            print(" ", ln)
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already present, nothing to do")
        return 0
    os.makedirs(BACKUP, exist_ok=True)
    for src, dst_name, payload in [
        (GO, "GameOptions.ini.before-eu", go_data),
        (RU, "Translation.ru.ini.before-eu", ru_data),
    ]:
        bak = os.path.join(BACKUP, dst_name)
        if not os.path.exists(bak):
            open(bak, "wb").write(payload)
            print(f"backup -> {bak}")
    open(GO, "wb").write(new_go.encode(enc_go))
    open(RU, "wb").write(new_ru)
    # verify
    got_go = open(GO, "rb").read().decode(enc_go)
    assert NEW_SIDES in got_go
    for _, new in SELECTORS:
        assert new in got_go
    got_ru = open(RU, "rb").read()
    assert RU_LINE.encode("utf-8") in got_ru or RU_LINE.encode("cp1251") in got_ru
    print("verify: OK (Sides + selectors remapped, RU translation added)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
