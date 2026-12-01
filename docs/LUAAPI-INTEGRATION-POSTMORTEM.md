# LuaAPI + Yuri's Revenge: разбор четырёх дней крашей и пустых надписей

Дата: 2026-12-01.
Цель: не повторить расследование. Ниже только проверенные факты с указанием, чем они доказаны.

---

## 1. Итог (рабочая конфигурация)

Работает только этот путь:

```
YurisEcho.exe  (или RA2MD.exe, который патчит gamemd.exe в памяти)
   -> игра запускается с нормальными надписями и работает скирмиш
   -> LMM.exe --attach=gamemd.exe   (подключает LuaAPI.dll)
```

**Ares.dll и Phobos.dll в этом пути НЕ загружаются.** Инжектор пишет прямо:

```
Inject: Ares.dll, Phobos.dll not loaded in PID ...; Ares/Phobos require Syringe at process start
```

Это хорошо: хуки LuaAPI ставятся на чистые адреса и не конфликтуют ни с кем.

Доказательство, что LuaAPI действительно внедрилась (из `LuaAPI.log`, сеанс 20:00):

```
[20:00:53.668] LuaAPI bootstrap thread started
[20:00:53.671] Signature OK for MainLoop @ 0x0055D360: [A0 A0 E9 A8 00 81 EC B4]
[20:00:53.711] Signature OK for LoadString @ 0x00734E60: [53 56 8B F2 8B D9 85 F6]
[20:00:55.987] MainLoop hook fired! (first execution)
[20:00:55.990] [script] [LuaAPI] Universal ModLoader Online!
[20:00:55.991] Lua engine initialized on game thread, script executed
[20:00:55.991] [HUD] Commander: British | Active Mods: 0 loaded
[20:01:21.032] HookProfiler metrics flushed to benchmark.log
```

Визуальное подтверждение: в главном меню в строке версии должно быть `... | LuaAPI v0.3.0` — это `LoadString`-хук.

---

## 2. Проблема №1: конфликт хуков (исправлено в коде LuaAPI)

### Симптомы

- Пустые надписи в UI, загрузочном экране, меню паузы.
- Вылет в скирмише, `EXCEPTION_ACCESS_VIOLATION`, запись по `0x0000095C`, EIP `0x00775AC6`, байты `F3 A5 ... F3 A4` = `rep movsd`/`rep movsb` (memcpy с нулевым приёмником).
- `injector_log.txt`: пять раз `Attach: exited code=0xC0000005` сразу после инъекции.

### Причина

Старый лог `LuaAPI.log`:

```
Signature MISMATCH for MainLoop @ 0x0055D360:
  expected=[A0 A0 E9 A8 00 81 EC B4]
  live=[E9 69 01 70 02 81 EC B4]
  (non-blocking, hooking anyway)

[WeaponOverride] live bytes at 0x70E1A0: E9 2E 95 56 02 FF 90 84
  (vanilla 56 8B F1 8B 06)
```

`E9` в первом байте = уже установленный detour Ares/Phobos (`Syringe` ставит свои хуки раньше).
Код WriteByteSignature писал «не совпало», но всё равно вызывал `MH_CreateHook`. MinHook копирует
чужой **относительный** JMP в трамплин по другому адресу, и переход улетает не туда. Отсюда порча
строк и AV в memcpy.

### Исправление

Добавлен `D:\Projects\LuaAPI\src\hook_safety.h`:

- `Inspect(addr)` читает 5 живых байт и распознаёт `E9` / `E8` / `FF` как чужой detour;
  вычисляет его реальную цель.
- Для `MainLoop`, `LoadString` и `GetPrimaryWeapon`: если найден чужой detour, после
  `MH_CreateHook` указатель `original` перенаправляется прямо на чужую цель. Цепочка
  `LuaAPI -> чужой хук -> ваниль` остаётся целой.
- Добавлены env-выключатели: `LUAAPI_SKIP_MAINLOOP`, `LUAAPI_SKIP_LOADSTRING`,
  `LUAAPI_SKIP_WEAPON`, `LUAAPI_SKIP_HARVEST`.
- Сообщение в логе исправлено с `(non-blocking, hooking anyway)` на
  `(informational; hook safety decides whether to attach)`.

Сборка: `cmake --build D:\Projects\LuaAPI\build --config Release --target LuaAPI`.

Это убрало именно конфликт хуков (в логе появилось `already detoured ... chaining` /
`original rewired to foreign detour target`), **но не убрало симптомы**. Причины были ещё две.

---

## 3. Проблема №2: надписи пусты в spawner-пути

### Пошаговый тест (`staged_test.bat`, запуск через `-SPAWN -LOG` из `spawn.ini`)

| Этап | Состав | Результат |
|---|---|---|
| 1 | `gamemd-spawn.exe` без DLL | не загрузилась |
| 2 | только CnCNet-Spawner.dll | загрузилась, **надписей нет**, скорость не работает |
| 3 | Spawner + Phobos | надписей нет, после развёртывания MCV ошибка |
| 4 | Spawner + Phobos + Ares | как в 2 |
| 5 | всё + LuaAPI через LMM | вылет при развёртывании MCV без ошибки |

