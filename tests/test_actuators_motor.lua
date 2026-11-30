-- Motor cadence and emergency behavior against the real motor bank.
package.path = "./?.lua;" .. package.path
local actuators = require("ap.bank")
local layout = require("ap.layout")
local world = require("tests.world_motor")
local cfg = dofile("tests/cfg.lua")("bomber")

local function fixture(delay)
  local now, calls = 0, {}
  local w = world.new(cfg.actuators, { lift = 100 }, cfg.gravity)
  local devices = {}
  for id, dev in pairs(w.devices) do
    devices[id] = {
      getSpeed = dev.getSpeed,
      setSpeed = function(v)
        calls[#calls + 1] = { id = id, t = now, rpm = v }
        dev.setSpeed(v)
        now = now + (delay or 0)
      end,
    }
  end
  local bank = actuators.new(cfg, devices, function() return now end)
  bank:seed()
  return bank, w, calls, function(t) now = t end, function() return now end
end

-- A recently written partner cannot be dragged into another motor's batch.
for _, group in ipairs({ "lift", "rcs", "thrust" }) do
  local bank, _, calls, time = fixture()
  local ids = layout.of(cfg).groups[group]
  for i, id in ipairs(ids) do
    bank.ch[id].last_write = i == #ids and 0.9 or 0
    bank:set(id, 500)
  end
  time(1)
  assert(bank:service(1) == nil, group .. " batch rewrote a partner before its interval")
  assert(#calls == 0)
  time(2)
  assert(bank:service(2) == ids[1])
  local pinned = calls[1].rpm
  for _, id in ipairs(ids) do bank:set(id, 900) end
  for i = 2, #ids do
    local t = 2 + (i - 1) * 0.05
    time(t)
    assert(bank:service(t) == ids[i])
    assert(calls[i].rpm == pinned, "batch target changed halfway through")
  end
end

-- Repeated requests, mixed lift corners and RCS reversals cannot build an
-- unsafe downstream flicker score. Normal writes are spaced for each motor.
do
  local bank, w, calls, time = fixture()
  for tick = 1, 2400 do
    local t = tick * 0.05
    time(t)
    local high = math.floor(tick / 7) % 2 == 0
    for i, id in ipairs(layout.of(cfg).order) do
      local rpm = high and 1000 or 100
      if i <= 4 and i % 2 == 0 then rpm = high and 100 or 1000 end
      bank:set(id, rpm)
    end
    bank:service(t)
    w.step(0.05)
  end
  local last, seen = {}, {}
  for _, call in ipairs(calls) do
    local group = bank.ch[call.id].group
    if last[call.id] then
      assert(call.t - last[call.id] + 1e-6 >= cfg.actuator.min_interval[group],
        call.id .. " normal writes violated minimum interval")
    end
    last[call.id], seen[call.id] = call.t, true
  end
  for _, id in ipairs(layout.of(cfg).order) do assert(seen[id], id .. " starved of writes") end
  local score, id = w.peak_flicker()
  assert(score <= 20, tostring(id) .. " accumulated flicker: " .. score)
  assert(w.pusher_split_max <= 1, "pusher pair split across nonconsecutive ticks")
  print("Rapid requests: peak bearing flicker " .. score .. ", " .. #calls .. " writes")
end

-- Pace from completion of the yielding call. Emergency zero overrides this
-- wait and discards the remaining nonzero batch targets.
do
  local bank, _, calls, time, clock = fixture(0.2)
  bank:set("thrust_port", 400)
  time(1)
  bank:service(1)
  bank:set("thrust_port", 800)
  bank:set("thrust_stbd", 800)
  time(2.05)
  assert(bank:service(2.05) == nil, "next write paced from start, not completion")
  time(2.2)
  assert(bank:service(2.2) == "thrust_port", "eligible write was not released")
  bank:kill()
  local t = clock()
  assert(bank:service(t) == "lift_bow_port", "kill waited for normal pacing")
  for _ = 1, #layout.of(cfg).order do bank:service(clock()) end
  for _, c in pairs(bank.ch) do assert(c.applied == 0, c.id .. " not killed") end
  for i = 3, #calls do assert(calls[i].rpm == 0, "stale batch survived kill") end
end

-- KILL with one motor whose write keeps failing: the others still reach 0
-- at once, and the failing one is retried every 0.5 s, not every tick.
do
  local bank, _, calls, time = fixture()
  local attempts = 0
  bank.ch.bow_port.dev = {
    setSpeed = function() attempts = attempts + 1; error("motor gone", 0) end,
  }
  for _, c in pairs(bank.ch) do c.applied = 500 end
  bank:kill()
  local tick = 0
  for t = 0, 2 - 1e-9, 0.05 do
    tick = tick + 1
    time(t)
    local before = attempts
    local id = bank:service(t)
    if tick == 10 then
      for _, c in pairs(bank.ch) do
        assert(c.id == "bow_port" or c.applied == 0, c.id .. " not zero within 10 service calls")
      end
    end
    if tick > 10 then
      if attempts > before then
        assert(id == "bow_port", "attempt not reported as bow_port")
      else
        assert(id == nil, "service wrote " .. tostring(id) .. " between attempts")
      end
    end
  end
  assert(attempts >= 2 and attempts <= 6, "failing motor attempted " .. attempts .. " times in 2 s")
  assert(bank.ch.bow_port.fault, "failing motor shows its fault")
  for _, call in ipairs(calls) do assert(call.rpm == 0, "kill wrote a nonzero RPM") end
end

-- A failed write leaves applied where it was, so the retry still slews.
do
  local bank, _, calls, time = fixture()
  local fail_next = true
  local inner = bank.ch.thrust_port.dev.setSpeed
  bank.ch.thrust_port.dev.setSpeed = function(v)
    if fail_next then fail_next = false; error("busy", 0) end
    inner(v)
  end
  bank.ch.thrust_port.applied, bank.ch.thrust_stbd.applied = 0, 0
  bank:set("thrust_port", 10000)
  time(1)
  assert(bank:service(1) == "thrust_port", "first write attempted")
  assert(bank:applied("thrust_port") == 0, "failed write changed applied")
  assert(#calls == 0, "failed write recorded as made")
  time(2.1)
  assert(bank:service(2.1) == "thrust_port", "write retried after the interval")
  assert(calls[1].rpm == 900, "retry jumped to " .. tostring(calls[1].rpm) .. " instead of slewing to 900")
end

-- A motor that goes away is modelled at its last RPM; one that comes back
-- is read again without disturbing the others.
do
  local bank, w = fixture()
  local dev = bank.ch.thrust_port.dev
  bank.ch.thrust_port.applied = 1773
  bank.ch.thrust_port.fault = "old"
  assert(not bank:group_lost("thrust"), "thrust lost with both pushers present")
  bank:set_device("thrust_port", nil)
  assert(bank:applied("thrust_port") == 1773, "lost motor forgot its RPM")
  assert(bank.ch.thrust_port.fault == nil, "lost motor keeps a write fault")
  assert(bank:group_lost("thrust"), "group_lost misses the lost pusher")
  assert(not bank:group_lost("lift"), "lift reported lost")
  local found = false
  for _, a in ipairs(bank:alerts(0)) do
    if a == "LOST L8 PUSH PORT AT 1773 RPM" then found = true end
    assert(a ~= "MISSING L8 PUSH PORT", "lost motor reported as missing")
  end
  assert(found, "no LOST alert for the pusher")
  bank.ch.lift_bow_port.prop = 1234
  w.cmd.thrust_port = 600
  bank:set_device("thrust_port", dev)
  bank:seed("thrust_port")
  assert(bank:applied("thrust_port") == 600, "reattached motor not read again")
  assert(bank.ch.lift_bow_port.prop == 1234, "seeding one motor changed another's prop")
  assert(not bank:group_lost("thrust"), "thrust still lost after reattach")
  for _, a in ipairs(bank:alerts(0)) do assert(not a:find("PUSH PORT", 1, true), "alert left: " .. a) end
end

-- A motor absent from the start is reported missing.
do
  local bank = fixture()
  bank:set_device("lift_bow_port", nil)
  bank.ch.lift_bow_port.applied = nil
  local found = false
  for _, a in ipairs(bank:alerts(0)) do
    if a == "MISSING E7 LIFT BOW PORT" then found = true end
  end
  assert(found, "no MISSING alert for a motor never seen")
end
print("ALL ACTUATOR CHECKS PASSED")
