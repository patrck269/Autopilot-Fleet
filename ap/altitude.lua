-- Altitude hold with automatic hover calibration.
--
-- Clockwork blade propellers make thrust 0.5 * rho(y) * v_tip^2 * C_L * area,
-- and blade tip speed is proportional to RPM. So the vertical acceleration
-- of the hull is
--     a = k * rho(y) * rpm * |rpm| * L(vy) - g
-- with a single ship constant k (blade area / mass) and L(vy) =
-- 1 / (1 + loss * vy), the lift the props lose climbing into their own air
-- (and gain sinking). Once k is known the hover RPM at any height h is
-- sqrt(g / (k * rho(h))), taking rho from VS's atmosphere
-- (aero.getAirDensity). k and loss are learned in flight from 1-second
-- windows of measured acceleration against the RPM actually applied, so
-- they follow cargo and hull changes too. On the ground, while asked to
-- climb, RPM is raised step by step until the hull lifts off.
local util = require("ap.util")
local layout = require("ap.layout")

local M = {}
M.__index = M

-- Plausible k for this hull: hover RPM at sea level between
-- altitude.min_hover_rpm and the lift cap. Anything outside was learned
-- from a hull that was not flying (a parked ship on DEBUG's 15 RPM taught
-- "15 RPM hovers").
local function k_bounds(cfg, sea_rho)
  local a, g, rho = cfg.altitude, cfg.gravity, sea_rho or 1
  local cap = layout.of(cfg).cap.lift
  return g / (rho * cap * cap), g / (rho * a.min_hover_rpm * a.min_hover_rpm)
end

-- cfg: full config. saved: { k = number } from a previous flight, or nil.
-- sea_rho: air density at sea level, used to seed k from default_hover_rpm.
function M.new(cfg, saved, sea_rho)
  local a = cfg.altitude
  local g = cfg.gravity
  local k_min, k_max = k_bounds(cfg, sea_rho)
  local k = g / ((sea_rho or 1) * a.default_hover_rpm * a.default_hover_rpm)
  if saved and util.finite(saved.k) and saved.k >= k_min and saved.k <= k_max then
    k = saved.k
  end
  return setmetatable({
    a = a,
    g = g,
    k = k,
    k_slow = k,           -- k as last learned (or set) in a steady window slower than altitude.loss_vy
    k_min = k_min,
    k_max = k_max,
    sea_rho = sea_rho or 1,
    integ = 0,
    grounded = false,
    samples = 0,
    win = nil,
    phase = "IDLE",
    saturated = false,
    last_sample = nil,
    loss = util.clamp(a.climb_loss, 0, a.climb_loss_max), -- share of hover lift lost per m/s of climb
  }, M)
end

-- Hover RPM at air density rho.
function M:hover_rpm(rho)
  return math.sqrt(self.g / (self.k * rho))
end

-- Share of the hover lift the props make at vertical speed vy with the
-- lift's sign dir (1 forward, -1 reverse; default 1): they move into their
-- own air. Without it k learned on a 5.7 m/s climb was the climb's 0.64
-- share of the real k; at the top the props got their lift back as the hull
-- slowed, the brake asked for came out about a third as strong and the
-- capture at Y 550 overshot 4.1 blocks (then sank 1.6 under while k was
-- relearned). Reverse lift pushes down, so a descent is what moves it into
-- its own air (not measured in game: taken from the thrust direction). The
-- share is kept within 0.5 .. 2: nothing past that has been measured.
function M:lift_share(vy, dir)
  return 1 / util.clamp(1 + self.loss * (vy or 0) * (dir or 1), 0.5, 2)
end

-- RPM that produces vertical acceleration accel at density rho and vertical
-- speed vy (negative RPM = reverse lift, only when more than gravity is
-- needed downward). The share is always > 0, so the RPM's sign is the sign
-- of g + accel and the share is taken for that direction.
function M:rpm_for(accel, rho, vy)
  local need = self.g + accel
  return util.ssqrt(need / (self.k * rho * self:lift_share(vy, need < 0 and -1 or 1)))
end

-- Seed k from an RPM that is holding the hull level right now. An RPM that
-- cannot be a hover (outside the plausible range) is ignored.
function M:seed_from_hover(rpm, rho)
  if rpm and rpm > 0 and rho and rho > 0 then
    local k = self.g / (rho * rpm * rpm)
    if k >= self.k_min and k <= self.k_max then
      self.k = k
      self.k_slow = k
      self.win = nil
      return true
    end
  end
  return false
end

function M:reset_calibration()
  self.k = self.g / (self.sea_rho * self.a.default_hover_rpm * self.a.default_hover_rpm)
  self.k_slow = self.k
  self.samples = 0
  self.win = nil
  self.integ = 0
end

