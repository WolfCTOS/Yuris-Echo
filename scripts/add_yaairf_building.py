#!/usr/bin/env python3
"""Add [YAAIRF] Yuri Airfield (Quantum Ghost model, credit per author).

Model files ygairf*.shp already sit in expandmd07.mix (read-only here).
Yuri previously built the shared [GAAIRC] (Allied QuantumGhost 5x3 model);
this script adds a separate Yuri building and removes YuriCountry from
[GAAIRC] Owner, mirroring the [NAAIRC] Soviet step:
  rules (both twins): [YAAIRF] cloned from [GAAIRC] after [NAAIRC]
    (UIName=Name:YAAIRF, Name=Yuri Airfield, Owner=YuriCountry,
     Prerequisite=YACNST,PROC per Yuri pattern in [NAPSIS],
     ForbiddenHouses=Observer, AIBasePlanningSide=2, NumberOfDocks=4 kept),
    [BuildingTypes] += YAAIRF (next free), [Animations] += YAAIRF_A
    (next free), [General] PrerequisiteRadar += YAAIRF,
    [GAAIRC] Owner -= YuriCountry.
  art (both twins): [YAAIRF] (Image=YGAIRF, Foundation=3x4, 4x DockingOffset,
    CameoPCX=YAAIRF.pcx), [YAAIRFBB], [YAAIRF_A] exactly per author's note.
  CSF: append Name:YAAIRF = "Yuri Airfield".
  cameo: author's 0065.png is not on this disk and mix cameo.png currently
    belongs to GAAGUN, so YAAIRF cameo is rendered from the model SHPs
    themselves (ygairfbb frame0 + ygairf frame0 composited in canvas space,
    uniturb.pal from ra2.mix/cache.mix) -> yaairf.pcx 60x48 loose.
  loose: ygairf*.shp from expandmd07 in game root.
  smart_ai: YAAIRF added to BUILDLAW_RADAR and radar build-plan types.
expandmd07.mix is never written. Idempotent per piece.
Usage: python scripts\\add_yaairf_building.py [--dry-run]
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
import numpy as np  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
LOOSE_SHP = ["ygairf.shp", "ygairf_a.shp", "ygairfbb.shp", "ygairfmk.shp"]
SMARTAI = os.path.join(ROOT, "mods", "smart_ai", "main.lua")
CREDIT = "; Yuri Airfield [YAAIRF] - Made By Quantum Ghost (credit required per author)"

ART_SECTIONS = {
    "YAAIRF": [
        "Image=YGAIRF",
        "CameoPCX=YAAIRF.pcx",
        "Remapable=yes",
        "Foundation=3x4",
        "DockingOffset0=40,-400,0",
        "DockingOffset1=40,150,0",
        "DockingOffset2=200,-150,0",
        "DockingOffset3=200,400,0",
        "Height=7",
        "Flat=yes",
        "Buildup=YGAIRFMK",
        "BibShape=YAAIRFBB",
        "ZShapePointMove=100,50",
        "DemandLoadBuildup=true",
        "FreeBuildup=true",
        "ActiveAnim=YAAIRF_A",
        "ActiveAnimDamaged=YAAIRF_A",
        "ActiveAnimZAdjust=-50",
        "ActiveAnimYSort=362",
        "ActiveAnimPowered=false",
        "ActiveAnimPoweredLight=true",
        "CanHideThings=True",
        "CanBeHidden=False",
        "OccupyHeight=2",
        "DamageFireOffset0=-36,23",
        "DamageFireOffset1=-21,6",
    ],
    "YAAIRFBB": ["Image=YGAIRFBB", "Layer=ground"],
    "YAAIRF_A": ["Image=YGAIRF_A", "Normalized=no", "UseNormalLight=true",
                "LoopStart=0", "LoopEnd=20", "LoopCount=-1", "Rate=450",
                "Layer=ground", "Shadow=no"],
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
            out.append("UIName=Name:YAAIRF"); seen.add("ui")
        elif st.startswith("Name="):
            out.append("Name=Yuri Airfield"); seen.add("name")
        elif st.startswith("Prerequisite="):
            out.append("Prerequisite=YACNST,PROC"); seen.add("prereq")
        elif st.startswith("Owner="):
            out.append("Owner=YuriCountry"); seen.add("owner")
        elif st.startswith("ForbiddenHouses="):
            out.append("ForbiddenHouses=Observer"); seen.add("forbidden")
        elif st.startswith("AIBasePlanningSide="):
            assert "AIBasePlanningSide=0" in ln, ln
            out.append(ln.replace("AIBasePlanningSide=0", "AIBasePlanningSide=2", 1)); seen.add("aibase")
        else:
            out.append(ln)
    assert seen == {"ui", "name", "prereq", "owner", "forbidden", "aibase"}, seen
    return out


def edit_rules(text: str) -> str:
    lines = text.splitlines(True)
    if not section_exists(lines, "YAAIRF"):
        clone = clone_gairc(lines)
        s, e = section_range(lines, "NAAIRC")
        ins = ["\r\n", CREDIT + "\r\n", "[YAAIRF]\r\n"] + [ln + "\r\n" for ln in clone] + ["\r\n"]
        lines[e:e] = ins
    # [GAAIRC] Owner -= YuriCountry
    s, e = section_range(lines, "GAAIRC")
    for i in range(s, e):
        if lines[i].strip().startswith("Owner="):
            if ",YuriCountry" in lines[i]:
                lines[i] = lines[i].replace(",YuriCountry", "", 1)
            else:
                assert lines[i].strip() == "Owner=British,French,Germans,Americans,Alliance", lines[i]
            break
    # [General] PrerequisiteRadar += YAAIRF
    s, e = section_range(lines, "General")
    hits = [i for i in range(s, e) if lines[i].strip().startswith("PrerequisiteRadar=")]
    assert len(hits) == 1
    if "YAAIRF" not in lines[hits[0]]:
        lines[hits[0]] = lines[hits[0]].replace("NAPSIS", "NAPSIS,YAAIRF", 1) \
            if "NAPSIS" in lines[hits[0]] else lines[hits[0]].rstrip("\r\n") + ",YAAIRF\r\n"
    append_registration(lines, "BuildingTypes", "YAAIRF")
    append_registration(lines, "Animations", "YAAIRF_A")
    return "".join(lines)


def edit_art(text: str) -> str:
    lines = text.splitlines(True)
    if not section_exists(lines, "YAAIRF"):
        s, e = section_range(lines, "NAAIRC")
        ins = [CREDIT + "\r\n", "[YAAIRF]\r\n"] + [ln + "\r\n" for ln in ART_SECTIONS["YAAIRF"]] + ["\r\n"]
        lines[e:e] = ins
    if not section_exists(lines, "YAAIRF_A"):
        s, e = section_range(lines, "NAAIRC_D")
        ins = ["\r\n"]
        for name in ["YAAIRFBB", "YAAIRF_A"]:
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


def dec_rle(data, off, fw, fh):
    out = bytearray(fw * fh)
    ol = 0
    for _ in range(fh):
        ll = struct.unpack_from("<H", data, off)[0]
        end = off + ll
        off += 2
        oo = ol
        nxt = ol + fw
        rz = False
        while off < end:
            if oo >= nxt:
                break
            if rz:
                rz = False
                for _ in range(data[off]):
                    if oo < nxt:
                        out[oo] = 0
                        oo += 1
            elif data[off] == 0:
                rz = True
            else:
                out[oo] = data[off]
                oo += 1
            off += 1
        ol = nxt
    return bytes(out)


def render_cameo(fm7):
    fm_ra2 = ra2mix.read(os.path.join(ROOT, "ra2.mix"))
    cache = ra2mix.read(mix_data=fm_ra2["cache.mix"])
    pal_raw = cache["uniturb.pal"]
    scale2 = 2 if max(pal_raw) <= 63 else 1
    pal = [tuple(v * scale2 for v in pal_raw[i * 3:i * 3 + 3]) for i in range(256)]

    def frame(name):
        d = fm7[name]
        _, W, H, _ = struct.unpack_from("<HHHH", d, 0)
        x, y, w, h = struct.unpack_from("<HHHH", d, 8)
        fl = struct.unpack_from("<I", d, 16)[0]
        do = struct.unpack_from("<I", d, 28)[0]
        pix = dec_rle(d, do, w, h) if fl & 2 else d[do:do + w * h]
        arr = np.frombuffer(pix[:w * h], dtype=np.uint8).reshape(h, w)
        canvas = np.zeros((H, W, 4), dtype=np.uint8)
        rgb = np.array(pal, dtype=np.uint8)[arr]
        region = canvas[y:y + h, x:x + w]
        mask = arr != 0
        region[mask] = np.dstack([rgb, np.full((h, w), 255, dtype=np.uint8)])[mask]
        canvas[y:y + h, x:x + w] = region
        return Image.fromarray(canvas, "RGBA")

    comp = Image.alpha_composite(frame("ygairfbb.shp"), frame("ygairf.shp"))
    bbox = comp.getchannel("A").getbbox()
    crop = comp.crop(bbox)
    bg = Image.new("RGBA", crop.size, (0, 0, 0, 255))
    bg.alpha_composite(crop)
    rgb = ImageOps.expand(bg.convert("RGB"), border=8, fill=(0, 0, 0))
    scale = min(60 / rgb.width, 48 / rgb.height)
    nw, nh = max(1, round(rgb.width * scale)), max(1, round(rgb.height * scale))
    small = rgb.resize((nw, nh), Image.LANCZOS)
    canvas = Image.new("RGB", (60, 48), (0, 0, 0))
    canvas.paste(small, ((60 - nw) // 2, (48 - nh) // 2))
    pal_im = canvas.convert("P", palette=Image.ADAPTIVE, colors=256)
    buf = io.BytesIO()
    pal_im.save(buf, format="PCX")
    return buf.getvalue(), bbox, (nw, nh)


def main() -> int:
    dry = "--dry-run" in sys.argv
    mix_path = os.path.join(ROOT, "expandmd07.mix")
    mix_sha_before = sha256(open(mix_path, "rb").read())
    fm = ra2mix.read(mix_path)
    for n in LOOSE_SHP:
        assert n in fm, f"missing in expandmd07.mix: {n}"

    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"]
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"]
    csf_data = open(os.path.join(ROOT, "ra2md.csf"), "rb").read()
    smart_data = open(SMARTAI, "rb").read()

    new_rules = edit_rules(rules_data["rulesmd.ini"].decode("latin-1"))
    new_art = edit_art(art_data["artmd.ini"].decode("latin-1"))
    new_csf = csf_append(csf_data, "Name:YAAIRF", "Yuri Airfield")
    cameo_pcx, bbox, fitted = render_cameo(fm)

    new_smart = smart_data
    for old, new in [
        (b'"NARADR", "NAAIRC", "NAPSIS"', b'"NARADR", "NAAIRC", "YAAIRF", "NAPSIS"'),
        (b'{ "NARADR", "NAAIRC", "GAAIRC", "YAGRND" }', b'{ "NARADR", "NAAIRC", "YAAIRF", "GAAIRC", "YAGRND" }'),
    ]:
        if old in new_smart:
            assert new_smart.count(old) == 1, old
            new_smart = new_smart.replace(old, new)
        else:
            assert b'YAAIRF' in new_smart, old[:40]

    rl = new_rules.splitlines(True)
    s, e = section_range(rl, "YAAIRF")
    print("--- [YAAIRF] rules clone ---")
    for ln in rl[s - 1:e]:
        print(" ", ln.rstrip())
    print(f"--- cameo rendered from SHP: bbox={bbox} fitted={fitted} into 60x48, pcx={len(cameo_pcx)} bytes ---")

    if dry:
        print("\n[dry-run] nothing written")
        return 0

    os.makedirs(BACKUP, exist_ok=True)

    def backup(name, data_bytes):
        bak = os.path.join(BACKUP, name + ".before-yaairf")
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
    dst = os.path.join(ROOT, "yaairf.pcx")
    if os.path.exists(dst) and sha256(open(dst, "rb").read()) == sha256(cameo_pcx):
        print("loose yaairf.pcx: already identical, skip")
    else:
        if os.path.exists(dst):
            bak_icon = os.path.join(BACKUP, "yaairf.pcx.before")
            if not os.path.exists(bak_icon):
                open(bak_icon, "wb").write(open(dst, "rb").read())
        open(dst, "wb").write(cameo_pcx)
        print("loose yaairf.pcx: written (rendered from SHP, 60x48 black bg)")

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
    s, e = section_range(rl, "YAAIRF")
    body = "".join(rl[s:e])
    for need in ["UIName=Name:YAAIRF", "Name=Yuri Airfield", "Owner=YuriCountry",
                 "Prerequisite=YACNST,PROC", "AIBasePlanningSide=2", "NumberOfDocks=4",
                 "Radar=yes", "Factory=AircraftType"]:
        assert need in body, need
    s, e = section_range(rl, "GAAIRC")
    owner_line = next(ln for ln in rl[s:e] if ln.strip().startswith("Owner="))
    assert "YuriCountry" not in owner_line and "Russians" not in owner_line, owner_line
    s, e = section_range(rl, "BuildingTypes")
    assert any(ln.strip().endswith("=YAAIRF") for ln in rl[s:e])
    s, e = section_range(rl, "Animations")
    assert any(ln.strip().endswith("=YAAIRF_A") for ln in rl[s:e])
    s, e = section_range(rl, "General")
    assert any("PrerequisiteRadar=" in ln and "YAAIRF" in ln for ln in rl[s:e])
    blocks, strings, last_end, labels = csf_parse(open(os.path.join(ROOT, "ra2md.csf"), "rb").read())
    assert labels["name:yaairf"] == "Yuri Airfield"
    assert blocks == strings and last_end == os.path.getsize(os.path.join(ROOT, "ra2md.csf"))
    im = Image.open(os.path.join(ROOT, "yaairf.pcx")).convert("RGB")
    assert im.size == (60, 48) and im.getpixel((0, 0)) == (0, 0, 0)
    for n in LOOSE_SHP:
        assert sha256(open(os.path.join(ROOT, n), "rb").read()) == sha256(fm[n])
    assert sha256(open(mix_path, "rb").read()) == mix_sha_before
    assert new_smart.count(b'"YAAIRF"') >= 2
    print("verify: OK ([YAAIRF] clone+registrations, GAAIRC owner w/o Yuri, art, CSF, cameo, loose, smart_ai; expandmd07 unchanged)")
    print("backup dir:", BACKUP)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
