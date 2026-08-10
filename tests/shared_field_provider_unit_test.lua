-- Generic shared-field provider contract. No MMO or transport is present.
local failures, checks = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; io.stderr:write("FAIL: " .. label .. "\n") end
end
local function eq(a, b, label)
  check(a == b, label .. " (got " .. tostring(a) .. ", want " .. tostring(b) .. ")")
end

local STATE = { AVAILABLE = "AVAILABLE", REMOVED = "REMOVED" }
local BSTATE = { IDLE = "IDLE", ALERT = "ALERT", CHASING = "CHASING",
  BATTLE_PENDING = "BATTLE_PENDING", CHASE_START = "CHASE_START",
  PLAYER_DETECTED = "PLAYER_DETECTED" }
local modules = {
  config = { STATE = STATE }, luminance_sheet = {},
  surface = { GRASS = "GRASS", WATER = "WATER", CAVE = "CAVE" },
  movement = { stop = function(entity)
    entity.moving, entity.targetX, entity.targetY = false, nil, nil
  end, beginStep = function(entity, x, y, opts)
    entity.moving, entity.targetX, entity.targetY = true, x, y
    entity.facing, entity.sharedDuration = opts.facing, opts.duration
    return true
  end },
  behavior = {
    STATE = BSTATE,
    IDLE_LOOK = "IDLE_LOOK", GRASS_WANDER = "GRASS_WANDER",
    AGGRESSIVE = "AGGRESSIVE", HIDDEN_GRASS = "HIDDEN_GRASS",
    HIDDEN_CAVE = "HIDDEN_CAVE", WATER_IDLE = "WATER_IDLE",
    WATER_WANDER = "WATER_WANDER", WATER_AGGRESSIVE = "WATER_AGGRESSIVE",
    SAFARI_IDLE = "SAFARI_IDLE", SAFARI_WANDER = "SAFARI_WANDER",
    SAFARI_FLEE = "SAFARI_FLEE",
    isHidden = function() return false end,
    isAggressive = function(value) return value == "AGGRESSIVE" end,
    clearAggro = function(entity)
      entity.behaviorState.state = BSTATE.IDLE
      entity.behaviorState.chasing = false
      entity.behaviorState.aggroTargetId = nil
      entity.alertIcon = false
    end,
    clearSafariFlee = function() end,
  },
  grass = {}, encounter_pick = {}, encounter_index = {}, spawn_state = {},
  debug_log = {}, diagnostics = {}, spawn_regions = {}, voxel_adapter = {},
  spawn_fx = {}, water_spawn = {}, animated_sprites = {}, cell_occupancy = {},
  followers_water_compat = {}, cave_reachability = {},
  safari_compat = { STATUS = { INACTIVE = "INACTIVE" } },
}
local V = { require = function(name) return assert(modules[name], name) end }
local SpawnLogic = assert(loadfile("lib/spawn_logic.lua"))(V)

local function row(id, x)
  return { id = id, map = "ROUTE_1", species = "PIDGEY", level = 3,
    x = x or 5, y = 7, facing = "down", behavior = "IDLE_LOOK",
    surface = "GRASS", kind = "grass" }
end
local valid = { map = "ROUTE_1", revision = 1, localAuthority = false,
  localPlayerId = "ann", spawns = { row("one") } }
local normalized, err = SpawnLogic.normalizeSharedFieldSnapshot(valid)
check(normalized ~= nil, "accepts a bounded normalized snapshot: " .. tostring(err))
eq(normalized.spawns[1].id, "one", "preserves stable id")
check(SpawnLogic.normalizeSharedFieldSnapshot({ map = "ROUTE_1", spawns = {
  row("same"), row("same") } }) == nil, "rejects duplicate stable ids")
local tooMany = { map = "ROUTE_1", spawns = {} }
for i = 1, 65 do tooMany.spawns[i] = row("id_" .. i) end
check(SpawnLogic.normalizeSharedFieldSnapshot(tooMany) == nil,
  "rejects oversized snapshots")
local bad = { map = "ROUTE_1", spawns = { row("bad") } }
bad.spawns[1].x = 1.5
check(SpawnLogic.normalizeSharedFieldSnapshot(bad) == nil,
  "rejects non-integral coordinates")
local unknownBehavior = { map = "ROUTE_1", spawns = { row("odd") } }
unknownBehavior.spawns[1].behavior = "EXECUTE_ARBITRARY_BEHAVIOR"
check(SpawnLogic.normalizeSharedFieldSnapshot(unknownBehavior) == nil,
  "rejects behavior outside Wilds' state machine")

local occupancy = {
  releaseEntity = function() end, isOccupied = function() return false end,
  isReserved = function() return false end,
}
local logic = setmetatable({
  activeMapId = "ROUTE_1", _residentFieldRevision = 0,
  _residentFieldCache = {}, _residentFieldDeferred = {},
  _sharedFieldRevisions = {}, _sharedFieldSignatures = {},
  _sharedFieldSnapshots = {}, byMap = { ROUTE_1 = { "old" } },
  spawns = { old = { id = "old", mapId = "ROUTE_1", species = "RATTATA",
    level = 2, x = 1, y = 1, behavior = "IDLE_LOOK", surface = "GRASS",
    state = STATE.AVAILABLE } },
  entities = { old = { cellX = 1, cellY = 1, facing = "down",
    behaviorState = { state = BSTATE.IDLE } } }, occupancy = occupancy,
  mod = { world = { game = {} }, log = { info = function() end } },
}, { __index = SpawnLogic })
function logic:rebuildOccupancy() return occupancy end
function logic:_recountRegions() end
function logic:_despawn(id)
  self.spawns[id], self.entities[id] = nil, nil
  for i = #self.byMap.ROUTE_1, 1, -1 do
    if self.byMap.ROUTE_1[i] == id then table.remove(self.byMap.ROUTE_1, i) end
  end
