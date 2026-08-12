-- Shared roaming-wild import/export proof surface.
-- Run from the mod root: lua tests/shared_field_unit_test.lua
local failures, checks = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; io.stderr:write("FAIL: " .. label .. "\n") end
end
local function eq(a, b, label)
  check(a == b, label .. " (got " .. tostring(a) .. ", want " .. tostring(b) .. ")")
end

local STATE = { AVAILABLE = "AVAILABLE", REMOVED = "REMOVED",
  ENCOUNTER_STARTING = "ENCOUNTER_STARTING", IN_BATTLE = "IN_BATTLE" }
local BSTATE = { IDLE = "IDLE", ALERT = "ALERT", PLAYER_DETECTED = "PLAYER_DETECTED",
  CHASE_START = "CHASE_START", CHASING = "CHASING", BATTLE_PENDING = "BATTLE_PENDING" }
local modules = {
  config = { STATE = STATE },
  luminance_sheet = {
    pathFor = function(path) return path end,
    submergedFor = function(path) return path end,
  },
  surface = { GRASS = "GRASS", WATER = "WATER" },
  movement = { stop = function(entity)
    entity.moving, entity.targetX, entity.targetY = false, nil, nil
  end },
  behavior = {
    STATE = BSTATE,
    isHidden = function(value)
      return value == "HIDDEN_GRASS" or value == "HIDDEN_CAVE"
    end,
    isAggressive = function(value)
      return value == "AGGRESSIVE" or value == "WATER_AGGRESSIVE"
    end,
    clearAggro = function(entity)
      entity.behaviorState.state = BSTATE.IDLE
      entity.behaviorState.chasing = false
      entity.behaviorState.aggroTargetId = nil
      entity.alertIcon = false
    end,
    clearSafariFlee = function() end,
  }, grass = {}, encounter_pick = {}, encounter_index = {},
  spawn_state = {}, debug_log = {}, diagnostics = {}, spawn_regions = {},
  voxel_adapter = {}, spawn_fx = {}, water_spawn = {}, animated_sprites = {},
  cell_occupancy = {}, followers_water_compat = {}, cave_reachability = {},
  campaign_admission = { admit = function() return true end },
  safari_compat = {
    STATUS = { INACTIVE = "INACTIVE", ACTIVE = "ACTIVE", FALLBACK_VANILLA = "FALLBACK" },
    status = function() return "INACTIVE" end,
    isSafariMap = function() return false end,
  },
}
local V = { require = function(name) return assert(modules[name], name) end }
local SpawnLogic = assert(loadfile("lib/spawn_logic.lua"))(V)

local stopped = 0
modules.movement.stop = function(entity)
  stopped = stopped + 1
  entity.moving, entity.targetX, entity.targetY = false, nil, nil
end
modules.movement.beginStep = function(entity, x, y, opts)
  entity.moving, entity.targetX, entity.targetY = true, x, y
  entity.facing, entity.sharedDuration = opts.facing, opts.duration
  return true
end

local logic = setmetatable({
  activeMapId = "ROUTE_1", _sharedFieldRevision = 1,
  byMap = { ROUTE_1 = { "wild_1", "old" } },
  spawns = {
    wild_1 = { id = "wild_1", mapId = "ROUTE_1", species = "PIDGEY", level = 3,
      x = 8, y = 7, facing = "down", behavior = "GRASS_WANDER",
      surface = "GRASS", encounterKind = "grass", state = STATE.AVAILABLE },
    old = { id = "old", mapId = "ROUTE_1", species = "RATTATA", level = 2,
      x = 2, y = 2, facing = "down", behavior = "IDLE_LOOK",
      surface = "GRASS", encounterKind = "grass", state = STATE.AVAILABLE },
  },
  entities = {
    wild_1 = { cellX = 9, cellY = 7, facing = "left", moving = true },
    old = { cellX = 2, cellY = 2, facing = "down" },
  },
  occupancy = {
    releaseEntity = function() end,
    isOccupied = function(self, x, y) return self.blockX == x and self.blockY == y end,
    isReserved = function() return false end,
  },
  mod = { world = { game = {} } },
}, { __index = SpawnLogic })

