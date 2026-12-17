# UnitGuides — интерактивные мини-гайды по юнитам

Практическое руководство по устройству, сборке, настройке и диагностике плагина `UnitGuides.dll` для Yuri's Echo (Ares + Phobos + LuaAPI на `gamemd.exe` 1.001).

Документ фиксирует весь опыт разработки: архитектуру, проверенные адреса и хуки, загрузку через Syringe, добавление новых гайдов и реальные грабли, на которые мы наступали.

---

## 1. Обзор и архитектура

`UnitGuides.dll` — отдельный Syringe-плагин (x86, статический CRT). Он не заменяет и не патчит `LuaAPI.dll`; оба плагина живут в одном процессе игры независимо.

### Схема работы

```
Игрок заказывает юнита (клик по иконке в сайдбаре)
        │
        ▼
HouseClass::Begin_Production (хук MinHook)
        │  фильтр: PlayerPtr == this, Session.Type == GAME_NORMAL/GAME_SKIRMISH,
        │          RTTI типа — пехота / техника / авиация, resume == false
        ▼
GuideOnOrder()
        │  Fetch_Techno_Type(rtti, id) → ID типа (например, E1)
        │  поиск секции в UnitGuides.ini ([Guides] E1=GI → [GI])
        ▼
Подсказка в игровом чате: «Вы заказали GI, нажмите Alt для гайда»
(MessageListClass / FUN_00730A90, время жизни — MessageTimeout)
        │
        ▼
Игрок нажимает Alt (VK_MENU)
        │  ловится двумя путями:
        │   • Keyboard_Process (события клавиатуры движка, 0x12/0xA4/0xA5)
        │   • GuideOnRenderTick (edge-детект GetAsyncKeyState, нужен на паузе
        │     и для системной клавиши Alt, которая может не дойти до буфера)
        ▼
GuideOpen()
        │  Hold_Scenario(0) — бессрочная заморозка симуляции (HoldCount++)
        │  WIC один раз декодирует все кадры GIF в буфер формата поверхности
        │  OverlaySet() — окно становится активным
        ▼
GScreenClass::Blit_Display (хук MinHook)
        │  OverlayDraw(LogicalSurface):
        │   • затемнение всего экрана
        │   • блит заранее отрендеренной GDI-панели (рамка + заголовок + текст + подсказка)
        │   • блит текущего кадра GIF по времени (зациклено)
        │  затем оригинальный Blit_Display
        ▼
Повторный Alt
        │  GuideClose(): ClearKeyboard(), Release_Scenario(),
        │  OverlayClear(), освобождение буфера GIF,
        │  Flag_To_Redraw(GS_REDRAW_ALL) — убрать след окна
        ▼
Игра продолжается
```

### Ключевые решения

- **Рисование внутри движка**, без отдельного Win32-окна и без DirectDraw-оверлея: оверлей пишется прямо в буфер `LogicalSurface` перед штатным блитом кадра на экран.
- **Текст — через Win32 GDI**, а не через `BitFont` движка: в английской сборке RA2/YR в `BitFont` нет кириллических глифов (см. раздел 5).
- **GIF — через WIC** (`windowscodecs`): все кадры декодируются один раз при открытии и сразу конвертируются в формат пикселей поверхности (16-bit hicolor или 32-bit BGRA). В кадре только копирование готового буфера.
- **Пауза — `Hold_Scenario(0)` / `Release_Scenario()`**, а не `Pause_Scenario()` (это пауза ESC-меню с остановкой звука).
- **Только одиночные режимы**: `GAME_NORMAL` (кампания) и `GAME_SKIRMISH`, локальный игрок `PlayerPtr == this`.

### Файлы плагина

