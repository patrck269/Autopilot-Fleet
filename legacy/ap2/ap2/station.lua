-- Station keeping: hold the hull on a world point (x, z) to within a
-- fraction of a block, fore/aft with the rear thrust and sideways with the RCS,
-- without turning. It runs continuously (no rest band): with the helm brake
-- off the hull has almost no drag, so any rest lets it drift.
--
-- Per body axis it steers on where the hull will be `lead` s from now
-- (rear thrust and RCS answer late: a server delay, paced writes and prop spin),
-- asks for a speed toward the point (capped, and slowing at plan_accel), and
-- turns the speed error into an acceleration:
--   a = vel_gain * (v_wanted - v_predicted) + integral
-- capped at max_accel. The integral (world frame, so a turn keeps it)
-- cancels steady pushes such as a slight tilt of the lift.
--
-- The rear thrust's and the RCS's real strength at these small forces has been
-- measured in game at a quarter to four times what the speed loop learned at
-- cruise forces, and a hold tuned for one swings or crawls with the other.
-- So each axis learns its own strength (m/s^2 at full, sea-level density):
-- the acceleration the hull really showed over 0.5 s windows against the
-- force the props were modelled to give (delayed by `delay` s), plus a slow
-- bias, by least squares. It starts from the saved strength, else from the
-- speed or sway loop's (followed until the first window is learned: a
-- belief nothing was learned against is not this axis' strength), and is
-- then kept absolute: those loops' beliefs bound it (min_gain..max_gain of
-- theirs) but do not scale it. Kept as a share of
-- the sway loop's belief, it rose ninefold on the 3.0 ship (2026-11-28,
-- Y 550) when the sway loop learned the RCS's real strength (42 -> about
-- 385) on the transit after the hold had taken its share against the first
-- guess: at the stop the hold believed the RCS 7x stronger than it was,
-- asked a seventh of the force it meant (0.025 m/s^2 with the hull 4.5
-- blocks off) and swung 3.5 blocks past the point and +-4 blocks sideways
-- on a 60 s cycle for 86 s. Kept at the loop's first guess when nothing was
-- learned (a still hover), the 2.0 model's stop after a 400 block transit
-- believed the rear thrust 2.6x weaker than the speed loop had learned it
-- (1.5 against 3.83) and passed the point by 1.87 blocks.
local util = require("ap2.util")
local rls = require("ap2.rls")

local M = {}
M.__index = M

local AXES = { "f", "s" } -- f: along the bow (rear thrust), s: to starboard (RCS)

-- saved: the calibration table; its `station` = { f =, s = } holds the
-- absolute strengths (m/s^2 at full, sea-level air density) learned on an
-- earlier flight, at the rear thrust and RCS caps saved with it
-- (`thrust_cap`, `rcs_cap`). thrust_cap, rcs_cap: the caps now (prop force
-- goes with RPM^2, so a changed cap scales the saved strengths).
function M.new(cfg, saved, thrust_cap, rcs_cap)
  local seed = saved and type(saved.station) == "table" and saved.station or nil
  if seed and not (util.finite(seed.f) and seed.f > 0 and util.finite(seed.s) and seed.s > 0) then seed = nil end
  if seed then
    local function scale(now, before)
      if util.finite(now) and util.finite(before) and before > 0 then return (now / before) ^ 2 end
      return 1
    end
    seed = { f = seed.f * scale(thrust_cap, saved.thrust_cap), s = seed.s * scale(rcs_cap, saved.rcs_cap) }
  end
  local self = setmetatable({ c = cfg.station, ix = 0, iz = 0, hist = {}, win = nil, abs = {}, gain = {}, est = {},
    seed = seed or {}, follow = {} }, M)
  -- gain: each strength as a share of the speed or sway loop's belief (reported only; control uses abs).
  for _, k in ipairs(AXES) do self.gain[k] = 1 end
  return self
end

-- Forget what was learned on one axis ("f" or "s"): its strength starts
-- from the speed or sway loop's again (and that axis' saved strength is
-- dropped) when station keeping next runs.
function M:forget(axis)
  self.gain[axis] = 1
  self.est[axis] = nil
  self.seed[axis] = nil
  self.abs[axis] = nil
end

-- Strengths to save: m/s^2 at full per axis at sea-level density, or nil
-- before both were used.
function M:saved()
  local a = self.abs
  if not (a.f and a.s) then return nil end
  return { f = a.f, s = a.s }
end

-- Forget the integral (a new point or a new mode). The learned strengths stay.
function M:reset()
  self.ix, self.iz = 0, 0
  self.win = nil
end

local function toward(e, vmax, c)
  local m = math.abs(e)
  return util.sign(e) * math.min(vmax, c.pos_gain * m, math.sqrt(2 * c.plan_accel * m))
end

-- Mean modelled push (normalised force times density) per axis over [t0, t1]
-- of the history.
function M:modelled(t0, t1)
  local sum, n = { f = 0, s = 0 }, 0
  for _, h in ipairs(self.hist) do
    if h.t >= t0 and h.t <= t1 then
      sum.f, sum.s, n = sum.f + h.f, sum.s + h.s, n + 1
    end
  end
  if n == 0 then return nil end
  return { f = sum.f / n, s = sum.s / n }
end