function logic:_despawn(id)
  self.spawns[id], self.entities[id] = nil, nil
  for i = #self.byMap.ROUTE_1, 1, -1 do
    if self.byMap.ROUTE_1[i] == id then table.remove(self.byMap.ROUTE_1, i) end
  end
end
function logic:trySpawn(_, opts)
  if self.blockImportId == opts.id then return nil, "occupied" end
  local record = { id = opts.id, mapId = self.activeMapId, species = opts.species,
    level = opts.level, x = opts.x, y = opts.y, facing = "down",
    behavior = opts.behavior, surface = "GRASS", encounterKind = opts.encounterKind,
    state = STATE.AVAILABLE }
  self.spawns[opts.id] = record
  self.entities[opts.id] = { cellX = opts.x, cellY = opts.y, facing = "down" }
  self.byMap.ROUTE_1[#self.byMap.ROUTE_1 + 1] = opts.id
  return record
end
function logic:trySpawnWater(_, opts) return self:trySpawn(nil, opts) end
function logic:rebuildOccupancy() return self.occupancy end
function logic:_recountRegions() end

local exported = logic:sharedFieldSnapshot()
eq(#exported.spawns, 2, "exports the complete available population")
eq(exported.spawns[2].id == "wild_1" and exported.spawns[2].x or nil, 9,
   "exports a moving entity's live cell under its stable id")

local canonical = { map = "ROUTE_1", revision = 2, localAuthority = true, spawns = {
  { id = "wild_1", map = "ROUTE_1", species = "PIDGEY", level = 3,
    x = 10, y = 7, facing = "right", behavior = "GRASS_WANDER",
    surface = "GRASS", kind = "grass" },
  { id = "new", map = "ROUTE_1", species = "SPEAROW", level = 4,
    x = 14, y = 7, facing = "down", behavior = "IDLE_LOOK",
    surface = "GRASS", kind = "grass" },
} }
local ok, err = logic:applySharedFieldSnapshot(canonical)
check(ok, "applies a valid canonical snapshot: " .. tostring(err))
eq(logic.spawns.old, nil, "removes records absent from the canonical revision")
check(logic.entities.wild_1 ~= nil, "retains the unchanged stable entity identity")
eq(logic.entities.wild_1.cellX, 10, "reconciles its canonical position in place")
eq(stopped, 1, "cancels only the moved entity's stale local movement")
check(logic.spawns.new ~= nil, "materializes a newly canonical stable spawn")
eq(logic._sharedFieldRevision, 2, "records the applied revision")

local sameEntity = logic.entities.wild_1
logic:applySharedFieldSnapshot(canonical)
check(logic.entities.wild_1 == sameEntity, "duplicate import is idempotent")
local stale = { map = "ROUTE_1", revision = 1, spawns = {} }
logic:applySharedFieldSnapshot(stale)
check(logic.entities.wild_1 == sameEntity, "a stale import cannot erase newer state")

local replica = { map = "ROUTE_1", revision = 3, localAuthority = false, spawns = {
  { id = "wild_1", map = "ROUTE_1", species = "PIDGEY", level = 3,
    x = 11, y = 7, facing = "right", behavior = "GRASS_WANDER",
    surface = "GRASS", kind = "grass" },
  { id = "new", map = "ROUTE_1", species = "SPEAROW", level = 4,
    x = 14, y = 7, facing = "down", behavior = "IDLE_LOOK",
    surface = "GRASS", kind = "grass" },
} }
logic:applySharedFieldSnapshot(replica)
eq(logic.entities.wild_1.cellX, 10,
   "a replica retains its takeoff cell while a canonical step animates")
eq(logic.entities.wild_1.targetX, 11,
   "and interpolates toward the authority's adjacent landing cell")
eq(logic.entities.wild_1.sharedDuration, 0.42,
   "within the snapshot cadence rather than teleporting")

logic.occupancy.blockX, logic.occupancy.blockY = 12, 7
logic.blockImportId = "blocked_new"
local obstructed = { map = "ROUTE_1", revision = 4, localAuthority = false, spawns = {
  { id = "wild_1", map = "ROUTE_1", species = "PIDGEY", level = 3,
    x = 12, y = 7, facing = "right", behavior = "GRASS_WANDER",
    surface = "GRASS", kind = "grass" },
  { id = "new", map = "ROUTE_1", species = "SPEAROW", level = 4,
    x = 14, y = 7, facing = "down", behavior = "IDLE_LOOK",
    surface = "GRASS", kind = "grass" },
  { id = "blocked_new", map = "ROUTE_1", species = "RATTATA", level = 2,
    x = 15, y = 7, facing = "left", behavior = "IDLE_LOOK",
    surface = "GRASS", kind = "grass" },
} }
local deferredOk, deferredWhy = logic:applySharedFieldSnapshot(obstructed)
check(deferredOk and deferredWhy == "deferred",
      "an occupied client-local tile defers rows without rejecting the revision")
eq(logic.spawns.wild_1.x, 11,
   "a blocked canonical move retains its last collision-safe position")
eq(logic.spawns.blocked_new, nil,
   "a blocked canonical import is not overlapped onto a local entity")
eq(logic._sharedFieldRevision, 4,
   "the canonical revision is retained while local placement is deferred")
logic.occupancy.blockX, logic.occupancy.blockY = nil, nil
logic.blockImportId = nil
eq(logic:retrySharedFieldDeferred(), 2,
   "all deferred rows materialize once their client-local obstructions clear")
eq(logic.spawns.wild_1.x, 12, "the deferred move reaches its canonical cell")
check(logic.spawns.blocked_new ~= nil,
      "the deferred stable spawn materializes without a new snapshot")

logic:trySpawn(nil, { id = "angry", species = "SPEAROW", level = 5,
  x = 16, y = 7, behavior = "AGGRESSIVE", encounterKind = "grass" })
logic.spawns.angry.behavior = "AGGRESSIVE"
logic.entities.angry.behavior = "AGGRESSIVE"
logic.entities.angry.behaviorState = {
  state = BSTATE.CHASING, chasing = true, aggroTargetId = "bob",
}
local aggroExport = logic:sharedFieldSnapshot()
local aggroRow
for _, row in ipairs(aggroExport.spawns) do
  if row.id == "angry" then aggroRow = row end
end
eq(aggroRow.target, "bob", "authority export preserves the selected trainer")
eq(aggroRow.aggro, "CHASE", "authority export preserves the chase phase")

local acceptedContacts = 0
logic.mod.world.game.mods = { exports = { rby_mmo = {
  canAcceptSharedWildContact = function(map, id, target)
    return map == "ROUTE_1" and id == "angry" and target == "ann"
  end,
} } }
logic._startBattle = function(_, record)
  if record.id == "angry" then
    acceptedContacts = acceptedContacts + 1
    record.state = STATE.REMOVED
    return true
  end
  return false
end
for _, row in ipairs(aggroExport.spawns) do
  if row.id == "angry" then row.target, row.aggro = "ann", "CONTACT" end
end
aggroExport.revision, aggroExport.localAuthority = 5, false
aggroExport.localPlayerId = "ann"
logic:applySharedFieldSnapshot(aggroExport)
eq(logic.entities.angry.behaviorState.state, BSTATE.BATTLE_PENDING,
   "replica presentation applies the canonical contact phase")
eq(acceptedContacts, 1,
   "only the named local target opens the authoritative contact encounter")
logic:applySharedFieldSnapshot(aggroExport)
eq(acceptedContacts, 1, "a duplicate contact snapshot cannot open twice")

local claimCalls, queued = 0, 0
local claimRecord = { id = "claim_me", mapId = "ROUTE_1", species = "PIDGEY",
  level = 3, behavior = "AGGRESSIVE", encounterKind = "grass",
  state = STATE.AVAILABLE }
local claimEntity = { id = "claim_me", behaviorState = { state = BSTATE.IDLE } }
local claimWorld = {
  game = { mods = { exports = { rby_mmo = {
    claimSharedWildField = function(map, id)
      claimCalls = claimCalls + 1
      return map == "ROUTE_1" and id == "claim_me"
    end,
  } } } },
  overworld = function() return { map = { id = "ROUTE_1" }, entities = {}, npcs = {} } end,
  queueScript = function(_, script)
    queued = queued + 1
    return script[1][1] == "start_battle"
  end,
}
local claimLogic = setmetatable({
  _sharedFieldActive = true, activeMapId = "ROUTE_1",
  mod = { world = claimWorld, log = { info = function() end } },
  spawns = { claim_me = claimRecord }, entities = { claim_me = claimEntity },
  byMap = { ROUTE_1 = { "claim_me" } },
  occupancy = { cancelMove = function() end, releaseEntity = function() end },
  state = { markError = function() end },
}, { __index = SpawnLogic })
function claimLogic:_despawn(id) self.spawns[id], self.entities[id] = nil, nil end
function claimLogic:_recountRegions() end
function claimLogic:_restoreVanillaEncounters() end
check(claimLogic:_startBattle(claimRecord),
      "shared collision enters claim-pending instead of opening immediately")
eq(claimCalls, 1, "the exact stable id is claimed once")
eq(queued, 0, "no local battle opens before the hub grant")
check(claimLogic:grantSharedFieldContact("ROUTE_1", "claim_me"),
      "the matching hub grant releases that pending encounter")
eq(queued, 1, "and only then queues the local battle")
eq(claimLogic.pendingSharedClaim, nil, "the granted claim cannot be replayed")

claimRecord.state = STATE.AVAILABLE
claimEntity.behaviorState = { state = BSTATE.IDLE }
claimLogic.spawns.claim_me, claimLogic.entities.claim_me = claimRecord, claimEntity
claimLogic.pendingBattle = nil
claimRecord.sharedAggroPhase, claimRecord.sharedAggroTarget = "CONTACT", "bob"
claimLogic._sharedLocalPlayerId = "ann"
check(not claimLogic:_startBattle(claimRecord),
      "a canonical contact cannot be claimed by its non-target client")
eq(claimCalls, 1, "the wrong target never emits a doomed claim")

claimRecord.sharedAggroPhase, claimRecord.sharedAggroTarget = nil, nil
check(claimLogic:_startBattle(claimRecord), "an ordinary contact may claim again")
check(claimLogic:denySharedFieldContact("ROUTE_1", "claim_me"),
      "an explicit hub denial releases the matching pending claim")
eq(claimLogic.pendingSharedClaim, nil, "a denied claim cannot strand the player")
eq(queued, 1, "a denied claim never queues a battle")

logic:removeSharedFieldSpawn("new")
eq(logic.spawns.new, nil, "local consumption hides its exact stable spawn")
logic:clearSharedField()
eq(logic._sharedFieldActive, false, "leaving the party returns Wilds to local mode")

-- Neighbor rendering uses the engine-provided map and exact ox/oy transform;
-- these are visual ghosts and never enter the collision entity list.
local ow = { neighbors = {
  { map = { id = "ROUTE_2" }, ox = 640, oy = -128 },
}, ghosts = { { npc = { authored = true } } } }
logic.mod.world = { game = {}, overworld = function() return ow end }
logic.render = { makeEntity = function(_, _, record)
  return { id = record.id, cellX = record.x, cellY = record.y,
    px = record.x * 16, py = record.y * 16, facing = record.facing }
end }
logic._sharedFieldActive = true
logic._sharedFieldCache = { ROUTE_2 = { map = "ROUTE_2", revision = 1, spawns = {
  { id = "neighbor_1", map = "ROUTE_2", species = "RATTATA", level = 2,
    x = 3, y = 4, facing = "left", behavior = "IDLE_LOOK",
    surface = "GRASS", kind = "grass" },
} } }
logic:syncSharedFieldGhosts()
eq(#ow.ghosts, 2, "adds one Wilds ghost beside the authored neighbor ghost")
eq(ow.ghosts[2].ox, 640, "uses the engine's exact neighbor x transform")
eq(ow.ghosts[2].oy, -128, "and exact neighbor y transform")
eq(ow.ghosts[2].npc.canTriggerBattle, false,
   "neighbor population is visual-only until its map becomes current")
local ghostEntity = ow.ghosts[2].npc
logic:syncSharedFieldGhosts()
eq(#ow.ghosts, 2, "reconciliation never duplicates neighbor ghosts")
check(ow.ghosts[2].npc == ghostEntity,
      "and preserves their render identity across fixed steps")

if failures > 0 then os.exit(1) end
print(string.format("%d/%d checks passed (shared field)", checks, checks))
