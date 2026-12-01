-- Damage detection: which actuators are present (their peripheral answers)
-- but make no force, a hit on the hull, and a mass change. Runs every
-- control step while cfg.damage.detect; it only reads the control loops.
-- What is found shows as alerts; the autopilot changes how it drives the
-- actuators only with cfg.damage.reallocate (see ap/autopilot.lua).
--
--   lift corner (four lift corners): flying with the lift turning, the hull
--     tilted toward the same lowest corner for tilt_time s
--   single lift: confirm altitude windows in a row whose measured lift is
--     under lift_dead of what the props should make
--   RCS corner: each corner's effectiveness, learned from the yaw and the
--     sideways acceleration of 0.5 s windows (4-parameter least squares);
--     one under rcs_dead of the best in confirm windows where it pulls
--   rear thrust: the measured thrust against the strongest thrust model of
--     the last minute (median of 6 windows); two pushers: weak inside
--     thrust_half, and the side from the yaw the thrust now makes (the
--     thrust -> yaw coupling c_ty against its healthy value); one: dead
--     under thrust_dead
--   impact: a velocity, yaw-rate or tilt jump in one step, or a mass change;
--     the detectors pause and start afresh while it holds
-- Health never returns to ok on its own: 'damage clear' or a reboot.
local util = require("ap.util")
local rls = require("ap.rls")

local M = {}
M.__index = M

local FLYING = { HOVER = true, CRUISE = true, NAV = true }
local RCS = { "bow_port", "bow_stbd", "stern_port", "stern_stbd" }
-- Force signs of each RCS corner: turn (right +) and sway (starboard +).
M.YAW_SIGN = { bow_stbd = 1, stern_port = 1, bow_port = -1, stern_stbd = -1 }
M.SWAY_SIGN = { bow_stbd = 1, stern_stbd = 1, bow_port = -1, stern_port = -1 }
-- Lift corners: sb +1 bow / -1 stern, sp +1 port / -1 starboard.
M.CORNER = {
  lift_bow_port = { sb = 1, sp = 1 }, lift_bow_stbd = { sb = 1, sp = -1 },
  lift_stern_port = { sb = -1, sp = 1 }, lift_stern_stbd = { sb = -1, sp = -1 },
}

local HISTORY = 60   -- s of model snapshots kept
local MIN_THRUST_ACCEL = 0.3 -- m/s^2 of modelled thrust a window needs to judge the thrust
local EFF_STEADY = 0.1       -- largest change of a corner's effectiveness in one window that counts as settled
local SNAP_EVERY = 5 -- s between snapshots

-- cfg: full config; lay: ap/layout.lua of the ship; log(text): event log.
function M.new(cfg, lay, log)
  local self = setmetatable({
    cfg = cfg, c = cfg.damage, lay = lay, log = log or function() end,
    health = {},     -- id -> "dead"
    weak = false,    -- rear thrust weak, side unknown
    hist = {},       -- { t, k, A, c_ty } every SNAP_EVERY s
    ty = rls.new({ 0 }, { 100 }, 0.98), -- thrust -> yaw coupling c_ty
    impact_until = nil,
  }, M)
  self:reset()
  return self
end

-- Detectors start afresh (after an impact, or a cleared alarm).
function M:reset()
  self.low = nil
  self.lift_run = 0
  self.lift_t = nil
  self.spd_t = nil
  self.ratios = {}
  self.win = nil
  self.after = false
  self.eff = rls.new({ 1, 1, 1, 1 }, { 0.25, 0.25, 0.25, 0.25 }, 0.98)
  self.eff_run = {}
  self.eff_seen = {} -- corners that have pulled in a learning window
  self.eff_prev = nil
end

-- 'damage clear': every actuator healthy again and the detectors fresh.
function M:clear()
  self.health = {}
  self.weak = false
  self.impact_until = nil
  self:reset()
end

function M:dead()
  local set = {}
  for id, h in pairs(self.health) do
    if h == "dead" then set[id] = true end
  end
  return set
