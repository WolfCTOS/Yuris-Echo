# Per-faction airfields and GAAGUN gun turret

Дата: 2026-12-09.
Цель: не повторять расследование. Ниже только проверенные в игре факты.
Все шаги выполнялись скриптами в `scripts/` против локальной установки игры
(`D:\Games\Red Alert 2 LuaAPI`); модели SHP берутся read-only из локального
`expandmd07.mix` (его держит XCC Mixer — не записывать, пока он открыт).

Кредиты авторов моделей обязательны:
- GAAIRC 5x3 и GAAGUN — ремейк Quantum Ghost (в шапке пака: credit required);
- NAAIRC — оригинал xuetianyi, 3D-ремейк Quantum Ghost (credit required;
  в исходном паке также «без коммерческого использования и баттл-платформ»);
- YAAIRF — Made By Quantum Ghost (credit required).

---

## 1. Итог (проверено в игре владельцем по каждой стороне)

| Сторона | Здание | Модель | Истребитель |
|---|---|---|---|
| Альянс | `[GAAIRC]` | QuantumGhost 5x3 (`GGAIRC*`) | ORCA/BEAG как раньше |
| Американцы | `[AMRADR]` | тот же GGAIRC-арт | как раньше |
| Советы | `[NAAIRC]` | xuetianyi/QG 3x3 (`NGAIRC*`) | новый `[BMIG]` (клон BPLN) |
| Юрий | `[YAAIRF]` | QuantumGhost 3x4 (`YGAIRF*`) | — (как было) |
| Европейцы | `[GAAGUN]` | QuantumGhost турель 1x1 (`GGAGUN*`) | 120mm пушка (см. §5) |

До этой работы все три стороны строили общий `[GAAIRC]` с альянским
названием и моделью, а Советы вообще не видели аэродрома в сайдбаре (см. §3).

Порядок скриптов (каждый идемпотентен, есть `--dry-run`):

```
python -m pip install --target C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix ra2mix
$env:PYTHONPATH="C:\Users\cynet\AppData\Local\Temp\opencode\ra2mix"
python scripts\replace_gairc_art.py          # GGAIRC 5x3: арт + loose + AircraftDockingDir
python scripts\fix_gairc_prerequisite.py     # GAAIRC: GAREFN,GACNST -> PROC
python scripts\add_bmig_fighter.py           # BMIG: клон BPLN, производимый МиГ Советов
python scripts\add_naairc_building.py        # NAAIRC: советское здание + CSF + cameo
python scripts\fix_naairc_docks_icon.py      # NAAIRC: 4 дока + иконка без белого фона
python scripts\add_gaagun_building.py        # GAAGUN: турель европейцев (клон GAPILL)
python scripts\fix_gaagun_turret_weapon.py   # GAAGUN: Turret=yes + 120mm вместо Vulcan2
python scripts\add_yaairf_building.py        # YAAIRF: здание Юрия + cameo рендер из SHP
python scripts\raise_mcvfb_icon.py           # MCVFB иконки над CY: -180 -> -200
```

Бэкапы каждого шага — `_backup_gairc_20261209\*.before-*` в папке игры.
INI-близнецы (`artmd.ini`/`ART_CNCNET.INI`, `rulesmd.ini`/`RULES_CNCNET.INI`)
скрипты держат байт-в-байт одинаковыми: spawner перезаписывает один другим
при CnCNet-запуске, правка только одного файла в игре не сработает.

---

## 2. GAAIRC 5x3 (`replace_gairc_art.py`)

Арт `[GAAIRC]` заменён на QuantumGhost-набор из заметки автора
(`Image=GGAIRC`, `Foundation=5x3`, DockingOffset ±400, `Buildup=GGAIRCMK`,
ActiveAnim A/B без Damaged-вариантов, `ActiveAnimThree` убран — файла `_C`
у модели нет) + в rules добавлены `AircraftDockingDir0..3=224,160,32,96`
из чата к паку. Loose `ggairc*.shp` в корень — байт-в-байт из микса
(в этой установке часть SHP-путей движок берёт из loose, см. MCVF-фикс).
`[AMRADR]` использует тот же арт через `Image=GAAIRC` в rules — американцы
получили ту же модель 5x3, это следствие замены, а не отдельная правка.

