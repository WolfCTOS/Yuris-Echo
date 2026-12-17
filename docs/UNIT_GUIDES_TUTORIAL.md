# UnitGuides — interactive unit mini-guides

A practical guide to the design, build, configuration, and troubleshooting of the `UnitGuides.dll` plugin for Yuri's Echo (Ares + Phobos + LuaAPI on `gamemd.exe` 1.001).

This document records everything we learned during development: the architecture, verified addresses and hooks, loading through Syringe, adding new guides, and the real pitfalls we hit.

---

## 1. Overview and architecture

`UnitGuides.dll` is a standalone Syringe plugin (x86, static CRT). It does not replace or patch `LuaAPI.dll`; both plugins live in the same game process independently.

### How it works

```
The player orders a unit (clicks an icon in the sidebar)
        │
        ▼
HouseClass::Begin_Production (MinHook hook)
        │  filter: PlayerPtr == this, Session.Type == GAME_NORMAL/GAME_SKIRMISH,
        │          type RTTI — infantry / unit / aircraft, resume == false
        ▼
GuideOnOrder()
        │  Fetch_Techno_Type(rtti, id) → type ID (for example, E1)
        │  find the section in UnitGuides.ini ([Guides] E1=GI → [GI])
        ▼
Hint in game chat: "You ordered GI, press Alt for the guide"
(MessageListClass / FUN_00730A90, lifetime — MessageTimeout)
        │
        ▼
The player presses Alt (VK_MENU)
        │  caught in two ways:
        │   • Keyboard_Process (engine keyboard events, 0x12/0xA4/0xA5)
        │   • GuideOnRenderTick (edge detection with GetAsyncKeyState, needed while paused
        │     and for the system Alt key, which may not reach the buffer)
        ▼
GuideOpen()
        │  Hold_Scenario(0) — freeze simulation indefinitely (HoldCount++)
        │  WIC decodes all GIF frames once into a surface-format buffer
        │  OverlaySet() — the window becomes active
        ▼
GScreenClass::Blit_Display (MinHook hook)
        │  OverlayDraw(LogicalSurface):
        │   • darken the whole screen
        │   • blit the pre-rendered GDI panel (frame + title + text + hint)
        │   • blit the current GIF frame by time (looped)
        │  then the original Blit_Display
        ▼
Alt pressed again
        │  GuideClose(): ClearKeyboard(), Release_Scenario(),
        │  OverlayClear(), free the GIF buffer,
        │  Flag_To_Redraw(GS_REDRAW_ALL) — remove the window trace
        ▼
The game continues
```

### Key decisions

- **Drawing inside the engine**, with no separate Win32 window and no DirectDraw overlay: the overlay is drawn directly into the `LogicalSurface` buffer before the engine blits the frame to the screen.
- **Text through Win32 GDI**, not the engine `BitFont`: the English RA2/YR build has no Cyrillic glyphs in `BitFont` (see section 5).
- **GIF through WIC** (`windowscodecs`): all frames are decoded once on open and immediately converted to the surface pixel format (16-bit hicolor or 32-bit BGRA). A frame only copies the ready buffer.
- **Pause through `Hold_Scenario(0)` / `Release_Scenario()`**, not `Pause_Scenario()` (that is the ESC menu pause, which stops sound).
- **Single-player modes only**: `GAME_NORMAL` (campaign) and `GAME_SKIRMISH`, local player `PlayerPtr == this`.

### Plugin files

| File | Purpose |
|---|---|
| `UnitGuides/src/dllmain.cpp` | `DllMain`, `SyringeHandshake`, `.syhks00` anchor, starts `Bootstrap` in a worker thread |
| `UnitGuides/src/hooks.cpp` | MinHook, signature checks, detours for `Begin_Production`, `Keyboard_Process`, `Render`, `Blit_Display` |
| `UnitGuides/src/game.cpp/.h` | Addresses, wrappers over `PlayerPtr`, `Session`, `GameInFocus`, `Fetch_Techno_Type`, `Hold/Release_Scenario`, `Flag_To_Redraw`, `LogicalSurface` |
| `UnitGuides/src/config.cpp/.h` | Reads `UnitGuides.ini`: `Enabled`, `GuideKey`, `MessageTimeout` |
| `UnitGuides/src/guide.cpp/.h` | Loads guides, manages hint/window state, keyboard input, pause, GIF buffer |
| `UnitGuides/src/overlay.cpp/.h` | Surface format, window layout, GDI text rendering, panel cache, panel and GIF blit |
| `UnitGuides/src/gif.cpp` | WIC GIF decoder (all frames, disposal, delays, transparency) |
| `UnitGuides/src/log.cpp/.h` | Log file `UnitGuides.log` next to the DLL |
| `UnitGuides/UnitGuides.ini` | Config template (copied next to the DLL during the build) |
| `UnitGuides/CMakeLists.txt`, `UnitGuides/build.bat` | x86 Release build, links `minhook user32 gdi32 windowscodecs ole32` |