| Файл | Назначение |
|---|---|
| `UnitGuides/src/dllmain.cpp` | `DllMain`, `SyringeHandshake`, якорь `.syhks00`, запуск `Bootstrap` в рабочем потоке |
| `UnitGuides/src/hooks.cpp` | MinHook, проверка сигнатур, детуры `Begin_Production`, `Keyboard_Process`, `Render`, `Blit_Display` |
| `UnitGuides/src/game.cpp/.h` | Адреса, обёртки над `PlayerPtr`, `Session`, `GameInFocus`, `Fetch_Techno_Type`, `Hold/Release_Scenario`, `Flag_To_Redraw`, `LogicalSurface` |
| `UnitGuides/src/config.cpp/.h` | Чтение `UnitGuides.ini`: `Enabled`, `GuideKey`, `MessageTimeout` |
| `UnitGuides/src/guide.cpp/.h` | Загрузка гайдов, состояние подсказки/окна, обработка клавиш, пауза, GIF-буфер |
| `UnitGuides/src/overlay.cpp/.h` | Формат поверхности, раскладка окна, GDI-рендер текста, кеш панели, блит панели и GIF |
| `UnitGuides/src/gif.cpp` | WIC-декодер GIF (все кадры, disposal, задержки, прозрачность) |
| `UnitGuides/src/log.cpp/.h` | Лог `UnitGuides.log` рядом с DLL |
| `UnitGuides/UnitGuides.ini` | Шаблон конфига (копируется рядом с DLL при сборке) |
| `UnitGuides/CMakeLists.txt`, `UnitGuides/build.bat` | Сборка x86 Release, линковка `minhook user32 gdi32 windowscodecs ole32` |

---

## 2. Карта адресов и хуков из `ra2-decomp`

Все адреса — абсолютные виртуальные для `gamemd.exe` 1.001 с базой образа `0x00400000` (проверено по `ra2-decomp`, коммит `3e715a8`). В коде используется `A(addr)` с перебазированием от фактической базы модуля.

### Хуки MinHook

| Функция | Адрес | Соглашение | Сигнатура (проверяемая) | Роль |
|---|---|---|---|---|
| `HouseClass::Begin_Production` | `0x004FA350` | `__thiscall` (`this` в `ECX`, аргументы в стеке: `rttiType`, `id`, `naval`, `resume`) | 13 байт: `83 EC 14 53 55 8B 6C 24 24 56 57 8B F9` | Заказ юнита → `GuideOnOrder` |
| `Keyboard_Process` | `0x0055DEE0` | `__fastcall` (`input` в `ECX`) | 13 байт: `83 EC 08 53 55 56 8B E9 E8 33 05 00 00` | Перехват хоткея до обработчика движка (Scatter и т.п.) |
| `GScreenClass::Render` | `0x004F4480` | `__thiscall` (`this` в `ECX`) | `83 EC 08 A1 1C 73 88 00 55 8B 2D 14 73 88 00 56 8B F1` | Опрос хоткея на паузе и edge-детект `Alt`; запоминает `self` для `Flag_To_Redraw` |
| `GScreenClass::Blit_Display` | `0x004F45B0` | `__thiscall` (`this` в `ECX`) | `A0 F0 0D 8A 00 81 EC C0 00 00 00 84 C0` | Рисование оверлея на `LogicalSurface` перед выводом кадра на экран |

> **Важно про сигнатуры.** `CnCNet-Spawner.dll` через Syringe ставит свои хуки на `0x004FA35D` (`Begin_Production + 0xD`, размер 8) и `0x0055DEED` (`Keyboard_Process + 0xD`, размер 5). Syringe заменяет байты с этих адресов переходами, поэтому проверять можно только первые 13 байт — до смещения `+0xD`. Полные исходные сигнатуры: `83 EC 14 53 55 8B 6C 24 24 56 57 8B F9 85 ED 7D` и `83 EC 08 53 55 56 8B E9 E8 33 05 00 00 8B 45 00 85 C0`.

### Вызываемые функции движка

