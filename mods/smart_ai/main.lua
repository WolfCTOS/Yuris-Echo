-- Version- Alpha 0.4.1-air-naval
-- SmartAI "3-Flank Pressure + Air + Sea" (clean base: 39ee3d2 superweapon/build core)
-- Goal: relentless macro + 3-vector land pressure + ZEP push + compact naval flank. No passive paralysis layers.
local util = require("framework.util")

local SmartAI = {}

-- Core base buildings exclude captured neutral/tech (CA*) structures unless
-- the house has no non-CA buildings left. Prevents captured derricks from
-- pulling base center / defense reactions away from the real base.
function SmartAI.isCoreBaseBuilding(b, hasNonCA)
    if not b then return false end
    local t = b.t
    if type(t) ~= "string" then
        if type(b.type) == "string" then t = b.type
        elseif type(b.GetTypeName) == "function" then
            local ok, v = pcall(b.GetTypeName, b)
            if ok and type(v) == "string" then t = v end
        end
    end
    if type(t) ~= "string" then return true end
    if t:sub(1, 2) == "CA" then
        if hasNonCA == false then return true end
        return false
    end
    return true
end

-- CORE PRINCIPLE (kept): SmartAI does not create battlefield situation from nothing.
-- No economy cheats, no spawns, no credit writes. We command existing units and queue production/buildings.

SmartAI.DIFFICULTY = "auto"
SmartAI.DIFFICULTY_FALLBACK = "medium"
SmartAI.SURRENDER_ENGINE_CALL = false

local PRESET_FALLBACK_KEY = SmartAI.DIFFICULTY_FALLBACK
local function difficultyKey(level)
    if level == "easy" then return "easy" end
    if level == "normal" then return "medium" end
    if level == "hard" then return "hard" end
    return PRESET_FALLBACK_KEY
end

local PRESETS = {
    easy   = { scan = 60, defenseR = 14, defenseEvery = 180, defenseN = 2 },
    medium = { scan = 30, defenseR = 18, defenseEvery = 120, defenseN = 3 },
    hard   = { scan = 15, defenseR = 18, defenseEvery = 90,  defenseN = 4 },
}

local houseParamsCache = {}
local aiHousesCache = {}
local function params()
    local key = SmartAI.DIFFICULTY
    if key == "auto" then key = SmartAI.DIFFICULTY_FALLBACK end
    return PRESETS[key] or PRESETS.medium
end
local function paramsFor(house)
    if SmartAI.DIFFICULTY ~= "auto" then return params() end
    if not house then return params() end
    local cached = houseParamsCache[house]
    if cached then return cached end
    local key = SmartAI.DIFFICULTY_FALLBACK
    if type(house.GetAIDifficulty) == "function" then
        local ok, level = pcall(house.GetAIDifficulty, house)
        if ok and (level == "easy" or level == "normal" or level == "hard") then
            key = difficultyKey(level)
        end
    end
    local preset = PRESETS[key] or PRESETS.medium
    houseParamsCache[house] = preset
    return preset
end
local function tickScanEvery()
    local base = params()
    if SmartAI.DIFFICULTY ~= "auto" then return base.scan end
    local best = base.scan
    for h in pairs(aiHousesCache) do
        local hp = paramsFor(h)
        if hp and hp.scan and hp.scan < best then best = hp.scan end
    end
    return best
end

local lastScanFrame = 0
local scanCounter = 0

-- Minimal type sets (technical IDs verified against rulesmd.ini / live conventions).
local HARVESTER_TYPES = { HARV = true, CMIN = true, SMIN = true }
local MCV_TYPES = { AMCV = true, SMCV = true, PCV = true }
local ANCHOR_MCV = { GACNST = true, NACNST = true, YACNST = true, AMCV = true, SMCV = true, PCV = true }
local ENGINEER_TYPES = { ENGINEER = true, SENGINEER = true, YENGINEER = true }
local AIR_TYPES = { ORCA = true, BEAG = true, ZEP = true, SCHP = true, DISK = true }
local FAST_AIR = { ORCA = true, BEAG = true }
local HEAVY_AIR = { ZEP = true, SCHP = true, DISK = true }
-- Naval (verified rulesmd.ini): yards + combat ships. SDREAD/ADREAD are land-dread vehicles in this mod but treated as naval threats.
local NAVAL_YARD_TYPES = { GAYARD=true, NAYARD=true, YAYARD=true }
local NAVAL_TYPES = { DEST=true, AEGIS=true, DLPH=true, CARRIER=true, SUB=true, HYD=true, SQD=true, DRED=true, SDREAD=true, ADREAD=true, BSUB=true, CDEST=true, YHVR=true, LCRF=true, SAPC=true, VLAD=true, TUG=true, CRUISE=true }
local NAVAL_COMBAT = { DEST=true, AEGIS=true, DLPH=true, CARRIER=true, SUB=true, HYD=true, SQD=true, DRED=true, SDREAD=true, ADREAD=true, BSUB=true, CDEST=true, YHVR=true }
local NAVAL_ESCORT = { DEST=true, AEGIS=true, DLPH=true, HYD=true, SUB=true, SQD=true, BSUB=true, CDEST=true, YHVR=true }
local NAVAL_SIEGE  = { DRED=true, CARRIER=true, SDREAD=true, ADREAD=true, BSUB=true }
local NAVAL_THREAT = { DRED=true, SDREAD=true, ADREAD=true, DEST=true, CARRIER=true, AEGIS=true, HYD=true, SUB=true, SQD=true, BSUB=true, DLPH=true, CDEST=true, YHVR=true }

-- Artillery / glass-cannon kite set (only these may retreat).
local KITE_TYPES = {
    V3 = true, SREF = true, SCHP = true, MIND = true,
    SOVEMP = true, TANY = true, BORIS = true, YURI = true, YURIPR = true,
    DESO = true,
}

-- Verified garrisonable structures (rulesmd.ini: NABNKR has CanBeOccupied=yes; BUNKER/NAPILL kept as legacy aliases).
local GARRISON_TYPES = { BUNKER = true, NAPILL = true, GAPILL = true, NABNKR = true }
-- Static defenses (base-center / local defense proximity; not garrison logic).
local DEFENSE_TYPES = { NALASR = true, NASAM = true, NAFLAK = true, TESLA = true, GAPILL = true, GTGCAN = true, ATESLA = true, GAGUN = true, CAHMG = true, NAPILL = true, NABNKR = true, YAGGUN = true, YAPSYT = true, BUNKER = true }

local BUILD_POWER_TYPES = { "NAPOWR", "GAPOWR", "YAPOWR" }
-- Attacking SW first so they can charge/fire during the match.
local BUILD_SW_TYPES = { "GAWEAT", "NAMISL", "YAPPET", "GACSPH", "NAIRON", "YAGNTC" }

local function typeIn(set, t)
    if not t or not set then return false end
    if set[t] then return true end
    local suf = t:match("%-(.+)$")
    return suf ~= nil and set[suf] == true
end
local function dist2(ax, ay, bx, by)
    local dx = ax - bx
    local dy = ay - by
    return dx * dx + dy * dy
end
local function dlog(tag, frame, body)
    local msg = string.format("[SMARTAI][%s] f=%s %s", tostring(tag), tostring(math.floor(frame or 0)), tostring(body))
    print(msg)
end
local function safeName(h)
    if not h then return "?" end
    local ok, n = pcall(h.GetName, h)
    if ok and n then return tostring(n) end
    return "?"
end
local function isNeutralHouse(h)
    if not h then return true end
    if type(util.is_neutral_house) == "function" then
        local ok, v = pcall(util.is_neutral_house, h)
        if ok then return v == true end
    end
    return false
end
local function housesAllied(a, b, cache)
    if not a or not b then return false end
    if a == b then return true end
    cache[a] = cache[a] or {}
    if cache[a][b] ~= nil then return cache[a][b] end
    local ok, al = pcall(a.IsAlliedWith, a, b)
    local v = ok and al == true
    cache[a][b] = v
    return v
end
local function isEnemy(h, aiHouse, alliedCache)
    if not h or h == aiHouse then return false end
    if isNeutralHouse(h) then return false end
    return not housesAllied(h, aiHouse, alliedCache)
end
local function liveId(u)
    if not u then return nil end
    local ok, id = pcall(u.GetId, u)
    if ok then return id end
    return nil
end
local function readMissionName(e)
    if e and e.u and type(e.u.GetMissionName) == "function" then
        local ok, m = pcall(e.u.GetMissionName, e.u)
        if ok and type(m) == "string" then return m end
    end
    return nil
end
local function unitIdle(e)
    if not e or e.kind ~= "unit" then return false end
    local ok, idle = pcall(e.u.IsIdle, e.u)
    if ok then return idle == true end
    local m = readMissionName(e)
    return m == "Guard" or m == "Area_Guard" or m == "Sleep"
end
local function unitAttacking(e)
    if not e or not e.u or type(e.u.IsAttacking) ~= "function" then return nil end
    local ok, a = pcall(e.u.IsAttacking, e.u)
    if ok then return a == true end
    return nil
end
local function canIssue(e)
    return e and e.u and e.id and e.hasPos
end
local function snapOf(u, kindHint)
    local okA, alive = pcall(u.IsAlive, u)
    if not okA or alive ~= true then return nil end
    local e = { u = u }
    local ok, v = pcall(u.GetId, u)
    if not ok or type(v) ~= "number" then return nil end
    e.id = v
    ok, v = pcall(u.GetOwner, u)
    e.oh = (ok and v) or nil
    ok, v = pcall(u.GetTypeName, u)
    e.t = (ok and type(v) == "string") and v or "?"
    -- kind: prefer engine GetKind() (0.6.1 pattern). Fallback to hint.
    ok, v = pcall(u.GetKind, u)
    local k = (ok and type(v) == "string") and v or nil
    if not k or k == "" then k = kindHint or "unit" end
    e.k = k
    e.kind = k
    -- position: prefer GetPosition() table (0.6.1), fallback to GetX/GetY.
    ok, v = pcall(u.GetPosition, u)
    if ok and type(v) == "table" and type(v.x) == "number" and type(v.y) == "number" then
        e.x, e.y, e.hasPos = v.x, v.y, true
    else
        local okX, x = pcall(u.GetX, u)
        local okY, y = pcall(u.GetY, u)
        e.x, e.y = (okX and x) or 0, (okY and y) or 0
        e.hasPos = okX and okY and type(x) == "number" and type(y) == "number"
    end
    local okC, cost = pcall(u.GetCost, u)
    e.cost = (okC and type(cost) == "number" and cost > 0) and math.floor(cost) or 0
    local okHP, hp = pcall(u.GetHealthPercent, u)
    if okHP and type(hp) == "number" then
        e.hp = hp
    else
        local okH, h = pcall(u.GetHealth, u)
        local okM, mh = pcall(u.GetMaxHealth, u)
        if okH and okM and type(h)=="number" and type(mh)=="number" and mh>0 then e.hp = h/mh else e.hp = 1 end
    end
    if e.k == "building" then
        local okPw, pw = pcall(u.GetPower, u)
        e.power = (okPw and type(pw) == "number") and pw or 0
    end
    -- idle/attacking (useful for orders)
    local okI, idle = pcall(u.IsIdle, u)
    e.idle = (okI and idle == true)
    local okAt, att = pcall(u.IsAttacking, u)
    if okAt then e.attacking = (att == true) end
    return e
end
local function findSnapById(list, id)
    if not id then return nil end
    for _, e in ipairs(list) do
        if e.id == id then return e end
    end
    return nil
end
local function orderMove(e, x, y)
    if not canIssue(e) then return false end
    local ok = pcall(e.u.MoveTo, e.u, x, y)
    return ok == true
end
local function orderAttack(e, target)
    if not canIssue(e) or not target or not target.u then return false end
    local ok = pcall(e.u.Attack, e.u, target.u)
    return ok == true
end
local function orderHarvest(e, x, y)
    if not canIssue(e) then return false end
    if type(e.u.HarvestAt) ~= "function" then return false end
    local ok = pcall(e.u.HarvestAt, e.u, x, y)
    return ok == true
end
local function isBuilding(e) return e and e.kind == "building" end
local function isCombatUnit(e)
    if not e or not e.hasPos then return false end
    local k = e.kind or e.k
    if k ~= "unit" and k ~= "infantry" and k ~= "aircraft" then return false end
    if typeIn(HARVESTER_TYPES, e.t) or typeIn(MCV_TYPES, e.t) or typeIn(ENGINEER_TYPES, e.t) then return false end
    if util.CIVIL_TYPES and util.CIVIL_TYPES[e.t] then return false end
    return true
end
local function isNavalCombat(e)
    if not e or not e.hasPos then return false end
    return typeIn(NAVAL_TYPES, e.t) == true
end
local function isGroundCombat(e)
    if not isCombatUnit(e) then return false end
    local k = e.kind or e.k
    if k == "aircraft" then return false end
    if typeIn(AIR_TYPES, e.t) then return false end
    if typeIn(NAVAL_TYPES, e.t) then return false end
    return true
end
local function isAirCombat(e)
    if not isCombatUnit(e) then return false end
    local k = e.kind or e.k
    if k == "aircraft" then return true end
    return typeIn(AIR_TYPES, e.t)
end
local function isInfantryUnit(e)
    local k = e and (e.kind or e.k)
    return k == "infantry"
end
local function isVehicleUnit(e)
    local k = e and (e.kind or e.k)
    return k == "unit"
end
local function unitValue(e)
    if not e then return 0 end
    local v = e.cost or 0
    if v <= 0 then v = (e.kind == "building") and 800 or 500 end
    return v
end
local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