---

## 2. Address and hook map from `ra2-decomp`

All addresses are absolute virtual addresses for `gamemd.exe` 1.001 with image base `0x00400000` (verified against `ra2-decomp`, commit `3e715a8`). The code uses `A(addr)` to rebase from the actual module base.

### MinHook hooks

| Function | Address | Calling convention | Signature (checked) | Role |
|---|---|---|---|---|
| `HouseClass::Begin_Production` | `0x004FA350` | `__thiscall` (`this` in `ECX`, stack arguments: `rttiType`, `id`, `naval`, `resume`) | 13 bytes: `83 EC 14 53 55 8B 6C 24 24 56 57 8B F9` | Unit order → `GuideOnOrder` |
| `Keyboard_Process` | `0x0055DEE0` | `__fastcall` (`input` in `ECX`) | 13 bytes: `83 EC 08 53 55 56 8B E9 E8 33 05 00 00` | Intercept the hotkey before the engine handler (Scatter and so on) |
| `GScreenClass::Render` | `0x004F4480` | `__thiscall` (`this` in `ECX`) | `83 EC 08 A1 1C 73 88 00 55 8B 2D 14 73 88 00 56 8B F1` | Hotkey polling while paused and `Alt` edge detection; remembers `self` for `Flag_To_Redraw` |
| `GScreenClass::Blit_Display` | `0x004F45B0` | `__thiscall` (`this` in `ECX`) | `A0 F0 0D 8A 00 81 EC C0 00 00 00 84 C0` | Draw the overlay on `LogicalSurface` before the frame goes to the screen |

> **Important note about signatures.** `CnCNet-Spawner.dll` installs its own Syringe hooks at `0x004FA35D` (`Begin_Production + 0xD`, size 8) and `0x0055DEED` (`Keyboard_Process + 0xD`, size 5). Syringe replaces the bytes at those addresses with jumps, so we can check only the first 13 bytes — before the `+0xD` offset. Full original signatures: `83 EC 14 53 55 8B 6C 24 24 56 57 8B F9 85 ED 7D` and `83 EC 08 53 55 56 8B E9 E8 33 05 00 00 8B 45 00 85 C0`.

### Engine functions called

| Function | Address | Calling convention | Role |
|---|---|---|---|
| `Fetch_Techno_Type` | `0x0048DCD0` | **`__fastcall`** (`type` in `ECX`, `id` in `EDX`) | `TechnoTypeClass*` from `(RTTIType, id)`; disassembly: `lea eax,[ecx-1]`, `mov (%eax,%edx,4),%eax` |
| `FUN_00730A90` (Print_Message) | `0x00730A90` | `__fastcall` (`const wchar_t*`, `int timeout`) | Message to game chat/log |
| `Hold_Scenario` | `0x00684060` | `__fastcall` (`int seconds`) | `Hold_Scenario(0)` — freeze the simulation until `Release_Scenario` (`HoldCount++`) |
| `Release_Scenario` | `0x00684180` | no arguments | Release the freeze (`HoldCount--`) |
| `WWKeyboardClass::Clear` | `0x0054F720` | `__fastcall` (`this` in `ECX`) | Clear the keyboard buffer when entering pause |
| `GScreenClass::Flag_To_Redraw` | `0x004F42F0` | `__thiscall` (`this` in `ECX`, `flags` on the stack) | `GS_REDRAW_ALL = 2` — full redraw after the window closes |
| `DSurface::Bytes_Per_Pixel` | `0x004BAD60` | `__thiscall` | Bytes per surface pixel (2 or 4) |
| `DSurface::Stride` | `0x004BAD70` | `__thiscall` | Row width in bytes |
| `DSurface::Lock` | `0x004BAD80` | `__thiscall` (`self`, `x`, `y`) | Access the pixel buffer; returns `NULL` if the window has no focus and is not windowed |
| `DSurface::Unlock` | `0x004BAF40` | `__thiscall` | End pixel buffer access |
| `Simple_Text_Print_Wide` | `0x004A5EB0` | `__fastcall` | Standard engine text output (not used: no Cyrillic) |
| `BitFont::GetTextDimension` | `0x00433CF0` | `__thiscall` | Measure text with the engine font (not used after the GDI switch) |