end

function M:dead_list()
  local list = {}
  for _, id in ipairs(self.lay.order) do
    if self.health[id] == "dead" then list[#list + 1] = id end
  end
  return list
end

function M:mark(id, why)
  if self.health[id] == "dead" then return end
  self.health[id] = "dead"
  self.log("DEAD " .. self.cfg.actuators[id].label .. " (" .. why .. ")")
end

local function largest(hist, key, now_value)
  local best = now_value
  local at = nil
  for _, h in ipairs(hist) do
    if h[key] and (best == nil or h[key] > best) then best, at = h[key], h end
  end
  return best, at
end

local function median(list)
  local c = {}
  for i, v in ipairs(list) do c[i] = v end
  table.sort(c)
  local n = #c
  if n % 2 == 1 then return c[(n + 1) / 2] end
  return (c[n / 2] + c[n / 2 + 1]) / 2
end

-- Impact: a jump in one step (or a mass change). Returns true while the
-- recovery hold runs.
function M:impact(s, now, ap)
  local c = self.c
  local p = self.prev
  self.prev = { vx = s.vx, vy = s.vy, vz = s.vz, r = s.yaw_rate, mass = s.mass }
  local flying = FLYING[ap.mode] and not ap.alt.grounded
  local hit, mass_from
  if p and flying then
    local dv = math.max(math.abs(s.vx - p.vx), math.abs(s.vy - p.vy), math.abs(s.vz - p.vz))
    local dr = math.abs(s.yaw_rate - p.r)
    if dv >= c.impact_dv or dr >= c.impact_spin then
      hit = string.format("HIT (%.1f M/S, %.0f DEG/S)", dv, dr)
    end
    if util.finite(s.mass) and util.finite(p.mass) and p.mass > 0
      and math.abs(s.mass - p.mass) > c.mass_step * p.mass then
      hit, mass_from = "MASS CHANGE", p.mass
    end
  end
  local att = ap.att or {}
  local tilt = math.max(math.abs(s.pitch - (att.pitch or 0)), math.abs(s.roll - (att.roll or 0)))
  if flying and not hit and tilt >= c.impact_tilt and not self.impact_until then hit = "TILT" end
  if hit then
    if not self.impact_until then
      self.log("IMPACT: " .. hit)
      self.entered = true
    end
    -- A mass change scales the lift and thrust models once per change; the
    -- recovery resets (entered) only once per impact.
    if mass_from then
      self.mass_change = { old = self.mass_change and self.mass_change.old or mass_from, new = s.mass }
    end
    self.impact_until = math.max(self.impact_until or now, now + c.impact_hold)
    self:reset()
  end
  if self.impact_until then
    if math.abs(s.yaw_rate) > 3 * self.cfg.heading.max_rate or tilt > 10 then
      self.impact_until = math.max(self.impact_until, now + 0.1)
    end
    if now >= self.impact_until then
      self.impact_until = nil
      self.log("IMPACT RECOVERED")
      self:reset()
      return false
    end
    return true
  end
  return false
end

-- Lift corners: tilted toward the same lowest corner for tilt_time s. A
-- hull tilted along one axis only (|pitch| or |roll| under 1 deg) leans on
-- a whole end or side: both corners there are out.
function M:lift_corner(s, now, ap, bank)
  local c = self.c
  local hover = ap.alt:hover_rpm(s.rho)
  local att = ap.att or {}
  local e_p, e_r = s.pitch - (att.pitch or 0), s.roll - (att.roll or 0)
  local low
  if bank:effective("lift", now) > 0.5 * hover and math.abs(e_p) + math.abs(e_r) >= c.tilt_deg then
    if math.abs(e_p) >= 1 and math.abs(e_r) >= 1 then
      local low_h
      for id, k in pairs(M.CORNER) do
        local h = k.sb * e_p + k.sp * e_r
        if low_h == nil or h < low_h then low, low_h = id, h end
      end
    elseif math.abs(e_r) < 1 then
      low = e_p < 0 and "bow" or "stern"   -- nose down: the bow end is low
    else
      low = e_r > 0 and "stbd" or "port"   -- starboard down: that side is low
    end
  end
  -- Without a helm (the levelling found the hull not self-levelling) a
  -- swing, or a load the helm used to hold, tilts the hull toward a corner
  -- too: there the corner must also be failing to push, the hull
  -- accelerating toward it beyond what the props explain (the levelling's
  -- resid) by over 0.2 authority. A dead corner makes 0.5 authority (a
  -- quarter of the lift gone, toward both its end and its side; an end or
  -- side of two corners the same along one axis). In game the swings
  -- marked working corners dead.
  local lv = ap.level
  if low and lv and lv.unstable then
    local k = M.CORNER[low] or ({ bow = { sb = 1, sp = 0 }, stern = { sb = -1, sp = 0 },
      port = { sb = 0, sp = 1 }, stbd = { sb = 0, sp = -1 } })[low]
    local toward = -(k.sb * lv.resid_p + k.sp * lv.resid_r)
    if toward < 0.2 * lv.c.authority then low = nil end
  end
  if not low then
    self.low = nil
    return
  end
  if not self.low or self.low.id ~= low then
    self.low = { id = low, t0 = now }
  elseif now - self.low.t0 >= c.tilt_time then
    local edge = { bow = { "lift_bow_port", "lift_bow_stbd" }, stern = { "lift_stern_port", "lift_stern_stbd" },
      port = { "lift_bow_port", "lift_stern_port" }, stbd = { "lift_bow_stbd", "lift_stern_stbd" } }
    for _, id in ipairs(edge[low] or { low }) do self:mark(id, "hull tilts toward it") end
  end
end

-- Single lift: measured lift far under the model while the prop turns.
function M:single_lift(s, now, ap, bank)
  local smp = ap.alt.sample
  if not smp or smp.t == self.lift_t then return end
  self.lift_t = smp.t
  local k_ref = self:k_ref()
  if not (k_ref and k_ref > 0 and smp.f > 0) then return end
  if bank:prop("lift", now) < 0.8 * ap.alt:hover_rpm(s.rho) then
    self.lift_run = 0
    return
  end
  if smp.meas / (k_ref * smp.f) < self.c.lift_dead then
    self.lift_run = self.lift_run + 1
    if self.lift_run >= self.c.confirm then self:mark("lift", "no lift") end
  else
    self.lift_run = 0
  end
end

-- The hover calibration of the last minute, before anything went wrong:
-- the largest k learned holding height (nil before one was).
function M:k_ref()
  return (largest(self.hist, "k"))
end

-- Mean normalised force of the rear thrusters not found dead (modelled
-- spin): the same number before and after one of two is found dead, so the
-- thrust -> yaw coupling keeps its meaning.
function M.live_thrust(bank, lay, dead, now)
  local sum, n = 0, 0
  for _, id in ipairs(lay.groups.thrust) do
    if not dead[id] then
      sum = sum + util.ssq(bank:prop(id, now))
      n = n + 1
    end
  end
  if n == 0 then return 0 end
  return sum / n / (lay.cap.thrust * lay.cap.thrust)
end

-- RCS corner effectiveness and the thrust -> yaw coupling, from 0.5 s windows.
function M:rcs_windows(s, now, ap, bank)
  local hc = self.cfg.heading
  local lay = self.lay
  local dens = ap.hdg:density(s)
  local f = {}
  for _, id in ipairs(RCS) do
    local cap = lay.cap.rcs
    f[id] = util.ssq(bank:prop(id, now)) / (cap * cap)
  end
  local thr = M.live_thrust(bank, lay, self:dead(), now)
  local w = self.win
  if w == nil then
    self.win = { t0 = now, r0 = s.yaw_rate, vx0 = s.vx, vz0 = s.vz, h0 = s.hdg, n = 0, r = 0, thr = 0,
      flo = thr, fhi = thr, f = { bow_port = 0, bow_stbd = 0, stern_port = 0, stern_stbd = 0 } }
    return
  end
  w.n = w.n + 1
  w.r = w.r + s.yaw_rate
  w.thr = w.thr + thr
  w.flo, w.fhi = math.min(w.flo, thr), math.max(w.fhi, thr)
  for _, id in ipairs(RCS) do w.f[id] = w.f[id] + f[id] end
  local span = now - w.t0
  if span < 0.5 then return end
  self.win = nil
  local moved = w.fhi - w.flo > hc.learn_thrust_step
  local after = self.after
  self.after = moved
  local mf = {}
  for _, id in ipairs(RCS) do mf[id] = w.f[id] / w.n end
  local mu = (mf.bow_stbd + mf.stern_port - mf.bow_port - mf.stern_stbd) / 2
  local msw = (mf.bow_stbd + mf.stern_stbd - mf.bow_port - mf.stern_port) / 2
  local r_mean, thr_mean = w.r / w.n, w.thr / w.n
  local yaw_acc = (s.yaw_rate - w.r0) / span
  local b = ap.hdg:authority()
  local d = ap.hdg.yaw.t[2] or 0

  -- Thrust -> yaw coupling: the yaw the rear thrust makes on its own.
  if math.abs(thr_mean) >= self.cfg.frame.vote_force then
    local l = self.ty
    l:update({ thr_mean * dens }, yaw_acc - (b * mu * dens - d * r_mean))
  end

  if moved or after then return end
  if math.abs(mu) < hc.learn_min_force and math.abs(msw) < hc.learn_min_force then return end
  if ap.hdg.yaw.count < 5 then return end
  local auth = ap.motion:sway_authority()
  -- Sideways acceleration along the starboard axis at mid-window.
  local h = math.rad(w.h0 + util.wrap180(s.hdg - w.h0) / 2)
  local a_side = ((s.vx - w.vx0) * math.cos(h) + (s.vz - w.vz0) * math.sin(h)) / span
  local c_ty = self.ty.t[1]
  local xy, xs = {}, {}
  for i, id in ipairs(RCS) do
    xy[i] = M.YAW_SIGN[id] * mf[id] * dens
    xs[i] = M.SWAY_SIGN[id] * mf[id] * dens
  end
  local e = self.eff
  e:update(xy, (yaw_acc + d * r_mean - c_ty * thr_mean * dens) / (b / 2))
  if auth and auth > 0 then e:update(xs, a_side / (auth / 2)) end
  -- A corner whose props sit at another corner (labels swapped) pushes the
  -- other way: its effectiveness turns negative, which is not dead.
  for i = 1, 4 do e.t[i] = util.clamp(e.t[i], -3, 3) end
  local prev = self.eff_prev or { 1, 1, 1, 1 }
  self.eff_prev = { e.t[1], e.t[2], e.t[3], e.t[4] }
  for _, id in ipairs(RCS) do
    if mf[id] >= hc.learn_min_force then self.eff_seen[id] = true end
  end
  -- Against the best corner that has pulled: a pair that only ever turned
  -- together, both weaker than the turning model, is not a dead corner.
  local best = 0
  for i, id in ipairs(RCS) do
    if self.eff_seen[id] then best = math.max(best, math.abs(e.t[i])) end
  end
  for i, id in ipairs(RCS) do
    if mf[id] >= hc.learn_min_force then
      -- Settled near 0, not passing through it: a corner whose sign the
      -- fit is still turning over (labels swapped) crosses 0 on the way.
      if math.abs(e.t[i]) < self.c.rcs_dead * best and math.abs(e.t[i] - prev[i]) < EFF_STEADY then
        self.eff_run[id] = (self.eff_run[id] or 0) + 1
        if self.eff_run[id] >= self.c.confirm then self:mark(id, "corner pulls nothing") end
      else
        self.eff_run[id] = 0
      end
    end
  end
end

-- Rear thrust: measured against the strongest thrust model of the last minute.
function M:thrust(s, now, ap)
  local smp = ap.spd.sample
  if not smp or smp.t == self.spd_t then return end
  self.spd_t = smp.t
  if not (ap.motion.frame_ok or ap.bow_learned) then return end
  local A_ref, at = largest(self.hist, "A")
  -- Only windows with a real push: a small force reads mostly noise.
  if not (A_ref and A_ref > 0 and A_ref * math.abs(smp.f) >= MIN_THRUST_ACCEL) then return end
  local r = self.ratios
  r[#r + 1] = smp.meas / (A_ref * smp.f)
  if #r > 6 then table.remove(r, 1) end
  if #r < 6 then return end
  local m = median(r)
  local c = self.c
  local ids = self.lay.groups.thrust
  if #ids == 1 then
    if m < c.thrust_dead then self:mark(ids[1], "no thrust") end
    return
  end
  if m >= c.thrust_half[1] and m <= c.thrust_half[2] then
    if not self.weak then
      self.weak = true
      self.c0 = at and at.c_ty or 0
      -- The coupling is about to change: learn it afresh (fast), from its
      -- current value.
      self.ty:reset_variance()
      self.log("THRUST WEAK")
    end
  end
  if self.weak and not self.health.thrust_port and not self.health.thrust_stbd then
    local delta = self.ty.t[1] - (self.c0 or 0)
    if math.abs(delta) >= c.thrust_yaw_min * ap.hdg:authority() then
      self:mark(delta > 0 and "thrust_stbd" or "thrust_port", "hull turns toward it")
    end
  end
end

-- One control step (after the learning block). ap: the autopilot.
function M:observe(s, now, dt, bank, ap)
  if not self.c.detect then return end
  -- Model snapshots for the references (strongest of the last minute).
  -- A model counts once it has been learned: k airborne holding height
  -- after a few windows, A after 20 thrust windows along a confirmed bow.
  if not self.snap_at or now >= self.snap_at then
    self.snap_at = now + SNAP_EVERY
    local a = ap.alt
    local k_ok = FLYING[ap.mode] and not a.grounded and a.samples >= 5 and a.phase == "HOLD"
    local A_ok = ap.spd.est.count >= 20 and (ap.motion.frame_ok or ap.bow_learned)
    self.hist[#self.hist + 1] = { t = now, k = k_ok and a.k or nil, A = A_ok and ap.spd.A or nil, c_ty = self.ty.t[1] }
    while #self.hist > 0 and self.hist[1].t < now - HISTORY do table.remove(self.hist, 1) end
  end
  if self:impact(s, now, ap) then return end
  local flying = FLYING[ap.mode] and not ap.alt.grounded and not ap.check
  if not flying or ap.frozen then
    self.low, self.win = nil, nil
    return
  end
  if #self.lay.groups.lift == 4 then
    -- Held tilted the hull may lag its target: the corners are judged level.
    local tilted = ap.tilted and ap:tilted()
    if (ap.motion.frame_ok or ap.bow_learned) and not tilted then self:lift_corner(s, now, ap, bank) else self.low = nil end
  else
    self:single_lift(s, now, ap, bank)
  end
  if not ap.lost.rcs and not ap.rcs_off then self:rcs_windows(s, now, ap, bank) else self.win = nil end
  if not ap.lost.thrust then self:thrust(s, now, ap) end
end

-- Alerts for the displays.
function M:alerts(list, now)
  for _, id in ipairs(self:dead_list()) do
    list[#list + 1] = "DEAD " .. self.cfg.actuators[id].label .. ": NO FORCE"
  end
  if self.weak and not (self.health.thrust_port or self.health.thrust_stbd) then
    list[#list + 1] = "THRUST WEAK: A PUSHER MAY BE OUT"
  end
  if self.impact_until then list[#list + 1] = "IMPACT: RECOVERING" end
  if not self.cfg.damage.reallocate and #self:dead_list() > 0 then
    list[#list + 1] = "DAMAGE: RE-ALLOCATION OFF (ALERT ONLY)"
  end
end

return M
