# Жёлтые модели AM1, AM2 и Chinook: причина и исправление

- **Статус:** причина найдена, решение проверено (07.12.2026)
- **Затронутые юниты:** `AM1` (AM1 Tank), `AM2` (AM2 Tank), `MHN` (Chinook)
- **Файлы:** `rulesmd.ini`, `artmd.ini`
- **Проверено на:** Phobos 0.4.0.2, Ares 3.0p1

## Коротко

На `AM1`, `AM2` и `MHN` был навешен постоянный фракционный AttachEffect
`AlliancePolish` с золотым тинтом. Phobos рисует тинт AttachEffect тем же
проходом, что Iron Curtain и Force Shield, поэтому юниты выглядели
«замороженными», хотя неуязвимости не получали. Лечится удалением трёх строк
`AttachEffect.AttachTypes=AlliancePolish` из `rulesmd.ini`.

## Симптом

- `AM1`, `AM2` и `Chinook` постоянно отрисованы ярко-жёлтым/золотым, как под
  Iron Curtain.
- Цвет не спадает со временем и не зависит от действий игрока.
- Юниты **не** неуязвимы: нормально получают урон и умирают.
- Остальные юниты того же дома выглядят обычно.
- В правилах и логах нет ничего про Iron Curtain.

## Причина

На трёх типах юнитов в `rulesmd.ini` стояла привязка постоянного эффекта:

```ini
AttachEffect.AttachTypes=AlliancePolish
```

Сам эффект объявлен в `rulesmd.ini` так:

```ini
[AttachEffectTypes]
0=BEAGMark
1=AlliancePolish
2=EUSteel
3=HavanaHeat
4=RussiaCold
5=YuriPurple

[AlliancePolish]
Duration=-1
Tint.Color=255,215,0
Tint.Intensity=0.12
Tint.VisibleToHouses=all
```

- `Duration=-1` — эффект никогда не истекает.
- `Tint.Color=255,215,0` — золотой цвет в RGB.
- `Tint.Intensity=0.12` — заметная добавка к тонировке объекта.
- `Tint.VisibleToHouses=all` — тинт видят все игроки.

### Почему это выглядит как Iron Curtain

Phobos не рисует тинт AttachEffect отдельным проходом. В `Hooks.Tint.cpp` он
добавляется к цвету и интенсивности, которые движок уже вычисляет для Iron
Curtain и Force Shield (`GetInvulnerabilityTintIntensity`, `GetTintColor`), а
`Body.Internal.cpp` складывает интенсивности. Отдельного «безопасного» канала
для фракционных тинтов нет: постоянный AE-тинт визуально неотличим от Iron
Curtain.

При этом эффект не даёт ни брони, ни неуязвимости — в `[AlliancePolish]` есть
только поля тинта.

### Почему жёлтый такой насыщенный

У Америки домовый цвет Gold, а в `[Colors]` он задан как `Gold=43,239,255`
(в HSV это яркий жёлтый). Тинт `255,215,0` складывается с золотым ремапом, и
танк уходит в чистый неон.

Привязка стояла ровно на трёх типах — `AM1`, `AM2`, `MHN`; поэтому «желтили»
только они.

## Исправление

Удалить строку `AttachEffect.AttachTypes=AlliancePolish` из трёх секций
`rulesmd.ini`.

`[AM1]`, конец секции:

```ini
; было
BarrelHVA=M1barl.HVA
AttachEffect.AttachTypes=AlliancePolish

; стало
BarrelHVA=M1barl.HVA
```

`[AM2]`, конец секции:

```ini
; было
Secondary=AM2Paint
EliteSecondary=AM2PaintE
AttachEffect.AttachTypes=AlliancePolish

; стало
Secondary=AM2Paint
EliteSecondary=AM2PaintE
```

`[MHN]`, конец секции:

```ini
; было
; Per-cargo tuning lives on the CARGO type, not here (default is fine):
;
AttachEffect.AttachTypes=AlliancePolish

; стало
; Per-cargo tuning lives on the CARGO type, not here (default is fine):
;
```

Проверка, что привязок не осталось:

```powershell
Select-String -Path .\rulesmd.ini -Pattern 'AttachEffect\.AttachTypes'
# строк со значением AlliancePolish быть не должно
```

### Что делать с самим `[AlliancePolish]`

Эффект больше ни к чему не привязан. Его регистрацию в `[AttachEffectTypes]`
можно оставить: незадействованный тип ничего не делает и не стоит
производительности. Если тип точно не нужен, его можно удалить вместе с
записью в списке — но тогда не забудьте, что на него могут ссылаться скрипты
или старые сейвы. Над секцией стоит поставить предупреждение:

```ini
; WARNING: permanent gold tint (Duration=-1). Phobos draws AE tints through
; the same channel as the Iron Curtain, so an attached unit looks permanently
; "IC'd". Never attach this to a combat unit without a finite Duration.
[AlliancePolish]
Duration=-1
Tint.Color=255,215,0
Tint.Intensity=0.12
Tint.VisibleToHouses=all
```

### Если фракционный тинт всё-таки нужен

Только с конечным временем и не через тип юнита:

```ini
[AlliancePolish]
Duration=300          ; 10 секунд при 30 FPS
Tint.Color=255,215,0
Tint.Intensity=0.12
Tint.VisibleToHouses=all
```

Вешать такой эффект нужно временно — оружием, скриптом или триггером, — а не
строкой `AttachEffect.AttachTypes` у TechnoType. Тогда он читается как
маркер, а не как «юнит под IC».

## Проверка после правки

1. Перезапустить игру: INI читаются при старте.
2. Начать новый бой или построить новые `AM1` / `AM2` / `Chinook`.
3. Убедиться, что цвет обычный, а юнит получает урон.

Старые сейвы: Phobos сериализует уже наложенные AttachEffect, поэтому на
юнитах, существовавших в сейве, тинт может остаться. На только что построенных
юнитах его не будет.

## Приложение: если «пропали» `TurretOffset` / `PrimaryFireFLH`

Если после правки не читаются ключи в `artmd.ini` (например, `AltCameo`
склеился с `TurretOffset`), проверить окончания строк. Движок разбирает INI
построчно по CRLF; одиночный CR или LF внутри файла может склеить соседние
ключи в одно значение.

```powershell
$p = '.\artmd.ini'
$s = [IO.File]::ReadAllText($p, [Text.Encoding]::GetEncoding(28591))
"bare CR: " + ([regex]::Matches($s, "`r(?!`n)").Count)
"bare LF: " + ([regex]::Matches($s, "(?<!`r)`n").Count)
```

Оба числа должны быть `0`. В рабочем дереве репозитория это гарантирует
`.gitattributes` (`*.ini text eol=crlf`).

## Ссылки

- Phobos 0.4.0.2, `src/New/Type/AttachEffectTypeClass.h` — поля `Duration`,
  `Tint_Color`, `Tint_Intensity`, `Tint_VisibleToHouses`.
- Phobos 0.4.0.2, `src/New/Entity/AttachEffectClass.cpp` — наложение и
  сериализация эффекта.
- Phobos 0.4.0.2, `src/Ext/Techno/Body.Update.cpp` — `UpdateTintValues`,
  сложение интенсивности тинта.
- Phobos 0.4.0.2, `src/Ext/Techno/Hooks.Tint.cpp` — отрисовка тинта общим с
  Iron Curtain проходом.
