# Troubleshooting: WAE failed to open Bay of Pigs — CSF crash, invisible .mmx, and $Include load hang

- **Date:** 2026-12-15
- **Status:** all three issues reproduced, root causes found, fixes verified by launching the editor. Only local WAE config files were changed (`Map Editor\` is gitignored); game and repository files were not modified.
- **Affected:** World-Altering Editor (WAE) 1.9.8 (`Map Editor\WAE\`), map `Maps\Custom\BayOPigs.mmx`, RA2/YR installs with Russian MIX files (`language.mix`/`langmd.mix`, `RA2MD.INI [Options] Translation=ru`) and CnCNet twins `ART_CNCNET.INI`/`RULES_CNCNET.INI`.
- **Verified on:** WAE 1.9.8.0, local `rulesmd.ini`/`artmd.ini` (Yuri's Echo).

## Коротко

| Симптом | Причина | Фикс |
|---|---|---|
| Краш `CSF file not found: stringtable00.csf` при открытии **любой** карты | WAE требует все 4 таблицы из `[StringTables]`, а `stringtable00/01.csf` (Ares-таблицы, не ритейл) в установке отсутствуют | Закомментировать строки 2–3 в `Config\Default\FileManagerConfig.ini` (или положить настоящие файлы в корень игры) |
| `BayOPigs.mmx` не видна в списке карт | Браузер WAE хардкодом показывает только `.map`, `.mpr`, `.yrm` | Вбивать полный путь (`Maps\Custom\BayOPigs.mmx`) или переименовать копию в `.mpr` |
| Загрузка карты висит >280 с, окно «Не отвечает» | `artmd.ini` содержит `[$Include] 0=art_cncnet.ini`, а `ART_CNCNET.INI` — байт-в-байт тот же файл с тем же include: самоподключение | `EnableIniInclude=false` в `Config\Default\Constants.ini` |

Сама карта при этом исправна: `.mmx` — тот же зашифрованный Blowfish-контейнер, что у `.yro`/`.mpr`/`.yrm` (заголовок `00 00 03 00`), и загрузчик WAE читает его по содержимому. Все три бага — про окружение, а не про Bay of Pigs.

## 1. Краш: CSF file not found: stringtable00.csf

Стек (`Map Editor\WAE\except.txt`):

```text
Message: CSF file not found: stringtable00.csf
   at MapEditorLibrary.CCEngine.CCFileManager.LoadStringTable(String name) ... CCFileManager.cs:line 220
   at MapEditorLibrary.Misc.INIExtension.DoForEveryValueInSection(...)
   at MapEditorLibrary.CCEngine.CCFileManager.ReadConfig() ... CCFileManager.cs:line 36
   at TSMapEditor.UI.Windows.MainMenuWindows.MapSetup.InitializeMap(...) ... MapSetup.cs:line 53
   at TSMapEditor.UI.MainMenu.LoadMap(String mapPath) ... MainMenu.cs:line 594
```

`ReadConfig()` перебирает `[StringTables]` из `Config\Default\FileManagerConfig.ini`, а `LoadStringTable()` бросает `FileNotFoundException`, если файл не найден ни loose в search-директориях (`Environment.CurrentDirectory`, корень игры, `Map Editor\`), ни в записях загруженных MIX. Происходит это в начале `InitializeMap` — **до разбора файла карты**, поэтому упало бы на любой карте и на «New Map».

Что в конфиге и что нашлось:

```ini
[StringTables]
0=ra2.csf
1=ra2md.csf
2=stringtable00.csf
3=stringtable01.csf
```

- `ra2.csf` и `ra2md.csf` нашлись в MIX (WAE дошёл до третье таблицы; `ra2md.csf` лежит в `langmd.mix`, MIX ID `BD835079`, проверено извлечением).
- `stringtable00.csf`–`stringtable99.csf` — **не ритейл**: дополнительные таблицы Ares («In addition to ra2md.csf, the game will now load stringtable00.csf through stringtable99.csf», документация Ares). Их поставляет CnCNet/Ares-дистрибутив loose-файлами в корень игры. В этой установке их нет: ни одного `*.csf` в дереве игры, и в `langmd.mix`/`expandmd01.mix` их ID (`5269CA1C`/`9EC3CA82`) отсутствуют.

Следствие: починив только `stringtable00.csf`, следующим падает `stringtable01.csf`.

Фикс (применён, локальный конфиг WAE):

```ini
[StringTables]
0=ra2.csf
1=ra2md.csf
;2=stringtable00.csf
;3=stringtable01.csf
```

Альтернатива без правки конфига: положить настоящие `stringtable00.csf` и `stringtable01.csf` от CnCNet/Ares в корень игры. Тогда в редакторе появятся Ares/Phobos-строки; для ритейл-карты они не нужны.

Проверка: с закомментированными строками (и отдельно с временными валидными заглушками) `InitializeMap` проходит, редактор доходит до загрузки графики карты, новый `except.txt` не появляется.

## 2. BayOPigs.mmx не видна в браузере карт

`FileBrowserListBox.ListFiles()` (`src/TSMapEditor/UI/Controls/FileBrowserListBox.cs`) показывает только три расширения, захардкоженные в коде:

```csharp
if (!extension.Equals(".map") && !extension.Equals(".mpr") && !extension.Equals(".yrm"))
    continue;
```

Тот же набор — в `OpenFileDialogFilter` (`Config\Default\Constants.ini:71`) для кнопки Browse. Поиск по всему исходнику WAE показал: литералы расширений `.mmx/.yro/.mpr/.yrm` встречаются **только** в этом фильтре; загрузчик расширение не проверяет (`MapSetup.InitializeMap` открывает карту через `IniFileEx` по содержимому).

Что делать:

1. В поле «Path of the map file» вбить `Maps\Custom\BayOPigs.mmx` → **Load** (поле не фильтруется, проверяется только существование файла).
2. **Browse…** → в диалоге выбрать фильтр **All files** → выбрать `.mmx`.
3. Переименовать **копию** в `BayOPigs.mpr` — появится в списке, формат тот же.
4. Запуск с аргументом: `WorldAlteringEditor.exe "D:\Games\Red Alert 2 LuaAPI\Maps\Custom\BayOPigs.mmx"` — `MainMenu.Initialize` сама подхватывает `args[0]`.

Постоянного фикса для списка нет: фильтр зашит в бинарь, `Constants.ini` правит только диалог Browse.

Сохранять результат лучше как `.map`: Save As без расширения сам дописывает `.map`, а кастомные карты для CnCNet/игры — именно `.map` (см. `Maps\Custom\Custom maps.txt`). Исходный `.mmx` не перезаписывать.

## 3. Зависание на загрузке («Не отвечает», >280 с)

Окно «Не отвечает» само по себе нормально: WAE грузит карту синхронно на главном потоке (`LoadMap → InitializeMap → LoadTheaterGraphics`), сообщения Windows в это время не обрабатываются. Аномалия — длительность.

### Причина: самоподключающийся [$Include]

В `artmd.ini:721`:

```ini
[$Include]
0=art_cncnet.ini
```

`ART_CNCNET.INI` в этой установке — байт-в-байт копия `artmd.ini` (SHA-256 обоих `00C99F6E054EC5F8F4D630491D6EFDECF4FEB694C40C57BD54DC872606E5CEFC`, близнецы из restore kit репозитория), и внутри него тот же `[$Include]`. Обработка include в shipped WAE (`IniFileEx.Include()`) не имеет защиты от циклов, поэтому загрузка арта превращается в тысячи повторных парсингов/мержей одного файла.

Замеры (`MapEditorLog.log`, карта Bay of Pigs, WAE запущен с путём карты аргументом):

| Конфигурация | Результат |
|---|---|
| Как было (`ART_CNCNET.INI` на месте, include включён) | 4856 строк `INI file art_cncnet.ini found from …` за одну загрузку; >280 с при ~100% одного ядра (CPU 222 с к 281-й секунде); текстуры карты не начали грузиться |
| `ART_CNCNET.INI` временно убран (тест, файл возвращён) | Полная загрузка за <15 с: `Finished loading tile textures`, `Post-load map checkup complete`, idle после |
| Фикс ниже, `ART_CNCNET.INI` на месте | Полная загрузка за <11 с, 0 строк `art_cncnet…`, дальше idle рендера |

Фикс (применён, `Config\Default\Constants.ini:74`):

```ini
; Should the editor consider Ares [#include] or Phobos [$Include] section?
EnableIniInclude=false
```

Побочные эффекты только для редактора: WAE перестаёт подмешивать секции `#include`/`$Include` из INI. В этой установке в `rulesmd.ini` include нет, арт-include добавлял копию самого `artmd.ini`, а `EnableIniInheritance` (`$Inherits`) не затронут. Бэкап-вариант без конфига — переименовать `ART_CNCNET.INI` на время работы в WAE; не применён, чтобы не ломать CnCNet-близнецов и не трогать трекающийся `artmd.ini` (в рабочем дереве у него свои незакоммиченные правки). Откат фикса — вернуть `EnableIniInclude=true` (лаг вернётся).

## Итоговое состояние

- `Map Editor\WAE\Config\Default\FileManagerConfig.ini`: строки 2–3 `[StringTables]` закомментированы.
- `Map Editor\WAE\Config\Default\Constants.ini`: `EnableIniInclude=false`.
- Файлы игры (`artmd.ini`, `ART_CNCNET.INI`, `rulesmd.ini`, карта) не изменялись; обе правки — в gitignored локальном конфиге WAE.
- Bay of Pigs открывается через ручной путь `Maps\Custom\BayOPigs.mmx` за ~10–15 с.

В успешных логах загрузки есть посторонние предупреждения (`Unable to find TileSet "Cliff Set"…`, `Invalid impassable overlay type IMOV`) — к трём багам выше отношения не имеют, это отдельное содержимое конфигов/карты.

## Источники

- Исходники WAE (CnCNet/WorldAlteringEditor): `CCFileManager.cs` (`ReadConfig`/`LoadStringTable`/`LoadFile`), `UI/Controls/FileBrowserListBox.cs` (фильтр расширений), `MapEditorLibrary/Extensions/IniFileEx.cs` (`Include()` без защиты от циклов), `UI/Windows/MainMenuWindows/MapSetup.cs` + `UI/MainMenu.cs` (порядок загрузки, `args[0]`), `UI/UIManager.cs` (`StartMCPServer` — маркер конца загрузки в логе).
- Ares, «String Table Enhancements»: загрузка `stringtable00.csf`–`stringtable99.csf` в дополнение к `ra2md.csf` — https://ares-developers.github.io/Ares-docs/new/misc/stringtableenhancements.html
- Локальные логи: `Map Editor\WAE\except.txt`, `Map Editor\WAE\MapEditorLog.log`.
