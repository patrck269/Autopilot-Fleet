-- Four-corner levelling. The altitude loop gives one collective lift RPM L;
-- this spreads it over the four lift corners so the hull holds its attitude
-- target (level, or a commanded pitch and roll: ap/autopilot.lua):
--   P (pitch) moves lift between bow and stern, R (roll) between port and
--   starboard, each a fraction of L from a PD loop on the attitude error.
--   Each corner also has its own scale, learned slowly while the hull is
--   held level: an off-centre load makes one corner sit low, and its scale
--   grows until it does not. The four scales keep a mean square of 1, so
--   the collective force (and the hover calibration) is unchanged. They are
--   saved with the calibration.
-- Telemetry signs: positive pitch is nose up, positive roll is starboard down.
local util = require("ap.util")
local layout = require("ap.layout")

local M = {}
M.__index = M

-- Corner signs: sb +1 bow / -1 stern, sp +1 port / -1 starboard.
local SIGNS = {
  lift_bow_port = { 1, 1 }, lift_bow_stbd = { 1, -1 }, lift_stern_port = { -1, 1 }, lift_stern_stbd = { -1, -1 },
}
M.SIGNS = SIGNS
M.CORNERS = { "lift_bow_port", "lift_bow_stbd", "lift_stern_port", "lift_stern_stbd" }

-- The corner with signs (sb, sp).
local function corner_at(sb, sp)
  for id, k in pairs(SIGNS) do
    if k[1] == sb and k[2] == sp then return id end
  end
end

local function unit_scales()
  local s = {}
  for _, id in ipairs(M.CORNERS) do s[id] = 1 end
  return s
end

-- Saved scales ({ corner = n }), or all 1 when any value is missing, not
-- finite or outside the limits.
function M.load_scale(c, saved)
  if type(saved) ~= "table" then return unit_scales() end
  local s = {}
  for _, id in ipairs(M.CORNERS) do
    local v = saved[id]
    if not (util.finite(v) and v >= c.scale_min and v <= c.scale_max) then return unit_scales() end
    s[id] = v
  end
  return s
end

-- saved_scale: lift_scale from the calibration file, or nil.
function M.new(cfg, saved_scale)
  local c = cfg.level
  return setmetatable({
    c = c,
    cap = layout.of(cfg).cap.lift,
    scale = M.load_scale(c, saved_scale),
    P = 0, R = 0,
    ip = 0, ir = 0, -- integral holding a commanded tilt
  }, M)
end

-- A new mode: the PD loop starts afresh (the learned scales stay).
function M:reset()
  self.P, self.R = 0, 0
  self.ip, self.ir = 0, 0
end

-- Forget the learned scales (after a hit: the load may have moved).
function M:reset_scale()
  self.scale = unit_scales()
end

-- Learn the scales: each available corner grows while it sits low.
-- h_c = sb * pitch + sp * roll (height of corner c).
local function learn(self, s, dt, gone)
  local c = self.c
  local ki = c.ki * (self.ki_boost or 1)
  for id, k in pairs(SIGNS) do
    if not (gone and gone[id]) then
      local h = k[1] * s.pitch + k[2] * s.roll
      self.scale[id] = util.clamp(self.scale[id] - ki * h * dt, c.scale_min, c.scale_max)
    end
  end
  local sum = 0
  for _, id in ipairs(M.CORNERS) do sum = sum + self.scale[id] ^ 2 end
  local f = math.sqrt(4 / sum)
  for _, id in ipairs(M.CORNERS) do
    self.scale[id] = util.clamp(self.scale[id] * f, c.scale_min, c.scale_max)
  end
end

