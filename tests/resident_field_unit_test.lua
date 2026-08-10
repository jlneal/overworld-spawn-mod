-- Stable solo population and resident-neighbor proof surface.
-- Run from the mod root: lua tests/resident_field_unit_test.lua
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
  luminance_sheet = {},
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
  activeMapId = "ROUTE_1", _residentFieldRevision = 1,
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

local exported = logic:residentFieldSnapshot()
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
local ok, err = logic:applyResidentFieldSnapshot(canonical)
check(ok, "applies a valid canonical snapshot: " .. tostring(err))
eq(logic.spawns.old, nil, "removes records absent from the canonical revision")
check(logic.entities.wild_1 ~= nil, "retains the unchanged stable entity identity")
eq(logic.entities.wild_1.cellX, 10, "reconciles its canonical position in place")
eq(stopped, 1, "cancels only the moved entity's stale local movement")
check(logic.spawns.new ~= nil, "materializes a newly canonical stable spawn")
eq(logic._residentFieldRevision, 2, "records the applied revision")

local sameEntity = logic.entities.wild_1
logic:applyResidentFieldSnapshot(canonical)
check(logic.entities.wild_1 == sameEntity, "duplicate import is idempotent")
local stale = { map = "ROUTE_1", revision = 1, spawns = {} }
logic:applyResidentFieldSnapshot(stale)
check(logic.entities.wild_1 == sameEntity, "a stale import cannot erase newer state")

local moved = { map = "ROUTE_1", revision = 3, spawns = {
  { id = "wild_1", map = "ROUTE_1", species = "PIDGEY", level = 3,
    x = 11, y = 7, facing = "right", behavior = "GRASS_WANDER",
    surface = "GRASS", kind = "grass" },
  { id = "new", map = "ROUTE_1", species = "SPEAROW", level = 4,
    x = 14, y = 7, facing = "down", behavior = "IDLE_LOOK",
    surface = "GRASS", kind = "grass" },
} }
logic:applyResidentFieldSnapshot(moved)
eq(logic.entities.wild_1.cellX, 11,
   "resident restoration preserves the last wandered cell")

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
local deferredOk, deferredWhy = logic:applyResidentFieldSnapshot(obstructed)
check(deferredOk and deferredWhy == "deferred",
      "an occupied client-local tile defers rows without rejecting the revision")
eq(logic.spawns.wild_1.x, 11,
   "a blocked canonical move retains its last collision-safe position")
eq(logic.spawns.blocked_new, nil,
   "a blocked canonical import is not overlapped onto a local entity")
eq(logic._residentFieldRevision, 4,
   "the canonical revision is retained while local placement is deferred")
logic.occupancy.blockX, logic.occupancy.blockY = nil, nil
logic.blockImportId = nil
eq(logic:retryResidentFieldDeferred(), 2,
   "all deferred rows materialize once their client-local obstructions clear")
eq(logic.spawns.wild_1.x, 12, "the deferred move reaches its canonical cell")
check(logic.spawns.blocked_new ~= nil,
      "the deferred stable spawn materializes without a new snapshot")

logic:removeResidentFieldSpawn("new")
eq(logic.spawns.new, nil, "local consumption hides its exact stable spawn")
logic:resetResidentField()
eq(logic._residentFieldActive, true, "refresh keeps solo residency enabled")

local saved = {}
logic.mod.save = {
  set = function(_, key, value) saved[key] = value end,
  get = function(_, key) return saved[key] end,
}
logic._residentFieldCache = { ROUTE_1 = canonical }
logic.nextResidentSeed = 42
check(logic:_saveResidentField(), "checkpoints normalized populations through mod.save")
logic._residentFieldCache, logic.nextResidentSeed = {}, 1
check(logic:_loadResidentField(), "restores a compatible resident checkpoint")
eq(logic._residentFieldCache.ROUTE_1.spawns[1].id, "wild_1",
   "save round-trip preserves stable ids")
eq(logic.nextResidentSeed, 42, "save round-trip preserves the id sequence")

local neighborOw = { neighbors = {
  { map = { id = "ROUTE_2" }, ox = 640, oy = -128 },
}, ghosts = {} }
logic.mod.world = { game = {}, overworld = function() return neighborOw end }
logic:_captureResidentExit("ROUTE_1")
check(logic._residentExit.neighbors.ROUTE_2 == true,
      "soft handoff is limited to engine-resident neighbors")
check(logic._residentExit.neighbors.ROUTE_3 ~= true,
      "a non-neighbor remains a hard lifecycle boundary")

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
logic._residentFieldActive = true
logic._residentFieldCache = { ROUTE_2 = { map = "ROUTE_2", revision = 1, spawns = {
  { id = "neighbor_1", map = "ROUTE_2", species = "RATTATA", level = 2,
    x = 3, y = 4, facing = "left", behavior = "IDLE_LOOK",
    surface = "GRASS", kind = "grass" },
} } }
logic:syncResidentFieldGhosts()
eq(#ow.ghosts, 2, "adds one Wilds ghost beside the authored neighbor ghost")
eq(ow.ghosts[2].ox, 640, "uses the engine's exact neighbor x transform")
eq(ow.ghosts[2].oy, -128, "and exact neighbor y transform")
eq(ow.ghosts[2].npc.canTriggerBattle, false,
   "neighbor population is visual-only until its map becomes current")
local ghostEntity = ow.ghosts[2].npc
logic:syncResidentFieldGhosts()
eq(#ow.ghosts, 2, "reconciliation never duplicates neighbor ghosts")
check(ow.ghosts[2].npc == ghostEntity,
      "and preserves their render identity across fixed steps")

if failures > 0 then os.exit(1) end
print(string.format("%d/%d checks passed (resident field)", checks, checks))
