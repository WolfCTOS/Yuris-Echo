#!/usr/bin/env python3
"""Add [GAPOWRB] Power Turbine upgrade for [GAPOWR] (Allied + EU houses).

Model files gapowr_b.shp (snow theatre) / ggpowr_b.shp (generic fallback)
already sit in expandmd07.mix (read-only here); both are 142x110 canvas,
the same canvas as stock gapowr.shp, so the PowerUp overlay needs Loc 0,0,0.

Rules (both twins):
  - [GAPOWR] unchanged except it already declares Upgrades=2 (stock).
  - New [GAPOWRB] cloned from [GAPOWR] after its section: Cost 800->400,
    Power 200->100 (half of GAPOWR), Prerequisite=GAPOWR,
    PowersUpBuilding=GAPOWR, PowersUpToLevel=1 (installable once, per
    ModEnc; with -1 the parent Upgrades=2 would allow stacking to +200),
    Sight 4->1, Capturable/Crewed -> no, Upgrades= line dropped.
    Owner stays GAPOWR's list (Allied side incl. European houses).
  - Registered at the end of [BuildingTypes]; Name:GAPOWRB="Power Turbine"
    appended to ra2md.csf.
Art (both twins):
  - [GAPOWR] += PowerUp1Anim=GAPOWRB, LocXX/YY/ZZ=0, PowerUp1YSort=-5.
  - New [GAPOWRB] section (Image=GAPOWR_B, NewTheater=yes so theatre
    variants gapowr_b/ggpowr_b resolve, Cameo=POWRICON reused from GAPOWR,
    anim loop 0..31 Rate=220). No damaged overlay section: the model file
    is a single 32-frame loop, overlay simply stays as-is when damaged.
Loose gapowr_b.shp/ggpowr_b.shp extracted from expandmd07; smart_ai
BUILD_POWER_TYPES gains GAPOWRB. expandmd07.mix is never written.
Usage: python scripts\\add_gapowrb_upgrade.py [--dry-run]
"""
import hashlib
import os
import re
import struct
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
LOOSE = ["gapowr_b.shp", "ggpowr_b.shp"]
SMARTAI = os.path.join(ROOT, "mods", "smart_ai", "main.lua")
CREDIT = "; Power Turbine upgrade for [GAPOWR] (file GAPOWR-b.shp)"

REPLACEMENTS = [
    ("Name=Allied Power Plant", "Name=Power Turbine"),
    ("UIName=Name:GAPOWR", "UIName=Name:GAPOWRB"),
    ("Prerequisite=GACNST", "Prerequisite=GAPOWR"),
    ("Cost=800", "Cost=400"),
    ("Power=200", "Power=100"),
    ("Sight=4", "Sight=1"),
    ("Capturable=true", "Capturable=no"),
    ("Crewed=yes", "Crewed=no"),
]

ART_BODY = [
    "Image=GAPOWR_B",
    "Cameo=POWRICON",
    "Remapable=yes",
    "Normalized=yes",
    "NewTheater=yes",
    "Foundation=2x2",
    "Height=4",
    "Layer=ground",
    "Start=0",
    "LoopStart=0",
    "LoopEnd=31",
    "LoopCount=-1",
    "Rate=220",
]

POWERUP_LINES = [
    "PowerUp1Anim=GAPOWRB",
    "PowerUp1LocXX=0",
    "PowerUp1LocYY=0",
    "PowerUp1LocZZ=0",
    "PowerUp1YSort=-5",
]


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def section_range(lines, name):
    hdr = f"[{name}]"
    start = None
    for i, ln in enumerate(lines):
        if ln.strip() == hdr:
            assert start is None, f"duplicate [{name}]"
            start = i + 1
        elif start is not None and ln.strip().startswith("["):
            return start, i
    assert start is not None, f"[{name}] not found"
    return start, len(lines)


def section_exists(lines, name):
    return any(ln.strip() == f"[{name}]" for ln in lines)


def clone_gapowr(lines):
    s, e = section_range(lines, "GAPOWR")
    body = [ln.rstrip("\r\n") for ln in lines[s:e]]
    while body and (not body[-1].strip() or body[-1].strip().startswith(";")):
        body.pop()
    seen = set()
    out = []
    for ln in body:
        st = ln.strip()
        if st == "Upgrades=2":
            seen.add("upgrades")
            continue
        replaced = False
        for old, new in REPLACEMENTS:
            if st == old:
                out.append(new)
                seen.add(old)
                replaced = True
                if old == "Power=200":
                    out.append("PowersUpBuilding=GAPOWR")
                    out.append("PowersUpToLevel=1")
                break
        if not replaced:
            out.append(ln)
    assert seen == {o for o, _ in REPLACEMENTS} | {"upgrades"}, seen
    return out


