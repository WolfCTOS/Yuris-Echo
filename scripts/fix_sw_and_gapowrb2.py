#!/usr/bin/env python3
"""SW sidebar master switch + GAPOWRB overlay image fix.

SW sidebar (Phobos): the feature is OFF by default. Docs require
uimd.ini [Sidebar] SuperWeaponSidebar=true (plus CameoHeight), rules
[General] SuperWeaponSidebarKeysEnabled, rules [AudioVisual]
SuperWeaponSidebar.AllowByDefault=true, and per-side PCX keys in rules
[GDI]/[Nod]/[ThirdSide] (in addition to uimd ones). Also Phobos may read
uimd.ini at init before the spawner mounts cncnet.mix, so the merged
uimd.ini (CnCNet content + SW sections + [Sidebar] master keys) is written
to ALL THREE sources: loose uimd.ini in game root, cncnet.mix entry, and
expandmd09.mix entry -- identical bytes everywhere.

GAPOWRB overlay: Image=GAPOWR_B + NewTheater=yes makes the engine look for
G<theatre>POWR_B.SHP (e.g. GTPOWR_B in Temperate), which does not exist;
generic fallback may not apply to anim image loading. Switch both
[GAPOWRB] and [GAPOWRB_D] to Image=GGAPOWR_B + NewTheater=no (exact loose
file ggpowr_b.shp in every theatre) and drop the building-only
Foundation/Height keys so the section matches the proven GAPOWR_A anim
pattern. Usage: python scripts\\fix_sw_and_gapowrb2.py [--dry-run]
"""
import hashlib
import os
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_swside_20261210")
BACKUP2 = os.path.join(ROOT, "_backup_gairc_20261209")
ART_FILES = ["artmd.ini", "ART_CNCNET.INI"]
RULES_FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]
CNC = os.path.join(ROOT, "cncnet.mix")
EXP09 = os.path.join(ROOT, "expandmd09.mix")
LOOSE_UIMD = os.path.join(ROOT, "uimd.ini")
DBDAT = "local mix database.dat"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def find_section(lines, name):
    target = f"[{name}]".lower()
    start = None
    for i, ln in enumerate(lines):
        if ln.strip().lower() == target:
            assert start is None, f"duplicate [{name}]"
            start = i + 1
        elif start is not None and ln.strip().startswith("["):
            return start, i
    assert start is not None, f"[{name}] not found"
    return start, len(lines)


def section_exists_ci(lines, name):
    return any(ln.strip().lower() == f"[{name}]".lower() for ln in lines)


def insert_after_header(lines, name, new_lines):
    s, e = find_section(lines, name)
    lines[s:s] = [ln + "\r\n" for ln in new_lines]
    return lines


def insert_at_section_end(lines, name, new_lines):
    s, e = find_section(lines, name)
    at = e
    while at > s and not lines[at - 1].strip():
        at -= 1
    lines[at:at] = [ln + "\r\n" for ln in new_lines]
    return lines


def side_keys(num):
    return [
        f"SuperWeaponSidebar.OnPCX=swside{num}on.pcx",
        f"SuperWeaponSidebar.OffPCX=swside{num}off.pcx",
        f"SuperWeaponSidebar.TopPCX=swside{num}top.pcx",
        f"SuperWeaponSidebar.CenterPCX=swside{num}center.pcx",
        f"SuperWeaponSidebar.BottomPCX=swside{num}bottom.pcx",
    ]


