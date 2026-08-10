-- Persistent convoy continuity across doors, roster changes, and corridors.
-- Run: lua tests/follower_continuity_unit_test.lua
package.path = "./?.lua;./?/init.lua;" .. package.path

local failures = 0
local function check(cond, msg)
  if cond then print("ok  " .. msg) else
    failures = failures + 1
    io.stderr:write("FAIL: " .. msg .. "\n")
  end
end
local function eq(a, b, msg)
  check(a == b, string.format("%s (got %s expected %s)", msg, tostring(a), tostring(b)))
end

package.loaded["src.render.SpriteRenderer"] = {
  new = function(def, id) return { def = def, id = id } end,
}
package.loaded["src.world.NPC"] = {
  new = function(_, _, spec)
    return {
      cellX = spec.x, cellY = spec.y, px = spec.x * 16, py = spec.y * 16,
      facing = "down", moving = false, progress = 0, update = function() end,
      pose = function(self) return self.sprite, self.px, self.py, self.facing, 0, false end,
    }
  end,
  walkPhase = function() return 0 end,
}

local modules = {}
local testOptions = {}
local V = { mod = { id = "overworld_wild_spawns", path = ".",
  log = { info = function() end, warn = function() end },
  options = { get = function(_, key) return testOptions[key] end },
  events = { on = function() end }, exports = {} }, path = "." }
function V.require(name)
  if modules[name] then return modules[name] end
  local value = assert(loadfile("lib/" .. name .. ".lua"))(V)
  modules[name] = value
  return value
end
modules.config = { DEFAULTS = { sprite_style = "pokemmo", follower_count = 6 },
  get = function(_, k) return modules.config.DEFAULTS[k] end,
  spriteStyle = function() return "pokemmo" end, debug = function() return false end }
modules.debug_log = { warn = function() end, info = function() end,
  error = function() end, debug = function() end }
modules.tile = { CELL = 16 }
modules.cell_occupancy = { isFollowerEntity = function(e) return e and e.pokepcTrailer end }
modules.surface = { WATER = "WATER" }

local ControlEngine = V.require("follower/control_engine")
local function engineFor(n)
  return ControlEngine.new(V.mod, { settings = {
    followerCount = function() return n end,
    engineMode = function() return "follow" end,
  } })
end
local function mapWith(blocked)
  return { id = "TEST", def = { id = "TEST", tileset = "OVERWORLD" },
    inBounds = function(_, x, y) return x >= 0 and y >= 0 and x < 12 and y < 12 end,
    isWalkableCell = function(_, x, y)
      return x >= 0 and y >= 0 and x < 12 and y < 12 and not (blocked and blocked[x .. "," .. y])
    end,
    isWaterCell = function() return false end }
end
local function trailer(mon, x, y, slot)
  return { pokepcTrailer = true, wildsFollower = true,
    wildsFollowerRole = "party_trailer", pokepcTrailerKind = "mon",
    pokepcTrailerId = "mon:" .. slot, pokepcMon = mon,
    cellX = x, cellY = y, px = x * 16, py = y * 16, facing = "up",
    moving = false, progress = 0, passable = true, update = function() end }