end
function logic:trySpawn(_, opts)
  self.spawns[opts.id] = { id = opts.id, mapId = "ROUTE_1",
    species = opts.species, level = opts.level, x = opts.x, y = opts.y,
    behavior = opts.behavior, surface = "GRASS", state = STATE.AVAILABLE }
  self.entities[opts.id] = { cellX = opts.x, cellY = opts.y,
    facing = "down", behaviorState = { state = BSTATE.IDLE } }
  self.byMap.ROUTE_1[#self.byMap.ROUTE_1 + 1] = opts.id
  return self.spawns[opts.id]
end
function logic:trySpawnWater(_, opts) return self:trySpawn(nil, opts) end

local claimCalls = 0
local provider = {
  claim = function(_, map, id)
    claimCalls = claimCalls + 1
    return map == "ROUTE_1" and id == "one"
  end,
  targets = function() return {
    { id = "ann", x = 4, y = 7, localPlayer = true },
    { id = "air", x = 5, y = 7, airborne = true },
  } end,
  acceptContact = function(_, map, id, target)
    return map == "ROUTE_1" and id == "one" and target == "ann"
  end,
}
check(not logic:setSharedFieldProvider({}), "rejects a provider without atomic claim")
check(logic:setSharedFieldProvider(provider), "registers a transport-neutral provider")
local ok, why = logic:applySharedFieldSnapshot(valid)
check(ok, "applies provider snapshot: " .. tostring(why))
eq(logic.spawns.old, nil, "removes a non-canonical local row")
check(logic.spawns.one ~= nil, "materializes canonical stable row")
eq(#logic:sharedAggroTargets("ROUTE_1"), 0,
  "replica never chooses authoritative targets")

local authority = { map = "ROUTE_1", revision = 2, localAuthority = true,
  localPlayerId = "ann", spawns = { row("one", 6) } }
check(logic:applySharedFieldSnapshot(authority), "promotes local authority")
eq(#logic:sharedAggroTargets("ROUTE_1"), 1,
  "provider targets are bounded and airborne targets filtered")
local replicaMove = { map = "ROUTE_1", revision = 3, localAuthority = false,
  localPlayerId = "ann", spawns = { row("one", 7) } }
check(logic:applySharedFieldSnapshot(replicaMove), "returns to replica presentation")
eq(logic.entities.one.cellX, 6, "adjacent replica update keeps its takeoff cell")
eq(logic.entities.one.targetX, 7, "adjacent replica update interpolates to authority")
eq(logic.entities.one.sharedDuration, 0.42, "interpolation matches publish cadence")
local stale = { map = "ROUTE_1", revision = 1, spawns = {} }
local staleOk, staleWhy = logic:applySharedFieldSnapshot(stale)
check(staleOk and staleWhy == "stale", "ignores stale revisions")
local conflict = { map = "ROUTE_1", revision = 3, localAuthority = true,
  spawns = { row("different") } }
local conflictOk, conflictWhy = logic:applySharedFieldSnapshot(conflict)
check(not conflictOk and conflictWhy == "conflicting revision",
  "rejects same-revision mutation")
local offMap = { map = "ROUTE_2", revision = 1, localAuthority = false,
  spawns = { row("neighbor") } }
offMap.spawns[1].map = "ROUTE_2"
local offOk, offWhy = logic:applySharedFieldSnapshot(offMap)
check(offOk and offWhy == "cached", "off-map canonical population is cached only")
check(logic.spawns.neighbor == nil, "off-map import never enters collision entities")

local claimRecord = logic.spawns.one
logic.pendingBattle = nil
check(logic:_startBattle(claimRecord), "contact enters provider claim-pending")
eq(claimCalls, 1, "claims an exact stable id once")
local released = false
logic._startBattle = function(_, record, granted)
  released = granted == true and record.id == "one"
  return released
end
check(logic:grantSharedFieldContact("ROUTE_1", "one"),
  "matching grant releases the pending claim")
check(released, "grant bypasses a second provider claim")
eq(logic.pendingSharedClaim, nil, "grant cannot be replayed")

logic.pendingSharedClaim = { map = "ROUTE_1", id = "one", record = claimRecord }
logic.entities.one = { behaviorState = { state = BSTATE.BATTLE_PENDING,
  battlePending = true } }
check(logic:denySharedFieldContact("ROUTE_1", "one"),
  "denial releases the matching pending claim")
eq(logic.entities.one.behaviorState.state, BSTATE.IDLE,
  "denial returns the entity to ordinary behavior")

logic._sharedFieldActive = true
logic._sharedFieldAuthority = false
check(logic:clearSharedFieldProvider(), "disconnect returns to solo lifecycle")
eq(logic._sharedFieldActive, false, "shared AI gate is removed")
check(logic._sharedFieldProvider == nil, "provider reference is released")

if failures > 0 then os.exit(1) end
print(string.format("%d/%d checks passed (shared field provider)", checks, checks))
