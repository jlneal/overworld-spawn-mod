-- Peaceful ambient Town Pokémon (NPC-like, never battleable).
--
-- Separate from wild spawn / battle managers. Uses native SpriteRenderer via
-- the shared sprite style resolver. Concepts adapted from
-- Gen1PC-OverworldEncounters (NPC.new + ow.npcs/entities) without copying its
-- parallel sprite registry or encounter manager.
local V = ...
local Config = V.require("config")
local AmbientCries = V.require("ambient_cries")
local EncounterIndex = V.require("encounter_index")
local DebugLog = V.require("debug_log")

local AmbientPokemon = {}
AmbientPokemon.__index = AmbientPokemon

AmbientPokemon.SPRITE_PLACEHOLDER = "SPRITE_PIKACHU"
AmbientPokemon.INDEX_BASE = 900

-- Internal density by safe map kind (not a public option).
AmbientPokemon.DENSITY = {
  pokecenter = { min = 1, max = 2 },
  house = { min = 0, max = 1 },
  mart = { min = 0, max = 1 },
  lab = { min = 1, max = 3 },
  town = { min = 1, max = 3 },
  gate = { min = 0, max = 1 },
}

AmbientPokemon.FALLBACK_POOL = {
  "PIKACHU", "CLEFAIRY", "JIGGLYPUFF", "MEOWTH", "PSYDUCK",
  "EEVEE", "VULPIX", "GROWLITHE", "SLOWPOKE", "CHANSEY",
}

AmbientPokemon.LEGENDARY_BLOCK = {
  ARTICUNO = true, ZAPDOS = true, MOLTRES = true, MEWTWO = true, MEW = true,
}

local HOSTILE_ID_PATTERNS = {
  "CAVE", "MT_", "DIGLETT", "ROCK_TUNNEL", "SEAFOAM", "VICTORY_ROAD",
  "POWER_PLANT", "POKEMON_TOWER", "ROCKET", "SILPH", "MANSION",
  "SAFARI", "GYM", "CERULEAN_CAVE", "UNKNOWN_DUNGEON",
}

local HOSTILE_TILESETS = {
  CAVERN = true, CEMETERY = true, FACILITY = true, SHIP = true, MANSION = true,
  GYM = true,
}

local function tryRequire(path)
  local ok, mod = pcall(require, path)
  if ok then return mod end
  return nil
end

local function upper(s)
  return tostring(s or ""):upper()
end

local function randInt(lo, hi)
  if hi < lo then return lo end
  if love and love.math and love.math.random then
    return love.math.random(lo, hi)
  end
  return math.random(lo, hi)
end

local function chance(p)
  if love and love.math and love.math.random then
    return love.math.random() < p
  end
  return math.random() < p
end

function AmbientPokemon.new(mod, opts)
  opts = opts or {}
  local self = setmetatable({}, AmbientPokemon)
  self.mod = mod
  self.render = opts.render
  self.logic = opts.logic
  self.follower = opts.follower
  self.active = {} -- npc -> true
  self.activeMapId = nil
  self._talkWrapped = false
  self._talkOrig = nil
  self._installed = false
  self._nextIndex = AmbientPokemon.INDEX_BASE
  self._sharedActive = false
  self._sharedAuthority = nil
  self._sharedRevision = {}
  self._sharedSignature = {}
  self._sharedCache = {}
  self._sharedGhosts = {}
  return self
end