| Функция | Адрес | Соглашение | Роль |
|---|---|---|---|
| `Fetch_Techno_Type` | `0x0048DCD0` | **`__fastcall`** (`type` в `ECX`, `id` в `EDX`) | `TechnoTypeClass*` по `(RTTIType, id)`; дизассемблер: `lea eax,[ecx-1]`, `mov (%eax,%edx,4),%eax` |
| `FUN_00730A90` (Print_Message) | `0x00730A90` | `__fastcall` (`const wchar_t*`, `int timeout`) | Сообщение в игровой чат/лог |
| `Hold_Scenario` | `0x00684060` | `__fastcall` (`int seconds`) | `Hold_Scenario(0)` — заморозка симуляции до `Release_Scenario` (`HoldCount++`) |
| `Release_Scenario` | `0x00684180` | без аргументов | Снятие заморозки (`HoldCount--`) |
| `WWKeyboardClass::Clear` | `0x0054F720` | `__fastcall` (`this` в `ECX`) | Очистка буфера клавиатуры при входе в паузу |
| `GScreenClass::Flag_To_Redraw` | `0x004F42F0` | `__thiscall` (`this` в `ECX`, `flags` в стеке) | `GS_REDRAW_ALL = 2` — полная перерисовка после закрытия окна |
| `DSurface::Bytes_Per_Pixel` | `0x004BAD60` | `__thiscall` | Байт на пиксель поверхности (2 или 4) |
| `DSurface::Stride` | `0x004BAD70` | `__thiscall` | Ширина строки в байтах |
| `DSurface::Lock` | `0x004BAD80` | `__thiscall` (`self`, `x`, `y`) | Доступ к буферу пикселей; возвращает `NULL`, если окно не в фокусе и не windowed |
| `DSurface::Unlock` | `0x004BAF40` | `__thiscall` | Завершение доступа к буферу |
| `Simple_Text_Print_Wide` | `0x004A5EB0` | `__fastcall` | Штатный вывод текста движка (не используется: нет кириллицы) |
| `BitFont::GetTextDimension` | `0x00433CF0` | `__thiscall` | Измерение текста шрифтом движка (не используется после перехода на GDI) |

### Глобальные переменные и смещения

| Что | Адрес / смещение | Примечание |
|---|---|---|
| `PlayerPtr` | `0x00A83D4C` | `HouseClass*` локального игрока |
| `Session` | `0x00A8B238` | `Session.Type` по смещению 0: `GAME_NORMAL = 0`, `GAME_SKIRMISH = 5` |
| `GameInFocus` | `0x00A8ED80` | `bool`; проверяется перед реакцией на клавиши |
| `LogicalSurface` | `0x00887314` | `Surface*`; во время `Render`/`Blit_Display` это `CompositeSurface` |
| `Keyboard` | `0x0087F770` | `WWKeyboardClass*` |
| `Scen` | `0x00A8B230` | `ScenarioClass*`; `HoldCount` по смещению `+0x62C` |
| `BitFont::Instance` | `0x0089C4D0` | `BitFont*` (не используется) |
| Сдвиги hicolor | `0x008A0DD0`..`0x008A0DE4` | `RedRight`, `RedLeft`, `BlueRight`, `BlueLeft`, `GreenRight`, `GreenLeft` |
| `AbstractTypeClass::ID` | `+0x24` | `char[]` — ID типа из rules (например, `E1`) |
| `AbstractTypeClass::UIName` | `+0x60` | `const wchar_t*` — отображаемое имя |

### RTTI-типы

| Константа | Значение |
|---|---|
| `RTTI_AIRCRAFTTYPE` | 3 |
| `RTTI_INFANTRYTYPE` | 16 |
| `RTTI_UNITTYPE` | 40 |

В `Hooked_Begin_Production` пропускаются только эти три типа (плюс проверки локального игрока и режима). Заказы зданий (`rtti=7`) и прочего отсеиваются.

### Формат поверхности

Определяется в рантайме: `bpp = Bytes_Per_Pixel(surface)`, сдвиги цветов читаются из статических переменных движка.

- **16-bit hicolor** (`bpp == 2`): пиксель собирается `((r >> rl) << rr) | ((g >> gl) << gr) | ((b >> bl) << br)`; для стандартного RGB565 это `r=11/3, g=5/2, b=0/3`.
- **32-bit** (`bpp == 4`): `0xFFRRGGBB` (в памяти BGRA).
- Затемнение экрана: для 16-bit `(p >> 1) & 0x7BEF`, для 32-bit `(p & 0xFF000000) | ((p >> 1) & 0x007F7F7F)`.

