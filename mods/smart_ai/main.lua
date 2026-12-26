-- Version- Alpha 0.4.0-pressure
-- SmartAI "3-Flank Pressure + Artillery Kite" (clean base: 39ee3d2 superweapon/build core)
-- Goal: relentless macro + 3-vector pressure. No passive paralysis layers.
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
local AIR_TYPES = { ORCA = true, BEAG = true, ZEP = true, SCHP = true }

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
local BUILD_SW_TYPES = { "GACSPH", "NAIRON", "GAWEAT", "NAMISL", "YAPPET", "YAGNTC" }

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
    if type(SmartAI) == "table" and type(SmartAI.Log) == "function" then
        pcall(SmartAI.Log, string.format("[%s][f=%s] %s", tostring(tag), tostring(frame), tostring(body)))
    elseif type(Log) == "function" then
        pcall(Log, string.format("[SMARTAI][%s][f=%s] %s", tostring(tag), tostring(frame), tostring(body)))
    end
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
local function snapOf(u, kind)
    local e = { u = u, kind = kind or "unit" }
    e.id = liveId(u)
    local okT, t = pcall(u.GetTypeName, u)
    e.t = (okT and type(t) == "string") and t or "?"
    local okO, oh = pcall(u.GetOwner, u)
    e.oh = okO and oh or nil
    local okX, x = pcall(u.GetX, u)
    local okY, y = pcall(u.GetY, u)
    e.x, e.y = (okX and x) or 0, (okY and y) or 0
    e.hasPos = okX and okY and type(x) == "number" and type(y) == "number"
    local okC, cost = pcall(u.GetCost, u)
    e.cost = (okC and type(cost) == "number") and cost or 0
    local okHP, hp = pcall(u.GetHealthPercent, u)
    e.hp = (okHP and type(hp) == "number") and hp or 1
    if kind == "building" then
        local okPw, pw = pcall(u.GetPower, u)
        e.power = (okPw and type(pw) == "number") and pw or 0
    end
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
    if not e or e.kind ~= "unit" or not e.hasPos then return false end
    if typeIn(HARVESTER_TYPES, e.t) or typeIn(MCV_TYPES, e.t) or typeIn(ENGINEER_TYPES, e.t) then return false end
    if util.CIVIL_TYPES and util.CIVIL_TYPES[e.t] then return false end
    return true
end
local function isGroundCombat(e)
    return isCombatUnit(e) and not typeIn(AIR_TYPES, e.t)
end
local function isAirCombat(e)
    return isCombatUnit(e) and typeIn(AIR_TYPES, e.t)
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
local BUILD_POWER_MARGIN = 50   -- build power when output-drain below this
local BUILD_IDLE_LOG_EVERY = 1800

local BUILD_POWER_TYPES = { "NAPOWR", "GAPOWR", "YAPOWR" }

-- Role plan, top to bottom. "want" counts all candidate types together
-- (a house with 2 refineries satisfies the refinery row). The same role
-- may appear twice with a bigger want: rows are a staged plan, not a set.
-- Superweapon buildings (rulesmd IDs verified): Allied Chronosphere/
-- Lightning Storm, Soviet Iron Curtain/Nuke launcher, Yuri Genetic
-- Converter/Psychic Dominator. Prerequisites resolve through the engine
-- groups in buildEnsure (battle lab + CY); BuildLimit=1 per type in rules.
-- Order mirrors vanilla AI priorities: Chronosphere / Iron Curtain
-- (support SWs) first, then offensive Lightning Storm / Nuke / Dominator.
local BUILD_SW_TYPES = { "GACSPH", "NAIRON", "GAWEAT", "NAMISL", "YAPPET", "YAGNTC" }

-- SuperClass type -> building that provides it (for squad assembly,
-- step 3). Force Shield is granted by every battle lab and needs no
-- separate guard post, so it is intentionally not mapped here.

