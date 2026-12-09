"""Fix MCVF/MCVB faction logos (1-.shp, 2-.shp, 3-.shp in expandmd07.mix).

Why: in gamemd these AnimClass animations are drawn with the global
ANIM.PAL palette, not with the `Palette=logo` written in artmd.ini
(the engine ignores that key for animations; the Ares custom-palette
key is `CustomPalette=`). The SHPs were authored for logo.pal, so in
game they render garbled (luminance-inverted-looking) under ANIM.PAL.

Fix: requantize every pixel index from logo.pal colours to the
nearest ANIM.PAL colour, in place inside the RLE streams. File sizes
and MIX offsets do not change; transparency (index 0) is preserved.
In game the logos then show their intended colours.

Also moves the shared SHP frames down (frame_y -60 -> +80): the
MCVB building-slot logo then sits at the front foot of a deployed
Construction Yard instead of hidden behind the building body
(slot anims draw before the body, so only parts beyond its
silhouette are visible). MCVF floating icons use the same frames
and move down by the same delta; this script compensates them
with art YDrawOffset on the [MCVF*] sections (verified in-game:
rules DrawOffset does not move the icon, art YDrawOffset does). Logo AnimTypes also get Rate=200 (2x speed).
Using a separate, higher B-variant AnimType/effect pair for
Construction Yards so their icons also float clear of the roof.
Both the mix and the loose
copies are updated (this install loads the loose files at
runtime - see below).

    python scripts/fix_mcvf_logos.py [--dry-run]

Backups go to _backup_mcvf_logos_20261209/. Close XCC Mixer first if
it holds expandmd07.mix open.

Loose copies matter: verified in-game 2026-12-09 that this install
loads these SHPs from the loose files in the game folder, not from
expandmd07.mix (deleting the loose copies makes the animations
disappear entirely, patched mix or not). So this script patches the
MIX and writes the patched entries back as loose 1-.shp/2-.shp/
3-.shp next to it, keeping both copies identical. Do not delete the
loose files.

Note on spawn: Phobos AttachEffect animations appear on MCVs created
by production (factory-built or SpawnUnit), not on the starting MCV
or a deployed Construction Yard - verified in-game with the original
files. Test with a built second MCV.
"""
import hashlib
import os
import shutil
import struct
import sys
import zlib

GAME_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MIX_NAME = "expandmd07.mix"
BACKUP_DIR = "_backup_mcvf_logos_20261209"
TARGETS = ["1-.shp", "2-.shp", "3-.shp"]
# Shared SHP frame_y rewrite: moves the MCVB building-slot logo down
# to the front foot of a deployed Construction Yard instead of behind
# the building body (slot anims draw before the body, so only parts
# beyond its silhouette are visible; the original frame_y=-60 hid
# the logo behind the building). MCVF icons move down too and are
# compensated via art YDrawOffset=-delta.
NEW_FRAME_Y = 80
FRAME_X_DELTA = 0
MCVF_YDRAW_OFFSET = -140
MCVB_YDRAW_OFFSET = -180
ANIM_RATE = 200
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]


