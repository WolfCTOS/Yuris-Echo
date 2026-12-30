# Мгновенное поражение ИИ в скирмише: конфликт `Name=` и ID страны в `Owner=`

- **Статус:** причина найдена, фикс проверен (30.12.2026)
- **Симптом:** матч начинается и сразу заканчивается победой; у ИИ нет базы и юнитов
- **Файлы:** `rulesmd.ini`, `RULES_CNCNET.INI`
- **Проверено на:** Ares 3.0p1, Phobos 0.4.0.2, `CnCNet-Spawner.dll` 0.0.0.17 (regular), карта `[2] A Hill Between`

## Коротко

В `rulesmd.ini` у страны `[Americans]` стояло `Name=Alliance`. Движок при разборе
`Owner=` ищет имя страны по полю `Name=` раньше, чем по ID. Поэтому слово
`Alliance` в строках `Owner=...Alliance` превращалось в бит страны `Americans`,
а страна `Alliance` не получала ни одного типа юнита. Генерация стартовых
юнитов для дома 0 (`Alliance`) возвращала `false`, и цикл обрывался до дома ИИ:
у ИИ не появлялось ни базы, ни юнитов, и движок объявлял его побеждённым на
кадре 1.

Фикс: вернуть `[Americans]` не пересекающееся с ID имя (`Name=America`).

## Симптом в логах

`debug/debug.log` (падение):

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

В рабочем логе (28.12.2026 20:44) было иначе:

```text
Unit cost of 500 derived from 2 units totalling 1000 credits.
Finished unit generation. Random number is 61443
```

Ключ: после `Unit cost of ...` не появлялась строка `Finished unit generation`.
Значит, цикл генерации стартовых юнитов прерывался досрочно.

## Что проверяли и что отпало

- **LuaAPI-моды** (`smart_ai`, `start_logger` и т.д.) — отключены, баг остался.
- **VentureCore.dll / YurisEchoplacement** — без DLL баг воспроизводится.
- **Версия spawner DLL** (regular 0.0.0.17, hardened 0.0.0.18, CnCNetYR) — не при чём.
- **Старые правила из git HEAD** — баг воспроизводится.
- **`spawn.ini`, `[SpawnLocations]`, карта, страна ИИ, сложность** — баг на всех картах
  и всех странах ИИ.
- **Прямой запуск без клиента** (`Syringe.exe -SPAWN ... gamemd-spawn.exe`) —
  баг воспроизводится, значит клиент и лаунчер не виноваты.

Предыдущая версия документа (`TROUBLESHOOTING-INSTANT-WIN-NO-AI-BASE.md`)
называла причиной сборку spawner DLL. Это неверно: замена DLL помогала
случайно (меняла набор стран/правил), а не лечила причину.

## Как нашли причину

1. **Лог.** Нет `Finished unit generation` → выход из функции `0x5d6d80`
   (`gamemd-spawn.exe`) раньше времени.
2. **Дизассемблер.** В цикле по домам вызываются виртуальные методы
   `MPGameModeClass` из `vtable`: `+0xc8` (`SpawnBaseUnits`, `0x5d7030`) и
   `+0xcc` (`GenerateStartingUnits`, `0x5d70f0`). Если любой вернул `false` —
   `je 0x5d701b` и ранний `ret 0` без лога.
3. **Патч-проверка.** Временно (на копии exe) заменили `je` на NOP:
   - пропуск проверки `SpawnBaseUnits` — баг остался;
   - пропуск проверки `GenerateStartingUnits` — появилась строка
     `Finished unit generation`, мгновенного поражения нет.
   Значит, виновата `GenerateStartingUnits`.
4. **Внутри `GenerateStartingUnits`** единственный путь к `false` — оба списка
   кандидатов пусты. Критерии отбора типа юнита:
   `AllowedToStartInMultiplayer`, бит страны в `Owner=`-маске,
   `TechLevel` и исключение `BaseUnit`.
