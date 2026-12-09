#!/usr/bin/env python3
"""Add [GAAGUN] Allied gun turret (QuantumGhost model, credit per author).

Model files ggagun*.shp + cameo.png already sit in expandmd07.mix (read-only).
Building stats are cloned from [GAPILL] (Allied Pill Box: TL1, Cost500,
Vulcan2, Prerequisite=BARRACKS,GACNST) with European-only ownership.
Changes (both INI twins, must start identical):
  rules: [GAAGUN] section after [GAPILL] (UIName=Name:GAAGUN,
         Name=Gun Turret, Owner=British,French,Germans, hint TurretAnim
         lines replacing GAPILL's commented turret block),
         [BuildingTypes] += GAAGUN (next free index),
         [Animations] += GAAGUNTUR (next free index),
  art: [GAAGUN] + [GAAGUNTUR] per author's note (+ CameoPCX=GGAGUN.pcx,
         converted from cameo.png: crop alpha, black bg, 60x48 PCX loose),
  CSF: append Name:GAAGUN = "Gun Turret" (header counters incremented),
  loose: ggagun*.shp from expandmd07 in game root,
  smart_ai: GAAGUN added to DEFENSE_TYPES and defense build-plan types.
expandmd07.mix is never written. Idempotent per piece.
Usage: python scripts\\add_gaagun_building.py [--dry-run]
"""
import hashlib
import io
import os
import re
import struct
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402
from PIL import Image, ImageOps  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
LOOSE_SHP = ["ggagun.shp", "ggagunmk.shp", "ggaguntur.shp"]
SMARTAI = os.path.join(ROOT, "mods", "smart_ai", "main.lua")
CREDIT = "; Gun Turret [GAAGUN] - Made By QuantumGhost (credit required per author)"

ART_SECTIONS = {
    "GAAGUN": [
        "Image=GGAGUN",
        "CameoPCX=GGAGUN.pcx",
        "Remapable=yes",
        "NewTheater=yes",
        "Foundation=1x1",
        "Height=3",
        "Buildup=GGAGUNMK",
        "DemandLoadBuildup=true",
        "FreeBuildup=true",
        "PrimaryFireFLH=220,0,20",
        "CanHideThings=True",
        "CanBeHidden=False",
        "DamageFireOffset0=-1,28",
    ],
    "GAAGUNTUR": [
        "Image=GGAGUNTUR",
        "Normalized=no",
        "LoopStart=0",
        "LoopEnd=31",
        "LoopCount=-1",
        "Rate=0",
        "NewTheater=no",
        "Shadow=yes",
        "Surface=yes",
        "Layer=ground",
    ],
}

TURRET_HINT = [
    "TurretAnim=GAAGUNTUR",
    "TurretAnimIsVoxel=no",
    "TurretAnimX=0",
    "TurretAnimY=0",
    "TurretAnimZAdjust=-100",
]
TURRET_OLD = [";TurretAnim=LASER", ";TurretAnimIsVoxel=true", ";TurretAnimX=-8",
              ";TurretAnimY=16", ";TurretAnimZAdjust=-40"]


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


def append_registration(lines, list_name, tag):
    s, e = section_range(lines, list_name)
    entries = []
    for i in range(s, e):
        m = re.match(r"\s*(\d+)=(\S+)", lines[i])
        if m:
            entries.append((int(m.group(1)), m.group(2), i))
    if any(t == tag for _, t, _ in entries):
        return None
    mx, _, idx = max(entries)
    lines[idx + 1:idx + 1] = [f"{mx + 1}={tag}\r\n"]
    return mx + 1


