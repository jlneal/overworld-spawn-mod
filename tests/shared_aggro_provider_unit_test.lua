-- Transport-neutral authoritative target selection.
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; io.stderr:write("FAIL: " .. label .. "\n") end
end
local function eq(a, b, label)
  check(a == b, label .. " (got " .. tostring(a) .. ", want " .. tostring(b) .. ")")
end

local behavior = {
  playerInSight = function(_, player, _, _, _, opts)
    return player.visible == true and (not opts.waterOnly or player.surfing == true)
  end,
}
local modules = {
  config = {}, behavior = behavior, movement = {},
  voxel_adapter = { new = function() return {} end }, debug_log = {},
  spawn_fx = {}, surface = { WATER = "WATER" }, water_spawn = {},
  safari_compat = {}, grass = {}, palette_watch = {},
}
local V = { require = function(name) return assert(modules[name], name) end }
local BehaviorTick = assert(loadfile("lib/behavior_tick.lua"))(V)
local entity = { cellX = 5, cellY = 5 }
local function target(id, x, y, visible, surfing)
  return { id = id, player = { cellX = x, cellY = y,
    visible = visible, surfing = surfing == true } }
end

local picked, saw = BehaviorTick.selectSharedTarget(entity, {
  target("bob", 6, 5, false), target("ann", 9, 5, true),
}, {}, {}, 5, false)
eq(picked.id, "ann", "visible target wins over an unseen nearer target")
eq(saw, true, "visible target reports canonical detection")

picked = BehaviorTick.selectSharedTarget(entity, {
  target("bob", 6, 5, true), target("ann", 4, 5, true),
}, {}, {}, 5, false)
eq(picked.id, "ann", "equal-distance targets break ties by stable id")

picked = BehaviorTick.selectSharedTarget(entity, {
  target("ann", 6, 5, true, false), target("bob", 8, 5, true, true),
}, {}, {}, 5, true)
eq(picked.id, "bob", "water aggro selects only a surfing target")

check(not BehaviorTick.contactBelongsHere({
  _sharedFieldActive = true, _sharedFieldAuthority = true,
}, { behaviorState = { aggroTargetId = "bob", aggroTargetLocal = false } }),
  "authority does not open a remote target's encounter locally")
check(BehaviorTick.contactBelongsHere({}, { behaviorState = {} }),
  "solo contact retains ordinary behavior")

if failures > 0 then os.exit(1) end
print(string.format("%d/%d checks passed (shared aggro provider)", checks, checks))
