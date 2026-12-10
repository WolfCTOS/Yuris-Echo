# SW sidebar, standalone Power Turbine, AMX50B and country renames

Date: 2026-12-10.
Goal: do not repeat the investigation. Below are only facts verified in game.
All steps were performed by scripts in `scripts/` against a local game
install (`D:\Games\Red Alert 2 LuaAPI`); SHP/PCX models are taken read-only
from the local `expandmd07.mix` (XCC Mixer may hold it open — do not write
to it while it is open). This document continues
`AIRFIELDS-AND-GUN-TURRET.md` (pause menu: `PAUSE-MENU-REPLACEMENT.md`).

## 1. Result (verified in game by the owner)

| Feature | Final state |
|---|---|
| SW sidebar (Phobos) | Works: left-edge column, swside03 frames for Allied side, swside04 for Soviet+Yuri, toggle tab visible and clickable |
| Power Turbine | Works as a standalone 1x1 building next to GAPOWR: $400, own +100 power, spinning turbine sprite. The stacked-overlay variant does not draw in this Phobos build (see §3) |
| AMX50B | French main battle tank (new tag, Grizzly replacement for France), custom voxel model |
| Country names | France/Germany/Great Britain display as EU * Command; Libya/Cuba as HP Libya/HP Cuba; dropdown order HP Libya → HP Cuba → Iraq |

Full script order for a from-scratch rebuild (each script is idempotent
and supports `--dry-run`; batches before this one are in the earlier docs):

```
# credits for the airfield batch (INI comments only)
python scripts\fix_airfield_credits.py
python scripts\fix_credits2.py
python scripts\add_amx50b_french_tank.py
python scripts\fix_credits3.py
# SW sidebar track
python scripts\add_swside_sidebar.py
python scripts\fix_swside_cncnet_uimd.py
python scripts\fix_sw_and_gapowrb2.py
python scripts\fix_sw_pcx_and_gapowrb3.py
python scripts\revert_gapowrb_upgrades.py
python scripts\fix_sw_toggle_interval.py
# GAPOWRB track
python scripts\add_gapowrb_upgrade.py
python scripts\fix_gapowrb_anim.py
python scripts\fix_gapowrb_ysort.py
python scripts\fix_gapowrb_fallback.py
python scripts\fix_gapowrb_fallback2.py
python scripts\fix_gapowrb_explicit.py
python scripts\transform_gapowrb_standalone.py
# country display renames (add_eu_header.py is a REVERTED experiment, do not run)
python scripts\rename_eu_countries.py
python scripts\rename_hp_countries.py
python scripts\swap_iraq_cuba.py
```

