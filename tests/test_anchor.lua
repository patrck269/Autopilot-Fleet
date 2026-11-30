-- The Eureka anchor on a redstone relay (ap/anchor.lua through
-- ap/weapons.lua), flown on the test bomber with a fake relay. While
-- anchored the model hull is frozen (a static VS ship does not move).
-- Run from the repo root: lua tests/test_anchor.lua
package.path = "./?.lua;" .. package.path
local plant = require("tests.plant")
local weapons = require("ap.weapons")
local cmdline = require("ap.cmdline")

local K900 = 10 / (plant.rho(62) * 900 * 900)
local BOW_X = { x = 1, y = 0, z = 0 }
local SIDES = { "top", "bottom", "left", "right", "front", "back" }
local RELAY = "redstone_relay_93"
local ANCHORED = "ANCHORED: TYPE 'anchor off' TO RELEASE"

local failures = 0
local function check(cond, label, detail)
  if cond then
    print("  ok    " .. label)
  else
    failures = failures + 1
    print("  FAIL  " .. label .. (detail and ("  (" .. detail .. ")") or ""))
  end
end

-- A fake relay keeping its outputs (start: every side at start).
local function fake_relay(start)
  local out = {}
  for _, side in ipairs(SIDES) do out[side] = start == true end
  return {
    out = out,
    setOutput = function(side, value) out[side] = value end,
    getOutput = function(side) return out[side] end,
  }
end

-- Every side of the relay at value?
local function all_sides(relay, value)
  for _, side in ipairs(SIDES) do
    if relay.out[side] ~= value then return false end
  end
  return true
end

-- The ship's weapons (and so its anchor) with relay as the anchor relay
-- (nil: missing), wrapped the way the flight program does.
local function arm(sim, relay)
  local P = {
    isPresent = function(name) return name == RELAY and relay ~= nil end,
    hasType = function(name, t) return name == RELAY and relay ~= nil and t == "redstone_relay" end,
    getType = function(name) return name == RELAY and relay and "redstone_relay" or nil end,
    wrap = function(name) return name == RELAY and relay or nil end,
  }
  local store = { load = function() return nil end, save = function() return true end }
  local arms = weapons.new(sim.cfg, P, store, sim.ap, sim.tel)
  arms:scan()
  arms:safe()
  function sim.anchor(c)
    return arms:command(c, nil, sim.s, sim.w.t)
  end
  return arms
end

local function has_alert(sim, text)
  for _, a in ipairs(sim.ap:alerts(sim.s, sim.w.t)) do
    if a == text then return true end
  end
  return false
end

local function hover(y, opts)
  opts = opts or {}
  opts.y, opts.lift, opts.psi = y, 900, 0
  opts.saved = { k = K900, bow = BOW_X }
  local sim = plant.new(opts)
  sim.cmd("alt", y)
  sim.cmd("brg", 0)
  sim.cmd("mode", "HOVER")
  return sim
end

print("N1. Typed commands")
do
  local function parsed(line)
    local cmd, err = cmdline.parse(line)
    return type(cmd) == "table" and cmd.c or err
  end
  check(parsed("anchor") == "anchor_on", "'anchor' anchors", parsed("anchor"))
  check(parsed("anchor on") == "anchor_on", "'anchor on' anchors", parsed("anchor on"))
  check(parsed("anchor off") == "anchor_off", "'anchor off' releases", parsed("anchor off"))
  check(parsed("anchor up") == "anchor | anchor on | anchor off", "'anchor up' is refused with the usage",
    parsed("anchor up"))
end

