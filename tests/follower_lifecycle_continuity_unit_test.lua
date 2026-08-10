-- Follower lifecycle continuity across load, doors, battles, and party edits.
-- Run: lua tests/follower_lifecycle_continuity_unit_test.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local failures = 0
local function check(cond, msg)
  if cond then print("ok  " .. msg) else
    failures = failures + 1
    io.stderr:write("FAIL: " .. msg .. "\n")
  end
end
local function eq(a, b, msg)
  check(a == b, string.format("%s (got %s expected %s)", msg,
    tostring(a), tostring(b)))
end

package.loaded["src.render.SpriteRenderer"] = {
  new = function(def, id) return { def = def, id = id } end,
}
package.loaded["src.world.NPC"] = {
  new = function(_, _, spec)
    return {
      cellX = spec.x, cellY = spec.y, px = spec.x * 16, py = spec.y * 16,
      facing = "down", moving = false, progress = 0, update = function() end,
      pose = function(self)
        return self.sprite, self.px, self.py, self.facing, 0, false
      end,
    }
  end,
  walkPhase = function() return 0 end,
}

local modules = {}
local V = { mod = { id = "overworld_wild_spawns", path = ".",
  log = { info = function() end, warn = function() end },
  options = { get = function() end }, events = { on = function() end },
  exports = {} }, path = "." }
function V.require(name)
  if modules[name] then return modules[name] end
  local value = assert(loadfile("lib/" .. name .. ".lua"))(V)
  modules[name] = value
  return value
end
modules.config = {
  DEFAULTS = { sprite_style = "pokemmo", follower_count = 6 },
  get = function(_, key) return modules.config.DEFAULTS[key] end,
  spriteStyle = function() return "pokemmo" end,
  debug = function() return false end,
}
modules.debug_log = { warn = function() end, info = function() end,
  error = function() end, debug = function() end }
modules.tile = { CELL = 16 }
modules.cell_occupancy = {
  isFollowerEntity = function(entity) return entity and entity.pokepcTrailer end,
}
modules.surface = { WATER = "WATER" }

local ControlEngine = V.require("follower/control_engine")
local function engineFor(count)
  return ControlEngine.new(V.mod, { settings = {
    followerCount = function() return count end,
    engineMode = function() return "follow" end,
  } })
end
local function testMap()
  return {
    id = "TEST", def = { id = "TEST", tileset = "OVERWORLD" },
    inBounds = function(_, x, y) return x >= 0 and y >= 0 and x < 12 and y < 12 end,
    isWalkableCell = function(_, x, y)
      return x >= 0 and y >= 0 and x < 12 and y < 12
    end,
    isWaterCell = function() return false end,
  }
end
local function trailer(mon, x, y, slot)
  return {
    pokepcTrailer = true, wildsFollower = true,
    wildsFollowerRole = "party_trailer", pokepcTrailerKind = "mon",
    pokepcTrailerId = "mon:" .. slot, pokepcMon = mon,
    cellX = x, cellY = y, px = x * 16, py = y * 16, facing = "up",
    moving = false, progress = 0, passable = true, update = function() end,
  }