# Retail ANIM.PAL (ra2.mix -> cache.mix, entry a64c5120), 768 bytes.
ANIM_PAL_SHA256 = "341e85171041e7c8be53d5533d96a9bf86b402d9d67335713369354aaa5707af"
ANIM_PAL_HEX = (
    "3f003f3f3f3f3f3f343f3f2c3f3e24353d3f3f3e1b3a3a3b3f3d143c38313f3d0a2d3c3f343c2c303f243737373f3d023e352b2f3f1d223f3f34353f"
    "3f33243f351b3f351335352b223b3a2c343f3f340b333333343424253d1a3f340036331c3933152c3336203f0f25343f2e2f3a2e2e3f3e2d1b2c3424"
    "3b2a333f2c132a2e3f2234342f2f2a2f2e2f282f3b3731083733003f2c0a362c232e2a3f1c3b122e2a3b3f2c002a2f28352c1b1a323f2a2a3f282e2e"
    "2a2a3b2a2b3630292f252c3f362b132f2a2a123f072d2c233d251a352b0c2a2a2e2d2c1d252b342a2a2a3e2413372b003e240a232b2c10313f2e2a14"
    "2a26331f3017242b242a262d3f230134241b322033252b1d23263c33202e3d1e1c2526342b262234241324262d1c273c26262635230b2626223d1d12"
    "2c241c2226263622022d23133f1c0a033b012126202e1d2e2622282e230b361b1b3f1b0026222225221c341c13222226222222242214341c0a1c2227"
    "2c1d1a1c2516132c0c3c1511261d1d2c1c13351a020f2338261d193f1118261d15221d1d3e130a261d11221e19181d372c1b0b1a1d2e221d153d1300"
    "1d1d1d3514122d1a031d1e19261919201d1026191534140a22191d191d1d2619111b1b22191e18221919251a0c221915131c2c1d191d2c1413221911"
    "351201251a043e0c060c1f2d1d19192b140b19191d131b231c1914022a021919193b0c002415132c130219152a330c11151b131f19001915221d1515"
    "330b0a1d170914171d1d151024120a0d1635340c0013142e1915151915102412022011112c0b0a13132315151509182519111d151511041e0d191115"
    "1115151911111c11041b110b11150f2d0900111219220c083e0000151111111115230b00110c2915110211111113100c0b11170810241b0c08340000"
    "120c111b0a010b0d1b0018032b02000c0c14120a09020e1d2401001309020b0a0a010c130a08041b0000060614000c000209090d040408011d0c0400"
    "1300000904080804040804000302180404040c000004040000040400011208000000040000000a040000000004000000"
)


def mix_hash(name):
    up = name.upper().encode()
    r = len(up) % 4
    if r:
        up = up + bytes([r]) + bytes([up[len(up) - r]]) * (3 - r)
    return zlib.crc32(up) & 0xFFFFFFFF


def parse_mix(data):
    marker, flags, count, body_size = struct.unpack_from("<HHHI", data, 0)
    if marker != 0 or flags != 0:
        raise ValueError(f"expected unencrypted new-format MIX, got marker={marker:#x} flags={flags:#x}")
    entries = []
    body = 10 + count * 12
    for i in range(count):
        eid, off, size = struct.unpack_from("<III", data, 10 + i * 12)
        entries.append((eid, off, size))
    if body + body_size != len(data):
        raise ValueError(f"MIX size mismatch: header end {body + body_size} != file {len(data)}")
    return entries, body


def entry_bytes(data, body, entries, name):
    h = mix_hash(name)
    for eid, off, size in entries:
        if eid == h:
            return data[body + off : body + off + size], off, size
    raise KeyError(name)


def nearest_index(colour, pal):
    best, best_d = 1, None
    for j in range(1, 256):
        d = sum((pal[j][k] - colour[k]) ** 2 for k in range(3))
        if best_d is None or d < best_d:
            best, best_d = j, d
    return best


def walk_frame_literals(data, i):
    """Yield (file_offset, index) for literal pixels of frame i; validate RLE."""
    hdr = data[8 + i * 24 : 8 + (i + 1) * 24]
    fw, fh = struct.unpack_from("<HH", hdr, 4)
    fmt = hdr[8]
    if not (fmt & 2):
        raise ValueError(f"frame {i}: expected RLE-Zero format bit, got fmt={fmt}")
    pos = struct.unpack_from("<I", hdr, 20)[0]
    out = []
    for _row in range(fh):
        raw_len = struct.unpack_from("<H", data, pos)[0]
        line_end = pos + raw_len
        pos += 2
        row_pix = 0
        while row_pix < fw:
            if pos >= line_end:
                raise ValueError(f"frame {i}: row under-run")
            b = data[pos]
            if b != 0:
                out.append((pos, b))
                pos += 1
                row_pix += 1
            else:
                pos += 2
                row_pix += min(data[pos - 1], fw - row_pix)
        pos = line_end
    return out


