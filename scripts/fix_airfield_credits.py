#!/usr/bin/env python3
"""Per-airfield author credits as INI comments (art + rules, both twins).

Allied [GAAIRC]:  Please credit to DD_DiamondDog and <CN chars> for original
                  model and QuantumGhost for remake
Soviet [NAAIRC]:  Please credit to @Catlovers (xuetianyi, per source pack
                  header) for original model and QuantumGhost for remake
Yuri [YAAIRF]:    Credits to 4SG for some materials; Made By Quantum Ghost

Existing credit lines above [NAAIRC]/[YAAIRF] are replaced, [GAAIRC] gets a
new line inserted above its header. Comments only -- no values change.
Chinese characters in the Allied line are written as UTF-8 bytes (INI
comments are ignored by the engine; files are otherwise latin-1 round-tripped).
Usage: python scripts\\fix_airfield_credits.py [--dry-run]
"""
import hashlib
import os
import sys

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]

CREDITS = {
    "GAAIRC": "; Allied Airfield - Please credit to DD_DiamondDog and \u65ad\u7f6a\u4e4b\u7a7c for original model and QuantumGhost for remake",
    "NAAIRC": "; Soviet Airfield - Please credit to @Catlovers (xuetianyi) for original model and QuantumGhost for remake",
    "YAAIRF": "; Yuri Airfield - Credits to 4SG for some materials; Made By Quantum Ghost",
}


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def latin1_line(text: str) -> str:
    """Encode a line as UTF-8 bytes, then decode latin-1 (byte-preserving)."""
    return text.encode("utf-8").decode("latin-1")


def edit_text(text: str) -> str:
    lines = text.splitlines(True)
    for sec, credit in CREDITS.items():
        credit_l1 = latin1_line(credit)
        hdr = next(i for i, ln in enumerate(lines) if ln.strip() == f"[{sec}]")
        if hdr > 0 and lines[hdr - 1].strip() == credit_l1:
            continue
        prev = lines[hdr - 1].strip() if hdr > 0 else ""
        low = prev.lower()
        if prev.startswith(";") and ("quantum" in low or "xuetianyi" in low
                                      or "airfield" in low):
            lines[hdr - 1] = credit_l1 + "\r\n"
        else:
            lines[hdr:hdr] = [credit_l1 + "\r\n"]
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"], "art twins differ before edit"
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"], "rules twins differ before edit"

    new_art = edit_art_text = edit_text(art_data["artmd.ini"].decode("latin-1"))
    new_rules = edit_text(rules_data["rulesmd.ini"].decode("latin-1"))

    for label, txt in [("art", new_art), ("rules", new_rules)]:
        lines = txt.splitlines(True)
        for sec, credit in CREDITS.items():
            hdr = next(i for i, ln in enumerate(lines) if ln.strip() == f"[{sec}]")
            above = lines[hdr - 1].strip() if hdr > 0 else ""
            print(f"{label} above [{sec}]: {ascii(above.encode('latin-1').decode('utf-8', 'replace'))}")

    if dry:
        print("\n[dry-run] nothing written")
        return 0

    changed = (new_art.encode("latin-1") != art_data["artmd.ini"]
               or new_rules.encode("latin-1") != rules_data["rulesmd.ini"])
    if not changed:
        print("credits already present, nothing to do")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    for n, data in {**art_data, **rules_data}.items():
        bak = os.path.join(BACKUP, n + ".before-credits")
        if not os.path.exists(bak):
            open(bak, "wb").write(data)
            print(f"backup {n} -> {bak}")
    for n in ART_FILES:
        open(os.path.join(ROOT, n), "wb").write(new_art.encode("latin-1"))
    for n in RULES_FILES:
        open(os.path.join(ROOT, n), "wb").write(new_rules.encode("latin-1"))

    # verify
    a1 = open(os.path.join(ROOT, "artmd.ini"), "rb").read()
    a2 = open(os.path.join(ROOT, "ART_CNCNET.INI"), "rb").read()
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert a1 == a2 and r1 == r2
    cn_bytes = "\u65ad\u7f6a\u4e4b\u7a7c".encode("utf-8")
    assert cn_bytes in a1 and cn_bytes in r1, "Chinese credit bytes missing"
    for data in (a1, r1):
        txt = data.decode("latin-1")
        for credit in CREDITS.values():
            assert latin1_line(credit) in txt, credit
    assert b"Made By QuantumGhost" in a1, "GAAGUN credit disturbed"
    print("verify: OK (credits above GAAIRC/NAAIRC/YAAIRF in art+rules, twins identical, UTF-8 CN bytes present)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
