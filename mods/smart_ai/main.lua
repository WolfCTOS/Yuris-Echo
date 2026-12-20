-- Version- Alpha 0.5.0
--
-- MODULE MAP (Alpha 0.3.0):
--   * BuildDirector      - base construction decisions (AI.QueueBuilding;
--                          SetConstructionControl owned by ONE shared gate)
--   * ProductionDirector - land/air unit production (AI.BeginUnitProduction,
--                          AI.BeginInfantryProduction, AI.BeginAircraftProduction)
--                          plus naval queueing through AI.QueueUnit
--   * AttackDirector     - adaptive attack waves (gather -> launch)
--   * NavalDirector      - existing-ship command (deny / own-defense / bombard)
--   * EarlyWarning       - outer-ring approach detection + proactive intercept
--   * Officer/Commander  - point defense, rally, recall, raid, escort, hero,
--                          miner, garrison, capture assets, superweapons
--
-- Frame-to-second comments in this file assume 30 logic frames per second
-- (repo docs: default skirmish/multiplayer GameSpeed is 30 FPS; CnCNet's
-- maxgameticks cap may allow up to 60 FPS and MAX can run faster).
local util = require("framework.util")
local ForceGroup = require("framework.force_group")
local Tactical = require("framework.tactical")

local SmartAI = {}

-- Shared tables stored on SmartAI (the main chunk is at Lua's 200-local
-- limit; new state must live in closures or on this table).
SmartAI._SW_TYPES = {
    GAWEAT = true, GACSPH = true, NAMISL = true, NAIRON = true,
    YAGNTC = true, YAPPET = true,
}
-- Verified garrisonable structures (rulesmd.ini: NABNKR has
-- CanBeOccupied=yes; BUNKER/NAPILL are kept as harmless legacy aliases).
SmartAI._GARRISON_TYPES = {
    BUNKER = true, NAPILL = true, GAPILL = true, NABNKR = true,
}
SmartAI._earlyWarnHeld = {}
SmartAI._swSquadHeld = {}
SmartAI._assignedSet = {}
SmartAI._unitById = {}
SmartAI._bldById = {}
SmartAI._yardWin = {}
SmartAI._controlActive = {}
SmartAI._garrisonHeld = {}

-- Core base buildings exclude captured neutral/tech (CA*) structures unless
-- the house has no non-CA buildings left. Used to keep far-forward derricks
-- from freezing macro / draining the main army.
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

-- CORE PRINCIPLE (M2, 2026-09-25 — read before extending this mod):
-- SmartAI does not create the battlefield situation it reacts to.
-- It exploits the battlefield situation created by the existing game AI.
--
-- Consequences for every future check:
--   * No spawns (zero SpawnUnit in this file). Production is limited to
--     the Director modules above: AI.QueueBuilding for base construction,
--     AI.Begin*Production for land/air units, and AI.QueueUnit for the
--     naval queue only (the legacy naval path that reaches shipyards).
--   * No order lease (vanilla re-selects eventually). We issue transition-
--     only orders + cooldowns and measure persistence via readback, never
--     assume it. Fighting units are NEVER yanked.
--   * Vanilla owns the mass (attack waves, demo-truck teams, base building).
--     SmartAI owns the point decisions on top: which economy to snipe,
--     when to retreat, whom to escort, when to stand down the base.
--   * A layer that needs vanilla to leave units idle will starve live
--     (proven 2026-09-25: idle pool=0 all match) — always add the
--     marching-not-fighting second choice.
--   * Surrender is a conjunction (no Barracks AND no WF AND no MCV/CY),
--     never a single-building trigger; anchor tables err toward DELAYING.


-- Difficulty: "auto" | "easy" | "medium" | "hard" (default "auto").
-- "auto" (2026-09-25, per-house): each AI house gets the preset matching
-- its lobby AI difficulty via house:GetAIDifficulty() (LuaAPI Beta M1,
-- normalized "easy"|"normal"|"hard"; engine stores it reversed). "normal"
-- maps to the medium preset. Old DLL (binding absent -> nil) or any
-- unexpected value falls back to SmartAI.DIFFICULTY_FALLBACK for that
-- house. A fixed value ("easy"/"medium"/"hard") still applies to every
-- AI house and remains the test override.
-- Design note (unchanged): presets scale OBSERVATION and TEMPO only —
-- scan cadence, radii, defender counts, cooldowns. No preset grants
-- production, credits, spawn or any economy cheat: the intelligence split
-- is behavioral (easy = rally only; medium = full behavior; hard = same
-- brain, faster reactions), never economic.
SmartAI.DIFFICULTY = "auto"
SmartAI.DIFFICULTY_FALLBACK = "medium"

-- Engine defeat transition on surrender: OFF (2026-09-26).
--
-- When true, a house that satisfies the surrender DoD is additionally passed
-- to Engine.__SmartAILose -> HouseClass::Lose(false), which forces the
-- engine's internal defeat transition. Measured consequence in a 1-human +
-- 3-AI match: the engine leaves the game main loop ~90 frames later, at
-- BorrowedTime expiry, and the whole match ends and the process exits
-- (code 0) with every other house still alive and undefeated. Reproduced
-- 3/3. Control-flow counters prove Lose() returns and the detour is merely
-- never entered again.
--
-- False keeps surrender as a DECISION only: the latch, order silence, base
-- liquidation and the HUD notice. Defeat itself stays the engine's job, which
-- is what this mod's architecture says it should be. Flip to true only to
-- reproduce the old behaviour for diagnosis.
SmartAI.SURRENDER_ENGINE_CALL = false

-- Preset key used when a house's difficulty is unknown (old DLL, read
-- failure, unexpected string). Defined before difficultyKey (upvalue).
local PRESET_FALLBACK_KEY = SmartAI.DIFFICULTY_FALLBACK

-- Map a house's engine difficulty string to a preset key. Unknown/nil ->
-- the fallback key. Pure function; harness-covered.
local function difficultyKey(level)
    if level == "easy" then return "easy" end
    if level == "normal" then return "medium" end
    if level == "hard" then return "hard" end
    return PRESET_FALLBACK_KEY
end

local PRESETS = {
    easy = {
        scan = 60,
        rallyEvery = 300,
        directors = false,
        earlyWarn = false,
        guard = false, escort = false, garrison = false,
        recall = false, defense = false, raid = false,
        hero = true, heroLeash = 8, heroEvery = 900, heroRetreat = false,
    },
    medium = {
        scan = 30,
        rallyEvery = 150,
        directors = true,
        earlyWarn = true,
        approachR = 36, approachConfirmN = 2, approachClearN = 4,
        approachMinSev = 2.0, approachDefendersN = 3, approachMaxDefenders = 6,
        guard = true, escort = true, garrison = true,
        recall = true, defense = true, raid = true, radevac = true,
        buildlaw = true, miner = true, hero = true,
        heroLeash = 25, heroEvery = 600, heroRetreat = false,
        intruderR = 18, assignR = 35, defendersN = 2, defenseEvery = 150,
        confirmN = 2, clearN = 4, marchRecall = true, redirectEvery = 300,
        raidN = 4, raidMin = 3, raidQuiet = 600, raidEvery = 600,
        raidRange = 60, raidRetreatMult = 2,
    },
    hard = {
        scan = 15,
        rallyEvery = 90,
        directors = true,
        earlyWarn = true,
        approachR = 44, approachConfirmN = 1, approachClearN = 6,
        approachMinSev = 1.5, approachDefendersN = 4, approachMaxDefenders = 8,
        guard = true, escort = true, garrison = true,
        recall = true, defense = true, raid = true, radevac = true,
        buildlaw = true, miner = true, hero = true,
        heroLeash = 25, heroEvery = 300, heroRetreat = true,
        intruderR = 24, assignR = 45, defendersN = 3, defenseEvery = 90,
        confirmN = 1, clearN = 6, marchRecall = true, redirectEvery = 180,
        raidN = 5, raidMin = 3, raidQuiet = 450, raidEvery = 450,
        raidRange = 80, raidRetreatMult = 2,
    },
}

-- Per-house preset cache ("auto" difficulty): house userdata -> preset
-- table. MUST stay above paramsFor: Lua binds upvalues lexically, and a
-- declaration below it would silently become a global (the same live bug
-- class the officerReset NOTE below documents). Cleared by officerReset.
local houseParamsCache = {}
-- Houses seen at the last scan (userdata keys). Lets the per-frame scan
-- gate compute the FASTEST house cadence without re-enumerating houses
-- every frame. Rebuilt each scan; cleared by officerReset on restart.
local aiHousesCache = {}

-- Global preset: fixed difficulty modes, harness override, and the
-- fallback used when per-house data is unavailable.
local function params()
    local key = SmartAI.DIFFICULTY
    if key == "auto" then key = SmartAI.DIFFICULTY_FALLBACK end
    return PRESETS[key] or PRESETS.medium
end

-- Per-house preset (Beta M1, "auto"): resolves the house's engine
-- difficulty to a preset table. Read via a pcall'd house:GetAIDifficulty()
-- when available (binding present on the current DLL); nil result, absent
-- binding, or read error all fall back to the global params(). Results are
-- cached per house for the whole match (the lobby value never changes
-- mid-match; userdata identity makes the table safe), so a hostile state
-- cannot appear per scan. Cleared by officerReset on match restart.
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

-- Per-frame scan-gate cadence: in "auto", the tick runs at the FASTEST
-- AI house's scan (a hard AI must actually see the battlefield at 15f,
-- not at the fallback's 30f); houses are the cache from the previous
-- scan (empty on the very first tick -> fallback). Fixed modes keep the
-- global preset's scan. Mixed-lobby note: slower houses therefore get
-- their layers evaluated at the faster tick too — order RATES stay
-- per-house (every layer is cooldown-gated by its own preset); what
-- moves at the tick cadence is detection granularity (confirmN counts
-- scans), which is acceptable and documented.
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
-- Processed-scan counter this match (BUILDLAW birth rule: scan 1 is
-- load-time / pre-placed inventory). Declared here: officerReset and
-- Update both assign it, and Lua binds upvalues lexically.
local scanCounter = 0

-- ---------------------------------------------------------------------------
-- Capture-aware valuables guard (MVP): high-value own units avoid lone
-- exposure to observable vanilla mind-control threats. Vanilla capture
-- itself is untouched and unimplemented here: this only reads owner /
-- type / position via LuaAPI and issues standard MoveTo orders.
--
-- Vanilla ground truth being reasoned about (not implemented): Yuri
-- mind-control units flip a victim's owner (Yuri clone, Yuri Prime,
-- Mastermind; Hijacker ID unconfirmed and Chaos Drone causes frenzy,
-- not capture, so both are excluded). A flip is observable afterwards
-- as a GetOwner() change on a tracked id.
--
-- VALUABLE_TYPES lists high-value TypeIDs to protect. Extend with real
-- TypeIDs as needed (e.g. a custom Nuclear Truck goes here under the ID
-- of the mod that defines it; no such unit exists in this repo — verified
-- by repo-wide search). THREAT_TYPES lists observable capturer TypeIDs:
-- MIND was observed live; YURIPR/YURI are rules/wiki IDs for Yuri Prime
-- and the Yuri clone (both mind-control infantry).
-- ---------------------------------------------------------------------------

local VALUABLE_TYPES = {
    APOC = true,               -- Apocalypse: expensive, slow, high-value
    HTNK = true,               -- Rhino: main-line armor, capture-observed live
                               -- (HTNK#1058871 Africans -> YuriCountry,
                               -- Dannath session) - lone Rhinos are exactly
                               -- what mind-control punishes
}

local CAPTURE_THREATS = {
    MIND = true,               -- Mastermind: controls vehicles (live-observed)
    YURIPR = true,             -- Yuri Prime: mind control (rules/wiki ID)
    YURI = true,               -- Yuri clone: mind control (rules/wiki ID)
}

local THREAT_RADIUS = 9        -- mind-control engagement envelope class
local HOLD_RADIUS = 4          -- with-group distance: no lone exposure
local REORDER_EVERY = 600      -- refresh pullback at most every ~20 s (30 fps)

local guardState = {}          -- unitId -> { threatened = bool, orderedFrame = n }
local seenOwner = {}           -- unitId -> ownerName (flip observation only)
local guardLastFrame = 0

local function guardReset()
    guardState = {}
    seenOwner = {}
end

-- ---------------------------------------------------------------------------
-- Commander + Officers: AI-house coordination layer (classic split restored:
-- Commander manages the BASE, Officer manages UNITS).
-- One shared scan feeds everything below — no extra World scans. Officers
-- assign ROLES (escort / garrison-screen), never tactics: vanilla AI keeps
-- attacking, officers only attach support.
-- Deterministic (ID-ordered picks, no RNG/clock) and churn-free
-- (transition-only orders + destination memory + refresh caps).
--
-- Escort officer: own ARTILLERY_TYPES (V3, INI-confirmed [V3]) get up to
-- ESCORT_N bodyguards that follow at destination memory. Guards are
-- retained while fighting (not dropped the moment they engage), idle
-- fills first and marching-not-fighting backfills (idle pool is 0
-- live), free guards intercept threats near the V3 with focus fire,
-- and a pressured V3 kites toward its own base. Engaged bodyguards
-- are released, never yanked.
-- Garrison officer (EXPERIMENTAL): idle own infantry near own DEFENSE_TYPES
-- are ordered onto the building cell (vanilla enter-if-garrisonable, screen
-- otherwise). BUNKER id is UNCONFIRMED live (no BUNK* section in the repo's
-- INI subset); the directive log prints the acted type name so a live
-- census confirms it. NAPILL/GAPILL are INI-confirmed but screen-only
-- (not garrisonable).
-- ---------------------------------------------------------------------------

local ARTILLERY_TYPES = { V3 = true }
-- Heroes (sprint 2026-10-03, all presets): Tanya eats infantry +
-- buildings (C4), Boris works vehicles/infantry (AKM; his airstrike has
-- no binding — plain Attack only), Yuri Prime mind-controls via Attack
-- (units/infantry only, never buildings). INI IDs: TANYA/BORIS/YURIPR.
local HERO_TYPES = { TANYA = true, BORIS = true, YURIPR = true }
local HERO_FOCUS_GAP = 1.0 -- hard: no flip-flop below this value gain
local HERO_RETREAT_HP = 0.30 -- hard: below this fraction, back to anchor
-- T3 armor (Battle-Lab-gated, INI-verified IDs: APOC/BFRT/SREF/MGTK).
-- V3 stays its own category (escort principal, never a hunter).
local T3_TYPES = { APOC = true, BFRT = true, SREF = true, MGTK = true }
-- VALOR (sprint 2026-10-03): veterans/elites are force multipliers —
-- killing the enemy's first is worth more than the chassis, and
-- spending our own as bait is never allowed. Shared bonus so retarget
-- and HERO scoring agree on what a crack target is worth.
local VALOR_VET = 1.0
local VALOR_ELITE = 2.0
local VALOR_HERO = 1.5
local VALOR_T3 = 1.0
-- A veteran 0.1 from elite denies almost like an elite: progress tops up
-- the veteran bonus linearly (0.9-vet ≈ +1.9). Rookies get no top-up —
-- denying the elite transition outranks denying the veteran one.
-- VALOR_KEEP: own units at/above this progress are investment worth
-- protecting (feint/wave), even while still rookie.
local VALOR_KEEP = 0.5
local function valorBonus(u)
    if u.k ~= "unit" and u.k ~= "infantry" then return 0 end
    local b = 0
    if u.vet == "elite" then b = b + VALOR_ELITE
    elseif u.vet == "veteran" then
        b = b + VALOR_VET + (u.vetProgress or 0)
    end
    if HERO_TYPES[u.t] then b = b + VALOR_HERO end
    if T3_TYPES[u.t] then b = b + VALOR_T3 end
    return b
end
-- Own precious: veterans/elites, half-invested near-promotions, T3.
-- Feint and wave-shepherd consult this, never role code twice.
local function isPrecious(u)
    return u.vet ~= "rookie" or (u.vetProgress or 0) >= VALOR_KEEP
        or T3_TYPES[u.t] == true
end
-- Base-defense scoring set (verified rulesmd.ini IDs): NALASR Sentry Gun,
-- GAPILL Pill Box, YAGGUN Gattling Cannon, NAFLAK Flak Cannon, TESLA Tesla
-- Coil, ATESLA Prism Cannon, NASAM Patriot, GTGCAN Grand Cannon, NABNKR
-- Battle Bunker, NATBNK Tank Bunker. Garrisonable structures live in
-- SmartAI._GARRISON_TYPES (split from base-defense scoring).
local DEFENSE_TYPES = {
    NALASR = true, GAPILL = true, YAGGUN = true, NAFLAK = true,
    TESLA = true, ATESLA = true, NASAM = true, GTGCAN = true,
    NABNKR = true, NATBNK = true,
}
local HARVESTER_TYPES = { SMIN = true, HARV = true, CMIN = true }
local MCV_TYPES = { AMCV = true, SMCV = true, YMCV = true }
-- Military naval types (movement-zone ships). Land layers must never
-- draft these (they cannot path ashore; goal doc: water/land estimates
-- stay unmixed). The Naval Director (below, after AttackDirector) is
-- their only SmartAI commander. IDs = NAVAL_PROBE_TYPES census set.
-- Stored on SmartAI (not a file local): the main chunk is exactly at
-- Lua's 200-local limit, one more local breaks compilation at line ~1549.
SmartAI._NAVAL_TYPES = {
    SUB = true, HYD = true, BSUB = true, SAPC = true, SQD = true,
    DRED = true, AEGIS = true, DLPH = true, DEST = true, LCRF = true,
    CARRIER = true, YHVR = true, CDEST = true,
}

-- Production anchors for strategic-defeat detection (Phase 1).
-- Source tags: [LIVE] = seen in live [SMARTAI][BASE] lines; others are
-- pre-existing/ModEnc knowledge marked [UNVERIFIED]. Fail-safe direction:
-- an extra entry can only DELAY surrender (never cause a false one), while
-- a missing entry could cause one — so uncertain IDs stay IN until live
-- BASE lines confirm or deny them. TODO: confirm unverified IDs live.
local ANCHOR_BARRACKS = {
    NAHAND = true, -- [LIVE] Soviet Barracks
    NABRCK = true, -- [UNVERIFIED]
    GAPILE = true, -- [UNVERIFIED] Allied Barracks
    YABRCK = true, -- [UNVERIFIED] Yuri Barracks
}
local ANCHOR_WF = {
    NAWEAP = true, -- [LIVE] Soviet War Factory
    GAWEAP = true, -- [LIVE] Allied War Factory
    YAWEAP = true, -- [UNVERIFIED] Yuri War Factory
    YWEAP = true,  -- [UNVERIFIED] alt Yuri War Factory id
}
local ANCHOR_MCV = {
    AMCV = true, SMCV = true, YMCV = true, -- pre-existing MCV trio
    NACNST = true, -- [LIVE] Soviet Construction Yard (deployed MCV)
    GACNST = true, -- [LIVE] Allied Construction Yard
    YACNST = true, -- [UNVERIFIED] Yuri Construction Yard
}

-- Surrender futility (user ruling 2026-09-25): with anchors gone the
-- house cannot recover; it surrenders only when its remaining combat
-- value is below this ratio of the strongest enemy's (futility).
-- Tunable; harness uses clear-cut ratios, live feel decides the number.
local SURRENDER_FUTILITY_RATIO = 0.25

local surrendered = {} -- house -> latch frame (Phase 1: order silence)

local ESCORT_N = 3
local ESCORT_RADIUS = 6
local ESCORT_EVERY = 300
local ESCORT_DRAFT_RADIUS = 25 -- bodyguards draft near their V3 only: a guard
                               -- trekking 100 cells across the map is not an
                               -- escort, and far V3s must not eat home
                               -- defenders / recall candidates (live T15 bug)

-- Bodyguard combat (vs tank rushes on the V3): guards engage hostiles
-- closing on their principal instead of standing next to it, and a
-- pressured V3 steps off toward its own lines instead of dying in
-- place. All transition-only + cooldown-gated, like every other order
-- in this file; vanilla may still yank — persistence is measured via
-- readback/divergence, never assumed.
local ESCORT_COMBAT_R = 15      -- guards Attack hostiles this close to the V3
local ESCORT_COMBAT_EVERY = 150 -- per-guard intercept cooldown (frames)
local V3_KITE_R = 12            -- threat this close -> the V3 itself retreats
local V3_KITE_EVERY = 300       -- V3 kite cooldown (frames)
local V3_KITE_DIST = 8          -- kite step in cells
local GARRISON_N = 1 -- v0.5.0: was 3; garrison ate the whole order budget live (211/218 orders in the 2026-12-20 match) while PointDefense/Rally starved
local GARRISON_RADIUS = 12
local GARRISON_EVERY = 1800 -- v0.5.0: was 600; a bunker's screen is a set-and-forget posture, not a per-10s churn source
SmartAI.GARRISON_MAX_HOUSE_BUNKERS = 3 -- v0.5.0: cap structures SmartAI actively fills per house (the rest hold whoever already sits there); on SmartAI (200-local cap)
-- Within 2 cells of the ordered cell = holding (no re-issue, no slot).
local GARRISON_REACHED_R2 = 4

-- Base-threat recall: presence-based. RECALL_TYPES are committed long-range
-- attackers worth bringing home.
-- KIROV id UNCONFIRMED live (no KIROV section in the repo INI subset,
-- never seen in census) — the recall log prints the acted type name.
local RECALL_TYPES = { V3 = true, KIROV = true }
local RECALL_THREAT_RADIUS = 20
local RECALL_THREAT_N = 3
local RECALL_FAR = 30
-- Wave-shepherd tuning (M3 initiative protection): a marching AI wave
-- far from home facing overwhelming LOCAL strength is feeding, not
-- attacking (the user's "reflex" — free kills every match). Lone units
-- below WAVE_MIN are left alone (scouts/repositioning, not attacks).
local WAVE_FAR = 25 -- must be this far from home to count as attacking
local WAVE_R = 12 -- fellow marchers inside this radius form the wave
local WAVE_MIN = 3 -- smaller groups are left alone
local WAVE_THREAT_R = 15 -- enemy combat inside this radius threatens
local WAVE_DOOM_MULT = 3 -- threat >= wave x mult: call it off
local RECALL_EVERY = 300

-- RALLY threat radius (2026-09-26): an own building with a hostile combat
-- unit inside this radius is a breach. Tighter than RECALL_THREAT_RADIUS (20)
-- and much tighter than the point-defense intruderR (18) because this is
-- PER BUILDING, not per base: a raider 18 cells from building X is not
-- threatening X. 10 cells covers the firing envelope of direct-fire units
-- plus their approach, so a reserve ordered here arrives in time.
-- The old trigger was "own building below 85% max HP", which was a sampling
-- race: a building can be destroyed between two scans, and two consecutive
-- live matches logged RALLY_BREACH = 0 while a BASE line showed NAMISL at
-- 585/1000 (58.5%). Proximity is observable every scan and cannot be missed
-- between frames.
local RALLY_THREAT_R = 10
local RALLY_THREAT_R2 = RALLY_THREAT_R * RALLY_THREAT_R

-- M2-C3 raider force: economy snipe values (data, not branches).
-- Refinery/power/tech IDs verified in rulesmd.ini: NAREFN/GAREFN/YAREFN,
-- NAPOWR/GAPOWR/YAPOWR, NATECH/GATECH/YATECH. NAFLAK (Flak cannon) is a
-- verified base-defense building.
local RAID_REFINERY = { NAREFN = true, GAREFN = true, YAREFN = true }
local RAID_POWER = { NAPOWR = true, GAPOWR = true, YAPOWR = true }
local RAID_TECH = { NATECH = true, GATECH = true, YATECH = true }
local RAID_AA_BUILDING = { NAFLAK = true }

-- Prefixed IDs (e.g. RAZER-NAREFN on modded maps): match exact or
-- "-SUFFIX" so mod namespaces never blind a layer (proven 2026-09-25:
-- belief + raid valuation missed a full-HP RAZER-NAREFN). Dash required —
-- "XNAREFN" without one does not match. Sets stay tiny; linear scan is
-- cheaper than the native calls this code already makes per tick.
local function typeIn(set, t)
    if not t or t == "" then return false end
    if set[t] then return true end
    for k in pairs(set) do
        if t:sub(-(#k + 1)) == "-" .. k then return true end
    end
    return false
end

local function raidTargetValue(e)
    if e.k == "building" then
        if typeIn(RAID_REFINERY, e.t) then return 3.0 end
        if typeIn(RAID_POWER, e.t) then return 2.5 end
        if typeIn(RAID_TECH, e.t) then return 2.0 end
        if typeIn(RAID_AA_BUILDING, e.t) then return 1.5 end
        return 1.0
    end
    if HARVESTER_TYPES[e.t] then return 2.0 end -- mobile economy fallback
    return 0.0 -- raiders snipe economy, not meat (C3 scope)
end

-- ---------------------------------------------------------------------------
-- M2-C1 Belief / Memory (grudge slice): repeated economic attacks change
-- future raid targeting. EVENT (HP drop or kill of own economy with an
-- enemy near) -> MEMORY (grudge[aiHouse][enemyHouse] count) -> BELIEF
-- (raid value multiplier for that owner's candidates) -> DIFFERENT
-- DECISION (BELIEF_EFFECT when the winner flips). Pure Lua, in-match
-- only (cleared by officerReset — never persist.lua: cross-match memory
-- must not drive deterministic in-match decisions). No RNG, ID-tiebreaks.
-- ---------------------------------------------------------------------------

local GRUDGE_W = 0.5            -- value multiplier per remembered attack
local GRUDGE_CAP = 4            -- max counted attacks per house pair
local GRUDGE_ATTRIB_R = 12      -- attribution radius (cells, mirrors retreat scan)
local ECON_EVENT_EVERY = 300    -- per-victim event cooldown (frames)

local function isEconAsset(e)
    if e.k == "building" then
        return typeIn(RAID_REFINERY, e.t)
            or typeIn(RAID_POWER, e.t) or typeIn(RAID_TECH, e.t)
    end
    return HARVESTER_TYPES[e.t] == true
end

-- Point defense (fixes "parked army at the base is ignored"): enemy ground
-- mobiles inside INTRUDER_RADIUS of any own building are intruders.
-- Tier 1: idle own vehicles near the intruder get Attack orders (transition-
-- only + refresh cap). Tier 2 (march recall): a CONFIRMED intrusion (seen N
-- consecutive scans) pulls marching (non-idle, non-attacking) ground units
-- back with MoveTo; units actually fighting (IsAttacking) are NEVER yanked,
-- and unknown attack state (no binding) means skip — never assume.
local DEFENSE_KINDS = { unit = true, infantry = true }

-- Suicide-unit types: threat != price (a DTRUCK costs little but one-shots
-- a building). Ranked before everything in intruder sort (data, not logic).
-- DTRUCK INI-confirmed ([DTRUCK] Demolitions Truck, repo INI set).
local SUICIDE_TYPES = { DTRUCK = true }

-- M2-C4 air defense (data): AA-capable mobile types, drafted first (and
-- exclusively from infantry) against air intruders. All INI-confirmed:
-- HTK Flak Track, FLAKT Flak Trooper, FV Allied IFV, YTNK Gattling Tank.
-- AIR_RAIDERS covers bombers that read as kind=="unit" live (ZEP Kirov —
-- engine ground truth per M1 anomaly note; KIROV kept as harmless extra).
-- kind=="aircraft" (jets etc.) is always air, no list needed.
local AA_TYPES = { HTK = true, FLAKT = true, FV = true, YTNK = true }
local AIR_RAIDERS = { ZEP = true, KIROV = true }

local function isAirThreat(e)
    if e.k == "aircraft" then return true end
    return AIR_RAIDERS[e.t] == true
end

-- M2-C4 severity weights (data): suicide 4.0, vehicle 1.0 + cost/2000,
-- infantry 0.5, other 0.5. Levels: LOW < 2.0 (single scout),
-- NORMAL in between, HIGH >= 6.0 (push).
local SEV_SUICIDE = 4.0
local SEV_INFANTRY = 0.5
local SEV_LOW_BELOW = 2.0
local SEV_HIGH_FROM = 6.0

-- Lease-lite (weakness fix): advice the engine overwrote gets bounded
-- re-asserts, then a release. A native lease primitive would need C++;
-- until its separate Beta case is proven, this is the Lua-side ceiling.
-- The lease window (60f) is SHORTER than Tier-1 refresh (150f) on purpose:
-- the lease is the first responder to a yank; Tier-1 stays the steady
-- allocator. Retry only a live commanded target, max LEASE_RETRIES, then
-- let go (visible as LEASE_REASSERT / LEASE_RELEASED, live-tunable).
local LEASE_RETRIES = 2
local LEASE_RETRY_EVERY = 60

-- Retaliate (M14.1-line self-preservation): an AI combat unit taking fire
-- while holding another target turns onto its assumed attacker (nearest
-- hostile). Corrects only the TARGET via the native path (unit stays in
-- combat — never pulled off, never yanked to base); cooldown-gated, no
-- re-issue inside the window. Skips officer-assigned (roles owned
-- elsewhere) and non-combat types. Apocs CAN hit air — no special case.
local RETALIATE_R = 12
local RETALIATE_EVERY = 300

local function intruderSev(e)
    if SUICIDE_TYPES[e.t] then return SEV_SUICIDE end
    if e.k == "infantry" then return SEV_INFANTRY end
    if e.k == "unit" then return 1.0 + (e.cost or 0) / 2000.0 end
    return 0.5
end

local escortState = {}   -- v3id -> { guards = {ids}, ax, ay, orderedFrame }
local garrisonState = {} -- bldId -> { orderedFrame }
local cmdState = {}      -- house -> { x, y, frame } last breach (Commander blackboard)
local recallState = {}   -- unitId -> { orderedFrame } recalled heavies
local rallyState = {}    -- house -> { x, y, frame } last rally (same-breach cooldown)
local defenseState = {}  -- defenderId -> { targetId, orderedFrame }
local intruderSeen = {}  -- house -> { [intruderId] = { n, lastFrame } }
local defSevLevel = {}   -- M2-C4: house -> last logged severity level
-- M2-C3 raider force: per-AI-house hunter group from idle surplus.
-- raidState[house] = { members = {ids}, targetId, orderedFrame, formedFrame }
local raidState = {}       -- house -> raid group (id-tracked, re-resolved per tick)
local lastThreatFrame = {} -- house -> last frame with intruders or breach (quiet gate)
local raidCooldownUntil = {} -- house -> frame before which no re-form after STANDDOWN
-- M2-C5 execution layer: house -> ForceGroup (CombatStateTracker Observe +
-- Tactical Evaluate/Decide). SmartAI keeps Act (claims/dlog) + target
-- selection (grudge) + coordination. Groups are created on raid FORM and
-- dropped with the group (standdown/retreat keeps it while members live).
local raidGroups = {}

-- M3 SEED — stance + fortunes (character + adaptation from evidence).
-- stanceCache[house] = "rusher" | "turtle": assigned once, first-seen
-- order (deterministic: engine house order — 1v1 showcase rushes, then
-- alternate so mixed lobbies show both characters). Easy preset skips
-- stance (rally-only by design). raidLevel[house] in [-1, +2]: +1 per
-- observed raid WIN (target gone, members alive), -1 per loss tick or
-- wipe; sizes the next form. lastCounter[house]: counterpunch cooldown.
-- All cleared by officerReset; all in-match only (never persist.lua).
local stanceCache = {}
local stanceCount = 0
local stanceAnnounced = {}
local raidLevel = {}
local lastCounter = {}
local feintState = {} -- house -> last feint frame (FEINT_EVERY)
-- Counterpunch tuning: a rusher whose enemy fields this few combat
-- units stops waiting for quiet and finishes. Cooldown between punches.
local PUNCH_WEAK_N = 4
local PUNCH_COOLDOWN = 1800

-- House getter factory (avoids loop-variable capture in closures).
local function houseGetter(h)
    return function() return h end
end

-- === M2-C4 ADAPTATION (Act -> Observe result -> Adapt) ====================
-- Severity re-evaluates the CURRENT threat size every tick. That is
-- re-evaluation, not adaptation: it has no memory of how the previous
-- response went. This table is that memory.
--
-- dEff[aiHouse] = { w = wins, l = losses, streak = consecutive losses,
--                   adaptUntil = frame before which no adapt-pull }
--
-- An "episode" is one point-defense assignment (defenderId -> intruderId)
-- that ENDS. It is resolved in the end-of-Update cleanup, where both
-- liveness facts are already known:
--   defender gone, intruder alive -> LOSS
--   defender alive, intruder gone -> WIN
--   both gone                      -> draw, counted as neither
--   both alive                     -> still ongoing, not counted
--
-- ADAPT_STREAK_TRIGGER consecutive losses arms the adaptation. Rationale: a
-- single loss can be a cornered unit; two in a row is a signal that the
-- current defence allocation is not winning its exchanges.
--
-- Why escalate by pulling units instead of raising `sevN`: measured live,
-- `poolIdle = 0` while `poolOwn = 1..6` -- there are no idle defenders left to
-- draft, so a larger sevN would compute a bigger number and still find zero
-- candidates. Marching units (`attacking == false`) are the pool that actually
-- exists, and march-recall already uses exactly that predicate.
local dEff = {}
local ADAPT_STREAK_TRIGGER = 2
local ADAPT_PULL_MIN_DIST = 25 -- cells from the base anchor; near units are left alone
-- M2-C4 RECOVERY: how many near-reserve units ONE response may commit. Kept at
-- 1 on purpose -- a single loss is a signal to pull in the closest usable unit,
-- not a licence to strip the map. The response is additionally rate-limited by
-- defenseEvery and, per unit, by P.redirectEvery through recallState.
local RECOVERY_MAX_UNITS = 1
local dEffStats = { w = 0, l = 0, pulls = 0, denied = 0, draw = 0, recovery = 0 } -- per-match totals (diagnostic)

-- M2-C1 belief tables (in-match only; cleared by officerReset below).
-- grudge[aiHouse][enemyHouse] = { n = count, lastFrame = frame }
-- econSeen[aiHouse][unitId] = { hp, x, y, eventFrame } prev-tick economy
-- snapshot, PER HOUSE. The outer key is mandatory: the belief loop runs once
-- per AI house with a nowSeen set built from that house alone, so a flat
-- id->snapshot store made every OTHER house's economy look "gone" on every
-- scan -- false ECON_KILLED events, mass pruning, and (because the prune
-- re-seeds eventFrame) a dead per-victim cooldown. See the 2026-09-26 fix.
local grudge = {}
local econSeen = {}
-- Retaliate prev-tick store: combatSeen[unitId] = { hp, retalFrame }.
local combatSeen = {}
-- BUILDING_HIT (v0.5.0, plans.md P0/P1 - the direct-hit reflex): own
-- buildings take fire -> the nearest free local combat unit attacks the
-- shooter. Prev-tick HP store for ALL own buildings (not just economy
-- assets like econSeen): buildingHpSeen[aiHouse][id] = {hp, x, y, hitFrame}.
-- On SmartAI, not locals: the main chunk is at Lua's 200-local limit
-- (adding file-scope locals breaks compilation -- see _NAVAL_TYPES note).
SmartAI._buildingHpSeen = {}
SmartAI.BUILDING_HIT_EVERY = 900 -- per-building response cooldown (frames)
SmartAI.BUILDING_HIT_R = 15 -- responder search radius around the victim
-- Bomber-focus cooldowns: focusState[unitId] = { orderedFrame }.
local focusState = {}
-- NOTE: these MUST stay above officerReset: Lua binds upvalues lexically,
-- so a reset function defined before the local would silently write a
-- global instead (live bug found 2026-09-24: census cadence + divLogged
-- survived match restarts).
local divLogged = {} -- defenderId -> last divergent actual target id logged
local lastCensusFrame = 0

-- RADEVAC (radiation interplay): own infantry out of warned/burning cells.
-- Reads the radiation mod's read-only Mod.GetStatus() via package.loaded
-- (nil when radiation is inactive -> whole layer silent, zero cost).
-- WARNING (12s) evacuates preemptively with a margin; ACTIVE moves out
-- whoever is still inside. Destination is the nearest own building cell
-- (vanilla enter-if-garrisonable, screen otherwise — the player's own
-- counterplay, mirrored). MoveTo only, never Hunt; fighting and
-- unknown-state infantry are never yanked.
local RADEVAC_WARN_MARGIN = 2   -- extra cells of head-start during WARNING
local RADEVAC_EVERY = 300       -- per-unit re-order cooldown (frames)
local RADEVAC_REACHED_R2 = 4    -- within 2 cells of last dest = arrived, hold
-- Mirrors radiation CFG.exempt (units the hazard never hits — ordering them
-- out would be pure churn). Civilian types are excluded separately below.
local RADEVAC_EXEMPT = { AGENT = true, ENGR = true, THIEF = true }
local radEvacState = {} -- unitId -> { orderedFrame, bx, by } last evac dest
local minerState = {} -- unitId -> { orderedFrame, ax, ay } last harvest kick
local retargetState = {} -- unitId -> { orderedFrame } last target switch
-- (declared here: officerReset below assigns it — upvalue rule)
local heroState = {} -- heroId -> { targetId, orderedFrame, posture } HERO officer
local radEvacHud = {} -- house -> last evac HUD frame (900f throttle)
local minerHud = {} -- house -> true once announced per match
local kiteHud = {} -- v3id -> last kite HUD frame (900f throttle)
local waveHud = {} -- house -> last shepherd HUD frame (900f throttle)

-- Read-only pull of the radiation hazard state. Returns nil unless the
-- radiation mod is loaded AND in WARNING/ACTIVE with targets; otherwise
-- phase, radius (cells) and a target list. Never errors outward.
local function radiationStatus()
    if type(package) ~= "table" or type(package.loaded) ~= "table" then
        return nil
    end
    local mod = package.loaded["mods.radiation.main"]
    if type(mod) ~= "table" or type(mod.GetStatus) ~= "function" then
        return nil
    end
    local ok, st = pcall(mod.GetStatus)
    if not ok or type(st) ~= "table" then return nil end
    if st.phase ~= "WARNING" and st.phase ~= "ACTIVE" then return nil end
    if type(st.targets) ~= "table" or #st.targets == 0 then return nil end
    local r = tonumber(st.radius) or 6
    if r < 1 then r = 1 end
    return st.phase, st.targets, r
end

-- ---------------------------------------------------------------------------
-- BUILDLAW: full build-order enforcement for all 3 factions (user:
-- "no more endless debugging" — strict limiters, 2026-09-30).
-- INI ground truth: rulesmd_ref.ini is MODDED (campaign CA* rows, lamps,
-- "intentionally empty" live rulesmd.ini = stock engine rules), so it is
-- advisory only. Encoded below are STOCK-CONFIDENT rows only; anything
-- uncertain is EXCLUDED (unknown = allowed — misses, never false
-- positives). Full extracted graph lives in this header; enforced rows
-- are marked [+], studied-but-excluded [-] with reasons.
--
-- ALLIED unlock spine:
--   Power(GAPOWR) -> Barracks(GAPILE)/Refinery(GAREFN) -> WF(GAWEAP) ->
--   Radar(GAAIRC)/Yard(GAYARD) -> Lab(GATECH) -> superweapons/tech.
--   [+] GATECH <= WF + RADAR
--   [+] GAWEAT/GACSPH/GASPYSAT <= lab
--   [+] NANRCT/NAINDP(+PROC)/GAOREP(+PROC) (high tech)
-- SOVIET unlock spine:
--   Power(NAPOWR) -> Barracks(NAHAND)/Refinery(NAREFN) -> WF(NAWEAP) ->
--   Radar(NARADR)/Yard(NAYARD) -> Lab(NATECH) -> superweapons/tech.
--   [+] NATECH <= WF + RADAR
--   [+] NAMISL/NAIRON <= lab
-- YURI unlock spine:
--   Power(YAPOWR) -> Barracks(YABRCK)/Refinery(YAREFN) -> WF(YAWEAP) ->
--   Lab(YATECH) -> superweapons/tech (Yuri radar IS the Psychic Sensor).
--   [+] YATECH <= WF + RADAR
--   [+] YAGNTC/YAPPET <= lab
-- [-] everything recovery-critical (power/barracks/refineries/factories/
--     yards/depots/radars/defenses): policing recovery order punishes
--     worse than the bypass (live refinery-first: ugly, harmless,
--     self-healing; plus 11 powerless-fixture sells -> surrender
--     cascade in the shared suite). Build ORDER lives in INI Build
--     lists, not in a Lua policeman. Strict where stakes are high.
-- [-] Excluded modded/corrupt rows: GAFWLL, NASAM, NACLON (disputed lab),
-- NAPSIS (comment-corrupted line), NATBNK, NABNKR, GAGREEN, GASAND,
-- GAWALL/NAWALL (walls must never trigger), ATESLA (modded), GAAIRC
-- paradrop dummies AMRADR/NARADR-as-dummy (never AI-owned; inert anyway),
-- campaign CA*/lamps. [-] Pillboxes/flak/gattling (defenses need no
-- strict gate; order unambiguous in practice, stakes nil).
-- [-] CY token everywhere: packed-MCV edge + zero cheat-catching value
-- (AI always starts deployed; "never had CY" is near-impossible).
-- PROC IS encoded (via [General] PrerequisiteProc + SMIN alternate)
-- because NAINDP/GAOREP rows need it; POWER group was dropped with the
-- tier rows (no remaining row references it).
-- Why enforced rows are safe: normal AI order satisfies everything at
-- birth (its own lists walk prereq-consistent), so they fire ONLY on
-- bypass paths (community-confirmed "AI ignores prerequisite") — and
-- the per-type SELL_CAP (default 3, then log-and-leave) bounds even
-- those, so enforcement can tax a cheat without bricking recovery.
-- Rule: a listed building is sold IFF all hold — chain broken NOW,
-- chain broken at BIRTH (birth-legal never touched), never queue-marked
-- fresh at birth (AI.IsQueued: ordered while satisfied =
-- queue-completion; marks refresh while queued, expire QMARK_WINDOW
-- after last sighting), birth scan > 1 (load-time inventory assumed
-- legal), past BUILDLAW_GRACE, per-type sells below SELL_CAP (then
-- log-and-leave), AI house, non-surrendered, preset on.
-- ---------------------------------------------------------------------------
-- RADAR providers (Radar=yes in INI): Allied Airforce Command, SpySat
-- uplink, Soviet Radar Tower, Yuri Psychic Sensor (+AMRADR dummy, inert).
local BUILDLAW_RADAR = { "GAAIRC", "GASPYSAT", "AMRADR", "NARADR", "NAPSIS" }
-- PROC group ([General] PrerequisiteProc): any refinery ever. SMIN is
-- listed alongside (its [General] PrerequisiteProcAlternate role: an
-- undeployed Slave Miner vehicle satisfies PROC — recorded from the
-- units snapshot, see the cur-building loop).
local BUILDLAW_PROC = { "GAREFN", "NAREFN", "YAREFN", "SMIN" }
-- PROC alternate ([General] PrerequisiteProcAlternate): Slave Miner
-- VEHICLE satisfies PROC (Yuri). Recorded from the units snapshot.
local PROC_ALT_TYPES = { SMIN = true }

-- AND of ORs: every entry needs >=1 alternative ever seen.
-- SCOPE (senior cut 2026-09-30, after the tier-row experiment): HIGH
-- STAKES ONLY — labs, superweapons, high tech. Recovery infrastructure
-- (power/barracks/refineries/factories/yards/depots/radars/defenses)
-- is DELIBERATELY UNLISTED: punishing a recovering AI for its rebuild
-- order griefs recovery worse than the bypass itself (proven live:
-- refinery-first after total raze is ugly but harmless; selling it
-- stalls the AI for zero match impact). Build ORDER lives in INI
-- ([AI] BuildPower/BuildRefinery/... + ScriptTypes), not in a Lua
-- policeman — a snapshot layer cannot guide construction, only punish
-- it. BARRACKS specifically broke the shared defense suite first
-- (11 powerless-fixture sells -> surrender cascade -> 29 red).
local BUILDLAW = {
    GATECH = { { "GAWEAP" }, BUILDLAW_RADAR },
    NATECH = { { "NAWEAP" }, BUILDLAW_RADAR },
    YATECH = { { "YAWEAP" }, BUILDLAW_RADAR },
    GAWEAT = { { "GATECH" } },
    GACSPH = { { "GATECH" } },
    GASPYSAT = { { "GATECH" } },
    NAMISL = { { "NATECH" } },
    NAIRON = { { "NATECH" } },
    NANRCT = { { "NATECH" } },
    NAINDP = { { "NATECH" }, BUILDLAW_PROC },
    GAOREP = { { "GATECH" }, BUILDLAW_PROC },
    YAGNTC = { { "YATECH" } },
    YAPPET = { { "YATECH" } },
}

-- Tunable grace window (frames). Test override path; live default below.
SmartAI.BUILDLAW_GRACE = 1800 -- 60s at 30 fps: pre-placed inventory is never sold
-- Sell cap per (house, type) per match. Bounds rebuild loops: without
-- it, an AI stuck re-cheating one type would be taxed forever and never
-- progress. After the cap the type is left standing + logged once.
SmartAI.BUILDLAW_SELL_CAP = 3
-- Queue-mark lifetime (frames) after the last satisfied sighting.
-- A mark must survive queue->completion lag (same/next scan) but must
-- NOT spare a fresh cheat minutes later (live 2026-09-30: a mark from
-- f=29890 would otherwise grandfather a post-raze rebuild forever).
SmartAI.QMARK_WINDOW = 1800

-- birthScan[buildingId] / birthViol[buildingId]: scan number of first
-- sighting + whether the chain was broken then. Load-time and
-- pre-placed inventory (birth scan 1) is assumed legal. Cleared by
-- officerReset; never pruned (ids are never recycled; a flickering
-- building keeps its original birth).
local birthScan = {}
local birthViol = {}
-- sellCounts[house][canonType] / gaveUp[house][canonType]: per-match
-- enforcement budget + once-only give-up notice (see SELL_CAP).
local sellCounts = {}
local gaveUp = {}

-- queuedWhileSat[house][canonType] = true: type observed in production
-- (AI.IsQueued, read-only) while its chain was satisfied. Closes the
-- had-early/lost/cheat-late hole: queue-completion is grandfathered,
-- fresh post-loss orders are not. Queues persist minutes, scans run
-- every 15-30f, so a real queue cannot hide between two scans.
-- Residual: save-loaded matches (first scan sees queue + dead chain).
local queuedWhileSat = {}

-- Row lookup tolerating modded prefixed IDs ("RAZER-GAWEAT").
-- Returns row + canonical key (engine IDs are unprefixed, which is
-- also what the queue binding must be asked with).
local function buildLawRowKey(t)
    if not t or t == "" then return nil, nil end
    if BUILDLAW[t] then return BUILDLAW[t], t end
    for k, row in pairs(BUILDLAW) do
        if t:sub(-(#k + 1)) == "-" .. k then return row, k end
    end
    return nil, nil
end

local function buildLawRow(t)
    local row = buildLawRowKey(t)
    return row
end

-- True when `want` was seen exactly or as a "-SUFFIX".
local function typeSeenAs(seen, want)
    if seen[want] then return true end
    for t in pairs(seen) do
        if t:sub(-(#want + 1)) == "-" .. want then return true end
    end
    return false
end

-- First unmet AND-entry (alternatives joined), or nil when satisfied.
local function buildLawMissing(seen, row)
    for _, entry in ipairs(row) do
        local ok = false
        for _, alt in ipairs(entry) do
            if typeSeenAs(seen, alt) then ok = true break end
        end
        if not ok then return table.concat(entry, "/") end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- MCVLAW: Allied/Soviet MCVs need their War Factory + Service Depot
-- (INI: AMCV <= GAWEAP,GADEPT / SMCV <= NAWEAP,NADEPT; YMCV has NO
-- Prerequisite line — freely rebuildable, exempt by design, verified
-- 2026-10-01). Units cannot be sold, so the enforcement is destruction
-- via the native damage pipeline (no attacker, no refund, no bounty —
-- damage events are unwired). NOTE (Alpha 0.3.0): Techno:TakeDamage is
-- removed from the public API, so orderDestroy() always returns false and
-- the MCVLAW destroy path is INACTIVE; the rule/state tracking stays for
-- when a damage binding returns. Scope is deliberately ONE unit family:
-- combat units are never policed (killing armies = griefing).
-- Rule: never-had (no depot type EVER seen for that house) + birth>1 +
-- grace + cap + MOBILE only (a deployed MCV is someone's base — skip
-- via IsDeployed; old DLLs without the binding fail open = enforced,
-- the DLL ships with the scripts so this is a non-issue in practice).
-- Queue-completion is UNSIGHTED for units (AI.IsQueued resolves
-- buildings only) — documented residual, same class as the French
-- case. Rationale for never-had over birth-strict here: a legally
-- ordered MCV whose depot then dies (the user's raze scenario) must
-- survive relocation; only systematic depot-less production is cut.
-- ---------------------------------------------------------------------------
local MCVLAW = {
    AMCV = { { "GAWEAP" }, { "GADEPT" } },
    SMCV = { { "NAWEAP" }, { "NADEPT" } },
}

-- seenBTypes[house][rawType] = true: every own BUILDING type ever
-- snapshotted (MCVLAW depot AND factory entries both read here).
-- Cleared by officerReset; never pruned (types, tiny — and pruning
-- would resurrect grandfathered cheats as "fresh" violations).
local seenBTypes = {}

-- Row + canonical key for an MCV type (exact or "-SUFFIX"), nil else.
-- YMCV (and anything unlisted) returns nil: untouched by design.
local function mcvLawRow(t)
    if not t or t == "" then return nil, nil end
    if MCVLAW[t] then return MCVLAW[t], t end
    for k, row in pairs(MCVLAW) do
        if t:sub(-(#k + 1)) == "-" .. k then return row, k end
    end
    return nil, nil
end

local function officerReset()
    escortState = {}
    garrisonState = {}
    cmdState = {}
    recallState = {}
    rallyState = {}
    defenseState = {}
    intruderSeen = {}
    defSevLevel = {}
    raidState = {}
    lastThreatFrame = {}
    raidCooldownUntil = {}
    raidGroups = {}
    stanceCache = {}
    stanceCount = 0
    stanceAnnounced = {}
    raidLevel = {}
    lastCounter = {}
    feintState = {}
    grudge = {}
    econSeen = {}
    SmartAI._buildingHpSeen = {}
    dEff = {}
    dEffStats = { w = 0, l = 0, pulls = 0, denied = 0, draw = 0, recovery = 0 }
    combatSeen = {}
    focusState = {}
    radEvacState = {}
    minerState = {}
    retargetState = {}
    heroState = {}
    moveTrack = {}
    moveStats = { ordered = 0, arrived = 0, yanked = 0, handoff = 0,
        stale = 0 }
    if TargetLease then TargetLease.Clear() end -- Phase 1: Lua mirror of
    -- native ClearAll (match restart): no lease outlives the reset.
    lastMoveStatsFrame = 0
    seenBTypes = {}
    radEvacHud = {}
    minerHud = {}
    kiteHud = {}
    waveHud = {}
    birthScan = {}
    birthViol = {}
    sellCounts = {}
    gaveUp = {}
    queuedWhileSat = {}
    scanCounter = 0
    divLogged = {}
    lastCensusFrame = 0
    surrendered = {}
    houseParamsCache = {}
    aiHousesCache = {}
    SmartAI._earlyWarnHeld = {}
    SmartAI._swSquadHeld = {}
    SmartAI._assignedSet = {}
    SmartAI._unitById = {}
    SmartAI._bldById = {}
    SmartAI._yardWin = {}
    SmartAI._controlActive = {}
    SmartAI._garrisonHeld = {}
    if SmartAI.EarlyWarning and SmartAI.EarlyWarning.reset then
        SmartAI.EarlyWarning.reset()
    end
end

-- Coordination: units the Officer is actively handling (escort bodyguards,
-- threatened pullbacks, active defenders). Commander rally stands off them.
-- A stood-down escort (breach owns the sector, guards released to the
-- rally per the hygiene pass) is transparent here: otherwise the
-- assignment memory blocks the very rally the stand-down released the
-- guards for, for one scan.
local function isOfficerAssigned(id)
    -- ATTACK DIRECTOR wave ownership (registry lives on the SmartAI
    -- table: the main chunk already exhausts its 200-local budget).
    local ah = SmartAI._attackHeld
    if ah and ah[id] then return true end
    local ewh = SmartAI._earlyWarnHeld
    if ewh and ewh[id] then return true end
    local swh = SmartAI._swSquadHeld
    if swh and swh[id] then return true end
    local gs = guardState[id]
    if gs and gs.threatened then return true end
    if defenseState[id] then return true end
    if heroState[id] then return true end -- HERO-held: every layer stands off
    -- Cached escort/raid membership (rebuilt once per tick; updated when
    -- those roles change) avoids looping both tables per unit.
    local aset = SmartAI._assignedSet
    if aset and aset[id] then return true end
    if minerState[id] then return true end -- kicked miner: rally stands off
    return false
end

-- Rebuild the cached escort/raid membership set once per tick (and after
-- role changes). Dynamic tables (defenseState/heroState/minerState/guardState
-- and the director hold sets) are still checked live in isOfficerAssigned.
SmartAI.rebuildAssignedSet = function()
    local set = {}
    for _, st in pairs(escortState) do
        if not st.standDown and st.guards then
            for _, gid in ipairs(st.guards) do set[gid] = true end
        end
    end
    for _, rst in pairs(raidState) do
        if rst.members then
            for _, mid in ipairs(rst.members) do set[mid] = true end
        end
    end
    SmartAI._assignedSet = set
    return set
end

-- Like isOfficerAssigned, but the miner's own assignees don't block
-- re-evaluation. Without this, a kicked miner would be officer-held
-- forever BY ITS OWN assignment, and the cooldown/arrival logic below
-- would be dead code (live-found 2026-09-30: re-kick never fired).
-- Every other layer's claim is still honored: a miner drafted by
-- point defense mid-intercept is never yanked back.
local function officerHeldElsewhere(id)
    local ewh = SmartAI._earlyWarnHeld
    if ewh and ewh[id] then return true end
    local swh = SmartAI._swSquadHeld
    if swh and swh[id] then return true end
    local gs = guardState[id]
    if gs and gs.threatened then return true end
    if defenseState[id] then return true end
    local aset = SmartAI._assignedSet
    if aset and aset[id] then return true end
    return false
end

-- ---------------------------------------------------------------------------
-- Snapshot: ONE World scan per tick, pcall-hardened. Every layer below reads
-- cached fields instead of re-issuing native calls (GetPosition/GetDistanceTo
-- per pair was the old O(n*m) native-call hotspot). Building userdata never
-- persists past the tick; unit userdata is used same-tick only.
-- ---------------------------------------------------------------------------

local function snapOf(u)
    local aliveOk, alive = pcall(u.IsAlive, u)
    if not aliveOk or alive ~= true then return nil end
    local e = { u = u, idle = false, attacking = nil }
    local ok, v = pcall(u.GetId, u)
    if not ok or type(v) ~= "number" then return nil end
    e.id = v
    ok, v = pcall(u.GetOwner, u)
    e.oh = (ok and v) or nil
    if e.oh then
        local onOk, on = pcall(e.oh.GetName, e.oh)
        e.on = (onOk and type(on) == "string") and on or nil
    end
    ok, v = pcall(u.GetTypeName, u)
    e.t = (ok and type(v) == "string") and v or ""
    ok, v = pcall(u.GetKind, u)
    e.k = (ok and type(v) == "string") and v or ""
    ok, v = pcall(u.GetPosition, u)
    if ok and type(v) == "table" and type(v.x) == "number" and type(v.y) == "number" then
        e.x, e.y, e.hasPos = v.x, v.y, true
    else
        e.x, e.y, e.hasPos = 0, 0, false
    end
    ok, v = pcall(u.IsIdle, u)
    e.idle = (ok and v == true)
    ok, v = pcall(u.IsAttacking, u)
    if ok then e.attacking = (v == true) end
    ok, v = pcall(u.GetHealth, u)
    e.hp = (ok and type(v) == "number") and v or nil
    ok, v = pcall(u.GetMaxHealth, u)
    e.maxhp = (ok and type(v) == "number") and v or nil
    ok, v = pcall(u.GetCost, u)
    e.cost = (ok and type(v) == "number" and v > 0) and math.floor(v) or 0
    -- VALOR: veterancy tier for preservation + anti-valor targeting.
    -- Missing binding (old DLL, odd object) reads as rookie: promotion
    -- blindness, never a misgrade — same fail-quiet as cost above.
    ok, v = pcall(u.GetVeterancy, u)
    e.vet = (ok and (v == "veteran" or v == "elite")) and v or "rookie"
    -- Fraction to the next tier (0.0..1.0; missing binding reads 0).
    ok, v = pcall(u.GetVeterancyProgress, u)
    e.vetProgress = (ok and type(v) == "number" and v >= 0)
        and math.min(v, 1.0) or 0
    return e
end

local function dist2(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return dx * dx + dy * dy
end

local function findSnap(list, id)
    -- O(1) path for this tick's snapshot lists (maps built once in Update).
    if list == SmartAI._unitsRef and SmartAI._unitById then
        return SmartAI._unitById[id]
    end
    if list == SmartAI._bldRef and SmartAI._bldById then
        return SmartAI._bldById[id]
    end
    for _, e in ipairs(list) do
        if e.id == id then return e end
    end
    return nil
end

local function orderMove(e, x, y)
    local ok, res = pcall(e.u.MoveTo, e.u, x, y)
    return ok and res == true
end

-- Mission read helpers (defensive: GetMission may return a numeric code
-- or fail — both read as nil, i.e. UNREADABLE, which always means HOLD,
-- never yank: false positives would poison the measurement).
local function readMissionName(e)
    local ok, m = pcall(e.u.GetMission, e.u)
    if ok and type(m) == "string" then return m end
    return nil
end

local function unitOnMoveMission(e)
    return readMissionName(e) == "Move"
end

-- MoveTo readback (overwrite measurement): tracked orders carry a
-- first-scan memory; moveReadback() verdicts each tracked unit per
-- scan as ARRIVED (at dest), HOLDING (mission Move, closing in),
-- YANKED (mission changed away with no SmartAI owner — vanilla or
-- manual re-task), HANDOFF (a SmartAI layer owns it now — not a yank),
-- or STALE (still on MoveTo mission after MOVE_TRACK_EXPIRE_F frames
-- with no arrival — stuck, ignored, or claimed too late to matter).
-- Verdicts drop the entry; entries also drop on death/disappearance
-- (silent — the unit is gone, not the order's fault). The window is
-- deliberately LONG (probe-2 finding 2026-10-03: a 6-scan window went
-- blind to a Tier-1 draft landing 600f after the rally order — the
-- drain is real, the verdict must outlive the march).
-- Counts feed MOVE_STATS (census cadence, incl. pool sizes for the
-- availability trend) + MoveInspect (harness).
-- Today only RALLY tracks (the Hunt-fix follow-up needs exactly
-- GetMission readback here); escort refresh/recall use plain
-- orderMove until the numbers say otherwise.
local moveTrack = {} -- unitId -> { ax, ay, frame, site, scans }
local moveStats = { ordered = 0, arrived = 0, yanked = 0, handoff = 0,
    stale = 0 }
local lastMoveStatsFrame = 0
local MOVE_TRACK_EXPIRE_F = 3600 -- 2 min: a march ends or it never will
local MOVE_REACHED_R2 = 4

local function orderMoveTracked(e, x, y, site, frame)
    if not orderMove(e, x, y) then return false end
    moveTrack[e.id] = { ax = x, ay = y, frame = frame, site = site,
        scans = 0 }
    moveStats.ordered = moveStats.ordered + 1
    return true
end

local function moveReadback(frame, units, logFn)
    for id, t in pairs(moveTrack) do
        local e = findSnap(units, id)
        if e == nil then
            moveTrack[id] = nil -- gone (died/sold/left): not a verdict
        else
            t.scans = t.scans + 1
            if dist2(e.x, e.y, t.ax, t.ay) <= MOVE_REACHED_R2 then
                moveTrack[id] = nil
                moveStats.arrived = moveStats.arrived + 1
            elseif t.scans < 2 then
                -- Order settling: mission may not have commenced yet.
            elseif readMissionName(e) == nil or unitOnMoveMission(e) then
                if frame - (t.frame or 0) > MOVE_TRACK_EXPIRE_F then
                    moveTrack[id] = nil
                    moveStats.stale = moveStats.stale + 1
                    logFn("MOVE_DIVERGENCE", frame, string.format(
                        "unit=%s site=%s dest=%d,%d at=%d,%d mission=%s verdict=STALE",
                        tostring(id), tostring(t.site), t.ax, t.ay,
                        e.hasPos and e.x or -1, e.hasPos and e.y or -1,
                        tostring(readMissionName(e))))
                end
                -- else HOLDING: keep watching silently
            elseif isOfficerAssigned(id) then
                moveTrack[id] = nil
                moveStats.handoff = moveStats.handoff + 1
            else
                    moveTrack[id] = nil
                    moveStats.yanked = moveStats.yanked + 1
                    logFn("MOVE_DIVERGENCE", frame, string.format(
                    "unit=%s site=%s dest=%d,%d at=%d,%d mission=%s",
                    tostring(id), tostring(t.site), t.ax, t.ay,
                    e.hasPos and e.x or -1, e.hasPos and e.y or -1,
                    tostring(readMissionName(e))))
            end
        end
    end
end

-- Test-only inspector (harnesses only): MoveTo readback counters.
-- Returns live table — tests must read, never write.
function SmartAI.MoveInspect()
    local tracked = 0
    for _ in pairs(moveTrack) do tracked = tracked + 1 end
    return { ordered = moveStats.ordered, arrived = moveStats.arrived,
        yanked = moveStats.yanked, handoff = moveStats.handoff,
        stale = moveStats.stale,
        tracked = tracked, idleNow = moveStats.idleNow or 0,
        marchingNow = moveStats.marchingNow or 0 }
end

local function orderAttack(e, target)
    local ok, res = pcall(e.u.Attack, e.u, target)
    return ok and res ~= false
end

-- Hero base scoring shared by the HERO scan and its focus-keep
-- (one function, no drift): per-hero chassis value + VALOR bonus.
-- Returns nil for YuriP-vs-building (uncontrollable, never scored).
local function heroBaseValue(ht, u)
    local isBld = u.k == "building"
    local v
    if ht == "TANYA" then
        if u.k == "infantry" then v = 3.0
        elseif isBld then v = raidTargetValue(u)
        else v = 1.0 end
    elseif ht == "BORIS" then
        if u.k == "unit" then v = 2.5
        elseif u.k == "infantry" then v = 1.5
        else v = 1.0 end
    else -- YURIPR: control the expensive one
        if isBld then return nil end
        v = 1.0 + (u.cost or 0) / 2000.0
        if v > 4.0 then v = 4.0 end
    end
    return v + valorBonus(u)
end

-- Retarget value (M3 fight-smarter): what a target is WORTH shooting.
-- Buildings reuse raidTargetValue (economy-weighted); mobiles price by
-- role + cost so Apocs outrank GIs and MCVs/suicides top everything.
-- VALOR: enemy veterans/elites/heroes/T3 carry a bonus (an elite GI
-- outranks a rookie Rhino — killing multipliers first is the doctrine).
local function retargetValue(e)
    if e.k == "building" then return raidTargetValue(e) end
    if HARVESTER_TYPES[e.t] then return 2.0 end
    if MCV_TYPES[e.t] then return 3.0 end
    if ARTILLERY_TYPES[e.t] then return 2.5 end
    if SUICIDE_TYPES[e.t] then return 4.0 end
    if e.k == "aircraft" then return 1.0 end
    local base = 0.5
    if e.k == "unit" then base = 1.0 + (e.cost or 0) / 4000.0 end
    return base + valorBonus(e)
end

-- Retarget tuning: only a CLEAR upgrade (gap), never farther than the
-- current engagement (+2 cells slop, no repositioning treks), and only
-- inside REASSESS_R for attack-movers (no native target to compare).
local RETARGET_R = 15
local RETARGET_GAP = 1.0
local RETARGET_EVERY = 300

local function orderHarvest(e, x, y)
    if type(e.u.HarvestAt) ~= "function" then return false end
    local ok, res = pcall(e.u.HarvestAt, e.u, x, y)
    return ok and res ~= false
end

local function orderDestroy(e, amount)
    -- 0.3.0: Techno:TakeDamage removed from the public API (see docs/API.md).
    -- MCVLAW destroy path is therefore DISABLED explicitly instead of failing
    -- silently inside pcall on a missing binding. Sell path above is unaffected.
    return false
end

-- Miner officer types: war/chrono miners only. SMIN (slave miner)
-- excluded: its deploy-grind is its own minigame, don't touch it.
local MINER_TYPES = { HARV = true, CMIN = true }
local MINER_EVERY = 300 -- per-miner re-kick cooldown (frames)
-- Anchor within this distance of an own building = docked, not mining.
local MINER_BASE_R2 = 9
-- Within 2 cells of the kick destination = arrived, hold (no churn).
local MINER_REACHED_R2 = 4
-- minerState lives with the other officer state above officerReset
-- (upvalue rule); constants can stay here (runtime reads only).

-- ---------------------------------------------------------------------------
-- Diagnostics (attribution only — never decisions, never re-orders).
-- Every SmartAI-issued order logs frame + site + unit identity so a later
-- log reader can answer "SmartAI ordered X to unit Y at frame Z. What did
-- the game report afterward?" print() goes to LuaAPI.log only (no HUD).
-- Namespace [SMARTAI]* is ours; target_reselect uses [TARGET]/[M14.1].
-- ---------------------------------------------------------------------------

local SMARTAI_CENSUS_EVERY = 1800 -- AI-house roster dump cadence (frames)

local function dlog(tag, frame, body)
    print(string.format("[SMARTAI][%s] frame=%d %s", tostring(tag),
        math.floor(frame or 0), tostring(body)))
end

-- KEEP/QUIET/CUT (2026-10-03, user-approved): steady-state diagnostic
-- chatter collapsed to on-change + heartbeat. diagLast[key] tracks the
-- last EMITTED payload and the opportunity count. Emits when the
-- compared payload differs, or every DIAG_HEARTBEAT-th opportunity
-- (liveness proof: "running with nothing new" vs "not running" — the
-- RALLYDIAG/RECOVERY heartbeat lesson). `cmp` optionally separates the
-- compared signal from the emitted line (GROUP decision|reason without
-- the wiggling ratio; C4DIAG funnel without the position-carrying
-- samples). `force` keeps true events always visible (a RECOVERY that
-- claimed or ordered is news even when shaped like the last one).
-- Cleared on match restart next to guardReset/officerReset.
local diagLast = {}
local DIAG_HEARTBEAT = 3
local function dlogChange(tag, frame, key, msg, cmp, force)
    local k = tostring(tag) .. "|" .. tostring(key)
    local slot = diagLast[k]
    local sig = cmp or msg
    if slot == nil then
        diagLast[k] = { payload = sig, n = 1 }
        dlog(tag, frame, msg)
        return true
    end
    slot.n = slot.n + 1
    if force or sig ~= slot.payload or slot.n % DIAG_HEARTBEAT == 0 then
        slot.payload = sig
        dlog(tag, frame, msg)
        return true
    end
    return false
end

local function liveId(u)
    local ok, uid = pcall(u.GetId, u)
    if ok and type(uid) == "number" then return uid end
    return nil
end

-- Immediate read-back of the engine's actual target (existing GetTarget
-- binding; read-only). Returns nil when the engine reports no target.
local function readbackTargetId(u)
    local okT, tgt = pcall(u.GetTarget, u)
    if not okT or tgt == nil then return nil end
    return liveId(tgt)
end

local function unitDesc(e)
    return string.format("unit=%s type=%s kind=%s owner=%s",
        tostring(e.id), tostring(e.t), tostring(e.k), tostring(e.on))
end

local function diagOrder(frame, site, e, order, extra)
    dlog("ORDER", frame, string.format("site=%s %s order=%s%s",
        tostring(site), unitDesc(e), tostring(order),
        extra and (" " .. tostring(extra)) or ""))
end

-- Read-only audit: did SmartAI itself order `did` after `sinceFrame`?
-- Scans SmartAI's own order memories (diagnostics only; garrison has no
-- per-unit record and is therefore NOT covered — documented gap).
-- Returns "none" or a comma list like "RALLY@1230".
local function lastSmartAIOrder(did, sinceFrame)
    local hits = {}
    local gs = guardState[did]
    if gs and gs.threatened and (gs.orderedFrame or 0) > (sinceFrame or 0) then
        hits[#hits + 1] = "GUARD_PULLBACK@" .. tostring(gs.orderedFrame)
    end
    for pid, st in pairs(escortState) do
        if st.guards then
            for _, gid in ipairs(st.guards) do
                if gid == did and (st.orderedFrame or 0) > (sinceFrame or 0) then
                    hits[#hits + 1] = "ESCORT@" .. tostring(st.orderedFrame)
                        .. "(principal " .. tostring(pid) .. ", approx)"
                    break
                end
            end
        end
    end
    local rs = recallState[did]
    if rs and (rs.orderedFrame or 0) > (sinceFrame or 0) then
        hits[#hits + 1] = "RECALL@" .. tostring(rs.orderedFrame)
    end
    local ev = radEvacState[did]
    if ev and (ev.orderedFrame or 0) > (sinceFrame or 0) then
        hits[#hits + 1] = "RADEVAC@" .. tostring(ev.orderedFrame)
    end
    local mn = minerState[did]
    if mn and (mn.orderedFrame or 0) > (sinceFrame or 0) then
        hits[#hits + 1] = "MINER@" .. tostring(mn.orderedFrame)
    end
    local rt = retargetState[did]
    if rt and (rt.orderedFrame or 0) > (sinceFrame or 0) then
        hits[#hits + 1] = "RETARGET@" .. tostring(rt.orderedFrame)
    end
    for _, rdst in pairs(raidState) do
        if rdst.members then
            for _, mid in ipairs(rdst.members) do
                if mid == did and (rdst.orderedFrame or 0) > (sinceFrame or 0) then
                    hits[#hits + 1] = "RAID_ATTACK@" .. tostring(rdst.orderedFrame)
                    break
                end
            end
        end
    end
    for _, rst in pairs(rallyState) do
        if rst.ids and rst.ids[did] and (rst.frame or 0) > (sinceFrame or 0) then
            hits[#hits + 1] = "RALLY@" .. tostring(rst.frame)
        end
    end
    if #hits == 0 then return "none" end
    return table.concat(hits, ",")
end

-- === C4 DETECTOR DIAGNOSTIC =============================================
-- DIAGNOSTIC ONLY. Changes no decision, issues no order, and leaves the real
-- detector's `if` chain byte-for-byte intact. It exists because live matches
-- logged ZERO DEFENSE_SEV / POINT_DEFENSE / MARCH_RECALL over 45 360 frames
-- while RALLY_BREACH proved own buildings were being damaged -- so the
-- detector's `intruders` table was empty against a real intrusion, and the
-- pipeline stage responsible was unknown.
--
-- c4diagScan MIRRORS the POINT DEFENSE predicate chain in the same
-- short-circuit order and attributes each unit to the FIRST failing
-- predicate, which is exactly what the `and` chain does. The mirror is
-- guarded, not trusted: the harness asserts distPass == #intruders, so any
-- future divergence between mirror and detector fails a test instead of
-- silently producing wrong diagnostics.
--
-- Rejection reasons: OWN (no owner / own house), ALLIED, NEUTRAL, CIVIL,
-- KIND (not in DEFENSE_KINDS), NOPOS (no position), DISTANCE (passed every
-- filter but no own building within intruderR).
local C4DIAG_SAMPLE_CAP = 6 -- bounded per census interval; never per frame
local C4DIAG_MAX_COORD_SAMPLES = 3

-- Preset table -> its PRESETS key (identity match; tables are distinct).
-- Used only by the C4PRESET diagnostic so a log can name the preset instead
-- of dumping the table. Unknown => "?".
local function c4PresetName(t)
    if not t then return "nil" end
    for k, v in pairs(PRESETS) do
        if v == t then return tostring(k) end
    end
    return "?"
end

-- Raw engine difficulty string for diagnostics. Mirrors the read paramsFor
-- performs, but reports the value instead of acting on it: a failed read
-- returns nil there (and falls back to DIFFICULTY_FALLBACK), which is
-- indistinguishable from a real level unless it is logged. "unbound" and
-- "error" are reported distinctly so both are visible in a log.
local function c4RawDifficulty(house)
    if type(house.GetAIDifficulty) ~= "function" then return "unbound" end
    local ok, level = pcall(house.GetAIDifficulty, house)
    if not ok then return "error" end
    if level == nil then return "nil" end
    return tostring(level)
end

-- M3 stance: per-house character for the raid layer. Returns an
-- ADJUSTED COPY (never mutates the shared preset) + the stance name
-- (nil for easy: characterless by design). Rusher raids bigger, more
-- often, farther; turtle raids smaller, rarer, closer. Announced once
-- per house per match — the readable-intent moment. Hard houses present
-- as Mastermind (the only CnCNet-lobby name we own is the one we say).
local function stanceParams(aiHouse, P, aiName, frame)
    if not P.raid then return P, nil end
    local st = stanceCache[aiHouse]
    if not st then
        -- Hard difficulty always rushes (Mastermind doctrine); everyone
        -- else alternates from the deterministic first-seen order.
        if c4RawDifficulty(aiHouse) == "hard" then
            st = "rusher"
        else
            stanceCount = stanceCount + 1
            st = (stanceCount % 2 == 1) and "rusher" or "turtle"
        end
        stanceCache[aiHouse] = st
    end
    if not stanceAnnounced[aiHouse] then
        stanceAnnounced[aiHouse] = true
        local title = "AI Commander"
        if c4RawDifficulty(aiHouse) == "hard" then title = "Mastermind" end
        local diff = c4RawDifficulty(aiHouse)
        dlog("STANCE", frame, string.format("house=%s stance=%s difficulty=%s",
            tostring(aiName), st, diff))
        local alert = string.format("[%s - %s] adopts %s stance (%s).",
            title, tostring(aiName), string.upper(st), diff)
        Engine.PrintMessage(alert)
        print("[LuaAPI] " .. alert)
    end
    local Q = {}
    for k, v in pairs(P) do Q[k] = v end
    if st == "rusher" then
        Q.raidN = (P.raidN or 4) + 1
        Q.raidEvery = math.floor((P.raidEvery or 600) * 0.66)
        Q.raidQuiet = math.floor((P.raidQuiet or 600) * 0.66)
        Q.raidRange = (P.raidRange or 60) + 10
    else
        Q.raidN = (P.raidN or 4) - 1
        Q.raidEvery = math.floor((P.raidEvery or 600) * 1.5)
        Q.raidQuiet = math.floor((P.raidQuiet or 600) * 1.5)
        Q.raidRange = math.max(30, (P.raidRange or 60) - 10)
    end
    return Q, st
end

-- Raid group size: stanced base +/- evidence level, floored at raidMin
-- (tiny groups never form) and capped at base+2 (no doomstacks).
local function raidSizeFor(aiHouse, P)
    local lv = raidLevel[aiHouse] or 0
    local base = P.raidN or 4
    local n = base + lv
    if n < (P.raidMin or 3) then n = P.raidMin or 3 end
    if n > base + 2 then n = base + 2 end
    return n
end

local function c4diagScan(units, home, aiHouse, P, allied)
    local r2 = P.intruderR * P.intruderR
    local d = {
        cands = #units, home = #home, R = P.intruderR, R2 = r2,
        own = 0, allied = 0, neutral = 0, civil = 0, naval = 0,
        kindIn = 0, kind = 0, nopos = 0,
        pass = 0, distRej = 0, distPass = 0,
        intr = 0, kindsRej = {}, samples = {}, coordSamples = 0,
        -- Act-side candidate selection (DIAGNOSTIC ONLY). The funnel above
        -- answers "did the base see the intruder?"; this one answers "given
        -- that it did, on which gate did Act lose the candidate?". Filled by
        -- the read-only pass in the Tier-1 block and printed on the same
        -- census line, so it adds no per-frame spam.
        --
        -- claimIds/orderIds de-duplicate a unit that Act retries against
        -- several intruders within one pass: a unit is counted once per
        -- outcome, never once per (unit, intruder) pair.
        act = {
            ran = false, ownTotal = 0, ownIdle = 0, ownOfficerHeld = 0,
            ownKindRejected = 0, ownNonGround = 0, ownNoPos = 0,
            ownEligible = 0, inAssignR = 0,
            claimDenied = 0, orderFail = 0,
            actKindRej = {}, actNonGroundRej = {},
            claimIds = {}, orderIds = {},
        },
    }
    for _, u in ipairs(units) do
        local why
        if not (u.oh and u.oh ~= aiHouse) then
            why = "OWN"
        elseif allied(aiHouse, u.oh) then
            why = "ALLIED"
        elseif util.is_neutral_house(u.oh) then
            why = "NEUTRAL"
        elseif util.CIVIL_TYPES[u.t] then
            why = "CIVIL"
        elseif typeIn(SmartAI._NAVAL_TYPES, u.t) then
            why = "NAVAL"
        elseif not DEFENSE_KINDS[u.k] then
            why = "KIND"
        elseif not u.hasPos then
            why = "NOPOS"
        end
        if why then
            if why == "OWN" then
                d.own = d.own + 1
            elseif why == "ALLIED" then
                d.allied = d.allied + 1
            elseif why == "NEUTRAL" then
                d.neutral = d.neutral + 1
            elseif why == "CIVIL" then
                d.civil = d.civil + 1
            elseif why == "NAVAL" then
                d.naval = d.naval + 1
            elseif why == "KIND" then
                d.kind = d.kind + 1
                local kk = tostring(u.k)
                d.kindsRej[kk] = (d.kindsRej[kk] or 0) + 1
            else
                d.nopos = d.nopos + 1
            end
            if why ~= "OWN" and #d.samples < C4DIAG_SAMPLE_CAP then
                d.samples[#d.samples + 1] = string.format(
                    "id=%s k=%s o=%s t=%s why=%s",
                    tostring(u.id), tostring(u.k), tostring(u.on), tostring(u.t), why)
            end
        else
            d.pass = d.pass + 1
            local bestB, bestD2, passDist = nil, nil, false
            for _, b in ipairs(home) do
                local lim2 = r2
                if typeIn(SmartAI._SW_TYPES, b.t) then lim2 = lim2 * 2.25 end
                local dd = dist2(u.x, u.y, b.x, b.y)
                if dd <= lim2 then passDist = true end
                if not bestD2 or dd < bestD2 then bestB, bestD2 = b, dd end
            end
            if passDist then
                d.distPass = d.distPass + 1
            else
                d.distRej = d.distRej + 1
                if d.coordSamples < C4DIAG_MAX_COORD_SAMPLES then
                    d.coordSamples = d.coordSamples + 1
                    d.samples[#d.samples + 1] = string.format(
                        "id=%s k=%s o=%s t=%s why=DISTANCE cand=(%s,%s) bld=%s bpos=(%s,%s) d2=%s R2=%s",
                        tostring(u.id), tostring(u.k), tostring(u.on), tostring(u.t),
                        tostring(u.x), tostring(u.y),
                        bestB and tostring(bestB.id) or "-",
                        bestB and tostring(bestB.x) or "-",
                        bestB and tostring(bestB.y) or "-",
                        tostring(bestD2 or -1), tostring(r2))
                end
            end
        end
    end
    d.kindIn = d.cands - d.own - d.allied - d.neutral - d.civil - d.naval
    if d.home == 0 then
        d.note = "NO_HOME_BUILDINGS"
    elseif d.pass == 0 then
        d.note = "FILTER_REJECT_ALL"
    elseif d.distPass == 0 then
        d.note = "DISTANCE_REJECT_ALL"
    elseif d.distRej == 0 then
        d.note = "INTRUDERS_OK"
    else
        d.note = "MIXED"
    end
    return d
end

local function c4diagLine(frame, aiName, d)
    local kr = {}
    for k, n in pairs(d.kindsRej) do kr[#kr + 1] = tostring(k) .. "=" .. tostring(n) end
    table.sort(kr)
    -- Act-side rejection histograms. HARV/MCV/ART land in actNonGroundRej and
    -- NOT in actKindRej, because that is where the production predicate puts
    -- them: a harvester passes `kindOk` (it is k=="unit") and is excluded by
    -- the separate type gates. Merging the two buckets would misreport which
    -- gate actually rejected the unit.
    local akr = {}
    for k, n in pairs(d.act.actKindRej) do
        akr[#akr + 1] = tostring(k) .. "=" .. tostring(n)
    end
    table.sort(akr)
    local agr = {}
    for k, n in pairs(d.act.actNonGroundRej) do
        agr[#agr + 1] = tostring(k) .. "=" .. tostring(n)
    end
    table.sort(agr)
    -- Single-token verdict so a log reader does not have to re-derive the
    -- funnel. Ordered from the earliest possible blocker to the latest, and
    -- it deliberately distinguishes "Act never got a candidate" from
    -- "Act got one and was refused", which is the whole point of the pass.
    local a = d.act
    local actNote
    if not a.ran then
        actNote = "ACT_NO_INTRUDERS"
    elseif a.ownTotal == 0 then
        actNote = "ACT_NO_OWN_UNITS"
    elseif a.ownIdle == 0 then
        actNote = "ACT_NO_IDLE"
    elseif a.ownOfficerHeld > 0 and a.ownEligible == 0 then
        actNote = "ACT_ALL_OFFICER_HELD"
    elseif a.ownEligible == 0 then
        actNote = "ACT_NO_ELIGIBLE"
    elseif a.inAssignR == 0 then
        actNote = "ACT_NONE_IN_RADIUS"
    elseif a.claimDenied > 0 then
        actNote = "ACT_CLAIM_DENIED"
    elseif a.orderFail > 0 then
        actNote = "ACT_ORDER_FAIL"
    else
        actNote = "ACT_ATTEMPTED"
    end
    return string.format(
        "house=%s home=%d units=%d R=%s R2=%s cands=%d "
            .. "own=%d allied=%d neutral=%d civil=%d naval=%d kindIn=%d kind=%d nopos=%d "
            .. "pass=%d distRej=%d distPass=%d intr=%d kindsRej={%s} note=%s "
            .. "mismatch=%s "
            .. "ownTotal=%d ownIdle=%d ownOfficerHeld=%d ownKindRejected=%d "
            .. "ownNonGround=%d ownNoPos=%d ownEligible=%d inAssignR=%d "
            .. "claimDenied=%d orderFail=%d actKindRej={%s} actNonGroundRej={%s} "
            .. "actRan=%s actNote=%s",
        tostring(aiName), d.home, d.cands, tostring(d.R), tostring(d.R2), d.cands,
        d.own, d.allied, d.neutral, d.civil, d.naval, d.kindIn, d.kind, d.nopos,
        d.pass, d.distRej, d.distPass, d.intr, table.concat(kr, ","),
        tostring(d.note), tostring(d.distPass ~= d.intr),
        a.ownTotal, a.ownIdle, a.ownOfficerHeld, a.ownKindRejected,
        a.ownNonGround, a.ownNoPos, a.ownEligible, a.inAssignR,
        a.claimDenied, a.orderFail, table.concat(akr, ","),
        table.concat(agr, ","), tostring(a.ran), actNote)
end

-- === SHARED CONSTRUCTION CONTROL GATE =====================================
-- One owner for AI.SetConstructionControl per house per tick. Preserves the
-- vanilla yard window: a yard built under construction control arrives with
-- Factory==nullptr, so vanilla keeps building until a yard stands AND ships
-- have been seen (anti-flap 18000f after the fleet dies), or frame >= 180000.
SmartAI.constructionControlActive = function(frame, h, units, buildings)
    if type(AI) ~= "table" or type(AI.SetConstructionControl) ~= "function" then
        SmartAI._controlActive[h] = false
        return false
    end
    if not paramsFor(h).directors then
        SmartAI._controlActive[h] = false
        return false
    end
    local st = SmartAI._yardWin[h]
    if not st then
        st = { shipsSeen = false, zeroSince = nil, yardWindow = nil }
        SmartAI._yardWin[h] = st
    end
    local hasYard = false
    for _, e in ipairs(buildings) do
        if e.oh == h then
            local key = e.t:match("%-(.+)$") or e.t
            if key == "GAYARD" or key == "NAYARD" or key == "YAYARD" then
                hasYard = true; break
            end
        end
    end
    local hasShips = false
    for _, e in ipairs(units) do
        if e.oh == h and typeIn(SmartAI._NAVAL_TYPES, e.t) then
            hasShips = true; break
        end
    end
    if hasShips then
        st.shipsSeen = true; st.zeroSince = nil
    elseif st.shipsSeen and not st.zeroSince then
        st.zeroSince = frame
    end
    local fleetGoneLong = st.zeroSince and (frame - st.zeroSince >= 18000)
    local active = (hasYard and st.shipsSeen and not fleetGoneLong)
        or frame >= 180000
    if active then
        if st.yardWindow then
            st.yardWindow = nil
            dlog("NAVAL_VANILLA", frame, string.format(
                "house=%s release=false yard=%s ships=%s", tostring(h:GetName()),
                tostring(hasYard), tostring(hasShips)))
        end
    elseif not st.yardWindow then
        st.yardWindow = true
        dlog("NAVAL_VANILLA", frame, string.format(
            "house=%s release=true reason=no_yard_or_ships", tostring(h:GetName())))
    end
    SmartAI._controlActive[h] = active
    return active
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
local SW_BUILDING_FOR = {
    LightningStormSpecial = { GAWEAT = true },
    ChronoSphereSpecial = { GACSPH = true },
    IronCurtainSpecial = { NAIRON = true },
    NukeSpecial = { NAMISL = true },
    GeneticConverterSpecial = { YAGNTC = true },
    PsychicDominatorSpecial = { YAPPET = true },
}
local SW_SQUAD_N = 4          -- units held near the SW building
local SW_SQUAD_SOON = 1800    -- frames before ready: start assembling

local BUILD_PLAN = {
    { role = "barracks", want = 1, types = { "NAHAND", "GAPILE", "YABRCK" } },
    { role = "refinery", want = 2, types = { "NAREFN", "GAREFN", "YAREFN" } },
    { role = "war",      want = 1, types = { "NAWEAP", "GAWEAP", "YAWEAP" } },
    { role = "power",    want = 3, types = BUILD_POWER_TYPES },
    { role = "radar",    want = 1, types = { "NARADR", "GAAIRC", "NAPSIS" } },
    -- Aircraft factory: GAAIRC is the only airfield building type in
    -- the rules (broad Owner incl. Soviet/Yuri houses); without it no
    -- aircraft (ORCA/ZEP) ever becomes buildable (live 2026-12-14:
    -- zero BUILD_AIR all match despite lab standing).
    { role = "airfield", want = 1, types = { "GAAIRC" } },
    -- NO naval yard row here on purpose: a yard queued under construction
    -- control is built factory-less by this engine build (live diag
    -- 2026-12-13: NAYARD Factory==nullptr forever, ships impossible).
    -- The yard is built by VANILLA during the release window (see the
    -- shared SetConstructionControl gate in Update); it arrives with
    -- its ship factory, and only then does control get retaken.
    { role = "tech",     want = 1, types = { "NATECH", "GATECH", "YATECH" } },
    { role = "superweapon", want = 1, types = BUILD_SW_TYPES },
    { role = "superweapon", want = 2, types = BUILD_SW_TYPES },
    { role = "defense",  want = 2, types = { "NALASR", "GAPILL", "YAGGUN" } },
    { role = "refinery", want = 3, types = { "NAREFN", "GAREFN", "YAREFN" } },
    -- Fallback cycle: once the opening plan is satisfied the house used to
    -- idle (log: ~20k frames at 56 buildable types). Same rows, higher wants.
    { role = "power",    want = 5, types = BUILD_POWER_TYPES },
    { role = "defense",  want = 6, types = { "NALASR", "GAPILL", "YAGGUN" } },
    { role = "refinery", want = 4, types = { "NAREFN", "GAREFN", "YAREFN" } },
    { role = "war",      want = 2, types = { "NAWEAP", "GAWEAP", "YAWEAP" } },
}

local function buildRoleCount(list, counts)
    local n = 0
    for _, t in ipairs(list) do n = n + (counts[t] or 0) end
    return n
end

SmartAI._BUILD_PLAN = BUILD_PLAN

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

local function buildDirectorTick(frame, aiHouses, units, buildings, tryClaim)
    if not BUILD_ENABLED then return end

    for _, h in ipairs(aiHouses) do
        if not surrendered[h] and paramsFor(h).directors then
            local st = bdState[h]
            if not st then
                st = { last = frame - BUILD_DECIDE_EVERY,
                    idleLogged = frame - BUILD_IDLE_LOG_EVERY,
                    attempts = {} }
                bdState[h] = st
            end
            -- Control is refreshed by ONE shared gate in Update
            -- (SmartAI.constructionControlActive). Never queue buildings
            -- while vanilla owns construction.
            local controlActive = SmartAI._controlActive[h] == true

            -- We replaced the vanilla base update: MCV deployment is ours now
            -- (only while SmartAI actually owns construction).
            local hasCY = false
            for _, e in ipairs(buildings) do
                if e.oh == h and typeIn(ANCHOR_MCV, e.t) then hasCY = true; break end
            end
            if controlActive and not hasCY then
                for _, e in ipairs(units) do
                    if e.oh == h and e.k == "unit" and typeIn(ANCHOR_MCV, e.t) then
                        local okC, can = pcall(e.u.CanDeployNow, e.u)
                        if okC and can == true then pcall(e.u.Deploy, e.u) end
                        break
                    end
                end
            end

            if controlActive and frame - st.last >= BUILD_DECIDE_EVERY then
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

            -- SW squad assembly (step 3): when a superweapon is present
            -- and ready-soon (charge estimate from the present rising
            -- edge) or ready, gather a small squad at a hold point near
            -- its building. Firing stays vanilla for now (step 4 needs a
            -- Fire_SW binding): Chronosphere in particular is never
            -- fired by vanilla AI, so its squad simply waits at the post.
            if frame - (st.swSquadLast or 0) >= BUILD_DECIDE_EVERY then
                st.swSquadLast = frame
                if not st.swSquad then st.swSquad = {} end
                if not SmartAI._swSquadHeld then SmartAI._swSquadHeld = {} end
                local alive = {}
                for _, e in ipairs(units) do alive[e.id] = e end
                for id in pairs(st.swSquad) do
                    local ae = alive[id]
                    if not ae or ae.oh ~= h or ae.attacking == true then
                        st.swSquad[id] = nil
                        SmartAI._swSquadHeld[id] = nil
                    end
                end

                local targetB, targetSW = nil, nil
                if st.swState then
                    for _, s in ipairs(st.swState) do
                        if type(s) == "table" and s.present == true
                            and SW_BUILDING_FOR[s.type] then
                            local rem = nil
                            if s.ready == true then
                                rem = 0
                            elseif st.swPresentFrame and st.swPresentFrame[s.type]
                                and type(s.recharge) == "number" then
                                rem = s.recharge - (frame - st.swPresentFrame[s.type])
                            end
                            if rem ~= nil and rem <= SW_SQUAD_SOON then
                                for _, b in ipairs(buildings) do
                                    if b.oh == h and b.hasPos
                                        and typeIn(SW_BUILDING_FOR[s.type], b.t) then
                                        targetB, targetSW = b, s.type
                                        break
                                    end
                                end
                                if targetB then break end
                            end
                        end
                    end
                end

                if targetB then
                    -- Hold point: from the SW building toward own base
                    -- centroid, up to 6 cells out (clear of the footprint,
                    -- still at the post when the weapon comes ready).
                    local cx, cy, cn = 0, 0, 0
                    for _, b in ipairs(buildings) do
                        if b.oh == h and b.hasPos then
                            cx, cy, cn = cx + b.x, cy + b.y, cn + 1
                        end
                    end
                    local tx, ty = targetB.x + 6, targetB.y
                    if cn > 0 then
                        cx, cy = cx / cn, cy / cn
                        local dx, dy = cx - targetB.x, cy - targetB.y
                        local d2 = dx * dx + dy * dy
                        if d2 > 36 then
                            local d = math.sqrt(d2)
                            tx = math.floor(targetB.x + dx * 6 / d + 0.5)
                            ty = math.floor(targetB.y + dy * 6 / d + 0.5)
                        elseif d2 > 0 then
                            tx, ty = math.floor(cx + 0.5), math.floor(cy + 0.5)
                        end
                    end

                    local cands = {}
                    local swHeld = SmartAI._swSquadHeld
                    for _, e in ipairs(units) do
                        if e.oh == h and e.hasPos
                            and (e.k == "unit" or e.k == "infantry")
                            and not HARVESTER_TYPES[e.t] and not SmartAI._NAVAL_TYPES[e.t] and not MCV_TYPES[e.t]
                            and not HERO_TYPES[e.t] and not ARTILLERY_TYPES[e.t]
                            and not SmartAI._earlyWarnHeld[e.id]
                            and (swHeld[e.id] or not isOfficerAssigned(e.id))
                            and (e.idle or e.attacking == false) then
                            cands[#cands + 1] = e
                        end
                    end
                    table.sort(cands, function(a, b)
                        local da = dist2(a.x, a.y, tx, ty)
                        local db = dist2(b.x, b.y, tx, ty)
                        if da ~= db then return da < db end
                        return a.id < b.id
                    end)

                    local ordered = 0
                    for i = 1, math.min(SW_SQUAD_N, #cands) do
                        local e = cands[i]
                        local mem = st.swSquad[e.id]
                        if not (mem and dist2(e.x, e.y, tx, ty) <= 4) then
                            if tryClaim and tryClaim(e.id, "SW_SQUAD")
                                and orderMoveTracked(e, tx, ty, "SW_SQUAD", frame) then
                                st.swSquad[e.id] = { x = tx, y = ty, frame = frame }
                                SmartAI._swSquadHeld[e.id] = true
                                ordered = ordered + 1
                            end
                        end
                    end
                    if ordered > 0 then
                        dlog("SW_SQUAD", frame, string.format(
                            "house=%s sw=%s building=%s at=%d,%d ordered=%d",
                            tostring(h:GetName()), targetSW, targetB.t, tx, ty, ordered))
                    end
                elseif next(st.swSquad) ~= nil then
                    for id in pairs(st.swSquad) do
                        SmartAI._swSquadHeld[id] = nil
                    end
                    st.swSquad = {}
                end
            end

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

                -- Chronosphere pair: sphere at the squad post cell, warp
                -- at the target (vanilla TMission_CHRONO_ATTACK order).
                -- Warp readiness is NOT prechecked: the warp super is not
                -- present on its own (live log: never present), vanilla
                -- fires sphere first and warp right after in the same tick.
                -- One sphere shot per readiness cycle: if the warp is
                -- rejected the sphere must not re-fire every window.
                local sphereRec = nil
                for _, s in ipairs(st.swState) do
                    if s.type == "ChronoSphereSpecial" then sphereRec = s; break end
                end
                if sphereRec and sphereRec.ready == true
                    and st.swChronoFiredFrame ~= sphereRec.readyFrame
                    and fullPower() and st.swSquad and next(st.swSquad) ~= nil then
                    local eV, eX, eY = bestCluster(enemyPool)
                    if eX and eV >= 4000 then
                        -- Deterministic source cell: smallest held unit id.
                        local mem, bestId = nil, nil
                        for id, m in pairs(st.swSquad) do
                            if not bestId or id < bestId then
                                bestId, mem = id, m
                            end
                        end
                        if mem and tryFire("ChronoSphereSpecial", mem.x, mem.y) then
                            st.swChronoFiredFrame = sphereRec.readyFrame
                            tryFire("ChronoWarpSpecial", eX, eY)
                        end
                    else
                        dlog("SW_FIRE_SKIP", frame, string.format(
                            "house=%s type=ChronoSphereSpecial reason=no_cluster bestV=%d",
                            tostring(h:GetName()), eV or 0))
                    end
                elseif sphereRec and sphereRec.ready == true
                    and st.swChronoFiredFrame ~= sphereRec.readyFrame
                    and not fullPower() then
                    dlog("SW_FIRE_SKIP", frame, string.format(
                        "house=%s type=ChronoSphereSpecial reason=low_power",
                        tostring(h:GetName())))
                end

                -- Iron Curtain: cover densest own MICRO-cluster when
                -- enemies mass near it. Rules Range=1.4 cells: scoring by
                -- the r=10 offensive cluster massively overshoots IC
                -- coverage (live 2026-12-14: fired at 188,179 onto a
                -- building footprint, squad units 2-5 cells out got
                -- nothing). Score candidates by value actually inside
                -- Range, skip own-building footprint cells, and only
                -- spend the charge on a genuinely dense covered group.
                if not firedType and swReady("IronCurtainSpecial") and not fullPower() then
                    dlog("SW_FIRE_SKIP", frame, string.format(
                        "house=%s type=IronCurtainSpecial reason=low_power",
                        tostring(h:GetName())))
                end
                if not firedType and swReady("IronCurtainSpecial") and fullPower() then
                    local ownPool = {}
                    for _, e in ipairs(units) do
                        if e.oh == h and e.hasPos
                            and (e.k == "unit" or e.k == "infantry")
                            and not HARVESTER_TYPES[e.t] and not SmartAI._NAVAL_TYPES[e.t] and not MCV_TYPES[e.t] then
                            ownPool[#ownPool + 1] = e
                        end
                    end
                    local IC_R2 = 2 -- Range 1.4 cells, squared ~= 1.96
                    local bestV, bestN, bestX, bestY = 0, 0, nil, nil
                    for _, c in ipairs(ownPool) do
                        local onBld = false
                        for _, b in ipairs(buildings) do
                            if b.oh == h and b.hasPos
                                and math.abs(b.x - c.x) <= 1 and math.abs(b.y - c.y) <= 1 then
                                onBld = true; break
                            end
                        end
                        if not onBld then
                            local v, n = 0, 0
                            for _, e in ipairs(ownPool) do
                                if dist2(e.x, e.y, c.x, c.y) <= IC_R2 then
                                    v = v + (e.cost or 0); n = n + 1
                                end
                            end
                            if v > bestV or (v == bestV and n > bestN) then
                                bestV, bestN, bestX, bestY = v, n, c.x, c.y
                            end
                        end
                    end
                    if bestX and bestV >= 2000 and bestN >= 3 then
                        local foeNear = 0
                        for _, e in ipairs(enemyPool) do
                            if dist2(e.x, e.y, bestX, bestY) <= 625 then
                                foeNear = foeNear + 1
                            end
                        end
                        if foeNear >= 3
                            and tryFire("IronCurtainSpecial", bestX, bestY) then
                            dlog("SW_IC", frame, string.format(
                                "house=%s at=%d,%d covered=%d value=%d foes=%d",
                                tostring(h:GetName()), bestX, bestY, bestN, bestV, foeNear))
                        elseif foeNear < 3 then
                            dlog("SW_FIRE_SKIP", frame, string.format(
                                "house=%s type=IronCurtainSpecial reason=foeNear=%d bestV=%d bestN=%d",
                                tostring(h:GetName()), foeNear, bestV, bestN))
                        end
                    else
                        dlog("SW_FIRE_SKIP", frame, string.format(
                            "house=%s type=IronCurtainSpecial reason=no_cluster bestV=%d bestN=%d",
                            tostring(h:GetName()), bestV or 0, bestN or 0))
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
                    else
                        dlog("SW_FIRE_SKIP", frame, string.format(
                            "house=%s type=LightningStormSpecial reason=no_cluster bestV=%d",
                            tostring(h:GetName()), eV or 0))
                    end
                end
                if not firedType and swReady("NukeSpecial") then
                    local eV, eX, eY = bestCluster(enemyPool)
                    if eX and eV >= 8000 then
                        tryFire("NukeSpecial", eX, eY)
                    else
                        dlog("SW_FIRE_SKIP", frame, string.format(
                            "house=%s type=NukeSpecial reason=no_cluster bestV=%d",
                            tostring(h:GetName()), eV or 0))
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
                    else
                        dlog("SW_FIRE_SKIP", frame, string.format(
                            "house=%s type=GeneticConverterSpecial reason=no_cluster bestV=%d",
                            tostring(h:GetName()), eV or 0))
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
                    else
                        dlog("SW_FIRE_SKIP", frame, string.format(
                            "house=%s type=PsychicDominatorSpecial reason=no_cluster bestV=%d",
                            tostring(h:GetName()), eV or 0))
                    end
                end
            end
        end
    end
end

return { tick = buildDirectorTick, reset = function() bdState = {} end }
end)()

-- === PRODUCTION DIRECTOR ====================================================
-- SmartAI decides WHAT units to build; the engine's factories build and
-- exit them. Vanilla AI_Unit/AI_Infantry/AI_Aircraft are skipped while
-- production control is active, so the only orders come from here.
SmartAI.ProductionDirector = (function()
local pdState = {}   -- house -> { last, lastType, unitCounts }
local PD_ENABLED = true
local PD_DECIDE_EVERY = 300   -- one production decision per house/10s
local PD_MAX_PER_TYPE = 12    -- don't spam more than N of any one unit type
-- v0.5.0: ceiling under the enemy-mass goal (replace, not scale, the old
-- cap on that path only). On SmartAI: main chunk is at the 200-local cap.
SmartAI.PD_MASS_PER_TYPE = 20

-- Role plan. "want" counts all candidate types together. IDs are rulesmd
-- IDs (IFV is "FV", Rhino is "HTNK"). "want" sits above the lobby starting
-- army (8 MTNK) or the role has nothing to queue in the first live match.
local UNIT_PLAN = {
    { role = "harvester", want = 3, types = { "HARV", "CMIN" } },
    { role = "aa",        want = 2, types = { "HTK", "FV", "YTNK" } },
    { role = "tank",      want = 10, types = { "MTNK", "HTNK", "YTNK", "LTNK" } },
    -- T3 heavies: buildable-gated per house (engine list after lab);
    -- without this row PD idles forever once tank want is met and the
    -- house never fields T3 (live 2026-12-14: lab stood, zero T3 queued).
    { role = "t3",        want = 3, types = { "APOC", "BFRT", "MGTK", "SREF", "ULASHER" } },
    { role = "harasser",  want = 4, types = { "FV" } },
}

-- v0.5.0 MASS GOAL: the fixed wants above cap the army near ~9k value
-- (live 2026-12-20: 502k idle credits, poolVal 200 vs def 21400 in the
-- final siege). Below the enemy's total combat value PD keeps building
-- tanks/T3 instead of going idle; at/above it the plan rows apply.
-- Types stay retail-plan lists: buildable-gating keeps houses from
-- queueing types their rules do not allow. On SmartAI (200-local cap).
SmartAI.PD_MASS_PLAN = {
    { role = "mass_tank", want = 18, types = { "MTNK", "HTNK", "YTNK", "LTNK" } },
    { role = "mass_t3",   want = 6,  types = { "APOC", "BFRT", "MGTK", "SREF", "ULASHER" } },
    { role = "mass_aa",   want = 4,  types = { "HTK", "FV", "YTNK" } },
}
SmartAI.PD_MASS_MARGIN = 1.25 -- own combat value must reach enemy x this

-- Infantry/aircraft plans (rulesmd IDs verified): the vanilla decisions
-- are hooked off, so without these the AI would field no infantry/aircraft.
local INF_PLAN = {
    { role = "rifle",    want = 16, types = { "E1", "E2", "INIT" } },
    { role = "engineer", want = 1,  types = { "ENGINEER" } },
    { role = "dog",      want = 1,  types = { "ADOG" } },
}

local AIR_PLAN = {
    { role = "air", want = 1, types = { "ORCA" } },
    { role = "zep", want = 1, types = { "ZEP" } },
}

-- No naval production plan in PD: ships are produced by VANILLA during
-- the release window (see SmartAI.constructionControlActive). PD-side ship
-- queueing was live-verified dead on this build 2026-12-13: suggestion
-- slot never consumed by any factory, DemandProduction accepted by the
-- war factory then discarded at start, and control-built yards have no
-- ship factory at all. The Naval Director commands whatever vanilla
-- floats; if the fleet dies out, the window reopens and vanilla refills.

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
    return pick, role
end

-- === NAVAL PROBE (recon: enumeration + census) ============================
-- Question: what production bindings does this DLL actually expose, and
-- do ships appear in any buildable list when a Naval Yard is owned (i.e.
-- queued like vehicles), or is a separate naval binding needed? Live
-- finding (2026-12-12): [Production] bindings registered, yet
-- AI.GetBuildableUnits/BeginUnitProduction absent -> enumerate the real
-- AI/Production/HouseAI keys once per house (NAVAL_ENUM), then census
-- buildable lists per owned-yard|tech signature (NAVAL_PROBE). Called
-- before the production gate returns so absence is logged, not silent.
local NAVAL_PROBE_TYPES = {
    SUB = true, HYD = true, DRED = true, AEGIS = true, DLPH = true,
    BSUB = true, DEST = true, LCRF = true, SAPC = true, SQD = true,
    VLAD = true, YHVR = true, CRUISE = true, TUG = true, CDEST = true,
    CARRIER = true,
}
local NAVAL_YARD_TYPES = { GAYARD = true, NAYARD = true, YAYARD = true }
local navalProbeDone = {} -- house -> owned-yard|tech signature already probed
local navalEnumDone = {} -- house -> true once table keys were enumerated
local navalProbeErrAt = {} -- house -> frame of last ERR census (retry throttle)

local function navalCanon(t)
    if type(t) ~= "string" then return "" end
    return t:match("%-(.+)$") or t
end

local function navalProbeTick(frame, aiHouses, buildings)
    if type(aiHouses) ~= "table" or type(buildings) ~= "table" then return end
    for _, h in ipairs(aiHouses) do
        local okN, hname = pcall(function() return h:GetName() end)
        if not okN then hname = "?" end

        -- ENUMERATION (once per house): dump the real binding surface.
        -- The DLL registers production bindings, but under unknown
        -- names/tables (AI.GetBuildableUnits was absent live). Listing
        -- every key ends the guessing; read-only, no calls into them.
        if not navalEnumDone[h] and type(AI) == "table" then
            navalEnumDone[h] = true
            local function enumKeys(t)
                if type(t) ~= "table" then return "-" end
                local ks = {}
                for k in pairs(t) do ks[#ks + 1] = tostring(k) end
                table.sort(ks)
                return (#ks > 0) and table.concat(ks, ",") or "(empty)"
            end
            dlog("NAVAL_ENUM", frame, string.format(
                "house=%s ai=[%s] production=[%s] houseai=[%s]",
                tostring(hname), enumKeys(AI), enumKeys(Production),
                enumKeys(HouseAI)))
        end

        local yards, hasTech = {}, false
        for _, e in ipairs(buildings) do
            if e.oh == h then
                local key = navalCanon(e.t)
                if NAVAL_YARD_TYPES[key] then yards[#yards + 1] = key end
                if key == "GATECH" or key == "NATECH" or key == "YATECH"
                    or key == "GAAIRC" or key == "NARADR" or key == "NAPSIS" then
                    hasTech = true
                end
            end
        end
        if #yards == 0 then goto next_probe end
        table.sort(yards)
        -- Re-probe when radar/tech arrives: heavy ships need them
        -- (DRED/AEGIS/DLPH/...), a yard-only census under-reports.
        local sig = table.concat(yards, ",") .. "|tech=" .. (hasTech and "1" or "0")
        if navalProbeDone[h] == sig then goto next_probe end
        if navalProbeErrAt[h] and frame - navalProbeErrAt[h] < 1800 then
            goto next_probe
        end

        local function census(fn)
            if type(fn) ~= "function" then return nil, "-" end
            local okL, list = pcall(fn, h)
            if not (okL and type(list) == "table") then return nil, "ERR" end
            local found = {}
            for _, id in ipairs(list) do
                if NAVAL_PROBE_TYPES[navalCanon(id)] then
                    found[#found + 1] = id
                end
            end
            table.sort(found)
            return #list, (#found > 0 and table.concat(found, ",") or "NONE")
        end
        local hasAI = type(AI) == "table"
        local totU, shipsU = census(hasAI and AI.GetBuildableUnits)
        local totI, shipsI = census(hasAI and AI.GetBuildableInfantry)
        local totA, shipsA = census(hasAI and AI.GetBuildableAircraft)
        local yardB = "-"
        if hasAI and type(AI.GetBuildableBuildings) == "function" then
            local okB, bl = pcall(AI.GetBuildableBuildings, h)
            if okB and type(bl) == "table" then
                yardB = "no"
                for _, id in ipairs(bl) do
                    if NAVAL_YARD_TYPES[navalCanon(id)] then yardB = "yes"; break end
                end
            else
                yardB = "ERR"
            end
        end
        local anyErr = shipsU == "ERR" or shipsI == "ERR" or shipsA == "ERR"
            or yardB == "ERR"
        if anyErr then
            navalProbeErrAt[h] = frame
        else
            navalProbeDone[h] = sig
            navalProbeErrAt[h] = nil
        end
        dlog("NAVAL_PROBE", frame, string.format(
            "house=%s yards=%s tech=%s units=[%s|%s] infantry=[%s|%s] aircraft=[%s|%s] yardBuildable=%s",
            tostring(hname), sig, tostring(hasTech),
            tostring(totU or "-"), shipsU, tostring(totI or "-"), shipsI,
            tostring(totA or "-"), shipsA, yardB))
        ::next_probe::
    end
end

local function productionDirectorTick(frame, aiHouses, units, buildings)
    navalProbeTick(frame, aiHouses, buildings)
    if not PD_ENABLED then return end
    if type(AI) ~= "table"
        or type(AI.BeginUnitProduction) ~= "function"
        or type(AI.GetBuildableUnits) ~= "function"
        or type(AI.GetUnitConstructionProgress) ~= "function" then
        return
    end

    for _, h in ipairs(aiHouses) do
        if surrendered[h] or not paramsFor(h).directors then goto next_house end

        local st = pdState[h]
        if not st then
            st = { last = frame - PD_DECIDE_EVERY, lastType = nil, unitCounts = {},
                idleLogged = frame - 1800, pendingInf = {},
                lastInf = frame - PD_DECIDE_EVERY, lastAir = frame - PD_DECIDE_EVERY }
            pdState[h] = st
        end

        -- Vanilla yard window is owned by the shared gate in Update
        -- (SmartAI.constructionControlActive); ProductionDirector only
        -- reads whether a yard exists for the naval queue.
        local hasYardP = false
        for _, e in ipairs(buildings) do
            if e.oh == h then
                local key = e.t:match("%-(.+)$") or e.t
                if key == "GAYARD" or key == "NAYARD" or key == "YAYARD" then
                    hasYardP = true; break
                end
            end
        end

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

                -- v0.5.0: enemy-mass goal first (see PD_MASS_PLAN); fall
                -- back to the fixed plan when the goal is met or when no
                -- mass pick is buildable.
                local ownValPD, enemyValPD = 0, 0
                for _, e in ipairs(units) do
                    if e.oh == h and e.k == "unit" then
                        ownValPD = ownValPD + (e.cost or 0)
                    elseif e.oh and e.oh ~= h and e.k == "unit"
                        and not util.is_neutral_house(e.oh) then
                        local okA, al = pcall(e.oh.IsAlliedWith, e.oh, h)
                        if not (okA and al == true) then
                            enemyValPD = enemyValPD + (e.cost or 0)
                        end
                    end
                end
                local pick, role = nil, nil
                if ownValPD < enemyValPD * SmartAI.PD_MASS_MARGIN then
                    pick, role = pdPick(SmartAI.PD_MASS_PLAN, counts, buildable,
                        SmartAI.PD_MASS_PER_TYPE)
                end
                if not pick then
                    pick, role = pdPick(UNIT_PLAN, counts, buildable,
                        PD_MAX_PER_TYPE)
                end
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

        -- Naval queue (PD): the vanilla-window assumption failed live
        -- (2026-12-14 match: own yard from f10830, ownShips=0 for the
        -- remaining 14400f while the enemy reached 30 ships/40000 and
        -- 6 yards; NAVAL_DENY/OWNDEF/BOMBARD never fired - nothing to
        -- command). Queue through legacy AI.QueueUnit instead: its C++
        -- side naval-discriminates factories and DemandProduction goes
        -- straight into the shipyard factory, bypassing both the dead
        -- suggestion slot (BeginUnitProduction path) and PD land
        -- suggestions overwriting ProducingUnitTypeIndex. Ship choice
        -- comes from the live buildable list (faction-correct: Alliance
        -- floats CDEST/LCRF/CARRIER here, Soviets SUB/DRED, ...).
        if hasYardP and type(AI) == "table"
            and type(AI.QueueUnit) == "function"
            and frame - (st.lastNaval or 0) >= 900 then
            st.lastNaval = frame
            if not st.pendingNaval then st.pendingNaval = {} end
            local nCounts = {}
            local eYardsN, eShipsN, eVal = 0, 0, 0
            for _, e in ipairs(units) do
                local key = navalCanon(e.t)
                if NAVAL_PROBE_TYPES[key] then
                    if e.oh == h then
                        nCounts[key] = (nCounts[key] or 0) + 1
                    elseif e.oh and not util.is_neutral_house(e.oh) then
                        local okA, al = pcall(e.oh.IsAlliedWith, e.oh, h)
                        if not (okA and al == true) then
                            eShipsN = eShipsN + 1
                            eVal = eVal + (e.cost or 0)
                        end
                    end
                end
            end
            for _, b in ipairs(buildings) do
                local bkey = navalCanon(b.t)
                if b.oh and b.oh ~= h and NAVAL_YARD_TYPES[bkey]
                    and not util.is_neutral_house(b.oh) then
                    local okA, al = pcall(b.oh.IsAlliedWith, b.oh, h)
                    if not (okA and al == true) then eYardsN = eYardsN + 1 end
                end
            end
            for pType, pFrame in pairs(st.pendingNaval) do
                if frame - pFrame < 3600 then
                    nCounts[navalCanon(pType)] = (nCounts[navalCanon(pType)] or 0) + 1
                else
                    st.pendingNaval[pType] = nil
                end
            end
            local buildShips = {}
            local okB, listB = pcall(AI.GetBuildableUnits, h)
            if okB and type(listB) == "table" then
                for _, id in ipairs(listB) do
                    if NAVAL_PROBE_TYPES[navalCanon(id)] then
                        buildShips[navalCanon(id)] = id
                    end
                end
            end
            local function nCount(list)
                local n = 0
                for _, t in ipairs(list) do n = n + (nCounts[t] or 0) end
                return n
            end
            local SUBT = { "SUB", "BSUB", "HYD" }
            local HVYT = { "DRED", "DEST", "CDEST", "CARRIER", "SQD" }
            local SCRT = { "AEGIS", "DLPH" }
            local subWant = (eYardsN > 0 or eShipsN > 0) and 3 or 1
            local hvyWant = eVal >= 10000 and 4 or (eShipsN > 0 and 2 or 1)
            local scrWant = nCount(HVYT) >= 2 and 1 or 0
            local navalPlan = {
                { role = "sub", want = subWant, types = SUBT },
                { role = "heavy", want = hvyWant, types = HVYT },
                { role = "screen", want = scrWant, types = SCRT },
            }
            local pickN, roleN = nil, nil
            for _, it in ipairs(navalPlan) do
                if nCount(it.types) < it.want then
                    for _, t in ipairs(it.types) do
                        if buildShips[t] then
                            pickN, roleN = buildShips[t], it.role
                            break
                        end
                    end
                end
                if pickN then break end
            end
            -- CDEST (custom type) rejected by every factory live
            -- (2026-12-14: 15 attempts, [Production] result=rejected):
            -- one retail DEST trial distinguishes a broken custom type
            -- from a broken shipyard-factory path. DEST is Owner/
            -- RequiredHouses-clean for Alliance and DemandProduction
            -- validates prerequisites itself, so it need not appear in
            -- the GetBuildableUnits census to be worth one attempt.
            if pickN and roleN == "heavy" and not st.navalTriedDEST
                and (st.navalRejects or 0) >= 3 then
                pickN = "DEST"
                st.navalTriedDEST = true
            end
            if pickN then
                local okQ, res = pcall(AI.QueueUnit, h, pickN)
                local accepted = okQ and res == true
                if accepted then
                    st.pendingNaval[navalCanon(pickN)] = frame
                    st.navalRejects = 0
                else
                    st.navalRejects = (st.navalRejects or 0) + 1
                end
                dlog("NAVAL_QUEUE", frame, string.format(
                    "house=%s role=%s type=%s accepted=%s eYards=%d eShips=%d eVal=%d",
                    tostring(h:GetName()), roleN, pickN, tostring(accepted),
                    eYardsN, eShipsN, eVal))
            end
        end

        ::next_house::
    end
end

return { tick = productionDirectorTick, reset = function() pdState = {}; navalProbeDone = {}; navalEnumDone = {}; navalProbeErrAt = {} end }
end)()

-- === ATTACK DIRECTOR ======================================================
-- Adaptive attack waves: periodically scores the enemy base (combat
-- units + defense buildings near its centroid, with a dominant-class
-- profile) against the free own army. When own value clears the defense
-- estimate by ATK_RATIO with a minimum army value, it drafts a
-- counter-composition squad (per-class priority lists), gathers it at a
-- staging point a quarter of the way to the enemy, then attacks the
-- frontmost enemy building from staging. Vanilla trigger teams stay
-- off; this replaces them.
SmartAI.AttackDirector = (function()
local atkState = {} -- house -> { lastEval, lastTick, op }
SmartAI._attackHeld = SmartAI._attackHeld or {}
local attackHeld = SmartAI._attackHeld -- shared with isOfficerAssigned
local ATK_EVERY = 1800        -- launch evaluation cadence (frames)
local ATK_TICK = 300          -- op progression cadence
local ATK_RATIO = 1.15        -- own/defense value ratio required to launch
local ATK_MIN_VALUE = 6000    -- minimum draftable army value
local ATK_DESPERATE_QUIET = 15000 -- frames without a wave -> launch anyway
local ATK_DESPERATE_MIN = 5000    -- minimum pool value for a desperate wave
local ATK_MAX_UNITS = 14
local ATK_DEF_R2 = 900        -- 30 cells around enemy centroid
local ATK_GATHER_R2 = 144     -- 12 cells around staging point
local ATK_GATHER_TIMEOUT = 2400
local ATK_OP_TIMEOUT = 5400
-- v0.5.0 PUNCH: launch on readiness (90% gathered), abort when half the
-- committed value is lost without a kill; a second echelon follows the
-- first when it breaks through. Was: 67% + timeout launch (live 0-2/14
-- gathered) and fight-to-death with no abort.
SmartAI.ATK_PUNCH_READY_FRAC = 0.90
SmartAI.ATK_ABORT_LOSS_FRAC = 0.50
SmartAI.ATK_ECHELON_MAX = 8

-- Counter-composition priorities per dominant enemy class (lower wins;
-- unlisted types rank last, then by cost). FRACTION of enemy value in
-- the defense estimate decides the profile, not a fixed script.
local ATK_PRIORITY = {
    armor = { APOC = 1, HTNK = 2, YTNK = 3, MTNK = 4, LTNK = 5 },
    infantry = { YTNK = 1, FV = 2, HTK = 3, MTNK = 4, HTNK = 5, LTNK = 6, APOC = 7 },
    air = { FV = 1, HTK = 2, YTNK = 3 },
}

local function atkIsEnemy(h, e)
    if not e.oh or e.oh == h or not e.hasPos then return false end
    -- Civilian tech buildings (CAOILD/CATEXS07/...) are neutral-owned
    -- but slip past the house checks; waves shelled derricks mid-map
    -- instead of the enemy base, and they dragged the centroid (live).
    if e.t then
        local key = e.t:match("%-(.+)$") or e.t
        if key:sub(1, 2) == "CA" then return false end
    end
    if util.is_neutral_house(e.oh) then return false end
    local okA, al = pcall(e.oh.IsAlliedWith, e.oh, h)
    return not (okA and al == true)
end

local function atkRank(prio, e)
    local key = e.t:match("%-(.+)$") or e.t
    return prio[key] or 100
end

-- Hard holds an attack draft must never yank: hero-held units, active
-- escorts, raid members, kicked miners, guards under actual threat.
-- Plain defenseState/guardState standing assignments do NOT block: live
-- log showed the whole standing army sat in defenseState, starving the
-- pool after the first wave (only one launch per match). Idle defenders
-- are exactly the draftable reserve; fighting units are excluded by the
-- idle/marching condition itself.
local function atkHardHeld(id)
    if heroState[id] then return true end
    if minerState[id] then return true end
    if SmartAI._earlyWarnHeld and SmartAI._earlyWarnHeld[id] then return true end
    if SmartAI._swSquadHeld and SmartAI._swSquadHeld[id] then return true end
    local gs = guardState[id]
    if gs and gs.threatened then return true end
    for _, gst in pairs(garrisonState) do
        if gst.ids then
            for _, gid in ipairs(gst.ids) do
                if gid == id then return true end
            end
        end
    end
    for _, st in pairs(escortState) do
        if not st.standDown then
            for _, gid in ipairs(st.guards) do
                if gid == id then return true end
            end
        end
    end
    for _, rst in pairs(raidState) do
        if rst.members then
            for _, mid in ipairs(rst.members) do
                if mid == id then return true end
            end
        end
    end
    return false
end

-- Wave ownership registry: held members are invisible to guard/defense
-- layers via isOfficerAssigned. Without it, drafted defenders got
-- re-tasked to Area Guard within a scan or two (live MOVE_DIVERGENCE)
-- and never reached the staging point. Holding alone was not enough:
-- the GUARD layer refreshes its EXISTING guardState entries every tick
-- without consulting isOfficerAssigned (census showed drafted units
-- never left the base cells). So drafting also clears the member's
-- guard/defense assignments; attackHeld then blocks re-drafting.
local function atkHold(op)
    for _, id in ipairs(op.members) do
        attackHeld[id] = true
        guardState[id] = nil
        if defenseState[id] then
            -- Release the native target lease before dropping the record
            -- (otherwise the SetTarget hook keeps vetoing for a unit no
            -- SmartAI layer owns any more).
            if TargetLease then
                local ue = SmartAI._unitById and SmartAI._unitById[id]
                if ue and ue.u then TargetLease.Release(ue.u) end
            end
            defenseState[id] = nil
        end
    end
end

local function atkRelease(op)
    for _, id in ipairs(op.members) do attackHeld[id] = nil end
    if op.echelon then
        for _, id in ipairs(op.echelon) do attackHeld[id] = nil end
    end
end

-- v0.5.0: commit accounting for the abort rule + echelon draft.
-- sentValue is frozen at gather time; alive value is recomputed from
-- the snapshot members that are still standing.
SmartAI.atkAliveValue = function(op, byId)
    local v = 0
    for _, id in ipairs(op.members) do
        local e = byId[id]
        if e and op.memberCost and op.memberCost[id] then
            v = v + op.memberCost[id]
        end
    end
    return v
end

-- Staging point must be a cell units can actually path to: nudge off
-- building footprints (a stage cell under a structure gathers nobody).
local function atkFreeCell(buildings, x, y)
    for r = 0, 6 do
        for dy = -r, r do
            for dx = -r, r do
                if math.max(math.abs(dx), math.abs(dy)) == r then
                    local cx, cy = x + dx, y + dy
                    local blocked = false
                    for _, b in ipairs(buildings) do
                        if b.hasPos and math.abs(b.x - cx) <= 1
                            and math.abs(b.y - cy) <= 1 then
                            blocked = true
                            break
                        end
                    end
                    if not blocked then return cx, cy end
                end
            end
        end
    end
    return x, y
end

local function attackDirectorTick(frame, aiHouses, units, buildings, pendingBreach)
    for _, h in ipairs(aiHouses) do
        if not surrendered[h] and paramsFor(h).directors then
            local st = atkState[h]
            if not st then
                st = { lastEval = frame - ATK_EVERY, lastTick = frame - ATK_TICK, op = nil }
                atkState[h] = st
            end
            if frame - st.lastTick < ATK_TICK then goto next_atk end
            st.lastTick = frame

            local byId = {}
            for _, e in ipairs(units) do byId[e.id] = e end
            for _, e in ipairs(buildings) do byId[e.id] = e end

            if st.op then
                local op = st.op
                local aliveMembers = {}
                for _, id in ipairs(op.members) do
                    if byId[id] then
                        aliveMembers[#aliveMembers + 1] = id
                    else
                        attackHeld[id] = nil -- died under wave ownership
                    end
                end
                op.members = aliveMembers

                -- Handoff: an active approach threat or a base breach
                -- cancels a gather march so the drafted units defend
                -- instead of walking away to the staging cell.
                local ewActive = SmartAI.EarlyWarning
                    and SmartAI.EarlyWarning.isActive(h)
                local breachNow = pendingBreach and pendingBreach[h]
                if op.phase == "gather" and (ewActive or breachNow) then
                    atkRelease(op)
                    for _, id in ipairs(op.members) do moveTrack[id] = nil end
                    dlog("ATK_CANCEL", frame, string.format(
                        "house=%s members=%d reason=%s",
                        tostring(h:GetName()), #op.members,
                        ewActive and "EARLY_WARN" or "BREACH"))
                    st.op = nil
                end

                if st.op and op.phase == "gather" then
                    local gathered = 0
                    for _, id in ipairs(op.members) do
                        local e = byId[id]
                        if e and dist2(e.x, e.y, op.sx, op.sy) <= ATK_GATHER_R2 then
                            gathered = gathered + 1
                        end
                    end
                    local readyToGo = gathered >= math.max(1,
                            math.floor(#op.members * SmartAI.ATK_PUNCH_READY_FRAC))
                        or frame - op.frame >= ATK_GATHER_TIMEOUT
                    if not readyToGo then
                        -- Re-issue every tick: any layer that overrode a
                        -- march order last tick loses it again.
                        for _, id in ipairs(op.members) do
                            local e = byId[id]
                            if e and e.hasPos
                                and dist2(e.x, e.y, op.sx, op.sy) > ATK_GATHER_R2 then
                                orderMoveTracked(e, op.sx, op.sy, "ATK_GATHER", frame)
                            end
                        end
                    end
                    if readyToGo and #op.members > 0 then
                        -- Target: frontmost enemy building from the
                        -- staging point (cost tiebreak). Targeting the
                        -- priciest building sent waves across the whole
                        -- enemy base to a far superweapon (live log).
                        local tgt, tgtD2 = nil, nil
                        for _, b in ipairs(buildings) do
                            if atkIsEnemy(h, b) then
                                local d = dist2(op.sx, op.sy, b.x, b.y)
                                if not tgt or d < tgtD2
                                    or (d == tgtD2 and (b.cost or 0) > (tgt.cost or 0)) then
                                    tgt, tgtD2 = b, d
                                end
                            end
                        end
                        if tgt then
                            local sent = 0
                            for _, id in ipairs(op.members) do
                                local e = byId[id]
                                if e and orderAttack(e, tgt.u) then sent = sent + 1 end
                            end
                            op.targetId, op.targetType = tgt.id, tgt.t
                            op.phase = "attack"
                            op.kills = 0
                            dlog("ATK_LAUNCH", frame, string.format(
                                "house=%s target=%s at=%d,%d sent=%d/%d gathered=%d/%d",
                                tostring(h:GetName()), tgt.t, tgt.x, tgt.y,
                                sent, #op.members, gathered, #op.members))
                            -- v0.5.0 second echelon: draft the next-best
                            -- free pool units (same pool rules as the
                            -- main draft) to follow the breakthrough.
                            -- Held under attackHeld so no layer re-tasks
                            -- them; launched from staging on first kill.
                            if not op.echelon then
                                local ech, echVal = {}, 0
                                for _, e in ipairs(units) do
                                    if e.oh == h and e.hasPos
                                        and (e.k == "unit" or e.k == "infantry")
                                        and not HARVESTER_TYPES[e.t]
                                        and not MCV_TYPES[e.t]
                                        and not attackHeld[e.id]
                                        and not atkHardHeld(e.id)
                                        and (e.idle or e.attacking == false) then
                                        ech[#ech + 1] = e
                                        echVal = echVal + (e.cost or 0)
                                    end
                                end
                                -- prio lives in the launch-eval scope; the
                                -- echelon draft runs in the op-progression
                                -- scope, so resolve dominant/prio here.
                                local domE = op.dominant or "armor"
                                local prioE = ATK_PRIORITY[domE] or ATK_PRIORITY.armor
                                table.sort(ech, function(a, b)
                                    local ra, rb = atkRank(prioE, a), atkRank(prioE, b)
                                    if ra ~= rb then return ra < rb end
                                    if (a.cost or 0) ~= (b.cost or 0) then
                                        return (a.cost or 0) > (b.cost or 0)
                                    end
                                    return a.id < b.id
                                end)
                                op.echelon = {}
                                for i = 1, math.min(SmartAI.ATK_ECHELON_MAX, #ech) do
                                    local eid = ech[i].id
                                    op.echelon[#op.echelon + 1] = eid
                                    attackHeld[eid] = true
                                    guardState[eid] = nil
                                    defenseState[eid] = nil
                                end
                                if #op.echelon > 0 then
                                    dlog("ATK_ECHELON", frame, string.format(
                                        "house=%s echelon=%d/%d poolVal=%d",
                                        tostring(h:GetName()), #op.echelon,
                                        #ech, echVal))
                                end
                            end
                        end
                    end
                end
                -- v0.5.0 ABORT: half the committed value lost and the
                -- target still stands (no kill recorded) -> survivors
                -- fall back to staging, echelon stands down. A kill
                -- (target building gone from the snapshot) counts as
                -- breakthrough and disables the abort for this op.
                if st.op and op.phase == "attack" and op.sentValue and op.sentValue > 0 then
                    local aliveV = SmartAI.atkAliveValue(op, byId)
                    local tgtGone = op.targetId ~= nil and byId[op.targetId] == nil
                    if tgtGone then op.kills = (op.kills or 0) + 1 end
                    if not tgtGone and aliveV < op.sentValue * SmartAI.ATK_ABORT_LOSS_FRAC then
                        for _, id in ipairs(op.members) do
                            local e = byId[id]
                            if e then orderMoveTracked(e, op.sx, op.sy, "ATK_ABORT", frame) end
                        end
                        dlog("ATK_ABORT", frame, string.format(
                            "house=%s value=%d/%d target=%s reason=losses",
                            tostring(h:GetName()), aliveV, op.sentValue,
                            tostring(op.targetType)))
                        atkRelease(op)
                        st.op = nil
                    elseif tgtGone and op.echelon and #op.echelon > 0 then
                        -- Breakthrough: send the second echelon at the
                        -- same (now-dead) target's replacement frontline.
                        local ntgt, ntD2 = nil, nil
                        for _, b in ipairs(buildings) do
                            if atkIsEnemy(h, b) then
                                local d = dist2(op.sx, op.sy, b.x, b.y)
                                if not ntgt or d < ntD2
                                    or (d == ntD2 and (b.cost or 0) > (ntgt.cost or 0)) then
                                    ntgt, ntD2 = b, d
                                end
                            end
                        end
                        if ntgt then
                            local sentE = 0
                            for _, eid in ipairs(op.echelon) do
                                local e = byId[eid]
                                if e and orderAttack(e, ntgt.u) then sentE = sentE + 1 end
                            end
                            dlog("ATK_ECHELON_LAUNCH", frame, string.format(
                                "house=%s target=%s sent=%d/%d",
                                tostring(h:GetName()), tostring(ntgt.t),
                                sentE, #op.echelon))
                            op.targetId, op.targetType = ntgt.id, ntgt.t
                        end
                        op.echelon = {}
                    end
                end
                if st.op and op.phase == "attack"
                    and (#op.members < 2 or frame - op.frame >= ATK_OP_TIMEOUT) then
                    atkRelease(op)
                    st.op = nil
                end
                if st.op and st.op.phase == "gather" and #op.members == 0 then
                    atkRelease(op)
                    st.op = nil
                end
            elseif frame - st.lastEval >= ATK_EVERY then
                st.lastEval = frame

                -- Enemy base centroid (cost-weighted) and defense estimate.
                local ex, ey, ew = 0, 0, 0
                local enemyBldgs = {}
                for _, b in ipairs(buildings) do
                    if atkIsEnemy(h, b) then
                        enemyBldgs[#enemyBldgs + 1] = b
                        local w = (b.cost or 0) + 1
                        ex, ey, ew = ex + b.x * w, ey + b.y * w, ew + w
                    end
                end

                if ew > 0 then
                    ex, ey = ex / ew, ey / ew

                    local defValue, armorV, infV, airV = 0, 0, 0, 0
                    for _, e in ipairs(units) do
                        if atkIsEnemy(h, e)
                            and dist2(e.x, e.y, ex, ey) <= ATK_DEF_R2 then
                            local c = e.cost or 0
                            defValue = defValue + c
                            if e.k == "unit" then armorV = armorV + c
                            elseif e.k == "infantry" then infV = infV + c
                            elseif e.k == "aircraft" then airV = airV + c end
                        end
                    end
                    for _, b in ipairs(enemyBldgs) do
                        if typeIn(DEFENSE_TYPES, b.t)
                            and dist2(b.x, b.y, ex, ey) <= ATK_DEF_R2 then
                            defValue = defValue + (b.cost or 0)
                        end
                    end

                    -- Draftable own pool: idle first, marching backfill;
                    -- fighting/unknown, hard-held (hero/escort/raid) and
                    -- SW-squad marches never yanked. Standing defenders
                    -- (defenseState/guardState) ARE draftable when idle.
                    local pool = {}
                    local poolValue = 0
                    -- Units standing on an own building's cell are inside
                    -- a structure (garrisoned/stacked): MoveTo orders do
                    -- not extract them for the gather march (live log:
                    -- gathered=0/14 with the wave stacked on base cells).
                    local ownCell = {}
                    for _, b in ipairs(buildings) do
                        if b.oh == h and b.hasPos then
                            ownCell[b.x .. "," .. b.y] = true
                        end
                    end
                    for _, e in ipairs(units) do
                        local swMarch = moveTrack[e.id]
                            and moveTrack[e.id].site == "SW_SQUAD"
                        if e.oh == h and e.hasPos
                            and (e.k == "unit" or e.k == "infantry")
                            and not HARVESTER_TYPES[e.t] and not SmartAI._NAVAL_TYPES[e.t] and not MCV_TYPES[e.t]
                            and not atkHardHeld(e.id) and not swMarch
                            and not ownCell[e.x .. "," .. e.y]
                            and (e.idle or e.attacking == false) then
                            pool[#pool + 1] = e
                            poolValue = poolValue + (e.cost or 0)
                        end
                    end

                    -- Launch pressure: the longer no wave has gone out,
                    -- the lower the ratio bar (floor 0.85). After
                    -- ATK_DESPERATE_QUIET frames a wave goes out with the
                    -- best available pool regardless of ratio - live logs
                    -- showed ratio-only launches stall forever when the
                    -- enemy out-produces (own pool capped ~9000 value vs
                    -- defense 15000+). Composition stays adaptive;
                    -- desperation only removes the veto.
                    local quiet = frame - (st.lastLaunch or 0)
                    local ratio = ATK_RATIO
                    if quiet > 6000 then
                        ratio = math.max(0.85, ATK_RATIO - (quiet - 6000) / 45000)
                    end
                    local desperate = quiet >= ATK_DESPERATE_QUIET
                        and poolValue >= ATK_DESPERATE_MIN
                    dlog("ATK_EVAL", frame, string.format(
                        "house=%s def=%d armor=%d inf=%d air=%d pool=%d poolVal=%d ratio=%.2f quiet=%d desperate=%s",
                        tostring(h:GetName()), defValue, armorV, infV, airV,
                        #pool, poolValue, ratio, quiet, tostring(desperate)))

                    local ewBlock = SmartAI.EarlyWarning
                        and SmartAI.EarlyWarning.isActive(h)
                    if not ewBlock and (desperate or (poolValue >= ATK_MIN_VALUE
                        and poolValue >= defValue * ratio)) then
                        local dominant = "armor"
                        if infV > armorV and infV >= airV then dominant = "infantry"
                        elseif airV > armorV and airV > infV then dominant = "air" end
                        local prio = ATK_PRIORITY[dominant]
                        table.sort(pool, function(a, b)
                            local ra, rb = atkRank(prio, a), atkRank(prio, b)
                            if ra ~= rb then return ra < rb end
                            if (a.cost or 0) ~= (b.cost or 0) then
                                return (a.cost or 0) > (b.cost or 0)
                            end
                            return a.id < b.id
                        end)

                        local members, sentValue = {}, 0
                        local need = defValue * 1.25
                        for _, e in ipairs(pool) do
                            if #members >= ATK_MAX_UNITS or sentValue >= need then break end
                            members[#members + 1] = e.id
                            sentValue = sentValue + (e.cost or 0)
                        end

                        if #members > 0 then
                            -- Staging point: own centroid pulled 25% of the
                            -- way toward the enemy centroid.
                            local ox, oy, on = 0, 0, 0
                            for _, b in ipairs(buildings) do
                                if b.oh == h and b.hasPos then
                                    ox, oy, on = ox + b.x, oy + b.y, on + 1
                                end
                            end
                            local sx, sy
                            if on > 0 then
                                ox, oy = ox / on, oy / on
                                sx = math.floor(ox + (ex - ox) * 0.25 + 0.5)
                                sy = math.floor(oy + (ey - oy) * 0.25 + 0.5)
                            else
                                sx, sy = math.floor(ex + 0.5), math.floor(ey + 0.5)
                            end
                            sx, sy = atkFreeCell(buildings, sx, sy)
                            local sent = 0
                            for _, id in ipairs(members) do
                                local e = byId[id]
                                if e and orderMoveTracked(e, sx, sy, "ATK_GATHER", frame) then
                                    sent = sent + 1
                                end
                            end
                            local memberCost = {}
                            for _, id in ipairs(members) do
                                local e = byId[id]
                                memberCost[id] = e and (e.cost or 0) or 0
                            end
                            st.op = { phase = "gather", frame = frame,
                                members = members, sx = sx, sy = sy,
                                sentValue = sentValue, memberCost = memberCost,
                                dominant = dominant }
                            atkHold(st.op)
                            st.lastLaunch = frame
                            dlog("ATK_GATHER", frame, string.format(
                                "house=%s dominant=%s def=%d own=%d sent=%d/%d stage=%d,%d",
                                tostring(h:GetName()), dominant, defValue,
                                poolValue, sent, #members, sx, sy))
                        end
                    end
                end
            end
            ::next_atk::
        end
    end
end

return { tick = attackDirectorTick, reset = function()
    atkState = {}
    for id in pairs(attackHeld) do attackHeld[id] = nil end
end }
end)()

-- === NAVAL DIRECTOR ======================================================
-- Goal (docs/NAVAL-DIRECTOR-GOAL.md, criterion 0.3.0): dominate the water.
-- Binary end state per enemy house: no live Naval Yard, no military
-- ships, rebuild punished instantly by a camped submarine blockade.
-- This layer only commands EXISTING ships (production stays with
-- BuildDirector yard row + PD naval roles); land layers never draft
-- ships (NAVAL_TYPES exclusion at every land pool). Phases:
--   SCAN       enemy yards/ships per house + yard-position memory.
--   DENY       subs camp every known yard point: blockers first, then
--              the yard; dead yard -> subs hold the remembered point.
--   OWNDEF     enemy ships near own yard -> heavies/screen engage.
--   BOMBARD    only with sea control (no enemy ships, or own naval
--              value >= 1.5x theirs): heavies shell yard -> CY -> WF
--              -> nearest coastal building; screen follows.
SmartAI.NavalDirector = (function()
local ndState = {} -- house -> { lastTick, lastLog, lastDenyLog, mem, bombKey }
local ND_TICK = 300            -- decision cadence (frames)
local ND_LOG_EVERY = 1800      -- scan summary cadence
local ND_DENY_LOG_EVERY = 900  -- blockade order log cadence
local ND_MEM_FRESH = 36000     -- remembered yard point trust window
local ND_BLOCKER_R2 = 15 * 15  -- enemy ship this close to a yard point blocks it
local ND_OWNDEF_R2 = 25 * 25   -- enemy ship this close to own yard is a threat
local ND_YARDS = { GAYARD = true, NAYARD = true, YAYARD = true }
local ND_SUBS = { SUB = true, BSUB = true, HYD = true }
-- ND_HEAVY aligned with ProductionDirector HVYT (rulesmd.ini: DRED,
-- DEST, CARRIER, LCRF, CDEST, SQD are combat/heavy naval types).
local ND_HEAVY = { DRED = true, DEST = true, CARRIER = true, LCRF = true,
    CDEST = true, SQD = true }
local ND_SCREEN = { AEGIS = true, DLPH = true }
local ND_MIL = {
    SUB = true, BSUB = true, HYD = true, SAPC = true, SQD = true,
    DRED = true, AEGIS = true, DLPH = true, DEST = true, LCRF = true,
    CARRIER = true, YHVR = true, CDEST = true,
}
SmartAI._ND_HEAVY = ND_HEAVY
SmartAI._ND_MIL = ND_MIL
local ND_CY = { NACNST = true, GACNST = true, YACNST = true }
local ND_WF = { NAWEAP = true, GAWEAP = true, YAWEAP = true, YWEAP = true }

local function ndCanon(t)
    if type(t) ~= "string" then return "" end
    return t:match("%-(.+)$") or t
end

local function ndIsEnemy(h, e)
    if not e.oh or e.oh == h or not e.hasPos then return false end
    local key = ndCanon(e.t)
    if key:sub(1, 2) == "CA" then return false end
    if util.is_neutral_house(e.oh) then return false end
    local okA, al = pcall(e.oh.IsAlliedWith, e.oh, h)
    return not (okA and al == true)
end

local function navalDirectorTick(frame, aiHouses, units, buildings)
    for _, h in ipairs(aiHouses) do
        if not surrendered[h] and paramsFor(h).directors then
            local st = ndState[h]
            if not st then
                st = { lastTick = frame - ND_TICK, lastLog = frame - ND_LOG_EVERY,
                    lastDenyLog = frame - ND_DENY_LOG_EVERY, mem = {}, bombKey = nil }
                ndState[h] = st
            end
            if frame - st.lastTick < ND_TICK then goto next_nd end
            st.lastTick = frame

            -- Own yard + own fleet by class.
            local ownYard = nil
            for _, b in ipairs(buildings) do
                if b.oh == h and ND_YARDS[ndCanon(b.t)] then ownYard = b; break end
            end
            local ownSubs, ownHeavy, ownScreen, ownShips = {}, {}, {}, {}
            for _, e in ipairs(units) do
                if e.oh == h and ND_MIL[ndCanon(e.t)] then
                    ownShips[#ownShips + 1] = e
                    local k = ndCanon(e.t)
                    if ND_SUBS[k] then ownSubs[#ownSubs + 1] = e
                    elseif ND_HEAVY[k] then ownHeavy[#ownHeavy + 1] = e
                    elseif ND_SCREEN[k] then ownScreen[#ownScreen + 1] = e end
                end
            end

            -- Enemy scan: live yards (+ memory refresh), military ships.
            local eYards, eShips, eShipVal = {}, {}, 0
            for _, b in ipairs(buildings) do
                if ndIsEnemy(h, b) and ND_YARDS[ndCanon(b.t)] then
                    eYards[#eYards + 1] = b
                    st.mem[b.oh] = { x = b.x, y = b.y, frame = frame }
                end
            end
            for _, e in ipairs(units) do
                if ndIsEnemy(h, e) and ND_MIL[ndCanon(e.t)] then
                    eShips[#eShips + 1] = e
                    eShipVal = eShipVal + (e.cost or 0)
                end
            end
            -- Prune stale yard memory.
            local stale = {}
            for eh, m in pairs(st.mem) do
                if frame - (m.frame or 0) > ND_MEM_FRESH then stale[#stale + 1] = eh end
            end
            for _, eh in ipairs(stale) do st.mem[eh] = nil end

            local ownVal = 0
            for _, e in ipairs(ownShips) do ownVal = ownVal + (e.cost or 0) end

            if frame - st.lastLog >= ND_LOG_EVERY then
                st.lastLog = frame
                local memN = 0
                for _ in pairs(st.mem) do memN = memN + 1 end
                dlog("NAVAL_SCAN", frame, string.format(
                    "house=%s ownYard=%s ownShips=%d subs=%d heavy=%d screen=%d ownVal=%d enemyYards=%d enemyShips=%d enemyVal=%d mem=%d",
                    tostring(h:GetName()), ownYard and (ownYard.x .. "," .. ownYard.y) or "-",
                    #ownShips, #ownSubs, #ownHeavy, #ownScreen, ownVal,
                    #eYards, #eShips, eShipVal, memN))
            end

            -- Blockade points: live yards first, remembered points after.
            local points = {}
            local aliveHouse = {}
            for _, b in ipairs(eYards) do
                points[#points + 1] = { x = b.x, y = b.y, house = b.oh, yard = b }
                aliveHouse[b.oh] = b
            end
            for eh, m in pairs(st.mem) do
                if not aliveHouse[eh] then
                    points[#points + 1] = { x = m.x, y = m.y, house = eh, yard = nil }
                end
            end

            -- DENY: every own sub camps its nearest yard point. Blockers
            -- (enemy ships near the point) die first, then the yard;
            -- dead yard -> hold the remembered point so a rebuild dies
            -- in the same minute it is placed.
            local denySent = 0
            if #ownSubs > 0 and #points > 0 then
                for _, sub in ipairs(ownSubs) do
                    local pt, ptD2 = nil, nil
                    for _, p in ipairs(points) do
                        local d = dist2(sub.x, sub.y, p.x, p.y)
                        if not ptD2 or d < ptD2 then pt, ptD2 = p, d end
                    end
                    local blocker, blockerD2 = nil, nil
                    for _, es in ipairs(eShips) do
                        local d = dist2(es.x, es.y, pt.x, pt.y)
                        if d <= ND_BLOCKER_R2 and (not blockerD2 or d < blockerD2) then
                            blocker, blockerD2 = es, d
                        end
                    end
                    if blocker then
                        if orderAttack(sub, blocker.u) then denySent = denySent + 1 end
                    elseif pt.yard then
                        if orderAttack(sub, pt.yard.u) then denySent = denySent + 1 end
                    elseif ptD2 > 4 then
                        if orderMoveTracked(sub, pt.x, pt.y, "NAVAL_DENY", frame) then
                            denySent = denySent + 1
                        end
                    end
                end
                if denySent > 0 and frame - st.lastDenyLog >= ND_DENY_LOG_EVERY then
                    st.lastDenyLog = frame
                    dlog("NAVAL_DENY", frame, string.format(
                        "house=%s subs=%d points=%d sent=%d", tostring(h:GetName()),
                        #ownSubs, #points, denySent))
                end
            end

            -- OWNDEF + BOMBARD share the heavy/screen ships.
            local defenders = {}
            for _, e in ipairs(ownHeavy) do defenders[#defenders + 1] = e end
            for _, e in ipairs(ownScreen) do defenders[#defenders + 1] = e end
            if #defenders == 0 and #points == 0 then
                for _, e in ipairs(ownSubs) do defenders[#defenders + 1] = e end
            end

            local threat, threatD2 = nil, nil
            if ownYard then
                for _, es in ipairs(eShips) do
                    local d = dist2(es.x, es.y, ownYard.x, ownYard.y)
                    if d <= ND_OWNDEF_R2 and (not threatD2 or d < threatD2) then
                        threat, threatD2 = es, d
                    end
                end
            end

            if threat and #defenders > 0 then
                local sent = 0
                for _, e in ipairs(defenders) do
                    if orderAttack(e, threat.u) then sent = sent + 1 end
                end
                st.bombKey = nil
                if sent > 0 and frame - (st.lastOwnLog or 0) >= ND_DENY_LOG_EVERY then
                    st.lastOwnLog = frame
                    dlog("NAVAL_OWNDEF", frame, string.format(
                        "house=%s threat=%s sent=%d/%d", tostring(h:GetName()),
                        tostring(threat.t), sent, #defenders))
                end
            elseif #ownHeavy > 0 and (#eShips == 0 or ownVal >= eShipVal * 1.5) then
                -- BOMBARD (sea control held): heavies shell the coast in
                -- goal order yard -> CY -> WF -> nearest building.
                local cx, cy = 0, 0
                for _, e in ipairs(ownHeavy) do cx, cy = cx + e.x, cy + e.y end
                cx, cy = cx / #ownHeavy, cy / #ownHeavy
                local tiers = { ND_YARDS, ND_CY, ND_WF }
                local tgt = nil
                for ti = 1, 3 do
                    local bestD2 = nil
                    for _, b in ipairs(buildings) do
                        if ndIsEnemy(h, b) and tiers[ti][ndCanon(b.t)] then
                            local d = dist2(cx, cy, b.x, b.y)
                            if not bestD2 or d < bestD2 then tgt, bestD2 = b, d end
                        end
                    end
                    if tgt then break end
                end
                if not tgt then
                    local bestD2 = nil
                    for _, b in ipairs(buildings) do
                        if ndIsEnemy(h, b) then
                            local d = dist2(cx, cy, b.x, b.y)
                            if not bestD2 or d < bestD2 then tgt, bestD2 = b, d end
                        end
                    end
                end
                if tgt then
                    local sent = 0
                    for _, e in ipairs(ownHeavy) do
                        if orderAttack(e, tgt.u) then sent = sent + 1 end
                    end
                    for _, e in ipairs(ownScreen) do
                        if dist2(e.x, e.y, tgt.x, tgt.y) > 36 then
                            orderMoveTracked(e, tgt.x, tgt.y, "NAVAL_SCREEN", frame)
                        end
                    end
                    local key = tostring(tgt.t) .. "@" .. tostring(tgt.x) .. "," .. tostring(tgt.y)
                    if key ~= st.bombKey then
                        st.bombKey = key
                        dlog("NAVAL_BOMBARD", frame, string.format(
                            "house=%s target=%s at=%d,%d sent=%d ownVal=%d enemyVal=%d",
                            tostring(h:GetName()), tostring(tgt.t), tgt.x, tgt.y,
                            sent, ownVal, eShipVal))
                    end
                end
            else
                st.bombKey = nil
            end
            ::next_nd::
        end
    end
end

return { tick = navalDirectorTick, reset = function() ndState = {} end }
end)()

-- === EARLY WARNING (proactive approach detection) =========================
-- 3-tier defense pipeline: EarlyWarning (outer ring) -> PointDefense
-- (intruderR) -> Rally (10 cells). Detects hostile ground/air mobiles
-- approaching any own building, tracks closing distance / persistence,
-- and drafts a small intercept screen 6-8 cells in front of the
-- threatened flank. Deterministic (distance/id tiebreaks, no RNG/clock).
SmartAI.EarlyWarning = (function()
local seen = {}      -- aiHouse -> { [enemyId] = { d2, n, lastFrame } }
local alert = {}     -- aiHouse -> { active, sev, quiet, cx, cy, bx, by, ix, iy, inner, held }
local hudLast = {}

local function reset()
    seen = {}
    alert = {}
    hudLast = {}
    SmartAI._earlyWarnHeld = {}
end

local function isActive(h)
    local a = alert[h]
    return a ~= nil and a.active == true
end

local function isInner(h)
    local a = alert[h]
    if not a or a.active ~= true then return false end
    return a.inner == true or (a.sev or 0) >= SEV_HIGH_FROM
end

local function ewFreeCell(buildings, x, y)
    for r = 0, 6 do
        for dy = -r, r do
            for dx = -r, r do
                if math.max(math.abs(dx), math.abs(dy)) == r then
                    local cx, cy = x + dx, y + dy
                    local blocked = false
                    for _, b in ipairs(buildings) do
                        if b.hasPos and math.abs(b.x - cx) <= 1
                            and math.abs(b.y - cy) <= 1 then
                            blocked = true
                            break
                        end
                    end
                    if not blocked then return cx, cy end
                end
            end
        end
    end
    return x, y
end

local function approachSev(e)
    local base = intruderSev(e)
    if SUICIDE_TYPES[e.t] then base = math.max(base, SEV_SUICIDE) end
    if ARTILLERY_TYPES[e.t] or AIR_RAIDERS[e.t] or e.k == "aircraft" then
        base = math.max(base, 2.5)
    end
    return base
end

local function clearHeld(a)
    if a and a.held then
        for id in pairs(a.held) do SmartAI._earlyWarnHeld[id] = nil end
    end
end

local function tick(frame, aiHouses, units, buildings, allied, tryClaim)
    if not SmartAI._earlyWarnHeld then SmartAI._earlyWarnHeld = {} end
    local heldGlobal = SmartAI._earlyWarnHeld
    local aliveById = {}
    for _, u in ipairs(units) do aliveById[u.id] = u end
    for id in pairs(heldGlobal) do
        local ue = aliveById[id]
        if not ue or ue.attacking == true then heldGlobal[id] = nil end
    end

    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse)
        local prevAlert = alert[aiHouse]
        local aiName = aiHouse:GetName()
        if surrendered[aiHouse] or not P.earlyWarn or not P.approachR then
            if prevAlert and prevAlert.active then
                clearHeld(prevAlert)
                dlogChange("EARLY_WARN_CLEAR", frame, aiName, string.format(
                    "house=%s reason=disabled", tostring(aiName)), nil, true)
            end
            alert[aiHouse] = nil
            seen[aiHouse] = nil
        else
            -- Core base buildings only: captured CA* derricks must not
            -- freeze macro / drain the army across the map. Fall back to
            -- CA* only when no core buildings remain.
            local hasCore = false
            for _, b in ipairs(buildings) do
                if b.oh == aiHouse and b.hasPos
                    and SmartAI.isCoreBaseBuilding(b, true) then
                    hasCore = true; break
                end
            end
            local home = {}
            for _, b in ipairs(buildings) do
                if b.oh == aiHouse and b.hasPos
                    and SmartAI.isCoreBaseBuilding(b, hasCore) then
                    home[#home + 1] = b
                end
            end
            if #home == 0 then
                if prevAlert and prevAlert.active then
                    clearHeld(prevAlert)
                    dlogChange("EARLY_WARN_CLEAR", frame, aiName, string.format(
                        "house=%s reason=no_home", tostring(aiName)), nil, true)
                end
                alert[aiHouse] = nil
                seen[aiHouse] = nil
            else
                local r2 = P.approachR * P.approachR
                local innerR2 = (P.approachR * 0.72) ^ 2
                local prevSeen = seen[aiHouse] or {}
                local curSeen = {}
                local threats = {}
                local sev = 0
                local airThreats = 0
                local cx, cy, cn = 0, 0, 0
                for _, u in ipairs(units) do
                    if u.oh and u.oh ~= aiHouse and not allied(aiHouse, u.oh)
                        and not util.is_neutral_house(u.oh)
                        and not util.CIVIL_TYPES[u.t]
                        and not HARVESTER_TYPES[u.t] and not MCV_TYPES[u.t]
                        and not typeIn(SmartAI._NAVAL_TYPES, u.t)
                        and (u.k == "unit" or u.k == "infantry"
                            or u.k == "aircraft")
                        and u.hasPos then
                        local nd2, nb = nil, nil
                        for _, b in ipairs(home) do
                            local d = dist2(u.x, u.y, b.x, b.y)
                            if not nd2 or d < nd2
                                or (d == nd2 and b.id < nb.id) then
                                nd2, nb = d, b
                            end
                        end
                        if nd2 and nd2 <= r2 then
                            local prev = prevSeen[u.id]
                            local n = (prev and prev.n or 0) + 1
                            local prevD2 = prev and prev.d2
                            local closing = prevD2 ~= nil and nd2 < prevD2 - 1.0
                            local insideInner = nd2 <= innerR2
                            local persisted = n >= (P.approachConfirmN or 1)
                            local active = insideInner or closing or persisted
                            curSeen[u.id] = { d2 = nd2, n = n, lastFrame = frame }
                            if active then
                                sev = sev + approachSev(u)
                                threats[#threats + 1] = { e = u, d2 = nd2,
                                    inner = insideInner }
                                cx, cy, cn = cx + u.x, cy + u.y, cn + 1
                                if isAirThreat(u) then airThreats = airThreats + 1 end
                            end
                        end
                    end
                end
                seen[aiHouse] = curSeen

                local minSev = P.approachMinSev or 2.0
                local activeNow = sev >= minSev
                local wasActive = prevAlert and prevAlert.active == true
                local quiet = prevAlert and prevAlert.quiet or 0
                local inner = false
                for _, t in ipairs(threats) do
                    if t.inner then inner = true; break end
                end
                if activeNow then
                    quiet = 0
                elseif wasActive then
                    quiet = quiet + 1
                    if quiet < (P.approachClearN or 4) then
                        activeNow = true -- hysteresis: keep alert during quiet scans
                    end
                end

                if activeNow and #threats == 0 and prevAlert then
                    -- Hysteresis tail: keep the last alert/held screen without
                    -- issuing new orders while the ring is quiet.
                    prevAlert.active = true
                    prevAlert.sev = 0
                    prevAlert.quiet = quiet
                    lastThreatFrame[aiHouse] = frame
                    alert[aiHouse] = prevAlert
                elseif activeNow then
                    if not wasActive then
                        dlogChange("EARLY_WARN", frame, aiName, string.format(
                            "house=%s severity=%.1f threats=%d R=%d inner=%s",
                            tostring(aiName), sev, #threats, P.approachR,
                            tostring(inner)), nil, true)
                    end
                    if cn > 0 then
                        cx, cy = cx / cn, cy / cn
                    else
                        cx, cy = home[1].x, home[1].y
                    end
                    local flank, bestD2 = nil, nil
                    for _, b in ipairs(home) do
                        local d = dist2(b.x, b.y, cx, cy)
                        if not bestD2 or d < bestD2
                            or (d == bestD2 and b.id < flank.id) then
                            flank, bestD2 = b, d
                        end
                    end
                    local dx, dy = cx - flank.x, cy - flank.y
                    local L = math.sqrt(dx * dx + dy * dy)
                    if L < 0.001 then dx, dy, L = 1, 0, 1 end
                    local ix = math.floor(flank.x + dx / L * 7 + 0.5)
                    local iy = math.floor(flank.y + dy / L * 7 + 0.5)
                    ix, iy = ewFreeCell(buildings, ix, iy)
                    lastThreatFrame[aiHouse] = frame

                    local baseN = P.approachDefendersN or 3
                    local nDef = baseN + math.floor(math.max(0, sev - minSev) / 2.0)
                    if nDef < baseN then nDef = baseN end
                    if nDef > (P.approachMaxDefenders or 6) then
                        nDef = P.approachMaxDefenders or 6
                    end
                    local airJob = airThreats > 0

                    local heldIds = prevAlert and prevAlert.held or {}
                    local liveHeld = {}
                    local heldCount = 0
                    for id, hrec in pairs(heldIds) do
                        local ue = aliveById[id]
                        if ue and ue.oh == aiHouse and ue.attacking ~= true then
                            liveHeld[id] = hrec
                            heldCount = heldCount + 1
                        else
                            heldGlobal[id] = nil
                        end
                    end
                    if heldCount > nDef then
                        local ids = {}
                        for id in pairs(liveHeld) do ids[#ids + 1] = id end
                        table.sort(ids)
                        for i = nDef + 1, #ids do
                            local id = ids[i]
                            liveHeld[id] = nil
                            heldGlobal[id] = nil
                            heldCount = heldCount - 1
                        end
                    end

                    -- Vehicle availability for infantry-fallback decision.
                    local vehicleCount = 0
                    for _, u in ipairs(units) do
                        if u.oh == aiHouse and u.hasPos
                            and not HARVESTER_TYPES[u.t] and not MCV_TYPES[u.t]
                            and not ARTILLERY_TYPES[u.t] and not HERO_TYPES[u.t]
                            and not typeIn(SmartAI._NAVAL_TYPES, u.t)
                            and not AIR_RAIDERS[u.t]
                            and u.k == "unit"
                            and not liveHeld[u.id]
                            and (u.idle or (not u.idle and u.attacking == false)) then
                            vehicleCount = vehicleCount + 1
                        end
                    end
                    -- Infantry fallback only when short on vehicles and the
                    -- threat is inside the core base perimeter.
                    local allowInfantryFallback = (vehicleCount < baseN) and inner
                    local function ewInfantryExcluded(t)
                        return t == "SENGINEER" or t == "ENGINEER"
                            or t == "YENGINEER" or t == "ADOG"
                            or t == "DOG" or t == "YDOG"
                            or HERO_TYPES[t] == true
                            or (RADEVAC_EXEMPT and RADEVAC_EXEMPT[t] == true)
                    end

                    local ordered = 0
                    if heldCount < nDef then
                        local cands = {}
                        for _, u in ipairs(units) do
                            if u.oh == aiHouse and u.hasPos
                                and not HARVESTER_TYPES[u.t] and not MCV_TYPES[u.t]
                                and not ARTILLERY_TYPES[u.t] and not HERO_TYPES[u.t]
                                and not typeIn(SmartAI._NAVAL_TYPES, u.t)
                                and not AIR_RAIDERS[u.t]
                                and not liveHeld[u.id]
                                and (u.idle or (not u.idle and u.attacking == false))
                                and not isOfficerAssigned(u.id) then
                                local kindOk = (u.k == "unit")
                                    or (airJob and u.k == "infantry"
                                        and AA_TYPES[u.t])
                                    or (allowInfantryFallback
                                        and u.k == "infantry"
                                        and not ewInfantryExcluded(u.t))
                                if kindOk then
                                    local d = dist2(u.x, u.y, ix, iy)
                                    cands[#cands + 1] = { u = u, d = d }
                                end
                            end
                        end
                        -- Anti-trickle: high severity with too few defenders
                        -- only sends units already near the threatened core
                        -- building; otherwise hold and group up.
                        if sev >= 6.0 and #cands < baseN then
                            local near = {}
                            for _, c in ipairs(cands) do
                                if dist2(c.u.x, c.u.y, flank.x, flank.y)
                                    <= 25 * 25 then
                                    near[#near + 1] = c
                                end
                            end
                            if #near > 0 then cands = near else cands = {} end
                        end
                        table.sort(cands, function(a, b)
                            if airJob then
                                local aa = AA_TYPES[a.u.t] == true
                                local ab = AA_TYPES[b.u.t] == true
                                if aa ~= ab then return aa end
                            end
                            local ia = a.u.idle == true
                            local ib = b.u.idle == true
                            if ia ~= ib then return ia end
                            if a.d ~= b.d then return a.d < b.d end
                            return a.u.id < b.u.id
                        end)
                        local need = nDef - heldCount
                        for _, c in ipairs(cands) do
                            if need <= 0 then break end
                            local u = c.u
                            local prevHeld = heldIds[u.id]
                            local cooldownOk = not (prevHeld
                                and frame - (prevHeld.orderedFrame or 0)
                                    < (P.redirectEvery or 0))
                            if cooldownOk and tryClaim(u.id, "EARLY_WARN")
                                and orderMove(u, ix, iy) then
                                liveHeld[u.id] = { orderedFrame = frame,
                                    x = ix, y = iy, house = aiHouse }
                                heldGlobal[u.id] = liveHeld[u.id]
                                ordered = ordered + 1
                                need = need - 1
                            end
                        end
                    end

                    -- Refresh held units that drifted off the intercept point
                    -- (arrival tolerance 4 cells = dist2 <= 16).
                    for id, hrec in pairs(liveHeld) do
                        local ue = aliveById[id]
                        if ue and ue.oh == aiHouse and ue.attacking ~= true then
                            if dist2(ue.x, ue.y, ix, iy) > 16
                                and frame - (hrec.orderedFrame or 0)
                                    >= (P.redirectEvery or 0) then
                                if tryClaim(id, "EARLY_WARN")
                                    and orderMove(ue, ix, iy) then
                                    hrec.orderedFrame = frame
                                    hrec.x, hrec.y = ix, iy
                                    heldGlobal[id] = hrec
                                    ordered = ordered + 1
                                end
                            end
                        end
                    end

                    local defCount = 0
                    for _ in pairs(liveHeld) do defCount = defCount + 1 end
                    if ordered > 0 then
                        dlogChange("EARLY_WARN_INTERCEPT", frame, aiName,
                            string.format(
                                "house=%s severity=%.1f threats=%d defenders=%d/%d at=%d,%d flank=%s#%s ordered=%d",
                                tostring(aiName), sev, #threats, defCount, nDef,
                                ix, iy, tostring(flank.t), tostring(flank.id),
                                ordered), nil, true)
                        if frame - (hudLast[aiHouse] or -900) >= 900 then
                            hudLast[aiHouse] = frame
                            local msg = string.format(
                                "[AI Commander - %s] Enemy approach detected (%d contacts, %.1f power): intercepting!",
                                tostring(aiName), #threats, sev)
                            Engine.PrintMessage(msg)
                            print("[LuaAPI] " .. msg)
                        end
                    end
                    alert[aiHouse] = { active = true, sev = sev, quiet = quiet,
                        cx = cx, cy = cy, bx = flank.x, by = flank.y,
                        bId = flank.id, ix = ix, iy = iy, inner = inner,
                        held = liveHeld, air = airJob }
                else
                    if wasActive then
                        clearHeld(prevAlert)
                        dlogChange("EARLY_WARN_CLEAR", frame, aiName,
                            string.format("house=%s quiet=%d",
                                tostring(aiName), quiet), nil, true)
                    end
                    alert[aiHouse] = { active = false, sev = sev,
                        quiet = quiet, held = {} }
                end
            end
        end
    end
end

return { tick = tick, isActive = isActive, isInner = isInner,
    reset = reset, inspect = function() return alert, seen, hudLast end }
end)()

function SmartAI.Update(frame)
    local P = params()
    -- Match restart: frame counter went backwards (same pattern as
    -- Command Authority). Resets both the legacy scan gate and the
    -- capture-guard state so a new match starts clean.
    if frame < lastScanFrame then lastScanFrame = 0 end
    if frame < guardLastFrame then
        guardReset(); officerReset(); diagLast = {}
        if SmartAI.BuildDirector then SmartAI.BuildDirector.reset() end
        if SmartAI.ProductionDirector then SmartAI.ProductionDirector.reset() end
        if SmartAI.AttackDirector then SmartAI.AttackDirector.reset() end
        if SmartAI.NavalDirector then SmartAI.NavalDirector.reset() end
    end
    guardLastFrame = frame

    if frame - lastScanFrame < tickScanEvery() then return end
    lastScanFrame = frame
    scanCounter = (scanCounter or 0) + 1

    local humanPlayer = House.GetPlayer()
    if not humanPlayer then return end

    -- One snapshot for the whole tick.
    local units, buildings = {}, {}
    do
        local okU, ul = pcall(World.GetUnits)
        if okU and type(ul) == "table" then
            for _, u in ipairs(ul) do
                local e = snapOf(u)
                if e then units[#units + 1] = e end
            end
        end
        local okB, bl = pcall(World.GetBuildings)
        if okB and type(bl) == "table" then
            for _, b in ipairs(bl) do
                local e = snapOf(b)
                if e then buildings[#buildings + 1] = e end
            end
        end
    end
    table.sort(units, function(a, b) return a.id < b.id end)
    table.sort(buildings, function(a, b) return a.id < b.id end)

    -- Per-tick id maps: O(1) findSnap lookups for this snapshot.
    SmartAI._unitById = {}
    for _, e in ipairs(units) do SmartAI._unitById[e.id] = e end
    SmartAI._bldById = {}
    for _, e in ipairs(buildings) do SmartAI._bldById[e.id] = e end
    SmartAI._unitsRef = units
    SmartAI._bldRef = buildings

    -- Per-scan allied cache (nested table, no string keys).
    local alliedCache = {}
    local function allied(ha, hb)
        if ha == hb then return true end
        local row = alliedCache[ha]
        if not row then row = {}; alliedCache[ha] = row end
        local v = row[hb]
        if v == nil then
            local ok, res = pcall(ha.IsAlliedWith, ha, hb)
            v = (ok and res == true)
            row[hb] = v
        end
        return v
    end

    -- Group AI houses (identity-matched; name compare would collide on
    -- mirror-country houses sharing one GetName()).
    local aiHouses = {}
    do
        local okN, n = pcall(House.GetCount)
        if okN and type(n) == "number" then
            for idx = 0, n - 1 do
                local okH, h = pcall(House.GetByIndex, idx)
                if okH and h then
                    local okHu, isHu = pcall(h.IsHuman, h)
                    if okHu and isHu ~= true and not allied(h, humanPlayer)
                        and not util.is_neutral_house(h) then
                        aiHouses[#aiHouses + 1] = h
                    end
                end
            end
        end
    end

    if #aiHouses == 0 then return end

    -- Refresh the scan-gate cache for tickScanEvery (next frames).
    do
        local fresh = {}
        for _, h in ipairs(aiHouses) do fresh[h] = true end
        aiHousesCache = fresh
    end

    -- Cached escort/raid membership for isOfficerAssigned (rebuilt per tick).
    SmartAI.rebuildAssignedSet()

    -- M2-C2 ARBITER (tick-claim registry): ONE authority deciding which
    -- site owns a unit THIS tick. Priority = file order below (codified
    -- status quo, not a rebalance — severity retuning is C4):
    --   GUARD > DEFENSE(+MARCH) > ESCORT > GARRISON > RALLY > RADEVAC
    --     > MINER > RECALL > RAID.
    -- EARLY_WARN sits right under GUARD/DEFENSE: a unit held by EarlyWarning
    -- can be upgraded to POINT_DEFENSE (Attack) when an intruder crosses
    -- into intruderR (never let EarlyWarning block POINT_DEFENSE).
    local claimTick = {}
    local arbSkips = {}
    local function tryClaim(id, site)
        if claimTick[id] then
            -- EARLY_WARN sits right under GUARD/DEFENSE(+MARCH): those
            -- tiers always win, POINT_DEFENSE handoff included.
            if claimTick[id] == "EARLY_WARN"
                and (site == "GUARD" or site == "DEFENSE" or site == "MARCH") then
                claimTick[id] = site
                return true
            end
            arbSkips[site] = (arbSkips[site] or 0) + 1
            return false
        end
        claimTick[id] = site
        return true
    end

    -- COMMANDER recon (base): breach detection feeds the shared blackboard.
    -- pendingBreach is same-scan only (building userdata never persists).
    -- Computed before the Directors so AttackDirector can cancel a gather
    -- march on a breach and EarlyWarning can pause raids.
    local pendingBreach, rallyDiag = {}, {}
    for _, aiHouse in ipairs(aiHouses) do
        local dg = {
            own = 0, threatened = 0, bestD2 = 0, bId = 0, bType = "",
            poolOwn = 0, poolIdle = 0, poolFar = 0, poolFree = 0,
            poolFresh = 0, claims = 0, orders = 0,
            sameSpot = false, capElapsed = false, since = 0,
        }
        rallyDiag[aiHouse] = dg
        -- Core buildings preferred; CA* derricks only count when no core.
        local hasCorePB = false
        for _, bld in ipairs(buildings) do
            if bld.oh == aiHouse and bld.hasPos
                and SmartAI.isCoreBaseBuilding(bld, true) then
                hasCorePB = true; break
            end
        end
        local bestB
        for _, bld in ipairs(buildings) do
            if bld.oh == aiHouse and bld.hasPos
                and SmartAI.isCoreBaseBuilding(bld, hasCorePB) then
                dg.own = dg.own + 1
                local nearD2
                for _, u in ipairs(units) do
                    if u.oh and u.oh ~= aiHouse and not allied(aiHouse, u.oh)
                        and not util.is_neutral_house(u.oh)
                        and not util.CIVIL_TYPES[u.t]
                        and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t]
                        and not MCV_TYPES[u.t]
                        and (u.k == "unit" or u.k == "infantry"
                            or u.k == "aircraft")
                        and u.hasPos then
                        local d2 = dist2(bld.x, bld.y, u.x, u.y)
                        if d2 <= RALLY_THREAT_R2 and (not nearD2 or d2 < nearD2) then
                            nearD2 = d2
                        end
                    end
                end
                if nearD2 then
                    dg.threatened = dg.threatened + 1
                    if not bestB or nearD2 < dg.bestD2
                        or (nearD2 == dg.bestD2 and bld.id < bestB.id) then
                        bestB, dg.bestD2 = bld, nearD2
                    end
                end
            end
        end
        if bestB then
            pendingBreach[aiHouse] = bestB
            dg.bId, dg.bType = bestB.id, tostring(bestB.t)
        end
    end

    -- ONE shared construction-control gate per AI house per tick.
    for _, h in ipairs(aiHouses) do
        local active = SmartAI.constructionControlActive(frame, h, units, buildings)
        if type(AI) == "table" and type(AI.SetConstructionControl) == "function" then
            pcall(AI.SetConstructionControl, h, active)
        end
    end

    -- EARLY WARNING: outer-ring approach detection + proactive intercept.
    SmartAI.EarlyWarning.tick(frame, aiHouses, units, buildings, allied, tryClaim)

    -- CONSTRUCTION DIRECTOR: SmartAI owns AI base construction (see block
    -- above). Same tick snapshot; the engine still does progress/placement.
    SmartAI.BuildDirector.tick(frame, aiHouses, units, buildings, tryClaim)

    -- PRODUCTION DIRECTOR: SmartAI owns AI unit production decisions. Same
    -- tick snapshot; the engine still builds and exits finished units.
    SmartAI.ProductionDirector.tick(frame, aiHouses, units, buildings)

    -- ATTACK DIRECTOR: adaptive waves scored against the enemy base
    -- defense estimate; same tick snapshot.
    SmartAI.AttackDirector.tick(frame, aiHouses, units, buildings, pendingBreach)

    -- NAVAL DIRECTOR: water denial (blockade/subs, own-yard defense,
    -- bombardment after sea control). Ships are excluded from every
    -- land pool above, so this layer owns them exclusively.
    if SmartAI.NavalDirector then SmartAI.NavalDirector.tick(frame, aiHouses, units, buildings) end

    -- STRATEGIC DEFEAT DETECTION (Phase 1: latch + order silence only).
    -- Contract: no Barracks AND no War Factory AND no MCV/CY → surrendered.
    -- Power/refinery/credits/tech/defenses/units/navy/airfield excluded.
    -- Reuses this tick's snapshot (no extra scans). Never calls engine
    -- defeat APIs (Phase 2 research pending). Latch is permanent for the
    -- match; cleared only by the restart path (officerReset).
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if not surrendered[aiHouse] then
            local nB, nW, nM = 0, 0, 0
            for _, e in ipairs(buildings) do
                if e.oh == aiHouse then
                    if typeIn(ANCHOR_BARRACKS, e.t) then nB = nB + 1 end
                    if typeIn(ANCHOR_WF, e.t) then nW = nW + 1 end
                    if typeIn(ANCHOR_MCV, e.t) then nM = nM + 1 end
                end
            end
            for _, e in ipairs(units) do
                if e.oh == aiHouse and e.k == "unit" and typeIn(ANCHOR_MCV, e.t) then
                    nM = nM + 1
                end
            end
            if nB == 0 and nW == 0 and nM == 0 then
                -- Futility gate (user ruling 2026-09-25): anchors-gone means
                -- the house CANNOT RECOVER; it surrenders only when fighting
                -- on is FUTILE too (remaining combat value < ratio of the
                -- strongest enemy's). Otherwise the house keeps full SmartAI
                -- support and the reason is logged throttled (DEFERRED).
                local ownFighters, ownValue = 0, 0
                local foeValue = {}
                for _, e in ipairs(units) do
                    if e.oh and not util.is_neutral_house(e.oh)
                        and not util.CIVIL_TYPES[e.t]
                        and (e.k == "unit" or e.k == "infantry"
                            or e.k == "aircraft")
                        and not HARVESTER_TYPES[e.t] and not SmartAI._NAVAL_TYPES[e.t]
                        and not MCV_TYPES[e.t] and e.hasPos then
                        if e.oh == aiHouse then
                            ownFighters = ownFighters + 1
                            ownValue = ownValue + e.cost
                        else
                            local okA, al = pcall(e.oh.IsAlliedWith, e.oh, aiHouse)
                            if okA and al ~= true then
                                foeValue[e.oh] = (foeValue[e.oh] or 0) + e.cost
                            end
                        end
                    end
                end
                local topFoe = 0
                for _, v in pairs(foeValue) do
                    if v > topFoe then topFoe = v end
                end
                if ownFighters > 0 and topFoe > 0
                    and ownValue >= SURRENDER_FUTILITY_RATIO * topFoe then
                    if frame % SMARTAI_CENSUS_EVERY < P.scan then
                        dlog("SURRENDER_DEFERRED", frame, string.format(
                            "house=%s anchors=0/0/0 fighters=%d value=%d topfoe=%d",
                            tostring(aiHouse:GetName()), ownFighters,
                            ownValue, topFoe))
                    end
                    goto next_surrender
                end
                surrendered[aiHouse] = frame
                cmdState[aiHouse] = nil
                -- Phase 1: surrendered units stay alive but silent — release
                -- their native leases so the hook never vetoes for a dead
                -- house (the hook always loses to match end, without a
                -- fight). Records stay for the ledger; only the lease goes.
                if TargetLease then
                    for did, ds in pairs(defenseState) do
                        if ds.house == aiHouse then
                            local def = findSnap(units, did)
                            if def and def.u then TargetLease.Release(def.u) end
                        end
                    end
                end
                dlog("SURRENDER_DETECTED", frame, string.format(
                    "house=%s barracks=0 war_factory=0 mcv=0",
                    tostring(aiHouse:GetName())))
                -- Visible surrender: liquidate every own building through
                -- the standard engine sell path (one pass over this tick's
                -- snapshot; each call pcall-guarded). Runs while the house
                -- is fully functional, before the defeat call below.
                local sold, total = 0, 0
                for _, b in ipairs(buildings) do
                    if b.oh == aiHouse then
                        total = total + 1
                        local okS, res = pcall(b.u.Sell, b.u)
                        if okS and res == true then sold = sold + 1 end
                    end
                end
                dlog("SURRENDER_SELL", frame, string.format(
                    "house=%s sold=%d/%d", tostring(aiHouse:GetName()),
                    sold, total))
                -- Engine defeat transition: DISABLED BY DEFAULT (2026-09-26).
                --
                -- Runtime evidence (3/3 multi-house runs, probe-verified):
                -- calling HouseClass::Lose(false) on an AI house makes the
                -- engine LEAVE the hooked game main loop ~90 frames later,
                -- at BorrowedTime expiry, ending the whole match and exiting
                -- the process (code 0) even though every other house is
                -- untouched and undefeated. PRE/POST control-flow counters
                -- prove the call itself RETURNS every time and the detour is
                -- simply never entered again -- so this is the engine
                -- switching out of the game loop, not a crash and not our
                -- timer dying.
                --
                -- HouseClass::Lose() is an engine-INTERNAL defeat transition
                -- that expects the engine's own evaluator to drive it. Forcing
                -- it externally on a non-player house duplicates that
                -- transition with the wrong calling context and ends the
                -- scenario. Corroboration: in the 1v1 Phase-2 run the match
                -- also ended at expiry and IsWinner was NEVER set on the
                -- human -- not how a normal victory flow behaves.
                --
                -- The engine owns defeat. SmartAI's surrender is a DECISION
                -- (latch + order silence + base liquidation + HUD notice),
                -- which is exactly this mod's architecture: a runtime decision
                -- layer, no production/engine-state ownership.
                --
                -- Set to true only to reproduce the old behaviour for
                -- diagnosis; expect the match to end early.
                if SmartAI.SURRENDER_ENGINE_CALL then
                    local okLose, loseRes =
                        pcall(Engine.__SmartAILose, aiHouse)
                    dlog("LOSE_FALSE_CALLED", frame, string.format(
                        "house=%s result=%s", tostring(aiHouse:GetName()),
                        (okLose and loseRes == true) and "called" or "refused"))
                else
                    dlog("SURRENDER_NO_ENGINE_CALL", frame, string.format(
                        "house=%s defeated=0 reason=engine_defeat_owned_by_" ..
                        "engine; decision_only", tostring(aiHouse:GetName())))
                end
                local alert = string.format(
                    "[AI Commander - %s] Strategic defeat: production gone, standing down.",
                    tostring(aiHouse:GetName()))
                Engine.PrintMessage(alert)
                print("[LuaAPI] " .. alert)
            end
            ::next_surrender::
        end
    end

    -- BUILDLAW enforcement, FINAL rule (v3): sell IFF all hold —
    -- (a) chain broken NOW, (b) chain was broken at BIRTH (birth-legal
    -- buildings are never touched: ordered-while-stood), (c) type was
    -- NOT queue-marked fresh at birth (queued-while-satisfied =
    -- queue-completion; marks refresh while queued and expire
    -- QMARK_WINDOW after the last satisfied sighting, so a stale mark
    -- never grandfathers a post-raze rebuild), (d) birth scan > 1
    -- (load-time / pre-placed inventory assumed legal),
    -- (e) past BUILDLAW_GRACE, (f) AI house, non-surrendered, preset on.
    -- This is MM-doctrine (prereqs at order time) made measurable:
    -- birth + queue-mark separate "ordered legally" from "fresh cheat",
    -- which snapshots alone cannot (French f=31652 lesson).
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        -- Declared before the skips below: a goto may not jump over a
        -- local declaration (Lua 5.4 scope rule).
        local cur = {}
        for _, b in ipairs(buildings) do
            if b.oh == aiHouse and b.t ~= "" then
                cur[b.t] = true
            end
        end
        -- PROC alternate: an undeployed Slave Miner vehicle satisfies
        -- PROC ([General] PrerequisiteProcAlternate=SMIN; modded prefix
        -- tolerated like everywhere else).
        for _, e in ipairs(units) do
            if e.oh == aiHouse and e.t ~= "" then
                if PROC_ALT_TYPES[e.t] then
                    cur[e.t] = true
                else
                    for alt in pairs(PROC_ALT_TYPES) do
                        if e.t:sub(-(#alt + 1)) == "-" .. alt then
                            cur[e.t] = true
                            break
                        end
                    end
                end
            end
        end
        if surrendered[aiHouse] then goto next_buildlaw end
        if not P.buildlaw then goto next_buildlaw end
        local grace = SmartAI.BUILDLAW_GRACE or 1800
        -- Queue binding (read-only, may be absent on old DLLs): resolved
        -- per tick, never cached across ticks (a rebuilt DLL mid-process
        -- must not keep a stale nil).
        local AIQ = nil
        if type(AI) == "table" and type(AI.IsQueued) == "function" then
            AIQ = AI.IsQueued
        end
        local qmarks = queuedWhileSat[aiHouse]
        if not qmarks then
            qmarks = {}
            queuedWhileSat[aiHouse] = qmarks
        end
        local qmarkWindow = SmartAI.QMARK_WINDOW or 1800
        if AIQ then
            for canon, row in pairs(BUILDLAW) do
                if not buildLawMissing(cur, row) then
                    local ok, q = pcall(AIQ, aiHouse, canon)
                    if ok and q == true then
                        if not qmarks[canon] then
                            dlog("QUEUE_GRAND", frame, string.format(
                                "house=%s type=%s chain=satisfied",
                                tostring(aiHouse:GetName()),
                                tostring(canon)))
                        end
                        qmarks[canon] = frame -- refresh while queued
                    end
                end
            end
        end
        -- Expire stale marks: a mark outlives queue->completion lag but
        -- never a post-raze rebuild minutes later.
        for canon, mf in pairs(qmarks) do
            if frame - (mf or 0) > qmarkWindow then
                qmarks[canon] = nil
            end
        end
        if frame >= grace then
        for _, b in ipairs(buildings) do
            if b.oh == aiHouse then
                local row, canon = buildLawRowKey(b.t)
                if row then
                    if birthScan[b.id] == nil then
                        birthScan[b.id] = scanCounter
                        -- Birth-latch: born satisfied OR born under a
                        -- fresh mark (queue-completion) = legal forever.
                        -- A standing legal building is never re-examined
                        -- when its mark later expires.
                        local bornMissing =
                            buildLawMissing(cur, row) ~= nil
                        local mf = qmarks[canon]
                        local markedFresh =
                            mf and (frame - mf <= qmarkWindow)
                        birthViol[b.id] = bornMissing and not markedFresh
                    end
                    local missing = buildLawMissing(cur, row)
                    if missing and (birthScan[b.id] or 0) > 1
                        and birthViol[b.id] then
                    -- Sell budget: an AI stuck re-cheating one type is
                    -- taxed SELL_CAP times per match, then left standing
                    -- (log-and-leave) so enforcement cannot brick the AI.
                    local cap = SmartAI.BUILDLAW_SELL_CAP or 3
                    local sc = sellCounts[aiHouse]
                    if not sc then
                        sc = {}
                        sellCounts[aiHouse] = sc
                    end
                    local n = sc[canon] or 0
                    if n >= cap then
                        local gu = gaveUp[aiHouse]
                        if not gu then
                            gu = {}
                            gaveUp[aiHouse] = gu
                        end
                        if not gu[canon] then
                            gu[canon] = true
                            dlog("BUILDLAW_GAVE_UP", frame, string.format(
                                "house=%s type=%s sells=%d cap=%d",
                                tostring(aiHouse:GetName()),
                                tostring(canon), n, cap))
                            local alert = string.format(
                                "[AI Commander - %s] Leaving illegal %s "
                                .. "standing (%d sells).",
                                tostring(aiHouse:GetName()),
                                tostring(b.t), n)
                            Engine.PrintMessage(alert)
                            print("[LuaAPI] " .. alert)
                        end
                    else
                    local okC0, c0 = pcall(aiHouse.GetCredits, aiHouse)
                    local okS, sold = pcall(b.u.Sell, b.u)
                    if okS and sold == true then
                        sc[canon] = n + 1
                        local refund = 0
                        local okC1, c1 = pcall(aiHouse.GetCredits, aiHouse)
                        if okC0 and okC1 and type(c0) == "number"
                            and type(c1) == "number" and c1 > c0 then
                            refund = c1 - c0
                            pcall(aiHouse.AddCredits, aiHouse, c0 - c1)
                        end
                        dlog("BUILDLAW_SELL", frame, string.format(
                            "house=%s sold=%s type=%s missing=%s refund=%d",
                            tostring(aiHouse:GetName()), tostring(b.id),
                            tostring(b.t), tostring(missing), refund))
                        local alert = string.format(
                            "[AI Commander - %s] Illegal %s sold (no %s).",
                            tostring(aiHouse:GetName()), tostring(b.t),
                            tostring(missing))
                        Engine.PrintMessage(alert)
                        print("[LuaAPI] " .. alert)
                    end
                    end -- budget: sell vs leave
                    end -- missing entry: violation confirmed
                end
            end
        end
        end -- grace window
        ::next_buildlaw::
    end

    -- MCVLAW enforcement (units, never-had rule over WF+depot).
    -- Records every own building type first (same-scan unlock
    -- legalizes same-scan MCV), then destroys systematic MCVs whose
    -- whole chain was never seen. No arbiter claims: destruction is
    -- terminal, there is no order to conflict over.
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        local dep = seenBTypes[aiHouse]
        if not dep then
            dep = {}
            seenBTypes[aiHouse] = dep
        end
        for _, b in ipairs(buildings) do
            if b.oh == aiHouse and b.t ~= "" then
                dep[b.t] = true
            end
        end
        if surrendered[aiHouse] then goto next_mcv end
        if not P.buildlaw then goto next_mcv end
        local grace = SmartAI.BUILDLAW_GRACE or 1800
        if frame >= grace then
        for _, e in ipairs(units) do
            if e.oh == aiHouse and e.k == "unit" and e.hasPos then
                local row, canon = mcvLawRow(e.t)
                if row then
                    -- Deployed MCVs are bases, never touched (fail-open
                    -- toward enforcement on bindings without IsDeployed).
                    local okD, isDep = pcall(e.u.IsDeployed, e.u)
                    if not (okD and isDep == true) then
                        if birthScan[e.id] == nil then
                            birthScan[e.id] = scanCounter
                        end
                        local missing = buildLawMissing(dep, row)
                        if missing and (birthScan[e.id] or 0) > 1 then
                            local cap = SmartAI.BUILDLAW_SELL_CAP or 3
                            local sc = sellCounts[aiHouse]
                            if not sc then
                                sc = {}
                                sellCounts[aiHouse] = sc
                            end
                            local n = sc[canon] or 0
                            if n >= cap then
                                local gu = gaveUp[aiHouse]
                                if not gu then
                                    gu = {}
                                    gaveUp[aiHouse] = gu
                                end
                                if not gu[canon] then
                                    gu[canon] = true
                                    dlog("MCVLAW_GAVE_UP", frame,
                                        string.format(
                                            "house=%s type=%s destroys=%d cap=%d",
                                            tostring(aiHouse:GetName()),
                                            tostring(canon), n, cap))
                                end
                            else
                                if orderDestroy(e, 100000) then
                                    sc[canon] = n + 1
                                    dlog("MCVLAW_DESTROY", frame,
                                        string.format(
                                            "house=%s destroyed=%s type=%s "
                                            .. "missing=%s",
                                            tostring(aiHouse:GetName()),
                                            tostring(e.id), tostring(e.t),
                                            tostring(missing)))
                                    local alert = string.format(
                                        "[AI Commander - %s] Illegal %s "
                                        .. "destroyed (no %s).",
                                        tostring(aiHouse:GetName()),
                                        tostring(e.t), tostring(missing))
                                    Engine.PrintMessage(alert)
                                    print("[LuaAPI] " .. alert)
                                end
                            end
                        end
                    end
                end
            end
        end
        end -- grace window
        ::next_mcv::
    end

    -- OFFICER (units): maneuvers, pullbacks, observation. Never touches base.
    -- Capture-aware valuables guard (see header block). Per AI house:
    -- valuable unit + nearby observable capturer + lone exposure
    -- -> pull back toward the own group (MoveTo only, once per
    -- transition + periodic refresh). Engaged units are never yanked.
    -- Owner flips are logged as observations (possible vanilla
    -- capture/mind-control); they drive no decisions.
    local seenNow = {}
    for _, e in ipairs(units) do
        seenNow[e.id] = true
        if e.on then
            local prev = seenOwner[e.id]
            if prev and prev ~= e.on then
                local note = string.format(
                    "[AI Commander] Ownership change observed: %s#%s %s -> %s (possible vanilla capture/mind-control)",
                    tostring(e.t), tostring(e.id),
                    tostring(prev), tostring(e.on))
                Engine.PrintMessage(note)
                print("[LuaAPI] " .. note)
            end
            seenOwner[e.id] = e.on
        end
    end
    for _, e in ipairs(buildings) do
        seenNow[e.id] = true
    end
    for id in pairs(seenOwner) do
        if not seenNow[id] then seenOwner[id] = nil end
    end
    for id in pairs(guardState) do
        if not seenNow[id] then guardState[id] = nil end
    end

    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if surrendered[aiHouse] then goto next_guard end -- Phase 1: silence
        -- Own mobiles, ID-ordered (deterministic centroid). The centroid is
        -- combat-only: harvesters/MCVs/artillery staging elsewhere must not
        -- drag the "own group" anchor (old code averaged every mobile).
        local tagged = {}
        for _, e in ipairs(units) do
            if e.oh == aiHouse and e.hasPos then
                tagged[#tagged + 1] = e
            end
        end
        local cx, cy, n = 0, 0, 0
        for _, e in ipairs(tagged) do
            if not HARVESTER_TYPES[e.t] and not SmartAI._NAVAL_TYPES[e.t] and not MCV_TYPES[e.t]
                and not ARTILLERY_TYPES[e.t] then
                cx, cy, n = cx + e.x, cy + e.y, n + 1
            end
        end
        if P.guard and n > 0 then
            cx, cy = cx / n, cy / n
            for _, e in ipairs(tagged) do
                if VALUABLE_TYPES[e.t] and e.idle then
                    -- Nearest observable hostile capturer.
                    local nearest = nil
                    for _, v in ipairs(units) do
                        if v.id ~= e.id and CAPTURE_THREATS[v.t] then
                            if v.oh and v.oh ~= aiHouse and not allied(aiHouse, v.oh)
                                and v.hasPos then
                                local d2 = dist2(e.x, e.y, v.x, v.y)
                                if not nearest or d2 < nearest then
                                    nearest = d2
                                end
                            end
                        end
                    end
                    local exposed = e.hasPos and
                        (dist2(e.x, e.y, cx, cy) > HOLD_RADIUS * HOLD_RADIUS)
                    local nearestCells = nearest and math.sqrt(nearest) or nil
                    local st = guardState[e.id]
                    if nearestCells and nearestCells <= THREAT_RADIUS and exposed then
                        if not st or not st.threatened
                            or (frame - (st.orderedFrame or 0) >= REORDER_EVERY) then
                            if tryClaim(e.id, "GUARD")
                                and orderMove(e, math.floor(cx + 0.5), math.floor(cy + 0.5)) then
                                diagOrder(frame, "GUARD_PULLBACK", e, "MoveTo",
                                    string.format("dest=%d,%d threat=%.1f",
                                        math.floor(cx + 0.5), math.floor(cy + 0.5),
                                        nearestCells or -1))
                                guardState[e.id] = { threatened = true, orderedFrame = frame }
                                local alert = string.format(
                                    "[AI Commander - %s] %s#%s capture risk (threat %.1f cells): pulling back to group!",
                                    tostring(aiHouse:GetName()), tostring(e.t),
                                    tostring(e.id), nearestCells)
                                Engine.PrintMessage(alert)
                                print("[LuaAPI] " .. alert)
                            end
                        end
                    elseif st and st.threatened then
                        guardState[e.id] = nil
                    end
                end
            end
        end
        ::next_guard::
    end

    -- C4 PRESET/LAYER DIAGNOSTIC (DIAGNOSTIC ONLY). Emitted ABOVE the
    -- `if P.defense` gate and above the per-house `not P.intruderR` gate on
    -- purpose. The C4DIAG funnel below sits INSIDE those gates, so it can
    -- never report the case where the layer is switched off -- which is
    -- exactly the case a live 23 400-frame match hit (C4DIAG=0, no
    -- DEFENSE_SEV, no POINT_DEFENSE, player standing on the AI base).
    -- This line reports, per house: the global preset, the per-house
    -- preset, the raw engine difficulty, whether intruderR exists, and the
    -- resulting layer state, so a disabled layer is visible instead of
    -- silent. Bounded to one line per house per SMARTAI_CENSUS_EVERY.
    if (frame % SMARTAI_CENSUS_EVERY) < tickScanEvery() then
        local outerName = c4PresetName(P)
        for _, aiHouse in ipairs(aiHouses) do
            local ph = paramsFor(aiHouse)
            local innerName = c4PresetName(ph)
            local isSurr = surrendered[aiHouse] ~= nil
            local state
            if not ph.defense then state = "OFF_NO_DEFENSE"
            elseif not ph.intruderR then state = "OFF_NO_INTRUDER_R"
            elseif isSurr then state = "OFF_SURRENDERED"
            else state = "ON" end
            -- QUIET (KEEP/QUIET/CUT): constant all match except on
            -- surrender/preset flip; on-change + heartbeat.
            dlogChange("C4PRESET", frame, aiHouse:GetName(), string.format(
                "aiHouses=%d house=%s outer=%s preset=%s difficulty=%s R=%s "
                    .. "def=%s r=%s surr=%s state=%s diverge=%s funnel=%s",
                #aiHouses, tostring(aiHouse:GetName()), outerName, innerName,
                c4RawDifficulty(aiHouse),
                ph.intruderR and tostring(ph.intruderR) or "nil",
                tostring(ph.defense == true),
                tostring(ph.intruderR ~= nil),
                tostring(isSurr),
                state, tostring(innerName ~= outerName),
                tostring(state == "ON")))
        end
    end

    -- POINT DEFENSE (per AI house, runs FIRST so home defense outranks
    -- escort drafting): intruders are hostile ground mobiles inside
    -- intruderR of any own building. Tier 1 assigns idle defenders real
    -- Attack orders (transition-only + refresh cap). Tier 2 (march recall)
    -- pulls marching ground units home once the intrusion is CONFIRMED over
    -- consecutive scans; fighting units (IsAttacking) are never yanked,
    -- unknown attack state means skip. Defender bookkeeping feeds
    -- isOfficerAssigned, so escort and rally below stand off defenders.
    do -- per-house gate inside (no global P.defense gate)
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if not P.defense or not P.intruderR then goto next_defense end
        if surrendered[aiHouse] then goto next_defense end -- Phase 1: silence
        local aiName = aiHouse:GetName()
        local home = {}
        for _, b in ipairs(buildings) do
            if b.oh == aiHouse and b.hasPos then home[#home + 1] = b end
        end
        -- C4 detector diagnostic (throttled, DIAGNOSTIC ONLY). Deliberately
        -- placed BEFORE the `#home > 0` gate: a house with no own buildings
        -- skips detection entirely and also yields zero intruders, and that
        -- cause must be distinguishable from a filter or distance failure.
        local c4diag = (frame % SMARTAI_CENSUS_EVERY) < P.scan
        local c4d
        if c4diag then c4d = c4diagScan(units, home, aiHouse, P, allied) end
        if #home > 0 then
            local bx, by = 0, 0
            for _, b in ipairs(home) do bx, by = bx + b.x, by + b.y end
            bx, by = bx / #home, by / #home

            local intruders = {}
            for _, u in ipairs(units) do
                if u.oh and u.oh ~= aiHouse and not allied(aiHouse, u.oh)
                    and not util.is_neutral_house(u.oh)
                    and not util.CIVIL_TYPES[u.t]
                    and not typeIn(SmartAI._NAVAL_TYPES, u.t)
                    and DEFENSE_KINDS[u.k] and u.hasPos then
                    for _, b in ipairs(home) do
                        local lim2 = P.intruderR * P.intruderR
                        if typeIn(SmartAI._SW_TYPES, b.t) then lim2 = lim2 * 2.25 end
                        if dist2(u.x, u.y, b.x, b.y) <= lim2 then
                            intruders[#intruders + 1] = u
                            break
                        end
                    end
                end
            end
            -- Threat order (live-proven need: a lone defender must take
            -- the Mammoth, not the GI): suicide units first (DTRUCK
            -- one-shots buildings — threat != price), then vehicles before
            -- infantry, then pricey before cheap, then id ascending
            -- (deterministic).
            local function intruderRank(e)
                if SUICIDE_TYPES[e.t] then return -1 end
                if e.k == "unit" then return 0 end
                if e.k == "infantry" then return 1 end
                return 2
            end
            table.sort(intruders, function(a, b)
                local ra, rb = intruderRank(a), intruderRank(b)
                if ra ~= rb then return ra < rb end
                if a.cost ~= b.cost then return a.cost > b.cost end
                return a.id < b.id
            end)

            -- Hysteresis counters for the march recall.
            local seen = intruderSeen[aiHouse] or {}
            local cur = {}
            for _, it in ipairs(intruders) do
                local prev = seen[it.id]
                cur[it.id] = {
                    n = (prev and prev.n or 0) + 1,
                    lastFrame = frame,
                }
            end
            intruderSeen[aiHouse] = cur
            if #intruders > 0 then
                lastThreatFrame[aiHouse] = frame -- M2-C3 quiet gate input
            end
            -- C4 diagnostic (CASE D probe): the aggregate every downstream
            -- stage consumes, captured as formed and BEFORE severity reads
            -- #intruders. distPass in the mirror must equal this value; a
            -- mismatch means mirror and detector have diverged.
            if c4diag then c4d.intr = #intruders end
            -- M2-C4 SEVERITY: score the intrusion, allocate by level.
            -- LOW (scout): 1 defender per intruder + keep the last idle
            -- tank in reserve. NORMAL: defendersN as before. HIGH (push):
            -- defendersN+1 per intruder + 1.5x assign radius. Recomputed
            -- every tick from live intruders (re-evaluate by construction);
            -- level line logged on change only.
            local sevScore = 0.0
            for _, it in ipairs(intruders) do
                sevScore = sevScore + intruderSev(it)
                -- SW guard priority: a threat inside the widened SW radius
                -- escalates the whole response one notch sooner.
                for _, b in ipairs(home) do
                    if typeIn(SmartAI._SW_TYPES, b.t)
                        and dist2(it.x, it.y, b.x, b.y) <= P.intruderR * P.intruderR * 2.25 then
                        sevScore = sevScore + 2.5
                        break
                    end
                end
            end
            local sevLevel = "NORMAL"
            if sevScore < SEV_LOW_BELOW then sevLevel = "LOW"
            elseif sevScore >= SEV_HIGH_FROM then sevLevel = "HIGH" end
            if #intruders == 0 then sevLevel = "NONE" end
            if defSevLevel[aiHouse] ~= sevLevel then
                defSevLevel[aiHouse] = sevLevel
                if sevLevel ~= "NONE" then
                    dlog("DEFENSE_SEV", frame, string.format(
                        "house=%s level=%s score=%.1f intruders=%d",
                        tostring(aiName), sevLevel, sevScore, #intruders))
                end
            end
            local sevN = P.defendersN
            local sevAssignR = P.assignR
            if sevLevel == "LOW" then sevN = 1
            elseif sevLevel == "HIGH" then
                sevN = P.defendersN + 1
                sevAssignR = P.assignR * 1.5
            end

            -- === DIAGNOSTIC ONLY: Act-side candidate selection ============
            -- Answers "intruders > 0 but POINT_DEFENSE = 0" by naming the
            -- exact gate that dropped each own unit. Pure reads: no claim,
            -- no order, no write to defenseState / dEff / intruderSeen /
            -- C2 state / candidate order. Runs only on a census frame.
            --
            -- Instrumenting the EXISTING scan rather than adding a second
            -- population scan: the verdict below re-evaluates the very same
            -- predicate, in the same order, over the same `units` list.
            --
            -- COUNTING SEMANTICS (deliberate, and the reason this is not a
            -- naive mirror of Tier 1): Tier 1 re-evaluates every own unit once
            -- PER INTRUDER, so a naive tally would report eligible=3 for one
            -- defender standing near three intruders. Here each unit is
            -- tallied exactly ONCE, at the furthest gate it reached for AT
            -- LEAST ONE current intruder, which keeps the funnel strictly
            -- monotonic (ownTotal -> ownIdle -> officer -> kind -> nonGround
            -- -> eligible -> inAssignR). Consequence: ownEligible is a LOWER
            -- BOUND on Act's effective pool, because a unit blocked for
            -- intruder A but free for intruder B is credited to B's verdict
            -- only. This mirrors the architecture rather than correcting it.
            --
            -- `takenDef` is intentionally NOT a gate here: it is transient
            -- per-pass bookkeeping for units already drafted in this sweep,
            -- not a property of the unit.
            if c4diag and c4d and #intruders > 0 then
                local a = c4d.act
                a.ran = true
                for _, u in ipairs(units) do
                    if u.oh == aiHouse then
                        a.ownTotal = a.ownTotal + 1
                        if u.idle then
                            a.ownIdle = a.ownIdle + 1
                            -- Verdict rank, furthest reached across all
                            -- current intruders: 1 officer, 2 kind, 3 nonGround,
                            -- 4 no position, 5 eligible-out-of-radius,
                            -- 6 eligible-in-radius.
                            local rank, why = 0, nil
                            -- Hoisted: isOfficerAssigned does not depend on
                            -- the intruder, and holdingIt is only consulted
                            -- when the unit is actually held.
                            local held = isOfficerAssigned(u.id)
                            for _, it in ipairs(intruders) do
                                local v, vwhy
                                if held then
                                    local ds0 = defenseState[u.id]
                                    local holdingIt = ds0 and ds0.targetId == it.id
                                        and frame - (ds0.orderedFrame or 0) < P.defenseEvery
                                    if not holdingIt then
                                        v, vwhy = 1, "OFFICER"
                                    end
                                end
                                if not v then
                                    local airJob = isAirThreat(it)
                                    -- Production kind predicate, unchanged.
                                    local kindOk = (u.k == "unit" and not AIR_RAIDERS[u.t])
                                        or (airJob and u.k == "infantry" and AA_TYPES[u.t])
                                    if not kindOk then
                                        if u.k == "infantry" then
                                            v, vwhy = 2, "INF"
                                        elseif u.k == "aircraft" then
                                            v, vwhy = 2, "AIR"
                                        elseif AIR_RAIDERS[u.t] then
                                            v, vwhy = 2, "AIRRAID"
                                        else
                                            v, vwhy = 2, "OTHER"
                                        end
                                    elseif HARVESTER_TYPES[u.t] then
                                        v, vwhy = 3, "HARV"
                                    elseif MCV_TYPES[u.t] then
                                        v, vwhy = 3, "MCV"
                                    elseif ARTILLERY_TYPES[u.t] then
                                        v, vwhy = 3, "ART"
                                    elseif not u.hasPos then
                                        v, vwhy = 4, "NOPOS"
                                    elseif dist2(u.x, u.y, it.x, it.y)
                                        <= sevAssignR * sevAssignR then
                                        v, vwhy = 6, "RADIUS"
                                    else
                                        v, vwhy = 5, "OUT_OF_RADIUS"
                                    end
                                end
                                if v and v > rank then rank, why = v, vwhy end
                            end
                            if rank == 1 then
                                a.ownOfficerHeld = a.ownOfficerHeld + 1
                            elseif rank == 2 then
                                a.ownKindRejected = a.ownKindRejected + 1
                                a.actKindRej[why] = (a.actKindRej[why] or 0) + 1
                            elseif rank == 3 then
                                a.ownNonGround = a.ownNonGround + 1
                                a.actNonGroundRej[why] = (a.actNonGroundRej[why] or 0) + 1
                            elseif rank == 4 then
                                a.ownNoPos = a.ownNoPos + 1
                            else
                                a.ownEligible = a.ownEligible + 1
                                if rank == 6 then a.inAssignR = a.inAssignR + 1 end
                            end
                        end
                    end
                end
            end

            -- === M2-C4 ADAPT: Act -> Observe result -> Adapt =============
            -- Act (above): Tier 1 drafted sevN idle defenders onto intruders.
            -- Observe (end of Update): each finished assignment was resolved
            -- into a win or a loss for this house (dEff).
            -- Adapt (here): the defence is MEASURABLY losing its exchanges,
            -- so the response changes class -- instead of one more idle
            -- defender (there are none: measured poolIdle=0), commit the
            -- marching units that vanilla left heading somewhere else.
            --
            -- Claims as "MARCH": the documented arbiter order already folds
            -- MARCH into the DEFENSE tier (GUARD > DEFENSE(+MARCH) > ...),
            -- so this needs no priority change and correctly loses to GUARD.
            -- NOTE: `and` binds looser than `>=` in Lua, so `eff and
            -- eff.streak >= N` would parse as `(eff and eff.streak) >= N`
            -- and throw "attempt to compare nil with number" on the very
            -- first scan, before any episode has resolved. Read the streak
            -- into a local first.
            local eff = dEff[aiHouse]
            local streak = (eff and eff.streak) or 0
            if eff and #intruders > 0 and streak >= ADAPT_STREAK_TRIGGER
                and frame >= (eff.adaptUntil or 0) then
                eff.adaptUntil = frame + P.defenseEvery
                local poolFar, poolBusy, poolTaken, poolOfficer = 0, 0, 0, 0
                for _, u in ipairs(units) do
                    if u.oh == aiHouse and u.k == "unit" and u.hasPos
                        and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t] and not MCV_TYPES[u.t]
                        and not ARTILLERY_TYPES[u.t] then
                        if dist2(u.x, u.y, bx, by) > ADAPT_PULL_MIN_DIST * ADAPT_PULL_MIN_DIST then
                            poolFar = poolFar + 1
                            if not u.idle and u.attacking == false then
                                poolBusy = poolBusy + 1
                                if isOfficerAssigned(u.id) then
                                    poolOfficer = poolOfficer + 1
                                elseif tryClaim(u.id, "MARCH")
                                    and orderMove(u, math.floor(bx + 0.5), math.floor(by + 0.5)) then
                                    poolTaken = poolTaken + 1
                                    eff.pulled = (eff.pulled or 0) + 1
                                    diagOrder(frame, "ADAPT_RECALL", u, "MoveTo",
                                        string.format("reason=DEFENSE_LOSING streak=%d "
                                            .. "w=%d l=%d dest=%d,%d",
                                            eff.streak, eff.w, eff.l,
                                            math.floor(bx + 0.5), math.floor(by + 0.5)))
                                end
                            end
                        end
                    end
                end
                if poolTaken > 0 then
                    dEffStats.pulls = dEffStats.pulls + poolTaken
                else
                    dEffStats.denied = dEffStats.denied + 1
                end
                -- Success is an EVENT, not a state: never throttled, so a
                -- grep for this tag cannot conclude the adaptation is dead
                -- (the RALLYDIAG lesson).
                dlog("ADAPT", frame, string.format(
                    "house=%s streak=%d w=%d l=%d intruders=%d sev=%s "
                        .. "poolFar=%d poolBusy=%d poolOfficer=%d pulled=%d",
                    tostring(aiName), eff.streak, eff.w, eff.l, #intruders,
                    tostring(sevLevel), poolFar, poolBusy, poolOfficer, poolTaken))
            end

            -- === M2-C4 RECOVERY: the response to the FIRST loss ============
            -- Proven live 2026-09-26: the adaptation ladder could not
            -- bootstrap. The reason was an INVERSION OF PREREQUISITES, not a
            -- threshold that was merely too high:
            --     to LOSE     -> 1 idle ground defender + 1 contact
            --     to ADAPT    -> streak 2, i.e. 2 contacts, i.e. 2 idle
            --                     ground defenders over time, PLUS a distant
            --                     ground reserve
            -- Recovery therefore demanded strictly MORE than the failure it
            -- was recovering from. A house that lost one exchange and then
            -- lost its mobility could never leave streak=1.
            --
            -- This block removes the inversion: ONE measured loss is enough to
            -- get a response. It is NOT the ADAPT block with a lower
            -- threshold -- the two are separate responses with separate
            -- populations, radii, limits and cooldowns:
            --
            --   RECOVERY  streak >= 1, near reserve, <= assignR, max 1 unit,
            --             no `confirmed` requirement, cooldown defenseEvery
            --   ADAPT     streak >= ADAPT_STREAK_TRIGGER (unchanged 2), FAR
            --             reserve, > ADAPT_PULL_MIN_DIST, no count limit
            --
            -- The two responses partition on the streak, and the partition is
            -- on the STREAK BAND, not on "did ADAPT happen to run this tick".
            -- An earlier revision guarded with `not adaptFired`; that is wrong,
            -- and live in this harness: ADAPT and RECOVERY latch on SEPARATE
            -- cooldowns, so at streak 3 there are windows where ADAPT is
            -- cooling down and RECOVERY is not. RECOVERY then hijacked an
            -- escalated state and pulled a unit ADAPT deliberately leaves
            -- alone -- which broke the T59 25-cell-floor contract. With the
            -- band guard, streak >= ADAPT_STREAK_TRIGGER belongs to ADAPT
            -- unconditionally and the latches can never overlap.
            --
            -- Population: NOT idle and NOT attacking -- the units Act
            -- structurally cannot use, which is why no new ground defender
            -- appeared after the loss. Idle units are Act's business; a WIN
            -- resets the streak and stops the response on its own.
            --
            -- Radius uses P.assignR, not the severity-scaled sevAssignR, so the
            -- bound is stable regardless of the current threat level.
            --
            -- Anti-churn: the existing defenseEvery cadence plus the existing
            -- per-unit redirectEvery window through recallState -- the same
            -- mechanism Tier 2 MARCH_RECALL uses. No new lease system.
            --
            -- Claim "MARCH" reuses the documented tier
            -- (GUARD > DEFENSE(+MARCH) > ESCORT > GARRISON > RALLY > RECALL >
            -- RAID); no new priority tier, and a contested unit is resolved by
            -- the existing C2 claim, not by any logic here.
            if eff and #intruders > 0 and streak >= 1
                and streak < ADAPT_STREAK_TRIGGER
                and frame >= (eff.recoveryUntil or 0) then
                eff.recoveryUntil = frame + P.defenseEvery
                local recR2 = P.assignR * P.assignR
                local cands = {}
                local poolNear, poolBusy, poolOfficer, poolRecent = 0, 0, 0, 0
                for _, u in ipairs(units) do
                    if u.oh == aiHouse and u.k == "unit" and u.hasPos
                        and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t] and not MCV_TYPES[u.t]
                        and not ARTILLERY_TYPES[u.t] then
                        local d2 = dist2(u.x, u.y, bx, by)
                        if d2 <= recR2 then
                            poolNear = poolNear + 1
                            if not u.idle and u.attacking == false then
                                poolBusy = poolBusy + 1
                                local rs = recallState[u.id]
                                if isOfficerAssigned(u.id) then
                                    poolOfficer = poolOfficer + 1
                                elseif rs and frame - (rs.orderedFrame or 0) < P.redirectEvery then
                                    poolRecent = poolRecent + 1
                                else
                                    cands[#cands + 1] = { u = u, d2 = d2 }
                                end
                            end
                        end
                    end
                end
                -- Nearest first, id ascending on a tie: deterministic, so the
                -- reported unit is reproducible.
                table.sort(cands, function(a, b)
                    if a.d2 ~= b.d2 then return a.d2 < b.d2 end
                    return a.u.id < b.u.id
                end)
                local claimed, ordered = 0, 0
                local firstUnit, firstDist = nil, nil
                -- Single source of truth for the claim site: the same value is
                -- passed to tryClaim AND reported by the event, so the log
                -- cannot claim a tier the order did not actually use.
                local recClaim = "MARCH"
                for i = 1, math.min(RECOVERY_MAX_UNITS, #cands) do
                    local c = cands[i]
                    if tryClaim(c.u.id, recClaim) then
                        claimed = claimed + 1
                        if orderMove(c.u, math.floor(bx + 0.5), math.floor(by + 0.5)) then
                            ordered = ordered + 1
                            recallState[c.u.id] = { orderedFrame = frame }
                            if not firstUnit then firstUnit, firstDist = c.u, c.d2 end
                        end
                    end
                end
                if ordered > 0 then
                    dEffStats.recovery = dEffStats.recovery + ordered
                end
                -- QUIET (KEEP/QUIET/CUT): empty repeats collapse to
                -- on-change + heartbeat; a response that claimed or
                -- ordered is an event and always logs (force).
                local recMsg = string.format(
                    "house=%s streak=%d w=%d l=%d intruders=%d sev=%s "
                        .. "unit=%s type=%s dist=%d anchor=%d,%d "
                        .. "poolNear=%d poolBusy=%d poolOfficer=%d poolRecent=%d "
                        .. "claim=%s claimed=%s ordered=%s orderedUnits=%d",
                    tostring(aiName), eff.streak, eff.w, eff.l, #intruders,
                    tostring(sevLevel),
                    firstUnit and tostring(firstUnit.id) or "-",
                    firstUnit and tostring(firstUnit.t) or "-",
                    firstDist and math.floor(math.sqrt(firstDist) + 0.5) or -1,
                    math.floor(bx + 0.5), math.floor(by + 0.5),
                    poolNear, poolBusy, poolOfficer, poolRecent,
                    tostring(recClaim), tostring(claimed > 0),
                    tostring(ordered > 0), ordered)
                dlogChange("RECOVERY", frame, aiName, recMsg, nil,
                    claimed > 0 or ordered > 0)
            end
            eff = nil
            local confirmed = false
            for _, c in pairs(cur) do
                if c.n >= P.confirmN then confirmed = true; break end
            end

            -- Tier 1: idle defenders -> Attack (nearest first, sevN per
            -- intruder). Holders keep their slots first (deterministic
            -- exact cap); newcomers fill the rest. Units holding THIS
            -- target pass the assigned filter (they are on this job, not
            -- busy elsewhere) — other role memories still exclude.
            local takenDef = {}
            for _, it in ipairs(intruders) do
                local airJob = isAirThreat(it)
                local cands = {}
                for _, u in ipairs(units) do
                    local ds0 = defenseState[u.id]
                    local holdingIt = ds0 and ds0.targetId == it.id
                        and frame - (ds0.orderedFrame or 0) < P.defenseEvery
                    -- Infantry drafts ONLY as AA vs air (FLAKT); all other
                    -- infantry stays out of the vehicle pool as before.
                    -- Bombers (ZEP/KIROV) never intercept: they are strike
                    -- assets, and ordering a Kirov onto a tank wastes it
                    -- (proven live: POINT_DEFENSE ZEP->HTNK while the base
                    -- waited). Jets (aircraft kind) were never eligible.
                    local kindOk = (u.k == "unit" and not AIR_RAIDERS[u.t])
                        or (airJob and u.k == "infantry" and AA_TYPES[u.t])
                    local ewRec = SmartAI._earlyWarnHeld
                        and SmartAI._earlyWarnHeld[u.id]
                    local ewHeld = ewRec ~= nil
                    local ewOrderedNow = type(ewRec) == "table"
                        and ewRec.orderedFrame == frame
                    if u.oh == aiHouse and not ewOrderedNow
                        and (u.idle or (not u.idle and u.attacking == false))
                        and (not isOfficerAssigned(u.id) or holdingIt or ewHeld)
                        and not takenDef[u.id] and kindOk
                        and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t] and not MCV_TYPES[u.t]
                        and not ARTILLERY_TYPES[u.t] and not HERO_TYPES[u.t]
                        and u.hasPos then
                        local d2 = dist2(u.x, u.y, it.x, it.y)
                        if d2 <= sevAssignR * sevAssignR then
                            cands[#cands + 1] = { u = u, d2 = d2 }
                        end
                    end
                end
                table.sort(cands, function(a, b)
                    if airJob then
                        -- AA guns first vs air (a Rhino cannot hit a Kirov);
                        -- no-AA fallback keeps the old nearest order.
                        local aa, ab = AA_TYPES[a.u.t], AA_TYPES[b.u.t]
                        if (aa and true or false) ~= (ab and true or false) then
                            return (aa and true or false)
                        end
                    end
                    local ia = a.u.idle == true
                    local ib = b.u.idle == true
                    if ia ~= ib then return ia end
                    if a.d2 ~= b.d2 then return a.d2 < b.d2 end
                    return a.u.id < b.u.id
                end)
                local assigned = 0
                local newAssigned = 0
                for _, c in ipairs(cands) do
                    local ds = defenseState[c.u.id]
                    if ds and ds.targetId == it.id
                        and frame - (ds.orderedFrame or 0) < P.defenseEvery then
                        takenDef[c.u.id] = true -- holding: no re-issue
                        assigned = assigned + 1 -- holder covers the slot
                    end
                end
                for _, c in ipairs(cands) do
                    if not takenDef[c.u.id] and assigned < sevN then
                        -- DIAGNOSTIC: reuse the REAL results of the calls that
                        -- were going to happen anyway. tryClaim/orderAttack
                        -- are never invoked a second time just to measure, and
                        -- the short-circuit is preserved: orderAttack runs
                        -- only when the claim succeeded, exactly as
                        -- `tryClaim(...) and orderAttack(...)` did, so an
                        -- orderFail is only ever counted for an order that was
                        -- actually attempted.
                        local claimed = tryClaim(c.u.id, "DEFENSE")
                        local ordered = claimed and orderAttack(c.u, it.u)
                        if c4diag and c4d then
                            local a2 = c4d.act
                            if not claimed then
                                if not a2.claimIds[c.u.id] then
                                    a2.claimIds[c.u.id] = true
                                    a2.claimDenied = a2.claimDenied + 1
                                end
                            elseif not ordered then
                                if not a2.orderIds[c.u.id] then
                                    a2.orderIds[c.u.id] = true
                                    a2.orderFail = a2.orderFail + 1
                                end
                            end
                        end
                        if claimed and ordered then
                                    if SmartAI._earlyWarnHeld then
                                        SmartAI._earlyWarnHeld[c.u.id] = nil
                                    end
                                    defenseState[c.u.id] = {
                                        targetId = it.id, orderedFrame = frame,
                                        -- M2-C4: the owning house, so the
                                        -- end-of-Update episode resolution
                                        -- can credit the win/loss to the
                                        -- right ledger.
                                        house = aiHouse,
                                    }
                                    -- Phase 1 (exclusive ownership): the
                                    -- SetTarget hook vetoes foreign re-tasks
                                    -- of this unit while leased. Nil-guarded:
                                    -- harnesses and hook-inactive builds run
                                    -- unleashed (pure vanilla + readback).
                                    if TargetLease then
                                        TargetLease.Acquire(c.u.u, it.u)
                                    end
                            takenDef[c.u.id] = true
                            assigned = assigned + 1
                            newAssigned = newAssigned + 1
                            diagOrder(frame, "POINT_DEFENSE", c.u, "Attack",
                                string.format("target=%s type=%s", tostring(it.id), tostring(it.t)))
                            local actual = readbackTargetId(c.u.u)
                            dlog("READBACK", frame, string.format(
                                "unit=%s expected_target=%s actual_target=%s match=%s",
                                tostring(c.u.id), tostring(it.id), tostring(actual),
                                tostring(actual == it.id)))
                            if actual ~= nil and actual ~= it.id then
                                dlog("READBACK_MISMATCH", frame, string.format(
                                    "unit=%s expected_target=%s actual_target=%s",
                                    tostring(c.u.id), tostring(it.id), tostring(actual)))
                                divLogged[c.u.id] = actual
                            end
                        end
                    end
                end
                if newAssigned > 0 then
                    local alert = string.format(
                        "[AI Commander - %s] Base defense: %d defender(s) on %s#%s!",
                        tostring(aiName), newAssigned, tostring(it.t), tostring(it.id))
                    Engine.PrintMessage(alert)
                    print("[LuaAPI] " .. alert)
                end
            end

            -- Tier 2: confirmed intrusion pulls marching ground units
            -- home (0-30 cell dead zone closed when the base is threatened:
            -- any marching-not-fighting unit not already at the rally point
            -- is recalled, cooldown-limited).
            if confirmed and P.marchRecall then
                for _, u in ipairs(units) do
                    if u.oh == aiHouse and not u.idle and u.attacking == false
                        and u.k == "unit"
                        and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t] and not MCV_TYPES[u.t]
                        and not ARTILLERY_TYPES[u.t] and not AIR_RAIDERS[u.t]
                        and not isOfficerAssigned(u.id) and u.hasPos
                        and dist2(u.x, u.y, bx, by) > 18 * 18 then
                        -- Skip units closer to an active EarlyWarning flank
                        -- or a POINT_DEFENSE intruder than to the base.
                        local closerToFront = false
                        if SmartAI.EarlyWarning and SmartAI.EarlyWarning.isActive(aiHouse) then
                            local _, _, _ = nil
                            local inspEW = SmartAI.EarlyWarning.inspect()
                            local a = type(inspEW) == "table" and inspEW[aiHouse] or nil
                            if a and a.bx and a.by then
                                if dist2(u.x, u.y, a.bx, a.by) < dist2(u.x, u.y, bx, by) then
                                    closerToFront = true
                                end
                            end
                        end
                        if closerToFront then goto next_march_unit end
                        if #intruders > 0 then
                            local minIntr = nil
                            for _, it in ipairs(intruders) do
                                local d = dist2(u.x, u.y, it.x, it.y)
                                if not minIntr or d < minIntr then minIntr = d end
                            end
                            if minIntr and minIntr < dist2(u.x, u.y, bx, by) then
                                goto next_march_unit
                            end
                        end
                        local rs = recallState[u.id]
                        if not rs or frame - rs.orderedFrame >= P.redirectEvery then
                            if tryClaim(u.id, "MARCH")
                                and orderMove(u, math.floor(bx + 0.5), math.floor(by + 0.5)) then
                                recallState[u.id] = { orderedFrame = frame }
                                diagOrder(frame, "MARCH_RECALL", u, "MoveTo",
                                    string.format("reason=CONFIRMED_INTRUSION dest=%d,%d",
                                        math.floor(bx + 0.5), math.floor(by + 0.5)))
                                local alert = string.format(
                                    "[AI Commander - %s] Base under attack: recalling %s#%s home!",
                                    tostring(aiName), tostring(u.t), tostring(u.id))
                                Engine.PrintMessage(alert)
                                print("[LuaAPI] " .. alert)
                            end
                        end
                    end
                ::next_march_unit::
                end
            end

            -- Divergence watch (diagnostic only: never re-orders). For each
            -- live defender, compare the commanded target against the
            -- engine's reported target; log only on new divergence.
            -- The CTX line adds cause evidence WITHOUT new behavior:
            -- expected/actual liveness (dead expected = natural completion),
            -- actual identity, defender mission (existing GetMission), and
            -- whether SmartAI itself re-issued to this unit since.
            for did, ds in pairs(defenseState) do
                local def = findSnap(units, did)
                if def and def.oh == aiHouse then
                    local actual = readbackTargetId(def.u)
                    if actual ~= nil and actual ~= ds.targetId then
                        local expE = findSnap(units, ds.targetId)
                        if divLogged[did] ~= actual then
                            divLogged[did] = actual
                            dlog("TARGET_DIVERGENCE", frame, string.format(
                                "unit=%s commanded=%s actual=%s",
                                tostring(did), tostring(ds.targetId), tostring(actual)))
                            local actE = findSnap(units, actual)
                            local okM, mission = pcall(def.u.GetMission, def.u)
                            dlog("TARGET_DIVERGENCE_CTX", frame, string.format(
                                "unit=%s owner=%s type=%s commanded=%s expAlive=%s actual=%s actAlive=%s actType=%s actKind=%s actOwner=%s mission=%s reissue=%s",
                                tostring(did), tostring(def.on), tostring(def.t),
                                tostring(ds.targetId), tostring(expE ~= nil),
                                tostring(actual), tostring(actE ~= nil),
                                tostring(actE and actE.t), tostring(actE and actE.k),
                                tostring(actE and actE.on),
                                (okM and mission ~= nil) and tostring(mission) or "nil",
                                lastSmartAIOrder(did, ds.orderedFrame)))
                        end
                        -- Lease-lite: re-assert a live commanded target the
                        -- vanilla AI yanked (bounded), then release it.
                        -- Runs EVERY diverged scan (not just newly logged).
                        if expE and (ds.retries or 0) < LEASE_RETRIES
                            and frame - (ds.orderedFrame or 0) >= LEASE_RETRY_EVERY
                            and lastSmartAIOrder(did, ds.orderedFrame) == "none"
                            and tryClaim(did, "LEASE")
                            and orderAttack(def, expE.u) then
                            ds.orderedFrame = frame
                            ds.retries = (ds.retries or 0) + 1
                            dlog("LEASE_REASSERT", frame, string.format(
                                "unit=%s commanded=%s retry=%d",
                                tostring(did), tostring(ds.targetId), ds.retries))
                        elseif expE and (ds.retries or 0) >= LEASE_RETRIES
                            and not ds.released then
                            ds.released = true
                            dlog("LEASE_RELEASED", frame, string.format(
                                "unit=%s commanded=%s reason=RETRIES_EXHAUSTED",
                                tostring(did), tostring(ds.targetId)))
                        end
                    elseif actual == ds.targetId then
                        divLogged[did] = nil
                    end
                end
            end
        else
            intruderSeen[aiHouse] = nil
        end
        -- C4 detector diagnostic emit (DIAGNOSTIC ONLY). Single call site,
        -- after the #home branch, so NO_HOME_BUILDINGS and the ordinary
        -- funnel are reported the same way. Bounded to one line plus one
        -- sample line per house per SMARTAI_CENSUS_EVERY frames.
        if c4diag and c4d then
            -- QUIET (KEEP/QUIET/CUT): C4DIAG_SAMPLE merged into C4DIAG
            -- (user-approved CUT of the duplicate channel). Samples ride
            -- as a suffix; the on-change signal is the funnel (base)
            -- line, since samples carry positions that wiggle every gate.
            local c4base = c4diagLine(frame, aiName, c4d)
            local c4msg = c4base
            if #c4d.samples > 0 then
                c4msg = c4msg .. " samples=" .. #c4d.samples .. " | "
                    .. table.concat(c4d.samples, " | ")
            end
            dlogChange("C4DIAG", frame, aiName, c4msg, c4base)
            -- M2-C4 ADAPT: the feedback loop's own state, so Act -> Observe
            -- result -> Adapt is legible in one line: what the house has
            -- won/lost, the streak that arms the adaptation, and whether the
            -- adaptation is currently allowed to pull.
            local e3 = dEff[aiHouse]
            local st3 = (e3 and e3.streak) or 0
    dlogChange("ADAPTSTATE", frame, aiName, string.format(
        "house=%s w=%d l=%d streak=%d armed=%s adaptUntil=%d "
            .. "totW=%d totL=%d totDraw=%d totPulls=%d totDenied=%d totRecovery=%d",
        tostring(aiName),
        (e3 and e3.w) or 0, (e3 and e3.l) or 0, st3,
        tostring(st3 >= ADAPT_STREAK_TRIGGER),
        (e3 and e3.adaptUntil) or 0,
        dEffStats.w, dEffStats.l, dEffStats.draw, dEffStats.pulls,
        dEffStats.denied, dEffStats.recovery))
        end
        ::next_defense::
    end
    end -- per-house defense gate

    -- Commander + Officer share this scan (no extra World calls).
    -- Split: Commander takes base defense, Officer takes unit escort.
    -- Radiation interplay: one read per tick (nil unless the radiation
    -- mod is loaded and warning/active with targets).
    local radPhase, radTargets, radRadius = radiationStatus()
    local v3ids, defids = {}, {}
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if surrendered[aiHouse] then goto next_officer end -- Phase 1: silence
        local aiName = aiHouse:GetName()
        local ownUnits, ownBlds = {}, {}
        for _, e in ipairs(units) do
            if e.oh == aiHouse and e.k == "unit" then
                ownUnits[#ownUnits + 1] = e
            end
        end
        for _, b in ipairs(buildings) do
            if b.oh == aiHouse then
                ownBlds[#ownBlds + 1] = b
            end
        end

        if P.hero then
        -- OFFICER: heroes (all presets). A hero the vanilla AI built is
        -- irreplaceable firepower that Tier-1 would feed man-for-man, so
        -- HERO runs FIRST in the Officer loop and holds every live hero
        -- (heroState => isOfficerAssigned => all other layers stand off;
        -- garrison additionally excludes HERO_TYPES by kind filter).
        -- Easy hunts nothing: leash 8 makes it a base bodyguard reacting
        -- to adjacent threats. Medium hunts priority targets inside the
        -- leash. Hard adds retreat at low HP + focus (no flip-flop).
        -- Transition-only + per-preset cooldown; refresh re-issues the
        -- same target (cheap yank-resistance: heroes carry no lease).
        -- Never chases beyond the leash, never orders dead targets.
        local anchorX, anchorY, anchorId = nil, nil, nil
        for _, b in ipairs(ownBlds) do
            if b.hasPos and (anchorId == nil or b.id < anchorId) then
                anchorId, anchorX, anchorY = b.id, b.x, b.y
            end
        end
        if anchorX then
        local leash2 = P.heroLeash * P.heroLeash
        for _, e in ipairs(units) do
            if e.oh == aiHouse and e.k == "infantry" and e.hasPos
                and HERO_TYPES[e.t] then
                local mem = heroState[e.id]
                local hpFrac = (e.maxhp and e.maxhp > 0)
                    and (e.hp or e.maxhp) / e.maxhp or 1.0
                -- Hard retreat: bleeding hero falls back to the anchor.
                -- Resume is threat-gated below (no medic exists to heal).
                if P.heroRetreat and hpFrac < HERO_RETREAT_HP
                    and (not mem or mem.posture ~= "retreat") then
                    if tryClaim(e.id, "HERO")
                        and orderMove(e, anchorX, anchorY) then
                        heroState[e.id] = { targetId = nil,
                            orderedFrame = frame, posture = "retreat" }
                        diagOrder(frame, "HERO", e, "MoveTo",
                            string.format("dest=%d,%d reason=BLEEDING hpf=%.2f",
                                anchorX, anchorY, hpFrac))
                    end
                else
                    local inRetreat = mem and mem.posture == "retreat"
                    local threatNear = false
                    if inRetreat then
                        for _, u in ipairs(units) do
                            if u.oh and u.oh ~= aiHouse
                                and not allied(aiHouse, u.oh)
                                and not util.is_neutral_house(u.oh)
                                and not util.CIVIL_TYPES[u.t] and u.hasPos
                                and (u.k == "unit" or u.k == "infantry")
                                and dist2(u.x, u.y, e.x, e.y) <= 225 then
                                threatNear = true
                                break
                            end
                        end
                    end
                    if not (inRetreat and threatNear) then
                        -- Score hostiles inside the anchor leash (shared
                        -- heroBaseValue: scan and focus-keep cannot drift).
                        local scored = {}
                        for _, u in ipairs(units) do
                            if u.oh and u.oh ~= aiHouse
                                and not allied(aiHouse, u.oh)
                                and not util.is_neutral_house(u.oh)
                                and not util.CIVIL_TYPES[u.t] and u.hasPos then
                                local isBld = u.k == "building"
                                if (u.k == "unit" or u.k == "infantry"
                                        or (isBld and e.t ~= "YURIPR"))
                                    and dist2(u.x, u.y, anchorX, anchorY)
                                        <= leash2 then
                                    local v = heroBaseValue(e.t, u)
                                    if v then
                                        scored[#scored + 1] = { u = u, v = v,
                                            d2 = dist2(u.x, u.y, e.x, e.y) }
                                    end
                                end
                            end
                        end
                        table.sort(scored, function(a, b)
                            if a.v ~= b.v then return a.v > b.v end
                            if a.d2 ~= b.d2 then return a.d2 < b.d2 end
                            return a.u.id < b.u.id
                        end)
                        local best = scored[1]
                        -- Hard focus: keep finishing the current target
                        -- unless something clearly better shows up.
                        if best and mem and mem.targetId
                            and P.heroRetreat then
                            local cur = findSnap(units, mem.targetId)
                                or findSnap(buildings, mem.targetId)
                            if cur and cur.hasPos then
                                local curV = heroBaseValue(e.t, cur)
                                if curV and best.u.id ~= mem.targetId
                                    and best.v < curV + HERO_FOCUS_GAP then
                                    best = { u = cur, v = curV, d2 = 0 }
                                end
                            end
                        end
                        if best then
                            local same = mem and mem.targetId == best.u.id
                            if (not same or frame - (mem.orderedFrame or 0)
                                    >= P.heroEvery) then
                                -- best.u is a SNAPSHOT; the order needs the
                                -- engine object (convention: orderAttack
                                -- takes e.u-style userdata with GetId —
                                -- passing the snapshot silently fails).
                                if tryClaim(e.id, "HERO")
                                    and orderAttack(e, best.u.u) then
                                    heroState[e.id] = {
                                        targetId = best.u.id,
                                        orderedFrame = frame,
                                        posture = "hunt",
                                    }
                                    diagOrder(frame, "HERO", e, "Attack",
                                        string.format(
                                            "target=%s type=%s value=%.1f%s",
                                            tostring(best.u.id),
                                            tostring(best.u.t), best.v,
                                            same and " refresh" or ""))
                                end
                            end
                        elseif not mem then
                            heroState[e.id] = { targetId = nil,
                                orderedFrame = frame, posture = "hold" }
                        end
                    end
                end
            end
        end
        end -- anchor present
        end -- P.hero

        if P.escort then
        -- OFFICER: escort for own artillery (units business).
        local taken = {}
        for _, e in ipairs(ownUnits) do
            if ARTILLERY_TYPES[e.t] then
                if e.hasPos then
                    v3ids[e.id] = true
                    local st = escortState[e.id]
                    if not st then
                        st = { guards = {}, ax = e.x, ay = e.y, orderedFrame = 0,
                               houseName = aiName, typename = e.t }
                        escortState[e.id] = st
                    end
                    -- Commander priority (blackboard, previous scan): a V3
                    -- inside an active breach sector rallies with the base;
                    -- escort stands down, hygiene releases + logs below.
                    local br = cmdState[aiHouse]
                    local standDown = br and frame - br.frame < 120
                        and dist2(e.x, e.y, br.x, br.y) <= 225
                    st.standDown = standDown or nil
                    local live = {}
                    for _, gid in ipairs(st.guards) do
                        local g = findSnap(units, gid)
                        -- Retained while alive + still ours, even when
                        -- fighting: the old `g.idle` filter forgot a guard
                        -- the moment it engaged, so a V3 under attack kept
                        -- losing its detail exactly when it needed it.
                        if g and g.oh == aiHouse then
                            live[#live + 1] = gid
                            taken[gid] = true
                        end
                    end
                    st.guards = live
                    local moved = dist2(e.x, e.y, st.ax, st.ay)
                        > ESCORT_RADIUS * ESCORT_RADIUS
                    local need = ESCORT_N - #live
                    if not st.standDown
                        and (need > 0 or moved or frame - st.orderedFrame >= ESCORT_EVERY) then
                        local cands = {}
                        for _, c in ipairs(ownUnits) do
                            -- Idle first; marching-but-not-fighting fills the
                            -- rest (same strictness as march recall and the
                            -- raid fix: live the idle pool is 0, so an
                            -- idle-only detail starves). Actually fighting
                            -- (attacking == true) is never yanked; unknown
                            -- attack state (nil, old DLL) means skip.
                            if c.id ~= e.id and not taken[c.id]
                                and (c.idle or c.attacking == false)
                                and not isOfficerAssigned(c.id)
                                and not HARVESTER_TYPES[c.t] and not SmartAI._NAVAL_TYPES[c.t] and not MCV_TYPES[c.t]
                                and not ARTILLERY_TYPES[c.t] and c.hasPos then
                                local d2 = dist2(c.x, c.y, e.x, e.y)
                                if d2 <= ESCORT_DRAFT_RADIUS * ESCORT_DRAFT_RADIUS then
                                    cands[#cands + 1] = { c = c, d2 = d2 }
                                end
                            end
                        end
                        table.sort(cands, function(a, b)
                            if a.d2 ~= b.d2 then return a.d2 < b.d2 end
                            return a.c.id < b.c.id
                        end)
                        local added = 0
                        for i = 1, math.min(need > 0 and need or #live, #cands) do
                            local g = cands[i].c
                            if need > 0 then
                                if tryClaim(g.id, "ESCORT") and orderMove(g, e.x, e.y) then
                                    st.guards[#st.guards + 1] = g.id
                                    if SmartAI._assignedSet then
                                        SmartAI._assignedSet[g.id] = true
                                    end
                                    taken[g.id] = true
                                    added = added + 1
                                    need = need - 1
                                    diagOrder(frame, "ESCORT", g, "MoveTo",
                                        string.format("principal=%s type=%s",
                                            tostring(e.id), tostring(e.t)))
                                end
                            end
                        end
                        if need <= 0 and #live > 0 and added == 0 then
                            -- Follow refresh: V3 moved or cap elapsed, guards hold.
                            -- Fighting guards are NOT pulled back here: a
                            -- refresh MoveTo on a guard mid-intercept would
                            -- yank it off its target (same rule as drafting).
                            local held = {}
                            for _, gid in ipairs(live) do
                                local g = findSnap(units, gid)
                                if g and (g.idle or g.attacking == false)
                                    and orderMove(g, e.x, e.y) then
                                    held[#held + 1] = tostring(gid)
                                end
                            end
                            if #held > 0 then
                                dlog("ORDER", frame, string.format(
                                    "site=ESCORT_REFRESH principal=%s guards=%s",
                                    tostring(e.id), table.concat(held, ",")))
                            end
                        end
                        if added > 0 or moved then
                            st.ax, st.ay, st.orderedFrame = e.x, e.y, frame
                            -- HUD only on real change: a moved V3 with no new
                            -- guards spammed "+0 bodyguard(s)" every refresh
                            -- live (noise, no information).
                            if added > 0 then
                                local alert = string.format(
                                    "[AI Commander - %s] %s#%s escort +%d bodyguard(s).",
                                    tostring(aiName), tostring(e.t), tostring(e.id), added)
                                Engine.PrintMessage(alert)
                                print("[LuaAPI] " .. alert)
                            end
                        elseif #live > 0 then
                            st.orderedFrame = frame
                        end
                    end
                    -- BODYGUARD COMBAT + V3 KITE (same tick, same snapshot).
                    -- Guards focus the nearest threat to the principal;
                    -- the V3 steps off when the threat is inside the inner
                    -- ring. Skipped on stand-down (breach owns the units)
                    -- and when surrender silences the house (outer gate).
                    if not st.standDown then
                        local threats = {}
                        for _, u in ipairs(units) do
                            if u.oh and u.oh ~= aiHouse
                                and not allied(aiHouse, u.oh)
                                and not util.is_neutral_house(u.oh)
                                and not util.CIVIL_TYPES[u.t] and u.hasPos
                                and (u.k == "unit" or u.k == "infantry") then
                                local d2 = dist2(u.x, u.y, e.x, e.y)
                                if d2 <= ESCORT_COMBAT_R * ESCORT_COMBAT_R then
                                    threats[#threats + 1] = { u = u, d2 = d2 }
                                end
                            end
                        end
                        if #threats > 0 then
                            table.sort(threats, function(a, b)
                                if a.d2 ~= b.d2 then return a.d2 < b.d2 end
                                return a.u.id < b.u.id
                            end)
                            local prime = threats[1]
                            st.combat = st.combat or {}
                            for _, gid in ipairs(st.guards) do
                                local g = findSnap(units, gid)
                                if g and (g.idle or g.attacking == false)
                                    and frame - (st.combat[gid] or -ESCORT_COMBAT_EVERY)
                                        >= ESCORT_COMBAT_EVERY then
                                    if tryClaim(gid, "ESCORT")
                                        and orderAttack(g, prime.u.u) then
                                        st.combat[gid] = frame
                                        diagOrder(frame, "ESCORT_INTERCEPT", g,
                                            "Attack", string.format(
                                                "principal=%s threat=%s type=%s d2=%d",
                                                tostring(e.id),
                                                tostring(prime.u.id),
                                                tostring(prime.u.t),
                                                math.floor(prime.d2)))
                                        -- Readback (measurement only, no
                                        -- divLogged: that table feeds the
                                        -- defense lease, which must not see
                                        -- escort targets).
                                        local actual = readbackTargetId(g.u)
                                        if actual ~= nil
                                            and actual ~= prime.u.id then
                                            dlog("READBACK_MISMATCH", frame,
                                                string.format(
                                                    "unit=%s expected_target=%s actual_target=%s",
                                                    tostring(gid),
                                                    tostring(prime.u.id),
                                                    tostring(actual)))
                                        end
                                    end
                                end
                            end
                            if prime.d2 <= V3_KITE_R * V3_KITE_R
                                and frame - (st.kiteFrame or -V3_KITE_EVERY)
                                    >= V3_KITE_EVERY then
                                local dx, dy = e.x - prime.u.x, e.y - prime.u.y
                                local L = math.sqrt(dx * dx + dy * dy)
                                if L < 0.001 then dx, dy = 1, 0
                                else dx, dy = dx / L, dy / L end
                                local kx = math.floor(e.x + dx * V3_KITE_DIST + 0.5)
                                local ky = math.floor(e.y + dy * V3_KITE_DIST + 0.5)
                                local bx, by, bn = 0, 0, 0
                                for _, b in ipairs(ownBlds) do
                                    if b.hasPos then
                                        bx, by, bn = bx + b.x, by + b.y, bn + 1
                                    end
                                end
                                if bn > 0 then
                                    -- Kite INTO the own lines: midpoint of the
                                    -- away-point and the base centroid.
                                    kx = math.floor((kx + bx / bn) / 2 + 0.5)
                                    ky = math.floor((ky + by / bn) / 2 + 0.5)
                                end
                                if tryClaim(e.id, "ESCORT")
                                    and orderMove(e, kx, ky) then
                                    st.kiteFrame = frame
                                    st.ax, st.ay = kx, ky
                                    diagOrder(frame, "ESCORT_KITE", e, "MoveTo",
                                        string.format("dest=%d,%d threat=%s type=%s",
                                            kx, ky, tostring(prime.u.id),
                                            tostring(prime.u.t)))
                                    -- HUD, throttled per principal: a kiting
                                    -- V3 is exactly the visible "AI reacts"
                                    -- moment. Intercepts stay log-only
                                    -- (150f cadence would spam).
                                    if frame - (kiteHud[e.id] or -900) >= 900 then
                                        kiteHud[e.id] = frame
                                        local alert = string.format(
                                            "[AI Commander - %s] %s#%s "
                                            .. "falling back from threat!",
                                            tostring(aiName), tostring(e.t),
                                            tostring(e.id))
                                        Engine.PrintMessage(alert)
                                        print("[LuaAPI] " .. alert)
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
        end -- P.escort

        if P.garrison then
        -- Cross-bunker dedup cleanup.
        do
            local alive = {}
            for _, u in ipairs(units) do alive[u.id] = u end
            for uid, bid in pairs(SmartAI._garrisonHeld) do
                local u = alive[uid]
                local bx, by, bunkerAlive = nil, nil, false
                for _, b in ipairs(buildings) do
                    if b.id == bid and b.hasPos then
                        bx, by, bunkerAlive = b.x, b.y, true; break
                    end
                end
                if not u or u.alive == false or not bunkerAlive then
                    SmartAI._garrisonHeld[uid] = nil
                elseif dist2(u.x, u.y, bx, by) > GARRISON_RADIUS * GARRISON_RADIUS then
                    SmartAI._garrisonHeld[uid] = nil
                end
            end
        end
        local function garrisonInfantryOk(t)
            if HERO_TYPES[t] then return false end
            if RADEVAC_EXEMPT and RADEVAC_EXEMPT[t] then return false end
            if t == "ENGINEER" or t == "SENGINEER" or t == "YENGINEER" then return false end
            if t == "DESO" or t == "ADOG" or t == "DOG" or t == "YDOG" then return false end
            return true
        end
        -- COMMANDER: garrison for own defenses (base business; EXPERIMENTAL).
        -- v0.5.0 cap: only the first GARRISON_MAX_HOUSE_BUNKERS structures
        -- (nearest-sorted order of ownBlds) get actively filled; the rest
        -- keep whoever already sits there via the dedup cleanup above.
        local garrisonBudget = SmartAI.GARRISON_MAX_HOUSE_BUNKERS
        for _, e in ipairs(ownBlds) do
            if typeIn(SmartAI._GARRISON_TYPES, e.t)
                and garrisonBudget > 0 then
                garrisonBudget = garrisonBudget - 1
                defids[e.id] = true
                local gs = garrisonState[e.id]
                if e.hasPos and (not gs or frame - gs.orderedFrame >= GARRISON_EVERY) then
                    -- Holders first: previously sent units still alive,
                    -- idle and on the cell hold their slots (no re-issue),
                    -- and so does any unrecorded squatter already there —
                    -- otherwise every refresh re-spams orders onto a held
                    -- cell (live: ~250 orders/match, nearly all no-ops).
                    local held, heldSet = {}, {}
                    for _, gid in ipairs((gs and gs.ids) or {}) do
                        local g = findSnap(units, gid)
                        if g and g.idle and g.hasPos
                            and dist2(g.x, g.y, e.x, e.y)
                                <= GARRISON_REACHED_R2 then
                            held[#held + 1] = gid
                            heldSet[gid] = true
                        end
                    end
                    for _, u in ipairs(units) do
                        if u.k == "infantry" and u.idle and u.oh == aiHouse
                            and u.hasPos and not heldSet[u.id]
                            and garrisonInfantryOk(u.t)
                            and (SmartAI._garrisonHeld[u.id] == nil
                                or SmartAI._garrisonHeld[u.id] == e.id)
                            and dist2(u.x, u.y, e.x, e.y)
                                <= GARRISON_REACHED_R2 then
                            held[#held + 1] = u.id
                            heldSet[u.id] = true
                        end
                    end
                    local need = GARRISON_N - #held
                    local cands = {}
                    if need > 0 then
                    for _, u in ipairs(units) do
                        if u.k == "infantry" and u.idle and u.oh == aiHouse and u.hasPos
                            and not heldSet[u.id] and garrisonInfantryOk(u.t)
                            and (SmartAI._garrisonHeld[u.id] == nil
                                or SmartAI._garrisonHeld[u.id] == e.id) then
                            local d2 = dist2(u.x, u.y, e.x, e.y)
                            if d2 <= GARRISON_RADIUS * GARRISON_RADIUS
                                and d2 > GARRISON_REACHED_R2 then
                                cands[#cands + 1] = { u = u, d2 = d2 }
                            end
                        end
                    end
                    end
                    table.sort(cands, function(a, b)
                        if a.d2 ~= b.d2 then return a.d2 < b.d2 end
                        return a.u.id < b.u.id
                    end)
                        local sent = 0
                        local sentIds = {}
                        for _, gid in ipairs(held) do sentIds[#sentIds + 1] = gid end
                        for i = 1, math.min(math.max(need, 0), #cands) do
                            local cu = cands[i].u
                            if tryClaim(cu.id, "GARRISON") and orderMove(cu, e.x, e.y) then
                                SmartAI._garrisonHeld[cu.id] = e.id
                                sent = sent + 1
                                sentIds[#sentIds + 1] = cu.id
                                diagOrder(frame, "GARRISON", cu, "MoveTo",
                                    string.format("dest=%d,%d building=%s type=%s",
                                        e.x, e.y, tostring(e.id), tostring(e.t)))
                            end
                        end
                    if sent > 0 then
                        garrisonState[e.id] = { orderedFrame = frame, ids = sentIds }
                        local alert = string.format(
                            "[AI Commander - %s] GARRISON? %s (%d inf) -> %s#%s (experimental).",
                            tostring(aiName), tostring(e.t), sent,
                            tostring(e.t), tostring(e.id))
                        Engine.PrintMessage(alert)
                        print("[LuaAPI] " .. alert)
                    end
                end
            end
        end
        end -- P.garrison
        if P.radevac and radPhase then
        -- RADEVAC: own infantry out of radiation-warned/burning cells.
        -- WARNING evacuates preemptively (radius + margin: the warning is
        -- the head-start); ACTIVE moves out whoever is still inside.
        -- Destination: nearest own building (garrison-or-screen, the
        -- player's own counterplay). MoveTo only; transition-only +
        -- per-unit cooldown + destination memory (no churn while the
        -- cloud sits on the same cells).
        local radR = radRadius
            + ((radPhase == "WARNING") and RADEVAC_WARN_MARGIN or 0)
        local radR2 = radR * radR
        for _, e in ipairs(units) do
            if e.oh == aiHouse and e.k == "infantry" and e.hasPos
                and not RADEVAC_EXEMPT[e.t]
                and not util.CIVIL_TYPES[e.t]
                and (e.idle or e.attacking == false)
                and not isOfficerAssigned(e.id) then
                local inside = false
                for _, t in ipairs(radTargets) do
                    if type(t.x) == "number" and type(t.y) == "number"
                        and dist2(e.x, e.y, t.x, t.y) <= radR2 then
                        inside = true
                        break
                    end
                end
                if inside then
                    local mem = radEvacState[e.id]
                    if mem and frame - (mem.orderedFrame or 0) < RADEVAC_EVERY then
                        goto next_evac
                    end
                    local bb, bestD2, bestId
                    for _, b in ipairs(ownBlds) do
                        if b.hasPos then
                            local d2 = dist2(e.x, e.y, b.x, b.y)
                            if not bestD2 or d2 < bestD2
                                or (d2 == bestD2 and b.id < bestId) then
                                bb, bestD2, bestId = b, d2, b.id
                            end
                        end
                    end
                    if bb then
                        if mem and mem.bx == bb.x and mem.by == bb.y
                            and dist2(e.x, e.y, bb.x, bb.y)
                                <= RADEVAC_REACHED_R2 then
                            goto next_evac -- arrived: hold, don't re-issue
                        end
                        if tryClaim(e.id, "RADEVAC")
                            and orderMove(e, bb.x, bb.y) then
                            radEvacState[e.id] = {
                                orderedFrame = frame, bx = bb.x, by = bb.y,
                            }
                            diagOrder(frame, "RADEVAC", e, "MoveTo",
                                string.format(
                                    "dest=%d,%d phase=%s",
                                    bb.x, bb.y, tostring(radPhase)))
                            -- HUD, throttled: the player must SEE the AI
                            -- react to the warning (log-only smarts might
                            -- as well not exist). One banner per house per
                            -- ~30s at 30 fps max, no per-unit spam.
                            if frame - (radEvacHud[aiHouse] or -900) >= 900 then
                                radEvacHud[aiHouse] = frame
                                local alert = string.format(
                                    "[AI Commander - %s] Radiation %s: "
                                    .. "pulling infantry to cover!",
                                    tostring(aiName),
                                    tostring(radPhase))
                                Engine.PrintMessage(alert)
                                print("[LuaAPI] " .. alert)
                            end
                        end
                    end
                end
                ::next_evac::
            end
        end
        end -- P.radevac
        if P.miner then
        -- MINER OFFICER: idle war/chrono miners go back to work.
        -- An idle harvester earns nothing by definition (harvesting is
        -- not an idle mission), so kicking one cannot interrupt real
        -- work — workers are non-idle and never touched. Two sources,
        -- in order: (1) its OWN harvest anchor (resume via
        -- GetHarvestLocation, which reads Destination), unless the
        -- anchor sits at its own base (docked, not mining); (2) the
        -- nearest ACTIVE donor's field anchor (share the field; donor
        -- anchors at base are skipped for the same reason).
        -- HarvestAt only: no MoveTo/Hunt/Attack here, ever.
        for _, e in ipairs(units) do
            if e.oh == aiHouse and e.k == "unit" and MINER_TYPES[e.t]
                and e.idle and e.hasPos
                and not officerHeldElsewhere(e.id) then
                local mem = minerState[e.id]
                if mem and frame - (mem.orderedFrame or 0) < MINER_EVERY then
                    goto next_miner
                end
                local function anchorIsField(loc)
                    if type(loc) ~= "table" then return nil end
                    if type(loc.x) ~= "number" or type(loc.y) ~= "number" then
                        return nil
                    end
                    for _, b in ipairs(ownBlds) do
                        if b.hasPos
                            and dist2(loc.x, loc.y, b.x, b.y)
                                <= MINER_BASE_R2 then
                            return nil -- docked, not a field
                        end
                    end
                    return loc.x, loc.y
                end
                local ax, ay
                do
                    local okA, loc = pcall(e.u.GetHarvestLocation, e.u)
                    if okA then ax, ay = anchorIsField(loc) end
                end
                if not ax then
                    local best, bestD2, bestId
                    for _, d in ipairs(units) do
                        if d.oh == aiHouse and d.k == "unit"
                            and MINER_TYPES[d.t] and not d.idle
                            and d.id ~= e.id and d.hasPos then
                            local okA, loc =
                                pcall(d.u.GetHarvestLocation, d.u)
                            if okA then
                                local lx, ly = anchorIsField(loc)
                                if lx then
                                    local d2 = dist2(e.x, e.y, lx, ly)
                                    if not bestD2 or d2 < bestD2
                                        or (d2 == bestD2 and d.id < bestId) then
                                        best, bestD2, bestId =
                                            { x = lx, y = ly }, d2, d.id
                                    end
                                end
                            end
                        end
                    end
                    if best then ax, ay = best.x, best.y end
                end
                if ax then
                    if mem and mem.ax == ax and mem.ay == ay
                        and dist2(e.x, e.y, ax, ay) <= MINER_REACHED_R2 then
                        goto next_miner -- already there: hold
                    end
                    if tryClaim(e.id, "MINER")
                        and orderHarvest(e, ax, ay) then
                        minerState[e.id] = {
                            orderedFrame = frame, ax = ax, ay = ay,
                        }
                        diagOrder(frame, "MINER", e, "HarvestAt",
                            string.format("dest=%d,%d", ax, ay))
                        -- HUD once per house per match: miner kicks recur
                        -- every 300f while idlers persist, so per-kick
                        -- banners would spam; one notice names the
                        -- behavior, the log carries the rest.
                        if not minerHud[aiHouse] then
                            minerHud[aiHouse] = true
                            local alert = string.format(
                                "[AI Commander - %s] Idle miners ordered "
                                .. "back to the fields.",
                                tostring(aiName))
                            Engine.PrintMessage(alert)
                            print("[LuaAPI] " .. alert)
                        end
                    end
                end
                ::next_miner::
            end
        end
        end -- P.miner
        ::next_officer::
    end

    -- NOTE: point-defense layer runs BEFORE the Officer layer (see above):
    -- home defense claims idle defenders before escort drafts bodyguards.

    -- COMMANDER acts (base): rally, working around Officer assignments.
    -- Same-breach memory: a persisting breach orders only FRESH reserves
    -- (units rallied already are remembered per spot, never re-spammed);
    -- a NEW breach position rallies immediately. Full re-rally to the same
    -- spot happens at most every rallyEvery frames (stale orders die live).
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if surrendered[aiHouse] then goto next_rally end -- Phase 1: silence
        local aiName = aiHouse:GetName()
        local breachedBuilding = pendingBreach[aiHouse]
        if breachedBuilding and breachedBuilding.hp ~= nil then
            local bPos = breachedBuilding.hasPos and
                { x = breachedBuilding.x, y = breachedBuilding.y } or nil
            if bPos then
                local rs = rallyState[aiHouse]
                local sameSpot = rs and rs.x == bPos.x and rs.y == bPos.y
                local ids = (sameSpot and rs.ids) or {}
                local capElapsed = not sameSpot
                    or (frame - (rs.frame or 0) >= P.rallyEvery)
                local ralliedCount = 0
                -- RALLYDIAG counters (diagnostic only). Every condition below
                -- is the original one, unchanged; the counters just record
                -- how far each candidate unit survived the pool filter so a
                -- missing RALLY_BREACH names the stage that stopped it.
                -- Short-circuit order preserved: dist2 is evaluated only for
                -- idle units, isOfficerAssigned only for idle+far ones.
                local dg = rallyDiag[aiHouse]
                if dg then
                    dg.sameSpot = not not sameSpot
                    dg.capElapsed = not not capElapsed
                    dg.since = (rs and (frame - (rs.frame or 0))) or 0
                end
                for pass = 1, 2 do
                for _, u in ipairs(units) do
                    local passOk = (pass == 1 and u.idle == true)
                        or (pass == 2 and not u.idle and u.attacking == false)
                    if passOk and u.oh == aiHouse and u.k == "unit" and u.hasPos
                        -- Unarmed construction/economy never rallies (live
                        -- 2026-10-01: an AMCV ordered into a breach; every
                        -- other layer already excludes these).
                        and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t]
                        and not MCV_TYPES[u.t] and not AIR_RAIDERS[u.t] then
                        if dg and pass == 1 then dg.poolOwn = dg.poolOwn + 1 end
                        if pass == 1 then
                            if dg then dg.poolIdle = dg.poolIdle + 1 end
                        end
                        if dist2(u.x, u.y, bPos.x, bPos.y) > 36.0 then
                            if dg and pass == 1 then dg.poolFar = dg.poolFar + 1 end
                            if not isOfficerAssigned(u.id) then
                                if dg and pass == 1 then dg.poolFree = dg.poolFree + 1 end
                                if capElapsed or not ids[u.id] then
                                    if dg and pass == 1 then dg.poolFresh = dg.poolFresh + 1 end
                                    -- Command reserve tank to reinforce the
                                    -- threatened flank!
                                    -- MoveTo ONLY, no trailing Hunt (fixed
                                    -- 2026-09-28 via OpenTS): the mission
                                    -- queue is a single slot
                                    -- (MissionClass::Assign_Mission sets
                                    -- MissionQueue; YRpp MissionClass.h
                                    -- has one QueuedMission field), so a
                                    -- back-to-back Hunt overwrote the
                                    -- queued Move and the reserve hunted
                                    -- from place instead of rallying to
                                    -- the breach. Point defense above is
                                    -- the verified home-defense path
                                    -- (Attack).
                                    if tryClaim(u.id, "RALLY") then
                                        if dg then dg.claims = dg.claims + 1 end
                                        -- Tracked: the Hunt-fix follow-up
                                        -- needs GetMission readback on
                                        -- rally orders (did Move stick?).
                                        if orderMoveTracked(u, bPos.x, bPos.y,
                                            "RALLY", frame) then
                                            ralliedCount = ralliedCount + 1
                                            if dg then dg.orders = dg.orders + 1 end
                                            ids[u.id] = true
                                            diagOrder(frame, "RALLY_BREACH", u, "MoveTo",
                                                string.format("dest=%d,%d", bPos.x, bPos.y))
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
                end
                rallyState[aiHouse] = { x = bPos.x, y = bPos.y, frame = frame, ids = ids }
                if ralliedCount > 0 then
                    local alert = string.format("\u{1F6A8} [AI Commander - %s] Flank breach at (%d,%d)! Rallied %d reserve tanks to counter-attack!",
                        aiName, bPos.x, bPos.y, ralliedCount)
                    Engine.PrintMessage(alert)
                    print("[LuaAPI] " .. alert)
                end
            end
            local bp = breachedBuilding.hasPos and
                { x = breachedBuilding.x, y = breachedBuilding.y } or nil
            if bp then
                cmdState[aiHouse] = { x = bp.x, y = bp.y, frame = frame }
                lastThreatFrame[aiHouse] = frame -- M2-C3 quiet gate input
            end
        else
            cmdState[aiHouse] = nil
        end
        -- RALLYDIAG (diagnostic only): name the stage of the rally causal
        -- chain that stopped, or confirm the order went out. Emitted inside
        -- the per-house loop (so it covers every non-surrendered house) on the
        -- same census cadence as the C4 diagnostics. A surrendered house is
        -- covered by C4PRESET state=OFF_SURRENDERED instead.
        --
        -- EXCEPTION: an order that actually went out is an EVENT, not a
        -- state, so it is logged UNTHROTTLED. Throttling it made 6 successful
        -- rallies produce zero ORDERED lines in a live match, and a grep for
        -- this tag then reads as "rally never fires" -- the reverse of the
        -- truth. Rallies are rare (single digits per match), so the volume is
        -- bounded anyway.
        local dg = rallyDiag[aiHouse]
        if dg and (frame % SMARTAI_CENSUS_EVERY) < P.scan then
            local why
            if not breachedBuilding then
                why = "NO_THREAT"
            elseif not breachedBuilding.hasPos then
                why = "NO_BPOS"
            elseif breachedBuilding.hp == nil then
                why = "NO_HP_FIELD"
            elseif dg.orders > 0 then
                why = "ORDERED"
            elseif dg.poolFresh == 0 then
                if dg.poolOwn == 0 then why = "POOL_NO_OWN_UNITS"
                elseif dg.poolIdle == 0 then why = "POOL_NONE_IDLE"
                elseif dg.poolFar == 0 then why = "POOL_ALL_AT_SPOT"
                elseif dg.poolFree == 0 then why = "POOL_ALL_ASSIGNED"
                else why = "COOLDOWN_NO_FRESH" end
            else
                why = "ORDER_FAILED"
            end
            -- QUIET (KEEP/QUIET/CUT): on-change + heartbeat. The empty
            -- line still proves "running with no candidate" (heartbeat),
            -- without repeating it every gate.
            dlogChange("RALLYDIAG", frame, aiName, string.format(
                "house=%s why=%s own=%d threatened=%d bld=%s type=%s d2=%d R2=%d "
                    .. "poolOwn=%d poolIdle=%d poolFar=%d poolFree=%d poolFresh=%d "
                    .. "claims=%d orders=%d sameSpot=%s capElapsed=%s since=%d",
                tostring(aiName), why, dg.own, dg.threatened,
                dg.bId > 0 and tostring(dg.bId) or "-", dg.bType,
                dg.bestD2, RALLY_THREAT_R2,
                dg.poolOwn, dg.poolIdle, dg.poolFar, dg.poolFree,
                dg.poolFresh, dg.claims, dg.orders,
                tostring(dg.sameSpot), tostring(dg.capElapsed), dg.since))
        end
        if dg and dg.orders > 0 then
            dlog("RALLYORDERED", frame, string.format(
                "house=%s bld=%s type=%s d2=%d orders=%d claims=%d poolFresh=%d",
                tostring(aiName), dg.bId > 0 and tostring(dg.bId) or "-",
                dg.bType, dg.bestD2, dg.orders, dg.claims, dg.poolFresh))
        end
        ::next_rally::
    end

    -- COMMANDER: base-threat recall (presence, not damage). Vanilla fires
    -- heavies on schedule with zero threat assessment; idle combat
    -- vehicles far from a threatened base come home (broadened from
    -- V3/Kirov-only: a parked enemy army must pull home every idle tank,
    -- not just artillery). Harvesters/MCVs are never recalled. Engaged
    -- units are never yanked — holding those needs an order lease.
    do -- per-house recall gate inside
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if not P.recall then goto next_recall end
        if surrendered[aiHouse] then goto next_recall end -- Phase 1: silence
        local aiName = aiHouse:GetName()
        local bx, by, bn = 0, 0, 0
        for _, b in ipairs(buildings) do
            if b.oh == aiHouse and b.hasPos then
                bx, by, bn = bx + b.x, by + b.y, bn + 1
            end
        end
        if bn > 0 then
            bx, by = bx / bn, by / bn
            local hostiles = 0
            for _, u in ipairs(units) do
                if u.oh and u.oh ~= aiHouse and not allied(aiHouse, u.oh)
                    and not util.is_neutral_house(u.oh)
                    and not util.CIVIL_TYPES[u.t]
                    and not typeIn(SmartAI._NAVAL_TYPES, u.t) and u.hasPos
                    and dist2(u.x, u.y, bx, by)
                        <= RECALL_THREAT_RADIUS * RECALL_THREAT_RADIUS then
                    hostiles = hostiles + 1
                end
            end
            if hostiles >= RECALL_THREAT_N then
                local recallCd = math.max(RECALL_EVERY, P.redirectEvery or 0)
                for _, u in ipairs(units) do
                    if u.oh == aiHouse and u.hasPos
                        and (u.idle or (not u.idle and u.attacking == false)) then
                        local recallable = RECALL_TYPES[u.t]
                            or (u.k == "unit"
                                and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t]
                                and not MCV_TYPES[u.t] and not AIR_RAIDERS[u.t])
                        if recallable and not isOfficerAssigned(u.id) then
                            -- 0-30 cell dead zone closed when threatened:
                            -- recall any unit not already at the base centre.
                            if dist2(u.x, u.y, bx, by) > 4 then
                                local rs = recallState[u.id]
                                if not rs or frame - rs.orderedFrame >= recallCd then
                                    if tryClaim(u.id, "RECALL")
                                        and orderMove(u, math.floor(bx + 0.5), math.floor(by + 0.5)) then
                                        recallState[u.id] = { orderedFrame = frame }
                                        diagOrder(frame, "IDLE_RECALL", u, "MoveTo",
                                            string.format("reason=BASE_THREAT_%d dest=%d,%d",
                                                hostiles, math.floor(bx + 0.5), math.floor(by + 0.5)))
                                        local alert = string.format(
                                            "[AI Commander - %s] Base threat (%d hostiles): recalling %s#%s home!",
                                            tostring(aiName), hostiles,
                                            tostring(u.t), tostring(u.id))
                                        Engine.PrintMessage(alert)
                                        print("[LuaAPI] " .. alert)
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
        ::next_recall::
    end
    end -- per-house recall gate

    -- WAVE-SHEPHERD (M3 initiative protection, same P.recall family):
    -- vanilla attack waves march into prepared counters and feed (free
    -- kills the player counters by reflex). A marching-not-fighting AI
    -- group far from home facing overwhelming LOCAL strength is called
    -- off (MoveTo home): preserve, let vanilla mass bigger later, deny
    -- the free kill — the attack either comes back larger or not at
    -- all, and the player's reflex stops working. Fighting units are
    -- never yanked (no lease); officer roles stand off; structures
    -- are NOT counted as threat in v1 (mobiles decide fights).
    -- Claims "MARCH" (defense tier, like march-recall); shares
    -- recallState memory + RECALL_EVERY cadence with base-threat
    -- recall (one memory for "we sent this one home").
    do -- per-house shepherd gate inside
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if not P.recall then goto next_shepherd end
        if surrendered[aiHouse] then goto next_shepherd end
        local aiName = aiHouse:GetName()
        local bx, by, bn = 0, 0, 0
        for _, b in ipairs(buildings) do
            if b.oh == aiHouse and b.hasPos then
                bx, by, bn = bx + b.x, by + b.y, bn + 1
            end
        end
        if bn == 0 then goto next_shepherd end
        bx, by = bx / bn, by / bn
        local announced = false
        for _, e in ipairs(units) do
            if e.oh == aiHouse and e.k == "unit" and e.hasPos
                and not e.idle and e.attacking == false
                and not HARVESTER_TYPES[e.t] and not SmartAI._NAVAL_TYPES[e.t] and not MCV_TYPES[e.t]
                and not ARTILLERY_TYPES[e.t]
                and dist2(e.x, e.y, bx, by) > WAVE_FAR * WAVE_FAR
                and not isOfficerAssigned(e.id) then
                local waveN = 0
                local waveVetN = 0 -- veterans/elites/T3 in the group
                for _, m in ipairs(units) do
                    if m.oh == aiHouse and m.k == "unit" and m.hasPos
                        and not m.idle and m.attacking == false
                        and not HARVESTER_TYPES[m.t] and not SmartAI._NAVAL_TYPES[m.t]
                        and not MCV_TYPES[m.t]
                        and not ARTILLERY_TYPES[m.t]
                        and dist2(m.x, m.y, e.x, e.y)
                            <= WAVE_R * WAVE_R then
                        waveN = waveN + 1
                        if isPrecious(m) then
                            waveVetN = waveVetN + 1
                        end
                    end
                end
                if waveN >= WAVE_MIN then
                    local threatN = 0
                    for _, u in ipairs(units) do
                        if u.oh and u.oh ~= aiHouse
                            and not allied(aiHouse, u.oh)
                            and not util.is_neutral_house(u.oh)
                            and not util.CIVIL_TYPES[u.t]
                            and not typeIn(SmartAI._NAVAL_TYPES, u.t) and u.hasPos
                            and (u.k == "unit" or u.k == "infantry"
                                or u.k == "aircraft") then
                            if dist2(u.x, u.y, e.x, e.y)
                                <= WAVE_THREAT_R * WAVE_THREAT_R then
                                threatN = threatN + 1
                            end
                        end
                    end
                    -- VALOR: a precious-led group (half+ veterans /
                    -- near-promotions / T3) is recalled at 2x, not 3x —
                    -- crack troops are not spent proving the counter real.
                    local doomMult = WAVE_DOOM_MULT
                    if waveVetN * 2 >= waveN then doomMult = 2 end
                    if threatN >= waveN * doomMult then
                        local rs = recallState[e.id]
                        if not rs
                            or frame - rs.orderedFrame >= RECALL_EVERY then
                            if tryClaim(e.id, "MARCH")
                                and orderMove(e, math.floor(bx + 0.5),
                                    math.floor(by + 0.5)) then
                                recallState[e.id] = { orderedFrame = frame }
                                diagOrder(frame, "WAVE_RECALL", e, "MoveTo",
                                    string.format(
                                        "reason=DOOMED wave=%d threat=%d "
                                        .. "mult=%d dest=%d,%d",
                                        waveN, threatN, doomMult,
                                        math.floor(bx + 0.5),
                                        math.floor(by + 0.5)))
                                if not announced
                                    and frame - (waveHud[aiHouse] or -900)
                                        >= 900 then
                                    announced = true
                                    waveHud[aiHouse] = frame
                                    local alert = string.format(
                                        "[AI Commander - %s] Calling off "
                                        .. "doomed attack (%d vs %d): "
                                        .. "falling back!",
                                        tostring(aiName), waveN, threatN)
                                    Engine.PrintMessage(alert)
                                    print("[LuaAPI] " .. alert)
                                end
                            end
                        end
                    end
                end
            end
        end
        ::next_shepherd::
    end
    end -- per-house shepherd gate

    -- BUILDING_HIT (v0.5.0): direct-hit reflex (plans.md P0/P1). Any
    -- own building losing HP to enemy fire -> the nearest free local
    -- combat unit attacks the attributed shooter, once per cooldown
    -- window per building. Runs REGARDLESS of P.raid (the belief block
    -- below is raid-gated; a base under artillery fire cannot wait for
    -- the raid preset). Attribution = nearest hostile combat unit
    -- within reach of the victim, same reach as the grudge rule; no
    -- culprit -> no order (own splash near a building stays silent).
    do -- per-house building-hit gate inside
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse)
        if not P.defense then goto next_hit end
        if surrendered[aiHouse] then goto next_hit end
        local aiName = aiHouse:GetName()
        local storeH = SmartAI._buildingHpSeen[aiHouse]
        if not storeH then storeH = {}; SmartAI._buildingHpSeen[aiHouse] = storeH end
        local nowHit = {}
        for _, e in ipairs(buildings) do
            if e.oh == aiHouse and e.hasPos and e.hp ~= nil then
                nowHit[e.id] = true
                local prev = storeH[e.id]
                if prev and prev.hp ~= nil and e.hp < prev.hp
                    and frame - (prev.hitFrame or 0) >= SmartAI.BUILDING_HIT_EVERY then
                    -- Attribute to the nearest hostile combat unit in reach.
                    local culpritU, culpritD2 = nil, nil
                    for _, u in ipairs(units) do
                        if u.oh and u.oh ~= aiHouse
                            and not allied(aiHouse, u.oh)
                            and not util.is_neutral_house(u.oh)
                            and not util.CIVIL_TYPES[u.t]
                            and DEFENSE_KINDS[u.k] and u.hasPos then
                            local d2 = dist2(e.x, e.y, u.x, u.y)
                            if d2 <= GRUDGE_ATTRIB_R * GRUDGE_ATTRIB_R
                                and (not culpritD2 or d2 < culpritD2) then
                                culpritU, culpritD2 = u, d2
                            end
                        end
                    end
                    if culpritU then
                        prev.hitFrame = frame
                        dlog("BUILDING_HIT", frame, string.format(
                            "house=%s victim=%s type=%s hp=%s->%s culprit=%s#%s",
                            tostring(aiName), tostring(e.id), tostring(e.t),
                            tostring(prev.hp), tostring(e.hp),
                            tostring(culpritU.t), tostring(culpritU.id)))
                        -- Local response: nearest free own combat unit
                        -- within BUILDING_HIT_R; never yank fighting or
                        -- officer-held units; arbiter-owned claim only.
                        local best, bestD2 = nil, nil
                        for _, u in ipairs(units) do
                            -- Vehicles only: infantry (E2/SHK/ENGINEER)
                            -- and ships (SQD/HYD) sent at tanks are free
                            -- kills, live-confirmed 2026-12-20. A ground
                            -- shooter also cannot be chased by a ship.
                            if u.oh == aiHouse and u.hasPos
                                and u.k == "unit"
                                and not HARVESTER_TYPES[u.t]
                                and not MCV_TYPES[u.t]
                                and not typeIn(SmartAI._NAVAL_TYPES, u.t)
                                and not isOfficerAssigned(u.id)
                                and (u.idle or u.attacking == false) then
                                local d2 = dist2(e.x, e.y, u.x, u.y)
                                if d2 <= SmartAI.BUILDING_HIT_R * SmartAI.BUILDING_HIT_R
                                    and (not bestD2 or d2 < bestD2
                                        or (d2 == bestD2 and best and u.id < best.id)) then
                                    best, bestD2 = u, d2
                                end
                            end
                        end
                        if best and tryClaim(best.id, "BUILDING_HIT") then
                            diagOrder(frame, "BUILDING_HIT", best, "Attack",
                                string.format("culprit=%s#%s victim=%s",
                                    tostring(culpritU.t), tostring(culpritU.id),
                                    tostring(e.id)))
                            orderAttack(best, culpritU.u)
                        end
                    end
                end
                storeH[e.id] = {
                    hp = e.hp, x = e.x, y = e.y,
                    hitFrame = (prev and prev.hitFrame) or -SmartAI.BUILDING_HIT_EVERY,
                }
            end
        end
        for id in pairs(storeH) do
            if not nowHit[id] then storeH[id] = nil end
        end
        ::next_hit::
    end
    end -- per-house building-hit gate

    -- M2-C1 BELIEF UPDATE (grudge slice): HP drops and kills of own
    -- economy with an enemy near are attributed to the nearest hostile
    -- and counted per (aiHouse, enemyHouse). Gated on P.raid: memory
    -- without a consumer decision path is not kept. Event + update share
    -- one throttled line (per-victim cooldown); repairs/new sightings
    -- only refresh the prev-tick store, never count.
    do -- per-house belief gate inside
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if not P.raid then goto next_belief end
        if surrendered[aiHouse] then goto next_belief end
        local aiName = aiHouse:GetName()
        -- Per-house snapshot store. Created on first sight of the house so
        -- the disappearance-diff below can only ever see THIS house's
        -- economy (see econSeen decl for why the flat form was a bug).
        local store = econSeen[aiHouse]
        if not store then store = {}; econSeen[aiHouse] = store end
        local nowSeen = {}
        local pool = {}
        for _, u in ipairs(units) do pool[#pool + 1] = u end
        for _, b in ipairs(buildings) do pool[#pool + 1] = b end
        for _, e in ipairs(pool) do
            if e.oh == aiHouse and e.hasPos and isEconAsset(e) then
                nowSeen[e.id] = true
                local prev = store[e.id]
                if e.hp ~= nil and prev and prev.hp ~= nil and e.hp < prev.hp
                    and frame - (prev.eventFrame or 0) >= ECON_EVENT_EVERY then
                    -- Nearest hostile to the victim: attribution, else skip.
                    local culprit, culpritD2 = nil, nil
                    for _, u in ipairs(units) do
                        if u.oh and u.oh ~= aiHouse
                            and not allied(aiHouse, u.oh)
                            and not util.is_neutral_house(u.oh)
                            and not util.CIVIL_TYPES[u.t]
                            and DEFENSE_KINDS[u.k] and u.hasPos then
                            local d2 = dist2(e.x, e.y, u.x, u.y)
                            if d2 <= GRUDGE_ATTRIB_R * GRUDGE_ATTRIB_R
                                and (not culpritD2 or d2 < culpritD2) then
                                culprit, culpritD2 = u.oh, d2
                            end
                        end
                    end
                    if culprit then
                        local gh = grudge[aiHouse]
                        if not gh then gh = {}; grudge[aiHouse] = gh end
                        local g = gh[culprit]
                        if not g then g = { n = 0, lastFrame = 0 }; gh[culprit] = g end
                        g.n = g.n + 1
                        g.lastFrame = frame
                        prev.eventFrame = frame
                        local _, con = pcall(culprit.GetName, culprit)
                        dlog("BELIEF_EVENT", frame, string.format(
                            "house=%s victim=%s type=%s hp=%s->%s culprit=%s grudge=%d",
                            tostring(aiName), tostring(e.id), tostring(e.t),
                            tostring(prev.hp), tostring(e.hp),
                            tostring(con), math.min(g.n, GRUDGE_CAP)))
                    end
                end
                if e.hp ~= nil then
                    store[e.id] = {
                        hp = e.hp, x = e.x, y = e.y,
                        -- First sighting must not eat the cooldown: a drop
                        -- on the next scan is a real first event.
                        eventFrame = (prev and prev.eventFrame)
                            or -ECON_EVENT_EVERY,
                    }
                end
            end
        end
        -- ECON_KILLED: economy object gone with a hostile near its last pos.
        -- Iterates THIS house's store only. A flat shared store made every
        -- other house's intact economy report as "killed" here, every scan.
        for id, prev in pairs(store) do
            if not nowSeen[id] and prev.hp ~= nil and prev.eventFrame ~= nil then
                local culprit, culpritD2 = nil, nil
                for _, u in ipairs(units) do
                    if u.oh and u.oh ~= aiHouse
                        and not allied(aiHouse, u.oh)
                        and not util.is_neutral_house(u.oh)
                        and not util.CIVIL_TYPES[u.t]
                        and DEFENSE_KINDS[u.k] and u.hasPos and prev.x then
                        local d2 = dist2(prev.x, prev.y, u.x, u.y)
                        if d2 <= GRUDGE_ATTRIB_R * GRUDGE_ATTRIB_R
                            and (not culpritD2 or d2 < culpritD2) then
                            culprit, culpritD2 = u.oh, d2
                        end
                    end
                end
                if culprit and frame - prev.eventFrame >= ECON_EVENT_EVERY then
                    local gh = grudge[aiHouse]
                    if not gh then gh = {}; grudge[aiHouse] = gh end
                    local g = gh[culprit]
                    if not g then g = { n = 0, lastFrame = 0 }; gh[culprit] = g end
                    g.n = g.n + 1
                    g.lastFrame = frame
                    local _, con = pcall(culprit.GetName, culprit)
                    dlog("BELIEF_EVENT", frame, string.format(
                        "house=%s victim=%s type=killed culprit=%s grudge=%d",
                        tostring(aiName), tostring(id),
                        tostring(con), math.min(g.n, GRUDGE_CAP)))
                end
                store[id] = nil -- gone: prune either way (no leak)
            end
        end
        ::next_belief::
    end
    end -- per-house belief gate

-- Raid value multiplier for candidates owned by a grudged house.
-- Returns mult + count (1.0 + 0 when no memory — decision unchanged).
-- Test-only inspector (harnesses only, no gameplay use): exposes the
-- M2-C1 belief tables so tests can assert memory without log scraping.
-- econSeen is nested per house (econSeen[house][id]); a caller that needs
-- the old flat id->snapshot view must iterate the per-house subtables.
-- Returns live tables — tests must read, never write.
function SmartAI.BeliefInspect()
    return grudge, econSeen
end

-- Test-only inspector (harnesses only): per-house stance assignment.
-- Returns live table — tests must read, never write.
function SmartAI.StanceInspect()
    local out = {}
    for h, s in pairs(stanceCache) do out[h] = s end
    return out
end

local function grudgeMult(aiHouse, candOwner)
    if not aiHouse or not candOwner then return 1.0, 0 end
    local gh = grudge[aiHouse]
    if not gh then return 1.0, 0 end
    local g = gh[candOwner]
    if not g or not g.n or g.n <= 0 then return 1.0, 0 end
    local n = math.min(g.n, GRUDGE_CAP)
    return 1.0 + GRUDGE_W * n, n
end

    -- RETALIATE (M14.1-line self-preservation, point-defense family):
    -- an AI combat unit losing HP while holding another target turns onto
    -- its assumed attacker (nearest hostile). Vanilla owns positioning;
    -- SmartAI corrects only the target (native Attack + readback), so the
    -- unit stays in combat instead of chasing choppers to death.
    -- Cooldown-gated (no re-issue inside the window), skips assigned
    -- roles and non-combat types. Gated on P.defense.
    do -- per-house retaliate gate inside
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if not P.defense then goto next_retal end
        if surrendered[aiHouse] then goto next_retal end
        for _, e in ipairs(units) do
            if e.oh == aiHouse and e.k == "unit" and e.hasPos
                and not HARVESTER_TYPES[e.t] and not SmartAI._NAVAL_TYPES[e.t] and not MCV_TYPES[e.t]
                and not ARTILLERY_TYPES[e.t]
                and not isOfficerAssigned(e.id) then
                local prev = combatSeen[e.id]
                local cur = e.hp
                if prev and prev.hp and cur and cur < prev.hp
                    and frame - (prev.retalFrame or -RETALIATE_EVERY)
                        >= RETALIATE_EVERY then
                    local okT, tgt = pcall(e.u.GetTarget, e.u)
                    local curTid = nil
                    if okT and tgt then
                        local okI, tid = pcall(tgt.GetId, tgt)
                        if okI then curTid = tid end
                    end
                    local culpE = nil
                    local culpD2 = nil
                    for _, u in ipairs(units) do
                        if u.oh and u.oh ~= aiHouse
                            and not allied(aiHouse, u.oh)
                            and not util.is_neutral_house(u.oh)
                            and not util.CIVIL_TYPES[u.t]
                            and not typeIn(SmartAI._NAVAL_TYPES, u.t)
                            and (u.k == "unit" or u.k == "infantry"
                                or u.k == "aircraft")
                            and u.hasPos then
                            local d2 = dist2(e.x, e.y, u.x, u.y)
                            if d2 <= RETALIATE_R * RETALIATE_R
                                and (not culpD2 or d2 < culpD2) then
                                culpE, culpD2 = u, d2
                            end
                        end
                    end
                    if culpE and culpE.id ~= curTid
                        and tryClaim(e.id, "RETALIATE")
                        and orderAttack(e, culpE.u) then
                        prev.retalFrame = frame
                        local actual = readbackTargetId(e.u)
                        dlog("RETALIATE", frame, string.format(
                            "house=%s unit=%s type=%s was=%s now=%s culprit=%s readback=%s",
                            tostring(aiHouse:GetName()), tostring(e.id),
                            tostring(e.t), tostring(curTid),
                            tostring(culpE.id), tostring(culpE.t),
                            tostring(actual)))
                    end
                end
                if cur then
                    combatSeen[e.id] = {
                        hp = cur,
                        retalFrame = (prev and prev.retalFrame)
                            or -RETALIATE_EVERY,
                    }
                end
            end
        end
        ::next_retal::
    end
    end -- per-house retaliate gate

    -- BOMBER FOCUS (user case 2026-09-25): an AI bomber holding a troop
    -- target while an enemy building sits within FOCUS_R ignores the
    -- troops and goes for the base (nearest enemy building). Cooldown per
    -- bomber, readback, arbiter-claimed. Skips assigned roles (a raider
    -- already on economy keeps it). Bombers never intercept as defenders
    -- (Tier-1 filter above) — this is their only SmartAI steering.
    local BOMBER_FOCUS_R = 25
    local BOMBER_FOCUS_EVERY = 300
    do -- per-house focus gate inside
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if not (P.defense or P.raid) then goto next_focus end
        if surrendered[aiHouse] then goto next_focus end
        for _, e in ipairs(units) do
            if e.oh == aiHouse and e.hasPos
                and (AIR_RAIDERS[e.t] or e.k == "aircraft")
                and e.t ~= "V3"
                and e.t ~= "SPYP" and e.t ~= "DMISL" and e.t ~= "CMISL"
                and not isOfficerAssigned(e.id) then
                local fs = focusState[e.id]
                if not fs or frame - (fs.orderedFrame or 0) >= BOMBER_FOCUS_EVERY then
                    local okT, tgt = pcall(e.u.GetTarget, e.u)
                    local curKind = nil
                    if okT and tgt and type(tgt) ~= "function" then
                        local okK, kk = pcall(tgt.GetKind, tgt)
                        if okK then curKind = kk end
                    end
                    if curKind == "building" then goto next_bomber end
                    local best, bestD2 = nil, nil
                    for _, b in ipairs(buildings) do
                        if b.oh and b.oh ~= aiHouse
                            and not allied(aiHouse, b.oh)
                            and not util.is_neutral_house(b.oh)
                            and not util.CIVIL_TYPES[b.t] and b.hasPos then
                            local d2 = dist2(e.x, e.y, b.x, b.y)
                            if d2 <= BOMBER_FOCUS_R * BOMBER_FOCUS_R
                                and (not bestD2 or d2 < bestD2) then
                                best, bestD2 = b, d2
                            end
                        end
                    end
                    if best
                        and tryClaim(e.id, "FOCUS")
                        and orderAttack(e, best.u) then
                        focusState[e.id] = { orderedFrame = frame }
                        local actual = readbackTargetId(e.u)
                        dlog("BOMBER_FOCUS", frame, string.format(
                            "house=%s unit=%s type=%s was=%s now=%s(%s) readback=%s",
                            tostring(aiHouse:GetName()), tostring(e.id),
                            tostring(e.t), tostring(curKind),
                            tostring(best.id), tostring(best.t),
                            tostring(actual)))
                    end
                end
                ::next_bomber::
            end
        end
        ::next_focus::
    end
    end

    -- M2-C3 RAIDER FORCE (first decision-system slice): when home is quiet
    -- (no intruders/breach for raidQuiet frames), idle combat surplus forms
    -- ONE hunter group that snipes enemy economy (refinery > power > tech >
    -- AA > harvester) by value, nearest-tiebreak, id-tiebreak. Unfavourable
    -- contact (hostiles near raid centroid >= members × mult) retreats the
    -- group home instead of dying in place. Members are id-tracked and count
    -- as officer-assigned, so escort/rally/recall stand off them.
    -- Easy preset: raid off (rally only). v1 scope: economy only, no meat.
    do -- per-house raid gate inside
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if not P.raid or not P.raidEvery then goto next_raid end -- easy: raid off
        if surrendered[aiHouse] then
            if raidGroups[aiHouse] then
                raidGroups[aiHouse]:reset()
                raidGroups[aiHouse] = nil
            end
            goto next_raid
        end -- Phase 1: silence
        local aiName = aiHouse:GetName()
        local bx, by, bn = 0, 0, 0
        for _, b in ipairs(buildings) do
            if b.oh == aiHouse and b.hasPos then
                bx, by, bn = bx + b.x, by + b.y, bn + 1
            end
        end
        if bn == 0 then goto next_raid end
        bx, by = bx / bn, by / bn
        -- M3 stance: character-adjusted raid params (a COPY — the shared
        -- preset is never mutated). rst is nil on easy (no character).
        local rst
        P, rst = stanceParams(aiHouse, P, aiName, frame)
        -- M3 counterpunch ready-state: a rusher whose enemy is bled dry
        -- does not wait for quiet — it finishes. Fired in FORM below;
        -- self-resolving (no targets -> STANDDOWN). Two shapes: a weak
        -- field army (1..N combat units), or no army but standing
        -- economy (post-wipe cleanup). Zero units AND zero economy is
        -- NOT weakness, it is absence (fresh start would raid at
        -- frame 30 otherwise) — nothing to hit, no punch.
        local playerCombat, playerEcon = 0, 0
        for _, u in ipairs(units) do
            if u.oh == humanPlayer and u.hasPos
                and (u.k == "unit" or u.k == "infantry"
                    or u.k == "aircraft")
                and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t] and not MCV_TYPES[u.t]
                and not util.CIVIL_TYPES[u.t] then
                playerCombat = playerCombat + 1
            end
        end
        for _, b in ipairs(buildings) do
            if b.oh == humanPlayer and b.hasPos
                and raidTargetValue(b) > 0 then
                playerEcon = playerEcon + 1
            end
        end
        local counterDue = rst == "rusher"
            and (playerCombat >= 1 and playerCombat <= PUNCH_WEAK_N
                or (playerCombat == 0 and playerEcon > 0))
            and frame - (lastCounter[aiHouse] or -PUNCH_COOLDOWN)
                >= PUNCH_COOLDOWN
            and frame >= 6000 -- opening grace: starting armies are not "bled dry"
        local quietSince = frame - (lastThreatFrame[aiHouse] or 0)
        local st = raidState[aiHouse]
        -- Live members, re-resolved from this tick's snapshot.
        local live = {}
        if st and st.members then
            for _, mid in ipairs(st.members) do
                local m = findSnap(units, mid)
                if m and m.oh == aiHouse and m.hasPos then
                    live[#live + 1] = m
                end
            end
        end
        local function raidCentroid(members)
            local cx, cy = 0, 0
            for _, m in ipairs(members) do cx, cy = cx + m.x, cy + m.y end
            return cx / #members, cy / #members
        end
        -- M3 wipe: had a group, none live — a lost engagement.
        if st and st.members and #st.members > 0 and #live == 0 then
            local lv = raidLevel[aiHouse] or 0
            if lv > -1 then
                raidLevel[aiHouse] = lv - 1
                dlog("RAID_WIPE", frame, string.format(
                    "house=%s members=%d level=%d",
                    tostring(aiName), #st.members, lv - 1))
                local alert = string.format(
                    "[AI Commander - %s] Hunter group wiped out!",
                    tostring(aiName))
                Engine.PrintMessage(alert)
                print("[LuaAPI] " .. alert)
            end
        end
        if #live > 0 then
            -- M3 fortunes: evidence-driven escalation. Target gone with
            -- members alive = WIN (level up, force re-pick); member
            -- losses on a tick = bad tick (level down). Capped [-1, +2].
            -- Sold/captured targets count as destroyed — acceptable.
            do
                local lv = raidLevel[aiHouse] or 0
                local tgtGone = st.targetId
                    and not findSnap(units, st.targetId)
                    and not findSnap(buildings, st.targetId)
                if tgtGone then
                    st.targetId = nil
                    if lv < 2 then
                        raidLevel[aiHouse] = lv + 1
                        dlog("RAID_ESCALATE", frame, string.format(
                            "house=%s members=%d level=%d",
                            tostring(aiName), #live, lv + 1))
                        local alert = string.format(
                            "[AI Commander - %s] Raid pays off: "
                            .. "escalating (%d hunters)!",
                            tostring(aiName), #live)
                        Engine.PrintMessage(alert)
                        print("[LuaAPI] " .. alert)
                    end
                end
                local prev = st.prevLive or #live
                if #live < prev then
                    if lv > -1 then
                        raidLevel[aiHouse] = lv - 1
                        dlog("RAID_BLOODIED", frame, string.format(
                            "house=%s members=%d lost=%d level=%d",
                            tostring(aiName), #live, prev - #live,
                            lv - 1))
                        local alert = string.format(
                            "[AI Commander - %s] Raid bloodied: "
                            .. "scaling down.",
                            tostring(aiName))
                        Engine.PrintMessage(alert)
                        print("[LuaAPI] " .. alert)
                    end
                end
                st.prevLive = #live
            end
            -- M2-C5 Director rule #1: home under HIGH threat recalls the
            -- offense — disband to the defense pool (no orders issued;
            -- members re-enter pools by mission state). Re-form needs a
            -- quiet home again. Severity read from this tick's defense
            -- pass (runs earlier), not recomputed here.
            local ewInner = SmartAI.EarlyWarning
                and SmartAI.EarlyWarning.isInner(aiHouse)
            if defSevLevel[aiHouse] == "HIGH" or ewInner then
                dlog("RAID_STANDDOWN", frame, string.format(
                    "house=%s members=%d reason=%s",
                    tostring(aiName), #live,
                    defSevLevel[aiHouse] == "HIGH"
                        and "HOME_HIGH" or "APPROACH_INNER"))
                raidState[aiHouse] = nil
                raidCooldownUntil[aiHouse] = frame + P.raidEvery
                if raidGroups[aiHouse] then
                    raidGroups[aiHouse]:reset()
                    raidGroups[aiHouse] = nil
                end
                goto next_raid
            end
            -- M2-C5 execution layer: sync the ForceGroup (Observe via its
            -- tracker) and let Tactical decide FIGHT vs FLIGHT
            -- (continue/changetarget/find_target vs retreat/disengage).
            -- SmartAI keeps Act: target selection (grudge), claims, logs.
            local grp = raidGroups[aiHouse]
            if not grp then
                grp = ForceGroup.newGroup({
                    id = "raid", radius = 18, pulseEvery = P.scan,
                    -- Raid commitment: the default Tactical thresholds
                    -- (continue 1.5 / retreat 0.7) make raiders turn home
                    -- at near-parity contact before firing at the target
                    -- (live 2026-12-14: ratio 0.68 at GAPOWR -> retreat,
                    -- zero buildings damaged, looped all match). Formation
                    -- gate already refuses hopeless launches; once out,
                    -- only a truly lost fight (<0.45) breaks off.
                    continueRatio = 1.1, retreatRatio = 0.45,
                    getHouse = houseGetter(aiHouse),
                })
                for _, m in ipairs(live) do grp:add_member_by_id(m.id) end
                raidGroups[aiHouse] = grp
            else
                for _, m in ipairs(live) do
                    if not grp:has(m.id) then grp:add_member_by_id(m.id) end
                end
                for _, gid in ipairs(grp:ids()) do
                    if not findSnap(units, gid) then grp:remove_member(gid) end
                end
            end
            grp.tracker:update(frame)
            local snap = Tactical.buildSnapshot(grp.tracker, aiHouse, { radius = 18 })
            -- SmartAI owns target selection (grudge): hand the raid's
            -- current target to the evaluator. Without this the group
            -- sees only its 18-cell radius and sticks at find_target
            -- whenever SmartAI aims beyond it (proven live-shape 28-cell
            -- refinery run). Shape mirrors Tactical's own target records.
            local raidTgt = st.targetId and findSnap(units, st.targetId)
                or findSnap(buildings, st.targetId)
            if raidTgt then
                snap.target = {
                    id = raidTgt.id, kind = raidTgt.k, typeName = raidTgt.t,
                    ownerName = raidTgt.on, hp = raidTgt.hp or 0,
                    maxHp = raidTgt.maxhp or 0, x = raidTgt.x, y = raidTgt.y,
                    dist = 0,
                }
            end
            local res = grp.tactical:reassess(snap, frame)
            if res.changed then
                local met = res.metrics or {}
                -- QUIET (KEEP/QUIET/CUT): transition on decision|reason;
                -- the ratio wiggles every reassessment and is context,
                -- not signal — it rides along but does not trigger.
                dlogChange("GROUP", frame, tostring(aiName) .. "|raid",
                    string.format(
                        "house=%s group=raid decision=%s reason=%s ratio=%s",
                        tostring(aiName), tostring(res.decision),
                        tostring(res.reason),
                        met.ratio and string.format("%.2f", met.ratio) or "nil"),
                    tostring(res.decision) .. "|" .. tostring(res.reason))
            end
            -- Drive the existing group: pick/refresh target, or retreat.
            local rcx, rcy = raidCentroid(live)
            local hostilesNear = 0
            for _, u in ipairs(units) do
                if u.oh and u.oh ~= aiHouse and not allied(aiHouse, u.oh)
                    and not util.is_neutral_house(u.oh)
                    and not util.CIVIL_TYPES[u.t]
                    and DEFENSE_KINDS[u.k] and u.hasPos
                    and dist2(u.x, u.y, rcx, rcy) <= 144 then -- 12 cells
                    hostilesNear = hostilesNear + 1
                end
            end
            -- Fight/flight comes from the Tactical evaluator (C5); the old
            -- headcount rule (hostiles >= members x mult) is retired —
            -- hostilesNear stays as log context only.
            local wantRetreat = (res.decision == "retreat"
                or res.decision == "disengage")
            -- Commitment: a raid already in weapon range of its target
            -- finishes the job unless truly mauled (ratio <= 0.25).
            -- Without this, near-parity contact at the target still
            -- breaks off before destroying the building (live loops
            -- 2026-12-14: retreat at 0.38-0.39 with half the group alive).
            if wantRetreat and st.targetId then
                local tgt = findSnap(units, st.targetId)
                    or findSnap(buildings, st.targetId)
                local ratio = res.metrics and res.metrics.ratio
                if tgt and ratio and ratio > 0.25 then
                    for _, m in ipairs(live) do
                        if dist2(m.x, m.y, tgt.x, tgt.y) <= 100 then
                            wantRetreat = false
                            break
                        end
                    end
                end
            end
            if wantRetreat then
                if not st.retreating
                    or frame - (st.orderedFrame or 0) >= P.raidEvery then
                    local moved = 0
                    for _, m in ipairs(live) do
                        if orderMove(m, math.floor(bx + 0.5), math.floor(by + 0.5)) then
                            moved = moved + 1
                        end
                    end
                    st.retreating = true
                    st.orderedFrame = frame
                    if moved > 0 then
                        dlog("RAID_RETREAT", frame, string.format(
                            "house=%s members=%d hostiles=%d dest=%d,%d",
                            tostring(aiName), #live, hostilesNear,
                            math.floor(bx + 0.5), math.floor(by + 0.5)))
                        local alert = string.format(
                            "[AI Commander - %s] Raid outmatched (%d vs %d): falling back!",
                            tostring(aiName), #live, hostilesNear)
                        Engine.PrintMessage(alert)
                        print("[LuaAPI] " .. alert)
                    end
                end
            else
                -- Best-value economy target within raidRange of home.
                -- M2-C1: value is belief-weighted — candidates owned by a
                -- grudged house score base × grudgeMult. bestNoMem tracks
                -- the winner WITHOUT memory so a flip is provable in-log.
                local best, bestVal, bestD2 = nil, 0, nil
                local bestNoMem, bestNoMemVal, bestNoMemD2 = nil, 0, nil
                local pool = {}
                for _, u in ipairs(units) do pool[#pool + 1] = u end
                for _, b in ipairs(buildings) do pool[#pool + 1] = b end
                for _, cand in ipairs(pool) do
                    if cand.oh and cand.oh ~= aiHouse
                        and not allied(aiHouse, cand.oh)
                        and not util.is_neutral_house(cand.oh)
                        and not util.CIVIL_TYPES[cand.t] and cand.hasPos then
                        local baseV = raidTargetValue(cand)
                        local mult, _ = grudgeMult(aiHouse, cand.oh)
                        local v = baseV * mult
                        if v > 0 and dist2(cand.x, cand.y, bx, by)
                            <= P.raidRange * P.raidRange then
                            local d2 = dist2(cand.x, cand.y, rcx, rcy)
                            if v > bestVal or (v == bestVal
                                and (not bestD2 or d2 < bestD2
                                    or (d2 == bestD2 and cand.id < best.id))) then
                                best, bestVal, bestD2 = cand, v, d2
                            end
                            if baseV > bestNoMemVal or (baseV == bestNoMemVal
                                and (not bestNoMemD2 or d2 < bestNoMemD2
                                    or (d2 == bestNoMemD2 and bestNoMem
                                        and cand.id < bestNoMem.id))) then
                                bestNoMem, bestNoMemVal, bestNoMemD2 =
                                    cand, baseV, d2
                            end
                        end
                    end
                end
                if best then
                    if not st.retreating then
                        -- Holding same target inside refresh window: no re-issue.
                        if st.targetId == best.id
                            and frame - (st.orderedFrame or 0) < P.raidEvery then
                            -- hold: silence
                        else
                            local issued = 0
                            for _, m in ipairs(live) do
                                -- M2-C2: a member claimed earlier this tick
                                -- obeys the higher-priority order instead
                                -- (prevents cross-tick tug-of-war).
                                if not tryClaim(m.id, "RAID") then goto next_raider end
                                if orderAttack(m, best.u) then
                                    issued = issued + 1
                                    local actual = readbackTargetId(m.u)
                                    if actual ~= nil and actual ~= best.id then
                                        dlog("READBACK_MISMATCH", frame, string.format(
                                            "unit=%s expected_target=%s actual_target=%s",
                                            tostring(m.id), tostring(best.id),
                                            tostring(actual)))
                                    end
                                end
                                ::next_raider::
                            end
                            st.targetId = best.id
                            st.orderedFrame = frame
                            if issued > 0 then
                                dlog("RAID_TARGET", frame, string.format(
                                    "house=%s members=%d target=%s type=%s value=%.1f",
                                    tostring(aiName), issued, tostring(best.id),
                                    tostring(best.t), bestVal))
                                -- M2-C1 causal proof: memory changed the winner.
                                -- Visible memory: flips are rare, so the
                                -- player gets told who the AI is avenging.
                                if bestNoMem and bestNoMem.id ~= best.id then
                                    local _, gn = grudgeMult(aiHouse, best.oh)
                                    dlog("BELIEF_EFFECT", frame, string.format(
                                        "house=%s no_mem=%s(%s) with_mem=%s(%s) grudge=%d",
                                        tostring(aiName), tostring(bestNoMem.id),
                                        tostring(bestNoMem.t), tostring(best.id),
                                        tostring(best.t), gn))
                                    local _, ehn =
                                        pcall(best.oh.GetName, best.oh)
                                    local alert = string.format(
                                        "[AI Commander - %s] Avenging past "
                                        .. "raids: hunting %s economy!",
                                        tostring(aiName),
                                        tostring(ehn or best.oh))
                                    Engine.PrintMessage(alert)
                                    print("[LuaAPI] " .. alert)
                                end
                                local alert = string.format(
                                    "[AI Commander - %s] Raid: %d hunter(s) on %s#%s!",
                                    tostring(aiName), issued,
                                    tostring(best.t), tostring(best.id))
                                Engine.PrintMessage(alert)
                                print("[LuaAPI] " .. alert)
                            end
                        end
                    else
                        -- Was retreating, contact cleared: resume hunting.
                        -- Reset the order window: the retreat order must not
                        -- double as attack cooldown (else the group sits out
                        -- a full raidEvery after every fallback).
                        st.retreating = nil
                        st.orderedFrame = 0
                    end
                else
                    -- No economy in range: disband to the idle pool (no wander),
                    -- with a re-form cooldown so FORM/STANDDOWN cannot churn
                    -- every scan while the enemy economy stays out of reach.
                    dlog("RAID_STANDDOWN", frame, string.format(
                        "house=%s members=%d reason=NO_ECONOMY_IN_RANGE",
                        tostring(aiName), #live))
                    raidState[aiHouse] = nil
                    raidCooldownUntil[aiHouse] = frame + P.raidEvery
                    if raidGroups[aiHouse] then
                        raidGroups[aiHouse]:reset()
                        raidGroups[aiHouse] = nil
                    end
                end
            end
        elseif (quietSince >= P.raidQuiet or counterDue)
            and frame >= (raidCooldownUntil[aiHouse] or 0) then
            -- Defense-first: no NEW offensives while a breach is active
            -- this tick (live groups continue unless HIGH; re-form resumes
            -- when the breach lifts). Keeps fresh releases flowing to the
            -- rally instead of being drafted mid-handoff.
            if pendingBreach[aiHouse] then goto next_raid end
            -- Pause RAID_FORM while EarlyWarning is active (incoming push).
            if SmartAI.EarlyWarning
                and SmartAI.EarlyWarning.isActive(aiHouse) then goto next_raid end
            -- Form: idle combat surplus first (ID-ordered, deterministic);
            -- vanilla AI rarely leaves armor idle, so marching-but-not-
            -- fighting units (attacking==false, same strictness as march
            -- recall; actively fighting units are NEVER yanked) fill the
            -- group as second choice. First N overall, idle preferred.
            local pool, march = {}, {}
            for _, u in ipairs(units) do
                if u.oh == aiHouse and u.k == "unit" and u.hasPos
                    and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t] and not MCV_TYPES[u.t]
                    and not ARTILLERY_TYPES[u.t]
                    and not isOfficerAssigned(u.id)
                    and not claimTick[u.id] then -- M2-C2: claimed earlier
                    if u.idle then pool[#pool + 1] = u
                    elseif u.attacking == false then march[#march + 1] = u end
                end
            end
            table.sort(pool, function(a, b)
                -- VALOR: T3 leads the raid (most lethal + most survivable),
                -- ID order inside the tier (deterministic as before).
                local ta = T3_TYPES[a.t] and true or false
                local tb = T3_TYPES[b.t] and true or false
                if ta ~= tb then return ta end
                return a.id < b.id
            end)
            table.sort(march, function(a, b)
                local ta = T3_TYPES[a.t] and true or false
                local tb = T3_TYPES[b.t] and true or false
                if ta ~= tb then return ta end
                return a.id < b.id
            end)
            local idleN = #pool
            -- M3 size: stanced base +/- evidence level (never tiny).
            local effN = raidSizeFor(aiHouse, P)
            for _, m in ipairs(march) do
                if #pool >= effN then break end
                pool[#pool + 1] = m
            end
            -- Formation superiority gate: do not form into a target area
            -- we would instantly retreat from (live 2026-12-14: formed
            -- frame 300 via counterpunch, Tactical ratio 0.69 < 0.7 ->
            -- retreat before firing, looped all match). Estimate local
            -- enemy combat value near the best economy target (same
            -- scoring as the live branch); form only at parity (0.7 =
            -- Tactical retreatRatio), else cooldown and grow.
            local gateOk = true
            local raidHasTarget = false
            if #pool >= (P.raidMin or 3) then
                local bestT, bestTV, bestTD2 = nil, 0, nil
                local candPool = {}
                for _, u in ipairs(units) do candPool[#candPool + 1] = u end
                for _, b in ipairs(buildings) do candPool[#candPool + 1] = b end
                for _, cand in ipairs(candPool) do
                    if cand.oh and cand.oh ~= aiHouse
                        and not allied(aiHouse, cand.oh)
                        and not util.is_neutral_house(cand.oh)
                        and not util.CIVIL_TYPES[cand.t] and cand.hasPos
                        and not (type(cand.t) == "string"
                            and cand.t:sub(1, 2) == "CA") then
                        local mult = grudgeMult(aiHouse, cand.oh)
                        local v = raidTargetValue(cand) * mult
                        if v > 0 and dist2(cand.x, cand.y, bx, by)
                            <= P.raidRange * P.raidRange then
                            local d2 = dist2(cand.x, cand.y, bx, by)
                            if v > bestTV or (v == bestTV
                                and (not bestTD2 or d2 < bestTD2
                                    or (d2 == bestTD2 and bestT and cand.id < bestT.id))) then
                                bestT, bestTV, bestTD2 = cand, v, d2
                            end
                        end
                    end
                end
                if bestT then
                    raidHasTarget = true
                    local raidPow, foePow = 0, 0
                    for i = 1, math.min(effN, #pool) do
                        raidPow = raidPow + (pool[i].cost or 0)
                    end
                    for _, u in ipairs(units) do
                        if u.oh and u.oh ~= aiHouse and not allied(aiHouse, u.oh)
                            and not util.is_neutral_house(u.oh)
                            and not util.CIVIL_TYPES[u.t] and DEFENSE_KINDS[u.k] and u.hasPos
                            and dist2(u.x, u.y, bestT.x, bestT.y) <= 900 then
                            foePow = foePow + (u.cost or 0)
                        end
                    end
                    for _, b in ipairs(buildings) do
                        if b.oh and b.oh ~= aiHouse and not allied(aiHouse, b.oh)
                            and not util.is_neutral_house(b.oh) and b.hasPos
                            and typeIn(DEFENSE_TYPES, b.t)
                            and dist2(b.x, b.y, bestT.x, bestT.y) <= 900 then
                            foePow = foePow + (b.cost or 0)
                        end
                    end
                    if foePow > 0 and raidPow < foePow * 0.7 then
                        gateOk = false
                        raidCooldownUntil[aiHouse] = frame + P.raidEvery
                        dlog("RAID_GATE", frame, string.format(
                            "house=%s target=%s raidPow=%d foePow=%d ratio=%.2f",
                            tostring(aiName), tostring(bestT.t), raidPow, foePow,
                            raidPow / foePow))
                    end
                end
            end
            if gateOk and raidHasTarget and #pool >= (P.raidMin or 3) then
                local members = {}
                for i = 1, math.min(effN, #pool) do
                    members[#members + 1] = pool[i].id
                    claimTick[pool[i].id] = "RAID" -- M2-C2: register picks
                    if SmartAI._assignedSet then
                        SmartAI._assignedSet[pool[i].id] = true
                    end
                end
                raidState[aiHouse] = {
                    members = members, targetId = nil,
                    orderedFrame = 0, formedFrame = frame,
                }
                dlog("RAID_FORM", frame, string.format(
                    "house=%s members=%s quiet=%d idle=%d march=%d size=%d",
                    tostring(aiName), table.concat(members, ","),
                    quietSince, idleN, #members - idleN, effN))
                -- Counterpunch announces itself; normal forms use the
                -- standing banner (never both — one banner per form).
                local counterFired =
                    counterDue and quietSince < P.raidQuiet
                if counterFired then lastCounter[aiHouse] = frame end
                local alert
                if counterFired then
                    alert = string.format(
                        "[AI Commander - %s] Hunter group out (%d): "
                        .. "smells blood, counter-attacking!",
                        tostring(aiName), #members)
                else
                    alert = string.format(
                        "[AI Commander - %s] Hunter group out (%d): "
                        .. "seeking enemy economy!",
                        tostring(aiName), #members)
                end
                Engine.PrintMessage(alert)
                print("[LuaAPI] " .. alert)
            end
            if #pool < (P.raidMin or 3)
                and frame % SMARTAI_CENSUS_EVERY < P.scan then
                dlog("RAID_POOL_SHORT", frame, string.format(
                    "house=%s pool=%d(idle=%d) need=%d quiet=%d",
                    tostring(aiName), #pool, idleN,
                    (P.raidMin or 3), quietSince))
            end
        else
            -- Home not quiet and no live group: throttled wait note so the
            -- next log shows which gate blocks (quiet vs pool vs range).
            if frame % SMARTAI_CENSUS_EVERY < P.scan then
                local poolN, econN = 0, 0
                for _, u in ipairs(units) do
                    if u.oh == aiHouse and u.k == "unit" and u.hasPos
                        and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t] and not MCV_TYPES[u.t]
                        and not ARTILLERY_TYPES[u.t]
                        and not isOfficerAssigned(u.id)
                        and (u.idle or u.attacking == false) then
                        poolN = poolN + 1
                    end
                end
                for _, b in ipairs(buildings) do
                    if b.oh and b.oh ~= aiHouse
                        and not allied(aiHouse, b.oh)
                        and not util.is_neutral_house(b.oh)
                        and not (type(b.t) == "string" and b.t:sub(1, 2) == "CA")
                        and raidTargetValue(b) > 0 and b.hasPos
                        and dist2(b.x, b.y, bx, by)
                            <= P.raidRange * P.raidRange then
                        econN = econN + 1
                    end
                end
                dlog("RAID_STATUS", frame, string.format(
                    "house=%s quiet=%d/%d pool=%d econ_in_range=%d group=%s",
                    tostring(aiName), quietSince, P.raidQuiet,
                    poolN, econN, st and "yes" or "no"))
            end
            if st then raidState[aiHouse] = nil end
        end
        -- MASTERMIND FEINT (hard only): while a raid group is live, one
        -- cheap unit attacks the most visible enemy force elsewhere —
        -- noise on one axis, business on the other. The feint needs an
        -- audience (player combat); without one it is skipped, not
        -- faked. One-shot per cooldown; the feinter is expected to die
        -- (that IS the distraction). Claims RAID (family tier).
        if rst == "rusher" and c4RawDifficulty(aiHouse) == "hard"
            and raidState[aiHouse]
            and raidState[aiHouse].targetId ~= nil
            and frame - (feintState[aiHouse] or -900) >= 900 then
            -- Audience: nearest player combat to the player's own base
            -- centroid (their troops = the attention to fix in place).
            local px, py, pn = 0, 0, 0
            for _, b in ipairs(buildings) do
                if b.oh == humanPlayer and b.hasPos then
                    px, py, pn = px + b.x, py + b.y, pn + 1
                end
            end
            if pn > 0 then
                px, py = px / pn, py / pn
                local tgt, tgtD2
                for _, u in ipairs(units) do
                    if u.oh == humanPlayer and u.hasPos
                        and (u.k == "unit" or u.k == "infantry")
                        and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t]
                        and not MCV_TYPES[u.t]
                        and not util.CIVIL_TYPES[u.t] then
                        local d2 = dist2(u.x, u.y, px, py)
                        if not tgtD2 or d2 < tgtD2 then
                            tgt, tgtD2 = u, d2
                        end
                    end
                end
                if tgt then
                    local feinter, feintCost, feintId
                    for _, u in ipairs(units) do
                        if u.oh == aiHouse and u.k == "unit" and u.hasPos
                            and not HARVESTER_TYPES[u.t] and not SmartAI._NAVAL_TYPES[u.t]
                            and not MCV_TYPES[u.t]
                            and not ARTILLERY_TYPES[u.t]
                            -- VALOR: the feinter is expected to die — never
                            -- spend the precious (vets, half-invested
                            -- near-promotions, T3) as bait. Heroes never
                            -- reach here (infantry kind filter above).
                            and not isPrecious(u)
                            and (u.idle or u.attacking == false)
                            and not isOfficerAssigned(u.id) then
                            local c = u.cost or 0
                            if not feintCost or c < feintCost
                                or (c == feintCost and u.id < feintId) then
                                feinter, feintCost, feintId = u, c, u.id
                            end
                        end
                    end
                    if feinter
                        and tryClaim(feinter.id, "RAID")
                        and orderAttack(feinter, tgt.u) then
                        feintState[aiHouse] = frame
                        diagOrder(frame, "FEINT", feinter, "Attack",
                            string.format("target=%s type=%s",
                                tostring(tgt.id), tostring(tgt.t)))
                        -- Readback (measurement only, no divLogged).
                        local actual = readbackTargetId(feinter.u)
                        if actual ~= nil and actual ~= tgt.id then
                            dlog("READBACK_MISMATCH", frame, string.format(
                                "unit=%s expected_target=%s actual_target=%s",
                                tostring(feinter.id), tostring(tgt.id),
                                tostring(actual)))
                        end
                        local alert = string.format(
                            "[AI Commander - %s] Feint at %s to fix "
                            .. "defenders while hunters work!",
                            tostring(aiName), tostring(tgt.t))
                        Engine.PrintMessage(alert)
                        print("[LuaAPI] " .. alert)
                    end
                end
            end
        end
        ::next_raid::
    end
    end -- per-house raid gate

    -- RETARGET OFFICER (M3 fight-smarter, P.raid family): engaged AI
    -- combat redirected onto better targets WITHOUT moving anyone.
    -- This is the layer for the 100%-engaged match: vanilla owns every
    -- order, but nobody owns the TARGET choice — SmartAI takes it.
    -- SmartAI-held fighters (guard/defense/escort/raid/miner) keep
    -- SmartAI targets; only vanilla-driven fighters are re-aimed, and
    -- only at a CLEAR upgrade (gap) no farther than the current
    -- engagement (+2 slop). Attack-move (no native target) commits at
    -- infantry-grade: any real value takes it. Transition-only +
    -- per-unit cooldown; dlog only (battles are frequent, HUD would
    -- spam — the focus fire itself is the visible proof).
    do -- per-house retarget gate inside
    for _, aiHouse in ipairs(aiHouses) do
        local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
        if not P.raid or surrendered[aiHouse] then goto next_retarget end
        for _, e in ipairs(units) do
            if e.oh == aiHouse and e.hasPos
                and (e.k == "unit" or e.k == "infantry"
                    or e.k == "aircraft")
                and e.attacking == true
                and not HARVESTER_TYPES[e.t] and not SmartAI._NAVAL_TYPES[e.t] and not MCV_TYPES[e.t]
                and not isOfficerAssigned(e.id) then
                local mem = retargetState[e.id]
                if mem and frame - (mem.orderedFrame or 0) < RETARGET_EVERY then
                    -- cooling down: hold current target
                else
                    local curVal, curDist = 0.5, nil
                    local okT, tgt = pcall(e.u.GetTarget, e.u)
                    if okT and tgt ~= nil then
                        local tid = liveId(tgt)
                        local cs = (tid ~= nil)
                            and (findSnap(units, tid)
                                or findSnap(buildings, tid)) or nil
                        if cs ~= nil and cs.hasPos then
                            curVal = retargetValue(cs)
                            curDist = math.sqrt(dist2(e.x, e.y, cs.x, cs.y))
                        else
                            -- Target gone/positionless: vanilla re-acquires.
                            curVal = nil
                        end
                    end
                    if curVal ~= nil then
                        -- Range first: only what is already within reach
                        -- (current engagement +2 slop, or REASSESS_R for
                        -- attack-movers) can win — a far rich target must
                        -- never veto a near good switch, nor cause treks.
                        local reach2
                        if curDist ~= nil then
                            reach2 = (curDist + 2) * (curDist + 2)
                        else
                            reach2 = RETARGET_R * RETARGET_R
                        end
                        local best, bestVal, bestD2 = nil, 0, nil
                        for _, u in ipairs(units) do
                            if u.oh and u.oh ~= aiHouse
                                and not allied(aiHouse, u.oh)
                                and not util.is_neutral_house(u.oh)
                                and not util.CIVIL_TYPES[u.t]
                                and not typeIn(SmartAI._NAVAL_TYPES, u.t)
                                and u.hasPos
                                and (u.k == "unit" or u.k == "infantry"
                                    or u.k == "aircraft") then
                                local d2 = dist2(e.x, e.y, u.x, u.y)
                                if d2 <= reach2 then
                                    local v = retargetValue(u)
                                    if v > bestVal or (v == bestVal
                                        and ((not bestD2 or d2 < bestD2)
                                            or (d2 == bestD2 and best
                                                and u.id < best.id))) then
                                        best, bestVal, bestD2 = u, v, d2
                                    end
                                end
                            end
                        end
                        for _, b in ipairs(buildings) do
                            if b.oh and b.oh ~= aiHouse
                                and not allied(aiHouse, b.oh)
                                and not util.is_neutral_house(b.oh)
                                and not util.CIVIL_TYPES[b.t] and b.hasPos then
                                local d2 = dist2(e.x, e.y, b.x, b.y)
                                if d2 <= reach2 then
                                    local v = retargetValue(b)
                                    if v > bestVal or (v == bestVal
                                        and ((not bestD2 or d2 < bestD2)
                                            or (d2 == bestD2 and best
                                                and b.id < best.id))) then
                                        best, bestVal, bestD2 = b, v, d2
                                    end
                                end
                            end
                        end
                        if best and bestVal >= curVal + RETARGET_GAP then
                            if orderAttack(e, best.u) then
                                retargetState[e.id] = { orderedFrame = frame }
                                diagOrder(frame, "RETARGET", e, "Attack",
                                    string.format(
                                        "from=%.1f to=%s(%s)=%.1f",
                                        curVal, tostring(best.id),
                                        tostring(best.t), bestVal))
                                -- Readback (measurement only, no divLogged).
                                local actual = readbackTargetId(e.u)
                                if actual ~= nil and actual ~= best.id then
                                    dlog("READBACK_MISMATCH", frame,
                                        string.format(
                                            "unit=%s expected_target=%s actual_target=%s",
                                            tostring(e.id),
                                            tostring(best.id),
                                            tostring(actual)))
                                end
                            end
                        end
                    end
                end
            end
        end
        ::next_retarget::
    end
    end -- per-house retarget gate

    -- MoveTo readback pass (overwrite measurement): verdicts tracked
    -- orders, then emits the census line with the commandable-pool
    -- snapshot (the Phase-1 availability probe rides on idle/marching
    -- counts below — no extra scans needed).
    moveReadback(frame, units, dlog)
    if frame - lastMoveStatsFrame >= SMARTAI_CENSUS_EVERY then
        lastMoveStatsFrame = frame
        local idleN, marchN = 0, 0
        for _, aiHouse in ipairs(aiHouses) do
            for _, e in ipairs(units) do
                if e.oh == aiHouse and e.k == "unit" and e.hasPos
                    and not HARVESTER_TYPES[e.t] and not SmartAI._NAVAL_TYPES[e.t]
                    and not MCV_TYPES[e.t]
                    and not ARTILLERY_TYPES[e.t] then
                    if e.idle then
                        idleN = idleN + 1
                    elseif e.attacking == false then
                        marchN = marchN + 1
                    end
                end
            end
        end
        moveStats.idleNow = idleN
        moveStats.marchingNow = marchN
        dlog("MOVE_STATS", frame, string.format(
            "ordered=%d arrived=%d yanked=%d handoff=%d stale=%d idle=%d marching=%d",
            moveStats.ordered, moveStats.arrived, moveStats.yanked,
            moveStats.handoff, moveStats.stale, idleN, marchN))
    end

    -- M2-C2 ARBITER summary: one line per tick that had contested picks —
    -- the visible proof that conflicts are arbitrated, not double-ordered.
    do
        local skipTotal, parts = 0, {}
        for site, c in pairs(arbSkips) do
            skipTotal = skipTotal + c
            parts[#parts + 1] = site .. "=" .. tostring(c)
        end
        if skipTotal > 0 then
            table.sort(parts)
            -- QUIET (KEEP/QUIET/CUT): same skip-set every tick is one
            -- fact; on-change + heartbeat.
            dlogChange("ARBITER", frame, "global",
                "skips " .. table.concat(parts, " "))
        end
    end

    -- [SMARTAI][CENSUS] (diagnostic only): AI-house roster with id /
    -- owner / type / kind / pos, throttled, capped — answers "who exists
    -- under which house" without touching the target_reselect [M14.1]
    -- player-side census. Built from this tick's snapshot: zero extra
    -- native calls.
    if frame - lastCensusFrame >= SMARTAI_CENSUS_EVERY then
        lastCensusFrame = frame
        local parts, total = {}, 0
        for _, aiHouse in ipairs(aiHouses) do
            local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
            for _, e in ipairs(units) do
                if e.oh == aiHouse then
                    total = total + 1
                    if #parts < 40 and e.hasPos then
                        parts[#parts + 1] = string.format("%d:%s:%s:%s@%d,%d",
                            e.id, tostring(e.on), tostring(e.t),
                            tostring(e.k), e.x, e.y)
                    end
                end
            end
        end
        -- QUIET (KEEP/QUIET/CUT): roster dumps repeat verbatim while
        -- nothing changes; on-change + heartbeat.
        dlogChange("CENSUS", frame, "global", string.format("ai_units=%d :: %s%s", total,
            table.concat(parts, " "), total > #parts and " (+" .. (total - #parts) .. " more)" or ""))
        -- [SMARTAI][BASE] (diagnostic only, same gate): per-AI-house base
        -- state — buildings with HP, unit count, power, credits. Read-only;
        -- answers "what does the base still have" for defeat analysis.
        -- No defeat flags exist in LuaAPI (see SURRENDER_CONDITIONS_RESEARCH).
        for _, aiHouse in ipairs(aiHouses) do
            local P = paramsFor(aiHouse) -- per-house preset (Beta M1)
            local bp, shown, bn = {}, 0, 0
            for _, b in ipairs(buildings) do
                if b.oh == aiHouse then
                    bn = bn + 1
                    if shown < 30 then
                        shown = shown + 1
                        local hp = (b.hp ~= nil and b.maxhp ~= nil and b.maxhp > 0)
                            and string.format("%d/%d", b.hp, b.maxhp) or "?"
                        bp[#bp + 1] = string.format("%d:%s:%s@%d,%d",
                            b.id, tostring(b.t), hp,
                            b.hasPos and b.x or -1, b.hasPos and b.y or -1)
                    end
                end
            end
            local un = 0
            for _, e in ipairs(units) do
                if e.oh == aiHouse then un = un + 1 end
            end
            local okPo, po = pcall(aiHouse.GetPowerOutput, aiHouse)
            local okPd, pd = pcall(aiHouse.GetPowerDrain, aiHouse)
            local okCr, cr = pcall(aiHouse.GetCredits, aiHouse)
            -- QUIET (KEEP/QUIET/CUT): same gate as CENSUS; on-change +
            -- heartbeat per house.
            dlogChange("BASE", frame, tostring(aiHouse:GetName()), string.format(
                "house=%s blds=%d units=%d power=%s/%s credits=%s :: %s%s",
                tostring(aiHouse:GetName()), bn, un,
                (okPo and type(po) == "number") and tostring(math.floor(po)) or "?",
                (okPd and type(pd) == "number") and tostring(math.floor(pd)) or "?",
                (okCr and type(cr) == "number") and tostring(math.floor(cr)) or "?",
                table.concat(bp, " "), bn > shown and " (+" .. (bn - shown) .. " more)" or ""))
        end
    end

    -- Officer state hygiene: drop principals that vanished; release
    -- stand-down escorts (Commander breach priority) with one log line.
    for id, st in pairs(escortState) do
        if not v3ids[id] then
            escortState[id] = nil
        elseif st.standDown then
            if st.guards and #st.guards > 0 then
                local alert = string.format(
                    "[AI Commander - %s] V3#%s escort released: base breach priority.",
                    tostring(st.houseName or "?"), tostring(id))
                Engine.PrintMessage(alert)
                print("[LuaAPI] " .. alert)
            end
            escortState[id] = nil
        end
    end
    for id in pairs(garrisonState) do
        if not defids[id] then garrisonState[id] = nil end
    end
    for id in pairs(recallState) do
        if not seenNow[id] then recallState[id] = nil end
    end
    for id, ds in pairs(defenseState) do
        local tgt = findSnap(units, ds.targetId)
        local defAlive = seenNow[id]
        if not defAlive or not tgt then
            -- M2-C4 ADAPT: Observe result. An assignment that ends here is a
            -- resolved episode. Only an UNRESOLVED one counts: a live
            -- defender still fighting is not yet a win and not yet a loss.
            -- Defender gone + intruder alive = loss (we traded and lost);
            -- defender alive + intruder gone = win; both gone = draw, neither.
            if ds.house and not surrendered[ds.house] then
                local e2 = dEff[ds.house]
                if not e2 then
                    e2 = { w = 0, l = 0, streak = 0, seenWin = {},
                           seenLoss = {}, seenDraw = {} }
                    dEff[ds.house] = e2
                end
                -- ONE credit per engagement, in BOTH directions. Two defenders
                -- dying on one intruder is ONE failed contact, not two: letting
                -- it count twice would reach streak=2 inside a single fight,
                -- which contradicts the stated rationale ("a single loss can
                -- be a cornered unit; two in a row is a signal"). Unit ids are
                -- not recycled in RA2, so targetId identifies the engagement
                -- for the whole match.
                --
                -- Per HOUSE: the dedup memory lives on the house ledger
                -- (dEff[house].seen*), so one intruder fought by two houses is
                -- an independent contact for each of them, while one intruder
                -- cannot be credited twice for the same house.
                --
                -- The memory MUST be a set, not a single "last target" slot.
                -- This loop resolves every defence record in ONE pass, so
                -- records for two different intruders interleave freely in
                -- pairs() order. With a single slot, the sequence
                --     [d1 -> t1]  [d2 -> t2]  [d3 -> t1]
                -- credits t1 twice: resolving d2 overwrites the slot with t2,
                -- so d3 no longer recognises t1 as already settled. That was
                -- observed live in the harness as w=2 then w=4 for the same
                -- intruder inside a single frame.
                --
                -- KNOWN LIMIT, deliberate: a defender that dies AFTER the
                -- threat is already dead is not a defensive failure, and its
                -- record is gone by then, so it is not counted at all. Only
                -- "defender died while the intruder lived" counts against us.
                --
                -- `emit` marks the record that FIRST resolves this target.
                -- Later defenders still attached to the same intruder are
                -- duplicates of one contact: no ledger credit and no event.
                local outcome, emit
                if not defAlive and tgt then
                    outcome = "LOSE"
                    local seen = e2.seenLoss
                    if not seen then seen = {}; e2.seenLoss = seen end
                    if not seen[ds.targetId] then
                        seen[ds.targetId] = true
                        e2.l = e2.l + 1
                        e2.streak = e2.streak + 1
                        dEffStats.l = dEffStats.l + 1
                        emit = true
                    end
                elseif defAlive and not tgt then
                    outcome = "WIN"
                    local seen = e2.seenWin
                    if not seen then seen = {}; e2.seenWin = seen end
                    if not seen[ds.targetId] then
                        seen[ds.targetId] = true
                        e2.w = e2.w + 1
                        e2.streak = 0 -- adaptation stands down on a win
                        dEffStats.w = dEffStats.w + 1
                        emit = true
                    end
                else
                    outcome = "DRAW" -- both gone: no w/l credit, but visible
                    local seen = e2.seenDraw
                    if not seen then seen = {}; e2.seenDraw = seen end
                    emit = not seen[ds.targetId]
                    if emit then
                        seen[ds.targetId] = true
                        dEffStats.draw = dEffStats.draw + 1
                    end
                end
                if emit then
                    -- EVENT, not a state: unthrottled, so the Act -> Observe
                    -- chain is readable line by line. The streak travels with
                    -- the event, so the streak progression is visible without
                    -- waiting for the next census. Exactly one event per
                    -- resolved contact.
                    dlog("CONTACT", frame, string.format(
                        "house=%s outcome=%s defender=%s intruder=%s "
                            .. "w=%d l=%d streak=%d armed=%s",
                        tostring(ds.house:GetName()), outcome, tostring(id),
                        tostring(ds.targetId), e2.w, e2.l, e2.streak,
                        tostring(e2.streak >= ADAPT_STREAK_TRIGGER)))
                end
            end
            defenseState[id] = nil -- defender or target gone: release
            -- Phase 1: drop the native lease with the record (live unit:
            -- Release by userdata; dead unit: nothing to release — the
            -- hook's UID check drops the stale lease on pointer reuse).
            if defAlive and TargetLease then
                local def = findSnap(units, id)
                if def and def.u then TargetLease.Release(def.u) end
            end
        end
    end
    for id in pairs(focusState) do
        if not seenNow[id] then focusState[id] = nil end -- bomber gone
    end
    for id in pairs(radEvacState) do
        if not seenNow[id] then radEvacState[id] = nil end -- evacuee gone
    end
    for id in pairs(minerState) do
        if not seenNow[id] then minerState[id] = nil end -- miner gone
    end
    for id in pairs(retargetState) do
        if not seenNow[id] then retargetState[id] = nil end -- fighter gone
    end
    for id in pairs(kiteHud) do
        if not seenNow[id] then kiteHud[id] = nil end -- principal gone
    end
    -- NOTE: birthScan/birthViol are deliberately NOT pruned here. A
    -- building flickering out of one scan (validation hiccup) and back
    -- must keep its original birth, or a legal building would be
    -- reborn-violated. Ids are never recycled, so a true rebuild is a
    -- new id with a new birth anyway; memory is bounded by buildings
    -- ever seen (hundreds).
    for h, rst in pairs(raidState) do
        if rst.members then
            local kept = {}
            for _, mid in ipairs(rst.members) do
                if seenNow[mid] then kept[#kept + 1] = mid end
            end
            if #kept == 0 then
                raidState[h] = nil -- group wiped: release
            else
                rst.members = kept
                if rst.targetId and not findSnap(units, rst.targetId)
                    and not findSnap(buildings, rst.targetId) then
                    rst.targetId = nil -- target gone: re-pick next tick
                end
            end
        else
            raidState[h] = nil
        end
    end
    local houseSet = {}
    for _, h in ipairs(aiHouses) do houseSet[h] = true end
    for h in pairs(cmdState) do
        if not houseSet[h] then cmdState[h] = nil end
    end
    for h in pairs(rallyState) do
        if not houseSet[h] then rallyState[h] = nil end
    end
    for _, rs in pairs(rallyState) do
        if rs.ids then
            for id in pairs(rs.ids) do
                if not seenNow[id] then rs.ids[id] = nil end
            end
        end
    end
    for h in pairs(intruderSeen) do
        if not houseSet[h] then intruderSeen[h] = nil end
    end
    for h in pairs(raidState) do
        if not houseSet[h] then raidState[h] = nil end
    end
    for h in pairs(lastThreatFrame) do
        if not houseSet[h] then lastThreatFrame[h] = nil end
    end
    for h in pairs(raidCooldownUntil) do
        if not houseSet[h] then raidCooldownUntil[h] = nil end
    end
    for h in pairs(raidGroups) do
        if not houseSet[h] or not raidState[h] then
            if raidGroups[h] then raidGroups[h]:reset() end
            raidGroups[h] = nil
        end
    end
end

-- Test-only inspector (harnesses only): read-only access to internal
-- tables/functions used by the basic regression suite. Never mutate.
function SmartAI.TestInspect()
    return {
        params = params, paramsFor = paramsFor, presets = PRESETS,
        c4diagScan = c4diagScan, c4diagLine = c4diagLine,
        ndHeavy = SmartAI._ND_HEAVY, ndMil = SmartAI._ND_MIL,
        raidRefinery = RAID_REFINERY, raidPower = RAID_POWER,
        raidTech = RAID_TECH, buildPlan = SmartAI._BUILD_PLAN,
        defenseTypes = DEFENSE_TYPES,
        navalTypes = SmartAI._NAVAL_TYPES,
        swTypes = SmartAI._SW_TYPES,
        garrisonTypes = SmartAI._GARRISON_TYPES,
        earlyWarning = SmartAI.EarlyWarning,
        isCoreBaseBuilding = SmartAI.isCoreBaseBuilding,
        garrisonHeld = SmartAI._garrisonHeld,
    }
end

return SmartAI