print("N2. Anchored in HOVER at Y 200, released back into HOVER")
do
  local sim = hover(200)
  local relay = fake_relay(false)
  arm(sim, relay)
  sim.run(30)
  local ok, text = sim.anchor("anchor_on")
  check(ok and text == "anchored", "'anchor' answers anchored", tostring(text))
  check(sim.ap.mode == "STBY", "HOVER dropped to STBY", sim.ap.mode)
  check(sim.ap.anchored and all_sides(relay, true), "relay on, every side")
  sim.w.frozen = true
  local lift0 = sim.lift_cmd()
  local quiet = true
  sim.run(10, function(sm)
    if sm.w.cmd.thrust_port ~= 0 or sm.w.cmd.thrust_stbd ~= 0 or sm.w.cmd.bow_port ~= 0 or sm.w.cmd.stern_stbd ~= 0 then
      quiet = false
    end
  end)
  check(quiet, "pushers and RCS at 0 while anchored")
  check(math.abs(sim.lift_cmd() - lift0) < 1, "the lift left as it was", string.format("%.0f -> %.0f", lift0, sim.lift_cmd()))
  check(has_alert(sim, ANCHORED), "alert " .. ANCHORED)
  local refused = {
    { c = "mode", v = "HOVER" }, { c = "mode", v = "CRUISE" },
    { c = "goto", v = { x = sim.s.x + 50, z = sim.s.z } },
  }
  for _, cmd in ipairs(refused) do
    local ok2, text2 = sim.ap:command(cmd, sim.s)
    check(ok2 == false and text2 == "anchored: type 'anchor off' first",
      cmd.c .. " " .. (type(cmd.v) == "table" and "X Z" or tostring(cmd.v)) .. " refused", tostring(text2))
  end
  check(sim.ap.mode == "STBY", "still STBY", sim.ap.mode)
  sim.w.frozen = false
  ok, text = sim.anchor("anchor_off")
  check(ok and text == "anchor released: HOVER at Y 200", "'anchor off' takes over in HOVER at Y 200", tostring(text))
  check(not sim.ap.anchored and all_sides(relay, false), "relay off, every side")
  check(not has_alert(sim, ANCHORED), "the alert is gone")
  local worst = 0
  sim.run(30, function(_, s) worst = math.max(worst, math.abs(s.y - 200)) end)
  check(sim.ap.mode == "HOVER" and worst <= 2, "HOVER holds Y 200 within 2 blocks", string.format("%.2f", worst))
end

print("N3. On the ground; KILL stays KILL")
do
  local sim = plant.new({ y = 64, saved = { k = K900, bow = BOW_X } })
  local relay = fake_relay(false)
  arm(sim, relay)
  sim.run(2)
  check(select(2, sim.anchor("anchor_on")) == "anchored" and sim.ap.mode == "STBY", "anchored in STBY")
  local ok, text = sim.anchor("anchor_off")
  check(ok and text == "anchor released" and sim.ap.mode == "STBY", "released, stays STBY (lift not turning)",
    tostring(text) .. " " .. sim.ap.mode)
  sim.cmd("mode", "KILL")
  sim.anchor("anchor_on")
  check(sim.ap.mode == "KILL" and sim.ap.anchored, "anchoring in KILL keeps KILL", sim.ap.mode)
  sim.anchor("anchor_off")
end

print("N4. The relay's output is the state at start-up")
do
  local sim = plant.new({ y = 64, saved = { k = K900, bow = BOW_X } })
  arm(sim, fake_relay(true))
  check(sim.ap.anchored and has_alert(sim, ANCHORED), "relay found on: anchored")
  local inv = plant.new({ y = 64, saved = { k = K900, bow = BOW_X },
    cfg = function(cfg) cfg.anchor.on_signal = false end })
  local relay = fake_relay(false)
  arm(inv, relay)
  check(inv.ap.anchored, "on_signal = false: relay found off is anchored")
  inv.anchor("anchor_off")
  check(not inv.ap.anchored and all_sides(relay, true), "released by switching it on")
end

print("N5. Refusals")
do
  local sim = plant.new({ y = 64, saved = { k = K900, bow = BOW_X } })
  arm(sim, nil)
  local ok, text = sim.anchor("anchor_on")
  check(ok == false and text == "anchor relay " .. RELAY .. " missing", "missing relay", tostring(text))
  local none = plant.new({ y = 64, cfg = function(cfg) cfg.anchor = nil end })
  arm(none, nil)
  ok, text = none.anchor("anchor_on")
  check(ok == false and text == "no anchor on this ship", "ship without an anchor", tostring(text))
end

print(failures == 0 and "ALL ANCHOR CHECKS PASSED" or (failures .. " ANCHOR CHECK(S) FAILED"))
os.exit(failures == 0 and 0 or 1)
