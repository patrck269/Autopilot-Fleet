-- Autopilot modes and the glue between sensors, control loops and the motor bank.
--
--   STBY    autopilot off: pushers and RCS to 0, lift left as it is
--   HOVER   hold target altitude (climb/descend to it), brake to a stop with
--           reverse thrust, hold heading, damp sideways drift
--   CRUISE  hold target altitude and bearing, fly at target speed (cap 35 m/s,
--           reached through a ramp that arrives within 15 s), slow down with
--           reverse thrust, RCS keeps heading and cancels sideslip
--   NAV     fly to a point or along a route (ap/nav.lua): climb first,
--           transit bow-on, station-keep onto the point, descend last, turn
--           to the final bearing and hold position there
--   KILL    every motor to 0 at once; stays until another mode is chosen
--   DEBUG   every motor at +debug_rpm as written to the block (the
--           config sign is not applied), to see which way each prop pushes.
--           The lift drops to that RPM too. Learning is paused. With the
--           lift turning in the air, 'debug' is refused: 'debug confirm'.
local util = require("ap.util")
local altitude = require("ap.altitude")
local speed = require("ap.speed")
local heading = require("ap.heading")
local motion = require("ap.motion")
local rcscheck = require("ap.rcscheck")
local layout = require("ap.layout")
local level = require("ap.level")
local damage = require("ap.damage")
local nav = require("ap.nav")
local station = require("ap.station")

local M = {}
M.__index = M

M.MODES = { STBY = true, HOVER = true, CRUISE = true, NAV = true, KILL = true, DEBUG = true }
-- Modes in which the autopilot flies the hull.
M.FLYING = { HOVER = true, CRUISE = true, NAV = true }
local RCS = { "bow_port", "bow_stbd", "stern_port", "stern_stbd" }

-- saved: prior calibration ({ k =, A =, Dn =, yaw_b =, rcs_cap =, bow =, station = }) or nil.
-- sea_rho: air density at sea level (seeds the hover guess; the learned
-- pusher and RCS strengths are kept at this density).
-- tel: telemetry; the learned bow axis is applied to it.
-- opts: { rcs_off = true while the helm steers (survives a reboot),
--         nav = saved waypoints and route } or nil.
function M.new(cfg, saved, sea_rho, tel, opts)
  -- A saved bow counts only as a finite, roughly unit vector: anything else
  -- (a damaged save) would aim the pushers and the levelling along nothing.
  local bow = saved and saved.bow
  if type(bow) ~= "table" or not (util.finite(bow.x) and util.finite(bow.y) and util.finite(bow.z)) then
    bow = nil
  else
    local len = math.sqrt(bow.x * bow.x + bow.y * bow.y + bow.z * bow.z)
    if len < 0.5 or len > 1.5 then bow = nil end
  end
  if bow then tel.set_forward(bow) end
  local self = setmetatable({
    cfg = cfg,
    tel = tel,
    mode = "STBY",
    tgt = { alt = nil, brg = nil, spd = 0 },
    alt = altitude.new(cfg, saved, sea_rho),
    spd = speed.new(cfg, saved, sea_rho),
    hdg = heading.new(cfg, saved, sea_rho),
    motion = motion.new(cfg, tel, sea_rho),
    sea_rho = sea_rho or 1,
    -- Four lift corners are levelled; a single lift has nothing to trim.
    level = #layout.of(cfg).groups.lift == 4 and level.new(cfg) or nil,
    nav = nav.new(cfg, opts and opts.nav),
    station = station.new(cfg, saved, layout.of(cfg).cap.thrust, layout.of(cfg).cap.rcs),
    station_pt = nil,  -- point station keeping holds this step ({ x, z }) or nil
    sway_target = nil, -- sideways velocity target (m/s to starboard) outside station keeping
    rcs_off = opts ~= nil and opts.rcs_off == true,
    bow_learned = bow ~= nil,
    rcs_map = saved and saved.rcs_map or nil, -- RCS layout from an earlier check (applied at start-up)
    rcs_found = nil,                           -- a differing layout found by the last check
    lay = layout.of(cfg),
    caps = {},
    accel_limited_since = nil,
    events = {},
    lost = { lift = false, thrust = false, rcs = false }, -- motor groups with a motor gone (set each step)
    lift_now = 0,      -- collective lift RPM on the motors at the last step
  }, M)
  for id, c in pairs(cfg.actuators) do self.caps[id] = c.cap end
  self.damage = damage.new(cfg, self.lay, function(text) self:log(text) end)
  return self
end