Per-step backups live in `_backup_gairc_20261209\*.before-*` and
`_backup_swside_20261210\` / `_backup_eu_header_20261210\` in the game folder.

## 2. SW sidebar (`add_swside_sidebar.py` + fixes)

Mechanism (Phobos SuperWeapon Sidebar): sprite PCXs `swsideXX{on,off,top,
center,bottom}.pcx` in a mix, selection per side in `uimd.ini`
(`[GDI]`/`[Nod]`/`[ThirdSide]`), master switch `[Sidebar]
SuperWeaponSidebar=true` (off by default), `[AudioVisual]
SuperWeaponSidebar.AllowByDefault=true` (rules), hotkey toggles in
`[General]`. User mapping: swside03 → GDI (Allied side incl. European
houses), swside04 → Nod (Soviets) and ThirdSide (Yuri).

Four stacked failures, found in order — each alone blocks the feature:

1. **No master switch anywhere.** Without `[Sidebar]
   SuperWeaponSidebar=true` in uimd.ini the feature stays off silently.
2. **cncnet.mix shadows expandmd uimd.ini.** In the Yuri's Echo/CnCNet
   spawner launch Phobos reads CnCNet's own `uimd.ini` from `cncnet.mix`
   (517 bytes, no SW keys) — same priority trap as pause-menu sidec mixes.
   Fix patches that entry (append, preserving CnCNet `[Sidebar]` keys)
   and syncs the identical merged content to loose `uimd.ini` in the game
   root and to `expandmd09.mix`, so whichever source a reader picks wins.
3. **PCX loader does not find files that exist only in expandmd07.mix**
   (`PCX file not found` in debug.log for every swside file, although the
   files sit at that mix's top level). Everything else custom in this
   install already worked via loose copies in the root. Fix: convert the
   ten author PCXs (24-bit RGB) to indexed 256-color PCX and place them
   loose in the root (dimensions unchanged 72x10 / 72x50 / 10x50).
4. **Toggle tab invisible without Interval.** Phobos draws the on/off tab
   immediately right of the last column; column width = 60 + Interval.
   With Interval unset (0) the 72px center sprite was cropped to 60px and
   the 10px tab sat flush against the frame edge. `Interval=12` (in
   `[Sidebar]`) makes the column exactly sprite width and the tab visible
   and clickable (verified in game).

Also verified: a superweapon button appears only when the player actually
owns that superweapon (granting building built, Superweapons option on) —
an empty column with no owned SW is correct behavior, not a bug.
Grant sources in this ruleset include `NARADR → SpyPlaneSpecial`,
`GACSPH → ChronoSphereSpecial`, `AMRADR → AmericanParaDropSpecial`.

## 3. Power Turbine: overlay exhausted, standalone final

GAPOWR already declares `Upgrades=2`. The turbine upgrade applies its
+100 power correctly in every configuration below; the visual overlay
never drew in Phobos v0.5.0-alpha3, with no errors in debug.log:

| # | Configuration | Sprite |
|---|---|---|
| 1 | Explicit `PowerUp1Anim`, level=1, no Animations registration | invisible |
| 2 | + Animations 1084/1085, YSort=362 | invisible |
| 3 | + exact-file `Image=GGAPOWR_B`, `NewTheater=no`, Foundation removed | invisible |
| 4 | Parent `Upgrades=GAPOWRB` (list form) | **crash** on placement: AV in `BuildingClass_Unlimbo_UpgradeAnims` (snapshot `debug/snapshot-20261210-153946`) — reverted to `Upgrades=2` |
| 5 | Fallback (no PowerUp keys), level=1 then level=-1, Foundation restored | invisible |
| 6 | Explicit anims restored, level=-1, DetailLevel aligned to GAPOWR_A | invisible |

Current Phobos changelogs describe repeated fixes in exactly this area
("PowerUpNAnim is now used instead of the upgrade building's image…",
"Fixed PowersUpToLevel=-1 upgrades potentially displaying wrong
animations"), i.e. this build predates the fixes. Do not re-try overlay
key variants on alpha3.

Final design (`transform_gapowrb_standalone.py`): `[GAPOWRB]` is a normal
standalone 1x1 building next to the plant — `Prerequisite=GAPOWR`,
Cost=400, own `Power=100`, sprite `GGAPOWR_B` as building image with
itself as looping ActiveAnim (32-frame turbine spin draws via the proven
building-anim path), `Buildup=GGAPOWR_B` (no separate buildup file in the
pack). It occupies its own cell and is sellable/capturable independently;
$400 per +100 power matches the base plant's ratio. Soviet variants
`napowr_b/ngpowr_b` from the same pack are not wired (separate future task).

## 4. AMX50B French tank (`add_amx50b_french_tank.py`)

There is no `[GTNK]` rules section in this install at all; Allied MBT
roles are per-country tags (CLG1/CLG2 British, AM1/AM2 American).
AMX50B voxel files and art sections existed unreferenced. Added tag
`92=AMX50B` cloned from `[AM1]` with `Owner=French`,
`RequiredHouses=French`, `Image=AMX50B`, voxel/turret files from
`expandmd07.mix` extracted loose, CSF `Name:AMX50B="AMX 50B"` appended.
Art veteran/elite variants `[AMX50B_2]/[_3]` remain unwired (no INI
mechanism references them; promotion-model swapping is not configured).

## 5. Country renames and the EU header experiment

Display names are translation keys `INI:Sides:<Country>` in
`Resources\Translations\<lang>\Translation.ini`; the dropdown item's Tag
stays the country name, so flags/selection/spawn are unaffected by renames.

- EU header experiment (`add_eu_header.py`, **reverted, do not run**):
  inserting `European Union` into `GameOptions.ini` Sides list makes it a
  normal selectable fake faction — verified in game and in upstream
  client code (`GameLobbyBase.AddSideToDropDown` creates a plain item per
  Sides entry; no separator/header support exists in the dropdown).
  Final state instead renames the three European displays:
  France → "EU Armoured Command", Germany → "EU Artillery Command",
  Great Britain → "EU Defence Command" (RU: «Евросоюз: …» equivalents).
- HP renames: Libya → "HP Libya" / «ХП Либия», Cuba → "HP Cuba" / «ХП Куба».
- Order: Iraq and Cuba swapped in `Sides=` so the HP countries are
  adjacent (Libya, Cuba, Iraq, Russia). `[RandomSelectors]` indices were
  remapped: Allied unchanged `0,1,2,3,4`, Soviet unchanged as a set
  `5,6,7,8`, Ladder Iraq weights `6,6,6,6 → 7,7,7,7`. Any future Sides
  reorder must remap these indices the same way.
- Other languages (de/tr/zh-Hans) still show the plain country names.

## 6. Credits (Mod Haven, Discord — as installed in INI comments/docs)

- Allied Airfield (GAAIRC): DD_DiamondDog and 断罪之翼 (original model),
  QuantumGhost (remake)
- Soviet Airfield (NAAIRC): @Catlovers (xuetianyi) (original model),
  QuantumGhost (remake)
- Yuri Airfield (YAAIRF): 4SG (some materials); Made By Quantum Ghost
- Allied Anti-tank Turret (GAAGUN): QuantumGhost (Mod Haven, Discord)
- Animations over MCV: ppap11404 (Mod Haven, Discord)
- Repair animation (Wrench): QuantumGhost (Mod Haven, Discord)
- Pause menu backgrounds: Fryone (Mod Haven, Discord)
- Challenger 1 & Challenger 2 MBT: mingyue (Mod Haven, Discord)
- AMX 50B: Voxel=yes (Mod Haven, Discord)
- Yuri's Apocalypse: Elevated One (Mod Haven, Discord)
- Humvee: WarPhan (Mod Haven, Discord)
- Allied Armaments (M1/M2/MHN/MPTS): lmss22 (Mod Haven, Discord)

## Don't:

1. **Don't put Phobos PCX assets only in expandmd07.mix.** The Phobos PCX
   loader does not find them there in spawner launches (debug.log:
   "PCX file not found" for every swside file). Loose indexed copies in
   the game root are the proven path — same reason every custom SHP/voxel
   in this install also exists loose.
2. **Don't expect expandmdXX to shadow cncnet.mix files in spawner
   launches.** CnCNet's uimd.ini and sidec mixes win over expandmdXX.
   Patch the cncnet.mix entry itself (temp→verify→replace, pause-patch
   spot-check) and keep loose/expandmd copies byte-identical to it.
3. **Don't enable features by uimd sections alone.** The SW sidebar needs
   the `[Sidebar]` master switch in uimd *and* AllowByDefault/side keys
   in rules — defaults are off in both places; a missing key fails silently
   (no buttons, no warnings).
4. **Don't scan all processes' open_files() for holder checks.** On Windows
   that stalls for minutes (observed: killed after 4+ minutes with the game
   running). Filter by process name first (game/XCC/launcher only).
5. **Don't retry PowerUp overlay variants on Phobos v0.5.0-alpha3.**
   Six documented configurations were tested (§3); the draw path simply
   never renders. Parent `Upgrades=<tag>` list form crashes placement in
   `BuildingClass_Unlimbo_UpgradeAnims` — keep the numeric count form.
   If the overlay is ever revisited, start from a newer Phobos build.
6. **Don't trust `Upgrades=` semantics across engine versions.** Vanilla
   count, Phobos list — the same key means different things; changing it
   is a behavior change, not a cosmetic one. Test power *and* crash.
7. **Don't insert fake entries into `GameOptions.ini` Sides= expecting a
   header.** Every entry becomes a selectable side (upstream
   `GameLobbyBase.AddSideToDropDown`); there is no separator syntax.
   Grouping must be done with display-name renames via translation keys.
8. **Don't reorder Sides= without remapping `[RandomSelectors]` indices.**
   They are positional indexes into the Sides list; Ladder weights are
   per-position, so a swap changes which country gets which weight.
9. **Don't rename countries by editing Tags.** Display text lives in
   `INI:Sides:<Tag>` translation keys; Tags drive flags (`<Tag>icon.png`),
   spawn.ini Side values and selection logic. Rename values, never keys.
10. **Don't push game INI/CSF/binary snapshots into this repository.**
    Repo INI copies lag the game install by unrelated mod work; the
    scripts (run in the order in §1 against a local install with
    `expandmd07.mix` present) are the reproducible source of truth.
11. **Don't run the reverted experiment scripts on a current install**
    (`add_eu_header.py`): they assert older states and their effects were
    superseded. The chain in §1 is the tested order.

## 7. Files and rollback

- Scripts added by this batch are listed in §1; earlier batches are in
  `PAUSE-MENU-REPLACEMENT.md` and `AIRFIELDS-AND-GUN-TURRET.md`.
- Loose additions in the game root: `uimd.ini`, `swside03*.pcx`,
  `swside04*.pcx`, `amx50b.vxl`, `amx50btur.vxl`, `amx50btur.hva`
  (`amx50b.hva` pre-existed loose and is identical), plus earlier batches'.
- Rollback per step: restore `*.before-<step>` backups (INI/CSF/smart_ai
  in `_backup_gairc_20261209\`, `_backup_swside_20261210\`,
  `_backup_eu_header_20261210\`) and delete that step's loose files /
  `expandmd09.mix`. Full rollback of the SW sidebar: delete loose
  `uimd.ini` and `expandmd09.mix`, restore `cncnet.mix.before-swside`.
- This commit pushes only documents and scripts; `expandmd07.mix` with
  the models stays a local install file (see Don't #10).
