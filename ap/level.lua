-- Four-corner levelling. The altitude loop gives one collective lift RPM L;
-- this spreads it over the four lift corners so the hull stays level:
--   P (pitch) moves lift between bow and stern, R (roll) between port and
--   starboard, each a fraction of L from a PD loop on the attitude plus a
--   slow integral trim that learns an off-centre load.
-- Telemetry signs: positive pitch is nose up, positive roll is starboard down.
local util = require("ap.util")
local layout = require("ap.layout")

local M = {}
M.__index = M

function M.new(cfg)
  return setmetatable({
    c = cfg.level,
    cap = layout.of(cfg).cap.lift,
    trim_pitch = 0,
    trim_roll = 0,
  }, M)
end

function M:reset()
  self.trim_pitch, self.trim_roll = 0, 0
end

-- Corner signs: sb +1 bow / -1 stern, sp +1 port / -1 starboard.
local SIGNS = {
  lift_bow_port = { 1, 1 }, lift_bow_stbd = { 1, -1 }, lift_stern_port = { -1, 1 }, lift_stern_stbd = { -1, -1 },
}
-- The corner with signs (sb, sp).
local function corner_at(sb, sp)
  for id, k in pairs(SIGNS) do
    if k[1] == sb and k[2] == sp then return id end
  end
end

-- L: collective lift RPM; s: telemetry; active: airborne (trims learn and
-- the corners are trimmed apart); gone: set of lift corners that are dead
-- or gone (damage tolerance, or nil). Returns RPM per lift corner.
function M:mix(L, s, dt, active, gone)
  local c = self.c
  local P, R = 0, 0
  local ki = c.ki * (self.ki_boost or 1)
  if active and L > 0 then
    self.trim_pitch = util.clamp(self.trim_pitch + ki * s.pitch * dt, -c.trim_max, c.trim_max)
    self.trim_roll = util.clamp(self.trim_roll + ki * s.roll * dt, -c.trim_max, c.trim_max)
    P = -(c.kp * s.pitch + c.kd * s.pitch_rate + self.trim_pitch)
    R = c.kp * s.roll + c.kd * s.roll_rate + self.trim_roll
  end
  local function corner(f) return util.clamp(L * f, 0, self.cap) end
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
  return {
    lift_bow_port = corner(1 + P - R),
    lift_bow_stbd = corner(1 + P + R),
    lift_stern_port = corner(1 - P - R),
    lift_stern_stbd = corner(1 - P + R),
  }
end

-- Three corners (one dead or gone, X): the same total force and pitch and
-- roll moments as the four-corner mix, from the opposite corner O, the
-- corner A at the same end and the corner B on the same side. diagonal:
-- O is gone too (fO = 0). In force units (RPM^2), each corner within cap^2.
function M:three(L, P, R, X, diagonal)
  local sbX, spX = SIGNS[X][1], SIGNS[X][2]
  local O, A, B = corner_at(-sbX, -spX), corner_at(sbX, -spX), corner_at(-sbX, spX)
  local F = 4 * L * math.abs(L)
  local a, b = 2 * P * sbX, 2 * R * spX
  local cap2 = self.cap * self.cap
  local function rpm(f) return math.sqrt(util.clamp(f, 0, cap2)) end
  local fO = diagonal and 0 or math.max(0, F * (b - a) / 2)
  local fA, fB = F * (1 + a) / 2, F * (1 - b) / 2
  -- With O at 0 any a = -b balances the hull, so the trims could hold A and
  -- B above the collective: keep their sum at F (the altitude loop's).
  if fO == 0 and fA + fB > 0 then
    local scale = F / (fA + fB)
    fA, fB = fA * scale, fB * scale
  end
  local out = {}
  out[X] = 0
  out[O] = rpm(fO)
  out[A] = rpm(fA)
  out[B] = rpm(fB)
  return out
end

return M