[ВЫВОД] Пустые надписи появляются **уже с одним Spawner**, без Ares, Phobos и LuaAPI.
Значит ни LuaAPI, ни Ares, ни Phobos здесь не виноваты. Виноват сам spawner-путь запуска.

### Что проверено и ОТВЕРГНУТО (не повторять!)

- `Translation=en` в `ra2md.ini`. Убрали — не помогло. Поставили `Translation=ru` — не помогло.
  **Язык CSF не причина.** CSF в обеих папках один: 5224 метки / 5224 строки, язык 0, строки русские в CP1251.
- Замена `gamemd.exe` на другой билд (321 отличающийся байт) — не помогло, original восстановлен из бэкапа.
- `ra2.csf`, `ra2md.csf`, `language.mix`, `langmd.mix`, `theme.mix`, `thememd.mix`, `game.fnt`,
  Ares.dll, Phobos.dll, CnCNet-Spawner.dll — **идентичны** в рабочей и битой папке.
- `ddraw.ini` отличается только `fullscreen`/`boxing` — не причина.

### Настоящая причина

`RA2MD.exe` — 84 КБ лаунчер. Он **патчит `gamemd.exe` в памяти** перед запуском (в его бинарнике
есть строка `EXEPatch`). Проверено:

```
Start-Process gamemd.exe -ArgumentList '-CD'  ->  процесс сразу завершается, ExitCode=0
Start-Process RA2MD.exe -> дочерний gamemd.exe живёт, CommandLine = "gamemd.exe"
```

Прямой запуск `gamemd.exe` на этой системе невозможен в принципе. Путь через Syringe +
`gamemd-spawn.exe` запускается, но даёт пустые надписи. Рабочий путь — только `RA2MD.exe` /
`YurisEcho.exe` + последующий attach LuaAPI.

[ВЫВОД] Не смешивать `RA2MD.exe`-путь с Syringe-инъекцией Ares/Phobos. Это две несовместимые схемы.

---

## 4. Проблема №3: краш в Ares (не в LuaAPI)

`docs/pilot-audit/crash-analysis.md` и `docs/handoff/OPEN-ISSUES.md` в репозитории LuaAPI уже фиксируют:

- Краш воспроизводится **без `LuaAPI.dll` и без Lua-мода**.
- `0xC00000FD` (stack overflow) в `RtlEnterCriticalSection`, затем AV в
  `Ares.dll+0x78457`, что оказалось инструкцией зонда в `_alloca_probe`/`__chkstk`.
- Причина: стек исчерпан; гипотеза — `_alloca` от длины текста в хуке
  `Game_DialogFunc_Subtext_*`.

[ВЫВОД] Этот краш лечится уходом с Syringe-пути, а не правкой LuaAPI.

---

## 5. Скорость игры

Лаунчер мапит UI-значение в движковое непредсказуемо. Наблюдалось:

- `launcher_config.json: GameSpeed = 7` -> `ra2md.ini GameSpeed=0` (медленно).
- `GameSpeed = 1` -> движковый `7` (тоже медленно, максимум в UI не 6).
- В рабочей папке значение `GameSpeed=6` — fastest.

Перед тестом проверь, что лаунчер не перезаписал `GameSpeed` обратно в `ra2md.ini`.

---

## 6. Чек-лист проверки (чтобы не повторять)

1. Запускать `YurisEcho.exe` / `RA2MD.exe`. **Не** запускать `gamemd.exe` напрямую.
2. Подключать LuaAPI только через `LMM.exe --attach=gamemd.exe`.
3. В `LuaAPI.log` ожидать `Signature OK` (не `MISMATCH`) для MainLoop и LoadString.
4. Ожидать `MainLoop hook fired!` и `script executed`.
5. В главном меню ожидать `| LuaAPI v0.3.0` в строке версии.
6. Если надписи пустые — первым делом проверить, не запущен ли путь через Syringe/`gamemd-spawn.exe`.
7. Не возвращать Ares/Phobos в рабочий путь без отдельной задачи на безопасную цепочку хуков.

---

## 7. Файлы, созданные во время расследования

В `D:\Games\Red Alert 2 LuaAPI`:

- `staged_test.bat` — пошаговый запуск (этапы R, 00, 0..5).
- `diag_luaapi.bat` — выставление env-флагов `LUAAPI_SKIP_*`.
- Бэкапы: `LuaAPI.dll.bak-*`, `gamemd.exe.bak-*`, `ra2md.ini.bak-*`, `spawn.ini.bak-*`,
  `launcher_config.json.bak-*`.

В `D:\Projects\LuaAPI\src`:

- новый `hook_safety.h`;
- правки в `lua_engine.cpp`, `weapon_override.cpp`, `harvester_return.cpp`.