-- Calibration. Call every control step with the RPM currently on the lift
-- controller. want_up: the controller is asking to climb.
function M:observe(s, applied_rpm, now, want_up)
  local w = self.win
  if w == nil then
    self.win = { t0 = now, vy0 = s.vy, f = 0, rho = 0, vy = 0, n = 0 }
    return
  end
  w.f = w.f + util.ssq(applied_rpm)
  w.rho = w.rho + s.rho
  w.vy = w.vy + s.vy
  w.n = w.n + 1
  local span = now - w.t0
  if span < self.a.cal_window then return end
  self.win = { t0 = now, vy0 = s.vy, f = 0, rho = 0, vy = 0, n = 0 }

  local accel = (s.vy - w.vy0) / span
  local force = w.f / w.n
  local rho = w.rho / w.n
  local vy = w.vy / w.n
  local predicted = self.k * rho * force * self:lift_share(vy, force < 0 and -1 or 1) - self.g

  -- Held up by something (ground, dock): still while the model says it should
  -- sink harder than the altitude integral alone can ask for.
  if math.abs(accel) < 0.15 and math.abs(vy) < 0.08 and predicted < -1.05 then
    self.grounded = true
  elseif vy > 0.25 or vy < -0.5 then
    self.grounded = false
  end

  if self.grounded then
    if want_up then
      self.k = math.max(self.k * self.a.liftoff_step, self.k_min)
    end
    self.k_slow = self.k
    return
  end
  if force <= 0 then return end
  -- The window as measured, for the damage detector (ap/damage.lua): the
  -- lift acceleration seen (accel + g) and the modelled force behind it.
  self.sample = { t = now, meas = accel + self.g, f = rho * force * self:lift_share(vy), k_before = self.k }
  if math.abs(vy) > self.a.cal_max_vy then return end
  -- Steady fast windows learn the climb loss against k as last learned in
  -- a steady slow window (a hover, where the loss changes nothing). Against
  -- the k of the same windows k would soak up the loss on a long climb, as
  -- it did; a window that starts a climb is slow on average but already
  -- losing lift. Replayed through this, the in-game climb gave 0.096; the
  -- braking windows at the top (props lagging the writes) would give 0.13.
  local a = self.a
  local fast = math.abs(vy) >= a.loss_vy
  local steady = math.abs(accel) <= 0.5
  if fast and steady then
    local got = (accel + self.g) / (self.k_slow * rho * force)
    if util.finite(got) and got > 0 then
      local sample = util.clamp((1 / got - 1) / vy, 0, a.climb_loss_max)
      self.loss = self.loss + a.cal_rate * (sample - self.loss)
    end
  end
  local sample = (accel + self.g) / (rho * force * self:lift_share(vy))
  if not util.finite(sample) or sample <= 0 then return end
  local ratio = util.clamp(sample / self.k, 0.67, 1.5)
  -- cal_boost: faster relearning for a while after a hit (damage tolerance).
  self.k = util.clamp(self.k * ratio ^ math.min(1, a.cal_rate * (self.cal_boost or 1)), self.k_min, self.k_max)
  if steady and not fast then self.k_slow = self.k end
  self.samples = self.samples + 1
  self.last_sample = sample
end

-- Lift RPM to fly toward target world Y. Returns rpm.
-- The lift is always closed-loop, HOLD included: holding a fixed RPM left a
-- 0.5-1 % force error (integer RPM, write deadband) that drifted the hull
-- out and back in a limit cycle. The actuator deadband thins the writes.
-- inflow: speed (m/s) along the hull's up axis when the hull is held tilted
-- (the props move into their own air along it), else nil (vertical speed).
function M:command(s, target, dt, cap, inflow)
  local a = self.a
  local err = target - s.y
  local dist = math.abs(err)
  local vmax = err > 0 and a.climb_rate or a.descent_rate
  local v_cmd = util.sign(err) * math.min(vmax, a.pos_gain * dist, math.sqrt(2 * a.brake_accel * dist))

  if dist < a.int_zone and not self.grounded then
    self.integ = util.clamp(self.integ + a.int_gain * err * dt, -a.int_limit, a.int_limit)
  end

  local accel = a.vel_gain * (v_cmd - s.vy) + self.integ
  accel = util.clamp(accel, a.min_accel, a.max_accel)

  local reverse_ok = a.reverse_lift and not self.grounded
  if self.grounded then
    if err > a.hold_band then accel = a.liftoff_accel else accel = math.max(accel, -0.5 * self.g) end
  end

  -- Lift share at the speed the hull will have while this RPM acts (one
  -- write a second, about 0.4 s to reach the props): between vy and v_cmd,
  -- not v_cmd itself, which on the ground or starting a climb is still far off.
  local v_ff = 0
  if not self.grounded then
    local v0 = inflow or s.vy
    v_ff = util.clamp(v0 + accel * a.loss_lead, math.min(v0, v_cmd), math.max(v0, v_cmd))
  end
  local rpm = self:rpm_for(accel, s.rho, v_ff)
  if rpm < 0 and not reverse_ok then rpm = 0 end
  self.saturated = math.abs(rpm) > cap
  rpm = util.clamp(rpm, -cap, cap)

  if self.grounded then
    self.phase = err > a.hold_band and "LIFTOFF" or "GROUND"
  elseif dist <= a.hold_band and math.abs(s.vy) < 0.4 then
    self.phase = "HOLD"
  elseif dist <= 5 then
    self.phase = "CAPTURE"
  elseif err > 0 then
    self.phase = "CLIMB"
  else
    self.phase = "DESCEND"
  end
  return rpm, v_cmd, accel
end

return M