### Global variables and offsets

| What | Address / offset | Note |
|---|---|---|
| `PlayerPtr` | `0x00A83D4C` | `HouseClass*` of the local player |
| `Session` | `0x00A8B238` | `Session.Type` at offset 0: `GAME_NORMAL = 0`, `GAME_SKIRMISH = 5` |
| `GameInFocus` | `0x00A8ED80` | `bool`; checked before reacting to keys |
| `LogicalSurface` | `0x00887314` | `Surface*`; during `Render`/`Blit_Display` this is `CompositeSurface` |
| `Keyboard` | `0x0087F770` | `WWKeyboardClass*` |
| `Scen` | `0x00A8B230` | `ScenarioClass*`; `HoldCount` at offset `+0x62C` |
| `BitFont::Instance` | `0x0089C4D0` | `BitFont*` (not used) |
| Hicolor shifts | `0x008A0DD0`..`0x008A0DE4` | `RedRight`, `RedLeft`, `BlueRight`, `BlueLeft`, `GreenRight`, `GreenLeft` |
| `AbstractTypeClass::ID` | `+0x24` | `char[]` — type ID from rules (for example, `E1`) |
| `AbstractTypeClass::UIName` | `+0x60` | `const wchar_t*` — display name |

### RTTI types

| Constant | Value |
|---|---|
| `RTTI_AIRCRAFTTYPE` | 3 |
| `RTTI_INFANTRYTYPE` | 16 |
| `RTTI_UNITTYPE` | 40 |

`Hooked_Begin_Production` lets only these three types through (plus the local player and game mode checks). Building orders (`rtti=7`) and other types are filtered out.

### Surface format

Determined at runtime: `bpp = Bytes_Per_Pixel(surface)`, color shifts are read from static engine variables.

- **16-bit hicolor** (`bpp == 2`): a pixel is built as `((r >> rl) << rr) | ((g >> gl) << gr) | ((b >> bl) << br)`; for standard RGB565 this is `r=11/3, g=5/2, b=0/3`.
- **32-bit** (`bpp == 4`): `0xFFRRGGBB` (BGRA in memory).
- Screen darkening: for 16-bit `(p >> 1) & 0x7BEF`, for 32-bit `(p & 0xFF000000) | ((p >> 1) & 0x007F7F7F)`.

---

## 3. Loading the plugin through Syringe and the launcher

### `InjectDlls` vs `-i=`

- **`InjectDlls=LuaAPI.dll`** (in `Resources/ClientDefinitions.ini`) — the DLL is injected by the launcher/injector into an already running process. `LuaAPI.dll` has no exports, so Syringe cannot load it through `-i=`.
- **`-i=UnitGuides.dll`** — the standard Syringe mechanism: the DLL is loaded before the game starts, and Syringe applies its hook table. For this, add `-i=UnitGuides.dll` to `ExtraCommandLineParams` (and to `SyringeArgs` in `launcher_config.json`):

```ini
; Resources/ClientDefinitions.ini (and client-package/Resources/ClientDefinitions.ini)
ExtraCommandLineParams=-i=Ares.dll -i=CnCNet-Spawner.dll -i=Phobos.dll -i=UnitGuides.dll gamemd-spawn.exe --args="-SPAWN -LOG -CD -Include -Inheritance -RA2ModeSaveID=0x8d113b94"
```

```json
// launcher_config.json
"SyringeArgs": [
  "-i=Ares.dll",
  "-i=Phobos.dll",
  "-i=LuaAPI.dll",
  "-i=UnitGuides.dll",
  "gamemd.exe"
]
```

