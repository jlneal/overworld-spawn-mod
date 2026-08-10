-- Transport-neutral peaceful ambient population proof.
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; io.stderr:write("FAIL: " .. label .. "\n") end
end
local function eq(a, b, label)
  check(a == b, label .. " (got " .. tostring(a) .. ", want " .. tostring(b) .. ")")
end

local modules = {
  config = {
    townPokemonEnabled = function() return true end,
    spriteStyle = function() return "native" end,
  },
  ambient_cries = {},
  encounter_index = { mapTypeOf = function() return "town" end },
  debug_log = {},
}
local V = { require = function(name) return assert(modules[name], name) end }
local Ambient = assert(loadfile("lib/ambient_pokemon.lua"))(V)

local function row(id, x)
  return { id = id, species = "PIKACHU", x = x or 4, y = 5,
    facing = "down", behavior = "WANDER" }
end
local valid = { map = "VIRIDIAN_CITY", revision = 1,
  localAuthority = false, spawns = { row("ambient_1") } }
local normalized, err = Ambient.normalizeSharedSnapshot(valid)
check(normalized ~= nil, "normalizes bounded ambient snapshot: " .. tostring(err))
eq(normalized.spawns[1].surface, "AMBIENT", "assigns ambient domain surface")
local duplicate = { map = "VIRIDIAN_CITY", spawns = {
  row("same"), row("same") } }
check(Ambient.normalizeSharedSnapshot(duplicate) == nil, "rejects duplicate ids")
local malformed = { map = "VIRIDIAN_CITY", spawns = { row("bad") } }
malformed.spawns[1].behavior = "AGGRESSIVE"
check(Ambient.normalizeSharedSnapshot(malformed) == nil,
  "rejects battle behavior in peaceful domain")

local ow = { map = { id = "VIRIDIAN_CITY" }, npcs = {}, entities = {},
  ghosts = {}, neighbors = { { map = { id = "ROUTE_2" }, ox = 320, oy = 64 } } }
local world = { game = { data = { sprites = { SPRITE_PIKACHU = {} } } },
  overworld = function() return ow end }
local ambient = setmetatable({
  mod = { world = world }, active = {}, activeMapId = "VIRIDIAN_CITY",
  _sharedActive = false, _sharedAuthority = nil,
  _sharedRevision = {}, _sharedSignature = {},
  _sharedCache = {}, _sharedGhosts = {},
}, { __index = Ambient })
function ambient:_makeNpc(_, _, species, x, y, behavior, stableId)
  return { id = stableId, wildsAmbientId = stableId,
    wildsAmbientPokemon = true, ambientSpecies = species,
    ambientBehavior = behavior, cellX = x, cellY = y,
    px = x * 16, py = y * 16, facing = "down" }
end

local ok, why = ambient:applySharedSnapshot(valid)
check(ok, "applies ambient replica: " .. tostring(why))
eq(#ow.npcs, 1, "materializes one canonical ambient NPC")
check(ow.npcs[1].frozen == true, "replica ambient AI is presentation-only")
local identity = ow.npcs[1]
local moved = { map = "VIRIDIAN_CITY", revision = 2,
  localAuthority = true, spawns = { row("ambient_1", 6) } }
check(ambient:applySharedSnapshot(moved), "applies authority promotion")
check(ow.npcs[1] == identity, "stable ambient identity reconciles in place")
eq(ow.npcs[1].cellX, 6, "reconciles canonical wandered position")
check(ow.npcs[1].frozen == false, "authority resumes ambient wander AI")

local seeded = 0
ambient.seedSharedNeighbor = function(self, mapId)
  seeded = seeded + 1
  local snapshot = { map = mapId, revision = 0, spawns = {} }
  self._sharedCache[mapId] = snapshot
  return snapshot
end
check(ambient:sharedSnapshot("ROUTE_2") ~= nil and seeded == 1,
  "off-map request seeds an engine-resident neighbor on cache miss")
ambient._sharedCache.ROUTE_2 = { map = "ROUTE_2", revision = 1,
  spawns = { row("neighbor_ambient", 2) } }
ambient:syncSharedGhosts()
eq(#ow.ghosts, 1, "projects resident neighbor ambient through ow.ghosts")
eq(ow.ghosts[1].ox, 320, "uses engine neighbor x transform")
local ghost = ow.ghosts[1].npc
ambient:syncSharedGhosts()
eq(#ow.ghosts, 1, "neighbor reconciliation does not duplicate ghosts")
check(ow.ghosts[1].npc == ghost, "neighbor ghost identity remains stable")

local snap = ambient:sharedSnapshot("VIRIDIAN_CITY")
eq(snap.spawns[1].id, "ambient_1", "exports stable ambient id")
check(ambient:clearShared(), "clears shared ambient adapter")
check(ambient._sharedActive == false and identity.frozen == false,
  "disconnect resumes solo ambient behavior")
eq(#ow.ghosts, 0, "disconnect removes shared neighbor presentation")

if failures > 0 then os.exit(1) end
print(string.format("%d/%d checks passed (shared ambient provider)", checks, checks))
