#!/usr/bin/env python3
"""Add [NAAIRC] Soviet Airfield (xuetianyi original, Quantum Ghost remake).

Art/model files ngaәrc*.shp + cameo.png already sit in expandmd07.mix
(read-only here). This script:
  rules (both twins, must start identical):
    - registers 407=NAAIRC in [BuildingTypes], 1078..1081=NAAIRC_A..D in
      [Animations], appends NAAIRC to [General] PrerequisiteRadar,
    - clones [GAAIRC] -> [NAAIRC] (inserted after [AMRADR]): Soviet name/
      owner/prerequisite (NAREFN,NACNST), AIBasePlanningSide=1,
      NumberOfDocks=2 (art has 2 docking offsets), keeps only
      AircraftDockingDir0/1,
    - removes Soviet houses from [GAAIRC] Owner (Soviets use NAAIRC now),
    - [BMIG] Dock += NAAIRC.
  art (both twins):
    - [NAAIRC] (Image=NGAIRC, CameoPCX=NAAIRC.pcx, Foundation=3x3, ...),
      [NAAIRCBB], [NAAIRC_A..D] exactly per author's art note.
  CSF:
    - appends label Name:NAAIRC = "Soviet Airfield" to ra2md.csf
      (header counters at offsets 8/12 both incremented; verified by
      re-parse: blocks == strings == header counters, file ends at last block).
  files:
    - loose ngaәrc*.shp/ngaircbb/ngaircmk from expandmd07.mix in game root,
    - naairc.pcx converted from expandmd07 cameo.png (640x480 -> 60x48 PCX),
    - smart_ai/main.lua: NAAIRC added to BUILDLAW_RADAR and radar build plan.
expandmd07.mix is never written. Idempotent per section/label.
Usage: python scripts\\add_naairc_building.py [--dry-run]
"""
import hashlib
import io
import os
import struct
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402
from PIL import Image  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
LOOSE_SHP = ["ngairc.shp", "ngairc_a.shp", "ngairc_b.shp", "ngairc_c.shp",
             "ngairc_d.shp", "ngaircbb.shp", "ngaircmk.shp"]
SMARTAI = os.path.join(ROOT, "mods", "smart_ai", "main.lua")

CREDIT = "; Soviet Airfield [NAAIRC] - Original Model: xuetianyi, 3D Remake: Quantum Ghost (credit required per author)"

ART_SECTIONS = {
    "NAAIRC": [
        "Image=NGAIRC",
        "CameoPCX=NAAIRC.pcx",
        "Remapable=yes",
        "Foundation=3x3",
        "Height=5",
        "Buildup=NGAIRCMK",
        "BibShape=NAAIRCBB",
        "ZShapePointMove=65,32",
        "DemandLoadBuildup=no",
        "FreeBuildup=true",
        "NewTheater=yes",
        "DockingOffset0=20,-230,0",
        "DockingOffset1=20,160,0",
        "ActiveAnim=NAAIRC_B",
        "ActiveAnimDamaged=NAAIRC_B",
        "ActiveAnimZAdjust=-240",
        "ActiveAnimTwo=NAAIRC_A",
        "ActiveAnimTwoDamaged=NAAIRC_A",
        "ActiveAnimTwoZAdjust=-280",
        "ActiveAnimThree=NAAIRC_C",
        "ActiveAnimThreeDamaged=NAAIRC_C",
        "ActiveAnimThreeZAdjust=-360",
        "ActiveAnimFour=NAAIRC_D",
        "ActiveAnimFourDamaged=NAAIRC_D",
        "ActiveAnimFourZAdjust=-480",
        "DamageFireOffset0=-60,44",
        "DamageFireOffset1=-38,21",
        "CanHideThings=True",
        "CanBeHidden=True",
        "OccupyHeight=3",
    ],
    "NAAIRCBB": ["Image=NAAIRCBB", "Layer=ground"],
    "NAAIRC_A": ["Image=NGAIRC_A", "Normalized=no", "UseNormalLight=yes",
                "LoopCount=-1", "Rate=220", "Layer=ground",
                "NewTheater=yes", "Shadow=no"],
    "NAAIRC_B": ["Image=NGAIRC_B", "NewTheater=yes", "Normalized=no",
                "LoopCount=-1", "Rate=50", "Layer=ground",
                "DoubleThick=true", "PingPong=yes", "Shadow=no"],
    "NAAIRC_C": ["Image=NGAIRC_C", "Normalized=no", "UseNormalLight=yes",
                "LoopCount=-1", "Rate=300", "Layer=ground",
                "NewTheater=yes", "Shadow=yes"],
    "NAAIRC_D": ["Image=NGAIRC_D", "Normalized=no", "UseNormalLight=yes",
                "LoopCount=-1", "Rate=120", "Layer=ground",
                "NewTheater=yes", "Shadow=no"],
}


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