-- L: collective lift RPM; s: telemetry; active: airborne with a confirmed
-- bow axis (the corners are trimmed apart); gone: set of lift corners that
-- are dead or gone (damage tolerance, or nil); att: attitude target
-- { pitch, roll } in degrees (nil = level); learning: the scales may learn
-- (level target, no impact hold). Returns RPM per lift corner.
function M:mix(L, s, dt, active, gone, att, learning)
  local c = self.c
  local P, R = 0, 0
  local tp, tr = att and att.pitch or 0, att and att.roll or 0
  if active and L > 0 then
    if learning then learn(self, s, dt, gone) end
    -- A commanded tilt is held against the hull's own stability by an
    -- integral; held level, the scales do that job instead.
    if math.abs(tp) > 2 or math.abs(tr) > 2 then
      local ki = c.ki_att or 0
      self.ip = util.clamp(self.ip + ki * (s.pitch - tp) * dt, -1, 1)
      self.ir = util.clamp(self.ir + ki * (s.roll - tr) * dt, -1, 1)
    else
      -- Back near level: let it go gently (a step would jolt the hull).
      self.ip = util.approach(self.ip, 0, 0.2 * dt)
      self.ir = util.approach(self.ir, 0, 0.2 * dt)
    end
    P = -(c.kp * (s.pitch - tp) + c.kd * s.pitch_rate + self.ip)
    R = c.kp * (s.roll - tr) + c.kd * s.roll_rate + self.ir
  end
  self.P, self.R = P, R
  local out_ids = {}
  for id in pairs(SIGNS) do
    if gone and gone[id] then out_ids[#out_ids + 1] = id end
  end
  local diagonal = #out_ids == 2 and SIGNS[out_ids[1]][1] ~= SIGNS[out_ids[2]][1]
    and SIGNS[out_ids[1]][2] ~= SIGNS[out_ids[2]][2]
  if #out_ids == 1 or diagonal then
    return self:three(L, P, R, out_ids[1], diagonal)
  end
  local sc = self.scale
  local f = {
    lift_bow_port = 1 + P - R, lift_bow_stbd = 1 + P + R,
    lift_stern_port = 1 - P - R, lift_stern_stbd = 1 - P + R,
  }
  -- Force goes with RPM^2: spread apart, the corners make more than the
  -- collective L^2 (by 1 + P^2 + R^2). For a held tilt (a large spread) the
  -- total is held at L^2, over the corners that work, which the force
  -- allocation counts on; levelling's small spread is left as it always was.
  -- A dead or gone corner (two adjacent or three out) is commanded 0.
  local norm = 1
  if math.abs(tp) > 2 or math.abs(tr) > 2 then
    local sum = 0
    for id, v in pairs(f) do
      if not (gone and gone[id]) then sum = sum + (sc[id] * math.max(v, 0)) ^ 2 end
    end
    if sum > 0 then norm = math.sqrt(4 / sum) end
  end
  local out = {}
  for id, v in pairs(f) do
    out[id] = (gone and gone[id]) and 0 or util.clamp(L * sc[id] * v * norm, 0, self.cap)
  end
  return out
end

-- Any other lift command (the safe hold): each corner's RPM times its scale.
function M:apply(out)
  for id, v in pairs(self.scale) do
    if out[id] then out[id] = util.clamp(out[id] * v, 0, self.cap) end
  end
  return out
end

-- Three corners (one dead or gone, X): the same total force and pitch and
-- roll moments as the four-corner mix, from the opposite corner O, the
-- corner A at the same end and the corner B on the same side. diagonal:
-- O is gone too (fO = 0). In force units (RPM^2, times each corner's
-- scale^2), each corner within cap^2.
function M:three(L, P, R, X, diagonal)
  local sbX, spX = SIGNS[X][1], SIGNS[X][2]
  local O, A, B = corner_at(-sbX, -spX), corner_at(sbX, -spX), corner_at(-sbX, spX)
  local F = 4 * L * math.abs(L)
  local a, b = 2 * P * sbX, 2 * R * spX
  local cap2 = self.cap * self.cap
  local sc = self.scale
  local function rpm(f) return math.sqrt(util.clamp(f, 0, cap2)) end
  local fO = diagonal and 0 or math.max(0, F * (b - a) / 2)
  local fA, fB = F * (1 + a) / 2, F * (1 - b) / 2
  -- With O at 0 any a = -b balances the hull, so the loop could hold A and
  -- B above the collective: keep their sum at F (the altitude loop's).
  if fO == 0 and fA + fB > 0 then
    local k = F / (fA + fB)
    fA, fB = fA * k, fB * k
  end
  local out = {}
  out[X] = 0
  out[O] = rpm(fO * sc[O] ^ 2)
  out[A] = rpm(fA * sc[A] ^ 2)
  out[B] = rpm(fB * sc[B] ^ 2)
  return out
end

return M
