-- Yuri's asymmetric vehicle-salvage ("disassemble for credits").
--
-- When a unit listed in SALVAGE_UNITS destroys an enemy vehicle, the
-- owning house receives math.floor(targetCost * SALVAGE_REFUND_RATIO)
-- credits. All game-specific tuning lives in CFG below; the C++ core of
-- LuaAPI stays generic and mod-agnostic.
--
-- Detection note: OnUnitDestroyed is NOT dispatched in LuaAPI 0.3.0, so
-- deaths are detected by ID-diffing World.GetUnits() snapshots in Update.
-- A kill is credited when a salvage unit is within SALVAGE_RANGE_CELLS
-- of the destroyed enemy vehicle's last known position.

local Mod = {}

local CFG = {
    -- Unit type IDs that can salvage enemy vehicles.
    -- Swap or extend this list freely. Verified example: "LTNK" (Yuri
    -- Lasher Light Tank). Use any vehicle ID from rulesmd.ini.
    SALVAGE_UNITS = { "LTNK" },

    -- Fraction of the destroyed vehicle's build cost refunded as credits.
    SALVAGE_REFUND_RATIO = 0.5,

    -- Max distance (in map cells) between a salvage unit and the destroyed
    -- enemy vehicle for the salvage to count.
    SALVAGE_RANGE_CELLS = 3,

    -- Logical frames between unit-list scans.
    SCAN_INTERVAL = 15,

    SHOW_MESSAGES = true,
}

local S = {
    lastFrame = 0,
    known = {},   -- [unitId] = { type, owner, cost, x, y, isVehicle, isSalvage }
}

local function log(msg)
    print("[YuriSalvage] " .. tostring(msg))
end

local function say(msg)
    if CFG.SHOW_MESSAGES and Engine and Engine.PrintMessage then
        pcall(Engine.PrintMessage, msg)
    end
end

local function safeCall(obj, method)
    if not obj then return nil end
    local fn = obj[method]
    if type(fn) ~= "function" then return nil end
    local ok, res = pcall(fn, obj)
    if ok then return res end
    return nil
end

local function houseName(h)
    if not h then return nil end
    local ok, name = pcall(h.GetName, h)
    if ok and type(name) == "string" then return name end
    return nil
end

local function findHouseByName(name)
    if not name or not (House and House.GetCount and House.GetByIndex) then
        return nil
    end
    local okCount, count = pcall(House.GetCount)
    if not okCount or type(count) ~= "number" then return nil end
    for i = 0, count - 1 do
        local okH, h = pcall(House.GetByIndex, i)
        if okH and h then
            if houseName(h) == name then return h end
        end
    end
    return nil
end

local function listContains(list, value)
    for _, v in ipairs(list) do
        if v == value then return true end
    end
    return false
end

local function alive(u)
    if not u then return false end
    local ok, res = pcall(u.IsAlive, u)
    return ok and res == true
end

local function distCells(x1, y1, x2, y2)
    local dx = x1 - x2
    local dy = y1 - y2
    return math.sqrt(dx * dx + dy * dy)
end

local function isVehicle(u)
    local kind = safeCall(u, "GetKind")
    return kind == "unit"
end

local function collectUnits()
    local out = {}
    if not (World and World.GetUnits) then return out end
    local ok, list = pcall(World.GetUnits)
    if not ok or not list then return out end
    for _, u in ipairs(list) do
        if alive(u) then
            local id = safeCall(u, "GetId")
            if type(id) == "number" then
                local pos = safeCall(u, "GetPosition")
                local x = (pos and type(pos.x) == "number") and pos.x or 0
                local y = (pos and type(pos.y) == "number") and pos.y or 0
                local typ = safeCall(u, "GetTypeName")
                local owner = safeCall(u, "GetOwner")
                local ownerName = houseName(owner)
                local cost = safeCall(u, "GetCost")
                if type(cost) ~= "number" then cost = 0 end
                out[id] = {
                    unit = u,
                    type = typ,
                    owner = ownerName,
                    cost = cost,
                    x = x,
                    y = y,
                    isVehicle = isVehicle(u),
                    isSalvage = typ and listContains(CFG.SALVAGE_UNITS, typ) or false,
                }
            end
        end
    end
    return out
end

local function isEnemy(ownerA, ownerB)
    if not ownerA or not ownerB then return false end
    if ownerA == ownerB then return false end
    local hA = findHouseByName(ownerA)
    local hB = findHouseByName(ownerB)
    if hA and hB then
        local ok, allied = pcall(hA.IsAlliedWith, hA, hB)
        if ok then return not allied end
    end
    return true
end

local function awardSalvage(deadEntry, salvageEntries)
    local amount = math.floor((deadEntry.cost or 0) * CFG.SALVAGE_REFUND_RATIO)
    if amount <= 0 then return end
    -- Award to each distinct owning house of a salvage unit in range.
    local awardedHouses = {}
    for _, se in ipairs(salvageEntries) do
        local hName = se.owner
        if hName and not awardedHouses[hName] then
            local h = findHouseByName(hName)
            if h then
                pcall(h.AddCredits, h, amount)
                awardedHouses[hName] = true
                say(string.format("Salvage: +%d credits (%s)", amount, hName))
                log(string.format("awarded %d credits to %s", amount, hName))
            end
        end
    end
end

function Mod.Update(frame)
    if type(frame) ~= "number" then return end

    if frame < S.lastFrame then
        S.known = {}
    end
    S.lastFrame = frame

    if frame % CFG.SCAN_INTERVAL ~= 0 then return end

    local current = collectUnits()

    -- Detect deaths: ids present in S.known but absent now.
    for id, prev in pairs(S.known) do
        if not current[id] and prev.isVehicle then
            -- Find salvage units in range at time of death.
            local inRange = {}
            for _, cur in pairs(current) do
                if cur.isSalvage and cur.isVehicle then
                    if distCells(cur.x, cur.y, prev.x, prev.y) <= CFG.SALVAGE_RANGE_CELLS then
                        -- Only credit if the salvage unit's owner is an enemy
                        -- of the destroyed vehicle's owner.
                        if isEnemy(cur.owner, prev.owner) then
                            inRange[#inRange + 1] = cur
                        end
                    end
                end
            end
            if #inRange > 0 then
                awardSalvage(prev, inRange)
            end
        end
    end

    S.known = current
end

return Mod