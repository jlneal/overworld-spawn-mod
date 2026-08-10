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
local testOptions = {}
local V = { mod = { id = "overworld_wild_spawns", path = ".",
  log = { info = function() end, warn = function() end },
  options = { get = function(_, key) return testOptions[key] end },
  events = { on = function() end },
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
local function testMap(blocked)
  return {
    id = "TEST", def = { id = "TEST", tileset = "OVERWORLD" },
    inBounds = function(_, x, y) return x >= 0 and y >= 0 and x < 12 and y < 12 end,
    isWalkableCell = function(_, x, y)
      return x >= 0 and y >= 0 and x < 12 and y < 12
        and not (blocked and blocked[tostring(x) .. "," .. tostring(y)])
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

-- The real boot event/update ordering must not classify a loaded save as a
-- door queue. Followers are visible before the trainer commits a movement.
do
  local party = { { species = "A", hp = 10 }, { species = "B", hp = 10 } }
  local ow, game = world(party)
  local engine = engineFor(2)
  engine:_queueMapEntry(game, ow, {
    via = "boot", mapId = "TEST", map = ow.map,
  })
  check(engine._pendingImmediateMapEntry == true,
    "boot entry requests immediate convoy materialization")
  check(engine._pendingFreshMapEntry == false,
    "boot entry is not a door queue")
  engine._pendingMapTrailerSync = true
  local updated = engine:update(game, ow, { force = true, source = "boot-proof" })
  check(updated == true, "first boot update performs follower sync")
  eq(#ow.pokepcTrailers, 2, "boot update creates the configured convoy")
  for i, follower in ipairs(ow.pokepcTrailers) do
    check(contains(ow.entities, follower),
      "boot follower " .. i .. " is visible before movement")
    check(not follower._wildsDoorQueued,
      "boot follower " .. i .. " is not door-queued")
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

-- Battle/map restoration cannot leave stale or duplicated local followers.
do
  local a, b, staleMon = { species = "A", hp = 10 },
    { species = "B", hp = 10 }, { species = "STALE", hp = 10 }
  local first, second = trailer(a, 5, 6, 1), trailer(b, 5, 7, 2)
  local stale = trailer(staleMon, 9, 9, 3)
  local ow, game = world({ a, b }, { first, second },
    { { x = 5, y = 6 }, { x = 5, y = 7 } })
  ow.npcs[#ow.npcs + 1] = stale
  ow.entities[#ow.entities + 1] = stale
  ow.npcs[#ow.npcs + 1] = first
  ow.entities[#ow.entities + 1] = first
  local engine = engineFor(2)
  engine:syncTrailers(game, ow, {})
  check(not contains(ow.npcs, stale) and not contains(ow.entities, stale),
    "unowned restored follower is purged from both world lists")
  local firstNpcCount, firstEntityCount = 0, 0
  for _, value in ipairs(ow.npcs) do if value == first then firstNpcCount = firstNpcCount + 1 end end
  for _, value in ipairs(ow.entities) do
    if value == first then firstEntityCount = firstEntityCount + 1 end
  end
  eq(firstNpcCount, 1, "owned follower has one NPC membership")
  eq(firstEntityCount, 1, "owned follower has one draw membership")
  check((engine.diag.orphanMembershipPurges or 0) >= 4,
    "membership repair is observable in diagnostics")

  second._wildsDoorQueued = true
  engine:_normalizeTrailerMembership(ow, ow.pokepcTrailers)
  check(not contains(ow.npcs, second) and not contains(ow.entities, second),
    "door-queued follower remains intentionally hidden")
  second._wildsDoorQueued = nil
  engine:_normalizeTrailerMembership(ow, ow.pokepcTrailers)
  check(contains(ow.npcs, second) and contains(ow.entities, second),
    "owned follower dropped by restore is reattached")
end

-- DISALLOW resolves an impossible one-cell reversal in physical order;
-- ALLOW preserves party order by permitting the required overlap.
do
  local function corridorMap()
    return {
      id = "CORRIDOR", def = { id = "CORRIDOR", tileset = "OVERWORLD" },
      inBounds = function(_, x, y) return x >= 0 and x < 12 and y == 5 end,
      isWalkableCell = function(_, x, y) return x >= 0 and x < 12 and y == 5 end,
      isWaterCell = function() return false end,
    }
  end
  local party, followers, goals = {}, {}, {}
  for i = 1, 6 do
    party[i] = { species = "REVERSE" .. i, hp = 10 }
    followers[i] = trailer(party[i], 2 + i, 5, i)
    goals[i] = { x = 2 + i, y = 5 }
  end
  local ow, game = world(party, followers, goals)
  ow.map = corridorMap()
  ow.player.cellX, ow.player.cellY, ow.player.facing = 2, 5, "right"
  ow.pokepcTrailHead = { x = 2, y = 5 }
  local engine = engineFor(6)
  testOptions.follower_stacking = "disallow"

  local unique = true
  local function inspectReservations()
    local occupied = {}
    for _, follower in ipairs(followers) do
      local x = follower.moving and follower.targetX or follower.cellX
      local y = follower.moving and follower.targetY or follower.cellY
      local key = tostring(x) .. "," .. tostring(y)
      if occupied[key] then unique = false end
      occupied[key] = true
    end
  end
  for x = 3, 9 do
    ow.player.moving, ow.player.targetX, ow.player.targetY = true, x, 5
    engine:syncTrailers(game, ow, {})
    engine:advanceAllTrailers(ow)
    engine:_chainCatchUpSteps(game, ow)
    inspectReservations()
    ow.player.cellX, ow.player.cellY = x, 5
    ow.player.moving, ow.player.targetX, ow.player.targetY = false, nil, nil
  end
  check(unique, "DISALLOW keeps corridor reservations unique")
  engine:syncTrailers(game, ow, {})
  check(ow._wildsFollowerPhysicalMode == true,
    "DISALLOW records temporary physical order")
  eq(ow._wildsFollowerPhysicalOrder[1], followers[6],
    "nearest physical follower becomes temporary slot one")

  ow.player.moving, ow.player.targetX, ow.player.targetY = true, 10, 5
  engine:syncTrailers(game, ow, {})
  local moving = 0
  for _, follower in ipairs(followers) do if follower.moving then moving = moving + 1 end end
  eq(moving, 6, "DISALLOW releases the physical train on one cadence")
  for i = 1, 6 do
    eq(goals[i].x, 10 - i,
      "physical routing preserves trail slot " .. i)
  end
  ow.player.cellX, ow.player.cellY = 10, 5
  ow.player.moving, ow.player.targetX, ow.player.targetY = false, nil, nil
  for _ = 1, 120 do
    engine:syncTrailers(game, ow, {})
    engine:advanceAllTrailers(ow)
    engine:_chainCatchUpSteps(game, ow)
    inspectReservations()
  end
  check(unique, "DISALLOW catch-up remains non-overlapping")
  for rank, originalIndex in ipairs({ 6, 5, 4, 3, 2, 1 }) do
    eq(followers[originalIndex].cellX, 10 - rank,
      "physical follower rank " .. rank .. " settles behind trainer")
  end

  testOptions.follower_stacking = "allow"
  engine._optCache = {}
  engine:onOptionsChanged({ key = "follower_stacking", game = game })
  check(ow._wildsFollowerPhysicalMode == nil,
    "switching to ALLOW retires physical order without rebuilding")
  for i, follower in ipairs(followers) do
    eq(ow.pokepcTrailers[i], follower,
      "stacking mode switch preserves follower object " .. i)
    check(contains(ow.entities, follower),
      "stacking mode switch keeps follower " .. i .. " visible")
  end
  testOptions.follower_stacking = nil
end

-- At a bend, a blocked primary axis falls back to legal progress.
do
  local mon = { species = "A", hp = 10 }
  local follower = trailer(mon, 1, 1, 1)
  local ow, game = world({ mon }, { follower }, { { x = 2, y = 2 } })
  ow.map = testMap({ ["2,1"] = true })
  ow.player.cellX, ow.player.cellY = 3, 2
  ow.pokepcTrailHead = { x = 3, y = 2 }
  local engine = engineFor(1)
  testOptions.follower_stacking = "disallow"
  engine:syncTrailers(game, ow, { catchUp = true })
  check(follower.moving == true, "bent-corridor follower begins an alternate step")
  eq(follower.targetX, 1, "bent-corridor alternate step keeps x")
  eq(follower.targetY, 2, "bent-corridor alternate step advances y")
  testOptions.follower_stacking = nil
end

-- An unreachable ordinary target must not make a follower pace between two
-- cells. Moving away is valid only when the bounded route search proves the
-- rest of the detour (as in the tree-line fixture below).
do
  local mon = { species = "POCKET", hp = 10 }
  local follower = trailer(mon, 1, 1, 1)
  follower.facing = "down"
  local ow, game = world({ mon }, { follower }, { { x = 3, y = 1 } })
  local allowed = { ["1,1"] = true, ["1,2"] = true, ["3,1"] = true }
  ow.map = testMap()
  ow.map.isWalkableCell = function(_, x, y)
    return allowed[tostring(x) .. "," .. tostring(y)] == true
  end
  local engine = engineFor(1)
  testOptions.follower_stacking = "disallow"
  local started = engine:_assignTrailerStep(
    game, ow, follower, 3, 1, "land", "party_trailer", 1, "down")
  check(started == true and follower.targetY == 2,
    "disconnected ordinary pocket may take one reservation sidestep")
  ControlEngine.advanceTrailerStep(follower, ow.map, ow.entities)
  local corrected = engine:_assignTrailerStep(
    game, ow, follower, 3, 1, "land", "party_trailer", 1, "down")
  check(corrected == true and follower.targetY == 1,
    "one corrective reversal remains available")
  ControlEngine.advanceTrailerStep(follower, ow.map, ow.entities)
  engine:syncTrailers(game, ow, {})
  check(follower.moving == false,
    "second stable-target reversal cannot continue a two-cell pace")
  testOptions.follower_stacking = nil
end

-- A ledge-separated follower can route around a tree line even when the first
-- correct step temporarily increases its distance from the trail goal.
do
  local mon = { species = "ROUTER", hp = 10 }
  local follower = trailer(mon, 1, 1, 1)
  follower.facing = "right"
  local blockers = { ["2,0"] = true, ["2,1"] = true, ["2,2"] = true }
  local ow, game = world({ mon }, { follower }, { { x = 5, y = 1 } })
  ow.map = testMap(blockers)
  ow.player.cellX, ow.player.cellY = 6, 1
  ow.pokepcTrailHead = { x = 6, y = 1 }
  local engine = engineFor(1)
  testOptions.follower_stacking = "disallow"
  engine:syncTrailers(game, ow, { catchUp = true })
  check(follower.moving == true, "tree-detour follower starts routing")
  eq(follower.targetX, 1, "tree-detour first step does not enter the blocker")
  eq(follower.targetY, 2, "tree-detour first step moves away from the goal")
  for _ = 1, 160 do
    engine:advanceAllTrailers(ow)
    engine:syncTrailers(game, ow, { catchUp = true })
  end
  eq(follower.cellX, 5, "tree-detour follower reaches goal x")
  eq(follower.cellY, 1, "tree-detour follower reaches goal y")
  check(follower.moving == false, "tree-detour follower rejoins the convoy")
  testOptions.follower_stacking = nil
end

-- A compact two-column knot continues resolving after the trainer stops.
do
  local party, followers = {}, {}
  local starts = {
    { 7, 4 }, { 8, 4 }, { 7, 5 }, { 8, 5 }, { 7, 6 }, { 8, 6 },
  }
  local goals = {
    { x = 5, y = 6 }, { x = 5, y = 7 }, { x = 5, y = 8 },
    { x = 5, y = 9 }, { x = 5, y = 10 }, { x = 5, y = 11 },
  }
  for i = 1, 6 do
    party[i] = { species = "KNOT" .. i, hp = 10 }
    followers[i] = trailer(party[i], starts[i][1], starts[i][2], i)
  end
  local ow, game = world(party, followers, goals)
  local engine = engineFor(6)
  testOptions.follower_stacking = "disallow"
  local sawMotion = false
  for _ = 1, 240 do
    engine:syncTrailers(game, ow, {})
    for _, follower in ipairs(followers) do
      if follower.moving then sawMotion = true end
    end
    engine:advanceAllTrailers(ow)
    engine:_chainCatchUpSteps(game, ow)
  end
  check(sawMotion, "stationary trainer lets a knotted convoy move")
  local occupied = {}
  for i, follower in ipairs(followers) do
    eq(follower.cellX, goals[i].x, "knotted follower " .. i .. " reaches goal x")
    eq(follower.cellY, goals[i].y, "knotted follower " .. i .. " reaches goal y")
    local key = tostring(follower.cellX) .. "," .. tostring(follower.cellY)
    check(not occupied[key], "knotted followers finish without overlap at " .. key)
    occupied[key] = true
  end
  testOptions.follower_stacking = nil
end

if failures > 0 then os.exit(1) end
print("follower lifecycle continuity proof passed")