def block_lines(name, body, credit=False):
    out = []
    if credit:
        out.append(CREDIT + "\r\n")
    out.append(f"[{name}]\r\n")
    out += [ln + "\r\n" for ln in body]
    return out


def clone_gairc(lines):
    s, e = section_range(lines, "GAAIRC")
    body = [ln.rstrip("\r\n") for ln in lines[s:e]]
    while body and (not body[-1].strip() or body[-1].strip().startswith(";")):
        body.pop()
    seen = set()
    out = []
    for ln in body:
        st = ln.strip()
        if st.startswith("UIName="):
            out.append("UIName=Name:NAAIRC"); seen.add("ui")
        elif st.startswith("Name="):
            out.append("Name=Soviet Airfield"); seen.add("name")
        elif st.startswith("Prerequisite="):
            out.append("Prerequisite=NAREFN,NACNST"); seen.add("prereq")
        elif st.startswith("Owner="):
            out.append("Owner=Russians,Confederation,Africans,Arabs"); seen.add("owner")
        elif st.startswith("ForbiddenHouses="):
            out.append("ForbiddenHouses=Observer"); seen.add("forbidden")
        elif st.startswith("AIBasePlanningSide="):
            assert "AIBasePlanningSide=0" in ln, ln
            out.append(ln.replace("AIBasePlanningSide=0", "AIBasePlanningSide=1", 1)); seen.add("aibase")
        elif st.startswith("NumberOfDocks="):
            out.append("NumberOfDocks=2"); seen.add("docks")
        elif st.startswith("AircraftDockingDir2=") or st.startswith("AircraftDockingDir3="):
            seen.add("dirs23")
        else:
            out.append(ln)
    assert seen == {"ui", "name", "prereq", "owner", "forbidden", "aibase", "docks", "dirs23"}, seen
    return out


def edit_rules(text: str) -> str:
    lines = text.splitlines(True)

    if not section_exists(lines, "NAAIRC"):
        clone = clone_gairc(lines)
        s, e = section_range(lines, "AMRADR")
        ins = ["\r\n", CREDIT + "\r\n", "[NAAIRC]\r\n"] + [ln + "\r\n" for ln in clone] + ["\r\n"]
        lines[e:e] = ins

    # [GAAIRC] Owner: drop Soviet houses
    s, e = section_range(lines, "GAAIRC")
    for i in range(s, e):
        if lines[i].strip().startswith("Owner="):
            if "Russians,Confederation,Africans,Arabs," in lines[i]:
                lines[i] = lines[i].replace("Russians,Confederation,Africans,Arabs,", "")
            else:
                assert lines[i].strip() == "Owner=British,French,Germans,Americans,Alliance,YuriCountry", lines[i]
            break
    else:
        raise AssertionError("[GAAIRC] Owner line not found")

    # [BMIG] Dock += NAAIRC
    s, e = section_range(lines, "BMIG")
    for i in range(s, e):
        if lines[i].strip().startswith("Dock="):
            if "NAAIRC" not in lines[i]:
                lines[i] = lines[i].replace("Dock=GAAIRC,AMRADR", "Dock=GAAIRC,AMRADR,NAAIRC")
            break

    # [General] PrerequisiteRadar += NAAIRC
    s, e = section_range(lines, "General")
    hits = [i for i in range(s, e) if lines[i].strip().startswith("PrerequisiteRadar=")]
    assert len(hits) == 1
    if "NAAIRC" not in lines[hits[0]]:
        assert "PrerequisiteRadar=GAAIRC,NARADR,AMRADR,NAPSIS" in lines[hits[0]]
        lines[hits[0]] = lines[hits[0]].replace(
            "PrerequisiteRadar=GAAIRC,NARADR,AMRADR,NAPSIS",
            "PrerequisiteRadar=GAAIRC,NARADR,AMRADR,NAPSIS,NAAIRC")

    # [BuildingTypes] 407=NAAIRC
    s, e = section_range(lines, "BuildingTypes")
    if not any(ln.strip() == "407=NAAIRC" for ln in lines[s:e]):
        idx = next(i for i in range(s, e) if lines[i].strip() == "406=CALUNR02")
        lines[idx + 1:idx + 1] = ["407=NAAIRC\r\n"]

    # [Animations] 1078..1081
    s, e = section_range(lines, "Animations")
    if not any("NAAIRC_A" in ln for ln in lines[s:e]):
        idx = next(i for i in range(s, e) if lines[i].strip() == "1077=MCVF3B")
        lines[idx + 1:idx + 1] = [f"{n}={t}\r\n" for n, t in
                                  [(1078, "NAAIRC_A"), (1079, "NAAIRC_B"),
                                   (1080, "NAAIRC_C"), (1081, "NAAIRC_D")]]
    return "".join(lines)