def transform_shp(data, mapping, shift=False):
    count = struct.unpack_from("<H", data, 6)[0]
    patched = bytearray(data)
    changed = 0
    delta = None
    for i in range(count):
        if shift:
            old_y = struct.unpack_from("<h", data, 8 + i * 24 + 2)[0]
            struct.pack_into("<h", patched, 8 + i * 24 + 2, NEW_FRAME_Y)
            old_x = struct.unpack_from("<h", data, 8 + i * 24)[0]
            struct.pack_into("<h", patched, 8 + i * 24, old_x + FRAME_X_DELTA)
            if delta is None:
                delta = NEW_FRAME_Y - old_y
            elif NEW_FRAME_Y - old_y != delta:
                raise ValueError(f"frame {i}: frame_y {old_y} differs from first frame")
        for off, idx in walk_frame_literals(data, i):
            new = mapping[idx]
            if new == 0:
                raise ValueError(f"frame {i}: index {idx} maps to transparent 0")
            if new != idx:
                patched[off] = new
                changed += 1
    return bytes(patched), changed, delta


def decoded_pixels(data):
    count = struct.unpack_from("<H", data, 6)[0]
    pixels = []
    for i in range(count):
        hdr = data[8 + i * 24 : 8 + (i + 1) * 24]
        fw, fh = struct.unpack_from("<HH", hdr, 4)
        frame = bytearray()
        pos = struct.unpack_from("<I", hdr, 20)[0]
        for _row in range(fh):
            raw_len = struct.unpack_from("<H", data, pos)[0]
            line_end = pos + raw_len
            pos += 2
            row_pix = 0
            while row_pix < fw:
                b = data[pos]
                pos += 1
                if b:
                    frame.append(b)
                    row_pix += 1
                else:
                    vis = min(data[pos], fw - row_pix)
                    pos += 1
                    frame.extend(b"\x00" * vis)
                    row_pix += vis
            pos = line_end
        pixels.append(bytes(frame))
    return pixels


def colour_rms(orig_shp, new_shp, src_pal, dst_pal):
    """Weighted RMS (6-bit units) between orig rendered in src_pal and new in dst_pal."""
    err = tot = 0
    for fo, fn in zip(decoded_pixels(orig_shp), decoded_pixels(new_shp)):
        for a, b in zip(fo, fn):
            if a == 0:
                continue
            if b == 0:
                return float("inf")
            err += sum((dst_pal[b][k] - src_pal[a][k]) ** 2 for k in range(3))
            tot += 1
    return (err / tot) ** 0.5 if tot else 0.0