--- Classify a map for ambient eligibility / density.
-- Returns kind string or nil when ineligible.
function AmbientPokemon.classifyMap(game, mapId, map)
  mapId = upper(mapId)
  if mapId == "" then return nil end
  local def = map and map.def
  if not def and game and game.data and game.data.maps then
    def = game.data.maps[mapId]
  end
  local tileset = upper(def and def.tileset)

  for _, pat in ipairs(HOSTILE_ID_PATTERNS) do
    if mapId:find(pat, 1, true) then return nil end
  end
  if HOSTILE_TILESETS[tileset] then return nil end

  if mapId:find("POKECENTER", 1, true) or mapId:find("_CENTER", 1, true)
     or tileset:find("POKECENTER", 1, true) then
    return "pokecenter"
  end
  if mapId:find("MART", 1, true) or tileset:find("MART", 1, true) then
    return "mart"
  end
  if mapId:find("LAB", 1, true) then
    return "lab"
  end
  if mapId:find("_GATE", 1, true) or mapId:find("GATEHOUSE", 1, true)
     or mapId:find("GATE_", 1, true) then
    return "gate"
  end
  if mapId:find("_HOUSE", 1, true) or mapId:find("HOUSE", 1, true)
     or tileset:find("HOUSE", 1, true) or tileset:find("INTERIOR", 1, true) then
    -- Exclude gyms / towers already filtered; remaining interiors as houses.
    return "house"
  end

  local mapType = EncounterIndex.mapTypeOf(game, mapId)
  if mapType == "town" or mapId:find("TOWN", 1, true) or mapId:find("CITY", 1, true)
     or mapId == "CINNABAR_ISLAND" or mapId == "INDIGO_PLATEAU" then
    return "town"
  end

  return nil
end

function AmbientPokemon.isEligibleMap(game, mapId, map)
  return AmbientPokemon.classifyMap(game, mapId, map) ~= nil
end

function AmbientPokemon.targetCount(game, mapId, map)
  local kind = AmbientPokemon.classifyMap(game, mapId, map)
  if not kind then return 0 end
  local dens = AmbientPokemon.DENSITY[kind] or { min = 0, max = 1 }
  local n = randInt(dens.min, dens.max)
  -- Outdoor towns: scale slightly with map size.
  if kind == "town" and map then
    local cells = (map.widthCells or 20) * (map.heightCells or 18)
    if cells >= 400 and n < dens.max then
      n = math.min(dens.max, n + 1)
    elseif cells < 200 and n > dens.min then
      n = dens.min
    end
  end
  return n
end

function AmbientPokemon.isLegendary(species)
  return AmbientPokemon.LEGENDARY_BLOCK[upper(species)] == true
end