def edit_rules(text: str) -> str:
    lines = text.splitlines(True)
    # [General] hotkey toggles (insert right after header if absent)
    s, e = find_section(lines, "General")
    body = "".join(lines[s:e])
    add = []
    if "SuperWeaponSidebarKeysEnabled" not in body:
        add.append("SuperWeaponSidebarKeysEnabled=true")
    if "ToggleSuperWeaponSidebarKeyEnabled" not in body:
        add.append("ToggleSuperWeaponSidebarKeyEnabled=true")
    if add:
        lines = insert_after_header(lines, "General", add)
    # [AudioVisual] AllowByDefault
    s, e = find_section(lines, "AudioVisual")
    if "SuperWeaponSidebar.AllowByDefault" not in "".join(lines[s:e]):
        lines = insert_after_header(lines, "AudioVisual",
                                    ["SuperWeaponSidebar.AllowByDefault=true"])
    # per-side PCX keys in rules side sections
    for side, num in [("GDI", "03"), ("Nod", "04")]:
        if section_exists_ci(lines, side):
            s, e = find_section(lines, side)
            if "SuperWeaponSidebar.OnPCX" not in "".join(lines[s:e]):
                lines = insert_at_section_end(lines, side, side_keys(num))
    if section_exists_ci(lines, "ThirdSide"):
        s, e = find_section(lines, "ThirdSide")
        if "SuperWeaponSidebar.OnPCX" not in "".join(lines[s:e]):
            lines = insert_at_section_end(lines, "ThirdSide", side_keys("04"))
    else:
        if text and not text.endswith("\r\n"):
            lines.append("\r\n")
        lines.append("[ThirdSide]\r\n")
        lines += [ln + "\r\n" for ln in side_keys("04")]
    return "".join(lines)


def edit_art_gapowrb(text: str) -> str:
    lines = text.splitlines(True)
    for sec in ("GAPOWRB", "GAPOWRB_D"):
        s, e = find_section(lines, sec)
        out = []
        for ln in lines[s:e]:
            st = ln.strip()
            if st in ("Foundation=2x2", "Height=4"):
                continue
            if st == "Image=GAPOWR_B":
                ln = ln.replace("Image=GAPOWR_B", "Image=GGAPOWR_B", 1)
            elif st == "NewTheater=yes":
                ln = ln.replace("NewTheater=yes", "NewTheater=no", 1)
            out.append(ln)
        lines[s:e] = out
    return "".join(lines)


def merged_uimd(cnc_bytes: bytes) -> bytes:
    text = cnc_bytes.decode("latin-1")
    if "SuperWeaponSidebar=true" in text:
        return cnc_bytes
    assert "SuperWeaponSidebarKeysEnabled" in text, "cncnet uimd missing previous SW patch"
    lines = text.splitlines(True)
    s, e = find_section(lines, "Sidebar")
    lines[s:s] = ["SuperWeaponSidebar=true\r\n", "SuperWeaponSidebar.CameoHeight=50\r\n"]
    return "".join(lines).encode("latin-1")


def holders(path):
    import psutil
    out = []
    for p in psutil.process_iter(["pid", "name"]):
        nm = (p.info["name"] or "").lower()
        if p.info["pid"] == os.getpid() or not any(
                x in nm for x in ("gamemd", "ra2md", "xcc", "yuri", "cncnet", "syringe")):
            continue
        try:
            for f in p.open_files():
                if os.path.abspath(f.path) == os.path.abspath(path):
                    out.append((p.info["pid"], p.info["name"]))
        except Exception:
            pass
    return out


def patch_mix_uimd(path, merged, backup_name):
    orig = ra2mix.read(path)
    if sha256(orig["uimd.ini"]) == sha256(merged):
        print(f"{os.path.basename(path)}: uimd.ini already merged, skip")
        return
    bak = os.path.join(BACKUP, backup_name)
    if not os.path.exists(bak):
        open(bak, "wb").write(open(path, "rb").read())
        print(f"backup {os.path.basename(path)} -> {bak}")
    new_map = dict(orig)
    new_map["uimd.ini"] = merged
    tmp = path + ".swfix_newtmp"
    ra2mix.write(tmp, file_map=new_map)
    got = ra2mix.read(tmp)
    assert set(got) == set(orig)
    for k in orig:
        if k in ("uimd.ini", DBDAT):
            continue
        assert sha256(got[k]) == sha256(orig[k]), f"{path}: entry changed unexpectedly: {k}"
    if os.path.basename(path) == "cncnet.mix":
        sidec01 = ra2mix.read(mix_data=got["sidec01.mix"])
        assert len(sidec01["bkgdlg.shp"]) == 621216, "pause patch lost!"
    os.replace(tmp, path)
    print(f"{os.path.basename(path)}: uimd.ini patched ({len(merged)} bytes)")