> `Resources/ClientDefinitions.ini` in the game folder is deployed from `client-package/Resources/ClientDefinitions.ini` by the `Tools/deploy-client.ps1` script. Make the changes in both files (and in `launcher_config.json` if you use the launcher directly).

### Why the `.syhks00` anchor and the `SyringeHandshake` export

Syringe/SyringeEx loads a DLL through `-i=` only if it finds a `.syhks00` section (hook table) or a `.inj` file in it. A regular DLL without that section is silently skipped.

In `dllmain.cpp`:

- The `.syhks00` section contains one anchor entry `{ hookAddr = 0, hookSize = 0, hookName = "SyringeHandshake" }`. Syringe sees the DLL and calls `LoadLibrary` inside the game process, but does not patch game code through this entry (address 0 is the table terminator).
- The `SyringeHandshake` export returns `S_OK` and prints the message `"UnitGuides ready"` — for `--handshakes` and classic Syringe.
- The DLL itself installs the real hooks through MinHook.

### Process name check in `DllMain`

Syringe calls `LoadLibrary` on the DLL while still inside `Syringe.exe` (for the handshake). To avoid installing hooks in the Syringe process, `DllMain` checks the executable name:

```cpp
IsGameProcess() == true only for "gamemd.exe" or "gamemd-spawn.exe"
```

Only then is the `Bootstrap` worker thread created (heavy work is not allowed under the loader lock). It:

1. opens `UnitGuides.log` next to the DLL;
2. reads `UnitGuides.ini`;
3. loads the guide sections;
4. initializes MinHook and installs the 4 hooks.

On `DLL_PROCESS_DETACH` with `reserved == nullptr` (normal unload), the hooks are removed; on process termination (`reserved != nullptr`), cleanup is skipped.

---

## 4. Configuration and adding new guides

### `UnitGuides.ini` format

The file sits next to `UnitGuides.dll` (in the game root folder). Encoding — UTF-8 (with or without BOM) or UTF-16LE with BOM.

```ini
[General]
Enabled=yes            ; yes/true/on/1 or no/false/off/0
GuideKey=Alt           ; A-Z, 0-9, F1..F12, Alt, LAlt, RAlt, Space, Tab, Escape, Enter or 0x12
MessageTimeout=300     ; hint lifetime in game ticks (15 ticks = 1 second)

[Guides]
; UnitTypeID=GuideSection
E1=GI

[GI]
Title=GI
Text=Cheap infantry. Built in the barracks.\nGood against infantry and light vehicles.\nPress Alt to close the guide.
Gif=guides\gi.gif
```

- `[Guides]` — maps a type ID from `rulesmd.ini` (unit section, for example `E1`, `MTNK`) to a guide section name.
- `Title` — window title (if empty, the type ID is used).
- `Text` — description; `\n` becomes a line break, long text wraps automatically by words (`DT_WORDBREAK`).
- `Gif` — path to the GIF relative to the DLL folder (or absolute). If the file is missing or broken — the window draws without an image, and the reason goes to the log.
- `GuideKey` is read once at startup. `Alt` is a system key, so it is also polled through `GetAsyncKeyState(VK_MENU/VK_LMENU/VK_RMENU)` with edge detection in `GuideOnRenderTick` (works before and during pause). For `Alt`, the hints show `Alt`.

### How to add a guide for a new unit

1. Find the unit type ID in `rulesmd.ini` (the section name, for example `MTNK` for Grizzly).
2. Add a line to `[Guides]` in `UnitGuides.ini`:
   ```ini
   MTNK=GRIZZLY
   ```
3. Add the guide section:
   ```ini
   [GRIZZLY]
   Title=Grizzly Battle Tank
   Text=Main Allied tank.\nGood against vehicles and infantry.\nPress Alt to close the guide.
   Gif=guides\grizzly.gif
   ```
