#!/usr/bin/env python3
"""Add [AMX50B] as the French main battle tank (replaces Grizzly role).

In this install there is no [GTNK] rules section at all; the Allied MBT
roles are per-country tags ([CLG1]/[CLG2] British, [AM1]/[AM2] American).
AMX50B voxel models + art sections already sit in expandmd07.mix / artmd.ini
but no rules tag referenced them. This script clones [AM1] -> [AMX50B]:
  Owner/RequiredHouses = French, Image/Voxel/TurretVoxel/HVA -> AMX50B*,
  BarrelVoxel lines dropped (no amx50bbarl file in the mix),
  UIName=Name:AMX50B (CSF string appended: "AMX 50B"),
  registered at the end of [VehicleTypes]; loose amx50b*.vxl/.hva extracted
  from expandmd07.mix (read-only; mix may be held by XCC).
Art sections [AMX50B]/[_2]/[_3] already exist and are untouched
(promotion variants stay unwired in INI, as before).
Usage: python scripts\\add_amx50b_french_tank.py [--dry-run]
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
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
LOOSE = ["amx50b.vxl", "amx50btur.vxl", "amx50b.hva", "amx50btur.hva"]
CREDIT = "; AMX 50B - Voxel=yes (Mod Haven, Discord)"

REPLACEMENTS = [
    ("Name=AM1 Tank", "Name=AMX 50B"),
    ("UIName=Name:M1", "UIName=Name:AMX50B"),
    ("Image=M1", "Image=AMX50B"),
    ("Owner=Americans,Alliance", "Owner=French"),
    ("RequiredHouses=Americans,Alliance", "RequiredHouses=French"),
    ("Voxel=M1.vxl", "Voxel=AMX50B.vxl"),
    ("TurretVoxel=M1tur.vxl", "TurretVoxel=AMX50Btur.vxl"),
    ("VoxelHVA=M1.hva", "VoxelHVA=AMX50B.hva"),
    ("TurretHVA=M1tur.hva", "TurretHVA=AMX50Btur.hva"),
]
DROP_LINES = ["BarrelVoxel=M1barl.vxl", "BarrelHVA=M1barl.hva"]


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


def clone_am1(lines):
    s, e = section_range(lines, "AM1")
    body = [ln.rstrip("\r\n") for ln in lines[s:e]]
    while body and (not body[-1].strip() or body[-1].strip().startswith(";")):
        body.pop()
    seen = set()
    out = []
    for ln in body:
        st = ln.strip()
        if st in DROP_LINES:
            seen.add(st)
            continue
        replaced = False
        for old, new in REPLACEMENTS:
            if st == old:
                out.append(new)
                seen.add(old)
                replaced = True
                break
        if not replaced:
            out.append(ln)
    assert seen == {o for o, _ in REPLACEMENTS} | set(DROP_LINES), seen
    return out


def edit_rules(text: str) -> str:
    lines = text.splitlines(True)
    if not section_exists(lines, "AMX50B"):
        clone = clone_am1(lines)
        s, e = section_range(lines, "AM2")
        ins = ["\r\n", CREDIT + "\r\n", "[AMX50B]\r\n"] + [ln + "\r\n" for ln in clone] + ["\r\n"]
        lines[e:e] = ins
    # registration (dynamic next index)
    s, e = section_range(lines, "VehicleTypes")
    entries = []
    for i in range(s, e):
        m = re.match(r"\s*(\d+)=(\S+)", lines[i])
        if m:
            entries.append((int(m.group(1)), m.group(2), i))
    if not any(t == "AMX50B" for _, t, _ in entries):
        mx, _, idx = max(entries)
        lines[idx + 1:idx + 1] = [f"{mx + 1}=AMX50B\r\n"]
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
    art_sha = {n: sha256(open(os.path.join(ROOT, n), "rb").read())
               for n in ["artmd.ini", "ART_CNCNET.INI"]}

    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"], "rules twins differ before edit"
    csf_data = open(os.path.join(ROOT, "ra2md.csf"), "rb").read()

    new_rules = edit_rules(rules_data["rulesmd.ini"].decode("latin-1"))
    new_csf = csf_append(csf_data, "Name:AMX50B", "AMX 50B")

    rl = new_rules.splitlines(True)
    s, e = section_range(rl, "AMX50B")
    print("--- [AMX50B] rules clone ---")
    for ln in rl[s - 1:e]:
        print(" ", ln.rstrip())
    s, e = section_range(rl, "VehicleTypes")
    reg = [ln.strip() for ln in rl[s:e] if ln.strip().endswith("=AMX50B")]
    print("registration:", reg)

    if dry:
        print("\n[dry-run] nothing written")
        return 0

    changed = (new_rules.encode("latin-1") != rules_data["rulesmd.ini"]
               or new_csf != csf_data)
    if not changed:
        print("already present, nothing to do")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    for n in RULES_FILES:
        bak = os.path.join(BACKUP, n + ".before-amx50b")
        if not os.path.exists(bak):
            open(bak, "wb").write(rules_data[n])
            print(f"backup {n} -> {bak}")
        open(os.path.join(ROOT, n), "wb").write(new_rules.encode("latin-1"))
    bak = os.path.join(BACKUP, "ra2md.csf.before-amx50b")
    if not os.path.exists(bak):
        open(bak, "wb").write(csf_data)
        print(f"backup ra2md.csf -> {bak}")
    open(os.path.join(ROOT, "ra2md.csf"), "wb").write(new_csf)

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
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert r1 == r2 == new_rules.encode("latin-1")
    rl = r1.decode("latin-1").splitlines(True)
    s, e = section_range(rl, "AMX50B")
    body = "".join(rl[s:e])
    for need in ["UIName=Name:AMX50B", "Name=AMX 50B", "Image=AMX50B", "Owner=French",
                 "RequiredHouses=French", "Voxel=AMX50B.vxl", "TurretVoxel=AMX50Btur.vxl",
                 "Primary=AM1Gun", "Prerequisite=GAWEAP"]:
        assert need in body, need
    assert "BarrelVoxel" not in body
    s, e = section_range(rl, "VehicleTypes")
    assert any(ln.strip().endswith("=AMX50B") for ln in rl[s:e])
    blocks, strings, last_end, labels = csf_parse(open(os.path.join(ROOT, "ra2md.csf"), "rb").read())
    assert labels["name:amx50b"] == "AMX 50B"
    assert blocks == strings and last_end == os.path.getsize(os.path.join(ROOT, "ra2md.csf"))
    for n in LOOSE:
        assert sha256(open(os.path.join(ROOT, n), "rb").read()) == sha256(fm[n])
    for n, h in art_sha.items():
        assert sha256(open(os.path.join(ROOT, n), "rb").read()) == h, f"{n} changed!"
    assert sha256(open(mix_path, "rb").read()) == mix_sha_before
    print("verify: OK ([AMX50B] French tank, registration, CSF, loose; art+mix untouched)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