def edit_art(text: str) -> str:
    lines = text.splitlines(True)
    if not section_exists(lines, "NAAIRC"):
        s, e = section_range(lines, "GAAIRC")
        lines[e:e] = block_lines("NAAIRC", ART_SECTIONS["NAAIRC"], credit=True) + ["\r\n"]
    if not section_exists(lines, "NAAIRC_A"):
        s, e = section_range(lines, "GAAIRC_CD")
        ins = ["\r\n"]
        for name in ["NAAIRCBB", "NAAIRC_A", "NAAIRC_B", "NAAIRC_C", "NAAIRC_D"]:
            ins += block_lines(name, ART_SECTIONS[name]) + ["\r\n"]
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


def csf_append(data: bytes) -> bytes:
    blocks, strings, last_end, labels = csf_parse(data)
    f8, f12 = struct.unpack_from("<II", data, 8)
    assert f8 == f12 == blocks == strings, (f8, f12, blocks, strings)
    assert last_end == len(data), (last_end, len(data))
    if "name:naairc" in labels:
        assert labels["name:naairc"] == "Soviet Airfield", labels["name:naairc"]
        return data
    label = b"Name:NAAIRC"
    text = "Soviet Airfield"
    block = (b" LBL" + struct.pack("<ii", 1, len(label)) + label
             + b" RTS" + struct.pack("<i", len(text)) + csf_encode(text))
    out = bytearray(data)
    struct.pack_into("<I", out, 8, f8 + 1)
    struct.pack_into("<I", out, 12, f12 + 1)
    return bytes(out) + block


