# Per-faction airfields and GAAGUN gun turret

Date: 2026-12-09.
Goal: do not repeat the investigation. Below are only facts verified in game.
All steps were performed by scripts in `scripts/` against a local game
install (`D:\Games\Red Alert 2 LuaAPI`); SHP models are taken read-only from
the local `expandmd07.mix` (XCC Mixer holds it open — do not write to it
while it is open).

Model author credits are mandatory (final per-building lines as installed
in INI comments; see SWSIDEBAR-GAPOWRB-AND-RENAMES.md for the full list):
- GAAIRC (Allied Airfield) — original model: DD_DiamondDog and 断罪之翼;
  remake: QuantumGhost;
- NAAIRC (Soviet Airfield) — original model: @Catlovers (xuetianyi in the
  source pack header); remake: QuantumGhost. The source pack also states
  "no commercial use and no battle platforms";
- YAAIRF (Yuri Airfield) — materials: 4SG; Made By Quantum Ghost;
- GAAGUN — QuantumGhost (Mod Haven, Discord).

---

## 1. Result (verified in game by the owner for every side)

| Side | Building | Model | Fighter |
|---|---|---|---|
| Allied | `[GAAIRC]` | QuantumGhost 5x3 (`GGAIRC*`) | ORCA/BEAG as before |
| Americans | `[AMRADR]` | same GGAIRC art | as before |
| Soviets | `[NAAIRC]` | xuetianyi/QG 3x3 (`NGAIRC*`) | new `[BMIG]` (BPLN clone) |
| Yuri | `[YAAIRF]` | QuantumGhost 3x4 (`YGAIRF*`) | — (unchanged) |
| Europeans | `[GAAGUN]` | QuantumGhost 1x1 turret (`GGAGUN*`) | 120mm cannon (see §5) |

Before this work all three sides built the shared `[GAAIRC]` with the Allied
name and model, and Soviets could not see an airfield in the sidebar at all
(see §3).

Script order (each is idempotent and supports `--dry-run`):

```
python -m pip install --target C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix ra2mix
$env:PYTHONPATH="C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix"
python scripts\replace_gairc_art.py          # GGAIRC 5x3: art + loose + AircraftDockingDir
python scripts\fix_gairc_prerequisite.py     # GAAIRC: GAREFN,GACNST -> PROC
python scripts\add_bmig_fighter.py           # BMIG: BPLN clone, producible Soviet MiG
python scripts\add_naairc_building.py        # NAAIRC: Soviet building + CSF + cameo
python scripts\fix_naairc_docks_icon.py      # NAAIRC: 4 docks + icon without white bg
python scripts\add_gaagun_building.py        # GAAGUN: European turret (GAPILL clone)
python scripts\fix_gaagun_turret_weapon.py   # GAAGUN: Turret=yes + 120mm instead of Vulcan2
python scripts\add_yaairf_building.py        # YAAIRF: Yuri building + cameo rendered from SHP
python scripts\raise_mcvfb_icon.py           # MCVFB icons over CY: -180 -> -200
```

Per-step backups live in `_backup_gairc_20261209\*.before-*` in the game folder.
The scripts keep the INI twins (`artmd.ini`/`ART_CNCNET.INI`,
`rulesmd.ini`/`RULES_CNCNET.INI`) byte-identical: the spawner overwrites one
with the other on CnCNet launch, so editing only one file in game does nothing.

---

## 2. GAAIRC 5x3 (`replace_gairc_art.py`)

The `[GAAIRC]` art was replaced with the QuantumGhost set from the author's
note (`Image=GGAIRC`, `Foundation=5x3`, DockingOffset ±400, `Buildup=GGAIRCMK`,
ActiveAnim A/B without Damaged variants, `ActiveAnimThree` removed — the model
has no `_C` file) plus `AircraftDockingDir0..3=224,160,32,96` in rules from the
pack chat. Loose `ggairc*.shp` files in the game root are byte-identical to the
mix entries (in this install the engine takes some SHP paths from loose files —
see the MCVF fix). `[AMRADR]` uses the same art via `Image=GAAIRC` in rules —
Americans received the same 5x3 model as a consequence of the replacement,
not as a separate edit.

## 3. Airfield prerequisite (`fix_gairc_prerequisite.py`) — root cause of "Soviets have no airfield"

