-- Canonical party-target selection proof surface.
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
  safari_compat = {}, grass = {},
  palette_watch = { new = function() return {} end },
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
eq(picked.id, "ann", "a visible party trainer wins over a nearer unseen one")
eq(saw, true, "the choice reports that canonical detection occurred")

picked = BehaviorTick.selectSharedTarget(entity, {
  target("bob", 6, 5, true), target("ann", 4, 5, true),
}, {}, {}, 5, false)
eq(picked.id, "ann", "equal-distance detections break ties by stable player id")

picked, saw = BehaviorTick.selectSharedTarget(entity, {
  target("bob", 8, 5, false), target("ann", 10, 5, false),
}, {}, {}, 5, false)
eq(picked.id, "bob", "without sight, nearest is the search/pathing reference")
eq(saw, false, "but an unseen reference is not latched as detected")

picked = BehaviorTick.selectSharedTarget(entity, {
  target("ann", 6, 5, true, false), target("bob", 8, 5, true, true),
}, {}, {}, 5, true)
eq(picked.id, "bob", "water aggro ignores a party trainer not known to be surfing")
eq(picked.player.surfing, true, "and retains the valid surfing target fact")

picked = BehaviorTick.selectSharedTarget(entity, {
  target("ann", 6, 5, true, false),
}, {}, {}, 5, true)
eq(picked, nil, "water aggro safely declines when no party target is on water")

local authoritative = { _sharedFieldActive = true, _sharedFieldAuthority = true }
check(not BehaviorTick.contactBelongsHere(authoritative, { behaviorState = {
  aggroTargetId = "bob", aggroTargetLocal = false,
} }), "authority never opens a remote target's battle on the wrong machine")
check(BehaviorTick.contactBelongsHere(authoritative, { behaviorState = {
  aggroTargetId = "ann", aggroTargetLocal = true,
} }), "authority still opens contact when its own trainer was selected")
check(BehaviorTick.contactBelongsHere({}, { behaviorState = {} }),
      "ordinary solo contact keeps the original local behavior")

if failures > 0 then os.exit(1) end
print(string.format("%d/%d checks passed (shared aggro selection)", checks, checks))