4. Put the GIF in `guides\` next to the DLL (or set your own path in `Gif=`).
5. Restart the game (the config is read at startup). Rebuilding the DLL is not needed if you did not change code.

### GIF requirements

- Format: animated GIF87a/GIF89a (WIC decodes all frames, handles frame offset, transparency, disposal 0/2/3, and the `/grctlext/Delay` delay; a delay below 20 ms is raised to 100 ms).
- Recommended size: **400×300 (4:3)** or **480×270 (16:9)**; width up to ~700 px, height up to ~300–360 px.
- Window: 58% of screen width, but not less than 420 and not more than 720 px; the GIF fits the text width and ~40% of screen height, keeping its proportions. Shrinking is allowed, stretching is not (scale never above 1:1).
- Transparent GIF pixels are blended with the panel color `RGB(16, 20, 30)` during load.
- Decoder limits: dimensions up to 4096 px, total frame buffer up to 64 MB. On error, the window draws without the GIF and the game does not crash.

### Loading a GIF from a `.mix` archive

A GIF can live not only as a separate file, but also inside a game `.mix` archive. The plugin reads it through `CCFileClass` (addresses `0x004739F0` / `0x00473C50` / `0x00473D10` / `0x00473B10` / `0x00473C00` / `0x00473CE0` / `0x004019A0` in `gamemd.exe` 1.001), which searches for the file itself: first on disk, then in mounted `.mix` archives.

How to put a GIF into a mix:

1. Pack the file with a **flat name** and no folder, for example `GI.GIF` (an 8.3 or long name — it does not matter to the engine; only the CRC of the upper-case string matters).
2. Put the entry into `expandmd07.mix` (or any `expandmdXX.mix`) — the engine loads this mix automatically at startup. The `yurisecho.mix` file is not mounted by the engine by itself.
3. In `UnitGuides.ini`, use the same name: `Gif=GI.GIF`.

Why you must not pass the absolute path from `ResolvePath` to `CCFileClass`: the engine hashes the whole name string (`MixFileClass::Offset` runs `strupr` and computes CRC32). The absolute path `D:\Games\...\guides\gi.gif` gives a different CRC than the `GI.GIF` entry in the mix, and the lookup fails. That is why `Guide` stores two names: the original relative one (`gifName`) — for the `.mix` and a loose file next to the game, and the absolute path (`gifPath`) — only as a fallback for a file on disk.

Lookup order when a guide opens:

1. `CCFileClass(gifName)` — if the file exists on disk at the relative path or in a `.mix`; the log gets `source=mix/ccfile`.
2. The old path `CreateDecoderFromFilename(gifPath)` — if the first attempt did not find the file; the log gets `source=disk`.

Important: letter case does not matter (the engine upper-cases the string), but slashes (`\`), the extension, and the presence or absence of a folder must match how the entry is packed in the mix. A loose file with the same relative name overrides the mix entry — that is handy for local testing. Read the GIF only in `GuideOpen` on the game thread, when all `expandmdXX.mix` files are already mounted (not in `DllMain`).

### Build

```bat
UnitGuides\build.bat
```

The script calls `vcvars32.bat`, configures CMake (Visual Studio 17 2022, Win32), builds Release, and copies `UnitGuides.dll` and `UnitGuides.ini` to the repository root. After the build, copy the DLL to the game folder next to `gamemd.exe` (and `UnitGuides.ini` if you changed it).

---

## 5. Bugs, pitfalls, and the "DON'T" list (and why)

### 5.1. `ccs=UTF-8` in `_wfopen` + narrow `fwrite`/`fflush` → fastfail `0xC0000409`

**Symptom.** The game crashes ~1 ms after the first log lines. In `syringe.log`: `Exception (Code: 0xC0000409 at ...)`, in `UnitGuides.log` — garbage characters (UTF-8 bytes re-encoded as UTF-16), stops after `guide loaded`, no `hook installed`.

**Cause.** The log was opened with `_wfopen(path, L"a, ccs=UTF-8")` and written with narrow `fwrite`/`fflush`. In that mode UCRT expects wide functions; the stream buffer ends up in an invalid state (`_base = NULL` with non-zero length), `fflush` calls `invalid_parameter`, and the CRT calls `__fastfail` (`int 29h` in `__invoke_watson`).

**Correct way.** Open the log in binary mode and write ready UTF-8 bytes:

```cpp
g_logFile = _wfopen(path.c_str(), L"ab");
```

### 5.2. `GetPrivateProfileIntW` for `Enabled=yes` → silent `0`

**Symptom.** The log shows `config: enabled=0`, although the INI has `Enabled=yes`. Orders are logged, but the guide does not open.

**Cause.** `GetPrivateProfileIntW` does not understand `yes`/`true` and returns `0` (not the default value).

**Correct way.** Read the value as a string and treat `yes/true/on/1` as enabled, `no/false/off/0` as disabled.

### 5.3. Too long `gamemd` function signatures → conflict with `CnCNet-Spawner.dll`

**Symptom.** The log shows `HouseClass::Begin_Production signature MISMATCH at 004FA350, hook skipped` and `Keyboard_Process signature MISMATCH at 0055DEE0, hook skipped`, although the bytes in the exe on disk match. The `Render` and `Blit_Display` hooks still install.

**Cause.** `CnCNet-Spawner.dll` hooks `0x004FA35D` (`+0xD`, size 8) and `0x0055DEED` (`+0xD`, size 5) through Syringe. Syringe replaces the bytes at those addresses with jumps, so a 15/18-byte `memcmp` fails.

**Correct way.** Check only the bytes before other hooks — the first 13 bytes (before `+0xD`). MinHook hooks the start of the function; its trampoline runs the original instructions and reaches the CnCNet-Spawner hook.

### 5.4. `Fetch_Techno_Type` declared as `__cdecl` instead of `__fastcall`

**Symptom.** `Begin_Production raw` shows valid `self == player`, `session=5`, `rtti=16`, `id=0`, but there is no `order:` line in the log and no hint. `Alt` is caught (`focus=1`), but `hint=0`.

**Cause.** In `gamemd`, `Fetch_Techno_Type` (`0x0048DCD0`) is `__fastcall`: `type` in `ECX`, `id` in `EDX` (`lea eax,[ecx-1]`). Called as `__cdecl`, the arguments go on the stack, the registers hold garbage → the function returns `NULL` → `GetTechnoTypeId` returns an empty string → `GuideOnOrder` silently exits at `if (typeId.empty()) return;`.

**Correct way.**

```cpp
typedef void* (__fastcall* FetchTechnoTypeFn)(int rttiType, int id);
```

### 5.5. `BitFont` / `Simple_Text_Print_Wide` and Cyrillic in the English build

**Symptom.** In the guide window, Russian letters draw as red placeholder squares; Latin text (`GI`, `Alt`) displays correctly.

**Cause.** The built-in `BitFont` of the English RA2/YR build has no Cyrillic glyphs.

**Correct way.** For custom UI, render text once through Win32 GDI into a 32-bit DIB (`CreateCompatibleDC` + `CreateDIBSection` + `CreateFontW` with `Segoe UI`, `DEFAULT_CHARSET`, `CLEARTYPE_QUALITY`), convert to the surface format, and cache it. In `Blit_Display`, only blit the ready panel bitmap. The title, description (`DT_WORDBREAK`), and bottom hint are drawn once when the window opens (and when the resolution changes), not on every frame.

### 5.6. `Pause_Scenario()` instead of `Hold_Scenario(0)`

**Symptom.** Opening a guide brings up the ESC menu, stops sound, or does not behave like a simulation freeze.

**Cause.** `Pause_Scenario()` is the ESC menu pause. For a real freeze without the menu, the scenario `HoldCount` counter is used.

**Correct way.** On open — `Hold_Scenario(0)` (hold indefinitely); on close — exactly once `Release_Scenario()`. Before the pause, clear the keyboard buffer (`Keyboard->Clear()`), so releasing the key does not trigger again.

### 5.7. Trying to build the feature entirely on LuaAPI

**Why it does not work.** While paused, `CurrentFrame` does not advance and the Lua update does not tick, so a Lua script can neither draw the window nor handle the close hotkey during the pause. That is why the logic lives in a native plugin with render and keyboard hooks.

### 5.8. Cyrillic in `MessageListClass` (top chat/log)

**Symptom.** The hint "You ordered ..." in game chat may show as squares in the English build.

**Cause.** `MessageListClass` also uses the built-in `BitFont` without Cyrillic.

**Correct way.** Either use a Russian game font, or write the hint in Latin, or draw the hint with a separate GDI render (like the guide window). In the current implementation, the chat hint goes through `FUN_00730A90` and depends on the game font.

### 5.9. Decoding the GIF on every frame

**Symptom.** FPS drops/freezes while the window is open, extra allocations.

**Correct way.** Decode the GIF through WIC once on open (`GifLoad`), convert all frames to the surface format (16-bit hicolor / 32-bit BGRA) right away, and keep them in memory. In `Blit_Display`, only pick the frame by `GetTickCount64() - openTimeMs` and copy/scale it. On close, free the buffer (`GifAnimation::Clear()`).

### 5.10. Other "DON'T"s

- **Do not call `DSurface::Lock` without a `NULL` check**: in fullscreen without focus it returns `NULL`.
- **Do not draw the overlay when the guide is closed**: `OverlayDraw` is called only when `OverlayActive()` is true, otherwise it can corrupt the frame (including the bottom panel).
- **Do not forget `Flag_To_Redraw(GS_REDRAW_ALL)`** after closing: the overlay was drawn over a finished frame, and without a redraw its trace stays on screen.
- **Do not install hooks under the loader lock**: `Bootstrap` runs in a separate thread created from `DllMain`.
- **Do not hardcode `X` in texts**: the chat and bottom hints take the key name from `g_cfg.keyName`; the example text in `[GI] Text` must also be updated by hand when the key changes.
- **Do not forget `gdi32` in the linker** when using GDI functions.

---

## 6. Troubleshooting checklist

If the plugin does not work in a new environment, follow the chain from top to bottom.

1. **`syringe.log`**
   - Is `-i=UnitGuides.dll` present in `arguments = ...`?
   - Are `Searching for DLLs matching "UnitGuides.dll"...` and `Recognized DLL: "UnitGuides.dll"` present?
   - Is there any `Exception` with a code other than the normal `0x406D1388` (thread name)?
   - Did the process exit with `exit code 0`?
2. **`UnitGuides.log`** (next to the DLL)
   - Are `bootstrap start` and `bootstrap done` present?
   - `config: enabled=1 key=Alt (vk=0x12)`?
   - `guide loaded: type=E1 section=[GI] ...` and `guides loaded: 1`?
   - `hook installed:` for all four hooks: `HouseClass::Begin_Production`, `Keyboard_Process`, `GScreenClass::Render`, `GScreenClass::Blit_Display`?
   - If there is `signature MISMATCH` — check whether new hooks from other DLLs appeared inside the first 13 bytes of the functions (see 5.3).
3. **Unit order**
   - After ordering a GI, the log must show `order: type=E1 id=0 guide=[GI] hint shown` (or `order: type=... (no guide)` for a unit without a guide).
   - If the line is missing — check that the order goes through `HouseClass::Begin_Production` and that `Fetch_Techno_Type` is called as `__fastcall` (see 5.4).
   - The chat must show the hint "You ordered GI, press Alt for the guide".
4. **Hotkey press**
   - `guide opened: E1 (hotkey), hold=1, gifFrames=N` — the window opened and the pause was taken.
   - `gif: loaded ... frames` — the GIF was decoded; on error `gif: file not found` / `cannot decode`, the window still opens without the image.
   - `surface format: bpp=2 shifts ...` — the surface format was detected.
5. **Close**
   - `guide closed (hotkey), hold=0, gifFreed=1` — the pause was released and the GIF buffer was freed.
6. **If the window did not appear but `guide opened` is present**
   - Check that `GScreenClass::Blit_Display` is hooked and `OverlayActive()` returns true.
   - Check the surface format (`bpp=2` or `4`) and that `DSurface::Lock` does not return `NULL`.
   - Check that `GameInFocus` does not block key polling (the log must show `Alt` caught through both `Keyboard_Process` and `GuideOnRenderTick`).

---

## Appendix: quick command reference

```bat
:: Build the DLL (x86 Release) and copy it to the repository root
UnitGuides\build.bat

:: Check exports and dependencies
objdump -p UnitGuides.dll | findstr /i "DLL Name"
```

Files to sync with the game folder (`D:\Games\Red Alert 2 LuaAPI\`):

- `UnitGuides.dll`
- `UnitGuides.ini`
- `guides\*.gif`

Launcher configs that need `-i=UnitGuides.dll`:

- `Resources\ClientDefinitions.ini` → `ExtraCommandLineParams`
- `client-package\Resources\ClientDefinitions.ini` → `ExtraCommandLineParams` (source for `deploy-client.ps1`)
- `launcher_config.json` → `SyringeArgs`