`[GAAIRC] Prerequisite=GAREFN,GACNST` uses literal Allied tags (the same line
exists in stock Westwood rules). Prerequisite categories are defined in
`[General]` (`PrerequisiteProc=GAREFN,NAREFN,YAREFN`, etc.); there is no CC
category there. In this build (CnCNet rules + Phobos/Yuri's Echo) CC
equivalence does not fire: Soviets (`NAREFN/NACNST`) and Yuri
(`YAREFN/YACNST`) never satisfied the check and never saw the airfield,
although `Owner=` included them. Fix: `Prerequisite=PROC` in `[GAAIRC]` and
`[AMRADR]` — any side's refinery satisfies PROC, and the CC prerequisite is
redundant (every refinery already requires its house CC).

## 4. BMIG and the Soviet/Yuri airfields (`add_bmig_fighter.py`, `add_naairc_building.py`, `add_yaairf_building.py`)

- "Boris's fighters" are `[BPLN]` Soviet MiGs (`[BORIS] AirstrikeTeamType=BPLN`,
  "MIGs called in by Boris"). BPLN is a spawned-only flyby unit
  (`Spawned=yes, Landable=no, TechLevel=-1`) and cannot become a producible
  fighter without a new type. `[BMIG]` is a BPLN clone adjusted following the
  producible ORCA pattern: `Prerequisite=RADAR`, `TechLevel=3`, `Cost=1200`,
  `Landable=yes`, `Dock=GAAIRC,AMRADR` (+NAAIRC later), `AirportBound=yes`,
  `Owner=Russians,Confederation,Africans,Arabs` (Soviet houses), registered as
  `13=BMIG` at the end of `[AircraftTypes]` and appended to `[General]
  PadAircraft` (without it AirportBound production stalls at 40% — ModEnc).
  Icon: loose `bmigicon.shp` (copy of `bplnicon.shp` from `cameomd.mix`).
  The original BPLN is untouched: Boris still calls his MiGs as before.
- `[NAAIRC]` (Soviets): GAAIRC clone with `Prerequisite=NAREFN,NACNST`,
  `Owner=Russians,Confederation,Africans,Arabs`, author art verbatim
  (3x3, 2 docks), registered `407=NAAIRC`, animations `1078-1081`, added to
  `PrerequisiteRadar`. Soviet houses were removed from `[GAAIRC] Owner=`,
  and NAAIRC was added to `[BMIG] Dock=`. Later (`fix_naairc_docks_icon.py`):
  docks became 4 (`DockingOffset2/3` at the slab corners, `NumberOfDocks=4`,
  Dir2/3=32/96) — the author supplied only 2 offsets.
- `[YAAIRF]` (Yuri): likewise a clone with `Owner=YuriCountry`,
  `Prerequisite=YACNST,PROC` (the `[NAPSIS]` Yuri pattern; YAREFN as a literal
  prerequisite is not used for Yuri — see the stock comment),
  `AIBasePlanningSide=2`, registered `409=YAAIRF`, `1083=YAAIRF_A`.
  YuriCountry was removed from GAAIRC. The author's icon (0065.png) was not
  found on disk and `cameo.png` in the mix at the time belonged to GAAGUN —
  so the YAAIRF cameo was rendered from the SHPs themselves (main frame +
  slab composited in canvas coordinates, `uniturb.pal` palette).
- Building names in CSF: `Name:NAAIRC="Soviet Airfield"` and
  `Name:YAAIRF="Yuri Airfield"` were appended to `ra2md.csf` as new LBL blocks
  with both header counters incremented (verified by parser:
  blocks==strings==header counters, last block ends exactly at EOF, before
  and after). Reusing somebody else's label would be worse: risk of renaming
  somebody else's building on maps. A CSF backup is mandatory: a corrupt CSF
  means FATAL String Manager at game start.

## 5. GAAGUN (`add_gaagun_building.py`, `fix_gaagun_turret_weapon.py`)

A new 1x1 turret building for Europeans only (`Owner=British,French,Germans`).
Stats were cloned from `[GAPILL]` (TL1, $500, Vulcan2,
`Prerequisite=BARRACKS,GACNST`); art and TurretAnim keys are verbatim from the
author's note. Registrations `408=GAAGUN`, `1082=GAAGUNTUR`. CameoPCX was added
by us (absent in the note) — without it there would be no sidebar icon;
conversion follows the NAAIRC method (alpha crop, black background, 60x48).

Two defects surfaced only in game:

1. **The turret was invisible.** The GAPILL clone kept its commented-out
   `;Turret=yes` — working turrets (`GTGCAN`, `YAGGUN`) have it active.
   Without `Turret=yes` the engine neither draws nor rotates an SHP turret.
2. **"Pif-pif" instead of a cannon.** `Vulcan2` is GAPILL's rapid minigun.
   Replaced with the existing `[120mm]` (Damage=90, ROF=65, Range=5.75,
   `Report=RhinoTankAttack`) + `ElitePrimary=120mmE`. No new weapon invented.

Open balance question: GAPILL stats ($500/TL1) with a 120mm cannon make the
turret strong for its price; cost/tech tier are one-number tweaks in `[GAAGUN]`.

## 6. Icons over deployed MCVs (`raise_mcvfb_icon.py`)

Only the floating icon over a deployed CY was raised: `[MCVF1B/2B/3B]
YDrawOffset=-180 -> -200`. Undeployed MCVs (`[MCVF*]`, -140) and the base
slot logo (`[MCVB*]`, driven only by SHP frame_y) are untouched — the same
`1-/2-/3-.shp` files serve all three roles, so raising the base logo without
compensating edits would drag the others along (details in the game folder's
`docs/MCVF-LOGO-FIX.md`, Don't #3-5). Rules for attach icons: only art
`YDrawOffset` works; rules `Animation.DrawOffset` does not affect height.

---

## Don't:

1. **Don't write to `expandmd07.mix` while XCC Mixer holds it open**
   (check with `psutil … open_files()`; XCC held the mix for whole sessions).
   All scripts read the mix read-only and put loose copies in the game root;
   loose and mix must agree on art — divergence is fixed only after XCC closes.
2. **Don't trust a filename as a faction/side indicator.**
   Plain `bkgdlg.shp` in expandmd07 turned out to be Soviet art;
   decode the SHP to PNG and look at the picture (see PAUSE-MENU-REPLACEMENT.md).
3. **Don't make a shared prerequisite out of one side's literal tags**
   (`GAREFN,GACNST` for everyone). Shared buildings take a category (`PROC`);
   there is no CC category in `[General]`. House-specific buildings conversely
   take literals (`NAREFN,NACNST`) — that is exactly the per-house sidebar
   filter (NARADR/NAPSIS pattern: Owner lists everyone, the prerequisite gates access).
4. **Don't clone a spawned unit into a producible one without the minimum set:**
   `Spawned`/`Selectable`/`Landable`/`TechLevel`/`Dock`/`AirportBound`,
   registration at the end of `[AircraftTypes]` (shifting indices breaks
   triggers — comment in rules itself), an entry in `[General] PadAircraft`,
   and a loose `*icon.shp` (otherwise an empty sidebar slot).
5. **Don't forget the twins:** `artmd.ini`/`ART_CNCNET.INI` and
   `rulesmd.ini`/`RULES_CNCNET.INI` must stay byte-identical — the spawner
   overwrites one file with the other on CnCNet launch. Scripts assert this
   before editing.
6. **Don't append to CSF by guesswork.** First verify invariants with a parser
   (header counters == block count == string count, last block ends exactly
   at EOF), back up, re-parse after appending. A corrupt CSF means
   FATAL String Manager at game start.
7. **Don't enable a turret without `Turret=yes`.** A commented-out line inherited
   from the donor clone is a silent defect: building exists, turret does not,
   no errors. Compare against working turrets (`GTGCAN`/`YAGGUN`), not the donor.
8. **Don't replace a weapon "by similar sound" through the Vulcan family.**
   For a single heavy shot take the existing `[120mm]` (+`[120mmE]` for elite) —
   a new weapon means new balance plus new sounds/projectiles.
9. **Don't convert cameo via `convert("RGB")` from a transparent PNG:**
   transparency becomes white (white-background icon in the sidebar). Correct:
   alpha crop -> composite on black -> padding -> fit 60x48 -> PCX.
   Also remember `cameo.png` in the mix at any moment belongs only to the most
   recently added model — rendering from SHP is more reliable when the author's
   icon file is not on disk.
10. **Don't push game INI/CSF snapshots into the repository.** They lag the game
    install by a mass of unrelated mod work; the scripts are the source of truth
    (they deterministically rebuild INI from the local install and
    `expandmd07.mix`), not file copies. Binary `cncnet.mix` and `expandmd07.mix`
    itself stay out of the repository for the same reason.
11. **Don't run scripts on top of someone else's uncommitted edits.**
    Every script: twin invariant before editing, backup to
    `_backup_gairc_20261209\*.before-<step>`, idempotency by content
    (not by sha: CnCNet updates legitimately change stock shas).

## 7. Files and rollback

- Scripts: `scripts/replace_gairc_art.py`, `fix_gairc_prerequisite.py`,
  `add_bmig_fighter.py`, `add_naairc_building.py`, `fix_naairc_docks_icon.py`,
  `add_gaagun_building.py`, `fix_gaagun_turret_weapon.py`,
  `add_yaairf_building.py`, `raise_mcvfb_icon.py` (all support `--dry-run`).
- Loose files in the game root after all steps: `ggairc*.shp`, `ngairc*.shp`,
  `ygairf*.shp`, `ggagun*.shp`, `naairc.pcx`, `yaairf.pcx`, `ggagun.pcx`,
  `bmigicon.shp`, plus the earlier pause-menu files (`bkgdlgy*` etc. — see
  PAUSE-MENU-REPLACEMENT.md).
- Rollback of any step: restore the matching `*.before-<step>` from
  `_backup_gairc_20261209\` (INI/CSF/smart_ai) and delete that step's loose files.
- This commit pushes only this document and the scripts into the repository
  (see Don't #10); `expandmd07.mix` with the models is a local install file —
  without it the scripts fail honestly with "missing in expandmd07.mix".
