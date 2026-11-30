-- Controller bank (ap/bank.lua with ap/drivers/rsc.lua): emergency zero with a failing
-- controller, failed writes, and a controller lost in flight.
-- Run from the repo root: lua tests/test_actuators_rsc.lua
package.path = "./?.lua;" .. package.path
local A = require("tests.assert")
local actuators = require("ap.bank")
local layout = require("ap.layout")
local cfg = dofile("tests/cfg.lua")("rsc")

-- Fake controllers: target[id] is what is on the block; raise[id] makes
-- setTargetSpeed fail (a number counts down the failures, true is forever).
local function fixture(start)
  local target, raise, calls = {}, {}, {}
  local devices = {}
  for _, id in ipairs(layout.of(cfg).order) do
    target[id] = start[id] or 0
    devices[id] = {
      getTargetSpeed = function() return target[id] end,
      setTargetSpeed = function(v)
        calls[#calls + 1] = { id = id, rpm = v }
        local r = raise[id]
        if r == true or (type(r) == "number" and r > 0) then
          if type(r) == "number" then raise[id] = r - 1 end
          error("controller " .. id .. " failed", 0)
        end
        target[id] = v
      end,
    }
  end
  local bank = actuators.new(cfg, devices)
  bank:seed()
  return bank, target, raise, calls, devices
end

-- KILL with one controller that keeps failing: the others are zeroed at
-- once, the failing one is tried again about every 0.5 s, and nothing else
-- is written in between.
do
  local start = { lift = 900, thrust = 800, bow_port = 500, bow_stbd = 500, stern_port = 500, stern_stbd = 500 }
  local bank, target, raise, calls = fixture(start)
  raise.thrust = true
  bank:kill()
  local zeroed_by = nil
  local attempts, between_ok = 0, true
  for i = 0, 40 do
    local id = bank:service(i * 0.05)
    if id == "thrust" then attempts = attempts + 1 end
    local others_zero = true
    for _, ch in ipairs(layout.of(cfg).order) do
      if ch ~= "thrust" and target[ch] ~= 0 then others_zero = false end
    end
    if others_zero and not zeroed_by then zeroed_by = i + 1 end
    if zeroed_by and zeroed_by < i + 1 and id ~= nil and id ~= "thrust" then between_ok = false end
  end
  A.eq(zeroed_by ~= nil and zeroed_by <= 10, true, "every working controller zeroed within 10 service calls ("
    .. tostring(zeroed_by) .. ")")
  A.eq(attempts >= 2 and attempts <= 6, true, "failing controller tried 2..6 times in 2 s (" .. attempts .. ")")
  A.eq(between_ok, true, "service writes nothing else between the retries")
  for _, c in ipairs(calls) do A.eq(c.rpm, 0, "only zeros are written during KILL") end
  A.eq(bank:applied("thrust"), 800, "the failing controller keeps its last known RPM")
  A.eq(bank.urgent, true, "KILL stays urgent while a controller is not at 0")
end

-- A failed write leaves the controller where it was, so the next write
-- still slews from there instead of jumping to the target.
do
  local bank, _, raise, calls = fixture({})
  raise.thrust = 1
  bank:set("thrust", cfg.actuators.thrust.cap)
  local t = 0
  while #calls < 2 and t < 5 do
    bank:service(t)
    t = t + 0.05
  end
  A.eq(#calls, 2, "the write is tried again")
  local slew = cfg.actuator.slew.thrust
  A.eq(calls[1].rpm, slew, "first write is one slew step")
  A.eq(calls[2].rpm, slew, "the retry after a failure is one slew step, not the target")
  A.eq(bank:applied("thrust"), slew, "applied follows the write that worked")
end

-- A controller lost in flight: modelled at its last RPM and reported; when
-- it comes back only it is seeded.
do
  local bank, target, _, _, devices = fixture({ lift = 900, thrust = 1200 })
  A.eq(bank:group_lost("thrust"), false, "nothing lost at start")
  bank:set_device("thrust", nil)
  A.eq(bank:applied("thrust"), 1200, "a lost controller keeps its applied RPM")
  A.eq(bank:group_lost("thrust"), true, "the thrust group is lost")
  A.eq(bank:group_lost("lift"), false, "the lift group is not")
  A.eq(bank:group_lost("rcs"), false, "the RCS group is not")
  local label = cfg.actuators.thrust.label
  local found = false
  for _, a in ipairs(bank:alerts(0)) do
    if a == "LOST " .. label .. " AT 1200 RPM" then found = true end
  end
  A.eq(found, true, "alerts show LOST " .. label .. " AT 1200 RPM")
  A.eq(bank:service(0) ~= "thrust", true, "a lost controller is not written")

  bank.ch.lift.prop = 123
  target.thrust = 1000
  bank:set_device("thrust", devices.thrust)
  bank:seed("thrust")
  A.eq(bank:applied("thrust"), 1000, "the attached controller is seeded from the block")
  A.eq(bank.ch.lift.prop, 123, "seeding one controller leaves another's prop alone")
  A.eq(bank:group_lost("thrust"), false, "attached again")

  -- A controller missing from the start has no RPM to report.
  local bank2 = actuators.new(cfg, {})
  local missing = false
  for _, a in ipairs(bank2:alerts(0)) do
    if a == "MISSING " .. label then missing = true end
  end
  A.eq(missing, true, "a controller never seen is MISSING")
end

print("ALL ACTUATOR CHECKS PASSED")