def edit_rules(text: str) -> str:
    lines = text.splitlines(True)
    if not section_exists(lines, "GAPOWRB"):
        clone = clone_gapowr(lines)
        s, e = section_range(lines, "GAPOWR")
        ins = ["\r\n", CREDIT + "\r\n", "[GAPOWRB]\r\n"] + [ln + "\r\n" for ln in clone] + ["\r\n"]
        lines[e:e] = ins
    s, e = section_range(lines, "BuildingTypes")
    entries = []
    for i in range(s, e):
        m = re.match(r"\s*(\d+)=(\S+)", lines[i])
        if m:
            entries.append((int(m.group(1)), m.group(2), i))
    if not any(t == "GAPOWRB" for _, t, _ in entries):
        mx, _, idx = max(entries)
        lines[idx + 1:idx + 1] = [f"{mx + 1}=GAPOWRB\r\n"]
    return "".join(lines)


def edit_art(text: str) -> str:
    lines = text.splitlines(True)
    s, e = section_range(lines, "GAPOWR")
    if not any(ln.strip().startswith("PowerUp1Anim=") for ln in lines[s:e]):
        insert_at = e
        while insert_at > s and not lines[insert_at - 1].strip():
            insert_at -= 1
        lines[insert_at:insert_at] = [ln + "\r\n" for ln in POWERUP_LINES]
    if not section_exists(lines, "GAPOWRB"):
        s, e = section_range(lines, "GAPOWR")
        ins = ["\r\n", CREDIT + "\r\n", "[GAPOWRB]\r\n"] + [ln + "\r\n" for ln in ART_BODY] + ["\r\n"]
        lines[e:e] = ins
    return "".join(lines)


def csf_encode(text: str) -> bytes:
    out = bytearray()
    for b in text.encode("cp1251"):
        out += struct.pack("<H", b ^ 0xFFFF)
    return bytes(out)


def csf_parse(data: bytes):
    blocks = strings = 0
    labels = {}
    i = 0
    last_end = 0
    while True:
        j = data.find(b" LBL", i)
        if j < 0:
            break
        count, lab_len = struct.unpack_from("<ii", data, j + 4)
        label = data[j + 12:j + 12 + lab_len].decode("ascii", "ignore")
        pos = j + 12 + lab_len
        vals = []
        for _ in range(count):
            if data[pos:pos + 4] not in (b" RTS", b"WRTS"):
                break
            (slen,) = struct.unpack_from("<i", data, pos + 4)
            raw = data[pos + 8:pos + 8 + slen * 2]
            vals.append(bytes((((raw[k] | (raw[k + 1] << 8)) ^ 0xFFFF) & 0xFF)
                              for k in range(0, len(raw), 2)).decode("cp1251", "ignore"))
            strings += 1
            pos += 8 + slen * 2
        blocks += 1
        labels[label.lower()] = vals[0] if vals else ""
        last_end = pos
        i = pos if pos > j else j + 4
    return blocks, strings, last_end, labels


def csf_append(data: bytes, label_text: str, value: str) -> bytes:
    blocks, strings, last_end, labels = csf_parse(data)
    f8, f12 = struct.unpack_from("<II", data, 8)
    assert f8 == f12 == blocks == strings, (f8, f12, blocks, strings)
    assert last_end == len(data), (last_end, len(data))
    if label_text.lower() in labels:
        assert labels[label_text.lower()] == value, labels[label_text.lower()]
        return data
    label = label_text.encode("ascii")
    block = (b" LBL" + struct.pack("<ii", 1, len(label)) + label
             + b" RTS" + struct.pack("<i", len(value)) + csf_encode(value))
    out = bytearray(data)
    struct.pack_into("<I", out, 8, f8 + 1)
    struct.pack_into("<I", out, 12, f12 + 1)
    return bytes(out) + block