---

## 3. Загрузка плагина через Syringe и лаунчер

### `InjectDlls` против `-i=`

- **`InjectDlls=LuaAPI.dll`** (в `Resources/ClientDefinitions.ini`) — DLL внедряется лаунчером/инжектором в уже запущенный процесс. `LuaAPI.dll` не имеет экспортов, поэтому Syringe не может загрузить её через `-i=`.
- **`-i=UnitGuides.dll`** — штатный механизм Syringe: DLL загружается до старта игры, и Syringe применяет её таблицу хуков. Для этого в `ExtraCommandLineParams` (и в `SyringeArgs` в `launcher_config.json`) добавляется `-i=UnitGuides.dll`:

```ini
; Resources/ClientDefinitions.ini (и client-package/Resources/ClientDefinitions.ini)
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

> `Resources/ClientDefinitions.ini` в игровой папке деплоится из `client-package/Resources/ClientDefinitions.ini` скриптом `Tools/deploy-client.ps1`. Правки нужно вносить в оба файла (и в `launcher_config.json`, если используется прямой лаунчер).

### Зачем якорь `.syhks00` и экспорт `SyringeHandshake`

Syringe/SyringeEx загружает DLL по `-i=` только если находит в ней секцию `.syhks00` (таблицу хуков) или файл `.inj`. Обычная DLL без этой секции молча пропускается.

В `dllmain.cpp`:

- Секция `.syhks00` содержит одну запись-якорь `{ hookAddr = 0, hookSize = 0, hookName = "SyringeHandshake" }`. Syringe видит DLL, вызывает `LoadLibrary` в процессе игры, но не патчит код игры через эту запись (адрес 0 — терминатор таблицы).
- Экспорт `SyringeHandshake` возвращает `S_OK` и пишет сообщение `"UnitGuides ready"` — для `--handshakes` и классического Syringe.
- Настоящие хуки ставит сама DLL через MinHook.

### Проверка имени процесса в `DllMain`

Syringe вызывает `LoadLibrary` на DLL ещё внутри `Syringe.exe` (для handshake). Чтобы не ставить хуки в процессе Syringe, `DllMain` проверяет имя исполняемого файла:

```cpp
IsGameProcess() == true только для "gamemd.exe" или "gamemd-spawn.exe"
```

Только тогда создаётся рабочий поток `Bootstrap` (нельзя делать тяжёлую работу под loader lock), который:

1. открывает `UnitGuides.log` рядом с DLL;
2. читает `UnitGuides.ini`;
3. загружает секции гайдов;
4. инициализирует MinHook и ставит 4 хука.

При `DLL_PROCESS_DETACH` с `reserved == nullptr` (обычная выгрузка) хуки снимаются; при завершении процесса (`reserved != nullptr`) очистка пропускается.

---

## 4. Конфигурация и добавление новых гайдов

### Формат `UnitGuides.ini`

Файл лежит рядом с `UnitGuides.dll` (в корне игры). Кодировка — UTF-8 (можно с BOM) или UTF-16LE с BOM.

```ini
[General]
Enabled=yes            ; yes/true/on/1 или no/false/off/0
GuideKey=Alt           ; A-Z, 0-9, F1..F12, Alt, LAlt, RAlt, Space, Tab, Escape, Enter или 0x12
MessageTimeout=300     ; время жизни подсказки в тиках игры (15 тиков = 1 секунда)

[Guides]
; UnitTypeID=GuideSection
E1=GI