end
local function world(party, trailers, goals)
  local player = { cellX = 5, cellY = 5, facing = "up", stepFrames = 4 }
  local npcs, entities = {}, { player }
  for _, follower in ipairs(trailers or {}) do
    npcs[#npcs + 1] = follower
    entities[#entities + 1] = follower
  end
  local ow = {
    map = testMap(), player = player, npcs = npcs, entities = entities,
    pokepcTrailers = trailers or {}, pokepcTrailCells = goals or {},
    pokepcTrailHead = { x = 5, y = 5 },
    _wildsFollowerTrailSurface = "land",
  }
  return ow, { save = { party = party, pokepcFollowerCount = 6,
    pokepcControlMode = "follow" }, data = {}, overworld = ow }
end
local function contains(list, value)
  for _, item in ipairs(list or {}) do if item == value then return true end end
  return false
end

-- Entry classification distinguishes seamless outdoor connections from doors.
do
  local mon = { species = "A", hp = 10 }
  local follower = trailer(mon, 5, 6, 1)
  local ow, game = world({ mon }, { follower }, { { x = 5, y = 6 } })
  local engine = engineFor(1)
  engine:_captureMapExit(game, ow, { mapId = "OUT", toMapId = "IN" })
  ow.map = { id = "IN", def = { id = "IN", tileset = "REDSHOUSE1" } }
  check(not engine:_queueMapEntry(game, ow,
    { mapId = "IN", map = ow.map, via = "warp" }),
    "door entry does not use a seamless handoff")
  check(engine._pendingFreshMapEntry == true,
    "door entry requests an invisible follower queue")

  engine._pendingFreshMapEntry = true
  engine:_captureMapExit(game, ow, { mapId = "IN", toMapId = "OUT" })
  ow.map = testMap()
  engine:_queueMapEntry(game, ow,
    { mapId = "OUT", map = ow.map, via = "connection" })
  check(engine._pendingFreshMapEntry == true,
    "indoor connection is still treated as a hard transition")
end

-- Initial save load places followers immediately; it is not a door queue.
do
  local party = { { species = "A", hp = 10 }, { species = "B", hp = 10 } }
  local ow, game = world(party)
  local engine = engineFor(2)
  engine:syncTrailers(game, ow, { mapEnter = true })
  eq(#ow.pokepcTrailers, 2, "initial load creates the configured convoy")
  for i, follower in ipairs(ow.pokepcTrailers) do
    check(contains(ow.entities, follower), "initial follower " .. i .. " is visible")
    check(not follower._wildsDoorQueued, "initial follower " .. i .. " is not queued")
  end
end

-- Fresh room transitions queue invisibly and release one follower per step.
do
  local party = { { species = "A", hp = 10 }, { species = "B", hp = 10 } }
  local old = { trailer(party[1], 1, 1, 1), trailer(party[2], 1, 2, 2) }
  local ow, game = world(party, old, { { x = 1, y = 1 }, { x = 1, y = 2 } })
  local engine = engineFor(2)
  engine:syncTrailers(game, ow, { mapEnter = true, freshEntry = true })
  for i, follower in ipairs(ow.pokepcTrailers) do
    eq(follower.cellX, 5, "door follower " .. i .. " queues at arrival x")
    eq(follower.cellY, 5, "door follower " .. i .. " queues at arrival y")
    check(follower._wildsDoorQueued == true, "door follower " .. i .. " is queued")
    check(not contains(ow.entities, follower), "door follower " .. i .. " is hidden")
  end
  ow.player.moving, ow.player.targetX, ow.player.targetY = true, 5, 4
  engine:syncTrailers(game, ow, {})
  eq(#ow.entities, 1, "first door step keeps the convoy hidden")
  ow.player.cellY, ow.player.targetY = 4, 3
  engine:syncTrailers(game, ow, {})
  check(contains(ow.entities, ow.pokepcTrailers[1]),
    "first follower emerges when its slot opens")
  check(not contains(ow.entities, ow.pokepcTrailers[2]),
    "second follower remains queued")
end

-- A deposit/withdrawal retains survivors and creates only the new follower.
do
  local a, b, c = { species = "A", hp = 10 }, { species = "B", hp = 10 },
    { species = "C", hp = 10 }
  local first, second = trailer(a, 5, 6, 1), trailer(b, 5, 7, 2)
  local ow, game = world({ a, b }, { first, second },
    { { x = 5, y = 6 }, { x = 5, y = 7 } })
  local engine = engineFor(2)
  game.save.party = { a, c }
  engine:syncTrailers(game, ow, {})
  eq(ow.pokepcTrailers[1], first, "surviving follower object is retained")
  eq(first.cellY, 6, "surviving follower position is retained")
  check(not contains(ow.entities, second), "deposited follower is removed")
  eq(ow.pokepcTrailers[2].pokepcMon, c, "withdrawn Pokemon gets a new follower")
  check(ow.pokepcTrailers[2]._wildsDoorQueued == true,
    "new follower waits for an available trail slot")
end

-- A no-op re-sync, including after a battle, preserves live objects and poses.
do
  local party = { { species = "A", hp = 10 }, { species = "B", hp = 10 } }
  local first, second = trailer(party[1], 4, 5, 1), trailer(party[2], 3, 5, 2)
  first.facing, first.progress = "left", 2
  local ow, game = world(party, { first, second },
    { { x = 4, y = 5 }, { x = 3, y = 5 } })
  local engine = engineFor(2)
  engine:syncTrailers(game, ow, {})
  eq(ow.pokepcTrailers[1], first, "battle return retains first follower object")
  eq(first.cellX, 4, "battle return retains follower position")
  eq(first.facing, "left", "battle return retains follower facing")
  eq(first.progress, 2, "battle return retains follower animation progress")
end

-- Replacing a Pokemon with another of the same species is still a roster edit.
do
  local oldMon = { species = "PIDGEY", hp = 10, ot = 1 }
  local newMon = { species = "PIDGEY", hp = 10, ot = 2 }
  local oldFollower = trailer(oldMon, 5, 6, 1)
  local ow, game = world({ oldMon }, { oldFollower }, { { x = 5, y = 6 } })
  local engine = engineFor(1)
  game.save.party = { newMon }
  engine:syncTrailers(game, ow, {})
  check(ow.pokepcTrailers[1] ~= oldFollower,
    "same-species replacement creates the new individual's follower")
  eq(ow.pokepcTrailers[1].pokepcMon, newMon,
    "same-species replacement binds the correct party object")
  check(not contains(ow.entities, oldFollower),
    "same-species deposited follower is removed")
end

if failures > 0 then os.exit(1) end
print("follower lifecycle continuity proof passed")