def main(argv):
    dry = "--dry-run" in argv
    mix_path = os.path.join(GAME_DIR, MIX_NAME)
    data = open(mix_path, "rb").read()
    backup_mix = os.path.join(GAME_DIR, BACKUP_DIR, MIX_NAME + ".orig")
    if os.path.exists(backup_mix) and "--force" not in argv:
        with open(backup_mix, "rb") as f:
            if f.read() != data:
                print("ERROR: expandmd07.mix differs from the .orig backup - it looks "
                      "already patched. Restore the backup first, or pass --force.",
                      file=sys.stderr)
                return 2
    entries, body = parse_mix(data)

    anim_raw = bytes.fromhex(ANIM_PAL_HEX)
    assert len(anim_raw) == 768, len(anim_raw)
    assert hashlib.sha256(anim_raw).hexdigest() == ANIM_PAL_SHA256, "embedded ANIM.PAL corrupt"
    anim_pal = [tuple(anim_raw[i * 3 : i * 3 + 3]) for i in range(256)]

    logo_raw, _, _ = entry_bytes(data, body, entries, "logo.pal")
    if len(logo_raw) != 768:
        raise ValueError(f"logo.pal in mix is {len(logo_raw)} bytes, expected 768")
    logo_pal = [tuple(logo_raw[i * 3 : i * 3 + 3]) for i in range(256)]
    mapping = [0] + [nearest_index(logo_pal[i], anim_pal) for i in range(1, 256)]

    patched_mix = bytearray(data)
    deltas = set()
    for name in TARGETS:
        raw, off, size = entry_bytes(data, body, entries, name)
        out, changed, delta = transform_shp(raw, mapping, shift=True)
        deltas.add(delta)
        assert len(out) == len(raw), "transformed SHP size changed"
        if decoded_pixels(out) == decoded_pixels(raw):
            print(f"{name}: WARNING no pixel changed (already converted?)")
        rms = colour_rms(raw, out, logo_pal, anim_pal)
        print(f"{name}: {size} bytes, {changed} literals remapped, "
              f"frame_y delta {delta:+d}, "
              f"in-game RMS vs intended logo colours = {rms:.2f}/63")
        patched_mix[body + off : body + off + size] = out
    assert len(deltas) == 1, f"frame_y deltas differ across SHPs: {deltas}"
    (delta,) = deltas

    # Art: [MCVF*] YDrawOffset compensates the frame shift for vehicles;
    # [MCVFB*] sections (YDrawOffset MCVB_YDRAW_OFFSET) are the higher
    # Construction-Yard variants. Verified in-game: rules DrawOffset
    # does not move the icon, art YDrawOffset does.
    import re
    art_new = {}
    for art_name in ART_FILES:
        text = open(os.path.join(GAME_DIR, art_name), "rb").read().decode("latin-1")
        nl = "\r\n" if "\r\n" in text else "\n"
        def repl(m):
            return m.group(1) + f"YDrawOffset={MCVF_YDRAW_OFFSET}" + nl
        text, n = re.subn(r"(\[MCVF[123]\]\r?\nImage=[^\r\n]*\r?\n)", repl, text, count=0)
        if n != 3:
            raise ValueError(f"{art_name}: expected 3 MCVF YDrawOffset inserts, found {n}")
        for sec in ("MCVF1", "MCVF2", "MCVF3"):
            text, n = re.subn(r"(\[" + sec + r"\](?:(?!\n\[).)*?Rate=)100(?=[\r\n])",
                              r"\g<1>" + str(ANIM_RATE), text, count=1, flags=re.S)
            if n != 1:
                raise ValueError(f"{art_name}: {sec} Rate=100 not found exactly once")
        for sec in ("MCVB1", "MCVB2", "MCVB3"):
            text, n = re.subn(r"(\[" + sec + r"\](?:(?!\n\[).)*?LoopCount=-1" + re.escape(nl) + r")",
                              r"\g<1>Rate=" + str(ANIM_RATE) + nl, text, count=1, flags=re.S)
            if n != 1:
                raise ValueError(f"{art_name}: {sec} LoopCount not found exactly once")
        print(f"{art_name}: logo AnimTypes Rate -> {ANIM_RATE}")
        b_sections = ""
        for num in (1, 2, 3):
            b_sections += (f"[MCVF{num}B]{nl}Image={num}-{nl}Palette=logo{nl}"
                           f"YDrawOffset={MCVB_YDRAW_OFFSET}{nl}Remapable=no{nl}Normalized=yes{nl}"
                           f"Layer=top{nl}Start=0{nl}LoopStart=0{nl}LoopEnd=59{nl}LoopCount=-1{nl}"
                           f"AttachedAnimPosition=center{nl}UseCenterCoordsIfAttached=true{nl}Rate={ANIM_RATE}{nl}{nl}")
        anchor = "[MCVB1]" + nl
        assert text.count(anchor) == 1, art_name
        text = text.replace(anchor, b_sections + anchor + "Image=1-" + nl, 1) if False else text.replace(anchor, b_sections + anchor, 1)
        art_new[art_name] = text.encode("latin-1")
        print(f"{art_name}: [MCVF*] YDrawOffset={MCVF_YDRAW_OFFSET}, [MCVFB*] sections added")

    # Rules: register B AnimTypes, catalog entries, B effect sections,
    # and point only the Construction Yards at the B effects.
    rules_new = {}
    for rules_name in RULES_FILES:
        raw_b = open(os.path.join(GAME_DIR, rules_name), "rb").read()
        nl_b = b"\r\n" if b"\r\n" in raw_b else b"\n"
        def rep(old, new, cnt=1):
            nonlocal raw_b
            assert raw_b.count(old) == cnt, (rules_name, old[:60], raw_b.count(old))
            raw_b = raw_b.replace(old, new)
        rep(b"1074=MCVF3" + nl_b,
            b"1074=MCVF3" + nl_b + b"1075=MCVF1B" + nl_b + b"1076=MCVF2B" + nl_b + b"1077=MCVF3B" + nl_b)
        rep(b"8=MCVF3EFF" + nl_b,
            b"8=MCVF3EFF" + nl_b + b"9=MCVF1BEFF" + nl_b + b"10=MCVF2BEFF" + nl_b + b"11=MCVF3BEFF" + nl_b)
        old_eff = nl_b.join([b"[MCVF3EFF]", b"Duration=-1", b"Animation=MCVF3", b"Animation.DrawOffset0=0,-350"]) + nl_b
        new_eff = old_eff + nl_b.join([b"", b"[MCVF1BEFF]", b"Duration=-1", b"Animation=MCVF1B", b"Animation.DrawOffset0=0,-50", b"",
                                       b"[MCVF2BEFF]", b"Duration=-1", b"Animation=MCVF2B", b"Animation.DrawOffset0=0,-350", b"",
                                       b"[MCVF3BEFF]", b"Duration=-1", b"Animation=MCVF3B", b"Animation.DrawOffset0=0,-350"]) + nl_b
        rep(old_eff, new_eff)
        for cy, old_e, new_e in [("GACNST", b"MCVF1EFF", b"MCVF1BEFF"),
                                 ("NACNST", b"MCVF2EFF", b"MCVF2BEFF"),
                                 ("YACNST", b"MCVF3EFF", b"MCVF3BEFF")]:
            old_b = nl_b.join([f"[{cy}]".encode(), f"UIName=Name:{cy}".encode(),
                               b"AttachEffect.AttachTypes=" + old_e]) + nl_b
            new_b = nl_b.join([f"[{cy}]".encode(), f"UIName=Name:{cy}".encode(),
                               b"AttachEffect.AttachTypes=" + new_e]) + nl_b
            rep(old_b, new_b)
        rules_new[rules_name] = raw_b
        print(f"{rules_name}: Animations 1075-1077, catalog 9-11, B effects, CY AttachTypes -> B")

    # Verify: patched mix parses, only the three entries differ.
    new_entries, _ = parse_mix(bytes(patched_mix))
    assert new_entries == entries, "MIX index changed"
    for eid, off, size in entries:
        old = data[body + off : body + off + size]
        new = bytes(patched_mix[body + off : body + off + size])
        name = next((t for t in TARGETS if mix_hash(t) == eid), None)
        assert (old == new) == (name is None), f"entry {eid:#010x} unexpected diff"

    if dry:
        print("dry-run: mix, loose SHPs, art and rules INIs not written")
        return 0

    backup_dir = os.path.join(GAME_DIR, BACKUP_DIR)
    os.makedirs(backup_dir, exist_ok=True)
    if not os.path.exists(backup_mix):
        shutil.copy2(mix_path, backup_mix)
        print(f"backup: {backup_mix}")
    for name in TARGETS:
        loose = os.path.join(GAME_DIR, name)
        if os.path.exists(loose):
            dst = os.path.join(backup_dir, name + ".orig")
            if not os.path.exists(dst):
                shutil.copy2(loose, dst)
    for ini_name in ART_FILES + RULES_FILES:
        dst = os.path.join(backup_dir, ini_name + ".orig")
        if not os.path.exists(dst):
            shutil.copy2(os.path.join(GAME_DIR, ini_name), dst)
            print(f"backup: {dst}")

    tmp_path = mix_path + ".patched-tmp"
    with open(tmp_path, "wb") as f:
        f.write(patched_mix)
    try:
        os.replace(tmp_path, mix_path)
    except PermissionError:
        os.remove(tmp_path)
        print(f"ERROR: {mix_path} is locked (XCC Mixer holding it?). "
              "Close XCC Mixer and re-run.", file=sys.stderr)
        return 2
    print(f"patched: {mix_path} ({len(patched_mix)} bytes, sizes unchanged)")
    # This install loads these SHPs from loose files, not from the MIX:
    # write the patched entries loose as well, keeping both copies identical.
    for name in TARGETS:
        raw, off, size = entry_bytes(bytes(patched_mix), body, entries, name)
        loose = os.path.join(GAME_DIR, name)
        with open(loose, "wb") as f:
            f.write(raw)
        print(f"loose patched: {loose} ({size} bytes)")
    for ini_name, content in list(art_new.items()):
        with open(os.path.join(GAME_DIR, ini_name), "wb") as f:
            f.write(content)
        print(f"art patched: {ini_name}")
    for rules_name, content in rules_new.items():
        with open(os.path.join(GAME_DIR, rules_name), "wb") as f:
            f.write(content)
        print(f"rules patched: {rules_name}")
    print("test in skirmish: factory-built MCV (floating MCVF icon) and "
          "deployed Construction Yard (MCVB logo at front foot, MCVFB icon "
          "floating above the roof).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