end
local function world(party, trailers, goals, map)
  local player = { cellX = 5, cellY = 5, facing = "up", stepFrames = 4 }
  local npcs = {}
  local entities = { player }
  for _, t in ipairs(trailers or {}) do
    npcs[#npcs + 1] = t
    entities[#entities + 1] = t
  end
  return { map = map or mapWith(), player = player, npcs = npcs, entities = entities,
    pokepcTrailers = trailers or {}, pokepcTrailCells = goals or {},
    pokepcTrailHead = { x = 5, y = 5 }, _wildsFollowerTrailSurface = "land" },
    { save = { party = party, pokepcFollowerCount = 6, pokepcControlMode = "follow" }, data = {} }
end
local function contains(list, value)
  for _, item in ipairs(list or {}) do if item == value then return true end end
  return false
end

-- Fresh room transitions queue invisibly at the doorway.
do
  local party = { { species = "A", hp = 10 }, { species = "B", hp = 10 } }
  local old = { trailer(party[1], 1, 1, 1), trailer(party[2], 1, 2, 2) }
  local ow, game = world(party, old, { { x = 1, y = 1 }, { x = 1, y = 2 } })
  local engine = engineFor(2)
  engine:syncTrailers(game, ow, { mapEnter = true, freshEntry = true })
  for i, t in ipairs(ow.pokepcTrailers) do
    eq(t.cellX, 5, "door follower " .. i .. " queued at arrival x")
    eq(t.cellY, 5, "door follower " .. i .. " queued at arrival y")
    check(t._wildsDoorQueued == true, "door follower " .. i .. " is marked queued")
    check(not contains(ow.entities, t), "door follower " .. i .. " is hidden")
  end
  ow.player.moving, ow.player.targetX, ow.player.targetY = true, 5, 4
  engine:syncTrailers(game, ow, {})
  eq(#ow.entities, 1, "the convoy stays hidden for the trainer's first door step")
  ow.player.cellY, ow.player.targetY = 4, 3
  engine:syncTrailers(game, ow, {})
  check(contains(ow.entities, ow.pokepcTrailers[1]),
        "the first follower emerges when its trail slot opens")
  check(not contains(ow.entities, ow.pokepcTrailers[2]),
        "the second follower remains queued behind it")
end

-- The trainer may walk through followers. Reversing through all six in a
-- one-cell corridor makes party-slot order impossible without follower
-- overlap. Followers hold while crossed, then resume in physical order.
do
  local function corridorMap()
    return { id = "CORRIDOR", def = { id = "CORRIDOR", tileset = "OVERWORLD" },
      inBounds = function(_, x, y) return x >= 0 and x < 12 and y == 5 end,
      isWalkableCell = function(_, x, y) return x >= 0 and x < 12 and y == 5 end,
      isWaterCell = function() return false end }
  end
  local party, trailers, goals = {}, {}, {}
  for i = 1, 6 do
    party[i] = { species = "REVERSE" .. i, hp = 10 }
    trailers[i] = trailer(party[i], 2 + i, 5, i)
    goals[i] = { x = 2 + i, y = 5 }
  end
  local ow, game = world(party, trailers, goals, corridorMap())
  ow.player.cellX, ow.player.cellY = 2, 5
  ow.player.facing = "right"
  ow.pokepcTrailHead = { x = 2, y = 5 }
  local engine = engineFor(6)
  local reservationsUnique = true
  local function uniqueReservations()
    local claimed = {}
    for _, t in ipairs(trailers) do
      local x = t.moving and t.targetX or t.cellX
      local y = t.moving and t.targetY or t.cellY
      local key = x .. "," .. y
      if claimed[key] then reservationsUnique = false end
      claimed[key] = true
    end
  end
  -- Walk through A..F. They remain physically ordered and never claim the
  -- same cell even though the trainer is allowed to share one.
  for x = 3, 9 do
    ow.player.moving, ow.player.targetX, ow.player.targetY = true, x, 5
    engine:syncTrailers(game, ow, {})
    engine:advanceAllTrailers(ow)
    uniqueReservations()
    ow.player.cellX, ow.player.cellY = x, 5
    ow.player.moving, ow.player.targetX, ow.player.targetY = false, nil, nil
  end
  check(reservationsUnique, "trainer crossing keeps follower reservations unique")
  engine:syncTrailers(game, ow, {})
  check(ow._wildsFollowerPhysicalMode == true,
        "corridor reversal records temporary physical order")
  eq(ow._wildsFollowerPhysicalOrder[1], trailers[6],
     "nearest physical follower becomes temporary slot one")

  -- One clear trainer step proves the reversed physical train can resume.
  ow.player.moving, ow.player.targetX, ow.player.targetY = true, 10, 5
  engine:syncTrailers(game, ow, {})
  local movingTogether = 0
  for _, t in ipairs(trailers) do
    if t.moving then movingTogether = movingTogether + 1 end
  end
  eq(movingTogether, 6,
     "physical-order scheduler releases the whole train on one cadence")
  ow.player.cellX, ow.player.cellY = 10, 5
  ow.player.moving, ow.player.targetX, ow.player.targetY = false, nil, nil
  for tick = 1, 120 do
    engine:syncTrailers(game, ow, {})
    engine:advanceAllTrailers(ow)
    uniqueReservations()
  end
  check(reservationsUnique, "physical-order catch-up keeps reservations unique")
  for rank, originalIndex in ipairs({ 6, 5, 4, 3, 2, 1 }) do
    local t = trailers[originalIndex]
    eq(t.cellX, 10 - rank, "physical follower rank " .. rank .. " resumes behind trainer")
    eq(t.cellY, 5, "physical follower rank " .. rank .. " stays in corridor")
  end

  -- ALLOW chooses the other side of the policy: preserve party-slot goals and
  -- permit overlap/pass-through where the one-wide reversal requires it.
  engine._optCache.follower_stacking = "allow"
  ow._wildsFollowerPhysicalMode = nil
  ow._wildsFollowerCrossing = nil
  ow._wildsFollowerPhysicalOrder = nil
  ow.player.cellX, ow.player.cellY = 2, 5
  ow.player.moving, ow.player.targetX, ow.player.targetY = false, nil, nil
  ow.pokepcTrailHead = { x = 2, y = 5 }
  for i, t in ipairs(trailers) do
    t.cellX, t.cellY, t.px, t.py = 2 + i, 5, (2 + i) * 16, 5 * 16
    t.targetX, t.targetY, t.moving, t.progress = nil, nil, false, 0
    goals[i] = { x = 2 + i, y = 5 }
  end
  ow.pokepcTrailCells = goals
  for x = 3, 10 do
    ow.player.moving, ow.player.targetX, ow.player.targetY = true, x, 5
    engine:syncTrailers(game, ow, {})
    engine:advanceAllTrailers(ow)
    ow.player.cellX, ow.player.cellY = x, 5
    ow.player.moving, ow.player.targetX, ow.player.targetY = false, nil, nil
  end
  for _ = 1, 240 do
    engine:syncTrailers(game, ow, {})
    engine:advanceAllTrailers(ow)
  end
  check(ow._wildsFollowerPhysicalMode == nil,
        "ALLOW never adopts temporary physical order")
  for i, t in ipairs(trailers) do
    eq(t.cellX, 10 - i, "ALLOW preserves party follower slot " .. i)
    eq(t.cellY, 5, "ALLOW follower " .. i .. " stays in corridor")
  end
end

-- A deposit/withdrawal preserves survivors and adds only the new object.
do
  local a, b, c = { species = "A", hp = 10 }, { species = "B", hp = 10 }, { species = "C", hp = 10 }
  local ta, tb = trailer(a, 5, 6, 1), trailer(b, 5, 7, 2)
  local ow, game = world({ a, b }, { ta, tb }, { { x = 5, y = 6 }, { x = 5, y = 7 } })
  local engine = engineFor(2)
  game.save.party = { a, c }
  engine:syncTrailers(game, ow, {})
  eq(ow.pokepcTrailers[1], ta, "surviving follower object is retained")
  eq(ta.cellY, 6, "surviving follower position is retained")
  check(not contains(ow.entities, tb), "deposited follower is removed")
  eq(ow.pokepcTrailers[2].pokepcMon, c, "withdrawn Pokemon gets one new follower")
  check(ow.pokepcTrailers[2]._wildsDoorQueued == true, "new follower waits for a trail slot")
end

-- Switching only the stacking policy must not rebuild or blink the convoy.
do
  local a, b = { species = "A", hp = 10 }, { species = "B", hp = 10 }
  local ta, tb = trailer(a, 5, 6, 1), trailer(b, 5, 7, 2)
  ta.moving, ta.targetX, ta.targetY, ta.progress = true, 6, 6, 2
  local ow, game = world({ a, b }, { ta, tb }, {
    { x = 6, y = 6 }, { x = 5, y = 7 },
  })
  game.overworld = ow
  ow._wildsFollowerPhysicalMode = true
  ow._wildsFollowerPhysicalOrder = { tb, ta }
  local engine = engineFor(2)
  local beforeProgress = ta.progress

  testOptions.follower_stacking = "allow"
  engine:onOptionsChanged({ key = "follower_stacking", game = game })
  eq(ow.pokepcTrailers[1], ta, "ALLOW switch preserves first follower object")
  eq(ow.pokepcTrailers[2], tb, "ALLOW switch preserves second follower object")
  eq(ta.cellX, 5, "ALLOW switch preserves live follower position")
  eq(ta.targetX, 6, "ALLOW switch preserves in-flight destination")
  eq(ta.progress, beforeProgress, "ALLOW switch preserves animation progress")
  check(contains(ow.entities, ta) and contains(ow.entities, tb),
        "ALLOW switch keeps followers visible")
  check(ow._wildsFollowerPhysicalMode == nil,
        "ALLOW switch retires nearest-first policy in place")

  testOptions.follower_stacking = "disallow"
  engine:onOptionsChanged({ key = "follower_stacking", game = game })
  eq(ow.pokepcTrailers[1], ta, "DISALLOW switch preserves first follower object")
  eq(ta.cellX, 5, "DISALLOW switch preserves live follower position")
  eq(ta.progress, beforeProgress, "DISALLOW switch preserves animation progress")
  check(contains(ow.entities, ta) and contains(ow.entities, tb),
        "DISALLOW switch keeps followers visible")
  testOptions.follower_stacking = nil
end

-- At a bend, a blocked X reduction must fall back to legal Y progress.
do
  local mon = { species = "A", hp = 10 }
  local t = trailer(mon, 1, 1, 1)
  local ow, game = world({ mon }, { t }, { { x = 2, y = 2 } }, mapWith({ ["2,1"] = true }))
  ow.player.cellX, ow.player.cellY = 3, 2
  ow.pokepcTrailHead = { x = 3, y = 2 }
  local engine = engineFor(1)
  engine:syncTrailers(game, ow, { catchUp = true })
  check(t.moving == true, "corridor follower begins a legal alternate step")
  eq(t.targetX, 1, "corridor alternate step keeps x")
  eq(t.targetY, 2, "corridor alternate step advances y")
end

-- A compact convoy can finish in a two-column traffic knot after the trainer
-- stops.  It must keep resolving its already-published trail goals without a
-- fresh player step; otherwise the stationary-head fast path freezes all six
-- followers forever.
do
  local party, trailers = {}, {}
  local starts = {
    { 7, 4 }, { 8, 4 }, { 7, 5 },
    { 8, 5 }, { 7, 6 }, { 8, 6 },
  }
  local goals = {
    { x = 5, y = 6 }, { x = 5, y = 7 }, { x = 5, y = 8 },
    { x = 5, y = 9 }, { x = 5, y = 10 }, { x = 5, y = 11 },
  }
  for i = 1, 6 do
    party[i] = { species = "KNOT" .. i, hp = 10 }
    trailers[i] = trailer(party[i], starts[i][1], starts[i][2], i)
  end
  local ow, game = world(party, trailers, goals)
  local engine = engineFor(6)
  local sawMotion = false
  for _ = 1, 240 do
    engine:syncTrailers(game, ow, {})
    for _, t in ipairs(trailers) do
      if t.moving then sawMotion = true end
    end
    engine:advanceAllTrailers(ow)
  end
  check(sawMotion, "stationary trainer still lets a knotted convoy move")
  local occupied = {}
  for i, t in ipairs(trailers) do
    eq(t.cellX, goals[i].x, "knotted follower " .. i .. " reaches goal x")
    eq(t.cellY, goals[i].y, "knotted follower " .. i .. " reaches goal y")
    local key = t.cellX .. "," .. t.cellY
    check(not occupied[key], "knotted followers finish without overlap at " .. key)
    occupied[key] = true
  end
end

if failures > 0 then os.exit(1) end
print("follower continuity proof passed")