function AmbientPokemon.speciesPool(game, mapId, map)
  local pool = {}
  local seen = {}
  local function add(sp)
    sp = upper(sp)
    if sp == "" or seen[sp] or AmbientPokemon.isLegendary(sp) then return end
    seen[sp] = true
    pool[#pool + 1] = sp
  end

  local encounters = game and game.data and game.data.encounters
  local enc = encounters and encounters[mapId]
  if type(enc) == "table" and type(enc.grass) == "table" and type(enc.grass.slots) == "table" then
    for _, slot in ipairs(enc.grass.slots) do
      if type(slot) == "table" and slot.species then add(slot.species) end
    end
  end

  -- Borrow peaceful species from neighboring routes when town has none.
  if #pool == 0 and map and map.def and type(map.def.connections) == "table" then
    for _, dir in ipairs({ "north", "south", "east", "west" }) do
      local conn = map.def.connections[dir]
      local dest = conn and (conn.map or conn.mapId or conn.dest)
      local neighbor = dest and encounters and encounters[dest]
      if neighbor and neighbor.grass and neighbor.grass.slots then
        for _, slot in ipairs(neighbor.grass.slots) do
          if type(slot) == "table" and slot.species then add(slot.species) end
        end
      end
      if #pool >= 6 then break end
    end
  end

  if #pool == 0 then
    for _, sp in ipairs(AmbientPokemon.FALLBACK_POOL) do add(sp) end
  end
  return pool
end

function AmbientPokemon.pickSpecies(game, mapId, map)
  local pool = AmbientPokemon.speciesPool(game, mapId, map)
  if #pool == 0 then return nil end
  return pool[randInt(1, #pool)]
end

local function cellOccupied(ow, x, y, ignore)
  if not ow then return true end
  if ow.player and ow.player.cellX == x and ow.player.cellY == y then
    return true
  end
  local lists = { ow.entities, ow.npcs }
  for _, list in ipairs(lists) do
    if type(list) == "table" then
      for _, e in ipairs(list) do
        if e and e ~= ignore and e.cellX == x and e.cellY == y then
          if e.passable == true and e.overworldWildOverlay == true then
            -- debug overlay
          else
            return true
          end
        end
      end
    end
  end
  return false
end

local function isBlockedSpecial(map, x, y)
  if not map then return true end
  if map.inBounds and not map:inBounds(x, y) then return true end
  if map.isWalkableCell and not map:isWalkableCell(x, y) then return true end
  if map.isWaterCell and map:isWaterCell(x, y) then return true end
  if map.warpAtCell and map:warpAtCell(x, y) then return true end
  if map.isDoorCell and map:isDoorCell(x, y) then return true end
  if map.isCounterCell and map:isCounterCell(x, y) then return true end
  -- Reject cells immediately in front of a warp/door (block doorway).
  local dirs = { { 0, -1 }, { 0, 1 }, { -1, 0 }, { 1, 0 } }
  for _, d in ipairs(dirs) do
    local nx, ny = x + d[1], y + d[2]
    if map.inBounds and map:inBounds(nx, ny) then
      if map.warpAtCell and map:warpAtCell(nx, ny) then return true end
      if map.isDoorCell and map:isDoorCell(nx, ny) then return true end
    end
  end
  return false
end

function AmbientPokemon.isSafeSpawnCell(ow, map, x, y, ignore)
  if isBlockedSpecial(map, x, y) then return false end
  if cellOccupied(ow, x, y, ignore) then return false end
  return true
end

function AmbientPokemon:findSpawnCell(ow, map)
  if not (ow and map) then return nil, nil end
  local player = ow.player
  local px = player and player.cellX or 5
  local py = player and player.cellY or 5
  local w = map.widthCells or 20
  local h = map.heightCells or 18

  for _ = 1, 120 do
    local x = randInt(0, math.max(0, w - 1))
    local y = randInt(0, math.max(0, h - 1))
    local dist = math.abs(x - px) + math.abs(y - py)
    if dist >= 2 and dist <= 10 and AmbientPokemon.isSafeSpawnCell(ow, map, x, y) then
      return x, y
    end
  end
  return nil, nil
end

function AmbientPokemon:_resolveSprite(species, game)
  local style = Config.spriteStyle(self.mod)
  -- The art set is mode-dependent (colored in ADVANCED vs luminance
  -- -grayscale everywhere else), so the cache key includes the redpp gate;
  -- a mid-session COLORS toggle must not keep serving stale art.
  local redpp = Config.paletteFxRedpp and Config.paletteFxRedpp() or false
  local cacheKey = tostring(species) .. "|" .. tostring(style) .. "|"
    .. (redpp and "c" or "g")
  self._spriteCache = self._spriteCache or {}
  local cached = self._spriteCache[cacheKey]
  if cached then return cached end

  local providers = self.render and self.render.spriteProviders
  local def
  if providers and providers.resolve then
    local result = providers:resolve(style, species, "normal", game)
    if result and result.def and result.def.image then
      -- trueColor travels with the art: luminance sheets (non-ADVANCED) are
      -- false so the engine's zone pass colors them per mode.
      def = {
        id = "SPRITE_WILDS_AMBIENT",
        image = result.def.image,
        frames = result.def.frames or 6,
        walker = result.def.walker ~= false,
        trueColor = result.def.trueColor ~= false,
        providerId = result.providerId,
        style = style,
        species = species,
      }
    end
  end
  if not def and self.render and self.render.runtimeSheets then
    local sheets = self.render.runtimeSheets
    local dex
    local poke = game and game.data and game.data.pokemon
    if poke and poke[species] and poke[species].dex then
      dex = tonumber(poke[species].dex)
    end
    if dex then
      local sd = sheets:spriteDef(dex, "normal", "SPRITE_WILDS_AMBIENT")
      if sd and sd.image then
        def = {
          id = "SPRITE_WILDS_AMBIENT",
          image = sd.image,
          frames = sd.frames or 6,
          walker = true,
          trueColor = sd.trueColor ~= false,
          providerId = "runtime",
          style = style,
          species = species,
        }
      end
    end
  end
  if def then
    self._spriteCache[cacheKey] = def
  end
  return def
end

function AmbientPokemon:_markAmbient(npc, species, behavior)
  npc.wildsAmbientPokemon = true
  npc.wildsBattleable = false
  npc.wildsAggressive = false
  npc.wildsEncounterEnabled = false
  npc.overworldWildSpawn = false
  npc.ambientSpecies = species
  npc.ambientBehavior = behavior or "IDLE"
  npc.passable = false -- block like normal NPCs
  npc.pikachuFollower = false
  npc.pokepcTrailer = false
end

function AmbientPokemon:_bindSprite(npc, species, game)
  local SpriteRenderer = tryRequire("src.render.SpriteRenderer")
  local def = self:_resolveSprite(species, game)
  if not (def and def.image and SpriteRenderer and SpriteRenderer.new) then
    return false
  end
  local ok, sprite = pcall(SpriteRenderer.new, {
    id = def.id,
    image = def.image,
    frames = def.frames or 6,
    walker = def.walker ~= false,
    trueColor = def.trueColor ~= false,
  }, npc.id)
  if ok and sprite then
    npc.sprite = sprite
    npc._ambientSpriteKey = tostring(species) .. "|" .. tostring(Config.spriteStyle(self.mod))
      .. "|" .. (def.trueColor ~= false and "1" or "0")
    return true
  end
  return false
end

function AmbientPokemon:_makeNpc(game, ow, species, x, y, behavior, stableId)
  local NPC = tryRequire("src.world.NPC")
  if not (NPC and NPC.new and game and game.data) then return nil end

  -- Ensure placeholder sprite exists for NPC.new assert.
  local sprites = game.data.sprites
  if sprites and not sprites[AmbientPokemon.SPRITE_PLACEHOLDER] then
    return nil
  end

  self._nextIndex = self._nextIndex + 1
  local movement = (behavior == "WANDER") and "WALK" or "STAY"
  local range = (behavior == "WANDER") and "ANY_DIR" or "DOWN"
  local npc = NPC.new(game.data, ow.map.id, {
    index = self._nextIndex,
    name = "AMBIENT_" .. tostring(species),
    sprite = AmbientPokemon.SPRITE_PLACEHOLDER,
    movement = movement,
    range = range,
    x = x,
    y = y,
  })
  self:_markAmbient(npc, species, behavior)
  npc.wildsAmbientId = stableId or ("ambient_" .. tostring(self._nextIndex))
  self:_bindSprite(npc, species, game)

  -- Safer wander: longer pauses, avoid special tiles (NPC.update already
  -- avoids warps; we wrap to reject doors/counters too).
  if behavior == "WANDER" then
    local origUpdate = npc.update
    npc.update = function(selfNpc, map, entities)
      if selfNpc.frozen then return end
      if not selfNpc.moving then
        selfNpc.timer = (selfNpc.timer or 90) - 1
        if selfNpc.timer > 0 then
          -- Idle glance: rare facing change without step.
          if selfNpc.timer % 45 == 0 and chance(0.35) then
            local dirs = { "up", "down", "left", "right" }
            selfNpc.facing = dirs[randInt(1, 4)]
          end
          return
        end
        selfNpc.timer = randInt(90, 220)
        local dirs = selfNpc.roamDirs or { "up", "down", "left", "right" }
        local dir = dirs[randInt(1, #dirs)]
        selfNpc.facing = dir
        if chance(0.55) then return end -- pause more often than stock NPCs
        local Collision = tryRequire("src.world.Collision")
        if not Collision then
          if origUpdate then return origUpdate(selfNpc, map, entities) end
          return
        end
        local tx, ty = Collision.target(selfNpc.cellX, selfNpc.cellY, dir)
        if not AmbientPokemon.isSafeSpawnCell(
             { player = ow.player, entities = entities, npcs = ow.npcs },
             map, tx, ty, selfNpc) then
          return
        end
        if Collision.canMove(map, entities, selfNpc, dir) then
          selfNpc.targetX, selfNpc.targetY = tx, ty
          selfNpc.moving = true
          selfNpc.progress = 0
        end
        return
      end
      if origUpdate then return origUpdate(selfNpc, map, entities) end
    end
  end

  return npc
end

local function removeFromArray(array, target)
  if not array then return end
  for i = #array, 1, -1 do
    if array[i] == target then
      table.remove(array, i)
      return
    end
  end
end

function AmbientPokemon:removeNpc(ow, npc)
  if not npc then return end
  if ow then
    removeFromArray(ow.npcs, npc)
    removeFromArray(ow.entities, npc)
  end
  self.active[npc] = nil
end

function AmbientPokemon:clearAll(ow)
  local pending = {}
  for npc in pairs(self.active) do
    pending[#pending + 1] = npc
  end
  for _, npc in ipairs(pending) do
    self:removeNpc(ow, npc)
  end
  self.active = {}
end

function AmbientPokemon:spawnForMap(game, ow)
  if not Config.townPokemonEnabled(self.mod) then
    self:clearAll(ow)
    return 0
  end
  if not (game and ow and ow.map) then return 0 end
  local map = ow.map
  local mapId = map.id
  if not AmbientPokemon.isEligibleMap(game, mapId, map) then
    self:clearAll(ow)
    self.activeMapId = mapId
    return 0
  end

  -- Already populated for this map.
  if self.activeMapId == mapId then
    local n = 0
    for npc in pairs(self.active) do
      if npc.mapId == mapId or true then n = n + 1 end
    end
    if n > 0 then return n end
  else
    self:clearAll(ow)
  end

  local target = AmbientPokemon.targetCount(game, mapId, map)
  local spawned = 0
  for _ = 1, target do
    local x, y = self:findSpawnCell(ow, map)
    if not x then break end
    local species = AmbientPokemon.pickSpecies(game, mapId, map)
    if not species then break end
    local behavior = chance(0.65) and "IDLE" or "WANDER"
    local npc = self:_makeNpc(game, ow, species, x, y, behavior)
    if npc then
      npc.mapId = mapId
      table.insert(ow.npcs, npc)
      table.insert(ow.entities, npc)
      self.active[npc] = true
      spawned = spawned + 1
    end
  end
  self.activeMapId = mapId
  if Config.debug(self.mod) then
    DebugLog.info(self.mod, "ambient town pokemon spawned=%d map=%s",
                  spawned, tostring(mapId))
  end
  return spawned
end

local AMBIENT_MAX_ROWS = 16
local AMBIENT_FACING = { up = true, down = true, left = true, right = true }

function AmbientPokemon.normalizeSharedSnapshot(snapshot)
  if type(snapshot) ~= "table" or type(snapshot.spawns) ~= "table"
     or type(snapshot.map) ~= "string" or #snapshot.map < 1
     or #snapshot.map > 96 then
    return nil, "invalid snapshot"
  end
  local rowCount = 0
  for key in pairs(snapshot.spawns) do
    if type(key) ~= "number" or key ~= math.floor(key)
       or key < 1 or key > AMBIENT_MAX_ROWS then return nil, "invalid rows" end
    rowCount = rowCount + 1
  end
  if rowCount ~= #snapshot.spawns or rowCount > AMBIENT_MAX_ROWS then
    return nil, "invalid rows"
  end
  local revision = tonumber(snapshot.revision or 0)
  if not revision or revision ~= math.floor(revision) or revision < 0 then
    return nil, "invalid revision"
  end
  local out = { map = snapshot.map, revision = revision,
    localAuthority = snapshot.localAuthority == true, spawns = {} }
  local seen = {}
  for _, raw in ipairs(snapshot.spawns) do
    local id = type(raw) == "table" and raw.id or nil
    local species = type(raw) == "table" and raw.species or nil
    local x, y = tonumber(raw and raw.x), tonumber(raw and raw.y)
    local behavior, facing = raw and raw.behavior, raw and raw.facing
    if type(id) ~= "string" or #id < 1 or #id > 96 or seen[id]
       or type(species) ~= "string" or #species < 1 or #species > 32
       or not x or x ~= math.floor(x) or x < 0 or x > 1023
       or not y or y ~= math.floor(y) or y < 0 or y > 1023
       or not AMBIENT_FACING[facing]
       or (behavior ~= "IDLE" and behavior ~= "WANDER") then
      return nil, "invalid row"
    end
    seen[id] = true
    out.spawns[#out.spawns + 1] = { id = id, map = snapshot.map,
      species = species, x = x, y = y, facing = facing,
      behavior = behavior, surface = "AMBIENT", kind = "ambient" }
  end
  table.sort(out.spawns, function(a, b) return a.id < b.id end)
  return out
end

local function ambientSignature(snapshot)
  local out = {}
  for _, row in ipairs(snapshot.spawns) do
    out[#out + 1] = table.concat({ row.id, row.species, row.x, row.y,
      row.facing, row.behavior }, ":")
  end
  return table.concat(out, "|")
end

function AmbientPokemon:sharedSnapshot(requestedMap)
  local mapId = requestedMap or self.activeMapId
  if not mapId then return nil end
  if mapId ~= self.activeMapId then
    return self._sharedCache[mapId] or self:seedSharedNeighbor(mapId)
  end
  local out = { map = mapId, revision = self._sharedRevision[mapId] or 0,
    spawns = {} }
  for npc in pairs(self.active) do
    if npc and npc.ambientSpecies then
      out.spawns[#out.spawns + 1] = {
        id = npc.wildsAmbientId or npc.id,
        map = mapId, species = npc.ambientSpecies,
        x = npc.moving and npc.targetX or npc.cellX,
        y = npc.moving and npc.targetY or npc.cellY,
        facing = npc.facing or "down",
        behavior = npc.ambientBehavior or "IDLE",
        surface = "AMBIENT", kind = "ambient",
      }
    end
  end
  table.sort(out.spawns, function(a, b) return a.id < b.id end)
  return out
end

function AmbientPokemon:seedSharedNeighbor(mapId)
  local world = self.mod.world
  local game = world and world.game
  local ow = world and world.overworld and world:overworld()
  local map
  for _, nb in ipairs((ow and ow.neighbors) or {}) do
    if nb.map and nb.map.id == mapId then map = nb.map break end
  end
  if not (map and AmbientPokemon.isEligibleMap(game, mapId, map)) then return nil end
  local fake = { map = map, entities = {}, npcs = {}, player = {
    cellX = math.floor((map.widthCells or 20) / 2),
    cellY = math.floor((map.heightCells or 18) / 2),
  } }
  local out = { map = mapId, revision = 0, spawns = {} }
  for _ = 1, AmbientPokemon.targetCount(game, mapId, map) do
    local x, y = self:findSpawnCell(fake, map)
    local species = x and AmbientPokemon.pickSpecies(game, mapId, map) or nil
    if not species then break end
    self._nextIndex = self._nextIndex + 1
    local id = "ambient_" .. tostring(self._nextIndex)
    local behavior = chance(0.65) and "IDLE" or "WANDER"
    out.spawns[#out.spawns + 1] = { id = id, map = mapId,
      species = species, x = x, y = y, facing = "down",
      behavior = behavior, surface = "AMBIENT", kind = "ambient" }
    fake.entities[#fake.entities + 1] = { cellX = x, cellY = y, passable = false }
  end
  self._sharedCache[mapId] = out
  return out
end

function AmbientPokemon:sharedNeighborMaps()
  local out = {}
  local world = self.mod.world
  local ow = world and world.overworld and world:overworld()
  for _, nb in ipairs((ow and ow.neighbors) or {}) do
    if nb.map and nb.map.id then out[#out + 1] = nb.map.id end
  end
  return out
end

function AmbientPokemon:applySharedSnapshot(snapshot)
  local normalized, err = AmbientPokemon.normalizeSharedSnapshot(snapshot)
  if not normalized then return false, err end
  local mapId, revision = normalized.map, normalized.revision
  local previous = self._sharedRevision[mapId] or -1
  if revision < previous then return true, "stale" end
  local signature = ambientSignature(normalized)
  if revision == previous and self._sharedSignature[mapId]
     and self._sharedSignature[mapId] ~= signature then
    return false, "conflicting revision"
  end
  self._sharedSignature[mapId] = signature
  self._sharedRevision[mapId], self._sharedCache[mapId] = revision, normalized
  if mapId ~= self.activeMapId then return true, "cached" end
  self._sharedActive = true
  self._sharedAuthority = normalized.localAuthority == true
  local world = self.mod.world
  local game = world and world.game
  local ow = world and world.overworld and world:overworld()
  if not ow then return false, "no overworld" end

  local byId, wanted = {}, {}
  for npc in pairs(self.active) do byId[npc.wildsAmbientId or npc.id] = npc end
  for _, row in ipairs(normalized.spawns) do wanted[row.id] = row end
  for id, npc in pairs(byId) do
    if not wanted[id] then self:removeNpc(ow, npc); byId[id] = nil end
  end
  for _, row in ipairs(normalized.spawns) do
    local npc = byId[row.id]
    if not npc then
      npc = self:_makeNpc(game, ow, row.species, row.x, row.y,
        row.behavior, row.id)
      if npc then
        table.insert(ow.npcs, npc); table.insert(ow.entities, npc)
        self.active[npc] = true
      end
    end
    if npc then
      npc.cellX, npc.cellY, npc.facing = row.x, row.y, row.facing
      npc.px, npc.py = row.x * 16, row.y * 16
      npc.targetX, npc.targetY, npc.moving = nil, nil, false
      npc.frozen = not self._sharedAuthority
    end
  end
  self.activeMapId = mapId
  return true
end

function AmbientPokemon:syncSharedGhosts()
  if not self._sharedActive then return end
  local world = self.mod.world
  local game = world and world.game
  local ow = world and world.overworld and world:overworld()
  if not (ow and ow.neighbors and ow.ghosts) then return end
  for i = #ow.ghosts, 1, -1 do
    if ow.ghosts[i].wildsAmbientSharedGhost then table.remove(ow.ghosts, i) end
  end
  local live = {}
  for _, nb in ipairs(ow.neighbors) do
    local snapshot = self._sharedCache[nb.map.id]
    for _, row in ipairs((snapshot and snapshot.spawns) or {}) do
      local key = nb.map.id .. ":" .. row.id
      live[key] = true
      local npc = self._sharedGhosts[key]
      if not npc then
        local fake = { map = nb.map, player = nil, entities = {}, npcs = {} }
        npc = self:_makeNpc(game, fake, row.species, row.x, row.y,
          row.behavior, row.id)
        if npc then self._sharedGhosts[key] = npc end
      end
      if npc then
        npc.cellX, npc.cellY, npc.px, npc.py = row.x, row.y, row.x * 16, row.y * 16
        npc.facing, npc.frozen = row.facing, true
        ow.ghosts[#ow.ghosts + 1] = { npc = npc, map = nb.map,
          ox = nb.ox, oy = nb.oy, wildsAmbientSharedGhost = true }
      end
    end
  end
  for key in pairs(self._sharedGhosts) do
    if not live[key] then self._sharedGhosts[key] = nil end
  end
end

function AmbientPokemon:resetSharedMap(mapId)
  if type(mapId) ~= "string" or #mapId < 1 or #mapId > 96 then
    return false, "invalid map"
  end
  self._sharedCache[mapId], self._sharedRevision[mapId] = nil, nil
  self._sharedSignature[mapId] = nil
  if mapId == self.activeMapId then
    local world = self.mod.world
    local game = world and world.game
    local ow = world and world.overworld and world:overworld()
    self:clearAll(ow); self.activeMapId = nil
    self:spawnForMap(game, ow)
  end
  return true
end

function AmbientPokemon:clearShared()
  self._sharedActive, self._sharedAuthority = false, nil
  self._sharedCache, self._sharedRevision = {}, {}
  self._sharedSignature, self._sharedGhosts = {}, {}
  for npc in pairs(self.active) do npc.frozen = false end
  local world = self.mod.world
  local ow = world and world.overworld and world:overworld()
  if ow and ow.ghosts then
    for i = #ow.ghosts, 1, -1 do
      if ow.ghosts[i].wildsAmbientSharedGhost then table.remove(ow.ghosts, i) end
    end
  end
  return true
end

function AmbientPokemon:onMapEntered(ev)
  local world = self.mod.world
  local game = world and world.game
  local ow = world and world.overworld and world:overworld()
  if not ow then return end
  local mapId = ev and (ev.mapId or (ev.map and ev.map.id))
  if mapId and self.activeMapId and self.activeMapId ~= mapId then
    self:clearAll(ow)
  end
  self:spawnForMap(game, ow)
  local cached = mapId and self._sharedCache[mapId]
  if cached then self:applySharedSnapshot(cached) end
end

function AmbientPokemon:onMapExited(ev)
  local world = self.mod.world
  local ow = world and world.overworld and world:overworld()
  if self._sharedActive and self.activeMapId then
    self._sharedCache[self.activeMapId] = self:sharedSnapshot(self.activeMapId)
  end
  self:clearAll(ow)
  self.activeMapId = nil
end

function AmbientPokemon:onTownPokemonToggled(on, game)
  local world = self.mod.world
  local ow = world and world.overworld and world:overworld()
  game = game or (world and world.game)
  if not on then
    self:clearAll(ow)
    return
  end
  if ow and ow.map then
    self.activeMapId = nil -- force respawn
    self:spawnForMap(game, ow)
  end
end

function AmbientPokemon:refreshSprites(game)
  self._spriteCache = {}
  local world = self.mod.world
  game = game or (world and world.game)
  local n = 0
  for npc in pairs(self.active) do
    if npc and npc.ambientSpecies then
      if self:_bindSprite(npc, npc.ambientSpecies, game) then
        n = n + 1
      end
    end
  end
  return n
end

function AmbientPokemon:talkTo(ow, npc, done)
  local game = self.mod.world and self.mod.world.game
  if not (npc and npc.wildsAmbientPokemon) then
    if done then done() end
    return
  end
  -- Finish mid-step so interact's not-moving gate stays happy next frame.
  if npc.moving then
    npc.cellX = npc.targetX or npc.cellX
    npc.cellY = npc.targetY or npc.cellY
    npc.targetX, npc.targetY = nil, nil
    npc.px = (npc.cellX or 0) * 16
    npc.py = (npc.cellY or 0) * 16
    npc.moving, npc.marching = false, false
    npc.progress = 0
  end
  npc.frozen = true
  local unfreeze = function()
    npc.frozen = false
    if done then done() end
  end
  if npc.facePlayer and ow and ow.player then
    pcall(npc.facePlayer, npc, ow.player)
  end
  if ow and ow.player and npc.facing then
    local OPP = { up = "down", down = "up", left = "right", right = "left" }
    ow.player.facing = OPP[npc.facing] or ow.player.facing
  end

  local species = npc.ambientSpecies
  local Sound = tryRequire("src.core.Sound")
  if Sound and Sound.playCry and game and game.data and species then
    pcall(Sound.playCry, game.data, species)
  end

  local text = AmbientCries.textFor(species)
  local TextBox = tryRequire("src.render.TextBox")
  if game and game.stack and TextBox and TextBox.new then
    game.stack:push(TextBox.new(game, text, unfreeze))
  else
    unfreeze()
  end
end

function AmbientPokemon:_installTalkWrap()
  local OverworldState = tryRequire("src.world.OverworldController")
  if not (OverworldState and OverworldState.talkTo) then return false end
  if OverworldState._wildsAmbientTalkWrap == OverworldState.talkTo then
    return true
  end
  local manager = self
  local orig = OverworldState.talkTo
  local function wrap(selfOw, npc, ...)
    if npc and npc.wildsAmbientPokemon then
      manager:talkTo(selfOw, npc)
      return
    end
    -- Never start battles from ambient even if flags were stripped.
    if npc and npc.def and npc.def._wildsAmbientGuard then
      manager:talkTo(selfOw, npc)
      return
    end
    return orig(selfOw, npc, ...)
  end
  OverworldState.talkTo = wrap
  OverworldState._wildsAmbientTalkWrap = wrap
  self._talkOrig = orig
  self._talkWrapped = true
  return true
end

function AmbientPokemon:install()
  if self._installed then return true end
  self:_installTalkWrap()
  self._installed = true
  return true
end

function AmbientPokemon:onOptionsChanged(payload)
  if not payload then return end
  local key = payload.key
  if key == "town_pokemon" then
    self:onTownPokemonToggled(Config.townPokemonEnabled(self.mod))
  elseif key == "sprite_style"
      or key == "use_animated_overworld_sprites" then
    local game = self.mod.world and self.mod.world.game
    self:refreshSprites(game)
  end
end

function AmbientPokemon:countActive()
  local n = 0
  for _ in pairs(self.active) do n = n + 1 end
  return n
end

--- Dev overlay label helper.
function AmbientPokemon.devLabel(entity)
  if not entity or not entity.wildsAmbientPokemon then return nil end
  local beh = upper(entity.ambientBehavior or "IDLE")
  if beh == "WANDER" then return "AMBIENT", "WANDER" end
  return "AMBIENT", "IDLE"
end

return AmbientPokemon