-- Learn each axis' strength from the last window (see the header).
-- force: normalised force the props' current spin makes per axis, times the
-- air density relative to sea level.
function M:observe(s, now, force)
  local c = self.c
  local hist = self.hist
  hist[#hist + 1] = { t = now, f = force.f, s = force.s }
  while #hist > 0 and hist[1].t < now - c.delay - 2 * c.learn_window do table.remove(hist, 1) end
  -- A rear thrust or RCS controller is gone: its props do not follow the
  -- model, so nothing is learned until it is back.
  if self.paused then
    self.win = nil
    return
  end
  local w = self.win
  if not w then
    self.win = { t0 = now, vx = s.vx, vz = s.vz }
    return
  end
  if now - w.t0 < c.learn_window then return end
  self.win = { t0 = now, vx = s.vx, vz = s.vz }
  local x = self:modelled(w.t0 - c.delay, now - c.delay)
  if not x then return end
  local h = math.rad(s.hdg)
  local dvx, dvz = (s.vx - w.vx) / (now - w.t0), (s.vz - w.vz) / (now - w.t0)
  local y = { f = dvx * math.sin(h) - dvz * math.cos(h), s = dvx * math.cos(h) + dvz * math.sin(h) }
  for _, k in ipairs(AXES) do
    -- Too little modelled push (at the strength believed): the window shows
    -- only disturbances.
    local est = self.est[k]
    if est and math.abs(self.abs[k] * x[k]) >= c.learn_min_accel then
      est:update({ x[k], 1 }, y[k])
      local base = self.base[k]
      est.t[1] = util.clamp(est.t[1], c.min_gain * base, c.max_gain * base)
      est.t[2] = util.clamp(est.t[2], -c.int_limit, c.int_limit)
      self.abs[k] = est.t[1]
    end
  end
end

-- s: telemetry. A: rear thrust m/s^2 at full (speed loop); auth: sway m/s^2 at
-- full, both at sea-level density; dens: the air's density relative to sea
-- level (prop thrust goes with it). f_prop, sw_prop: normalised rear thrust and
-- sway force the props make now (modelled spin); pend_f, pend_sw: force set
-- but not yet reaching them. Returns rear thrust force f and sway force sw
-- (normalised) and the distance.
function M:command(s, x, z, dt, now, A, auth, dens, f_prop, sw_prop, pend_f, pend_sw)
  local c = self.c
  self.base = { f = A, s = auth }
  for _, k in ipairs(AXES) do
    local base = self.base[k]
    local lo, hi = c.min_gain * base, c.max_gain * base
    if not self.abs[k] then
      -- The strength from an earlier flight, else the speed or sway loop's.
      local seed = self.seed[k]
      self.abs[k] = util.clamp(seed or base, lo, hi)
      self.seed[k] = nil
      self.follow[k] = seed == nil
      self.est[k] = rls.new({ self.abs[k], 0 }, { 4 * self.abs[k] ^ 2, 0.01 }, c.learn_forget)
    elseif self.follow[k] then
      local P, r = self.est[k].P, base / self.abs[k]
      if P[1][1] < self.abs[k] ^ 2 then
        -- The windows have pinned the strength (spread under half the
        -- starting one): it is this axis' own from now on.
        self.follow[k] = nil
      else
        -- Still about the loop's belief: follow it, the spread scaled along.
        P[1][1], P[1][2], P[2][1] = P[1][1] * r * r, P[1][2] * r, P[2][1] * r
        self.abs[k] = base
      end
    end
    self.abs[k] = util.clamp(self.abs[k], lo, hi)
    self.est[k].t[1] = self.abs[k]
    self.gain[k] = self.abs[k] / base
  end
  local A_f, A_s = self.abs.f * dens, self.abs.s * dens
  self:observe(s, now, { f = dens * f_prop, s = dens * sw_prop })

  local h = math.rad(s.hdg)
  local fx, fz = math.sin(h), -math.cos(h) -- bow
  local rx, rz = math.cos(h), math.sin(h)  -- starboard
  local dx, dz = x - s.x, z - s.z
  local d = math.sqrt(dx * dx + dz * dz)

  -- Integral in the world frame, only close to the point (a move would
  -- wind it up), held while the output is capped.
  if d < c.int_zone and not self.capped then
    self.ix = self.ix + c.int_gain * dx * dt
    self.iz = self.iz + c.int_gain * dz * dt
    local m = math.sqrt(self.ix * self.ix + self.iz * self.iz)
    if m > c.int_limit then
      self.ix, self.iz = self.ix * c.int_limit / m, self.iz * c.int_limit / m
    end
  end

  local function axis(e, v, pend_a, vmax, i)
    local e_p = e - v * c.lead
    local v_p = v + pend_a * c.lead
    return c.vel_gain * (toward(e_p, vmax, c) - v_p) + i
  end
  local a_f = axis(dx * fx + dz * fz, s.v_fwd, A_f * (pend_f or 0), c.fwd_max, self.ix * fx + self.iz * fz)
  local a_s = axis(dx * rx + dz * rz, s.v_side, A_s * (pend_sw or 0), c.side_max, self.ix * rx + self.iz * rz)
  self.capped = math.abs(a_f) > c.max_accel or math.abs(a_s) > c.max_accel
  a_f = util.clamp(a_f, -c.max_accel, c.max_accel)
  a_s = util.clamp(a_s, -c.max_accel, c.max_accel)
  self.a_f, self.a_s = a_f, a_s
  return a_f / A_f, a_s / A_s, d
end

return M
