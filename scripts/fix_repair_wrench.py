"""Replace the in-world repair animation (WRENCH.SHP, hardcoded in gamemd) with wrench.shp.

Run from the game folder after placing wrench.shp into expandmd07.mix
(done by hand via XCC Mixer; its entry hash equals WRENCH.SHP because
the MIX hash uppercases the filename).

gamemd loads WRENCH.SHP by filename for the repair indicator drawn
over units/buildings under repair. Verified in-game: the indicator is
drawn with the sidebar palette family, under which the raw wrench
artwork renders as clean silver/white tools. Requantizing to ANIM.PAL,
to the unit palette, or to mousepal all rendered rainbow/cyan garble
in-world - do not requantize, copy the bytes as-is. The sidebar Repair
button uses the separate REPAIR.SHP file - do not touch it here.

This script:
  * reads wrench.shp entry bytes from expandmd07.mix,
  * shifts every frame down by FRAME_Y_DELTA px (the repair icon sits
    lower over the building being repaired, per user request),
  * writes the shifted bytes back into the mix wrench entry and as
    loose WRENCH.SHP in the game folder (this install loads these
    SHPs loose - see fix_mcvf_logos.py),
  * backs up the pre-change mix to _backup_mcvf_logos_20261209/.

    python scripts/fix_repair_wrench.py [--dry-run]

Source of truth for the raw wrench bytes is the mix backup
_backup_mcvf_logos_20261209/expandmd07.mix.pre-wrench (the mix as the
user left it, with wrench.shp added and no REPAIR.SHP entry).
"""
import hashlib
import importlib.util
import os
import shutil
import sys

GAME_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MIX_NAME = "expandmd07.mix"
BACKUP_DIR = "_backup_mcvf_logos_20261209"
SRC_NAME = "wrench.shp"
DST_NAME = "WRENCH.SHP"
FRAME_Y_DELTA = 12


def load_fix():
    path = os.path.join(GAME_DIR, "scripts", "fix_mcvf_logos.py")
    spec = importlib.util.spec_from_file_location("fix_mcvf_logos", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main(argv):
    dry = "--dry-run" in argv
    fix = load_fix()
    mix_path = os.path.join(GAME_DIR, MIX_NAME)
    data = open(mix_path, "rb").read()
    entries, body = fix.parse_mix(data)

    backup_mix = os.path.join(GAME_DIR, BACKUP_DIR, MIX_NAME + ".pre-wrench")
    if not os.path.exists(backup_mix):
        print(f"ERROR: {backup_mix} missing - it is the source of the raw wrench bytes",
              file=sys.stderr)
        return 2
    raw_data = open(backup_mix, "rb").read()
    raw_entries, raw_body = fix.parse_mix(raw_data)
    wrench_raw, _, _ = fix.entry_bytes(raw_data, raw_body, raw_entries, SRC_NAME)
    # Shift every frame down by FRAME_Y_DELTA px (frame_y in each header).
    import struct as _struct
    shifted = bytearray(wrench_raw)
    frame_count = _struct.unpack_from("<H", wrench_raw, 6)[0]
    for i in range(frame_count):
        y_off = 8 + i * 24 + 2
        old_y = _struct.unpack_from("<h", wrench_raw, y_off)[0]
        _struct.pack_into("<h", shifted, y_off, old_y + FRAME_Y_DELTA)
    out = bytes(shifted)
    print(f"{SRC_NAME} -> {DST_NAME}: {len(out)} bytes, identity pixels, "
          f"frame_y +{FRAME_Y_DELTA}px")

    current, off, size = fix.entry_bytes(data, body, entries, SRC_NAME)
    loose_path = os.path.join(GAME_DIR, DST_NAME)
    loose_now = open(loose_path, "rb").read() if os.path.exists(loose_path) else None
    if current == out and loose_now == out:
        print("already applied (mix entry and loose WRENCH.SHP match the shifted bytes)")
        stale = os.path.join(GAME_DIR, "REPAIR.SHP")
        if os.path.exists(stale):
            print("note: stale loose REPAIR.SHP present - remove it to restore the stock sidebar button")
        return 0
    if current != wrench_raw:
        print("ERROR: mix wrench entry differs from the .pre-wrench backup and is "
              "not the shifted result - unexpected state, restore the backup mix first",
              file=sys.stderr)
        return 2

    patched = bytearray(data)
    patched[body + off : body + off + size] = out
    check_entries, check_body = fix.parse_mix(bytes(patched))
    got, _, _ = fix.entry_bytes(bytes(patched), check_body, check_entries, SRC_NAME)
    assert got == out, "wrench entry mismatch after patch"

    if dry:
        print("dry-run: mix and loose WRENCH.SHP not written")
        return 0

    backup_dir = os.path.join(GAME_DIR, BACKUP_DIR)
    os.makedirs(backup_dir, exist_ok=True)
    backup2 = os.path.join(backup_dir, MIX_NAME + ".pre-wrench2")
    if not os.path.exists(backup2):
        shutil.copy2(mix_path, backup2)
        print(f"backup: {backup2}")

    tmp_path = mix_path + ".patched-tmp"
    with open(tmp_path, "wb") as f:
        f.write(patched)
    try:
        os.replace(tmp_path, mix_path)
    except PermissionError:
        os.remove(tmp_path)
        print(f"ERROR: {mix_path} is locked (XCC Mixer holding it?). "
              "Close XCC Mixer and re-run.", file=sys.stderr)
        return 2
    with open(loose_path, "wb") as f:
        f.write(out)
    print(f"patched: {mix_path} ({len(patched)} bytes, {len(entries)} entries)")
    print(f"loose patched: {loose_path} ({len(out)} bytes)")
    stale = os.path.join(GAME_DIR, "REPAIR.SHP")
    if os.path.exists(stale):
        os.remove(stale)
        print("removed stale loose REPAIR.SHP (sidebar button back to stock)")
    print("test in skirmish: damage a unit/building and repair it - the icon "
          "above it should now be the new wrench artwork, shifted down.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
