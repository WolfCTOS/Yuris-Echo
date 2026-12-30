# Instant win / AI has no base in skirmish: country `Name=` clashes with ID in `Owner=`

- **Status:** root cause found, fix verified (2026-12-30)
- **Symptom:** the match starts and ends at once with a win; the AI has no base and no units
- **Files:** `rulesmd.ini`, `RULES_CNCNET.INI`
- **Verified on:** Ares 3.0p1, Phobos 0.4.0.2, `CnCNet-Spawner.dll` 0.0.0.17 (regular), map `[2] A Hill Between`

## Short version

In `rulesmd.ini`, country `[Americans]` had `Name=Alliance`. When the engine parses
`Owner=`, it looks up a country by its `Name=` field before its ID. So the word
`Alliance` in `Owner=...Alliance` became the country bit for `Americans`, and the
`Alliance` country got no unit types at all. Starting unit generation for house 0
(`Alliance`) returned `false`, and the loop stopped before the AI house: the AI
got no base and no units, and the engine marked it defeated on frame 1.

Fix: give `[Americans]` a `Name=` that does not clash with an ID (`Name=America`).

## Symptom in the logs

`debug/debug.log` (failure):

```text
Assigning Starting Points for house 0 (Alliance)
First cell taken: 1 (66,27)
Assigning Starting Points for house 1 (Confederation)
Starting cell taken: 0 (63,102)
...
Unit cost of 500 derived from 2 units totalling 1000 credits.
Converting 0 nodes.
...
MPlayer_Defeated: frame 1, house id 1, MapIsClear set to true
MPlayer_Defeated() - Opponent Computer has been defeated
```

In a working log (2026-12-28 20:44) the sequence was different:

```text
Unit cost of 500 derived from 2 units totalling 1000 credits.
Finished unit generation. Random number is 61443
```

Key point: after `Unit cost of ...` the line `Finished unit generation` did not
appear. So the starting unit loop exited early.

## What was checked and ruled out

- **LuaAPI mods** (`smart_ai`, `start_logger`, etc.) — turned off, the bug stayed.
- **VentureCore.dll / YurisEchoplacement** — the bug reproduces without the DLL.
- **Spawner DLL version** (regular 0.0.0.17, hardened 0.0.0.18, CnCNetYR) — not the cause.
- **Old rules from git HEAD** — the bug reproduces.
- **`spawn.ini`, `[SpawnLocations]`, map, AI country, difficulty** — the bug appears on all
  maps and all AI countries.
- **Direct launch without the client** (`Syringe.exe -SPAWN ... gamemd-spawn.exe`) —
  the bug reproduces, so the client and launcher are not the cause.

The earlier document (`TROUBLESHOOTING-INSTANT-WIN-NO-AI-BASE.md`) named the
spawner DLL build as the cause. That is wrong: swapping the DLL helped by
accident (it changed the set of countries/rules), it did not fix the cause.

## How the cause was found

1. **Log.** No `Finished unit generation` → function `0x5d6d80` in
   `gamemd-spawn.exe` returned early.
2. **Disassembly.** The house loop calls virtual methods of `MPGameModeClass`
   from its `vtable`: `+0xc8` (`SpawnBaseUnits`, `0x5d7030`) and `+0xcc`
   (`GenerateStartingUnits`, `0x5d70f0`). If either returns `false`, `je 0x5d701b`
   returns `0` before the log line.
3. **Patch test.** Temporarily (on a copy of the exe) replaced `je` with NOP:
   - skipping the `SpawnBaseUnits` check — the bug stayed;
   - skipping the `GenerateStartingUnits` check — `Finished unit generation`
     appeared, no instant defeat.
   So `GenerateStartingUnits` is the culprit.
4. **Inside `GenerateStartingUnits`** the only path to `false` is when both
   candidate lists are empty. The type filters are: `AllowedToStartInMultiplayer`,
   country bit in the `Owner=` mask, `TechLevel`, and `BaseUnit` exclusion.
5. **Runtime measurement.** A small stub in free space of `.text` logged, for
   house 0 (`Alliance`, country bit `1 << 1 = 2`): of 157 types, 19 pass
   `AllowedToStartInMultiplayer`, but **0** have the `Alliance` bit in the owner mask.
6. **`Owner=` parser.** Function `0x4750d0` splits the value by commas and calls
   `0x48deb0` → `HouseTypeClass::FindIndexOfName` (`0x5117d0`) for each token.
   It compares the token with the `Name=` field (`+0x64`) and the ID field
   (`+0x24`), **in that order**, and returns the index of the first match.
7. **Cause.** `[Americans]` had `Name=Alliance` (a lore rename). The token
   `Alliance` matched `Name=` of `[Americans]` (index 0) before the ID of
   `[Alliance]` (index 1). The `Alliance` country bit was never set.
8. **Why the whole match failed.** The house loop starts at house 0. House 0 is
   the human (`Alliance`). Its `GenerateStartingUnits` returns `false`, and the
   loop stops before house 1 (the AI). The AI has no MCV and no units →
   `MPlayer_Defeated` on frame 1.

## Fix

In `rulesmd.ini` and `RULES_CNCNET.INI`:

```ini
[Americans]
UIName=Name:Americans
Name=America
```

`Name=` is not shown in the country list (the list uses `UIName=` from CSF),
so the fix does not change the UI.

## Verification

Direct launch of `gamemd-spawn.exe` after the fix:

```text
Unit cost of 743 derived from 7 units totalling 5200 credits.
Finished unit generation. Random number is 50458
```

- `Unit cost`: was `2 units totalling 1000` (only 2 types), now `7 units totalling 5200`.
- `Finished unit generation` appears.
- `MPlayer_Defeated: frame 1` is gone.

## Do

- **Do** find the first broken line in the log and compare it with a working log
  from `debug/`.
- **Do** locate the function by its log string (`xref`) and inspect the `false`
  return paths in the disassembly.
- **Do** confirm a hypothesis with a minimal patch (NOP the branch) and a
  runtime value check.
- **Do** check country `Name=` values for clashes with country IDs and with
  tokens in `Owner=`, `RequiredHouses=`, `ForbiddenHouses=`.
- **Do** change only data (`rulesmd.ini`) if the engine behaves as documented;
  do not touch the exe.
- **Do** restore the original `gamemd-spawn.exe` and `spawn.ini` after tests and
  verify it (`cmp` with the backup).
- **Do** record in the document which hypotheses were checked and ruled out.

## Don't

- **Don't** trust the first explanation without a test (swapping the spawner
  DLL did not fix the cause).
- **Don't** rename a country `Name=` to a word that is already an ID of another
  country or appears in `Owner=`.
- **Don't** leave patches in `gamemd-spawn.exe`; temporary NOPs and logging stubs
  are for diagnosis only.
- **Don't** edit LuaAPI mods or VentureCore while the bug reproduces in a clean
  direct launch without them.
- **Don't** edit `spawn.ini` by hand as a "fix": the client overwrites it on the
  next launch.
- **Don't** treat `Finished unit generation` as a random number: it is the sign
  that the house loop reached the end.
- **Don't** judge by a single log line: `Unit cost of 500 derived from 2 units
  totalling 1000 credits` appeared in both working and failing runs — the line
  that separated them was `Finished unit generation`.