5. **Замер в рантайме.** Небольшим стабом в свободном месте `.text` залогировали
   для дома 0 (`Alliance`, бит страны `1 << 1 = 2`): из 157 типов 19 проходят
   `AllowedToStartInMultiplayer`, но **0** имеют бит `Alliance` в маске владельцев.
6. **Парсер `Owner=`.** Функция `0x4750d0` режет значение по запятым и для
   каждого токена вызывает `0x48deb0` → `HouseTypeClass::FindIndexOfName`
   (`0x5117d0`). Та сравнивает токен с полем `Name=` (`+0x64`) и полем ID
   (`+0x24`) **в этом порядке** и возвращает индекс первого совпадения.
7. **Причина.** В `[Americans]` стояло `Name=Alliance` (переименование по лору).
   Токен `Alliance` совпадал с `Name=` у `[Americans]` (индекс 0) раньше, чем с ID
   у `[Alliance]` (индекс 1). Бит страны `Alliance` не выставлялся никогда.
8. **Почему падал весь матч.** Цикл по домам идёт с дома 0. Дом 0 — человек
   (`Alliance`). Его `GenerateStartingUnits` возвращает `false`, и цикл
   обрывается до дома 1 (ИИ). У ИИ нет ни MCV, ни юнитов → `MPlayer_Defeated`
   на кадре 1.

## Исправление

В `rulesmd.ini` и `RULES_CNCNET.INI`:

```ini
[Americans]
UIName=Name:Americans
Name=America
```

`Name=` не показывается в списке стран (там используется `UIName=` из CSF),
поэтому на интерфейс фикс не влияет.

## Проверка

Прямой запуск `gamemd-spawn.exe` после правки:

```text
Unit cost of 743 derived from 7 units totalling 5200 credits.
Finished unit generation. Random number is 50458
```

- `Unit cost`: было `2 units totalling 1000` (только 2 типа), стало
  `7 units totalling 5200`.
- `Finished unit generation` появилась.
- `MPlayer_Defeated: frame 1` отсутствует.

## Do

- **Do** искать первую сломанную строку в логе и сравнивать её с рабочим логом
  из `debug/`.
- **Do** локализовать функцию по логу (`xref` на строку) и смотреть ветки
  возврата `false` в дизассемблере.
- **Do** подтверждать гипотезу минимальным патчем (NOP на ветку) и замером
  значений в рантайме.
- **Do** проверять `Name=` у всех секций стран на совпадение с ID стран и с
  токенами в `Owner=`, `RequiredHouses=`, `ForbiddenHouses=`.
- **Do** менять только данные (`rulesmd.ini`), если движок ведёт себя по
  документации; exe не трогать.
- **Do** после тестов восстановить оригинальный `gamemd-spawn.exe` и `spawn.ini`
  и проверить это (`cmp` с бэкапом).
- **Do** записывать в документ, какие гипотезы проверены и отпали.

## Don't

- **Don't** верить первому объяснению без проверки (замена spawner DLL не
  лечила причину).
- **Don't** менять `Name=` страны на слово, которое уже занято ID другой страны
  или встречается в `Owner=`.
- **Don't** оставлять патчи в `gamemd-spawn.exe`; временные NOP и лог-стабы
  нужны только для диагностики.
- **Don't** править LuaAPI-моды или VentureCore, пока баг воспроизводится в
  чистом прямом запуске без них.
- **Don't** менять `spawn.ini` вручную как «фикс»: клиент перезапишет его при
  следующем запуске.
- **Don't** считать `Finished unit generation` случайным числом: это индикатор
  того, что цикл по домам дошёл до конца.
- **Don't** делать вывод по одному логу: одна и та же строка `Unit cost of 500
  derived from 2 units totalling 1000 credits` была и в рабочем, и в падающем
  запуске — отличала их именно строка `Finished unit generation`.
