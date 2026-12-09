#!/usr/bin/env python3
"""Add BMIG: producible Soviet airfield fighter cloned from BPLN.

BPLN (Soviet MiG called in by Boris: [BORIS] AirstrikeTeamType=BPLN) is a
spawned-only flyby unit (Spawned=yes, Landable=no, TechLevel=-1). This
script clones its rules section to a new AircraftType [BMIG] fitted as a
normal airfield-produced fighter (ORCA pattern: Prerequisite=RADAR,
TechLevel=3, Landable=yes, Dock=GAAIRC,AMRADR, AirportBound=yes,
Cost=1200), registers it in [AircraftTypes] as 13=BMIG and appends it to
[General] PadAircraft (required for AirportBound production). Model is
reused via Image=BPLN (bpln.vxl/hva); sidebar icon comes from a loose
bmigicon.shp copied from cameomd.mix bplnicon.shp.
Applied to both rules twins (must start identical). expandmd07 untouched.
Usage: python scripts\\add_bmig_fighter.py [--dry-run]
"""
import hashlib
import os
import sys

sys.path.insert(0, r"C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix")
import ra2mix  # noqa: E402

ROOT = r"D:\Games\Red Alert 2 LuaAPI"
BACKUP = os.path.join(ROOT, "_backup_gairc_20261209")
FILES = ["rulesmd.ini", "RULES_CNCNET.INI"]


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


def clone_bpln(lines):
    s, e = section_range(lines, "BPLN")
    body = [ln.rstrip("\r\n") for ln in lines[s:e]]
    # drop trailing blank/comment lines belonging to next section
    while body and (not body[-1].strip() or body[-1].strip().startswith(";")):
        body.pop()
    out = []
    replaced = set()
    for ln in body:
        st = ln.strip()
        if st.startswith(";Image="):
            out.append("Image=BPLN")
            out.append("Prerequisite=RADAR")
            replaced.add("image")
        elif st == "Category=AirLift":
            out.append("Category=AirPower")
            replaced.add("category")
        elif st == "TechLevel=-1":
            out.append("TechLevel=3")
            replaced.add("techlevel")
        elif st.startswith("Spawned=yes"):
            replaced.add("spawned")  # drop: producible, not spawned-only
        elif st == "Selectable=no":
            replaced.add("selectable")  # drop: default selectable
        elif st == "Sight=0":
            out.append("Sight=8")
            replaced.add("sight")
        elif st == "Landable=no":
            out.append("Landable=yes")
            out.append("Dock=GAAIRC,AMRADR")
            out.append("AirportBound=yes")
            out.append("PipScale=Ammo")
            replaced.add("landable")
        elif st.startswith("Owner="):
            out.append("Owner=Russians,Confederation,Africans,Arabs")
            out.append("Cost=1200")
            replaced.add("owner")
        elif st == "Trainable=no":
            replaced.add("trainable")  # drop: producible units train normally
        elif st == "Fighter=yes":
            out.append(ln)
            out.append("AllowedToStartInMultiplayer=no")
            replaced.add("fighter")
        else:
            out.append(ln)
    assert replaced == {"image", "category", "techlevel", "spawned", "selectable",
                        "sight", "landable", "owner", "trainable", "fighter"}, replaced
    return ["[BMIG]"] + out


def add_bmig(text: str) -> str:
    lines = text.splitlines(True)
    if section_exists(lines, "BMIG"):
        print("[BMIG] already exists, rules sections left as-is")
        return text
    block = clone_bpln(lines)
    s, e = section_range(lines, "BPLN")
    insert_at = e
    while insert_at > s and (not lines[insert_at - 1].strip()
                             or lines[insert_at - 1].strip().startswith(";")):
        insert_at -= 1
    new_lines = ["\r\n"] + [ln + "\r\n" for ln in block] + ["\r\n"]
    lines[insert_at:insert_at] = new_lines

    gs, ge = section_range(lines, "AircraftTypes")
    assert not any(ln.strip() == "13=BMIG" for ln in lines[gs:ge])
    idx = next(i for i in range(gs, ge) if lines[i].strip() == "12=CMISL")
    lines[idx + 1:idx + 1] = ["13=BMIG\r\n"]

    gs, ge = section_range(lines, "General")
    hits = [i for i in range(gs, ge) if lines[i].strip().startswith("PadAircraft=")]
    assert len(hits) == 1, hits
    ln = lines[hits[0]]
    assert "BMIG" not in ln
    assert "PadAircraft=ORCA,BEAG" in ln, ln
    lines[hits[0]] = ln.replace("PadAircraft=ORCA,BEAG", "PadAircraft=ORCA,BEAG,BMIG")
    return "".join(lines)