def clone_gapill(lines):
    s, e = section_range(lines, "GAPILL")
    body = [ln.rstrip("\r\n") for ln in lines[s:e]]
    while body and (not body[-1].strip() or body[-1].strip().startswith(";")):
        body.pop()
    seen = set()
    out = []
    i = 0
    while i < len(body):
        ln = body[i]
        st = ln.strip()
        if st == TURRET_OLD[0]:
            assert [x.strip() for x in body[i:i + 5]] == TURRET_OLD, body[i:i + 5]
            out += TURRET_HINT
            seen.add("turret")
            i += 5
            continue
        if st.startswith("UIName="):
            out.append("UIName=Name:GAAGUN"); seen.add("ui")
        elif st.startswith("Name="):
            out.append("Name=Gun Turret"); seen.add("name")
        elif st.startswith("Owner="):
            out.append("Owner=British,French,Germans"); seen.add("owner")
        else:
            out.append(ln)
        i += 1
    assert seen == {"ui", "name", "owner", "turret"}, seen
    return out


def edit_rules(text: str) -> str:
    lines = text.splitlines(True)
    if not section_exists(lines, "GAAGUN"):
        clone = clone_gapill(lines)
        s, e = section_range(lines, "GAPILL")
        ins = ["\r\n", CREDIT + "\r\n", "[GAAGUN]\r\n"] + [ln + "\r\n" for ln in clone] + ["\r\n"]
        lines[e:e] = ins
    append_registration(lines, "BuildingTypes", "GAAGUN")
    append_registration(lines, "Animations", "GAAGUNTUR")
    return "".join(lines)


def edit_art(text: str) -> str:
    lines = text.splitlines(True)
    if not section_exists(lines, "GAAGUN"):
        s, e = section_range(lines, "GAPILL")
        ins = ["\r\n", CREDIT + "\r\n"]
        for name in ["GAAGUN", "GAAGUNTUR"]:
            ins.append(f"[{name}]\r\n")
            ins += [ln + "\r\n" for ln in ART_SECTIONS[name]]
            ins.append("\r\n")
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


