-- Desktop closed loop: the real telemetry, autopilot and actuator modules
-- flying a test hull at 20 ticks per second, with one actuator write per
-- tick (the peripheral call runs on the server thread in game). The hull
-- model is tests/world_<driver>.lua for the ship's driver.
package.path = "./?.lua;" .. package.path

local telemetry = require("ap.telemetry")
local autopilot = require("ap.autopilot")
local bankmod = require("ap.bank")
local layout = require("ap.layout")

local P = {}
-- Test ship used when opts.ship is not given (tests/ships/<name>.lua).
P.ship = "bomber"
-- Every sim made, for the end-of-suite damage check (P.false_damage).
P.sims = {}

local worlds = {}
local function world_for(driver)
  worlds[driver] = worlds[driver] or dofile("tests/world_" .. driver .. ".lua")
  return worlds[driver]
end
P.rho = world_for("motor").rho

-- opts: world overrides (see the world's DEFAULTS, plus y, psi, lift, rpm),
-- ship (test profile name), saved calibration, cfg(cfg) to edit the config,
-- expect_damage (a case that destroys or disconnects actuators on purpose).
function P.new(opts)
  opts = opts or {}
  local cfg = dofile("tests/cfg.lua")(opts.ship or P.ship)
  if opts.cfg then opts.cfg(cfg) end
  local world = world_for(cfg.driver)
  local w = world.new(cfg.actuators, opts, cfg.gravity)
  w.t, w.tick = 0, 0
  local lay = layout.of(cfg)

  -- Wrap actuators by peripheral name, after any saved RCS layout, like
  -- the flight program does.
  local byname = {}
  for id, c in pairs(cfg.actuators) do byname[c.name] = w.devices[id] end
  if opts.saved then bankmod.apply_layout(cfg, opts.saved.rcs_map) end
  local devices = {}
  for id, c in pairs(cfg.actuators) do devices[id] = byname[c.name] end

  local tel = telemetry.new(cfg, { ship = w.ship, aero = w.aero, clock = function() return w.t end })
  local bank = bankmod.new(cfg, devices, function() return w.t end)
  bank:seed()
  local ap = autopilot.new(cfg, opts.saved, tel.rho_at(62), tel)
  local sim = { w = w, p = w.p, cfg = cfg, ap = ap, bank = bank, tel = tel, expect_damage = opts.expect_damage }
  P.sims[#P.sims + 1] = sim
  local ctl_every = math.floor(cfg.loop_period / 0.05 + 0.5)

  -- Advance seconds of game time. hook(sim, s) runs after each control step;
  -- sim.on_tick(sim, t), when set, once every game tick (after the step).
  function sim.run(seconds, hook)
    local n = math.floor(seconds / 0.05 + 0.5)
    for _ = 1, n do
      w.tick = w.tick + 1
      w.t = w.tick * 0.05
      if w.tick % ctl_every == 0 then
        local s = tel.read()
        sim.s = s
        local out = ap:step(s, w.t, cfg.loop_period, bank)
        for _, id in ipairs(lay.order) do bank:set(id, out[id]) end
        if hook then hook(sim, s) end
      end
      if sim.on_tick then sim.on_tick(sim, w.t) end
      -- The flight computer polls the stressometer every 0.5 s.
      if w.stress and w.tick % 10 == 0 and bank.set_stress then
        local su, cap = w.stress()
        if su then bank:set_stress(su, cap, w.t) end
      end
      bank:service(w.t)
      w.step(0.05)
    end
  end

  function sim.cmd(c, v)
    local ok, msg = ap:command({ c = c, v = v }, sim.s or tel.read())
    assert(ok, msg)
    if c == "mode" and v == "KILL" then bank:kill() end
  end

  -- Mean commanded RPM of the lift.
  function sim.lift_cmd()
    local sum = 0
    for _, id in ipairs(lay.groups.lift) do sum = sum + w.cmd[id] end
    return sum / #lay.groups.lift
  end
  sim.peak_flicker = w.peak_flicker
  sim.s = tel.read()
  return sim
end

-- Sims that found a dead actuator without expecting damage: list of
-- "<sim n>: <ids>" (empty when there are no false alarms).
function P.false_damage()
  local out = {}
  for i, sim in ipairs(P.sims) do
    local dead = sim.ap.damage:dead_list()
    if #dead > 0 and not sim.expect_damage then out[#out + 1] = "sim " .. i .. ": " .. table.concat(dead, ",") end
  end
  return out
end

return P