def main() -> int:
    dry = "--dry-run" in sys.argv
    for p in (CNC, EXP09):
        h = holders(p)
        assert not h, f"{os.path.basename(p)} held by {h} -- close game/XCC first"
    mix07_sha = sha256(open(os.path.join(ROOT, "expandmd07.mix"), "rb").read())

    art_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in ART_FILES}
    rules_data = {n: open(os.path.join(ROOT, n), "rb").read() for n in RULES_FILES}
    assert art_data["artmd.ini"] == art_data["ART_CNCNET.INI"]
    assert rules_data["rulesmd.ini"] == rules_data["RULES_CNCNET.INI"]
    fm_cnc = ra2mix.read(CNC)
    merged = merged_uimd(fm_cnc["uimd.ini"])

    new_rules = edit_rules(rules_data["rulesmd.ini"].decode("latin-1"))
    new_art = edit_art_gapowrb(art_data["artmd.ini"].decode("latin-1"))

    print("--- merged uimd [Sidebar] master keys ---")
    for ln in merged.decode("latin-1").splitlines():
        if "SuperWeaponSidebar" in ln and ("=true" in ln or "CameoHeight" in ln):
            print(" ", ln.strip())
    print("--- rules additions: General keys, AudioVisual AllowByDefault, GDI/Nod/ThirdSide PCX ---")
    print("--- art GAPOWRB/GAPOWRB_D: Image=GGAPOWR_B, NewTheater=no, Foundation/Height dropped ---")
    if dry:
        print("\n[dry-run] nothing written")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    os.makedirs(BACKUP2, exist_ok=True)
    for n in RULES_FILES:
        bak = os.path.join(BACKUP2, n + ".before-swfix2")
        if not os.path.exists(bak):
            open(bak, "wb").write(rules_data[n])
            print(f"backup {n} -> {bak}")
        open(os.path.join(ROOT, n), "wb").write(new_rules.encode("latin-1"))
    for n in ART_FILES:
        bak = os.path.join(BACKUP2, n + ".before-swfix2")
        if not os.path.exists(bak):
            open(bak, "wb").write(art_data[n])
            print(f"backup {n} -> {bak}")
        open(os.path.join(ROOT, n), "wb").write(new_art.encode("latin-1"))

    # loose uimd.ini + both mixes get the identical merged content
    if os.path.exists(LOOSE_UIMD):
        bak = os.path.join(BACKUP, "uimd.ini.before-loose")
        if not os.path.exists(bak):
            open(bak, "wb").write(open(LOOSE_UIMD, "rb").read())
            print(f"backup loose uimd.ini -> {bak}")
    open(LOOSE_UIMD, "wb").write(merged)
    print(f"loose uimd.ini written ({len(merged)} bytes)")

    patch_mix_uimd(CNC, merged, "cncnet.mix.before-swfix2")
    if os.path.exists(EXP09):
        patch_mix_uimd(EXP09, merged, "expandmd09.mix.before-swfix2")

    # verify
    assert open(LOOSE_UIMD, "rb").read() == merged
    for p in (CNC, EXP09):
        assert ra2mix.read(p)["uimd.ini"] == merged, p
    a1 = open(os.path.join(ROOT, "artmd.ini"), "rb").read()
    a2 = open(os.path.join(ROOT, "ART_CNCNET.INI"), "rb").read()
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert a1 == a2 and r1 == r2
    al = a1.decode("latin-1").splitlines(True)
    rl = r1.decode("latin-1").splitlines(True)
    for sec in ("GAPOWRB", "GAPOWRB_D"):
        s, e = find_section(al, sec)
        body = "".join(al[s:e])
        assert "Image=GGAPOWR_B" in body and "NewTheater=no" in body, sec
        assert "Foundation=" not in body, sec
    s, e = find_section(rl, "General")
    assert "SuperWeaponSidebarKeysEnabled=true" in "".join(rl[s:e])
    s, e = find_section(rl, "AudioVisual")
    assert "SuperWeaponSidebar.AllowByDefault=true" in "".join(rl[s:e])
    for side in ("GDI", "Nod", "ThirdSide"):
        s, e = find_section(rl, side)
        assert "SuperWeaponSidebar.OnPCX=swside" in "".join(rl[s:e]), side
    assert sha256(open(os.path.join(ROOT, "expandmd07.mix"), "rb").read()) == mix07_sha
    print("verify: OK (merged uimd in loose+cncnet+expandmd09, rules keys, GAPOWRB art exact-file)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
