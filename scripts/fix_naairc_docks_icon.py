#!/usr/bin/env python3
"""NAAIRC: 4 docking spots (was 2) + fixed cameo icon background.

Art offsets DockingOffset0=(20,-230) and DockingOffset1=(20,160) (author's,
kept). Added DockingOffset2=(190,-190) (east corner of bib platform) and
DockingOffset3=(-190,190) (west corner), inset from the bib diamond corners
(190,-190)/(-190,190) in lepton space, with AircraftDockingDir2=32 /
Dir3=96 in rules and NumberOfDocks 2 -> 4. Positions are tunable in art
[NAAIRC] DockingOffset2/3 if a parked MiG overlaps the tower visually.

Icon: expandmd07 cameo.png has transparent (white,0) background; the first
conversion flattened it to white. This reconverts properly: crop to alpha
bbox, composite on black, fit into standard 60x48 cameo frame, save as
indexed PCX with black background. Written to loose naairc.pcx.
Usage: python scripts\\fix_naairc_docks_icon.py [--dry-run]
"""
import hashlib
import io
import os
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402
from PIL import Image  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
NEW_OFFSETS = ["DockingOffset2=190,-190,0", "DockingOffset3=-190,190,0"]
NEW_DIRS = ["AircraftDockingDir2=32", "AircraftDockingDir3=96"]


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


def edit_art(text: str) -> str:
    lines = text.splitlines(True)
    s, e = section_range(lines, "NAAIRC")
    if any(ln.strip().startswith("DockingOffset2=") for ln in lines[s:e]):
        assert any(ln.strip() == NEW_OFFSETS[0] for ln in lines[s:e])
        assert any(ln.strip() == NEW_OFFSETS[1] for ln in lines[s:e])
        return text
    idx = next(i for i in range(s, e) if lines[i].strip().startswith("DockingOffset1="))
    lines[idx + 1:idx + 1] = [ln + "\r\n" for ln in NEW_OFFSETS]
    return "".join(lines)


def edit_rules(text: str) -> str:
    lines = text.splitlines(True)
    s, e = section_range(lines, "NAAIRC")
    changed = False
    for i in range(s, e):
        if lines[i].strip() == "NumberOfDocks=2":
            lines[i] = lines[i].replace("NumberOfDocks=2", "NumberOfDocks=4")
            changed = True
            break
    else:
        assert any(lines[i].strip() == "NumberOfDocks=4" for i in range(s, e))
    if not any(lines[i].strip().startswith("AircraftDockingDir2=") for i in range(s, e)):
        idx = next(i for i in range(s, e) if lines[i].strip().startswith("AircraftDockingDir1="))
        lines[idx + 1:idx + 1] = [ln + "\r\n" for ln in NEW_DIRS]
        changed = True
    return "".join(lines)


def make_cameo_pcx(png_bytes: bytes):
    src = Image.open(io.BytesIO(png_bytes)).convert("RGBA")
    bbox = src.getchannel("A").getbbox()
    assert bbox is not None, "cameo.png is fully transparent"
    crop = src.crop(bbox)
    bg = Image.new("RGBA", crop.size, (0, 0, 0, 255))
    bg.alpha_composite(crop)
    rgb = bg.convert("RGB")
    # small black margin so the radar dish is not clipped at the frame edge
    from PIL import ImageOps
    rgb = ImageOps.expand(rgb, border=8, fill=(0, 0, 0))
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
    cameo_pcx, bbox, fitted = make_cameo_pcx(fm["cameo.png"])

    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"]
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"]
    new_art = edit_art(art_data["artmd.ini"].decode("latin-1"))
    new_rules = edit_rules(rules_data["rulesmd.ini"].decode("latin-1"))

    print(f"cameo alpha bbox={bbox}, fitted={fitted} into 60x48, pcx={len(cameo_pcx)} bytes")
    print(f"art offsets added: {NEW_OFFSETS}")
    print(f"rules: NumberOfDocks=4, dirs added: {NEW_DIRS}")
    if dry:
        print("\n[dry-run] nothing written")
        return 0

    os.makedirs(BACKUP, exist_ok=True)

    def backup(name, data_bytes):
        bak = os.path.join(BACKUP, name + ".before-docks-fix")
        if not os.path.exists(bak):
            open(bak, "wb").write(data_bytes)
            print(f"backup {name} -> {bak}")

    for n in ART_FILES:
        backup(n, art_data[n])
        open(os.path.join(ROOT, n), "wb").write(new_art.encode("latin-1"))
    for n in RULES_FILES:
        backup(n, rules_data[n])
        open(os.path.join(ROOT, n), "wb").write(new_rules.encode("latin-1"))

    dst = os.path.join(ROOT, "naairc.pcx")
    if os.path.exists(dst):
        old = open(dst, "rb").read()
        if sha256(old) != sha256(cameo_pcx):
            bak_icon = os.path.join(BACKUP, "naairc.pcx.before-icon-fix")
            if not os.path.exists(bak_icon):
                open(bak_icon, "wb").write(old)
            print("backup old naairc.pcx (white background version)")
            open(dst, "wb").write(cameo_pcx)
            print("naairc.pcx: rewritten (black background, cropped)")
        else:
            print("naairc.pcx: already identical, skip")
    else:
        open(dst, "wb").write(cameo_pcx)
        print("naairc.pcx: written")

    # verify
    a1 = open(os.path.join(ROOT, "artmd.ini"), "rb").read()
    a2 = open(os.path.join(ROOT, "ART_CNCNET.INI"), "rb").read()
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert a1 == a2 and r1 == r2
    al = a1.decode("latin-1").splitlines(True)
    rl = r1.decode("latin-1").splitlines(True)
    s, e = section_range(al, "NAAIRC")
    body = "".join(al[s:e])
    for need in NEW_OFFSETS + ["DockingOffset0=20,-230,0", "DockingOffset1=20,160,0"]:
        assert need in body, need
    s, e = section_range(rl, "NAAIRC")
    body = "".join(rl[s:e])
    assert "NumberOfDocks=4" in body
    for need in NEW_DIRS:
        assert need in body, need
    im = Image.open(io.BytesIO(open(dst, "rb").read())).convert("RGB")
    assert im.size == (60, 48)
    for xy in [(0, 0), (59, 0), (0, 47), (59, 47)]:
        assert im.getpixel(xy) == (0, 0, 0), (xy, im.getpixel(xy))
    assert sha256(open(mix_path, "rb").read()) == mix_sha_before
    print("verify: OK (4 docks, dirs, cameo 60x48 black corners, expandmd07 unchanged)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