## 3. Пререквизит аэродрома (`fix_gairc_prerequisite.py`) — корень «у Советов нет аэродрома»

`[GAAIRC] Prerequisite=GAREFN,GACNST` — литеральные теги Альянса (та же
строка есть в стоковом Westwood rules). Категории пререквизитов заданы
в `[General]` (`PrerequisiteProc=GAREFN,NAREFN,YAREFN` и т.д.),
категории для CC там нет. В этой сборке (CnCNet rules + Phobos/Yuri's Echo)
эквивалентность CC не срабатывает: Советы (`NAREFN/NACNST`) и Юрий
(`YAREFN/YACNST`) условие не выполняли и аэродрома не видели, хотя
`Owner=` их включал. Фикс: `Prerequisite=PROC` в `[GAAIRC]` и `[AMRADR]` —
любой реф стороны удовлетворяет PROC, а CC пререквизит избыточен
(реф сам требует CC).

## 4. BMIG и советские/юринские аэродромы (`add_bmig_fighter.py`, `add_naairc_building.py`, `add_yaairf_building.py`)

- «Истребители Бориса» — это `[BPLN]` Soviet MiG (`[BORIS] AirstrikeTeamType=BPLN`,
  «MIGs called in by Boris»). BPLN — spawned-only пролётный юнита
  (`Spawned=yes, Landable=no, TechLevel=-1`), производимым истребителем он
  стать не может без нового типа. `[BMIG]` — клон BPLN с правками по образцу
  производимого ORCA: `Prerequisite=RADAR`, `TechLevel=3`, `Cost=1200`,
  `Landable=yes`, `Dock=GAAIRC,AMRADR` (+NAAIRC позже), `AirportBound=yes`,
  `Owner=Russians,Confederation,Africans,Arabs` (советские дома), регистрация `13=BMIG` в конце
  `[AircraftTypes]` и дописан в `[General] PadAircraft` (без этого
  AirportBound-производство встаёт на 40% — ModEnc). Иконка — loose
  `bmigicon.shp` (копия `bplnicon.shp` из `cameomd.mix`). Оригинальный BPLN
  не тронут: Борис вызывает свои МиГи как раньше.
- `[NAAIRC]` (Советы): клон GAAIRC с `Prerequisite=NAREFN,NACNST`,
  `Owner=Russian...`, арт автора дословно (3x3, 2 дока), регистрация
  `407=NAAIRC`, анимации `1078-1081`, добавлен в `PrerequisiteRadar`.
  Из `[GAAIRC] Owner=` убраны советские дома, из `[BMIG] Dock=` добавлен NAAIRC.
  Позже (`fix_naairc_docks_icon.py`): доков стало 4 (`DockingOffset2/3` по углам
  плиты, `NumberOfDocks=4`, Dir2/3=32/96) — автор давал только 2 offset.
- `[YAAIRF]` (Юрий): аналогично, клон с `Owner=YuriCountry`,
  `Prerequisite=YACNST,PROC` (паттерн `[NAPSIS]`; у Юрия YAREFN как литеральный
  пререквизит не используется — см. комментарий в стоке), `AIBasePlanningSide=2`,
  регистрации `409=YAAIRF`, `1083=YAAIRF_A`. Из GAAIRC убран YuriCountry.
  Иконки автора (0065.png) на диске не оказалось, а `cameo.png` в миксe на тот
  момент принадлежал GAAGUN — поэтому YAAIRF-cameo отрендерена из самих SHP
  (главный кадр + плита в canvas-координатах, палитра `uniturb.pal`).
- Имена зданий в CSF: `Name:NAAIRC="Soviet Airfield"`, `Name:YAAIRF="Yuri Airfield"`
  дописаны в `ra2md.csf` аппендом блока с инкрементом обоих счётчиков заголовка
  (проверено парсером: blocks==strings==header, конец последнего блока == EOF
  до и после). Альтернатива «переиспользовать чужой лейбл» хуже: риск переименовать
  чужое здание на картах. Бэкап CSF обязателен: битый CSF = FATAL String Manager.

## 5. GAAGUN (`add_gaagun_building.py`, `fix_gaagun_turret_weapon.py`)

Новое здание турели 1x1 только для европейцев (`Owner=British,French,Germans`).
Статы клонированы с `[GAPILL]` (TL1, 500$, Vulcan2, `Prerequisite=BARRACKS,GACNST`),
арт и TurretAnim-ключи — дословно из заметки автора. Регистрации `408=GAAGUN`,
`1082=GAAGUNTUR`. CameoPCX добавлен от себя (в заметке его нет) —
без него иконки в сайдбаре не было бы; конвертация как у NAAIRC
(кроп прозрачности, чёрный фон, 60x48).

Два дефекта выявились только в игре:

1. **Башня не видна.** В клоне GAPILL осталась закомментированная
   `;Turret=yes` — у рабочих турелей (`GTGCAN`, `YAGGUN`) она активна.
   Без `Turret=yes` движок SHP-турель не рисует и не вращает.
2. **«Пиф-пиф» вместо пушки.** `Vulcan2` — скорострельный миниган от GAPILL.
   Заменён на существующий `[120mm]` (Damage=90, ROF=65, Range=5.75,
   `Report=RhinoTankAttack`) + `ElitePrimary=120mmE`. Новых оружий не изобретали.

Открытый вопрос баланса: статы GAPILL (500$/TL1) с 120мм пушкой — турель
сильна за свои деньги; цена/тир при желании крутятся одной цифрой в `[GAAGUN]`.

## 6. Иконки над развёрнутыми MCV (`raise_mcvfb_icon.py`)

Поднята только плавающая иконка над развёрнутым CY: `[MCVF1B/2B/3B]
YDrawOffset=-180 -> -200`. Неразвёрнутые MCV (`[MCVF*]`, -140) и нижний
логотип у основания (`[MCVB*]`, живёт только frame_y в SHP) не тронуты —
одни и те же `1-/2-/3-.shp` обслуживают все три роли, поэтому подъём
нижнего логотипа без компенсирующих правок утянул бы остальные
(подробно — `docs/MCVF-LOGO-FIX.md` в папке игры, Don't №3-5).
Правила для attach-иконок: работает только art `YDrawOffset`,
rules `Animation.DrawOffset` на высоту не влияет.

---

## Don't:

1. **Don't писать в `expandmd07.mix`, пока его держит XCC Mixer**
   (проверять `psutil … open_files()`; XCC держал микс целыми сессиями).
   Все скрипты читают микс read-only и кладут loose-копии в корень;
   loose и микс при этом обязаны совпадать по арту — расхождение
   фиксится только после закрытия XCC.
2. **Don't верить имени файла как указателю фракции/стороны.**
   Plain `bkgdlg.shp` в expandmd07 оказался советским артом;
   декодируй SHP в PNG и смотри картинку (см. PAUSE-MENU-REPLACEMENT.md).
3. **Don't делать общий пререквизит литеральными тегами одной стороны**
   (`GAREFN,GACNST` для всех). Для общих зданий — категория (`PROC`);
   категории для CC в `[General]` нет. Для дом-специфичных зданий наоборот
   литералы (`NAREFN,NACNST`) — это и есть фильтр сайдбара по домам
   (паттерн NARADR/NAPSIS: Owner там у всех, доступ даёт пререквизит).
4. **Don't клонировать spawned-юнита в производимые без правок минимума:**
   `Spawned`/`Selectable`/`Landable`/`TechLevel`/`Dock`/`AirportBound`,
   регистрация в `[AircraftTypes]` в конец списка (сдвиг индексов ломает
   триггеры — комментарий в самом rules), запись в `[General] PadAircraft`,
   иконка `*icon.shp` loose (иначе пустой слот в сайдбаре).
5. **Don't забывать близнецов:** `artmd.ini`/`ART_CNCNET.INI` и
   `rulesmd.ini`/`RULES_CNCNET.INI` обязаны оставаться байт-в-байт
   одинаковыми — spawner при CnCNet-запуске перезаписывает один файл другим.
   Скрипты это проверяют ассертом до правки.
6. **Don't дописывать CSF наугад.** Сначала парсером сверить инварианты
   (счётчики заголовка == число блоков == число строк, последний блок
   кончается ровно в EOF), бэкап обязателен, после аппенда — перепарс.
   Битый CSF = FATAL String Manager при старте игры.
7. **Don't включать башню без `Turret=yes`.** Закомментированная строка
   от донора-клона — тихий дефект: здание есть, башни нет, ошибок нет.
   Сверять с рабочими турелями (`GTGCAN`/`YAGGUN`), а не с донором.
8. **Don't заменять оружие «по звуку похоже» через Vulcan-семейство.**
   Для одиночного тяжёлого выстрела брать существующее `[120mm]`
   (+`[120mmE]` на элиту) — новое оружие = новый баланс и новые звуки/проектайлы.
9. **Don't конвертировать cameo через `convert("RGB")` с прозрачного PNG:**
   прозрачность станет белой (иконка на белом в сайдбаре). Правильно:
   кроп по альфе → композит на чёрный → паддинг → fit 60x48 → PCX.
   И не забывать, что `cameo.png` в миксe в каждый момент принадлежит
   только последней загруженной модели — рендер из SHP надёжнее, когда
   авторской иконки на диске нет.
10. **Don't пушить в репозиторий игровые INI/CSF-снапшоты.** Они отстают
    от игровой установки на массу несвязанной мод-работы; источником правды
    являются скрипты (детерминированно пересобирают INI из локальной установки
    и `expandmd07.mix`), а не копия файлов. Бинарный `cncnet.mix` и сам
    `expandmd07.mix` в репозиторий не кладутся по той же причине.
11. **Don't запускать скрипты поверх чужих незакоммиченных правок.**
    Все скрипты: инвариант близнецов до правки, бэкап в
    `_backup_gairc_20261209\*.before-<шаг>`, идемпотентность по содержимому
    (не по sha: CnCNet-обновления законно меняют стоковые sha).

## 7. Файлы и откат

- Скрипты: `scripts/replace_gairc_art.py`, `fix_gairc_prerequisite.py`,
  `add_bmig_fighter.py`, `add_naairc_building.py`, `fix_naairc_docks_icon.py`,
  `add_gaagun_building.py`, `fix_gaagun_turret_weapon.py`,
  `add_yaairf_building.py`, `raise_mcvfb_icon.py` (все с `--dry-run`).
- Loose в корне игры после всех шагов: `ggairc*.shp`, `ngairc*.shp`,
  `ygairf*.shp`, `ggagun*.shp`, `naairc.pcx`, `yaairf.pcx`, `ggagun.pcx`,
  `bmigicon.shp` + более ранние паузы (`bkgdlgy*` и т.д. — см. PAUSE-MENU-REPLACEMENT.md).
- Откат любого шага: вернуть соответствующий `*.before-<шаг>` из
  `_backup_gairc_20261209\` (INI/CSF/smart_ai) и удалить его loose-файлы.
- В репозиторий этим коммитом пушатся только этот документ и скрипты
  (см. Don't №10); `expandmd07.mix` с моделями — локальный файл установки,
  без него скрипты честно упадут с «missing in expandmd07.mix».