def main() -> int:
    dry = "--dry-run" in sys.argv
    mix_path = os.path.join(ROOT, "expandmd07.mix")
    mix_sha_before = sha256(open(mix_path, "rb").read())
    fm = ra2mix.read(mix_path)
    for n in LOOSE_SHP + ["cameo.png"]:
        assert n in fm, f"missing in expandmd07.mix: {n}"

    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"], "art twins differ before edit"
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"], "rules twins differ before edit"
    csf_data = open(os.path.join(ROOT, "ra2md.csf"), "rb").read()
    smart_data = open(SMARTAI, "rb").read()

    new_rules = edit_rules(rules_data["rulesmd.ini"].decode("latin-1"))
    new_art = edit_art(art_data["artmd.ini"].decode("latin-1"))
    new_csf = csf_append(csf_data)

    # cameo PCX from cameo.png (60x48, standard cameo frame size)
    src = Image.open(io.BytesIO(fm["cameo.png"])).convert("RGB")
    cameo = src.resize((60, 48), Image.LANCZOS).convert("P", palette=Image.ADAPTIVE, colors=256)
    buf = io.BytesIO()
    cameo.save(buf, format="PCX")
    cameo_pcx = buf.getvalue()

    new_smart = smart_data
    for old, new in [
        (b'local BUILDLAW_RADAR = { "GAAIRC", "GASPYSAT", "AMRADR", "NARADR", "NAPSIS" }',
         b'local BUILDLAW_RADAR = { "GAAIRC", "GASPYSAT", "AMRADR", "NARADR", "NAAIRC", "NAPSIS" }'),
        (b'{ "NARADR", "GAAIRC", "YAGRND" }', b'{ "NARADR", "NAAIRC", "GAAIRC", "YAGRND" }'),
    ]:
        if old in new_smart:
            assert new_smart.count(old) == 1, old
            new_smart = new_smart.replace(old, new)
        else:
            assert new in new_smart, f"smart_ai pattern missing: {old[:40]}"

    print("--- [NAAIRC] rules clone ---")
    rl = new_rules.splitlines(True)
    s, e = section_range(rl, "NAAIRC")
    for ln in rl[s - 1:e]:
        print(" ", ln.rstrip())
    print(f"--- cameo PCX: {len(cameo_pcx)} bytes (from cameo.png {src.size}) ---")
    print(f"--- loose SHP from expandmd07: {LOOSE_SHP} ---")

    if dry:
        print("\n[dry-run] nothing written")
        return 0

    os.makedirs(BACKUP, exist_ok=True)

    def backup(name, data_bytes):
        bak = os.path.join(BACKUP, name + ".before-naairc")
        if not os.path.exists(bak):
            open(bak, "wb").write(data_bytes)
            print(f"backup {name} -> {bak}")

    for n in ART_FILES:
        backup(n, art_data[n])
        open(os.path.join(ROOT, n), "wb").write(new_art.encode("latin-1"))
    for n in RULES_FILES:
        backup(n, rules_data[n])
        open(os.path.join(ROOT, n), "wb").write(new_rules.encode("latin-1"))
    backup("ra2md.csf", csf_data)
    open(os.path.join(ROOT, "ra2md.csf"), "wb").write(new_csf)
    backup("smart_ai_main.lua", smart_data)
    open(SMARTAI, "wb").write(new_smart)
    print("INI twins + CSF + smart_ai written")

    for n in LOOSE_SHP:
        dst = os.path.join(ROOT, n)
        if os.path.exists(dst) and sha256(open(dst, "rb").read()) == sha256(fm[n]):
            print(f"loose {n}: already identical, skip")
            continue
        if os.path.exists(dst):
            open(os.path.join(BACKUP, f"loose_before_{n}"), "wb").write(open(dst, "rb").read())
        open(dst, "wb").write(fm[n])
        print(f"loose {n}: written")
    dst = os.path.join(ROOT, "naairc.pcx")
    if not (os.path.exists(dst) and sha256(open(dst, "rb").read()) == sha256(cameo_pcx)):
        open(dst, "wb").write(cameo_pcx)
        print("loose naairc.pcx: written (60x48 from cameo.png)")

    # verify
    a1 = open(os.path.join(ROOT, "artmd.ini"), "rb").read()
    a2 = open(os.path.join(ROOT, "ART_CNCNET.INI"), "rb").read()
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert a1 == a2 and r1 == r2
    rl = r1.decode("latin-1").splitlines(True)
    al = a1.decode("latin-1").splitlines(True)
    for sec in ART_SECTIONS:
        assert section_exists(al, sec), sec
    s, e = section_range(rl, "NAAIRC")
    body = "".join(rl[s:e])
    for need in ["UIName=Name:NAAIRC", "Name=Soviet Airfield", "Prerequisite=NAREFN,NACNST",
                 "Owner=Russians,Confederation,Africans,Arabs", "NumberOfDocks=2",
                 "AIBasePlanningSide=1", "Radar=yes"]:
        assert need in body, need
    s, e = section_range(rl, "GAAIRC")
    assert "Russians" not in "".join(rl[s:e]).split("Owner=")[1].splitlines()[0]
    gs, ge = section_range(rl, "BuildingTypes")
    assert any(ln.strip() == "407=NAAIRC" for ln in rl[gs:ge])
    gs, ge = section_range(rl, "Animations")
    for t in ["1078=NAAIRC_A", "1079=NAAIRC_B", "1080=NAAIRC_C", "1081=NAAIRC_D"]:
        assert any(ln.strip() == t for ln in rl[gs:ge]), t
    gs, ge = section_range(rl, "General")
    assert any("PrerequisiteRadar=" in ln and "NAAIRC" in ln for ln in rl[gs:ge])
    s, e = section_range(rl, "BMIG")
    assert "Dock=GAAIRC,AMRADR,NAAIRC" in "".join(rl[s:e])
    blocks, strings, last_end, labels = csf_parse(open(os.path.join(ROOT, "ra2md.csf"), "rb").read())
    assert labels["name:naairc"] == "Soviet Airfield"
    assert blocks == strings and last_end == os.path.getsize(os.path.join(ROOT, "ra2md.csf"))
    im = Image.open(os.path.join(ROOT, "naairc.pcx"))
    assert im.size == (60, 48), im.size
    for n in LOOSE_SHP:
        assert sha256(open(os.path.join(ROOT, n), "rb").read()) == sha256(fm[n])
    assert sha256(open(mix_path, "rb").read()) == mix_sha_before
    assert b'"NAAIRC"' in open(SMARTAI, "rb").read()
    print("verify: OK (NAAIRC sections, registrations, CSF, cameo, loose, smart_ai; expandmd07 unchanged)")
    print("backup dir:", BACKUP)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