def main() -> int:
    dry = "--dry-run" in sys.argv
    data = {n: open(os.path.join(ROOT, n), "rb").read() for n in FILES}
    assert data["rulesmd.ini"] == data["RULES_CNCNET.INI"], "rules twins differ before edit"
    text = data["rulesmd.ini"].decode("latin-1")
    new_text = add_bmig(text)

    lines = new_text.splitlines(True)
    if section_exists(lines, "BMIG"):
        s, e = section_range(lines, "BMIG")
        print("--- [BMIG] section ---")
        for ln in lines[s - 1:e]:
            print(" ", ln.rstrip())
    gs, ge = section_range(lines, "AircraftTypes")
    print("--- [AircraftTypes] tail ---")
    for ln in lines[gs:ge][-4:]:
        print(" ", ln.rstrip())
    gs, ge = section_range(lines, "General")
    for ln in lines[gs:ge]:
        if ln.strip().startswith("PadAircraft="):
            print("--- PadAircraft ---")
            print(" ", ln.rstrip())

    fm = ra2mix.read(os.path.join(ROOT, "cameomd.mix"))
    icon = fm["bplnicon.shp"]
    print(f"--- icon: bplnicon.shp {len(icon)} bytes -> loose bmigicon.shp ---")

    if dry:
        print("\n[dry-run] nothing written")
        return 0

    os.makedirs(BACKUP, exist_ok=True)
    if new_text != text:
        for n in FILES:
            bak = os.path.join(BACKUP, n + ".before-bmig")
            if not os.path.exists(bak):
                open(bak, "wb").write(data[n])
                print(f"backup {n} -> {bak}")
            open(os.path.join(ROOT, n), "wb").write(new_text.encode("latin-1"))
        print("rules twins written (identical)")

    dst = os.path.join(ROOT, "bmigicon.shp")
    if os.path.exists(dst) and sha256(open(dst, "rb").read()) == sha256(icon):
        print("loose bmigicon.shp: already identical, skip")
    else:
        if os.path.exists(dst):
            open(os.path.join(BACKUP, "bmigicon.shp.before"), "wb").write(open(dst, "rb").read())
        open(dst, "wb").write(icon)
        print("loose bmigicon.shp: written")

    # verify
    r1 = open(os.path.join(ROOT, "rulesmd.ini"), "rb").read()
    r2 = open(os.path.join(ROOT, "RULES_CNCNET.INI"), "rb").read()
    assert r1 == r2
    lines = r1.decode("latin-1").splitlines(True)
    s, e = section_range(lines, "BMIG")
    body = "".join(lines[s:e])
    for need in ["Image=BPLN", "Prerequisite=RADAR", "TechLevel=3", "Landable=yes",
                 "Dock=GAAIRC,AMRADR", "AirportBound=yes",
                 "Owner=Russians,Confederation,Africans,Arabs", "Cost=1200"]:
        assert need in body, need
    assert "Spawned=yes" not in body
    gs, ge = section_range(lines, "AircraftTypes")
    assert any(ln.strip() == "13=BMIG" for ln in lines[gs:ge])
    gs, ge = section_range(lines, "General")
    assert any("PadAircraft=ORCA,BEAG,BMIG" in ln for ln in lines[gs:ge])
    s, e = section_range(lines, "BPLN")
    assert "Spawned=yes" in "".join(lines[s:e]), "BPLN section changed!"
    assert sha256(open(dst, "rb").read()) == sha256(icon)
    print("verify: OK ([BMIG] clone, AircraftTypes 13, PadAircraft, icon, BPLN untouched)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