def main() -> int:
    dry = "--dry-run" in sys.argv
    mix_path = os.path.join(ROOT, "expandmd07.mix")
    mix_sha_before = sha256(open(mix_path, "rb").read())
    fm = ra2mix.read(mix_path)
    for n in LOOSE:
        assert n in fm, f"missing in expandmd07.mix: {n}"

    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"]
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"]
    csf_data = open(os.path.join(ROOT, "ra2md.csf"), "rb").read()
    smart_data = open(SMARTAI, "rb").read()

    new_rules = edit_rules(rules_data["rulesmd.ini"].decode("latin-1"))
    new_art = edit_art(art_data["artmd.ini"].decode("latin-1"))
    new_csf = csf_append(csf_data, "Name:GAPOWRB", "Power Turbine")

    new_smart = smart_data
    old_pow = b'local BUILD_POWER_TYPES = { "NAPOWR", "GAPOWR", "YAPOWR" }'
    new_pow = b'local BUILD_POWER_TYPES = { "NAPOWR", "GAPOWR", "GAPOWRB", "YAPOWR" }'
    if old_pow in new_smart:
        assert new_smart.count(old_pow) == 1
        new_smart = new_smart.replace(old_pow, new_pow)
    else:
        assert b'"GAPOWRB"' in new_smart, "BUILD_POWER_TYPES pattern missing"

    rl = new_rules.splitlines(True)
    s, e = section_range(rl, "GAPOWRB")
    print("--- [GAPOWRB] rules clone ---")
    for ln in rl[s - 1:e]:
        print(" ", ascii(ln.rstrip()))
    s, e = section_range(rl, "BuildingTypes")
    print("registration:", [ln.strip() for ln in rl[s:e] if ln.strip().endswith("=GAPOWRB")])

    if dry:
        print("\n[dry-run] nothing written")
        return 0

    changed = (new_rules.encode("latin-1") != rules_data["rulesmd.ini"]
               or new_art.encode("latin-1") != art_data["artmd.ini"]
               or new_csf != csf_data or new_smart != smart_data)
    if not changed:
        print("already present, nothing to do (loose files still checked below)")
    else:
        os.makedirs(BACKUP, exist_ok=True)
        for n, data in {**art_data, **rules_data}.items():
            bak = os.path.join(BACKUP, n + ".before-gapowrb")
            if not os.path.exists(bak):
                open(bak, "wb").write(data)
                print(f"backup {n} -> {bak}")
        for n in ART_FILES:
            open(os.path.join(ROOT, n), "wb").write(new_art.encode("latin-1"))
        for n in RULES_FILES:
            open(os.path.join(ROOT, n), "wb").write(new_rules.encode("latin-1"))
        bak = os.path.join(BACKUP, "ra2md.csf.before-gapowrb")
        if not os.path.exists(bak):
            open(bak, "wb").write(csf_data)
            print(f"backup ra2md.csf -> {bak}")
        open(os.path.join(ROOT, "ra2md.csf"), "wb").write(new_csf)
        bak = os.path.join(BACKUP, "smart_ai_main.lua.before-gapowrb")
        if not os.path.exists(bak):
            open(bak, "wb").write(smart_data)
            print(f"backup smart_ai_main.lua -> {bak}")
        open(SMARTAI, "wb").write(new_smart)
        print("INI twins + CSF + smart_ai written")

    for n in LOOSE:
        dst = os.path.join(ROOT, n)
        if os.path.exists(dst) and sha256(open(dst, "rb").read()) == sha256(fm[n]):
            print(f"loose {n}: already identical, skip")
            continue
        if os.path.exists(dst):
            open(os.path.join(BACKUP, f"loose_before_{n}"), "wb").write(open(dst, "rb").read())
        open(dst, "wb").write(fm[n])
        print(f"loose {n}: written")

    # verify
    a1 = open(os.path.join(ROOT, "artmd.ini"), "rb").read()
    a2 = open(os.path.join(ROOT, "ART_CNCNET.INI"), "rb").read()
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert a1 == a2 and r1 == r2
    al = a1.decode("latin-1").splitlines(True)
    rl = r1.decode("latin-1").splitlines(True)
    s, e = section_range(rl, "GAPOWRB")
    body = "".join(rl[s:e])
    for need in ["UIName=Name:GAPOWRB", "Name=Power Turbine", "Prerequisite=GAPOWR",
                 "Cost=400", "Power=100", "PowersUpBuilding=GAPOWR", "PowersUpToLevel=1",
                 "Owner=British,French,Germans,Americans,Alliance"]:
        assert need in body, need
    s, e = section_range(rl, "GAPOWR")
    base = "".join(rl[s:e])
    assert "Power=200" in base and "Cost=800" in base and "Upgrades=2" in base
    s, e = section_range(al, "GAPOWR")
    assert "PowerUp1Anim=GAPOWRB" in "".join(al[s:e])
    assert section_exists(al, "GAPOWRB")
    s, e = section_range(rl, "BuildingTypes")
    assert any(ln.strip().endswith("=GAPOWRB") for ln in rl[s:e])
    blocks, strings, last_end, labels = csf_parse(open(os.path.join(ROOT, "ra2md.csf"), "rb").read())
    assert labels["name:gapowrb"] == "Power Turbine"
    assert blocks == strings and last_end == os.path.getsize(os.path.join(ROOT, "ra2md.csf"))
    for n in LOOSE:
        assert sha256(open(os.path.join(ROOT, n), "rb").read()) == sha256(fm[n])
    assert sha256(open(mix_path, "rb").read()) == mix_sha_before
    assert b'"GAPOWRB"' in open(SMARTAI, "rb").read()
    print("verify: OK ([GAPOWRB] upgrade + PowerUp1Anim, registration, CSF, loose, smart_ai; GAPOWR base unchanged)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