[GI]
Title=GI
Text=Дешёвая пехота. Строится в казарме.\nХорошо работает против пехоты и легкой техники.\nНажмите Alt, чтобы закрыть гайд.
Gif=guides\gi.gif
```

- `[Guides]` — соответствие ID типа из `rulesmd.ini` (секция юнита, например `E1`, `MTNK`) и имени секции гайда.
- `Title` — заголовок окна (если пусто, берётся ID типа).
- `Text` — описание; `\n` превращается в перенос строки, длинный текст автоматически переносится по словам (`DT_WORDBREAK`).
- `Gif` — путь к GIF относительно папки с DLL (или абсолютный). Если файла нет/битый — окно рисуется без картинки, в лог пишется причина.
- `GuideKey` читается один раз при старте. `Alt` — системная клавиша, поэтому дополнительно опрашивается через `GetAsyncKeyState(VK_MENU/VK_LMENU/VK_RMENU)` с edge-детектом в `GuideOnRenderTick` (работает и до паузы, и на паузе). Для `Alt` в подсказках выводится `Alt`.

### Как добавить гайд для нового юнита

1. Найдите ID типа юнита в `rulesmd.ini` (имя секции, например `MTNK` для Grizzly).
2. В `UnitGuides.ini` добавьте строку в `[Guides]`:
   ```ini
   MTNK=GRIZZLY
   ```
3. Добавьте секцию гайда:
   ```ini
   [GRIZZLY]
   Title=Grizzly Battle Tank
   Text=Основной танк союзников.\nХорош против техники и пехоты.\nНажмите Alt, чтобы закрыть гайд.
   Gif=guides\grizzly.gif
   ```
4. Положите GIF в `guides\` рядом с DLL (или укажите свой путь в `Gif=`).
5. Перезапустите игру (конфиг читается при старте). Пересборка DLL не нужна, если вы не меняли код.

### Требования к GIF

- Формат: анимированный GIF87a/GIF89a (WIC декодирует все кадры, учитывает смещение кадра, прозрачность, disposal 0/2/3 и задержку `/grctlext/Delay`; задержка < 20 мс поднимается до 100 мс).
- Рекомендуемый размер: **400×300 (4:3)** или **480×270 (16:9)**; ширина до ~700 px, высота до ~300–360 px.
- Окно: ширина 58% экрана, но не меньше 420 и не больше 720 px; GIF вписывается в ширину текста и в ~40% высоты экрана с сохранением пропорций. Уменьшение допускается, растягивание — нет (масштаб не больше 1:1).
- Прозрачные пиксели GIF подмешиваются к цвету панели `RGB(16, 20, 30)` при загрузке.
- Ограничения декодера: размеры до 4096 px, суммарный буфер кадров до 64 МБ. При ошибке окно рисуется без GIF, игра не падает.

### Загрузка GIF из `.mix`-архива

GIF можно хранить не только отдельным файлом, но и внутри `.mix`-архива игры. Плагин читает его через `CCFileClass` (адреса `0x004739F0` / `0x00473C50` / `0x00473D10` / `0x00473B10` / `0x00473C00` / `0x00473CE0` / `0x004019A0` в `gamemd.exe` 1.001), который сам ищет файл: сначала на диске, затем в смонтированных `.mix`-архивах.

Как положить GIF в микс:

1. Упакуйте файл с **плоским именем** без папки, например `GI.GIF` (имя из 8.3 или длинное — движку не важно, важен только CRC от строки в верхнем регистре).
2. Положите запись в `expandmd07.mix` (или любой `expandmdXX.mix`) — этот микс движок загружает автоматически при старте. Файл `yurisecho.mix` сам по себе движком не монтируется.
3. В `UnitGuides.ini` укажите то же имя: `Gif=GI.GIF`.

Почему нельзя передавать в `CCFileClass` абсолютный путь из `ResolvePath`: движок хеширует всю строку имени целиком (`MixFileClass::Offset` делает `strupr` и считает CRC32). Абсолютный путь `D:\Games\...\guides\gi.gif` даёт другой CRC, чем запись `GI.GIF` в миксе, и поиск не сработает. Поэтому в `Guide` хранятся два имени: исходное относительное (`gifName`) — для `.mix` и loose-файла рядом с игрой, и абсолютный путь (`gifPath`) — только как запасной вариант для файла на диске.

Порядок поиска при открытии гайда:

1. `CCFileClass(gifName)` — если файл есть на диске по относительному пути или в `.mix`; в лог пишется `source=mix/ccfile`.
2. Старый путь `CreateDecoderFromFilename(gifPath)` — если первый вариант не нашёл файл; в лог пишется `source=disk`.

Важно: регистр имени не важен (движок переводит строку в верхний регистр), но слэши (`\`), расширение и отсутствие/наличие папки должны совпадать с тем, как запись упакована в микс. Loose-файл с тем же относительным именем перекрывает запись в миксе — это удобно для локального теста. Читать GIF нужно только в `GuideOpen` на игровом потоке, когда все `expandmdXX.mix` уже смонтированы (не в `DllMain`).

### Сборка

```bat
UnitGuides\build.bat
```

Скрипт вызывает `vcvars32.bat`, конфигурирует CMake (Visual Studio 17 2022, Win32), собирает Release и копирует `UnitGuides.dll` и `UnitGuides.ini` в корень репозитория. После сборки DLL нужно скопировать в игровую папку рядом с `gamemd.exe` (и `UnitGuides.ini`, если меняли).

---

## 5. Ошибки, грабли и список «DON'T» (и почему)

### 5.1. `ccs=UTF-8` в `_wfopen` + узкий `fwrite`/`fflush` → fastfail `0xC0000409`

**Симптом.** Игра вылетает через ~1 мс после первых строк лога. В `syringe.log`: `Exception (Code: 0xC0000409 at ...)`, в `UnitGuides.log` — мусорные символы (UTF-8 байты, перекодированные как UTF-16), обрывается после `guide loaded`, нет `hook installed`.

**Причина.** Лог открывался как `_wfopen(path, L"a, ccs=UTF-8")`, а писался узкими `fwrite`/`fflush`. В таком режиме UCRT ожидает широкие функции; буфер потока оказывается в некорректном состоянии (`_base = NULL` при ненулевой длине), `fflush` вызывает `invalid_parameter`, и CRT делает `__fastfail` (`int 29h` в `__invoke_watson`).

**Как правильно.** Открывать лог в бинарном режиме и писать уже готовые UTF-8 байты:

```cpp
g_logFile = _wfopen(path.c_str(), L"ab");
```

### 5.2. `GetPrivateProfileIntW` для `Enabled=yes` → молча `0`

**Симптом.** В логе `config: enabled=0`, хотя в INI `Enabled=yes`. Заказы логируются, но гайд не открывается.

**Причина.** `GetPrivateProfileIntW` не понимает `yes`/`true` и возвращает `0` (а не значение по умолчанию).

**Как правильно.** Читать значение строкой и трактовать `yes/true/on/1` как включено, `no/false/off/0` — как выключено.

### 5.3. Слишком длинные сигнатуры функций `gamemd` → конфликт с `CnCNet-Spawner.dll`

**Симптом.** В логе `HouseClass::Begin_Production signature MISMATCH at 004FA350, hook skipped` и `Keyboard_Process signature MISMATCH at 0055DEE0, hook skipped`, хотя байты в exe на диске совпадают. Хуки `Render` и `Blit_Display` при этом ставятся.

**Причина.** `CnCNet-Spawner.dll` через Syringe хукает `0x004FA35D` (`+0xD`, размер 8) и `0x0055DEED` (`+0xD`, размер 5). Syringe заменяет байты с этих адресов переходами, поэтому `memcmp` по 15/18 байтам не совпадает.

**Как правильно.** Проверять только байты до чужих хуков — первые 13 байт (до `+0xD`). MinHook встаёт на начало функции, его трамплин выполняет оригинальные инструкции и доходит до хука CnCNet-Spawner.

### 5.4. `Fetch_Techno_Type` объявлена как `__cdecl` вместо `__fastcall`

**Симптом.** `Begin_Production raw` показывает корректные `self == player`, `session=5`, `rtti=16`, `id=0`, но в логе нет строки `order:` и не появляется подсказка. `Alt` ловится (`focus=1`), но `hint=0`.

**Причина.** В `gamemd` `Fetch_Techno_Type` (`0x0048DCD0`) — `__fastcall`: `type` в `ECX`, `id` в `EDX` (`lea eax,[ecx-1]`). При вызове через `__cdecl` аргументы уходят в стек, в регистрах мусор → функция возвращает `NULL` → `GetTechnoTypeId` возвращает пустую строку → `GuideOnOrder` молча выходит на `if (typeId.empty()) return;`.

**Как правильно.**

```cpp
typedef void* (__fastcall* FetchTechnoTypeFn)(int rttiType, int id);
```

### 5.5. `BitFont` / `Simple_Text_Print_Wide` и кириллица в английской сборке

**Симптом.** В окне гайда русские буквы рисуются красными квадратами-заглушками; латиница (`GI`, `Alt`) отображается нормально.

**Причина.** Встроенный `BitFont` английской сборки RA2/YR не содержит кириллических глифов.

**Как правильно.** Для кастомного UI рендерить текст один раз через Win32 GDI в 32-битный DIB (`CreateCompatibleDC` + `CreateDIBSection` + `CreateFontW` с `Segoe UI`, `DEFAULT_CHARSET`, `CLEARTYPE_QUALITY`), конвертировать в формат поверхности и кешировать. В `Blit_Display` только блитить готовый битмап панели. Заголовок, описание (`DT_WORDBREAK`) и нижняя подсказка рисуются один раз при открытии (и при смене разрешения), не на каждом кадре.

### 5.6. `Pause_Scenario()` вместо `Hold_Scenario(0)`

**Симптом.** Открытие гайда вызывает ESC-меню/останавливает звук или ведёт себя не как заморозка симуляции.

**Причина.** `Pause_Scenario()` — это пауза меню ESC. Для настоящей заморозки без меню используется счётчик `HoldCount` сценария.

**Как правильно.** При открытии — `Hold_Scenario(0)` (держать бессрочно), при закрытии — ровно один раз `Release_Scenario()`. Перед паузой очищать буфер клавиатуры (`Keyboard->Clear()`), чтобы отпускание клавиши не сработало повторно.

### 5.7. Попытка сделать фичу целиком на LuaAPI

**Почему не работает.** На паузе `CurrentFrame` не растёт и Lua-апдейт не тикает, поэтому Lua-скрипт не может ни отрисовать окно, ни обработать закрытие по хоткею во время паузы. Поэтому логика вынесена в нативный плагин с хуками рендера и клавиатуры.

### 5.8. Кириллица в `MessageListClass` (верхний чат/лог)

**Симптом.** Подсказка «Вы заказали ...» в игровом чате может отображаться квадратами в английской сборке.

**Причина.** `MessageListClass` тоже использует встроенный `BitFont` без кириллицы.

**Как правильно.** Либо использовать русифицированный шрифт игры, либо писать подсказку латиницей, либо рисовать подсказку отдельным GDI-рендером (как окно гайда). В текущей реализации текст подсказки в чате идёт через `FUN_00730A90` и зависит от шрифта игры.

### 5.9. Декодирование GIF на каждом кадре

**Симптом.** Просадки FPS/фризы при открытом окне, лишние аллокации.

**Как правильно.** Декодировать GIF через WIC один раз при открытии (`GifLoad`), все кадры сразу конвертировать в формат поверхности (16-bit hicolor / 32-bit BGRA) и хранить в памяти. В `Blit_Display` только выбирать кадр по `GetTickCount64() - openTimeMs` и копировать/масштабировать его. При закрытии освобождать буфер (`GifAnimation::Clear()`).

### 5.10. Прочие «DON'T»

- **Не вызывать `DSurface::Lock` без проверки на `NULL`**: в полноэкранном режиме без фокуса он возвращает `NULL`.
- **Не рисовать оверлей при закрытом гайде**: `OverlayDraw` вызывается только при `OverlayActive()`, иначе можно случайно испортить кадр (в т.ч. нижнюю панель).
- **Не забывать `Flag_To_Redraw(GS_REDRAW_ALL)`** после закрытия: оверлей рисовался поверх готового кадра, и без перерисовки его след останется на экране.
- **Не ставить хуки под loader lock**: `Bootstrap` выполняется в отдельном потоке, созданном из `DllMain`.
- **Не хардкодить `X` в текстах**: подсказки в чате и внизу окна берут имя клавиши из `g_cfg.keyName`; в `[GI] Text` пример текста тоже нужно обновлять вручную при смене клавиши.
- **Не забывать `gdi32` в линковке** при использовании GDI-функций.

---

## 6. Чек-лист диагностики

Если плагин не работает в новом окружении, идите по цепочке сверху вниз.

1. **`syringe.log`**
   - В `arguments = ...` есть `-i=UnitGuides.dll`?
   - Есть `Searching for DLLs matching "UnitGuides.dll"...` и `Recognized DLL: "UnitGuides.dll"`?
   - Нет ли `Exception` с кодом, отличным от штатного `0x406D1388` (имя потока)?
   - Процесс завершился с `exit code 0`?
2. **`UnitGuides.log`** (рядом с DLL)
   - `bootstrap start` и `bootstrap done` есть?
   - `config: enabled=1 key=Alt (vk=0x12)`?
   - `guide loaded: type=E1 section=[GI] ...` и `guides loaded: 1`?
   - `hook installed:` для всех четырёх хуков: `HouseClass::Begin_Production`, `Keyboard_Process`, `GScreenClass::Render`, `GScreenClass::Blit_Display`?
   - Если `signature MISMATCH` — проверьте, не появились ли новые хуки других DLL внутри первых 13 байт функций (см. 5.3).
3. **Заказ юнита**
   - После заказа GI в логе должна быть строка `order: type=E1 id=0 guide=[GI] hint shown` (или `order: type=... (no guide)` для юнита без гайда).
   - Если строки нет — проверьте, что заказ идёт через `HouseClass::Begin_Production`, и что `Fetch_Techno_Type` вызывается как `__fastcall` (см. 5.4).
   - В чате должна появиться подсказка «Вы заказали GI, нажмите Alt для гайда».
4. **Нажатие хоткея**
   - `guide opened: E1 (hotkey), hold=1, gifFrames=N` — окно открылось, пауза взята.
   - `gif: loaded ... frames` — GIF декодирован; при ошибке `gif: file not found` / `cannot decode` окно всё равно откроется без картинки.
   - `surface format: bpp=2 shifts ...` — формат поверхности определён.
5. **Закрытие**
   - `guide closed (hotkey), hold=0, gifFreed=1` — пауза снята, буфер GIF освобождён.
6. **Если окно не появилось, а `guide opened` есть**
   - Проверьте, что `GScreenClass::Blit_Display` захукан и `OverlayActive()` возвращает true.
   - Проверьте формат поверхности (`bpp=2` или `4`) и что `DSurface::Lock` не возвращает `NULL`.
   - Проверьте, что `GameInFocus` не мешает опросу клавиши (в логе `Alt` должен ловиться и через `Keyboard_Process`, и через `GuideOnRenderTick`).

---

## Приложение: быстрый справочник команд

```bat
:: Сборка DLL (x86 Release) и копирование в корень репозитория
UnitGuides\build.bat

:: Проверка экспорта и зависимостей
objdump -p UnitGuides.dll | findstr /i "DLL Name"
```

Файлы, которые нужно синхронизировать с игровой папкой (`D:\Games\Red Alert 2 LuaAPI\`):

- `UnitGuides.dll`
- `UnitGuides.ini`
- `guides\*.gif`

Конфиги лаунчера, куда прописывается `-i=UnitGuides.dll`:

- `Resources\ClientDefinitions.ini` → `ExtraCommandLineParams`
- `client-package\Resources\ClientDefinitions.ini` → `ExtraCommandLineParams` (источник для `deploy-client.ps1`)
- `launcher_config.json` → `SyringeArgs`