function M:log(text)
  local e = self.events
  e[#e + 1] = text
  if #e > 12 then table.remove(e, 1) end
end

function M:engage(mode, s)
  local prev = self.mode
  self.mode = mode
  if self.check then
    self.check = nil
    self:log("RCS CHECK STOPPED")
  end
  if prev == "NAV" and mode ~= "NAV" then
    if self.nav.active then self:log("NAV ENDED") end
    self.nav:stop()
  end
  self.sway_target = nil
  self.spd_sent = nil
  self.hover_pt = nil
  self.station:reset()
  -- Learning pauses in KILL and DEBUG; start fresh windows either side.
  self.alt.win, self.spd.win, self.hdg.win, self.motion.win = nil, nil, nil, nil
  if M.FLYING[mode] then
    if self.tgt.alt == nil then self.tgt.alt = util.round(s.y) end
    if self.tgt.brg == nil then self.tgt.brg = util.round(s.hdg) % 360 end
    if not M.FLYING[prev] then
      self.hdg:reset()
      self.spd:reset(s.v_fwd)
      if self.level then self.level:reset() end
    end
    if mode == "CRUISE" then
      self.spd:set_target(self.tgt.spd, s.v_fwd)
    else
      self.spd:set_target(0, s.v_fwd)
    end
  end
  self:log("MODE " .. mode)
end

-- HOVER holds a point: with the helm's brake off a hull with almost no drag
-- drifts otherwise. Once ground speed is under station.capture and the bow
-- axis is confirmed (moving along a wrong axis runs away), the point is
-- where the hull will come to rest braking at station.max_accel. The RCS
-- check, 'rcs off' and a new mode drop it.
function M:hover_hold(s)
  local c = self.cfg.station
  if self.rcs_off or not (self.motion.frame_ok or self.bow_learned) then
    self.hover_pt = nil
  elseif not self.hover_pt and s.gs < c.capture then
    local k = 1 / (2 * c.max_accel)
    self.hover_pt = { x = s.x + s.vx * s.gs * k, z = s.z + s.vz * s.gs * k }
    self.station:reset()
  end
  -- Until a point is held this is a plain stop: full braking, which also
  -- shows the bow axis.
  self.station_pt = self.hover_pt
  if not self.hover_pt then self:speed_to(0, nil, s) end
  self.sway_target = 0
end

-- Set the forward speed target, re-ramping only when it changes (set_target
-- plans the ramp from the reference's gap to it).
function M:speed_to(spd, rate, s)
  local sent = self.spd_sent
  if not sent or sent.spd ~= spd or sent.rate ~= rate then
    self.spd:set_target(spd, s.v_fwd, rate)
    self.spd_sent = { spd = spd, rate = rate }
  end
end

-- Start NAV on list (legs), or with dock = true hold list[1] by translation
-- alone. Returns ok, message.
function M:start_nav(list, s, dock)
  if self.rcs_off then return false, "rcs is off: type 'rcs on' first" end
  if self.alt.grounded then return false, "lift off first: hover, then goto" end
  if not (self.motion.frame_ok or self.bow_learned) then
    return false, "nav needs a confirmed bow axis: cruise forward until it is confirmed"
  end
  if s == nil then return false, "no telemetry" end
  -- A hop longer than max_range is a typo in X or Z, not a trip.
  local max_range = self.cfg.nav.max_range
  local px, pz = s.x, s.z
  for i, leg in ipairs(list) do
    local d = math.sqrt((leg.x - px) ^ 2 + (leg.z - pz) ^ 2)
    if d > max_range then
      return false, string.format("leg %d is %d blocks away (limit %d): check X and Z", i, util.round(d), max_range)
    end
    px, pz = leg.x, leg.z
  end
  if dock then
    self.nav:dock(list[1], s)
  else
    self.nav:start(list, s)
  end
  self:engage("NAV", s)
  if not dock then self:log("NAV LEG 1/" .. #list) end
  return true, "nav: leg 1/" .. #list
end

local NAV_LOCKED = { alt = true, alt_step = true, brg = true, brg_step = true, sync = true }

-- Docking moves: ship-relative, from the bearing being held.
local DOCK_MOVES = { fwd = true, aft = true, port = true, stbd = true, up = true, down = true, turn = true, here = true }
M.DOCK_USAGE = "dock fwd|aft|port|stbd|up|down <blocks> | dock turn <deg> | dock here"

-- One docking move { move =, n = }. Holds the new point in NAV by
-- translation alone. Returns ok, message.
function M:dock(v, s)
  if type(v) ~= "table" or not DOCK_MOVES[v.move] then return false, M.DOCK_USAGE end
  local m, n = v.move, v.n
  if m == "turn" then
    if not util.finite(n) or n == 0 or math.abs(n) > 180 then return false, "dock turn: -180 to 180 degrees" end
  elseif m ~= "here" then
    if not util.finite(n) or n <= 0 or n > 50 then return false, "dock moves: 1 to 50 blocks" end
  end
  local p
  if self.mode == "NAV" then
    p = self.nav:hold_point()
    if not p then return false, "NAV is flying: wait for ARRIVED or type hover" end
  elseif self.mode ~= "HOVER" then
    return false, "dock moves need HOVER or a NAV hold"
  end
  if s == nil then return false, "no telemetry" end
  if not p or m == "here" then
    -- In HOVER a move starts from the point being held, so presses add up.
    local hp = m ~= "here" and self.hover_pt or s
    p = { x = hp.x, z = hp.z, y = self.tgt.alt, brg = self.tgt.brg or util.round(s.hdg) % 360 }
  end
  p.y = p.y or self.tgt.alt or util.round(s.y)
  local b = math.rad(p.brg)
  local fx, fz, rx, rz = math.sin(b), -math.cos(b), math.cos(b), math.sin(b)
  if m == "fwd" then p.x, p.z = p.x + n * fx, p.z + n * fz
  elseif m == "aft" then p.x, p.z = p.x - n * fx, p.z - n * fz
  elseif m == "stbd" then p.x, p.z = p.x + n * rx, p.z + n * rz
  elseif m == "port" then p.x, p.z = p.x - n * rx, p.z - n * rz
  elseif m == "up" then p.y = p.y + n
  elseif m == "down" then p.y = p.y - n
  elseif m == "turn" then p.brg = (p.brg + n) % 360
  end
  p.y = util.clamp(p.y, nav.Y_MIN, nav.Y_MAX)
  p.name = "dock"
  local ok, text = self:start_nav({ p }, s, true)
  if not ok then return ok, text end
  local label = m == "here" and "HERE" or (m:upper() .. " " .. util.fmt(n))
  self:log("DOCK " .. label)
  return true, string.format("dock %s: X %s Z %s Y %s BRG %s", label:lower(), util.fmt(p.x, 1), util.fmt(p.z, 1),
    util.fmt(p.y, 0), util.compass(p.brg))
end

-- Waypoint and route commands. Returns ok, message, or nil when c is not one.
function M:nav_command(c, v, s)
  local n = self.nav
  local nc = self.cfg.nav
  if c == "dock" then
    return self:dock(v, s)
  elseif c == "goto" then
    local leg, err = n:resolve(v)
    if not leg then return false, err end
    return self:start_nav({ leg }, s)
  elseif c == "route_add" then
    local leg, err = n:resolve(v)
    if not leg then return false, (err:gsub("^goto", "route add"):gsub("| goto", "| route add")) end
    if #n.route >= nc.max_legs then return false, "route is full (" .. nc.max_legs .. " legs)" end
    n.route[#n.route + 1] = leg
    return true, "route leg " .. #n.route
  elseif c == "route_clear" then
    n.route = {}
    return true, "route cleared"
  elseif c == "route_go" then
    if #n.route == 0 then return false, "route is empty" end
    local list = {}
    for i, leg in ipairs(n.route) do list[i] = { x = leg.x, z = leg.z, y = leg.y, brg = leg.brg, name = leg.name } end
    return self:start_nav(list, s)
  elseif c == "route_list" then
    if #n.route == 0 then return true, "route is empty" end
    local labels = {}
    for i, leg in ipairs(n.route) do labels[i] = nav.label(leg) end
    return true, "route: " .. table.concat(labels, " > ")
  elseif c == "wp_save" then
    if not nav.valid_name(v) then return false, nav.NAME_ERROR end
    if s == nil then return false, "no telemetry" end
    if n.points[v] == nil and n:count_points() >= nc.max_points then
      return false, "waypoint list is full (" .. nc.max_points .. ")"
    end
    n.points[v] = { x = util.round(s.x), z = util.round(s.z), y = util.round(s.y),
      brg = util.round(s.hdg) % 360, name = v }
    return true, "waypoint " .. v .. " saved"
  elseif c == "wp_del" then
    if n.points[v] == nil then return false, "no waypoint " .. tostring(v) end
    n.points[v] = nil
    return true, "waypoint " .. v .. " deleted"
  elseif c == "wp_list" then
    local names = n:names()
    if #names == 0 then return true, "no waypoints" end
    return true, "waypoints: " .. table.concat(names, ", ")
  end
  return nil
end

-- Handle one command { c = name, v = value }. Returns ok, message.
function M:command(msg, s)
  local c, v = msg.c, msg.v
  local ok, text = self:nav_command(c, v, s)
  if ok ~= nil then return ok, text end
  if self.mode == "NAV" and NAV_LOCKED[c] then return false, "NAV is flying: type hover to take over" end
  if c == "mode" then
    if not M.MODES[v] then return false, "unknown mode " .. tostring(v) end
    if s == nil and M.FLYING[v] then return false, "no telemetry" end
    if v == "NAV" and self.mode ~= "NAV" then return false, "nav needs a destination: goto or route go" end
    self:engage(v, s)
    return true, "mode " .. v
  elseif c == "alt" then
    if not util.finite(v) then return false, "altitude must be a number" end
    self.tgt.alt = util.clamp(v, nav.Y_MIN, nav.Y_MAX)
    self:log("ALT " .. util.fmt(self.tgt.alt))
    return true, "altitude " .. util.fmt(self.tgt.alt)
  elseif c == "alt_step" then
    if not util.finite(v) then return false, "step must be a number" end
    local base = self.tgt.alt or (s and util.round(s.y)) or 0
    return self:command({ c = "alt", v = base + v }, s)
  elseif c == "brg" then
    if not util.finite(v) then return false, "bearing must be a number" end
    self.tgt.brg = util.wrap360(v)
    self:log("BRG " .. util.fmt(self.tgt.brg))
    return true, "bearing " .. util.fmt(self.tgt.brg)
  elseif c == "brg_step" then
    if not util.finite(v) then return false, "step must be a number" end
    local base = self.tgt.brg or (s and util.round(s.hdg)) or 0
    return self:command({ c = "brg", v = base + v }, s)
  elseif c == "spd" then
    if not util.finite(v) then return false, "speed must be a number" end
    if self.mode == "NAV" then
      self.nav.speed = util.clamp(math.abs(v), self.cfg.nav.min_speed, self.cfg.speed.max)
      self:log("NAV SPD " .. util.fmt(self.nav.speed))
      return true, "nav speed " .. util.fmt(self.nav.speed)
    end
    self.tgt.spd = util.clamp(v, -self.cfg.speed.max, self.cfg.speed.max)
    if self.mode == "CRUISE" and s then self.spd:set_target(self.tgt.spd, s.v_fwd) end
    self:log("SPD " .. util.fmt(self.tgt.spd))
    return true, "speed " .. util.fmt(self.tgt.spd)
  elseif c == "spd_step" then
    if not util.finite(v) then return false, "step must be a number" end
    local base = self.mode == "NAV" and self.nav.speed or (self.tgt.spd or 0)
    return self:command({ c = "spd", v = base + v }, s)
  elseif c == "sync" then
    if s == nil then return false, "no telemetry" end
    self.tgt.alt = util.round(s.y)
    self.tgt.brg = util.round(s.hdg) % 360
    self:log("SYNC")
    return true, "targets set to current altitude and heading"
  elseif c == "debug" then
    -- DEBUG drops the lift to debug_rpm: in the air that needs 'debug confirm'
    -- (which sends mode DEBUG, as the MFD's two presses do).
    if math.abs(self.lift_now) > self.cfg.debug_rpm and not (M.FLYING[self.mode] and self.alt.grounded) then
      return false, "airborne: type 'debug confirm' to drop the lift to " .. self.cfg.debug_rpm .. " RPM"
    end
    return self:command({ c = "mode", v = "DEBUG" }, s)
  elseif c == "rcs_check" then
    if self.rcs_off then return false, "rcs is off: type 'rcs on' first" end
    if self.lost.rcs then return false, "rcs check needs all four RCS motors" end
    if self.mode ~= "HOVER" or self.alt.grounded then
      return false, "rcs check runs in HOVER, in the air"
    end
    self.check = rcscheck.new(self.cfg)
    self.rcs_found = nil
    self.hover_pt = nil -- the check moves the hull: hold where it ends up
    self:log("RCS CHECK START")
    return true, "rcs check: one corner at a time, about 45 s"
  elseif c == "rcs_off" then
    if self.check then
      self.check = nil
      self:log("RCS CHECK STOPPED")
    end
    if self.mode == "NAV" and s then
      self:engage("HOVER", s)
      self:log("NAV CANCELLED: RCS OFF")
    end
    self.rcs_off = true
    self:log("RCS OFF")
    return true, "rcs off: helm steers"
  elseif c == "rcs_on" then
    self.rcs_off = false
    self.hdg:reset()
    self:log("RCS ON")
    -- Hold the heading the helm left the ship on, not the old bearing.
    if s then self.tgt.brg = util.round(s.hdg) % 360 end
    return true, "rcs on: bearing " .. util.compass(self.tgt.brg)
  elseif c == "rcs_reset" then
    -- Forget the learned RCS turning and sideways strength: back to the
    -- first guesses, learned again in flight. The corner layout from an RCS
    -- check and the bow axis stay.
    self.hdg = heading.new(self.cfg, nil, self.sea_rho)
    local frame_ok = self.motion.frame_ok
    self.motion = motion.new(self.cfg, self.tel, self.sea_rho)
    self.motion.frame_ok = frame_ok
    self.station:forget("s")
    self:log("RCS CAL RESET")
    return true, "rcs turning and sideways strength reset to the first guess"
  elseif c == "rcs_apply" then
    if not self.rcs_found then return false, "nothing to apply: run rcs check first" end
    self.rcs_map = self.rcs_found
    self.rcs_found = nil
    self:log("RCS LAYOUT SAVED")
    return true, "rcs layout saved; the flight computer restarts with it"
  elseif c == "damage" then
    local dead = self.damage:dead_list()
    if #dead == 0 then
      return true, self.damage.weak and "no dead actuator; rear thrust weak" or "no damage found"
    end
    local labels = {}
    for i, id in ipairs(dead) do labels[i] = self.cfg.actuators[id].label end
    return true, "dead: " .. table.concat(labels, ", ")
  elseif c == "damage_clear" then
    self.damage:clear()
    self:log("DAMAGE CLEARED")
    return true, "damage cleared: every actuator counted healthy again"
  elseif c == "recal" then
    -- Forget the hover calibration: back to the default guess, then learn
    -- again in flight. (Seeding from the lift RPM on screen would keep a bad
    -- calibration whenever that RPM is not really holding the hull up.)
    self.alt:reset_calibration()
    self:log("HOVER CAL RESET")
    return true, "hover calibration reset to " .. self.cfg.altitude.default_hover_rpm .. " RPM at sea level"
  end
  return false, "unknown command " .. tostring(c)
end

-- Collective lift RPM L: on a single lift as is; over four corners spread
-- by the levelling. The levelling reads pitch and roll along the bow axis,
-- so it waits until the rear thrust has confirmed (or corrected) that axis:
-- with frame.forward wrong it would tip the hull further instead of
-- levelling it.
function M:put_lift(out, L, s, dt)
  if not self.level then
    out.lift = L
    return
  end
  local active = not self.alt.grounded and (self.motion.frame_ok or self.bow_learned)
  for id, rpm in pairs(self.level:mix(L, s, dt, active, self.gone)) do out[id] = rpm end
end

-- Lift corners out of four that are dead or gone (damage tolerance).
function M:lift_gone()
  local n, list = 0, {}
  if not self.level or not self.gone then return 0, list end
  for _, id in ipairs(self.lay.groups.lift) do
    if self.gone[id] then
      n = n + 1
      list[#list + 1] = id
    end
  end
  return n, list
end

-- RPM cap for the altitude loop: on three corners each carries more, so
-- the collective is held to cap / sqrt(2) and the mix stays under the cap.
function M:lift_cap()
  if self:lift_gone() == 1 then return self.lay.cap.lift / math.sqrt(2) end
  return self.lay.cap.lift
end

-- Damage tolerance, once per step (cfg.damage.reallocate): what happens on
-- entering and leaving an impact recovery, and the descent on too little lift.
function M:damage_step(s, now)
  local dmg, c = self.damage, self.cfg.damage
  if dmg.entered then
    local e = dmg.entered
    dmg.entered = nil
    self.hdg:reset()
    self.spd:reset(s.v_fwd)
    self.spd_sent = nil
    self.station:reset()
    self.hover_pt = nil
    self.impact_settled = false
    self.spin_stop = true
    self.impact_active = true
    if e.mass_old and e.mass_new and e.mass_new > 0 then
      -- Lift and thrust per RPM^2 go with 1 / mass.
      local r = e.mass_old / e.mass_new
      self.alt.k = util.clamp(self.alt.k * r, self.alt.k_min, self.alt.k_max)
      self.alt.k_slow = self.alt.k
      local sc = self.cfg.speed
      self.spd.A = util.clamp(self.spd.A * r, sc.min_accel_full, sc.max_accel_full)
      self.spd.est.t[1] = self.spd.A
      self:log("MASS " .. util.fmt(e.mass_old, 0) .. " -> " .. util.fmt(e.mass_new, 0))
    end
  end
  if self.impact_active and not dmg.impact_until then
    -- Recovered: relearn faster for a while, the trims from scratch.
    self.impact_active = false
    self.boost_until = now + c.impact_boost
    if self.level then self.level:reset() end
  end
  local boosting = self.boost_until ~= nil and now < self.boost_until
  self.alt.cal_boost = boosting and 2 or nil
  if self.level then self.level.ki_boost = boosting and 4 or nil end
  if self.boost_until and not boosting then self.boost_until = nil end

  -- Not enough lift: the lift left cannot hold the hull (or level it).
  local flying = M.FLYING[self.mode] and not self.alt.grounded
  local cause
  if flying then
    if not self.level then
      if self.gone.lift then cause = "LIFT DEAD" end
    else
      local n, list = self:lift_gone()
      local diagonal = n == 2 and ((self.gone.lift_bow_port and self.gone.lift_stern_stbd)
        or (self.gone.lift_bow_stbd and self.gone.lift_stern_port))
      if n >= 3 or (n == 2 and not diagonal) then cause = "LIFT CORNERS OUT" end
    end
    if self.alt.saturated and s.vy < c.sink_vy and s.y < (self.tgt.alt or s.y) - self.cfg.altitude.hold_band then
      self.sat_since = self.sat_since or now
    else
      self.sat_since = nil
    end
    if not cause and self.sat_since and now - self.sat_since >= c.sink_time then cause = "LIFT AT CAP" end
  else
    self.sat_since = nil
  end
  if not self.sinking then
    if cause then
      self.sinking = true
      self.off_cap_since = nil
      self:log("NOT ENOUGH LIFT: DESCENDING (" .. cause .. ")")
      -- The windows that showed the lift failing taught the hover nothing:
      -- back to the calibration of the last minute.
      local k_ref = dmg:k_ref()
      if k_ref and k_ref > self.alt.k then self.alt.k, self.alt.k_slow = k_ref, k_ref end
      self.alt.win, self.spd.win, self.hdg.win, self.motion.win, self.station.win = nil, nil, nil, nil, nil
    end
  elseif not flying then
    self.sinking = nil
    self:log("DESCENT ENDED: ON THE GROUND")
  elseif self.alt.saturated then
    self.off_cap_since = nil
  else
    self.off_cap_since = self.off_cap_since or now
    if now - self.off_cap_since >= c.sink_time then
      self.sinking = nil
      self:log("DESCENT ENDED: LIFT HOLDS")
    end
  end
end

-- Rear thrust RPM T on every thruster (one, or a port/starboard pair).
function M:put_thrust(out, T)
  for _, id in ipairs(self.lay.groups.thrust) do out[id] = T end
end

-- RPM to hold while no control step can run (a Lua error in it, no ship
-- telemetry) or the ship is not ticking: in KILL every motor 0; flying, the
-- lift waits at the believed hover RPM and pushers and RCS rest; otherwise
-- pushers and RCS rest and the lift is left alone. s: the last telemetry
-- (its air density); without any the lift is left alone too.
function M:safe_out(s)
  local out = {}
  if self.mode == "KILL" then
    for _, id in ipairs(self.lay.order) do out[id] = 0 end
    return out
  end
  if M.FLYING[self.mode] and s then
    local hover = util.round(util.clamp(self.alt:hover_rpm(s.rho), 0, self.lay.cap.lift))
    for _, id in ipairs(self.lay.groups.lift) do out[id] = hover end
  end
  self:put_thrust(out, 0)
  for _, id in ipairs(RCS) do out[id] = 0 end
  return out
end

-- One control step. Returns desired RPM per motor (nil = leave alone).
function M:step(s, now, dt, bank)
  local out = {}
  local cfg = self.cfg
  bank.exact = self.mode == "DEBUG"
  bank.fine_lift = false
  local thr_applied = bank:effective("thrust")
  local thr_cap = self.lay.cap.thrust
  -- An actuator gone from the network (ap/bank.lua) is modelled at its last
  -- RPM. The closed loops keep flying with what is left; learning that
  -- would credit the group's force wrongly pauses.
  local lost = { lift = bank:group_lost("lift"), thrust = bank:group_lost("thrust"), rcs = bank:group_lost("rcs") }
  self.lost = lost
  self.station.paused = lost.thrust or lost.rcs
  -- Damage tolerance (cfg.damage.reallocate): actuators found dead count as
  -- making no force, and those dead or gone (no peripheral) are flown around.
  local realloc = cfg.damage.reallocate
  local dead = realloc and self.damage:dead() or {}
  bank.dead = realloc and dead or nil
  local gone = {}
  if realloc then
    for _, id in ipairs(self.lay.order) do
      if dead[id] or bank.ch[id].dev == nil then gone[id] = true end
    end
  end
  self.gone = gone
  self.lift_now = bank:effective("lift")

  if self.mode == "KILL" then
    return self:safe_out(s)
  end
  if self.mode == "DEBUG" then
    -- The bank multiplies by sign on write; pre-multiply so the block gets +rpm.
    for _, id in ipairs(self.lay.order) do out[id] = cfg.debug_rpm * (cfg.actuators[id].sign or 1) end
    return out
  end

  -- A ship whose chunk is not ticking reports the same position and
  -- velocity every sample. Control and learning on it wind up: in game the
  -- hover learner decided the lift needed 5100 RPM and drove it to the cap.
  -- After freeze_time of identical samples, stop learning and controlling:
  -- the lift waits at the believed hover RPM, pushers and RCS at 0.
  local p = self.prev_raw
  -- (A hull at rest on the ground also repeats itself, with zero velocity.)
  if p and p.x == s.x and p.y == s.y and p.z == s.z and p.vx == s.vx and p.vy == s.vy and p.vz == s.vz
    and not self.alt.grounded and (s.vx ~= 0 or s.vy ~= 0 or s.vz ~= 0) then
    self.frozen_for = (self.frozen_for or 0) + dt
  else
    self.frozen_for = 0
  end
  self.prev_raw = { x = s.x, y = s.y, z = s.z, vx = s.vx, vy = s.vy, vz = s.vz }
  self.frozen = M.FLYING[self.mode] and self.frozen_for > cfg.freeze_time
  if self.frozen then
    self.alt.win, self.spd.win, self.hdg.win, self.motion.win, self.station.win = nil, nil, nil, nil, nil
    return self:safe_out(s)
  end

  local flying = M.FLYING[self.mode]
  local want_up = flying and self.tgt.alt ~= nil and self.tgt.alt > s.y + cfg.altitude.hold_band
  -- Learning uses the force the props are really making (their modelled
  -- spin, which lags the controller by up to ~1.6 s), not the commanded RPM.
  local lift_prop = bank:effective("lift", now)
  local thr_prop = bank:effective("thrust", now)
  local rcs_prop = {}
  for _, id in ipairs(RCS) do rcs_prop[id] = dead[id] and 0 or bank:prop(id, now) end
  local u_now, sw_now = heading.applied(rcs_prop, self.caps)
  local thr_f = util.ssq(thr_prop) / (thr_cap * thr_cap)
  -- The hover is learned only while the autopilot flies the hull. Parked
  -- with the lift turning (STBY after DEBUG leaves 15 RPM on it), a hull
  -- resting on its moorings would teach that 15 RPM hovers.
  -- A sample identical to the last one (a ship that is not ticking) teaches
  -- nothing: live, one second of them moved the hover calibration 20%.
  -- While the engine is overstressed (rsc driver) nothing turns: learning
  -- from it would teach every model that the props do nothing. Restart the
  -- windows after.
  -- Recovering from a hit or descending on too little lift (damage
  -- tolerance), nothing the hull does now says anything about the models.
  local damaged = realloc and (self.damage.impact_until ~= nil or self.sinking or self.spin_stop)
  if (self.frozen_for or 0) > 0 or bank:overstressed(now) or damaged then
    self.alt.win, self.spd.win, self.hdg.win, self.motion.win, self.station.win = nil, nil, nil, nil, nil
  else
    if lost.lift then
      self.alt.win = nil
    elseif flying then
      self.alt:observe(s, lift_prop, now, want_up)
    end
    if lost.thrust then
      self.spd.win = nil
    else
      self.spd:observe(s, thr_f, now)
    end
    if self.check then
      -- Single corners at full are not normal flight: learn nothing from them.
      self.hdg.win, self.motion.win = nil, nil
    else
      -- The pushers' changing force turns the hull through their off-centre
      -- thrust line: heading:observe skips those windows (it gets thr_f).
      -- A lone pusher (or one weakened, side unknown) turns the hull with its
      -- thrust: the turning strength would be learned from that too.
      local lone = realloc and (self.damage.weak or self.pusher_out)
      if lost.rcs or lone then self.hdg.win = nil else self.hdg:observe(s, u_now, now, thr_f) end
      if lost.rcs or lost.thrust then self.motion.win = nil else self.motion:observe(s, thr_f, sw_now, now) end
    end
  end
  -- Damage: actuators that make no force, hits, mass changes (ap/damage.lua).
  if (self.frozen_for or 0) == 0 then self.damage:observe(s, now, dt, bank, self) end
  if realloc then
    self:damage_step(s, now)
  else
    self.sinking = nil
  end
  damaged = realloc and (self.damage.impact_until ~= nil or self.sinking)

  -- The rear thrusters showed the bow is on another axis than configured:
  -- switch to it, keep pointing where the ship points now, relearn speed.
  local bow = self.motion.bow
  if bow and util.dot(bow, self.tel.forward) < 0.9 then
    local delta = util.wrap180(motion.plane_angle(self.tel, bow) - motion.plane_angle(self.tel, self.tel.forward))
    self.tel.set_forward(bow)
    if self.tgt.brg then self.tgt.brg = (self.tgt.brg + delta) % 360 end
    self.bow_learned, self.bow_changed_at, self.motion.frame_ok = true, now, true
    self:log("BOW AXIS CORRECTED " .. util.fmt(delta) .. " DEG")
    s = self.tel.read()
    self.spd:forget(s.v_fwd)
    self.station:forget("f")
    self.station:forget("s")
    self.hdg:reset()
  end

  if not flying then
    self:put_thrust(out, 0)
    for _, id in ipairs(RCS) do out[id] = 0 end
    return out
  end

  -- RCS check: one corner at a time; altitude held, everything else rests.
  if self.check then
    local log = function(text) self:log(text) end
    local rpm = self.check:step(s, now, log)
    if rpm then
      self:put_lift(out, self.alt:command(s, self.tgt.alt, dt, self.lay.cap.lift), s, dt)
      self:put_thrust(out, 0)
      for _, id in ipairs(RCS) do out[id] = rpm[id] end
      return out
    end
    self:finish_check()
  end

  local prev_pt = self.station_pt
  local was_station = prev_pt ~= nil
  self.station_pt = nil
  if damaged then
    -- Descending or recovering: NAV keeps its phase, no point is held.
    self.sway_target = 0
  elseif self.mode == "NAV" then
    local cmd = self.nav:step(s, now, math.abs(self.spd:accel_full(s) * thr_f), self.spd.resting)
    self.tgt.alt, self.tgt.brg, self.tgt.spd = cmd.alt, cmd.brg, cmd.spd
    self.station_pt = cmd.station
    if not cmd.station then self:speed_to(cmd.spd, cmd.rate, s) end
    self.sway_target = cmd.side
  elseif self.mode == "HOVER" then
    self:hover_hold(s)
  end
  if self.rcs_off then self.station_pt = nil end
  local pt = self.station_pt
  -- A new point (NAV turning in place, then the stop) starts the integral afresh.
  if pt and not (prev_pt and prev_pt.x == pt.x and prev_pt.z == pt.z) then self.station:reset() end
  -- Station keeping trims the lift finely (see actuator.lift_fine).
  bank.fine_lift = pt ~= nil
  if was_station and not pt then
    -- Station keeping drove the pushers directly: the speed loop restarts
    -- from the speed the hull has now.
    self.spd:reset(s.v_fwd)
    self.spd_sent = nil
  end
  self:put_lift(out, self.alt:command(s, self.tgt.alt, dt, self:lift_cap()), s, dt)

  local rcs_set = {}
  for _, id in ipairs(RCS) do rcs_set[id] = dead[id] and 0 or bank:applied(id) end
  local u_set, sw_set = heading.applied(rcs_set, self.caps)
  -- Sea-level sideways strength, and the share of it the air here gives.
  local auth_sea = math.max(self.motion:sway_authority(), cfg.heading.min_sway_authority)
  local dens = self.spd:density(s)
  local auth = auth_sea * dens
  local pending = util.ssq(thr_applied) / (thr_cap * thr_cap) - thr_f
  local T = 0
  local sway_force = nil
  -- One of two pushers dead: the other's thrust turns the hull (c_ty); the
  -- RCS can only hold so much of that.
  local pusher_out = realloc and #self.lay.groups.thrust == 2 and (dead.thrust_port or dead.thrust_stbd) or false
  if pusher_out and not self.pusher_out then
    -- The heading integral held the lone pusher's yaw until now; the feed
    -- forward takes that over.
    self.hdg.integ = 0
  end
  self.pusher_out = pusher_out
  local c_ty = self.damage.ty.t[1]
  if damaged then
    self.spd:reset(s.v_fwd)
    self.spd.phase = "OFF"
  elseif pt then
    local f, sw = self.station:command(s, pt.x, pt.z, dt, now, self.spd.A, auth_sea, dens, thr_f, sw_now, pending, sw_set - sw_now)
    T = util.round(util.ssqrt(util.clamp(f, -1, 1)) * thr_cap)
    sway_force = sw
    self.spd.phase = "STATION"
  elseif self.rcs_off and self.spd.target == 0 then
    -- At zero target the pushers are fore/aft RCS, not cruise propulsion.
    -- Release them to the helm too; do not integrate against manual drift.
    self.pusher_released = true
    self.spd.phase, self.spd.saturated = "OFF", 0
  else
    if self.pusher_released then
      self.spd:reset(s.v_fwd)
      self.pusher_released = false
    end
    -- Until the bow axis is confirmed, thrust along a wrong axis would run
    -- away: the pushers only probe (enough force for the bow to be learned).
    local fmax = (self.motion.frame_ok or self.bow_learned) and 1 or cfg.speed.probe_force
    if pusher_out and math.abs(c_ty) >= 1e-6 then
      fmax = math.min(fmax, cfg.damage.rcs_share * self.hdg:authority() / math.abs(c_ty))
    end
    T = self.spd:command(s, dt, thr_cap, thr_applied, pending, fmax)
  end
  self:put_thrust(out, T)
  for _, id in ipairs(self.lay.groups.thrust) do
    if gone[id] then out[id] = 0 end
  end
  local holding = self.mode == "HOVER" or (self.mode == "NAV" and self.nav.phase ~= "TRANSIT")
  local deadzone = holding and cfg.heading.hover_deadzone or cfg.heading.cruise_deadzone
  -- Until the frame is confirmed (or learned), a wrong axis would make the
  -- sideways brake push the wrong way: keep it gentle.
  local sway = {
    drift = s.v_side, target = self.sway_target or 0, auth = auth, coming = auth * sw_now * cfg.heading.sway_lag,
    limit = (self.motion.frame_ok or self.bow_learned) and 1 or cfg.heading.probe_limit,
    force = sway_force,
    pushing = not (self.motion.frame_ok or self.bow_learned) and math.abs(thr_f) >= cfg.frame.vote_force / 2,
  }
  if self.rcs_off then
    -- The Eureka helm steers: the RCS rests and the heading loop starts
    -- afresh when it is handed back.
    for _, id in ipairs(RCS) do out[id] = 0 end
    self.hdg:reset()
    self.rcs_full_since = nil
  else
    local brg = self.tgt.brg
    if realloc and (self.damage.impact_until or self.spin_stop) then
      -- After a hit: stop the spin first (turn force only, toward zero yaw
      -- rate, past the end of the hold if need be), then turn back to the
      -- bearing from a fresh heading integral.
      if self.spin_stop and math.abs(s.yaw_rate) < cfg.heading.settle_rate then
        self.spin_stop = false
        self.impact_settled = true
        self.hdg:reset()
      end
      if self.spin_stop then
        brg = s.hdg
        sway = nil
      elseif self.damage.impact_until then
        sway = nil
      end
    end
    local u, sw = self.hdg:command(s, brg, dt, deadzone, sway, u_set - u_now)
    if not sway then sw = 0 end
    if pusher_out and not damaged then
      -- Feed forward the yaw the lone pusher makes.
      u = util.clamp(u - c_ty * damage.live_thrust(bank, self.lay, dead, now) / self.hdg:authority(), -1, 1)
    end
    -- Pulling at full and still off the bearing: the RCS can't hold this
    -- (e.g. thrust line too far off centre for the RCS cap).
    if math.abs(u) >= 0.99 and math.abs(self.hdg.err) > deadzone then
      self.rcs_full_since = self.rcs_full_since or now
    else
      self.rcs_full_since = nil
    end
    local rcs = heading.mix(u, sw, self.caps, cfg.actuator.rcs_min_rpm, gone)
    for _, id in ipairs(RCS) do out[id] = rcs[id] end
  end

  if self.spd.saturated ~= 0 and self.spd.phase ~= "HOLD" then
    self.accel_limited_since = self.accel_limited_since or now
  else
    self.accel_limited_since = nil
  end
  return out
end

-- Current warnings for the displays.
function M:alerts(s, now)
  local list = {}
  if self.mode == "KILL" then list[#list + 1] = "KILL: ALL THRUST CUT" end
  if self.frozen then list[#list + 1] = "SHIP NOT MOVING (CHUNK NOT TICKING?): CONTROL PAUSED" end
  if self.rcs_off then list[#list + 1] = "RCS OFF: HELM STEERS" end
  if self.mode == "DEBUG" then
    list[#list + 1] = "DEBUG: ALL PROPS AT +" .. self.cfg.debug_rpm .. " RPM, "
      .. (self.level and "LIFT TOO" or "ELEVATION TOO")
  end
  local flying = M.FLYING[self.mode]
  if self.rcs_full_since and now - self.rcs_full_since > 3 then
    list[#list + 1] = "RCS AT FULL: HEADING NOT HELD"
    if self.hdg:authority() <= self.cfg.heading.min_authority * 1.5 then
      list[#list + 1] = "TURN COMMANDS DO NOT TURN THE SHIP: RUN 'rcs check'"
    end
  end
  if self.check then
    list[#list + 1] = "RCS CHECK: TESTING " .. (self.check:testing() or "..."):upper()
  end
  if self.rcs_found then list[#list + 1] = "RCS LAYOUT DIFFERS FROM CONFIG: TYPE 'rcs apply'" end
  if self.bow_changed_at and now - self.bow_changed_at < 30 then
    list[#list + 1] = "BOW AXIS CORRECTED: HEADING NOW TRUE"
  end
  if flying and self.hdg.sway_active and not (self.motion.frame_ok or self.bow_learned) then
    list[#list + 1] = "BOW AXIS NOT CONFIRMED YET: SIDEWAYS BRAKE GENTLE"
  end
  if flying and self.hdg.sway_growing then
    list[#list + 1] = "SIDEWAYS DRIFT GROWING WHILE BRAKING: RUN 'rcs check'"
  end
  if s and math.abs(s.yaw_rate) > 3 * self.cfg.heading.max_rate then
    list[#list + 1] = "SPINNING " .. util.fmt(s.yaw_rate, 0) .. " DEG/S"
  end
  if self.alt.saturated and flying then
    list[#list + 1] = "ELEVATION AT RPM CAP"
  end
  if self.spd.pitch_hold then list[#list + 1] = "PITCH LIMIT: THRUST HELD" end
  if self.accel_limited_since and now - self.accel_limited_since > 2 then
    list[#list + 1] = #self.lay.groups.thrust == 2 and "PUSHERS AT CAP" or "REAR THRUST AT CAP"
  end
  if s and s.gs > self.cfg.speed.max + 1 then list[#list + 1] = "OVERSPEED" end
  self.damage:alerts(list, now)
  if self.cfg.damage.reallocate and self.gone then
    if self:lift_gone() == 1 then list[#list + 1] = "LIFT ON THREE CORNERS" end
    local rcs_out = 0
    for _, id in ipairs(RCS) do
      if self.gone[id] then rcs_out = rcs_out + 1 end
    end
    if rcs_out == 1 then
      list[#list + 1] = "RCS ON THREE CORNERS"
    elseif rcs_out > 1 then
      list[#list + 1] = "RCS: " .. rcs_out .. " CORNERS OUT"
    end
    if self.pusher_out then list[#list + 1] = "ONE PUSHER OUT: THRUST LIMITED" end
    if self.sinking then list[#list + 1] = "NOT ENOUGH LIFT: DESCENDING" end
  end
  return list
end

function M:saved()
  local h = self.hdg:saved()
  local f = self.tel.forward
  return {
    k = self.alt.k, A = self.spd.A, Dn = self.spd.Dn, yaw_b = h.yaw_b,
    rcs_cap = self.lay.cap.rcs, thrust_cap = self.lay.cap.thrust,
    -- A confirmed config axis is kept too, so the levelling runs from the
    -- start of the next flight.
    bow = (self.bow_learned or self.motion.frame_ok) and { x = f.x, y = f.y, z = f.z } or nil,
    rcs_map = self.rcs_map,
    station = self.station:saved(),
  }
end

-- An RCS check has finished: compare what it found with the motors in use.
function M:finish_check()
  local chk = self.check
  self.check = nil
  self.hdg:reset()
  local layout, why = chk:layout()
  if not layout then
    self:log("RCS CHECK UNCLEAR: " .. why)
    return
  end
  local same = true
  local map = {}
  for corner, id in pairs(layout) do
    if corner ~= id then same = false end
    map[corner] = self.cfg.actuators[id].name
  end
  if same then
    self:log("RCS LAYOUT MATCHES CONFIG")
  else
    self.rcs_found = map
    for _, corner in ipairs(RCS) do
      if layout[corner] ~= corner then
        self:log(corner:upper() .. " IS " .. self.cfg.actuators[layout[corner]].label:match("^(%S+)"))
      end
    end
    self:log("RCS LAYOUT DIFFERS: TYPE 'rcs apply'")
  end
end

return M