def make_cameo_pcx(png_bytes: bytes):
    src = Image.open(io.BytesIO(png_bytes)).convert("RGBA")
    bbox = src.getchannel("A").getbbox()
    assert bbox is not None, "cameo.png fully transparent"
    crop = src.crop(bbox)
    bg = Image.new("RGBA", crop.size, (0, 0, 0, 255))
    bg.alpha_composite(crop)
    rgb = ImageOps.expand(bg.convert("RGB"), border=8, fill=(0, 0, 0))
    scale = min(60 / rgb.width, 48 / rgb.height)
    nw, nh = max(1, round(rgb.width * scale)), max(1, round(rgb.height * scale))
    small = rgb.resize((nw, nh), Image.LANCZOS)
    canvas = Image.new("RGB", (60, 48), (0, 0, 0))
    canvas.paste(small, ((60 - nw) // 2, (48 - nh) // 2))
    pal = canvas.convert("P", palette=Image.ADAPTIVE, colors=256)
    buf = io.BytesIO()
    pal.save(buf, format="PCX")
    return buf.getvalue(), bbox, (nw, nh)


def main() -> int:
    dry = "--dry-run" in sys.argv
    mix_path = os.path.join(ROOT, "expandmd07.mix")
    mix_sha_before = sha256(open(mix_path, "rb").read())
    fm = ra2mix.read(mix_path)
    for n in LOOSE_SHP + ["cameo.png"]:
        assert n in fm, f"missing in expandmd07.mix: {n}"

    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"]
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"]
    csf_data = open(os.path.join(ROOT, "ra2md.csf"), "rb").read()
    smart_data = open(SMARTAI, "rb").read()

    new_rules = edit_rules(rules_data["rulesmd.ini"].decode("latin-1"))
    new_art = edit_art(art_data["artmd.ini"].decode("latin-1"))
    new_csf = csf_append(csf_data, "Name:GAAGUN", "Gun Turret")
    cameo_pcx, bbox, fitted = make_cameo_pcx(fm["cameo.png"])

    new_smart = smart_data
    for old, new, cnt in [
        (b'GAPILL = true }', b'GAPILL = true, GAAGUN = true }', 1),
        (b'{ "NALASR", "GAPILL", "YAGGUN" }', b'{ "NALASR", "GAPILL", "GAAGUN", "YAGGUN" }', 2),
    ]:
        if old in new_smart:
            assert new_smart.count(old) == cnt, (old, new_smart.count(old))
            new_smart = new_smart.replace(old, new)
        else:
            assert b'GAAGUN' in new_smart, old[:40]

    rl = new_rules.splitlines(True)
    s, e = section_range(rl, "GAAGUN")
    print("--- [GAAGUN] rules clone (new/changed lines highlighted by diff) ---")
    old_lines = rules_data["rulesmd.ini"].decode("latin-1").splitlines()
    for ln in rl[s - 1:e]:
        t = ln.rstrip("\r\n")
        mark = "  " if t in old_lines else "* "
        print(f"{mark}{t}")
    print(f"--- cameo: alpha bbox={bbox} fitted={fitted} into 60x48, pcx={len(cameo_pcx)} bytes ---")

    if dry:
        print("\n[dry-run] nothing written")
        return 0

    os.makedirs(BACKUP, exist_ok=True)

    def backup(name, data_bytes):
        bak = os.path.join(BACKUP, name + ".before-gaagun")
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
    dst = os.path.join(ROOT, "ggagun.pcx")
    if os.path.exists(dst) and sha256(open(dst, "rb").read()) == sha256(cameo_pcx):
        print("loose ggagun.pcx: already identical, skip")
    else:
        if os.path.exists(dst):
            open(os.path.join(BACKUP, "ggagun.pcx.before"), "wb").write(open(dst, "rb").read())
        open(dst, "wb").write(cameo_pcx)
        print("loose ggagun.pcx: written (60x48 black bg)")

    # verify
    a1 = open(os.path.join(ROOT, "artmd.ini"), "rb").read()
    a2 = open(os.path.join(ROOT, "ART_CNCNET.INI"), "rb").read()
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert a1 == a2 and r1 == r2
    al = a1.decode("latin-1").splitlines(True)
    rl = r1.decode("latin-1").splitlines(True)
    for sec in ART_SECTIONS:
        assert section_exists(al, sec), sec
    s, e = section_range(rl, "GAAGUN")
    body = "".join(rl[s:e])
    for need in ["UIName=Name:GAAGUN", "Name=Gun Turret", "Owner=British,French,Germans",
                 "TurretAnim=GAAGUNTUR", "TurretAnimIsVoxel=no", "TurretAnimZAdjust=-100",
                 "Primary=Vulcan2", "Cost=500", "TechLevel=1"]:
        assert need in body, need
    s, e = section_range(rl, "BuildingTypes")
    assert any(ln.strip().endswith("=GAAGUN") for ln in rl[s:e])
    s, e = section_range(rl, "Animations")
    assert any(ln.strip().endswith("=GAAGUNTUR") for ln in rl[s:e])
    blocks, strings, last_end, labels = csf_parse(open(os.path.join(ROOT, "ra2md.csf"), "rb").read())
    assert labels["name:gaagun"] == "Gun Turret"
    assert blocks == strings and last_end == os.path.getsize(os.path.join(ROOT, "ra2md.csf"))
    im = Image.open(os.path.join(ROOT, "ggagun.pcx")).convert("RGB")
    assert im.size == (60, 48)
    assert im.getpixel((0, 0)) == (0, 0, 0)
    for n in LOOSE_SHP:
        assert sha256(open(os.path.join(ROOT, n), "rb").read()) == sha256(fm[n])
    assert sha256(open(mix_path, "rb").read()) == mix_sha_before
    assert b'GAAGUN' in open(SMARTAI, "rb").read()
    print("verify: OK ([GAAGUN] clone+registrations, art, CSF, cameo, loose, smart_ai; expandmd07 unchanged)")
    print("backup dir:", BACKUP)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
