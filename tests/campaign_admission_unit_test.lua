local Admission = assert(loadfile("lib/campaign_admission.lua"))({})
local calls, warnings = 0, 0
local mod = { log = { warn = function() warnings = warnings + 1 end } }
function mod.find(id)
  assert(id == "rby_shared_campaign")
  return { exports = { wildEncounterAdmission = function(source)
    calls = calls + 1; assert(source == "overworld")
    return { allow = false, handled = true, consumeEncounter = false }
  end } }
end
local allowed, decision = Admission.admit(mod, "overworld")
assert(not allowed and decision.handled and decision.consumeEncounter == false,
  "an unprepared journey preserves the visible actor before battle mutation")
assert(calls == 1, "one encounter asks campaign policy exactly once")
mod.find = function() return nil end
assert(Admission.admit(mod, "overworld") == true,
  "an install without campaign content keeps native Wilds behavior")
mod.find = function() error("broken lookup") end
assert(Admission.admit(mod, "overworld") == false and warnings == 1,
  "provider failures preserve the spawn and report the compatibility fault")
print("Wilds campaign admission: 4 assertions passed")
