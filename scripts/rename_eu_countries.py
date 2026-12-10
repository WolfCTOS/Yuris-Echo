#!/usr/bin/env python3
"""Rename EU country display names in the lobby side dropdown.

Display text only (translation keys INI:Sides:<Country>); Tags in
GameOptions.ini Sides list stay France/Germany/Great Britain, so flags,
selection and spawn behavior are unchanged.
  EN: France -> EU Armoured Command
      Germany -> EU Artillery Command
      Great Britain -> EU Defence Command
  RU: same keys -> Евросоюз: бронетанковое командование /
      Евросоюз: артиллерийское командование / Евросоюз: оборонное командование
EN file has no INI:Sides keys yet (English is the fallback), so they are
appended under its [Values] section. Other languages untouched.
Usage: python scripts\\rename_eu_countries.py [--dry-run]
"""
import hashlib
import os
import re
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_eu_header_20261210")
EN = os.path.join(ROOT, "Resources", "Translations", "en", "Translation.ini")
RU = os.path.join(ROOT, "Resources", "Translations", "ru", "Translation.ini")
GO = os.path.join(ROOT, "Resources", "GameOptions.ini")

EN_NEW = {
    "France": "EU Armoured Command",
    "Germany": "EU Artillery Command",
    "Great Britain": "EU Defence Command",
}
RU_NEW = {
    "France": "Евросоюз: бронетанковое командование",
    "Germany": "Евросоюз: артиллерийское командование",
    "Great Britain": "Евросоюз: оборонное командование",
}


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def set_key(text: str, country: str, value: str) -> str:
    pat = re.compile(r"(?m)^INI:Sides:" + re.escape(country) + r"=.*$")
    m = pat.search(text)
    if m:
        line = m.group(0)
        suffix = line[line.index(" ;"):] if " ;" in line else ""
        return text[:m.start()] + f"INI:Sides:{country}={value}{suffix}" + text[m.end():]
    if not text.endswith("\r\n"):
        text += "\r\n"
    return text + f"INI:Sides:{country}={value}\r\n"


def main() -> int:
    dry = "--dry-run" in sys.argv
    go_sha = sha256(open(GO, "rb").read())
    en_text = open(EN, encoding="utf-8").read()
    ru_text = open(RU, encoding="utf-8").read()
    new_en, new_ru = en_text, ru_text
    for country, value in EN_NEW.items():
        new_en = set_key(new_en, country, value)
    for country, value in RU_NEW.items():
        new_ru = set_key(new_ru, country, value)
    changed = new_en != en_text or new_ru != ru_text
    print("changed:", changed)
    for country, value in EN_NEW.items():
        print(f"EN {country} -> {value}")
    for country, value in RU_NEW.items():
        print(f"RU {country} -> {value}")
    if dry:
        print("\n[dry-run] nothing written")
        return 0
    if not changed:
        print("already renamed, nothing to do")
        return 0
    os.makedirs(BACKUP, exist_ok=True)
    for src, name, payload, enc in [
        (EN, "Translation.en.ini.before-eu-rename", en_text, "utf-8"),
        (RU, "Translation.ru.ini.before-eu-rename", ru_text, "utf-8"),
    ]:
        bak = os.path.join(BACKUP, name)
        if not os.path.exists(bak):
            open(bak, "wb").write(payload.encode(enc))
            print(f"backup {os.path.basename(src)} -> {bak}")
    open(EN, "w", encoding="utf-8", newline="").write(new_en)
    open(RU, "w", encoding="utf-8", newline="").write(new_ru)
    # verify
    assert sha256(open(GO, "rb").read()) == go_sha, "GameOptions.ini changed!"
    en_now = open(EN, encoding="utf-8").read()
    ru_now = open(RU, encoding="utf-8").read()
    for country, value in EN_NEW.items():
        assert f"INI:Sides:{country}={value}" in en_now or f"INI:Sides:{country}={value} ;" in en_now, country
    for country, value in RU_NEW.items():
        assert f"INI:Sides:{country}={value}" in ru_now, country
    assert "Sides=America,Korea,France,Germany,Great Britain" in open(GO, encoding="utf-8").read()
    print("verify: OK (display names renamed EN+RU, GameOptions/tags unchanged)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
