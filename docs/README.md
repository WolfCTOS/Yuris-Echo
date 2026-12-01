# Docs

- [LUAAPI-INTEGRATION-POSTMORTEM.md](LUAAPI-INTEGRATION-POSTMORTEM.md) — почему в YR пропадали надписи и падал скирмиш, как был найден рабочий путь запуска и чего НЕ делать при повторной интеграции LuaAPI.

Коротко: рабочий путь — `YurisEcho.exe` / `RA2MD.exe` + `LMM.exe --attach=gamemd.exe`.
Путь через `Syringe.exe` + `gamemd-spawn.exe` с Ares/Phobos даёт пустые строки интерфейса и конфликт хуков.
