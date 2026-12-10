# Docs

- [LUAAPI-INTEGRATION-POSTMORTEM.md](LUAAPI-INTEGRATION-POSTMORTEM.md) — почему в YR пропадали надписи и падал скирмиш, как был найден рабочий путь запуска и чего НЕ делать при повторной интеграции LuaAPI.
- [PAUSE-MENU-REPLACEMENT.md](PAUSE-MENU-REPLACEMENT.md) — замена фона меню паузы Allied/Soviet/Yuri артами из `expandmd07.mix`: рабочий путь через патч вложенных sidec в `cncnet.mix`, почему не сработали loose plain и `expandmd08`, и список «Don't» перед повторением.
- [SWSIDEBAR-GAPOWRB-AND-RENAMES.md](SWSIDEBAR-GAPOWRB-AND-RENAMES.md) — Phobos SW sidebar (swside03/04, master switch, loose indexed PCXs, toggle Interval), standalone Power Turbine (overlay exhausted on alpha3), AMX50B French tank, EU/HP country display renames and the reverted EU header experiment.
- [AIRFIELDS-AND-GUN-TURRET.md](AIRFIELDS-AND-GUN-TURRET.md) — per-faction airfields GAAIRC/NAAIRC/YAAIRF, BMIG fighter and GAAGUN turret: why the shared GAAIRC was unavailable to Soviets (PROC prerequisite), how to clone BPLN into a producible MiG, and why the turret stays invisible without `Turret=yes`.

Коротко: рабочий путь — `YurisEcho.exe` / `RA2MD.exe` + `LMM.exe --attach=gamemd.exe`.
Путь через `Syringe.exe` + `gamemd-spawn.exe` с Ares/Phobos даёт пустые строки интерфейса и конфликт хуков.