-- === CONSTRUCTION DIRECTOR ================================================
-- SmartAI owns base construction for AI houses: the LuaAPI C++ hook skips
-- HouseClass::AI_BaseConstructionUpdate while control is refreshed (300f
-- TTL), and the engine still progresses the building factory and places the
-- finished structure. This block decides WHAT to build next. Prerequisites
-- are the engine's own: AI.GetBuildableBuildings returns exactly the types
-- HouseClass::CanBuild accepts right now (tech tree, power, build limits).
SmartAI.BuildDirector = (function()
local bdState = {} -- house -> { last, idleLogged } construction decisions
local BUILD_ENABLED = true
local BUILD_DECIDE_EVERY = 300  -- one construction decision per house/10s
local BUILD_POWER_MARGIN = 150  -- preventive power reserve (low power halves build speed)
local BUILD_IDLE_LOG_EVERY = 1800

local BUILD_POWER_TYPES = { "NAPOWR", "GAPOWR", "YAPOWR", "NANRCT" }

-- Role plan, top to bottom. "want" counts all candidate types together
-- (a house with 2 refineries satisfies the refinery row). The same role
-- may appear twice with a bigger want: rows are a staged plan, not a set.
-- Superweapon buildings (rulesmd IDs verified): Allied Chronosphere/
-- Lightning Storm, Soviet Iron Curtain/Nuke launcher, Yuri Genetic
-- Converter/Psychic Dominator. Prerequisites resolve through the engine
-- groups in buildEnsure (battle lab + CY); BuildLimit=1 per type in rules.
-- Order mirrors vanilla AI priorities: Chronosphere / Iron Curtain
-- (support SWs) first, then offensive Lightning Storm / Nuke / Dominator.
-- Attacking SW first so they can charge/fire during the match.
local BUILD_SW_TYPES = { "GAWEAT", "NAMISL", "YAPPET", "GACSPH", "NAIRON", "YAGNTC" }

-- SuperClass type -> building that provides it (for squad assembly,
-- step 3). Force Shield is granted by every battle lab and needs no
-- separate guard post, so it is intentionally not mapped here.

local BUILD_PLAN = {
    -- Fast tech path (2-3 min to Lab/T3/SW)
    { role = "power",    want = 1, types = BUILD_POWER_TYPES },
    { role = "refinery", want = 1, types = { "NAREFN", "GAREFN", "YAREFN", "SMIN" } },
    { role = "barracks", want = 1, types = { "NAHAND", "GAPILE", "YABRCK" } },
    { role = "war",      want = 1, types = { "NAWEAP", "GAWEAP", "YAWEAP" } },
    { role = "radar",    want = 1, types = { "NARADR", "GAAIRC", "NAPSIS" } },
    { role = "naval",    want = 1, types = { "GAYARD", "NAYARD", "YAYARD" } },
    { role = "power",    want = 2, types = BUILD_POWER_TYPES },
    { role = "tech",     want = 1, types = { "NATECH", "GATECH", "YATECH" } },
    -- Immediately after Battle Lab
    { role = "power",    want = 3, types = { "NANRCT", "NAPOWR", "GAPOWR", "YAPOWR" } },
    { role = "war",      want = 2, types = { "NAWEAP", "GAWEAP", "YAWEAP" } },
    { role = "superweapon", want = 1, types = BUILD_SW_TYPES },
    { role = "defense",  want = 2, types = { "TESLA", "ATESLA", "GAPILL", "NALASR", "NAFLAK", "YAGGUN" } },
    { role = "war",      want = 3, types = { "NAWEAP", "GAWEAP", "YAWEAP" } },
    { role = "refinery", want = 2, types = { "NAREFN", "GAREFN", "YAREFN", "SMIN" } },
    { role = "defense",  want = 4, types = { "TESLA", "ATESLA", "GAPILL", "NALASR", "NAFLAK", "YAGGUN", "GTGCAN" } },
    { role = "superweapon", want = 2, types = BUILD_SW_TYPES },
    { role = "refinery", want = 3, types = { "NAREFN", "GAREFN", "YAREFN", "SMIN" } },
    { role = "refinery", want = 4, types = { "NAREFN", "GAREFN", "YAREFN", "SMIN" } },
    { role = "power",    want = 5, types = { "NANRCT", "NAPOWR", "GAPOWR", "YAPOWR" } },
    { role = "defense",  want = 8, types = { "TESLA", "ATESLA", "GAPILL", "NALASR", "NAFLAK", "YAGGUN", "GTGCAN", "NASAM" } },
    { role = "barracks", want = 2, types = { "NAHAND", "GAPILE", "YABRCK" } },
    { role = "refinery", want = 5, types = { "NAREFN", "GAREFN", "YAREFN", "SMIN" } },
}

local function buildRoleCount(list, counts)
    local n = 0
    for _, t in ipairs(list) do n = n + (counts[t] or 0) end
    return n
end

local BUILD_MAX_DEPTH = 6

local function buildGroupSatisfied(counts, group)
    for _, t in ipairs(group) do
        if (counts[t] or 0) > 0 then return true end
    end
    return false
end

-- Returns the type to build next on the way to `target`, or nil.
-- Prerequisite groups come from the engine (AI.GetPrerequisiteGroups);
-- a group is satisfied by ANY of its types. Depth-capped + cycle-guarded.
-- Fail-closed: an unsatisfiable group blocks the target instead of being
-- silently ignored (groups=0 in the log hid exactly that).
local function buildEnsure(h, target, counts, buildable, depth, seen)
    if depth > BUILD_MAX_DEPTH then return nil end
    seen = seen or {}
    if seen[target] then return nil end
    seen[target] = true

    local blocked = false

    if type(AI) == "table" and type(AI.GetPrerequisiteGroups) == "function" then
        local okG, groups = pcall(AI.GetPrerequisiteGroups, h, target)
        if okG and type(groups) == "table" then
            for _, group in ipairs(groups) do
                if type(group) == "table" and #group > 0
                    and not buildGroupSatisfied(counts, group) then
                    local pick = nil
                    for _, t in ipairs(group) do
                        if buildable[t] then pick = t; break end
                    end
                    if pick then
                        -- Its own prerequisites come first.
                        local deeper = buildEnsure(h, pick, counts, buildable, depth + 1, seen)
                        if deeper then return deeper end
                    end
                    for _, t in ipairs(group) do
                        local deeper = buildEnsure(h, t, counts, buildable, depth + 1, seen)
                        if deeper then return deeper end
                    end
                    blocked = true
                end
            end
        end
    end

    if blocked then return nil end
    if buildable[target] then return target end
    return nil
end

local function buildPick(h, counts, buildable, ctx)
    ctx = ctx or {}
    local credits = -1
    if type(h.GetCredits) == "function" then local okC,c = pcall(h.GetCredits, h); if okC and type(c)=="number" then credits=c end end
    local highCash = credits >= 25000

    local okP, out = pcall(h.GetPowerOutput, h)
    local okD, drain = pcall(h.GetPowerDrain, h)
    if okP and okD and type(out) == "number" and type(drain) == "number"
        and out - drain < BUILD_POWER_MARGIN then
        for _, t in ipairs(BUILD_POWER_TYPES) do
            local nextT = buildEnsure(h, t, counts, buildable, 0)
            if nextT then return nextT, "power_deficit" end
        end
    end

    local hasLab = (counts.GATECH or 0) > 0 or (counts.NATECH or 0) > 0 or (counts.YATECH or 0) > 0
    local warN = (counts.NAWEAP or 0) + (counts.GAWEAP or 0) + (counts.YAWEAP or 0)
    local swN = 0
    for _, t in ipairs(BUILD_SW_TYPES) do swN = swN + (counts[t] or 0) end
    local navalCount = (counts.GAYARD or 0) + (counts.NAYARD or 0) + (counts.YAYARD or 0)
    local navalBlocked = ctx.navalBlocked == true
    local navalWanted = ctx.navalWanted == true

    -- Priority naval yard when enemy fleet seen: only after WF1+Radar baseline exists.
    if navalWanted and (not navalBlocked) and navalCount < 1 and warN >= 1 and ((counts.NARADR or 0)+(counts.GAAIRC or 0)+(counts.NAPSIS or 0)) >= 1 then
        for _, t in ipairs({"GAYARD","NAYARD","YAYARD"}) do
            local nextT = buildEnsure(h, t, counts, buildable, 0)
            if nextT then return nextT, "naval" end
        end
    end

    for _, item in ipairs(BUILD_PLAN) do
        -- High-cash adaptation: don't place Ref #2/#3 above Lab, WF#2/#3 and attacking SW.
        if highCash and item.role == "refinery" and item.want >= 2 then
            if (not hasLab) or warN < 2 or swN < 1 then
                goto continue_plan
            end
        end
        if item.role == "naval" then
            if navalBlocked or navalCount >= (item.want or 1) then goto continue_plan end
        end

        if buildRoleCount(item.types, counts) < item.want then
            for _, t in ipairs(item.types) do
                local nextT = buildEnsure(h, t, counts, buildable, 0)
                if nextT then return nextT, item.role end
            end
        end
        ::continue_plan::
    end
    return nil
end

local function buildDirectorTick(frame, aiHouses, units, buildings)
    if not BUILD_ENABLED then return end
    if type(AI) ~= "table" or type(AI.SetConstructionControl) ~= "function" then return end

    for _, h in ipairs(aiHouses) do
        if true then
            local st = bdState[h]
            if not st then
                st = { last = frame - BUILD_DECIDE_EVERY,
                    idleLogged = frame - BUILD_IDLE_LOG_EVERY,
                    attempts = {} }
                bdState[h] = st
            end

            -- Refresh every scan: cheap flag, keeps the C++ TTL alive.
            -- Respect naval release window (lets engine init shipyard factory, see 0.6.1).
            local pdst = pdState[h]
            if not (pdst and pdst.navalReleaseUntil and frame < pdst.navalReleaseUntil) then
                pcall(AI.SetConstructionControl, h, true)
            end

            -- We replaced the vanilla base update: MCV deployment is ours now.
            local hasCY = false
            for _, e in ipairs(buildings) do
                if e.oh == h and typeIn(ANCHOR_MCV, e.t) then hasCY = true; break end
            end
            if not hasCY then
                for _, e in ipairs(units) do
                    if e.oh == h and e.k == "unit" and typeIn(ANCHOR_MCV, e.t) then
                        local okC, can = pcall(e.u.CanDeployNow, e.u)
                        if okC and can == true then pcall(e.u.Deploy, e.u) end
                        break
                    end
                end
            end

            if frame - st.last >= BUILD_DECIDE_EVERY then
                local prog
                -- Prefer building-specific progress if exposed; fallback to GetConstructionProgress.
                local got = false
                if type(AI.GetBuildingConstructionProgress) == "function" then
                    local okP, p2 = pcall(AI.GetBuildingConstructionProgress, h)
                    if okP and type(p2) == "table" then prog = p2; got = true end
                end
                if not got then pcall(function() prog = AI.GetConstructionProgress(h) end) end
                local progType = (type(prog)=="table" and prog.type) or nil
                local busy = prog and prog.busy == true
                -- Guard: BuildDirector must only block on BUILDING queue.
                -- Some LuaAPI builds return vehicle/infantry/aircraft progress here.
                if busy and type(progType) == "string" then
                    local pt = progType
                    local knownVehicle = {HARV=true,CMIN=true,SMIN=true,HTK=true,HTNK=true,MTNK=true,LTNK=true,YTNK=true,FV=true,V3=true,APOC=true,BFRT=true,SREF=true,MIND=true,ZEP=true,SCHP=true,DTRUCK=true,TTNK=true,AM1=true,AM2=true,CLG1=true,CLG2=true,ULASHER=true,HUMVEE=true,SMCV=true,AMCV=true,PCV=true,ORCA=true,BEAG=true,ROBO=true,SHAD=true,MGTK=true,TNKD=true,ADREAD=true,CMON=true,DISK=true}
                    local knownInf = {E1=true,E2=true,FLAKT=true,SHK=true,IVAN=true,CONS=true,INIT=true,ENGINEER=true,SENGINEER=true,YENGINEER=true,GGI=true,DESO=true,TANY=true,BORIS=true,YURI=true,YURIPR=true,LUNR=true,SIAM=true,SNIPE=true,SPY=true,CLEG=true,CIVAN=true}
                    if knownVehicle[pt] or knownInf[pt] then
                        busy = false
                    else
                        local looksBuilding = pt:match("^GA") or pt:match("^NA") or pt:match("^YA") or pt:match("^CA") or pt:match("^FA")
                        if not looksBuilding then busy = false end
                    end
                end
                if not busy then
                    local counts = {}
                    for _, e in ipairs(buildings) do
                        if e.oh == h then
                            -- Modded maps may prefix IDs (RAZER-NAPOWR):
                            -- count under the canonical suffix, same rule
                            -- as typeIn().
                            local key = e.t:match("%-(.+)$") or e.t
                            counts[key] = (counts[key] or 0) + 1
                        end
                    end

                    local buildable, nBuildable = {}, 0
                    local okB, list = pcall(AI.GetBuildableBuildings, h)
                    if okB and type(list) == "table" then
                        for _, id in ipairs(list) do
                            buildable[id] = true
                            nBuildable = nBuildable + 1
                        end
                    end

                    -- Placement-failure memory: a type ordered repeatedly
                    -- (factory frees -> director re-queues) without ever
                    -- standing in the snapshot failed placement every
                    -- cycle (live: NAIRON x20 starved the whole plan for
                    -- 40k frames while the base fell behind). After 4 such
                    -- attempts with zero standing, drop it from this
                    -- house's buildable set so the plan falls through to
                    -- the next type/row. The exclusion is temporary
                    -- (18000f cooldown, attempts carry their last frame):
                    -- base layout changes after losses, and a type that
                    -- could not fit may fit later - permanent exclusion
                    -- left a Soviet house with no superweapon at all once
                    -- both NAIRON and NAMISL placement-failed. Standing
                    -- resets the counter, so legitimate rebuilds still work.
                    if st.attempts then
                        for t, att in pairs(st.attempts) do
                            if type(att) == "table" then
                                if (counts[t] or 0) > 0 then
                                    st.attempts[t] = nil
                                elseif frame - (att.frame or 0) > 18000 then
                                    st.attempts[t] = nil
                                elseif (att.n or 0) >= (typeIn and typeIn({GAWEAT=true,NAMISL=true,NAIRON=true,GACSPH=true,YAGNTC=true,YAPPET=true}, t) and 2 or 4) and buildable[t] then
                                    buildable[t] = nil
                                    nBuildable = nBuildable - 1
                                end
                            end
                        end
                    end

                    -- SW diagnostic (step 1 follow-up): battle lab owned but
                    -- no SW building queued yet -> log per-type buildable
                    -- flags + prerequisite group counts, throttled. Answers
                    -- "why was the superweapon row skipped" from one match.
                    local hasLab = (counts.GATECH or 0) > 0 or (counts.NATECH or 0) > 0
                        or (counts.YATECH or 0) > 0
                    local hasSW = false
                    for _, t in ipairs(BUILD_SW_TYPES) do
                        if (counts[t] or 0) > 0 then hasSW = true; break end
                    end
                    if hasLab and not hasSW and frame - (st.swLogged or 0) >= 1800 then
                        st.swLogged = frame
                        local parts = {}
                        for _, t in ipairs(BUILD_SW_TYPES) do
                            local g = -1
                            local okGt, gt = pcall(AI.GetPrerequisiteGroups, h, t)
                            if okGt and type(gt) == "table" then g = #gt end
                            parts[#parts + 1] = string.format("%s:b=%s,g=%d",
                                t, tostring(buildable[t] == true), g)
                        end
                        dlog("BUILD_SW_DEBUG", frame, string.format(
                            "house=%s lab=true sw=false %s",
                            tostring(h:GetName()), table.concat(parts, " ")))
                    end

                    -- Naval: detect enemy fleet/yard and dry-map unavailability.
                    local enemyNaval, enemyNavalYard = 0, 0
                    for _, e in ipairs(units) do
                        if e.oh ~= h and e.oh and not util.is_neutral_house(e.oh) then
                            local okA, al = pcall(e.oh.IsAlliedWith, e.oh, h)
                            if not (okA and al == true) and typeIn(NAVAL_THREAT, e.t) then enemyNaval = enemyNaval + 1 end
                        end
                    end
                    for _, b in ipairs(buildings) do
                        if b.oh ~= h and b.oh and not util.is_neutral_house(b.oh) and typeIn(NAVAL_YARD_TYPES, b.t) then
                            local okA, al = pcall(b.oh.IsAlliedWith, b.oh, h)
                            if not (okA and al == true) then enemyNavalYard = enemyNavalYard + 1 end
                        end
                    end
                    local navalWanted = (enemyNaval + enemyNavalYard) > 0
                    local navalBlocked = false
                    if st.navalUnavailableUntil and frame < st.navalUnavailableUntil then navalBlocked = true end
                    local ownYard = (counts.GAYARD or 0) + (counts.NAYARD or 0) + (counts.YAYARD or 0)
                    if ownYard < 1 and not navalBlocked then
                        local yardBuildable = (buildable.GAYARD == true) or (buildable.NAYARD == true) or (buildable.YAYARD == true)
                        if (not yardBuildable) and frame > 3000 then
                            -- no yard buildable on this map/faction context -> dry/unsupported
                            st.navalNoBuildable = (st.navalNoBuildable or 0) + 1
                            if st.navalNoBuildable >= 2 then
                                st.navalUnavailableUntil = frame + 18000
                                navalBlocked = true
                                dlog("NAVAL_SKIP", frame, string.format("house=%s reason=no_buildable until=%d", tostring(h:GetName()), st.navalUnavailableUntil))
                            end
                        else
                            st.navalNoBuildable = 0
                        end
                    end

                    local pick, role = buildPick(h, counts, buildable, { navalWanted = navalWanted, navalBlocked = navalBlocked })
                    if pick then
                        -- Retry on the next decision window even on failure:
                        -- no per-scan retry storm.
                        st.last = frame
                        local groups = {}
                        local okG, g = pcall(AI.GetPrerequisiteGroups, h, pick)
                        if okG and type(g) == "table" then groups = g end
                        local missing = {}
                        for _, group in ipairs(groups) do
                            if type(group) == "table" and #group > 0
                                and not buildGroupSatisfied(counts, group) then
                                missing[#missing + 1] = table.concat(group, "|")
                            end
                        end
                        -- prevent repeat-spam of same type (esp. SW placement failures)
                        st.lastOrderFrame = st.lastOrderFrame or {}
                        local lastSame = st.lastOrderFrame[pick] or -99999
                        local sameCooldown = (role == "superweapon") and 1800 or 600
                        if frame - lastSame < sameCooldown then
                            st.last = frame
                        else
                        local okQ, queued = pcall(AI.QueueBuilding, h, pick)
                        if okQ and queued == true then
                            if not st.attempts then st.attempts = {} end
                            local att = st.attempts[pick]
                            if type(att) ~= "table" then att = { n = 0, frame = frame } end
                            att.n = att.n + 1
                            att.frame = frame
                            st.attempts[pick] = att
                            st.lastOrderFrame[pick] = frame
                            dlog("BUILD_ORDER", frame, string.format(
                                "house=%s role=%s type=%s prereq_ok=%s groups=%d missing=%s attempts=%d",
                                tostring(h:GetName()), role, pick,
                                (#missing == 0) and "true" or "false",
                                #groups,
                                (#missing > 0) and table.concat(missing, ",") or "-",
                                att.n))
                        else
                            dlog("BD_WHY", frame, string.format("house=%s reason=queue_failed type=%s role=%s okQ=%s queued=%s", tostring(h:GetName()), tostring(pick), tostring(role), tostring(okQ), tostring(queued)))
                            if role == "naval" and typeIn(NAVAL_YARD_TYPES, pick) then
                                st.navalFail = (st.navalFail or 0) + 1
                                if st.navalFail >= 2 then
                                    st.navalUnavailableUntil = frame + 18000
                                    dlog("NAVAL_SKIP", frame, string.format("house=%s reason=queue_failed type=%s fails=%d until=%d", tostring(h:GetName()), tostring(pick), st.navalFail, st.navalUnavailableUntil))
                                end
                            end
                        end
                        end
                    elseif frame - st.idleLogged >= BUILD_IDLE_LOG_EVERY then
                        st.idleLogged = frame
                        local credits = -1
                        if type(h.GetCredits)=="function" then local okC,c=pcall(h.GetCredits,h); if okC and type(c)=="number" then credits=c end end
                        local bnames = {}
                        for k,_ in pairs(buildable) do bnames[#bnames+1]=k end
                        table.sort(bnames)
                        local bsample = table.concat(bnames, ",")
                        if #bsample > 220 then bsample = bsample:sub(1,220) .. "..." end
                        dlog("BD_WHY", frame, string.format(
                            "house=%s reason=no_plan_item buildable=%d credits=%s buildableList=%s",
                            tostring(h:GetName()), nBuildable, tostring(credits), bsample))
                    end
                else
                    if frame - (st.busyLogged or 0) >= 3000 then
                        st.busyLogged = frame
                        local credits = -1
                        if type(h.GetCredits)=="function" then local okC,c=pcall(h.GetCredits,h); if okC and type(c)=="number" then credits=c end end
                        dlog("BD_WHY", frame, string.format("house=%s reason=busy credits=%s progType=%s", tostring(h:GetName()), tostring(credits), tostring(prog and prog.type)))
                    end
                end
            end

            -- SW readiness watch (step 2, log-only): log present/ready
            -- transitions so charge cadence is measured before step 3
            -- (squad assembly) relies on it. Poll cadence = decide window.
            if type(AI.GetSuperWeaponState) == "function"
                and frame - (st.swPoll or 0) >= BUILD_DECIDE_EVERY then
                st.swPoll = frame
                local okS, supers = pcall(AI.GetSuperWeaponState, h)
                if okS and type(supers) == "table" then
                    st.swState = supers
                    if not st.swReady then st.swReady = {} end
                    if not st.swPresent then st.swPresent = {} end
                    if not st.swPresentFrame then st.swPresentFrame = {} end
                    for _, s in ipairs(supers) do
                        if type(s) == "table" and type(s.type) == "string" then
                            -- Charge-start estimate for ready-soon math:
                            -- present rising edge timestamped this poll.
                            if s.present == true and not st.swPresent[s.type] then
                                st.swPresentFrame[s.type] = frame
                            end
                            st.swPresent[s.type] = (s.present == true)
                            local key = s.type .. ":" .. (s.ready and "1" or "0")
                                .. ":" .. (s.present and "1" or "0")
                            if st.swReady[s.type] ~= key then
                                st.swReady[s.type] = key
                                dlog("BUILD_SW_STATE", frame, string.format(
                                    "house=%s type=%s present=%s ready=%s readyFrame=%s recharge=%s",
                                    tostring(h:GetName()), s.type,
                                    tostring(s.present == true), tostring(s.ready == true),
                                    tostring(s.readyFrame), tostring(s.recharge)))
                            end
                        end
                    end
                end
            end

            -- SW squad hold removed (pressure line: no passive parking).

            -- SW fire control (step 4): vanilla auto-fire is hooked off,
            -- so launches are ours. Offensive supers fire at the densest
            -- enemy cluster over a value threshold; Iron Curtain covers
            -- the densest own cluster under nearby enemy pressure;
            -- Chronosphere follows the vanilla two-step (sphere at the
            -- squad post cell, warp at the target).
            if type(AI.FireSuperWeapon) == "function" and st.swState
                and frame - (st.swFireLast or 0) >= BUILD_DECIDE_EVERY then
                st.swFireLast = frame

                local function isEnemy(e)
                    if not e.oh or e.oh == h or not e.hasPos then return false end
                    if util.is_neutral_house(e.oh) then return false end
                    local okA, al = pcall(e.oh.IsAlliedWith, e.oh, h)
                    return not (okA and al == true)
                end

                -- Densest cluster center + summed cost within radius 10.
                local function bestCluster(pool)
                    local bestV, bestX, bestY = 0, nil, nil
                    for _, c in ipairs(pool) do
                        local v = 0
                        for _, e in ipairs(pool) do
                            if dist2(e.x, e.y, c.x, c.y) <= 100 then
                                v = v + (e.cost or 0)
                            end
                        end
                        if v > bestV then bestV, bestX, bestY = v, c.x, c.y end
                    end
                    return bestV, bestX, bestY
                end

                local function swReady(t)
                    for _, s in ipairs(st.swState) do
                        if s.type == t and s.present == true and s.ready == true
                            and s.suspended ~= true then
                            return true
                        end
                    end
                    return false
                end

                local function fullPower()
                    local okO, out = pcall(h.GetPowerOutput, h)
                    local okD, dr = pcall(h.GetPowerDrain, h)
                    return okO and okD and type(out) == "number"
                        and type(dr) == "number" and out >= dr
                end

                local firedType = nil
                local function tryFire(t, x, y)
                    local okF, res = pcall(AI.FireSuperWeapon, h, t, x, y)
                    if okF and res == true then
                        firedType = t
                        dlog("SW_FIRE", frame, string.format(
                            "house=%s type=%s at=%d,%d",
                            tostring(h:GetName()), t, x, y))
                        return true
                    end
                    return false
                end

                local enemyPool = {}
                for _, e in ipairs(units) do
                    if isEnemy(e) and not util.CIVIL_TYPES[e.t] then
                        enemyPool[#enemyPool + 1] = e
                    end
                end
                for _, b in ipairs(buildings) do
                    if isEnemy(b) then enemyPool[#enemyPool + 1] = b end
                end

                -- Chronosphere pair: sphere at own base center, warp at target.
                local sphereRec = nil
                for _, s in ipairs(st.swState) do
                    if s.type == "ChronoSphereSpecial" then sphereRec = s; break end
                end
                if sphereRec and sphereRec.ready == true
                    and st.swChronoFiredFrame ~= sphereRec.readyFrame
                    and fullPower() then
                    local eV, eX, eY = bestCluster(enemyPool)
                    if eX and eV >= 4000 then
                        -- use own base centroid as source anchor
                        local sx, sy, sc = 0, 0, 0
                        for _, b in ipairs(buildings) do
                            if b.oh == h and b.hasPos and SmartAI.isCoreBaseBuilding(b, true) then sx = sx + b.x; sy = sy + b.y; sc = sc + 1 end
                        end
                        if sc > 0 then
                            sx, sy = math.floor(sx / sc), math.floor(sy / sc)
                            if tryFire("ChronoSphereSpecial", sx, sy) then
                                st.swChronoFiredFrame = sphereRec.readyFrame
                                tryFire("ChronoWarpSpecial", eX, eY)
                            end
                        end
                    end
                end

                -- Iron Curtain: cover densest own combat cluster when
                -- enemies mass near it.
                if not firedType and swReady("IronCurtainSpecial") and fullPower() then
                    local ownPool = {}
                    for _, e in ipairs(units) do
                        if e.oh == h and e.hasPos
                            and (e.k == "unit" or e.k == "infantry")
                            and not HARVESTER_TYPES[e.t] and not MCV_TYPES[e.t] then
                            ownPool[#ownPool + 1] = e
                        end
                    end
                    local oV, oX, oY = bestCluster(ownPool)
                    if oX and oV >= 3000 then
                        local foeNear = 0
                        for _, e in ipairs(enemyPool) do
                            if dist2(e.x, e.y, oX, oY) <= 625 then
                                foeNear = foeNear + 1
                            end
                        end
                        if foeNear >= 3 then
                            tryFire("IronCurtainSpecial", oX, oY)
                        end
                    end
                end

                -- Offensive supers on the densest enemy cluster. Target
                -- pools differ per weapon: Genetic Converter only hurts
                -- infantry (firing it at a base wastes the charge - live
                -- log), Psychic Dominator only affects mobile units,
                -- Lightning Storm / Nuke hit everything.
                if not firedType and swReady("LightningStormSpecial") then
                    local eV, eX, eY = bestCluster(enemyPool)
                    if eX and eV >= 4000 then
                        tryFire("LightningStormSpecial", eX, eY)
                    end
                end
                if not firedType and swReady("NukeSpecial") then
                    local eV, eX, eY = bestCluster(enemyPool)
                    if eX and eV >= 8000 then
                        tryFire("NukeSpecial", eX, eY)
                    end
                end
                if not firedType and swReady("GeneticConverterSpecial") then
                    local infPool = {}
                    for _, e in ipairs(enemyPool) do
                        if e.k == "infantry" then infPool[#infPool + 1] = e end
                    end
                    local eV, eX, eY = bestCluster(infPool)
                    if eX and eV >= 1200 then
                        tryFire("GeneticConverterSpecial", eX, eY)
                    end
                end
                if not firedType and swReady("PsychicDominatorSpecial") then
                    local mobPool = {}
                    for _, e in ipairs(enemyPool) do
                        if e.k == "unit" or e.k == "infantry" then
                            mobPool[#mobPool + 1] = e
                        end
                    end
                    local eV, eX, eY = bestCluster(mobPool)
                    if eX and eV >= 3000 then
                        tryFire("PsychicDominatorSpecial", eX, eY)
                    end
                end
            end
        end
    end
end

return { tick = buildDirectorTick, reset = function() bdState = {} end }
end)()

-- === PRODUCTION DIRECTOR ====================================================
-- Aggressive macro: constant production, no dead-cap idle. Engine builds/exits units.
SmartAI.ProductionDirector = (function()
local pdState = {}   -- house -> state
local PD_ENABLED = true
local PD_DECIDE_EVERY = 120   -- faster decisions (4s) to keep factories hot

-- Category-verified IDs (rulesmd.ini, this mod):
--   VehicleTypes: AM1 AM2 CLG1 CLG2 APOC SREF V3 MIND BFRT TTNK DTRUCK ZEP SCHP HTNK MTNK LTNK YTNK FV HTK HUMVEE ULASHER HARV CMIN
--   AircraftTypes: ORCA BEAG
--   InfantryTypes: E1 E2 INIT SHK IVAN BORIS YURI DESO LUNR GGI CONS ENGINEER SENGINEER YENGINEER (TANY section is Soldier; not in type list but kept infantry-only)

local VEH_T3 = { "APOC","HTNK","TTNK","AM2","CLG2","AM1","CLG1","MTNK","YTNK","ULASHER","LTNK" }
local VEH_ARTY = { "V3","SREF","MIND","SCHP" }
local VEH_RAIDER = { "FV","HTK","HUMVEE","MTNK","LTNK","ULASHER","YTNK" }
local VEH_AIRWF = { "ZEP","SCHP" }

local function pdCount(counts, list)
    local n=0
    for _,t in ipairs(list) do n=n+(counts[t] or 0) end
    return n
end

local function pdPickRoundRobin(list, counts, buildable, caps, rrKey, st)
    -- rrKey rotates start index per role to avoid one-type spam.
    local n = #list
    if n == 0 then return nil end
    st.rr = st.rr or {}
    local start = (st.rr[rrKey] or 0) % n
    for off=0,n-1 do
        local i = ((start + off) % n) + 1
        local t = list[i]
        if buildable[t] then
            local cap = caps and caps[t]
            if not cap or (counts[t] or 0) < cap then
                st.rr[rrKey] = i -- next time start after this one
                return t
            end
        end
    end
    return nil
end

local function pickVehicle(counts, buildable, st, hasLab, hasRadar, refCount, credits, antiSiege, antiPsi)
    refCount = refCount or 1
    credits = credits or -1
    local highCash = credits >= 25000
    local richForT3 = (credits < 0) or (credits >= 1500)
    local harvN = (counts.HARV or 0) + (counts.CMIN or 0) + (counts.SMIN or 0)
    local targetHarv = 2
    if not highCash then
        targetHarv = math.min(6, math.max(2, refCount * 2))
    end

    local tankN = pdCount(counts, {"HTNK","MTNK","LTNK","YTNK","TTNK","APOC","BFRT","AM1","AM2","CLG1","CLG2","ULASHER","MGTK","DISK","ROBO"})
    local aaN = pdCount(counts, {"HTK","FV","YTNK"})
    local raiderN = pdCount(counts, {"FV","HTK","HUMVEE","MTNK","LTNK","ULASHER","YTNK","AM1","CLG1","MGTK","DISK","ROBO"})
    local artyN = pdCount(counts, {"V3","SREF","MIND","SCHP"})
    local zepN = counts.ZEP or 0
    local schpN = counts.SCHP or 0
    local roboN = counts.ROBO or 0

    st.combatSinceHarv = st.combatSinceHarv or 99

    -- Hard caps prevent one cheap type from monopolizing the queue.
    -- SREF/V3 capped like other glass-cannon arty to avoid 50% prism spam (mind-control fodder).
    local caps = { BFRT=2, ZEP=5, SCHP=3, DISK=5, DTRUCK=2, HTK=4, FV=5, HUMVEE=4, SREF=4, V3=4, MIND=4, ROBO=6 }

    -- Harvester: tied to refinery count, never block army.
    local needHarv = harvN < targetHarv
    local harvAllowed = needHarv and (harvN < 2 or st.combatSinceHarv >= 2)
    if harvAllowed then
        local t = pdPickRoundRobin({"HARV","CMIN","SMIN"}, counts, buildable, {HARV=6,CMIN=6,SMIN=2}, "harv", st)
        if t then st.combatSinceHarv = 0; return t, "harv" end
    end

    -- Post-Lab: do NOT fall back to T1 tank floor. Go T3 + arty + airwf immediately.
    if hasLab and richForT3 then
        local realRaiderN = pdCount(counts, {"HUMVEE","LTNK","ULASHER","AM1","CLG1","MGTK","FV","YTNK","DISK","ROBO"})
        -- keep small AA floor
        local aaWant = (tankN >= 10) and 2 or 1
        if aaN < aaWant and aaN < 4 then
            local t = pdPickRoundRobin({"HTK","FV","YTNK"}, counts, buildable, caps, "aa", st)
            if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, "aa" end
        end
        -- ensure some arty exists (capped: SREF/V3 <= 4 to avoid prism/mind-control fodder)
        if artyN < 2 then
            local t = pdPickRoundRobin({"V3","SREF","MIND","SCHP"}, counts, buildable, caps, "arty", st)
            if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, "arty" end
        end
        -- Anti-psi (Yuri): Robot Tanks are immune to mind control; favour them and hard hitters.
        if antiPsi and roboN < 4 then
            local t = pdPickRoundRobin({"ROBO","AM2","CLG2","MGTK","APOC","HTNK","SCHP"}, counts, buildable, caps, "antipsi", st)
            if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, "antipsi" end
        end
        -- Anti-siege/naval/air threat counter: prioritize flying/long-range.
        if antiSiege and (artyN < 3 or (zepN+schpN+(counts.DISK or 0)) < 2) then
            local t = pdPickRoundRobin({"SCHP","ZEP","V3","SREF","DISK","MGTK","APOC"}, counts, buildable, caps, "antisiege", st)
            if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, "antisiege" end
        end
        st.roleRR = (st.roleRR or 0) + 1
        local roles = {}
        local function addRole(name, weight) for i=1,weight do roles[#roles+1]=name end end
        addRole("t3", antiSiege and 3 or 5)
        addRole("arty", (artyN < 4) and 4 or 2)
        addRole("airwf", ((zepN+schpN+(counts.DISK or 0)) < 5) and 4 or (antiSiege and 3 or 1))
        addRole("tank", antiSiege and 1 or 2)
        addRole("raider", (realRaiderN < 4) and 2 or 1)
        if antiSiege then addRole("arty", 3); addRole("airwf", 3) end
        if antiPsi then addRole("tank", 4); addRole("t3", 2); addRole("raider", 1) end
        local role = roles[((st.roleRR - 1) % #roles) + 1] or "t3"
        local function pickRole(r)
            if r == "arty" then
                return pdPickRoundRobin({"V3","SREF","MIND","SCHP"}, counts, buildable, caps, "arty", st), "arty"
            end
            if r == "airwf" then
                return pdPickRoundRobin({"ZEP","SCHP","DISK"}, counts, buildable, caps, "airwf", st), "airwf"
            end
            if r == "raider" then
                return pdPickRoundRobin({"HUMVEE","LTNK","ULASHER","AM1","CLG1","FV","MGTK","YTNK","DISK","ROBO","HTK"}, counts, buildable, caps, "raider", st), "raider"
            end
            if r == "tank" then
                if antiPsi then
                    return pdPickRoundRobin({"ROBO","HTNK","MTNK","TTNK","AM2","CLG2","AM1","CLG1","YTNK","ULASHER","MGTK"}, counts, buildable, caps, "tank_psi", st), "tank"
                end
                return pdPickRoundRobin({"HTNK","MTNK","TTNK","AM1","CLG1","YTNK","ULASHER","MGTK","ROBO"}, counts, buildable, caps, "tank", st), "tank"
            end
            -- t3
            if antiPsi then
                return pdPickRoundRobin({"ROBO","APOC","AM2","CLG2","MGTK","HTNK","SREF","TTNK","ULASHER","ZEP","SCHP","DISK","BFRT","V3","MIND"}, counts, buildable, caps, "t3_psi", st), "t3"
            end
            return pdPickRoundRobin({"APOC","AM2","CLG2","SREF","MGTK","V3","MIND","TTNK","ULASHER","ZEP","SCHP","HTNK","DISK","BFRT","ROBO"}, counts, buildable, caps, "t3", st), "t3"
        end
        local t, rr = pickRole(role)
        if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, rr end
        for _, r in ipairs({"t3","tank","arty","airwf","raider"}) do
            t, rr = pickRole(r)
            if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, rr end
        end
        -- last resort: any combat
        local tt = pdPickRoundRobin({"APOC","V3","SCHP","ZEP","HTNK","SREF","MGTK","AM2","CLG2","MIND","ULASHER","YTNK","DISK","HTK","FV","ROBO"}, counts, buildable, caps, "fallback", st)
        if tt then st.combatSinceHarv = st.combatSinceHarv + 1; return tt, "fallback" end
        if needHarv then
            tt = pdPickRoundRobin({"HARV","CMIN","SMIN"}, counts, buildable, {HARV=6,CMIN=6,SMIN=2}, "harv_fallback", st)
            if tt then st.combatSinceHarv = 0; return tt, "harv" end
        end
        return nil, nil
    end

    -- Pre-Lab branch (no Lab / no money for T3 push)
    local realRaiderN = pdCount(counts, {"HUMVEE","LTNK","ULASHER","AM1","CLG1","MGTK","FV","YTNK","DISK"})
    local aaWant = 1
    if tankN >= 5 then aaWant = 2 end
    if tankN >= 12 then aaWant = 3 end
    if tankN >= 20 then aaWant = 4 end
    local aaCapTotal = 6
    if aaN < aaWant and aaN < aaCapTotal then
        local t = pdPickRoundRobin({"HTK","FV","YTNK"}, counts, buildable, caps, "aa", st)
        if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, "aa" end
    end

    local basicTanks = {"HTNK","MTNK","YTNK","LTNK","ULASHER","AM1","CLG1","TTNK","MGTK","DISK"}
    if tankN < 4 then
        local t = pdPickRoundRobin(basicTanks, counts, buildable, caps, "tank_early", st)
        if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, "tank" end
    end

    if realRaiderN < 2 then
        local t = pdPickRoundRobin({"HUMVEE","LTNK","ULASHER","AM1","CLG1","FV","MGTK","YTNK","DISK"}, counts, buildable, caps, "raider", st)
        if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, "raider" end
    end

    local artyAllowed = hasLab or hasRadar
    if artyAllowed and artyN < 2 then
        local t = pdPickRoundRobin({"V3","SREF","MIND","SCHP"}, counts, buildable, caps, "arty", st)
        if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, "arty" end
    end

    st.roleRR = (st.roleRR or 0) + 1
    local roles = {}
    local function addRole(name, weight) for i=1,weight do roles[#roles+1]=name end end
    addRole("tank", 5)
    addRole("raider", (realRaiderN < 5) and 2 or 1)
    if artyAllowed then addRole("arty", (artyN < 4) and 3 or 2) end
    addRole("tank", 2)
    local role = roles[((st.roleRR - 1) % #roles) + 1] or "tank"
    local function pickRole(r)
        if r == "arty" and artyAllowed then
            return pdPickRoundRobin({"V3","SREF","MIND","SCHP"}, counts, buildable, caps, "arty", st), "arty"
        end
        if r == "raider" then
            return pdPickRoundRobin({"HUMVEE","LTNK","ULASHER","AM1","CLG1","FV","MGTK","YTNK","DISK","HTK"}, counts, buildable, caps, "raider", st), "raider"
        end
        return pdPickRoundRobin(basicTanks, counts, buildable, caps, "tank", st), "tank"
    end
    local t, rr = pickRole(role)
    if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, rr end
    for _, r in ipairs({"tank","raider","arty"}) do
        t, rr = pickRole(r)
        if t then st.combatSinceHarv = st.combatSinceHarv + 1; return t, rr end
    end
    local tt = pdPickRoundRobin({"HTNK","MTNK","V3","SREF","HTK","FV","LTNK","YTNK","ULASHER","MGTK","DISK"}, counts, buildable, caps, "fallback", st)
    if tt then st.combatSinceHarv = st.combatSinceHarv + 1; return tt, "fallback" end
    if needHarv then
        tt = pdPickRoundRobin({"HARV","CMIN","SMIN"}, counts, buildable, {HARV=6,CMIN=6,SMIN=2}, "harv_fallback", st)
        if tt then st.combatSinceHarv = 0; return tt, "harv" end
    end
    return nil, nil
end

local function productionDirectorTick(frame, aiHouses, units, buildings)
    if not PD_ENABLED then return end
    if type(AI) ~= "table"
        or type(AI.BeginUnitProduction) ~= "function"
        or type(AI.GetBuildableUnits) ~= "function"
        or type(AI.GetUnitConstructionProgress) ~= "function" then
        return
    end

    for _, h in ipairs(aiHouses) do
        local st = pdState[h]
        if not st then
            st = { last = frame - PD_DECIDE_EVERY, lastType = nil, idleLogged = frame - 1800,
                   pendingInf = {}, lastInf = frame - PD_DECIDE_EVERY, lastAir = frame - PD_DECIDE_EVERY, rr = {} }
            pdState[h] = st
        end

        -- Brief release window lets engine initialize shipyard factory (factory=0x0 fix, see 0.6.1).
        if not (st.navalReleaseUntil and frame < st.navalReleaseUntil) then
            pcall(AI.SetConstructionControl, h, true)
        end

        -- VEHICLES
        if frame - (st.last or 0) >= PD_DECIDE_EVERY then
            local prog
            pcall(function() prog = AI.GetUnitConstructionProgress(h) end)
            local busy = prog and prog.busy == true
            if not busy then
                local counts = {}
                for _, e in ipairs(units) do
                    if e.oh == h then
                        local key = e.t:match("%-(.+)$") or e.t
                        counts[key] = (counts[key] or 0) + 1
                    end
                end
                local buildable = {}
                local okB, list = pcall(AI.GetBuildableUnits, h)
                if okB and type(list) == "table" then
                    for _, id in ipairs(list) do buildable[id] = true end
                end
                if not st.pdCapLogged and okB and type(list) == "table" and #list > 0 then
                    st.pdCapLogged = true
                    local names = {}
                    for _, id in ipairs(list) do names[#names+1] = tostring(id) end
                    table.sort(names)
                    dlog("PD_CAP", frame, string.format("house=%s buildableUnits=%s", tostring(safeName(h)), table.concat(names, ",")))
                end

                local hasLab = false
                local hasRadar = false
                local refCount = 0
                for _, b in ipairs(buildings) do
                    if b.oh == h then
                        local bt=b.t
                        if bt=="GATECH" or bt=="NATECH" or bt=="YATECH" then hasLab=true end
                        if bt=="GAAIRC" or bt=="NARADR" or bt=="NAPSIS" or bt=="AMRADR" or bt=="GASPYSAT" or bt=="RADR" then hasRadar=true end
                        if bt=="GAREFN" or bt=="NAREFN" or bt=="YAREFN" or bt=="SMIN" then refCount = refCount + 1 end
                    end
                end

                local credits = -1
                if type(h.GetCredits) == "function" then local okC,c=pcall(h.GetCredits,h); if okC and type(c)=="number" then credits=c end end
                local hk = tostring(safeName(h) or "house")
                local atkSt = SmartAI._atk and SmartAI._atk[hk] or nil
                local antiSiege = atkSt and (atkSt.needAntiSiegeUntil or 0) >= frame
                local antiPsi = atkSt and (atkSt.needAntiPsiUntil or 0) >= frame
                local pick, role = pickVehicle(counts, buildable, st, hasLab, hasRadar, refCount, credits, antiSiege, antiPsi)
                if pick then
                    local okQ, queued = pcall(AI.BeginUnitProduction, h, pick)
                    if okQ and queued == true then
                        st.last = frame
                        st.lastType = pick
                        dlog("BUILD_UNIT", frame, string.format("house=%s role=%s type=%s", tostring(safeName(h)), tostring(role), pick))
                    else
                        dlog("BUILD_UNIT_FAIL", frame, string.format("house=%s role=%s type=%s queued=%s", tostring(safeName(h)), tostring(role), pick, tostring(queued)))
                    end
                elseif frame - (st.idleLogged or 0) >= 1800 then
                    st.idleLogged = frame
                    local nb = 0; for _ in pairs(buildable) do nb = nb + 1 end
                    dlog("BUILD_UNIT_IDLE", frame, string.format("house=%s buildable=%d busy=%s", tostring(safeName(h)), nb, tostring(prog and prog.busy or false)))
                end
            end
        end

        -- INFANTRY
        if type(AI.BeginInfantryProduction) == "function"
            and frame - (st.lastInf or 0) >= PD_DECIDE_EVERY then
            local progI
            pcall(function() progI = AI.GetInfantryConstructionProgress(h) end)
            if not (progI and progI.busy == true) then
                local countsI = {}
                local totalInf = 0
                for _, e in ipairs(units) do
                    if e.oh == h and e.kind == "infantry" then
                        local key = e.t:match("%-(.+)$") or e.t
                        countsI[key] = (countsI[key] or 0) + 1
                        totalInf = totalInf + 1
                    end
                end
                if st.pendingInf then
                    for pType, pFrame in pairs(st.pendingInf) do
                        if frame - pFrame < 3600 then countsI[pType] = (countsI[pType] or 0) + 1; totalInf = totalInf + 1 end
                    end
                end
                local basic = (countsI.E1 or 0) + (countsI.E2 or 0) + (countsI.INIT or 0) + (countsI.CONS or 0) + (countsI.FLAKT or 0)
                local spec  = (countsI.SHK or 0) + (countsI.DESO or 0) + (countsI.GGI or 0) + (countsI.IVAN or 0) + (countsI.LUNR or 0)
                local eng   = (countsI.ENGINEER or 0) + (countsI.SENGINEER or 0) + (countsI.YENGINEER or 0)
                local heroes= (countsI.TANY or 0) + (countsI.BORIS or 0) + (countsI.YURI or 0) + (countsI.YURIPR or 0)
                local buildableI = {}
                local okBI, listI = pcall(AI.GetBuildableInfantry, h)
                if okBI and type(listI) == "table" then for _, id in ipairs(listI) do buildableI[id] = true end end
                local pickI, roleI = nil, nil
                if totalInf < 20 then
                    st.lastEngineerOrder = st.lastEngineerOrder or -99999
                    st.heroOrder = st.heroOrder or {}
                    local hk = tostring(safeName(h) or "house")
                    local atkSt = SmartAI._atk and SmartAI._atk[hk] or nil
                    local antiPsi = atkSt and (atkSt.needAntiPsiUntil or 0) >= frame
                    local engCooldown = (frame - st.lastEngineerOrder) < 1800
                    local pendingInf = st.pendingInf or {}
                    local function pendingCount(t) return (pendingInf[t] and frame - pendingInf[t] < 1800) and 1 or 0 end
                    if eng >= 1 or engCooldown or (pendingCount("ENGINEER")+pendingCount("SENGINEER")+pendingCount("YENGINEER")) >= 1 then
                        buildableI["ENGINEER"]=nil; buildableI["SENGINEER"]=nil; buildableI["YENGINEER"]=nil
                    end
                    if basic >= 12 then for _,t in ipairs({"E1","E2","INIT","CONS","FLAKT"}) do buildableI[t]=nil end end
                    if spec >= 6 then for _,t in ipairs({"SHK","IVAN","DESO","GGI","LUNR"}) do buildableI[t]=nil end end
                    local snipeN = (countsI.SNIPE or 0)
                    if (not antiPsi) or snipeN >= 4 then buildableI["SNIPE"] = nil end
                    -- Heroes: max 1 alive per type + cooldown 2400f + pending guard.
                    for _,t in ipairs({"TANY","BORIS","YURI","YURIPR"}) do
                        local lastH = st.heroOrder[t] or -99999
                        local heroCd = (frame - lastH) < 2400
                        if (countsI[t] or 0) >= 1 or heroCd or pendingCount(t) >= 1 then buildableI[t] = nil end
                    end
                    local infPlanCapped = {
                        { role="engineer", want=1,  types={"ENGINEER","SENGINEER","YENGINEER"} },
                        { role="basic",    want=12, types={"E1","E2","INIT","CONS","FLAKT"} },
                        { role="special",  want=6,  types={"SHK","IVAN","DESO","GGI","LUNR"} },
                        { role="hero",     want=1,  types={"TANY","BORIS","YURI","YURIPR"} },
                    }
                    if antiPsi and snipeN < 4 and buildableI["SNIPE"] then
                        table.insert(infPlanCapped, 2, { role="sniper", want=4, types={"SNIPE"} })
                    end
                    for _, item in ipairs(infPlanCapped) do
                        local n = pdCount(countsI, item.types)
                        if n < item.want then
                            pickI = pdPickRoundRobin(item.types, countsI, buildableI, nil, "inf_"..item.role, st)
                            if pickI then roleI = item.role; break end
                        end
                    end
                    -- no infinite fallback cycle: if caps reached, produce nothing.
                end
                if pickI then
                    local okQI, qI = pcall(AI.BeginInfantryProduction, h, pickI)
                    if okQI and qI == true then
                        st.lastInf = frame
                        st.pendingInf = st.pendingInf or {}
                        st.pendingInf[pickI] = frame
                        if pickI=="ENGINEER" or pickI=="SENGINEER" or pickI=="YENGINEER" then st.lastEngineerOrder = frame end
                        if pickI=="TANY" or pickI=="BORIS" or pickI=="YURI" or pickI=="YURIPR" then st.heroOrder = st.heroOrder or {}; st.heroOrder[pickI] = frame end
                        dlog("BUILD_INF", frame, string.format("house=%s role=%s type=%s totalInf=%d", tostring(safeName(h)), tostring(roleI), pickI, totalInf))
                    end
                end
            end
        end

        -- AIRCRAFT (AircraftTypes only: ORCA/BEAG). Queue only when not busy.
        if type(AI.BeginAircraftProduction) == "function"
            and frame - (st.lastAir or 0) >= PD_DECIDE_EVERY then
            local progA
            pcall(function() progA = AI.GetAircraftConstructionProgress(h) end)
            if not (progA and progA.busy == true) then
                local countsA = {}
                for _, e in ipairs(units) do
                    if e.oh == h then local key=e.t:match("%-(.+)$") or e.t; countsA[key]=(countsA[key] or 0)+1 end
                end
                local airN = (countsA.ORCA or 0) + (countsA.BEAG or 0)
                local buildableA = {}
                local okBA, listA = pcall(AI.GetBuildableAircraft, h)
                if okBA and type(listA) == "table" then for _, id in ipairs(listA) do buildableA[id] = true end end
                local hkA = tostring(safeName(h) or "house")
                local atkStA = SmartAI._atk and SmartAI._atk[hkA] or nil
                local antiSiegeA = atkStA and (atkStA.needAntiSiegeUntil or 0) >= frame
                local airCap = antiSiegeA and 6 or 4
                if airN < airCap then
                    local pickA = pdPickRoundRobin({"ORCA","BEAG"}, countsA, buildableA, {ORCA=airCap,BEAG=airCap}, "air", st)
                    if pickA then
                        local okQA, qA = pcall(AI.BeginAircraftProduction, h, pickA)
                        if okQA and qA == true then
                            st.lastAir = frame
                            dlog("BUILD_AIR", frame, string.format("house=%s type=%s airN=%d", tostring(safeName(h)), pickA, airN))
                        end
                    end
                end
            end
        end

        -- NAVAL (shipyard queue, independent from WF). Uses AI.QueueUnit (archive-proven).
        do
            local hasYardN = false
            for _, b in ipairs(buildings) do
                if b.oh == h and typeIn(NAVAL_YARD_TYPES, b.t) then hasYardN = true break end
            end
            if hasYardN and type(AI.QueueUnit) == "function" and type(AI.GetBuildableUnits) == "function"
                and frame - (st.lastNaval or 0) >= 240
                and not (st.navalQueueDisabledUntil and frame < st.navalQueueDisabledUntil) then
                st.lastNaval = frame
                st.pendingNaval = st.pendingNaval or {}
                local nCounts, ownShips = {}, 0
                local eShips, eYards = 0, 0
                for _, e in ipairs(units) do
                    local key = e.t:match("%%-(.+)$") or e.t
                    if typeIn(NAVAL_TYPES, key) then
                        if e.oh == h then
                            nCounts[key] = (nCounts[key] or 0) + 1
                            ownShips = ownShips + 1
                        elseif e.oh and not util.is_neutral_house(e.oh) then
                            local okA, al = pcall(e.oh.IsAlliedWith, e.oh, h)
                            if not (okA and al == true) then eShips = eShips + 1 end
                        end
                    end
                end
                for _, b in ipairs(buildings) do
                    if b.oh and b.oh ~= h and typeIn(NAVAL_YARD_TYPES, b.t) and not util.is_neutral_house(b.oh) then
                        local okA, al = pcall(b.oh.IsAlliedWith, b.oh, h)
                        if not (okA and al == true) then eYards = eYards + 1 end
                    end
                end
                for pType, pFrame in pairs(st.pendingNaval) do
                    if frame - pFrame < 3600 then
                        nCounts[pType] = (nCounts[pType] or 0) + 1
                        ownShips = ownShips + 1
                    else
                        st.pendingNaval[pType] = nil
                    end
                end
                local threatSea = (eShips + eYards) > 0
                local escortWant = threatSea and 6 or 3
                local siegeWant  = threatSea and 4 or 2
                local function nCount(list)
                    local n = 0
                    for _, t in ipairs(list) do n = n + (nCounts[t] or 0) end
                    return n
                end
                local escortN = nCount({"DEST","SUB","HYD","BSUB","AEGIS","SQD","DLPH","CDEST","YHVR"})
                local siegeN  = nCount({"DRED","CARRIER","BSUB","SDREAD","ADREAD"})
                local buildShips = {}
                local okB, listB = pcall(AI.GetBuildableUnits, h)
                if okB and type(listB) == "table" then
                    for _, id in ipairs(listB) do
                        local k = tostring(id):match("%%-(.+)$") or tostring(id)
                        if typeIn(NAVAL_COMBAT, k) then buildShips[k] = id end
                    end
                end
                local pickN, roleN = nil, nil
                local plan
                if threatSea and escortN < escortWant then
                    plan = {{role="escort", types={"SUB","DEST","HYD","AEGIS","SQD","DLPH","BSUB","CDEST","YHVR"}}}
                elseif siegeN < siegeWant then
                    plan = {{role="siege", types={"DRED","CARRIER","BSUB","SDREAD","ADREAD"}}}
                elseif escortN < escortWant then
                    plan = {{role="escort", types={"DEST","SUB","HYD","BSUB","AEGIS","SQD","DLPH","CDEST","YHVR"}}}
                end
                if plan then
                    for _, item in ipairs(plan) do
                        for _, t in ipairs(item.types) do
                            local real = buildShips[t]
                            if real then pickN = real; roleN = item.role break end
                        end
                        if pickN then break end
                    end
                end
                if pickN then
                    local okQ, q = pcall(AI.QueueUnit, h, pickN)
                    if okQ and q == true then
                        st.pendingNaval[pickN] = frame
                        st.navalRejectStreak = 0
                        local hkN = tostring(safeName(h) or "house")
                        local kpiN = SmartAI._kpi and SmartAI._kpi[hkN]
                        if kpiN then kpiN.navalQueued = (kpiN.navalQueued or 0) + 1 end
                        dlog("NAVAL_QUEUE", frame, string.format("house=%s role=%s type=%s ownShips=%d eShips=%d eYards=%d escort=%d/%d siege=%d/%d", tostring(safeName(h)), tostring(roleN), tostring(pickN), ownShips, eShips, eYards, escortN, escortWant, siegeN, siegeWant))
                    else
                        st.navalRejectStreak = (st.navalRejectStreak or 0) + 1
                        if st.navalRejectStreak >= 3 then
                            st.navalQueueDisabledUntil = frame + 9000
                            -- Release control briefly so engine can initialize shipyard Primary_ForShips
                            -- (factory=0x0 rejection fix; mirrors 0.6.1 "release window" idea).
                            st.navalReleaseUntil = frame + 300
                            pcall(AI.SetConstructionControl, h, false)
                            dlog("NAVAL_RELEASE", frame, string.format("house=%s type=%s streak=%d disableUntil=%d", tostring(safeName(h)), tostring(pickN), st.navalRejectStreak, st.navalQueueDisabledUntil))
                            st.navalRejectStreak = 0
                        end
                    end
                end
            end
        end
    end
end

return { tick = productionDirectorTick, reset = function() pdState = {} end }
end)()

-- === 3-FLANK PRESSURE ATTACK DIRECTOR + ARTILLERY KITE + KPI ================
SmartAI._atk = SmartAI._atk or {}   -- houseKey -> state
SmartAI._kite = SmartAI._kite or {} -- unitId -> {last=frame}
SmartAI._kpi = SmartAI._kpi or {}   -- houseKey -> counters

local ATK_EVAL_EVERY = 450
local FRONT_MIN_READY = 0.65
local FRONT_TIMEOUT = 450
local FRONT_MIN_UNITS = 6
local FRONT_COOLDOWN = 900
local FLANK_EVERY_MIN = 1800
local FLANK_EVERY_MAX = 2100
local FLANK_MIN_UNITS = 4
local FLANK_MAX_UNITS = 5
local FLANK_COOLDOWN = 1800
local AIR_MIN_UNITS = 3 -- ORCA/BEAG pack; ZEP/SCHP handled separately (min 2)
local AIR_MAX_UNITS = 6
local AIR_COOLDOWN = 900
local DEFENSE_R = 18
local KITE_THREAT_R = 9
local KITE_SAFE_R = 12
local KITE_STEP = 8
local KITE_EVERY = 75

local function houseKey(h)
    local ok, n = pcall(h.GetName, h)
    if ok and n then return tostring(n) end
    return tostring(h)
end

local function getAtkState(hk)
    local st = SmartAI._atk[hk]
    if not st then
        st = { front={}, flank={}, air={}, lastFront= -99999, lastFlank= -99999, lastAir= -99999,
               flankSide=1, frontGatherStart=0, frontGathering=false, frontPool={},
               flankPool={}, airPool={}, nextFlankAt=0 }
        SmartAI._atk[hk] = st
    end
    return st
end

local function getKpi(hk)
    local st = SmartAI._kpi[hk]
    if not st then
        st = { front=0, flank=0, air=0, kite=0, naval=0, zep=0, navalQueued=0, built=0, lost=0, lastUnits=0, wfIdle=0, wfTicks=0, lastKpi=0 }
        SmartAI._kpi[hk] = st
    end
    return st
end

local function cleanDeadPool(pool, byId)
    local out = {}
    for _, id in ipairs(pool) do
        if byId[id] and byId[id].kind == "unit" then out[#out+1] = id end
    end
    return out
end

local function poolMembers(pool, byId)
    local out = {}
    for _, id in ipairs(pool) do local e = byId[id]; if e then out[#out+1] = e end end
    return out
end

local function markAssigned(assigned, pool)
    for _, id in ipairs(pool) do assigned[id] = true end
end

local function centroid(list)
    local sx,sy,n=0,0,0
    for _,e in ipairs(list) do if e.hasPos then sx=sx+e.x; sy=sy+e.y; n=n+1 end end
    if n==0 then return nil,nil,0 end
    return sx/n, sy/n, n
end

local function nearestEnemyBuilding(enemyBuildings, x, y, preferCore)
    local best, bd = nil, nil
    for _, b in ipairs(enemyBuildings) do
        if b.hasPos then
            local core = SmartAI.isCoreBaseBuilding(b, true)
            if (not preferCore) or core or best == nil then
                local d = dist2(x,y,b.x,b.y)
                local bonus = (core and preferCore) and 0 or 1000000
                local score = d + bonus
                if not best or score < best then best = score; bd = b end
            end
        end
    end
    if not bd and preferCore then
        return nearestEnemyBuilding(enemyBuildings, x, y, false)
    end
    return bd
end

local function nearestEnemyRefineryOrPower(enemyBuildings, x, y)
    local best, bd = nil, nil
    for _, b in ipairs(enemyBuildings) do
        if b.hasPos then
            local t = b.t
            local isEco = (t=="GAREFN" or t=="NAREFN" or t=="YAREFN" or t=="SMIN")
            local isPwr = (t=="GAPOWR" or t=="NAPOWR" or t=="YAPOWR" or t=="NANRCT")
            if isEco or isPwr then
                local d = dist2(x,y,b.x,b.y) - (isEco and 5000 or 0)
                if not best or d < best then best = d; bd = b end
            end
        end
    end
    return bd
end

local function nearestEnemyHarvester(enemyUnits, x, y)
    local best, be = nil, nil
    for _, e in ipairs(enemyUnits) do
        if e.hasPos and typeIn(HARVESTER_TYPES, e.t) then
            local d = dist2(x,y,e.x,e.y)
            if not best or d < best then best=d; be=e end
        end
    end
    return be
end

local function nearestEnemyPower(enemyBuildings, x, y)
    local best, bd = nil, nil
    for _, b in ipairs(enemyBuildings) do
        if b.hasPos then
            local t=b.t
            if t=="GAPOWR" or t=="NAPOWR" or t=="YAPOWR" or t=="NANRCT" then
                local d=dist2(x,y,b.x,b.y)
                if not best or d < best then best=d; bd=b end
            end
        end
    end
    return bd
end

local function clampCell(x, y)
    return clamp(math.floor(x), 2, 510), clamp(math.floor(y), 2, 510)
end

local function sideWaypoint(sx, sy, tx, ty, side, offset)
    local dx, dy = tx - sx, ty - sy
    local len = math.sqrt(dx*dx + dy*dy)
    if len < 1 then return tx, ty end
    -- perpendicular
    local px, py = -dy / len, dx / len
    local mx, my = (sx + tx) * 0.5, (sy + ty) * 0.5
    local wx, wy = mx + px * offset * side, my + py * offset * side
    return clampCell(wx, wy)
end

local function issueAttackOrMove(e, target, tx, ty)
    if not canIssue(e) then return false end
    if target and target.u then
        local ok = pcall(e.u.Attack, e.u, target.u)
        if ok then return true end
    end
    if tx and ty then
        return orderMove(e, tx, ty)
    end
    return false
end

local function chooseFrontTarget(enemyBuildings, enemyUnits, sx, sy)
    local b = nearestEnemyBuilding(enemyBuildings, sx, sy, true)
    if b then return b, b.x, b.y end
    local h = nearestEnemyHarvester(enemyUnits, sx, sy)
    if h then return h, h.x, h.y end
    return nil, nil, nil
end

local function chooseFlankTarget(enemyBuildings, enemyUnits, sx, sy)
    local h = nearestEnemyHarvester(enemyUnits, sx, sy)
    if h then return h, h.x, h.y, "harvester" end
    -- oil derricks / eco buildings (CA* oil derricks are buildings with CA prefix often not in this list, but refineries/power are)
    local best, bd = nil, nil
    for _, b in ipairs(enemyBuildings) do
        if b.hasPos then
            local t = b.t or ""
            local isRef = (t=="GAREFN" or t=="NAREFN" or t=="YAREFN" or t=="SMIN")
            local isDer = t:sub(1,2)=="CA"
            local isPwr = (t=="GAPOWR" or t=="NAPOWR" or t=="YAPOWR" or t=="NANRCT")
            local pri = isRef and 0 or (isDer and 1 or (isPwr and 2 or 9))
            if pri < 9 then
                local d = dist2(sx,sy,b.x,b.y) + pri*4000
                if not best or d < best then best=d; bd=b end
            end
        end
    end
    if bd then return bd, bd.x, bd.y, "eco" end
    local b = nearestEnemyBuilding(enemyBuildings, sx, sy, false)
    if b then return b, b.x, b.y, "building" end
    return nil, nil, nil, "none"
end

local function isFastFlanker(e)
    if not isGroundCombat(e) then return false end
    local t = e.t
    if t=="FV" or t=="LTNK" or t=="HUMVEE" or t=="YTNK" or t=="AM1" or t=="CLG1" then return true end
    -- fallback: cheaper/faster-ish non-arty non-heavy by cost heuristic
    if typeIn(KITE_TYPES, t) then return false end
    if t=="MTNK" or t=="HTNK" or t=="TTNK" or t=="APOC" or t=="BFRT" or t=="SREF" or t=="V3" or t=="MIND" then return false end
    return (e.cost or 0) > 0 and (e.cost or 0) <= 900
end

local function isFrontArty(e)
    local t = e.t
    return t=="V3" or t=="SREF" or t=="SCHP" or t=="MIND" or t=="DTRUCK"
end
local function isFrontLine(e)
    if not isGroundCombat(e) then return false end
    if isFrontArty(e) then return false end
    if typeIn(AIR_TYPES, e.t) then return false end
    return true
end
local function isAAUnit(e)
    local t=e.t; return t=="HTK" or t=="FV" or t=="YTNK" or t=="IFV" or t=="E1" or t=="E2" or t=="INIT" end

local function hasFactoryProgress(prog)
    return prog and prog.busy == true
end

local function countType(units, owner, setOrName)
    local n=0
    for _,e in ipairs(units) do
        if e.oh == owner then
            if type(setOrName) == "string" then
                if e.t == setOrName then n=n+1 end
            else
                if typeIn(setOrName, e.t) then n=n+1 end
            end
        end
    end
    return n
end

local function getHouses(units, buildings)
    local list = {}
    local humanPlayer = nil
    pcall(function()
        if World and World.GetHumanPlayer then humanPlayer = World.GetHumanPlayer() end
    end)
    local function isHumanHouse(h)
        if not h then return false end
        local ok, v = pcall(h.IsHuman, h)
        if ok then return v == true end
        local ok2, v2 = pcall(h.IsControlledByHuman, h)
        if ok2 then return v2 == true end
        return false
    end
    local function alliedToHuman(h)
        if not h or not humanPlayer then return false end
        local ok, v = pcall(h.IsAlliedWith, h, humanPlayer)
        return ok and v == true
    end
    -- Preferred: engine house list (matches 0.6.1 working pattern).
    local okN, n = pcall(function() return House and House.GetCount and House.GetCount() end)
    if okN and type(n) == "number" then
        for idx = 0, n - 1 do
            local okH, h = pcall(House.GetByIndex, idx)
            if okH and h and (not isHumanHouse(h)) and (not alliedToHuman(h)) and (not isNeutralHouse(h)) then
                list[#list+1] = h
            end
        end
    end
    if #list > 0 then return list end
    -- Fallback: infer from snapshot owners.
    local seen = {}
    for _, arr in ipairs({units, buildings}) do
        for _, e in ipairs(arr) do
            local h = e.oh
            if h and not seen[h] and (not isHumanHouse(h)) and (not isNeutralHouse(h)) then
                seen[h] = true; list[#list+1] = h
            end
        end
    end
    return list
end

local function collectHouseLists(h, units, buildings)
    local ownU, ownB = {}, {}
    for _,e in ipairs(units) do if e.oh == h then ownU[#ownU+1]=e end end
    for _,b in ipairs(buildings) do if b.oh == h then ownB[#ownB+1]=b end end
    return ownU, ownB
end

local function baseCenter(ownB)
    local sx,sy,n=0,0,0
    local hasCore=false
    for _,b in ipairs(ownB) do
        if b.hasPos and SmartAI.isCoreBaseBuilding(b, true) then hasCore=true break end
    end
    for _,b in ipairs(ownB) do
        if b.hasPos and SmartAI.isCoreBaseBuilding(b, hasCore) then
            sx=sx+b.x; sy=sy+b.y; n=n+1
        end
    end
    if n==0 then
        for _,b in ipairs(ownB) do if b.hasPos then sx=sx+b.x; sy=sy+b.y; n=n+1 end end
    end
    if n==0 then return nil,nil end
    return sx/n, sy/n
end

local function enemyFor(h, units, buildings, alliedCache)
    local eu, eb = {}, {}
    for _,e in ipairs(units) do if isEnemy(e.oh, h, alliedCache) then eu[#eu+1]=e end end
    for _,b in ipairs(buildings) do if isEnemy(b.oh, h, alliedCache) then eb[#eb+1]=b end end
    return eu, eb
end

local function refreshKpiForHouse(hk, ownU, ownB, frame)
    local k = getKpi(hk)
    -- lost count approximation: if combat units decreased since last sample
    local combat=0
    for _,e in ipairs(ownU) do if isCombatUnit(e) then combat=combat+1 end end
    if k.lastUnits > 0 and combat < k.lastUnits then k.lost = k.lost + (k.lastUnits - combat) end
    k.lastUnits = combat
    if frame - k.lastKpi >= 3000 then
        k.lastKpi = frame
        return true, combat
    end
    return false, combat
end

function SmartAI.Update(frame)
    local scanEvery = tickScanEvery()
    if frame - lastScanFrame < scanEvery then return end
    lastScanFrame = frame
    scanCounter = scanCounter + 1

    local units, buildings = {}, {}
    local byId = {}

    local seenIds = {}
    local function addSnap(u, kindHint, into)
        local e = snapOf(u, kindHint)
        if not e or not e.id then return end
        if seenIds[e.id] then return end
        seenIds[e.id] = true
        byId[e.id] = e
        into[#into+1] = e
    end
    -- Gather units/infantry/aircraft (robust across LuaAPI variants).
    local okU, unitList = pcall(function() return World and World.GetUnits and World.GetUnits() end)
    if okU and type(unitList) == "table" then
        for _, u in ipairs(unitList) do addSnap(u, "unit", units) end
    end
    local okI, infList = pcall(function() return World and World.GetInfantry and World.GetInfantry() end)
    if okI and type(infList) == "table" then
        for _, u in ipairs(infList) do addSnap(u, "infantry", units) end
    end
    local okA, airList = pcall(function() return World and World.GetAircraft and World.GetAircraft() end)
    if okA and type(airList) == "table" then
        for _, u in ipairs(airList) do addSnap(u, "aircraft", units) end
    end
    -- Gather buildings
    local okB, bldList = pcall(function() return World and World.GetBuildings and World.GetBuildings() end)
    if okB and type(bldList) == "table" then
        for _, b in ipairs(bldList) do addSnap(b, "building", buildings) end
    end

    local aiHouses = getHouses(units, buildings)
    -- cache for tickScanEvery
    for k in pairs(aiHousesCache) do aiHousesCache[k] = nil end
    for _, h in ipairs(aiHouses) do aiHousesCache[h] = true end

    local alliedCache = {}

    -- Directors (shared control gate is inside directors in this base)
    local okBD, errBD = pcall(function() SmartAI.BuildDirector.tick(frame, aiHouses, units, buildings) end)
    if not okBD then dlog("ERR", frame, "BuildDirector tick failed: " .. tostring(errBD)) end
    local okPD, errPD = pcall(function() SmartAI.ProductionDirector.tick(frame, aiHouses, units, buildings) end)
    if not okPD then dlog("ERR", frame, "ProductionDirector tick failed: " .. tostring(errPD)) end

    for _, h in ipairs(aiHouses) do
        local hk = houseKey(h)
        local P = paramsFor(h)
        local ownU, ownB = collectHouseLists(h, units, buildings)
        local enemyU, enemyB = enemyFor(h, units, buildings, alliedCache)
        local bx, by = baseCenter(ownB)

        -- O(1) assignment set (vectors + local defense claims)
        local st = getAtkState(hk)
        st.front = cleanDeadPool(st.front, byId)
        st.flank = cleanDeadPool(st.flank, byId)
        st.air   = cleanDeadPool(st.air, byId)
        local assigned = {}
        markAssigned(assigned, st.front)
        markAssigned(assigned, st.flank)
        markAssigned(assigned, st.air)

        -- Engineer capture: nearest neutral oil derrick / tech building (early game).
        do
            local eng = nil
            for _, e in ipairs(ownU) do
                if typeIn(ENGINEER_TYPES, e.t) and unitIdle(e) then eng = e; break end
            end
            if eng and eng.hasPos then
                local bestD, bestB = nil, nil
                for _, b in ipairs(buildings) do
                    if b.hasPos and b.oh and isNeutralHouse(b.oh) then
                        local t = b.t or ""
                        if t:sub(1,2) == "CA" or t == "CAAIRP" or t == "CAOILD" then
                            local d = dist2(eng.x,eng.y,b.x,b.y)
                            if not bestD or d < bestD then bestD=d; bestB=b end
                        end
                    end
                end
                if bestB then pcall(function() eng.u.Capture(bestB.u) end) end
            end
        end

        -- Harvester wake-up (simple, technical): idle harvester -> HarvestAt own field anchor.
        -- SMIN excluded: Yuri Slave Miner deploy/undeploy state must not be disturbed.
        for _, e in ipairs(ownU) do
            local ht = e.t
            local isHarvWake = (ht == "HARV" or ht == "CMIN" or (type(ht)=="string" and (ht:match("%-(.+)$") == "HARV" or ht:match("%-(.+)$") == "CMIN")))
            if isHarvWake and unitIdle(e) then
                local okHL, hx, hy = pcall(e.u.GetHarvestLocation, e.u)
                if okHL and type(hx) == "number" and type(hy) == "number" then
                    -- avoid sending to own base cell repeatedly; only if far or clearly idle
                    local dx,dy = hx-e.x, hy-e.y
                    if (dx*dx+dy*dy) > 16 then
                        pcall(orderHarvest, e, hx, hy)
                    else
                        pcall(orderHarvest, e, hx, hy)
                    end
                end
            end
        end

        -- Local defense (minimal, no paralysis): only within DEFENSE_R of own core building.
        -- Takes ONLY free units, never cancels front/flank/air groups.
        local defenseR2 = (P.defenseR or DEFENSE_R) * (P.defenseR or DEFENSE_R)
        local defOrders = 0
        local defenseEvery = (P.defenseEvery or 120)
        if frame - (st.lastDefense or -99999) >= defenseEvery then
            st.lastDefense = frame
        do
            local DEF_IGNORE_THREATS = { SPYP=true, PDPLANE=true, CMISL=true, DMISL=true, ASW=true, BEAM=true }
            local SIEGE_NAVAL_THREATS = { SDREAD=true, ADREAD=true, DLPH=true, DEST=true, AEGIS=true, SUB=true, V3=true, SREF=true, APOC=true, GHOST=true, BORA=true, SUBM=true, HYD=true, SQD=true }
            local PSI_THREATS = { MIND=true, YURI=true, YURIPR=true, BRUTE=true, YAPSYT=true, YURIX=true, PTROOP=true }
            local threats = {}
            st.needAntiSiegeUntil = st.needAntiSiegeUntil or 0
            st.needAntiPsiUntil = st.needAntiPsiUntil or 0
            for _, en in ipairs(enemyU) do
                local et = en.t
                if SIEGE_NAVAL_THREATS[et] then st.needAntiSiegeUntil = frame + 3600 end
                if PSI_THREATS[et] then st.needAntiPsiUntil = frame + 3600 end
                local ignoreThreat = DEF_IGNORE_THREATS[et] or typeIn(AIR_TYPES, et) or (en.kind == "aircraft")
                if (not ignoreThreat) and en.hasPos and isCombatUnit(en) then
                    for _, b in ipairs(ownB) do
                        if b.hasPos and SmartAI.isCoreBaseBuilding(b, true) then
                            if dist2(en.x,en.y,b.x,b.y) <= defenseR2 then
                                threats[#threats+1] = en
                                break
                            end
                        end
                    end
                end
            end
            if (st.needAntiPsiUntil or 0) < frame then
                for _, b in ipairs(enemyB) do
                    local bt = b.t
                    if bt == "YAPSYT" or bt == "YABRCK" or bt == "YATECH" then
                        st.needAntiPsiUntil = frame + 3600
                        break
                    end
                end
            end
            if #threats > 0 then
                table.sort(threats, function(a,b) return dist2(a.x,a.y,(bx or a.x),(by or a.y)) < dist2(b.x,b.y,(bx or b.x),(by or b.y)) end)
                local threat = threats[1]
                for _, e in ipairs(ownU) do
                    if defOrders >= (P.defenseN or 4) then break end
                    if (not assigned[e.id]) and e.hasPos and isGroundCombat(e) and not typeIn(KITE_TYPES, e.t) then
                        -- immediate response: idle or not currently attacking
                        local canDef = unitIdle(e) or (unitAttacking(e) == false)
                        if canDef then
                            local okA = pcall(e.u.Attack, e.u, threat.u)
                            if okA then
                                defOrders = defOrders + 1
                            else
                                local okM = pcall(e.u.MoveTo, e.u, threat.x, threat.y)
                                if okM then defOrders = defOrders + 1 end
                            end
                        end
                    end
                end
                if defOrders > 0 then
                    dlog("DEFENSE", frame, string.format("house=%s threat=%s sent=%d", hk, tostring(threat.t), defOrders))
                end
            end
        end
        end

        -- === ATTACK DIRECTOR (3 vectors) ===
        local ownCx, ownCy = bx, by
        if not ownCx then ownCx, ownCy = centroid(ownB) end
        local ex,ey = centroid(enemyB)
        if not ex then ex,ey = centroid(enemyU) end

        local combatVehTotal = 0
        for _, e in ipairs(ownU) do
            if isGroundCombat(e) and not isFrontArty(e) and not typeIn(HARVESTER_TYPES, e.t) then
                combatVehTotal = combatVehTotal + 1
            end
        end
        local reserveN = math.max(3, math.floor((combatVehTotal or 0) * 0.25))

        -- Front Push ("Molot"): uses remaining vehicles after flank reserve.
        st.front = cleanDeadPool(st.front, byId)
        markAssigned(assigned, st.front)
        if frame - (st.lastFrontEval or 0) >= ATK_EVAL_EVERY then
            st.lastFrontEval = frame
            local function topUpFront(limitAddVeh, limitAddArty)
                local present = {}
                for _, id in ipairs(st.front or {}) do present[id] = true end
                local addedV, addedA = 0, 0
                local artyInFront = 0
                for _, id in ipairs(st.front or {}) do local e=byId[id]; if e and isFrontArty(e) then artyInFront = artyInFront + 1 end end
                local candidates = {}
                for _, e in ipairs(ownU) do
                    if (not present[e.id]) and (not assigned[e.id]) and e.hasPos and isGroundCombat(e) and (not typeIn(KITE_TYPES, e.t)) then
                        candidates[#candidates+1] = e
                    end
                end
                table.sort(candidates, function(a,b)
                    local aa = isFrontArty(a) and 1 or 0
                    local bb = isFrontArty(b) and 1 or 0
                    if aa ~= bb then return aa < bb end
                    return (a.cost or 0) > (b.cost or 0)
                end)
                for _, e in ipairs(candidates) do
                    if isFrontArty(e) then
                        if addedA < limitAddArty and artyInFront < 3 then
                            st.front[#st.front+1] = e.id; present[e.id]=true; addedA=addedA+1; artyInFront=artyInFront+1
                        end
                    else
                        if addedV < limitAddVeh then
                            st.front[#st.front+1] = e.id; present[e.id]=true; addedV=addedV+1
                        end
                    end
                end
                return addedV, addedA
            end

            if (not st.frontGathering or #st.front == 0) and frame >= 1500 then
                local vehicles = {}
                for _, e in ipairs(ownU) do
                    if (not assigned[e.id]) and e.hasPos and isGroundCombat(e) and (not typeIn(KITE_TYPES, e.t)) and (not isFrontArty(e)) then
                        vehicles[#vehicles+1] = e
                    end
                end
                table.sort(vehicles, function(a,b) return (a.cost or 0) > (b.cost or 0) end)
                local keepReserve = math.max(2, reserveN)
                local usableVeh = math.max(0, #vehicles - keepReserve)
                st.front = {}
                local vehN = 0
                for i=1, usableVeh do if #st.front < 28 then st.front[#st.front+1]=vehicles[i].id; vehN=vehN+1 end end
                local _, artyN = topUpFront(0, 3)
                st.frontGathering = vehN >= 4
                st.frontGatherStart = frame
                if vehN > 0 or artyN > 0 then dlog("FRONT_POOL", frame, string.format("house=%s veh=%d arty=%d reserve=%d", hk, vehN, artyN, keepReserve)) end
            elseif st.frontGathering then
                topUpFront(6, 3) -- top up while gathering (deadlock fix)
            end
        end

        if st.frontGathering then
            st.front = cleanDeadPool(st.front, byId)
            local vehAlive = 0
            local artyAlive = 0
            for _, id in ipairs(st.front) do
                local e = byId[id]
                if e then
                    if isFrontArty(e) then artyAlive = artyAlive + 1
                    elseif isGroundCombat(e) then vehAlive = vehAlive + 1 end
                end
            end
            local needVeh = 6
            if combatVehTotal >= 14 then needVeh = 8 end
            local timedOut = (frame - (st.frontGatherStart or frame)) >= FRONT_TIMEOUT
            local ready = vehAlive >= needVeh
            if timedOut and vehAlive < 4 then
                dlog("FRONT_RESET", frame, string.format("house=%s reason=timeout_low vehAlive=%d", hk, vehAlive))
                st.frontGathering = false
                st.front = {}
            elseif (ready or (timedOut and vehAlive >= 4)) and frame - (st.lastFront or -99999) >= FRONT_COOLDOWN then
                local sx,sy = ownCx,ownCy
                local cx,cy = centroid(poolMembers(st.front, byId))
                if cx then sx,sy=cx,cy end
                local tgt, tx, ty = chooseFrontTarget(enemyB, enemyU, sx or 0, sy or 0)
                if tx and ty then
                    local sent, fail = 0, 0
                    for _, id in ipairs(st.front) do
                        local e = byId[id]
                        if e then
                            local okA = false
                            if tgt and tgt.u then okA = pcall(e.u.Attack, e.u, tgt.u) end
                            if not okA then okA = pcall(e.u.MoveTo, e.u, tx, ty) end
                            if okA then sent = sent + 1 else fail = fail + 1 end
                        end
                    end
                    st.lastFront = frame
                    st.frontGathering = false
                    st.front = {}
                    getKpi(hk).front = getKpi(hk).front + 1
                    dlog("FRONT_LAUNCH", frame, string.format("house=%s sent=%d fail=%d vehAlive=%d artyAlive=%d needVeh=%d timedOut=%s target=%s at=%s,%s", hk, sent, fail, vehAlive, artyAlive, needVeh, tostring(timedOut), tostring(tgt and tgt.t), tostring(tx), tostring(ty)))
                else
                    dlog("FRONT_WAIT", frame, string.format("house=%s no_target vehAlive=%d", hk, vehAlive))
                end
            end
        end
        markAssigned(assigned, st.front)

        -- Flank Raid (Нож в бок)
        st.flank = cleanDeadPool(st.flank, byId)
        markAssigned(assigned, st.flank)
        if st.nextFlankAt == 0 then st.nextFlankAt = frame + 900 end

        -- reset stuck/empty flank
        if (st.flankPhase == "waypoint" or st.flankPhase == "attack") then
            local flankAge = frame - (st.flankStart or frame)
            if #st.flank == 0 or flankAge > 1200 then
                st.flank = {}
                st.flankPhase = nil
                st.flankWaypoint = nil
                st.flankTargetId = nil
                st.flankTargetPos = nil
            end
        end

        -- phase 2: waypoint -> attack
        if st.flankPhase == "waypoint" and #st.flank > 0 then
            local cx,cy = centroid(poolMembers(st.flank, byId))
            local contact = nil
            -- Contact intercept: if enemy combat/harvester near any flanker, attack immediately.
            for _, id in ipairs(st.flank) do
                local e = byId[id]
                if e and e.hasPos then
                    local bestD, bestE = 12*12, nil
                    for _, en in ipairs(enemyU) do
                        if en.hasPos and (isCombatUnit(en) or typeIn(HARVESTER_TYPES, en.t)) then
                            local d = dist2(e.x,e.y,en.x,en.y)
                            if d <= bestD then bestD = d; bestE = en end
                        end
                    end
                    if bestE then contact = bestE; break end
                end
            end

            if cx and st.flankWaypoint then
                local d = math.sqrt(dist2(cx,cy, st.flankWaypoint.x, st.flankWaypoint.y))
                local prev = st.flankWpDist or d
                local age = frame - (st.flankWpIssued or frame)
                local stuck = age >= 180
                local near = d <= 10
                local noProgress = d >= prev - 1
                st.flankWpDist = d
                local reason = nil
                if contact then reason = "contact"
                elseif near then reason = "arrived"
                elseif stuck then reason = "timeout"
                elseif noProgress and age >= 120 then reason = "no_progress" end

                if reason then
                    local tgt = contact or (st.flankTargetId and byId[st.flankTargetId] or nil)
                    local tx,ty = (tgt and tgt.x) or (st.flankTargetPos and st.flankTargetPos.x) or nil, (tgt and tgt.y) or (st.flankTargetPos and st.flankTargetPos.y) or nil
                    if (not tgt) or (not tx) then
                        local t2, tx2, ty2 = chooseFlankTarget(enemyB, enemyU, ex or 0, ey or 0)
                        tgt, tx, ty = t2, tx2, ty2
                    end
                    local sent = 0
                    for _, id in ipairs(st.flank) do
                        local e = byId[id]
                        if e then
                            local okA=false
                            if tgt and tgt.u then okA = pcall(e.u.Attack, e.u, tgt.u) end
                            if not okA and tx and ty then okA = pcall(e.u.MoveTo, e.u, tx, ty) end
                            if okA then sent=sent+1 end
                        end
                    end
                    st.flankPhase = "attack"
                    dlog("FLANK_ATTACK", frame, string.format("house=%s sent=%d reason=%s dist=%.1f", hk, sent, reason, d))
                end
            else
                st.flankPhase = "attack"
            end
        end

        if frame >= (st.nextFlankAt or 0) and (st.flankPhase ~= "waypoint") and combatVehTotal >= 8 then
            local candidates = {}
            for _, e in ipairs(ownU) do
                -- No strict idle filter: allow moving/non-attacking mobile units not already assigned.
                if (not assigned[e.id]) and e.hasPos and isFastFlanker(e) then
                    if e.attacking ~= true then candidates[#candidates+1] = e end
                end
            end
            table.sort(candidates, function(a,b)
                local ai = unitIdle(a) and 1 or 0
                local bi = unitIdle(b) and 1 or 0
                if ai ~= bi then return ai > bi end
                return (a.cost or 0) > (b.cost or 0)
            end)
            local chosen = {}
            local flankNeed = (combatVehTotal >= 10) and 5 or 4
            if flankNeed > FLANK_MAX_UNITS then flankNeed = FLANK_MAX_UNITS end
            for i=1, math.min(FLANK_MAX_UNITS, #candidates) do
                if #chosen >= flankNeed then break end
                chosen[#chosen+1] = candidates[i]
            end
            if #chosen >= FLANK_MIN_UNITS and ownCx and ex then
                local side = st.flankSide or 1
                st.flankSide = -side
                local wx, wy = sideWaypoint(ownCx, ownCy, ex, ey, side, 16)
                local tgt, tx, ty, why = chooseFlankTarget(enemyB, enemyU, ex, ey)
                if tx and ty then
                    local sent = 0
                    st.flank = {}
                    for _, e in ipairs(chosen) do
                        local okM = pcall(e.u.MoveTo, e.u, wx, wy)
                        if okM then st.flank[#st.flank+1] = e.id; sent = sent + 1 end
                    end
                    st.lastFlank = frame
                    st.flankStart = frame
                    st.nextFlankAt = frame + FLANK_COOLDOWN
                    st.flankPhase = "waypoint"
                    st.flankWaypoint = {x=wx,y=wy}
                    st.flankWpIssued = frame
                    st.flankWpDist = 999999
                    st.flankTargetId = tgt and tgt.id or nil
                    st.flankTargetPos = {x=tx,y=ty}
                    getKpi(hk).flank = getKpi(hk).flank + 1
                    dlog("FLANK_LAUNCH", frame, string.format("house=%s side=%d sent=%d waypoint=%d,%d target=%s why=%s at=%s,%s", hk, side, sent, wx, wy, tostring(tgt and tgt.t), tostring(why), tostring(tx), tostring(ty)))
                else
                    st.nextFlankAt = frame + 450
                end
            else
                st.nextFlankAt = frame + 450
            end
        end
        markAssigned(assigned, st.flank)

        -- Air Strike (vector 3): fast air (ORCA/BEAG) + heavy air (ZEP/SCHP/DISK)
        st.air = cleanDeadPool(st.air, byId)
        markAssigned(assigned, st.air)
        st.airHeavy = st.airHeavy or {} -- uid -> lastRetargetFrame
        -- cleanup heavy map
        for uid,_ in pairs(st.airHeavy) do if not byId[uid] then st.airHeavy[uid]=nil end end

        local fastAir, heavyAir = {}, {}
        for _, e in ipairs(ownU) do
            if e.hasPos and isAirCombat(e) then
                if typeIn(HEAVY_AIR, e.t) then
                    heavyAir[#heavyAir+1] = e
                elseif (not assigned[e.id]) then
                    fastAir[#fastAir+1] = e
                end
            end
        end

        -- Fast air: ORCA/BEAG pack >=3, cooldown ~900f
        if frame - (st.lastAir or -99999) >= AIR_COOLDOWN and #fastAir >= 3 then
            table.sort(fastAir, function(a,b)
                local ai = unitIdle(a) and 1 or 0
                local bi = unitIdle(b) and 1 or 0
                if ai ~= bi then return ai > bi end
                return (a.cost or 0) > (b.cost or 0)
            end)
            local chosen = {}
            for i=1, math.min(AIR_MAX_UNITS, #fastAir) do chosen[#chosen+1]=fastAir[i] end
            local tgt = nil
            if frame - (st.lastFront or -99999) < 1200 then
                tgt = nearestEnemyPower(enemyB, ex or 0, ey or 0)
            end
            if not tgt then
                for _, b in ipairs(enemyB) do
                    if b.hasPos then
                        local t=b.t
                        if t=="GAAIRC" or t=="NARADR" or t=="NAPSIS" or t=="GATECH" or t=="NATECH" or t=="YATECH" or typeIn(DEFENSE_TYPES,t) then tgt=b; break end
                    end
                end
            end
            if not tgt then tgt = nearestEnemyHarvester(enemyU, ex or 0, ey or 0) end
            if not tgt then tgt = nearestEnemyBuilding(enemyB, ex or 0, ey or 0, true) end
            if tgt and tgt.hasPos then
                local sent, fail=0, 0
                for _, e in ipairs(chosen) do
                    local okA = pcall(e.u.Attack, e.u, tgt.u)
                    if okA then sent=sent+1; st.air[#st.air+1]=e.id else fail=fail+1 end
                end
                st.lastAir = frame
                getKpi(hk).air = getKpi(hk).air + 1
                dlog("AIR_LAUNCH", frame, string.format("house=%s kind=fast sent=%d fail=%d target=%s at=%d,%d", hk, sent, fail, tostring(tgt.t), tgt.x, tgt.y))
            end
        end

        -- Heavy air: ZEP/SCHP/DISK. No 900f pause; retarget idle every ~180f.
        if frame - (st.lastHeavyAirCmd or -99999) >= 30 then
            st.lastHeavyAirCmd = frame
        do
            local function heavyTargetFor(e)
                -- SCHP/ZEP can prioritize enemy ships threatening own base.
                if e.t == "SCHP" or e.t == "ZEP" then
                    local bestShip, bestD = nil, 60*60
                    local ox,oy = ownCx,ownCy
                    if ox then
                        for _, en in ipairs(enemyU) do
                            if en.hasPos and typeIn(NAVAL_THREAT, en.t) then
                                local d = dist2(ox,oy,en.x,en.y)
                                if d < bestD then bestD=d; bestShip=en end
                            end
                        end
                    end
                    if bestShip then return bestShip, "ship" end
                end
                local fat = nil
                for _, tname in ipairs({"GACNST","NACNST","YACNST","NAMISL","GAWEAT","YAPPET","NAIRON","GACSPH","YAGNTC","GATECH","NATECH","YATECH","GAWEAP","NAWEAP","YAWEAP","NAREFN","GAREFN","YAREFN","SMIN","NAPOWR","GAPOWR","YAPOWR"}) do
                    for _, b in ipairs(enemyB) do
                        if b.hasPos and b.t == tname then fat = b; break end
                    end
                    if fat then break end
                end
                if not fat then fat = nearestEnemyBuilding(enemyB, e.x, e.y, true) end
                if not fat then fat = nearestEnemyHarvester(enemyU, e.x, e.y) end
                if not fat then fat = nearestEnemyBuilding(enemyB, e.x, e.y, false) end
                return fat, "base"
            end

            local zepCount = 0
            for _, e in ipairs(heavyAir) do if e.t == "ZEP" then zepCount = zepCount + 1 end end
            local combatReady = (combatVehTotal >= 6) or ((st.lastFront or -99999) > 0)
            local shouldPushZep = zepCount >= 2 or (zepCount >= 1 and (combatReady or frame > 9000))
            local sentH = 0
            for _, e in ipairs(heavyAir) do
                local canPush = (e.t ~= "ZEP") or shouldPushZep
                local last = st.airHeavy[e.id] or -99999
                local needRetarget = unitIdle(e) or (frame - last >= 180)
                if canPush and needRetarget then
                    local tgt, why = heavyTargetFor(e)
                    if tgt and tgt.u then
                        local okA = pcall(e.u.Attack, e.u, tgt.u)
                        if okA then
                            st.airHeavy[e.id] = frame
                            st.air[#st.air+1] = e.id
                            sentH = sentH + 1
                            if e.t == "ZEP" then getKpi(hk).zep = (getKpi(hk).zep or 0) + 1; dlog("ZEP_PUSH", frame, string.format("house=%s zep=%s target=%s why=%s at=%s,%s", hk, tostring(e.id), tostring(tgt.t), tostring(why), tostring(tgt.x), tostring(tgt.y))) end
                        end
                    end
                end
            end
            if sentH > 0 then
                getKpi(hk).air = getKpi(hk).air + 1
                dlog("AIR_LAUNCH", frame, string.format("house=%s kind=heavy sent=%d zepCount=%d", hk, sentH, zepCount))
            end
        end
        end
        markAssigned(assigned, st.air)

        if frame - (st.lastAir or -99999) >= AIR_COOLDOWN then
            local air = {}
            for _, e in ipairs(ownU) do
                -- No strict idle filter: include planes not already in active air raid.
                if (not assigned[e.id]) and isAirCombat(e) and e.hasPos then air[#air+1] = e end
            end
            local airMin = AIR_MIN_UNITS
            local hasZeppelin = false
            for _, e in ipairs(air) do if e.t == "ZEP" or e.t == "SCHP" then hasZeppelin = true; break end end
            if hasZeppelin then airMin = 2 end
            if #air >= airMin then
                table.sort(air, function(a,b)
                    local ai = unitIdle(a) and 1 or 0
                    local bi = unitIdle(b) and 1 or 0
                    if ai ~= bi then return ai > bi end
                    return (a.cost or 0) > (b.cost or 0)
                end)
                local chosen = {}
                for i=1, math.min(AIR_MAX_UNITS, #air) do chosen[#chosen+1]=air[i] end
                local tgt = nil
                if frame - (st.lastFront or -99999) < 1200 then
                    tgt = nearestEnemyPower(enemyB, ex or 0, ey or 0)
                end
                if not tgt then
                    for _, b in ipairs(enemyB) do
                        if b.hasPos then
                            local t=b.t
                            if t=="GAAIRC" or t=="NARADR" or t=="NAPSIS" or t=="GATECH" or t=="NATECH" or t=="YATECH" or typeIn(DEFENSE_TYPES,t) then
                                tgt = b; break
                            end
                        end
                    end
                end
                if not tgt then tgt = nearestEnemyHarvester(enemyU, ex or 0, ey or 0) end
                if not tgt then tgt = nearestEnemyBuilding(enemyB, ex or 0, ey or 0, true) end
                if tgt and tgt.hasPos then
                    local sent, fail=0, 0
                    for _, e in ipairs(chosen) do
                        local okA = pcall(e.u.Attack, e.u, tgt.u)
                        if okA then sent=sent+1; st.air[#st.air+1]=e.id else fail=fail+1 end
                    end
                    st.lastAir = frame
                    getKpi(hk).air = getKpi(hk).air + 1
                    dlog("AIR_LAUNCH", frame, string.format("house=%s sent=%d fail=%d target=%s at=%d,%d", hk, sent, fail, tostring(tgt.t), tgt.x, tgt.y))
                end
            end
        end
        markAssigned(assigned, st.air)

        -- === ARTILLERY KITE (only KITE_TYPES) ===
        for _, e in ipairs(ownU) do
            if e.hasPos and typeIn(KITE_TYPES, e.t) and isCombatUnit(e) then
                local kid = e.id
                local ks = SmartAI._kite[kid]
                if not ks then ks = { last = -99999 }; SmartAI._kite[kid] = ks end
                if frame - ks.last >= KITE_EVERY then
                    -- nearest enemy combat
                    local threat, td = nil, 999999
                    for _, en in ipairs(enemyU) do
                        if en.hasPos and isCombatUnit(en) then
                            local d = dist2(e.x,e.y,en.x,en.y)
                            if d < td then td=d; threat=en end
                        end
                    end
                    local tr = math.sqrt(td)
                    if threat and tr <= KITE_THREAT_R then
                        -- step back toward own base
                        local ox,oy = ownCx,ownCy
                        if not ox then ox,oy = e.x-1, e.y-1 end
                        local dx,dy = ox - e.x, oy - e.y
                        local len = math.sqrt(dx*dx+dy*dy)
                        if len < 0.001 then dx,dy,len = -1,-1,1.414 end
                        local rx,ry = clampCell(e.x + (dx/len)*KITE_STEP, e.y + (dy/len)*KITE_STEP)
                        if orderMove(e, rx, ry) then
                            ks.last = frame
                            getKpi(hk).kite = getKpi(hk).kite + 1
                            dlog("KITE", frame, string.format("house=%s unit=%s#%s threat=%s dist=%.1f -> %d,%d", hk, tostring(e.t), tostring(e.id), tostring(threat.t), tr, rx, ry))
                        end
                    elseif threat and tr > KITE_SAFE_R then
                        -- return to fire: attack nearest enemy building in range preference, else threat
                        local tgt = nearestEnemyBuilding(enemyB, e.x, e.y, true)
                        if not tgt then tgt = threat end
                        if tgt then pcall(e.u.Attack, e.u, tgt.u) end
                    end
                end
            end
        end

        -- === NAVAL ATTACK (compact 4th flank, every ~240f) ===
        do
            st.lastNavalAtk = st.lastNavalAtk or -99999
            if frame - st.lastNavalAtk >= 240 then
                local ownShips = {}
                for _, e in ipairs(ownU) do
                    if e.hasPos and typeIn(NAVAL_COMBAT, e.t) then ownShips[#ownShips+1] = e end
                end
                if #ownShips > 0 then
                    st.lastNavalAtk = frame
                    local enemyShips, enemyShipSiege, enemyYards = {}, {}, {}
                    for _, e in ipairs(enemyU) do
                        if e.hasPos and typeIn(NAVAL_THREAT, e.t) then
                            enemyShips[#enemyShips+1] = e
                            if typeIn(NAVAL_SIEGE, e.t) then enemyShipSiege[#enemyShipSiege+1] = e end
                        end
                    end
                    for _, b in ipairs(enemyB) do
                        if b.hasPos and typeIn(NAVAL_YARD_TYPES, b.t) then enemyYards[#enemyYards+1] = b end
                    end
                    local function nearest(list, x, y)
                        local best, bd = nil, nil
                        for _, e in ipairs(list) do
                            local d = dist2(x,y,e.x,e.y)
                            if (not bd) or d < bd then bd=d; best=e end
                        end
                        return best, bd
                    end
                    local function nearestCoastalBuilding(x,y)
                        local best,bd=nil,nil
                        for _, b in ipairs(enemyB) do
                            if b.hasPos then
                                local t=b.t
                                if t=='GACNST' or t=='NACNST' or t=='YACNST' or t=='NAMISL' or t=='GAWEAT' or t=='YAPPET' or t=='NAIRON' or t=='GACSPH' or t=='YAGNTC' or t=='NAPOWR' or t=='GAPOWR' or t=='YAPOWR' or t=='NAREFN' or t=='GAREFN' or t=='YAREFN' or t=='GAWEAP' or t=='NAWEAP' or t=='YAWEAP' then
                                    local d=dist2(x,y,b.x,b.y)
                                    if (not bd) or d < bd then bd=d; best=b end
                                end
                            end
                        end
                        return best,bd
                    end
                    local orders = 0
                    for _, s in ipairs(ownShips) do
                        local tgt, why = nil, nil
                        local isSiege = typeIn(NAVAL_SIEGE, s.t)
                        local isEscort = typeIn(NAVAL_ESCORT, s.t)
                        if isSiege then
                            -- light kite from close subs/squid/destroyer
                            local threat, td = nil, 999999
                            for _, en in ipairs(enemyShips) do
                                if en.t ~= s.t then
                                    local d = dist2(s.x,s.y,en.x,en.y)
                                    if d < td then td=d; threat=en end
                                end
                            end
                            if threat and td <= (7*7) and (threat.t == 'SUB' or threat.t == 'SQD' or threat.t == 'HYD' or threat.t == 'DEST' or threat.t == 'AEGIS' or threat.t == 'DLPH' or threat.t == 'BSUB' or threat.t == 'CDEST' or threat.t == 'YHVR') then
                                -- retreat slightly toward own CY/yard
                                local ox,oy = ownCx,ownCy
                                if not ox then ox,oy=s.x-1,s.y-1 end
                                local dx,dy=ox-s.x, oy-s.y
                                local len=math.sqrt(dx*dx+dy*dy); if len < 0.001 then dx,dy,len=-1,-1,1.414 end
                                local rx,ry=clampCell(s.x + (dx/len)*6, s.y + (dy/len)*6)
                                if orderMove(s, rx, ry) then orders=orders+1 end
                                tgt = nil
                            else
                                tgt = nearest(enemyYards, s.x, s.y)
                                why = 'yard'
                                if not tgt then tgt = nearestCoastalBuilding(s.x,s.y); why='coast' end
                                if not tgt then tgt = nearest(enemyShips, s.x, s.y); why='ship' end
                            end
                        else
                            -- escort/anti-fleet
                            tgt = nearest(enemyShipSiege, s.x, s.y); why='siege_ship'
                            if not tgt then tgt = nearest(enemyYards, s.x, s.y); why='yard' end
                            if not tgt then tgt = nearest(enemyShips, s.x, s.y); why='ship' end
                            if not tgt then tgt = nearestCoastalBuilding(s.x,s.y); why='coast' end
                        end
                        if tgt and tgt.u and (isEscort or (isSiege and (not (typeIn(NAVAL_SIEGE, s.t) and false)))) then
                            -- only issue attack for idle or periodic retarget
                            local need = unitIdle(s) or (frame - ((st.navalRetarget or {})[s.id] or -99999) >= 240)
                            if need then
                                local okA = pcall(s.u.Attack, s.u, tgt.u)
                                if okA then
                                    st.navalRetarget = st.navalRetarget or {}
                                    st.navalRetarget[s.id] = frame
                                    orders = orders + 1
                                end
                            end
                        end
                    end
                    if orders > 0 then
                        local k = getKpi(hk); k.naval = (k.naval or 0) + orders
                        dlog("NAVAL_ATK", frame, string.format("house=%s orders=%d ships=%d eShips=%d eYards=%d", hk, orders, #ownShips, #enemyShips, #enemyYards))
                    end
                end
            end
        end

        -- === KPI every ~3000 frames ===
        do
            local k = getKpi(hk)
            local combat, infCount, vehCount, shipCount = 0, 0, 0, 0
            for _, e in ipairs(ownU) do
                if isInfantryUnit(e) then infCount = infCount + 1 end
                if isVehicleUnit(e) and not typeIn(HARVESTER_TYPES, e.t) and not typeIn(MCV_TYPES, e.t) and not typeIn(NAVAL_TYPES, e.t) then vehCount = vehCount + 1 end
                if typeIn(NAVAL_COMBAT, e.t) then shipCount = shipCount + 1 end
                if isCombatUnit(e) then combat=combat+1 end
            end
            if k.lastUnits > 0 and combat < k.lastUnits then k.lost = k.lost + (k.lastUnits - combat) end
            k.lastUnits = combat
            -- WF idle tracking
            local wfCount, refCount, harvCount = 0,0,0
            for _, b in ipairs(ownB) do
                local t=b.t
                if t=="GAWEAP" or t=="NAWEAP" or t=="YAWEAP" then wfCount=wfCount+1 end
                if t=="GAREFN" or t=="NAREFN" or t=="YAREFN" or t=="SMIN" then refCount=refCount+1 end
            end
            for _, e in ipairs(ownU) do if typeIn(HARVESTER_TYPES, e.t) then harvCount=harvCount+1 end end
            -- check WF busy via production progress if available
            local wfBusy = false
            if type(AI)=="table" and type(AI.GetUnitConstructionProgress)=="function" then
                local okP, prog = pcall(AI.GetUnitConstructionProgress, h)
                wfBusy = okP and prog and prog.busy == true
            end
            k.wfTicks = k.wfTicks + 1
            if wfCount > 0 and not wfBusy then k.wfIdle = k.wfIdle + 1 end

            if frame - k.lastKpi >= 3000 then
                local credits = -1
                if type(h.GetCredits) == "function" then local okC,c = pcall(h.GetCredits, h); if okC and type(c)=="number" then credits=c end end
                local idlePct = 0
                if k.wfTicks > 0 then idlePct = math.floor((k.wfIdle / k.wfTicks) * 100) end
                dlog("KPI", frame, string.format("house=%s credits=%s harv=%d inf=%d veh=%d ships=%d wf=%d ref=%d combat=%d lost=%d front=%d flank=%d air=%d naval=%d kite=%d zep=%d wfIdlePct=%d%%",
                    hk, tostring(credits), harvCount, infCount, vehCount, shipCount, wfCount, refCount, combat, k.lost, k.front, k.flank, k.air, (k.naval or 0), k.kite, (k.zep or 0), idlePct))
                k.lastKpi = frame
                k.wfIdle = 0
                k.wfTicks = 0
            end
        end
    end
end

function SmartAI.Reset()
    lastScanFrame = 0
    scanCounter = 0
    for k in pairs(houseParamsCache) do houseParamsCache[k] = nil end
    for k in pairs(aiHousesCache) do aiHousesCache[k] = nil end
    SmartAI._atk = {}
    SmartAI._kite = {}
    SmartAI._kpi = {}
    if SmartAI.BuildDirector and SmartAI.BuildDirector.reset then pcall(SmartAI.BuildDirector.reset) end
    if SmartAI.ProductionDirector and SmartAI.ProductionDirector.reset then pcall(SmartAI.ProductionDirector.reset) end
end

return SmartAI