local BUILD_PLAN = {
    { role = "power",    want = 1, types = BUILD_POWER_TYPES },
    { role = "barracks", want = 1, types = { "NAHAND", "GAPILE", "YABRCK" } },
    { role = "refinery", want = 1, types = { "NAREFN", "GAREFN", "YAREFN", "SMIN" } },
    { role = "war",      want = 1, types = { "NAWEAP", "GAWEAP", "YAWEAP" } },
    { role = "refinery", want = 2, types = { "NAREFN", "GAREFN", "YAREFN", "SMIN" } },
    { role = "power",    want = 2, types = BUILD_POWER_TYPES },
    { role = "barracks", want = 2, types = { "NAHAND", "GAPILE", "YABRCK" } },
    { role = "radar",    want = 1, types = { "NARADR", "GAAIRC", "NAPSIS" } },
    { role = "war",      want = 2, types = { "NAWEAP", "GAWEAP", "YAWEAP" } },
    { role = "refinery", want = 3, types = { "NAREFN", "GAREFN", "YAREFN", "SMIN" } },
    { role = "power",    want = 3, types = BUILD_POWER_TYPES },
    { role = "tech",     want = 1, types = { "NATECH", "GATECH", "YATECH" } },
    { role = "war",      want = 3, types = { "NAWEAP", "GAWEAP", "YAWEAP" } },
    { role = "refinery", want = 4, types = { "NAREFN", "GAREFN", "YAREFN", "SMIN" } },
    { role = "power",    want = 4, types = BUILD_POWER_TYPES },
    { role = "superweapon", want = 1, types = BUILD_SW_TYPES },
    { role = "defense",  want = 2, types = { "NALASR", "GAPILL", "YAGGUN", "NASAM", "NAFLAK" } },
    { role = "superweapon", want = 2, types = BUILD_SW_TYPES },
    { role = "power",    want = 6, types = BUILD_POWER_TYPES },
    { role = "defense",  want = 6, types = { "NALASR", "GAPILL", "YAGGUN", "NASAM", "NAFLAK", "TESLA", "ATESLA", "GTGCAN" } },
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

local function buildPick(h, counts, buildable)
    local okP, out = pcall(h.GetPowerOutput, h)
    local okD, drain = pcall(h.GetPowerDrain, h)
    if okP and okD and type(out) == "number" and type(drain) == "number"
        and out - drain < BUILD_POWER_MARGIN then
        for _, t in ipairs(BUILD_POWER_TYPES) do
            local nextT = buildEnsure(h, t, counts, buildable, 0)
            if nextT then return nextT, "power_deficit" end
        end
    end
    for _, item in ipairs(BUILD_PLAN) do
        if buildRoleCount(item.types, counts) < item.want then
            for _, t in ipairs(item.types) do
                local nextT = buildEnsure(h, t, counts, buildable, 0)
                if nextT then return nextT, item.role end
            end
        end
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
            pcall(AI.SetConstructionControl, h, true)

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
                pcall(function() prog = AI.GetConstructionProgress(h) end)
                local busy = prog and prog.busy == true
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
                                elseif (att.n or 0) >= 4 and buildable[t] then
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

                    local pick, role = buildPick(h, counts, buildable)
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
                        local okQ, queued = pcall(AI.QueueBuilding, h, pick)
                        if okQ and queued == true then
                            if not st.attempts then st.attempts = {} end
                            local att = st.attempts[pick]
                            if type(att) ~= "table" then att = { n = 0, frame = frame } end
                            att.n = att.n + 1
                            att.frame = frame
                            st.attempts[pick] = att
                            dlog("BUILD_ORDER", frame, string.format(
                                "house=%s role=%s type=%s prereq_ok=%s groups=%d missing=%s",
                                tostring(h:GetName()), role, pick,
                                (#missing == 0) and "true" or "false",
                                #groups,
                                (#missing > 0) and table.concat(missing, ",") or "-"))
                        end
                    elseif frame - st.idleLogged >= BUILD_IDLE_LOG_EVERY then
                        st.idleLogged = frame
                        dlog("BUILD_IDLE", frame, string.format(
                            "house=%s buildable=%d reason=no_plan_item",
                            tostring(h:GetName()), nBuildable))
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
local PD_MAX_PER_TYPE = 999   -- no artificial small cap; factories must keep producing

-- Unit plan: early baseline, then continuous pressure. "want" is a floor, not a ceiling.
-- IDs verified against rulesmd.ini categories in this mod:
--   VehicleTypes: AM1 AM2 CLG1 CLG2 APOC SREF V3 MIND BFRT TTNK DTRUCK ZEP SCHP (+ standard tanks/harvesters)
--   AircraftTypes: ORCA BEAG
--   InfantryTypes: E1 E2 INIT SHK IVAN BORIS YURI DESO LUNR GGI CONS ENGINEER SENGINEER YENGINEER (+ TANY section exists as Soldier)
-- NOTE: ZEP/SCHP are VehicleTypes in this mod rules (not AircraftTypes), so they are produced via vehicle factory.
local UNIT_PLAN_EARLY = {
    { role = "harvester", want = 5, types = { "HARV", "CMIN", "SMIN" } },
    { role = "aa",        want = 3, types = { "HTK", "FV", "YTNK" } },
    { role = "tank",      want = 6, types = { "HTNK", "MTNK", "LTNK", "YTNK" } },
    { role = "harasser",  want = 4, types = { "FV", "LTNK", "HUMVEE" } },
    { role = "tank",      want = 12, types = { "HTNK", "MTNK", "LTNK", "YTNK", "TTNK" } },
}
local UNIT_PLAN_LATE = {
    { role = "harvester", want = 6, types = { "HARV", "CMIN", "SMIN" } },
    { role = "aa",        want = 5, types = { "HTK", "FV", "YTNK" } },
    { role = "t3",        want = 999, types = { "APOC", "BFRT", "SREF", "MIND", "AM1", "AM2", "CLG1", "CLG2", "TTNK", "ZEP", "SCHP" } },
    { role = "arty",      want = 999, types = { "V3", "SREF", "DTRUCK", "MIND" } },
    { role = "tank",      want = 999, types = { "HTNK", "MTNK", "LTNK", "YTNK", "TTNK", "BFRT", "APOC" } },
    { role = "harasser",  want = 999, types = { "FV", "LTNK", "HUMVEE", "YTNK", "AM1", "CLG1" } },
}
local INF_PLAN = {
    { role = "engineer", want = 1,  types = { "ENGINEER", "SENGINEER", "YENGINEER" } },
    { role = "rifle",    want = 10, types = { "E1", "E2", "INIT" } },
    { role = "aa_inf",   want = 6,  types = { "E1", "E2", "INIT", "GGI" } },
    { role = "tech",     want = 4,  types = { "SHK", "IVAN", "TANY", "BORIS", "YURI", "DESO", "LUNR", "GGI" } },
    { role = "rifle2",   want = 999,types = { "E1", "E2", "INIT", "GGI", "CONS", "SHK" } },
}
local AIR_PLAN = {
    -- AircraftTypes only. ORCA/BEAG share 4 pads per Allied airfield; queue only when factory not busy.
    { role = "air", want = 6, types = { "ORCA", "BEAG" } },
}

local function pdUnitCount(counts, list)
    local n = 0
    for _, t in ipairs(list) do n = n + (counts[t] or 0) end
    return n
end

local function pdPick(plan, counts, buildable, maxPerType)
    local pick, role = nil, nil
    for _, item in ipairs(plan) do
        local n = pdUnitCount(counts, item.types)
        if n >= item.want then goto continue end
        for _, t in ipairs(item.types) do
            if not buildable[t] then goto next_type end
            if maxPerType and (counts[t] or 0) >= maxPerType then goto next_type end
            pick = t
            role = item.role
            goto chosen
            ::next_type::
        end
        ::continue::
    end
    ::chosen::
    if pick then return pick, role end
    -- Fallback: if plan floors are satisfied, keep producing any buildable combat unit (no idle factory).
    for _, item in ipairs(plan) do
        for _, t in ipairs(item.types) do
            if buildable[t] then return t, item.role .. "_cycle" end
        end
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
        if false then goto next_house end

        local st = pdState[h]
        if not st then
            st = { last = frame - PD_DECIDE_EVERY, lastType = nil, unitCounts = {},
                idleLogged = frame - 1800, pendingInf = {},
                lastInf = frame - PD_DECIDE_EVERY, lastAir = frame - PD_DECIDE_EVERY }
            pdState[h] = st
        end

        pcall(AI.SetConstructionControl, h, true)

        if frame - st.last >= PD_DECIDE_EVERY then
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

                local plan = UNIT_PLAN_EARLY
                local combatN = 0
                for k,v in pairs(counts) do if not HARVESTER_TYPES[k] and not MCV_TYPES[k] and not ENGINEER_TYPES[k] then combatN = combatN + v end end
                -- Late/T3 cycle when Battle Lab exists OR any T3 type is buildable (prevents T1 fallback during heavy losses).
                local hasLab = false
                for _, b in ipairs(buildings) do
                    if b.oh == h then
                        local bt = b.t
                        if bt == "GATECH" or bt == "NATECH" or bt == "YATECH" then hasLab = true; break end
                    end
                end
                local t3Ready = hasLab
                if not t3Ready then
                    for _, t in ipairs({"APOC","BFRT","SREF","MIND","AM1","AM2","CLG1","CLG2","TTNK","V3","ZEP","SCHP","DTRUCK"}) do
                        if buildable[t] then t3Ready = true; break end
                    end
                end
                if t3Ready or combatN >= 18 then plan = UNIT_PLAN_LATE end
                local pick, role = pdPick(plan, counts, buildable, PD_MAX_PER_TYPE)
                if pick then
                    local okQ, queued = pcall(AI.BeginUnitProduction, h, pick)
                    if okQ and queued == true then
                        st.last = frame
                        st.lastType = pick
                        st.unitCounts[pick] = (st.unitCounts[pick] or 0) + 1
                        dlog("BUILD_UNIT", frame, string.format(
                            "house=%s role=%s type=%s", tostring(h:GetName()), role, pick))
                    end
                elseif frame - (st.idleLogged or 0) >= 1800 then
                    st.idleLogged = frame
                    local nb = 0
                    for _ in pairs(buildable) do nb = nb + 1 end
                    dlog("BUILD_UNIT_IDLE", frame, string.format(
                        "house=%s buildable=%d busy=%s counts MTNK=%d CMIN=%d FV=%d",
                        tostring(h:GetName()), nb, tostring(prog and prog.busy or false),
                        counts.MTNK or 0, counts.CMIN or 0, counts.FV or 0))
                end
            elseif frame - (st.idleLogged or 0) >= 1800 then
                st.idleLogged = frame
                dlog("BUILD_UNIT_IDLE", frame, string.format(
                    "house=%s buildable=-1 busy=true type=%s",
                    tostring(h:GetName()), tostring(prog and prog.type or "?")))
            end
        end

        -- Infantry queue (barracks factory, independent decision window).
        if type(AI.BeginInfantryProduction) == "function"
            and frame - (st.lastInf or 0) >= PD_DECIDE_EVERY then
            local progI
            pcall(function() progI = AI.GetInfantryConstructionProgress(h) end)
            if not (progI and progI.busy == true) then
                local countsI = {}
                for _, e in ipairs(units) do
                    if e.oh == h then
                        local key = e.t:match("%-(.+)$") or e.t
                        countsI[key] = (countsI[key] or 0) + 1
                    end
                end
                -- Pending production counts too: the snapshot cannot see a
                -- unit still inside the factory. Per-type map (not a single
                -- slot): intervening E1/dog queues used to overwrite the
                -- ENGINEER pending entry and it got re-queued every window.
                if st.pendingInf then
                    for pType, pFrame in pairs(st.pendingInf) do
                        if frame - pFrame < 3600 then
                            countsI[pType] = (countsI[pType] or 0) + 1
                        end
                    end
                end
                local buildableI = {}
                local okBI, listI = pcall(AI.GetBuildableInfantry, h)
                if okBI and type(listI) == "table" then
                    for _, id in ipairs(listI) do buildableI[id] = true end
                end
                local pickI, roleI = pdPick(INF_PLAN, countsI, buildableI)
                if pickI then
                    local okQI, qI = pcall(AI.BeginInfantryProduction, h, pickI)
                    if okQI and qI == true then
                        st.lastInf = frame
                        if not st.pendingInf then st.pendingInf = {} end
                        st.pendingInf[pickI] = frame
                        dlog("BUILD_INF", frame, string.format(
                            "house=%s role=%s type=%s", tostring(h:GetName()), roleI, pickI))
                    end
                end
            end
        end

        -- Aircraft queue (airfield factory, independent decision window).
        if type(AI.BeginAircraftProduction) == "function"
            and frame - (st.lastAir or 0) >= PD_DECIDE_EVERY then
            local progA
            pcall(function() progA = AI.GetAircraftConstructionProgress(h) end)
            if not (progA and progA.busy == true) then
                local countsA = {}
                for _, e in ipairs(units) do
                    if e.oh == h then
                        local key = e.t:match("%-(.+)$") or e.t
                        countsA[key] = (countsA[key] or 0) + 1
                    end
                end
                local buildableA = {}
                local okBA, listA = pcall(AI.GetBuildableAircraft, h)
                if okBA and type(listA) == "table" then
                    for _, id in ipairs(listA) do buildableA[id] = true end
                end
                local pickA, roleA = pdPick(AIR_PLAN, countsA, buildableA)
                if pickA then
                    local okQA, qA = pcall(AI.BeginAircraftProduction, h, pickA)
                    if okQA and qA == true then
                        st.lastAir = frame
                        dlog("BUILD_AIR", frame, string.format(
                            "house=%s role=%s type=%s", tostring(h:GetName()), roleA, pickA))
                    end
                end
            end
        end

        ::next_house::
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
local FLANK_EVERY_MIN = 900
local FLANK_EVERY_MAX = 1500
local FLANK_MIN_UNITS = 4
local FLANK_MAX_UNITS = 6
local AIR_MIN_UNITS = 4 -- Allied airfield has 4 pads; launch as soon as a pack is ready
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
        st = { front=0, flank=0, air=0, kite=0, built=0, lost=0, lastUnits=0, wfIdle=0, wfTicks=0, lastKpi=0 }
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
    local seen = {}
    local list = {}
    local function add(h)
        if not h or seen[h] then return end
        -- skip neutral/special/civilian
        if isNeutralHouse(h) then seen[h]=true; return end
        -- keep AI houses only (not human-controlled). Prefer IsControlledByHuman if available.
        local human = false
        if type(h.IsControlledByHuman) == "function" then
            local ok,v = pcall(h.IsControlledByHuman, h); human = ok and v == true
        end
        if human then seen[h]=true; return end
        seen[h]=true; list[#list+1]=h
    end
    for _,e in ipairs(units) do add(e.oh) end
    for _,b in ipairs(buildings) do add(b.oh) end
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

    -- Gather units
    local okU, unitList = pcall(function() return World and World.GetUnits and World.GetUnits() end)
    if okU and type(unitList) == "table" then
        for _, u in ipairs(unitList) do
            local okA, alive = pcall(u.IsAlive, u)
            if okA and alive then
                local e = snapOf(u, "unit")
                if e.id then byId[e.id] = e end
                units[#units+1] = e
            end
        end
    end
    -- Gather buildings
    local okB, bldList = pcall(function() return World and World.GetBuildings and World.GetBuildings() end)
    if okB and type(bldList) == "table" then
        for _, b in ipairs(bldList) do
            local okA, alive = pcall(b.IsAlive, b)
            if okA and alive then
                local e = snapOf(b, "building")
                if e.id then byId[e.id] = e end
                buildings[#buildings+1] = e
            end
        end
    end

    local aiHouses = getHouses(units, buildings)
    -- cache for tickScanEvery
    for k in pairs(aiHousesCache) do aiHousesCache[k] = nil end
    for _, h in ipairs(aiHouses) do aiHousesCache[h] = true end

    local alliedCache = {}

    -- Directors (shared control gate is inside directors in this base)
    local okBD = pcall(function() SmartAI.BuildDirector.tick(frame, aiHouses, units, buildings) end)
    if not okBD then dlog("ERR", frame, "BuildDirector tick failed") end
    local okPD = pcall(function() SmartAI.ProductionDirector.tick(frame, aiHouses, units, buildings) end)
    if not okPD then dlog("ERR", frame, "ProductionDirector tick failed") end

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
        if bx and by then
            -- find enemies near core buildings
            local threats = {}
            for _, en in ipairs(enemyU) do
                if en.hasPos and isCombatUnit(en) then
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
            if #threats > 0 then
                -- sort threats by distance to base
                table.sort(threats, function(a,b) return dist2(a.x,a.y,bx,by) < dist2(b.x,b.y,bx,by) end)
                local threat = threats[1]
                for _, e in ipairs(ownU) do
                    if defOrders >= (P.defenseN or 3) then break end
                    if not assigned[e.id] and isGroundCombat(e) and not typeIn(KITE_TYPES, e.t) then
                        if unitIdle(e) then
                            local d = dist2(e.x,e.y,threat.x,threat.y)
                            if d <= (P.defenseR or DEFENSE_R) * (P.defenseR or DEFENSE_R) * 4 then
                                if orderAttack(e, threat) then defOrders = defOrders + 1 end
                            end
                        end
                    end
                end
            end
        end

        -- === ATTACK DIRECTOR (3 vectors) ===
        local ownCx, ownCy = bx, by
        if not ownCx then ownCx, ownCy = centroid(ownB) end
        local ex,ey,en = centroid(enemyB)
        if not ex then ex,ey = centroid(enemyU) end

        -- Front Push ("Молот")
        st.front = cleanDeadPool(st.front, byId)
        markAssigned(assigned, st.front)
        if frame - (st.lastFrontEval or 0) >= ATK_EVAL_EVERY then
            st.lastFrontEval = frame
            -- build/refresh front pool (free ground combat units only)
            if not st.frontGathering or #st.front == 0 then
                local pool = {}
                for _, e in ipairs(ownU) do
                    if not assigned[e.id] and isGroundCombat(e) and not typeIn(KITE_TYPES, e.t) then
                        pool[#pool+1] = e
                    end
                end
                -- compose: some line + some AA + up to 3 arty
                table.sort(pool, function(a,b) return (a.cost or 0) > (b.cost or 0) end)
                local chosen, artyN, aaN = {}, 0, 0
                for _, e in ipairs(pool) do
                    if #chosen >= 24 then break end
                    local take = false
                    if isFrontArty(e) then
                        if artyN < 3 then take=true; artyN=artyN+1 end
                    elseif isAAUnit(e) and not isFrontLine(e) then
                        if aaN < 3 then take=true; aaN=aaN+1 end
                    else
                        take = true
                    end
                    if take then chosen[#chosen+1] = e.id end
                end
                st.frontPool = chosen
                st.frontGathering = #chosen >= FRONT_MIN_UNITS
                st.frontGatherStart = frame
            end
        end

        if st.frontGathering then
            st.front = cleanDeadPool(st.front, byId)
            -- ensure front members are those still alive from pool
            st.front = {}
            for _, id in ipairs(st.frontPool) do if byId[id] then st.front[#st.front+1]=id end end
            local gathered = 0
            for _, id in ipairs(st.front) do local e=byId[id]; if e and not unitIdle(e) then gathered=gathered+1 end end
            -- consider "gathered" as alive+issued; since we issue once, use count alive
            local aliveN = #st.front
            local wantN = math.max(1, #st.frontPool)
            local ready = (aliveN >= math.max(FRONT_MIN_UNITS, math.floor(wantN * FRONT_MIN_READY)))
            local timedOut = (frame - st.frontGatherStart) >= FRONT_TIMEOUT
            if (ready or timedOut) and aliveN >= FRONT_MIN_UNITS and frame - st.lastFront >= FRONT_COOLDOWN then
                local sx,sy = ownCx,ownCy
                local cx,cy = centroid(poolMembers(st.front, byId))
                if cx then sx,sy=cx,cy end
                local tgt, tx, ty = chooseFrontTarget(enemyB, enemyU, sx or 0, sy or 0)
                if tx and ty then
                    local sent = 0
                    for _, id in ipairs(st.front) do
                        local e = byId[id]
                        if e then
                            -- line units attack-move by attacking target; arty handled by kite/attack
                            if issueAttackOrMove(e, tgt, tx, ty) then sent = sent + 1 end
                        end
                    end
                    st.lastFront = frame
                    st.frontGathering = false
                    st.frontPool = {}
                    getKpi(hk).front = getKpi(hk).front + 1
                    dlog("ATK_FRONT", frame, string.format("house=%s sent=%d target=%s at=%s,%s", hk, sent, tostring(tgt and tgt.t), tostring(tx), tostring(ty)))
                end
            end
        end
        markAssigned(assigned, st.front)

        -- Flank Raid ("Нож в бок")
        st.flank = cleanDeadPool(st.flank, byId)
        markAssigned(assigned, st.flank)
        if st.nextFlankAt == 0 then st.nextFlankAt = frame + 900 end
        if frame >= st.nextFlankAt and frame - st.lastFlank >= FLANK_EVERY_MIN then
            local candidates = {}
            for _, e in ipairs(ownU) do
                if not assigned[e.id] and isFastFlanker(e) and unitIdle(e) then candidates[#candidates+1] = e end
            end
            table.sort(candidates, function(a,b) return (a.cost or 0) > (b.cost or 0) end)
            local chosen = {}
            for i=1, math.min(FLANK_MAX_UNITS, #candidates) do chosen[#chosen+1] = candidates[i] end
            if #chosen >= FLANK_MIN_UNITS and ownCx and ex then
                local side = st.flankSide or 1
                st.flankSide = -side
                local wx, wy = sideWaypoint(ownCx, ownCy, ex, ey, side, 25)
                local sx, sy = centroid(chosen)
                local tgt, tx, ty, why = chooseFlankTarget(enemyB, enemyU, ex, ey)
                if tx and ty then
                    local sent = 0
                    for _, e in ipairs(chosen) do
                        -- first move to waypoint, then attack target (simple: attack target directly after move issue by MoveTo waypoint then Attack)
                        -- safest: MoveTo waypoint now; Attack issued too (last order wins in engine queue) -> use Attack to target but waypoint gives route hint not guaranteed.
                        -- Practical: send Attack to a virtual point? No. We'll MoveTo waypoint for fast units, then also issue Attack to target to bias.
                        pcall(e.u.MoveTo, e.u, wx, wy)
                        if tgt and tgt.u then pcall(e.u.Attack, e.u, tgt.u) else pcall(e.u.AttackMove, e.u, tx, ty) end
                        -- if AttackMove not available, fallback Attack target / MoveTo
                        if not tgt then pcall(e.u.MoveTo, e.u, tx, ty) end
                        st.flank[#st.flank+1] = e.id
                        sent = sent + 1
                    end
                    st.lastFlank = frame
                    st.nextFlankAt = frame + FLANK_EVERY_MIN + math.random(0, FLANK_EVERY_MAX - FLANK_EVERY_MIN)
                    getKpi(hk).flank = getKpi(hk).flank + 1
                    dlog("ATK_FLANK", frame, string.format("house=%s side=%d sent=%d waypoint=%d,%d target=%s why=%s", hk, side, sent, wx, wy, tostring(tgt and tgt.t), tostring(why)))
                end
            else
                st.nextFlankAt = frame + 450 -- retry later
            end
        end
        markAssigned(assigned, st.flank)

        -- Air Strike (vector 3)
        st.air = cleanDeadPool(st.air, byId)
        markAssigned(assigned, st.air)
        if frame - st.lastAir >= AIR_COOLDOWN then
            local air = {}
            for _, e in ipairs(ownU) do
                if not assigned[e.id] and isAirCombat(e) and unitIdle(e) then air[#air+1] = e end
            end
            if #air >= AIR_MIN_UNITS then
                local chosen = {}
                for i=1, math.min(AIR_MAX_UNITS, #air) do chosen[#chosen+1]=air[i] end
                -- priority: enemy power (if front active/recent) -> AA/SW -> harvesters
                local tgt = nil
                if frame - st.lastFront < 1200 then
                    tgt = nearestEnemyPower(enemyB, ex or 0, ey or 0)
                end
                if not tgt then
                    -- AA/superweapon/tech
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
                    local sent=0
                    for _, e in ipairs(chosen) do
                        if issueAttackOrMove(e, tgt, tgt.x, tgt.y) then sent=sent+1; st.air[#st.air+1]=e.id end
                    end
                    st.lastAir = frame
                    getKpi(hk).air = getKpi(hk).air + 1
                    dlog("ATK_AIR", frame, string.format("house=%s sent=%d target=%s at=%d,%d", hk, sent, tostring(tgt.t), tgt.x, tgt.y))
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

        -- === KPI every ~3000 frames ===
        do
            local k = getKpi(hk)
            local combat = 0
            for _, e in ipairs(ownU) do if isCombatUnit(e) then combat=combat+1 end end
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
                dlog("KPI", frame, string.format("house=%s credits=%s harv=%d wf=%d ref=%d combat=%d lost=%d front=%d flank=%d air=%d kite=%d wfIdlePct=%d%%",
                    hk, tostring(credits), harvCount, wfCount, refCount, combat, k.lost, k.front, k.flank, k.air, k.kite, idlePct))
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
