-- Force allocation for a tilted hull. The altitude, speed and sideways
-- loops ask for accelerations in the level frame (straight up, along the
-- horizontal bow direction, along the horizontal starboard direction); the
-- props push along the hull's own axes (lift out of the deck, thrust along
-- the bow, RCS sway to starboard). With the hull pitched or rolled the same
-- world acceleration needs other amounts on each: this rotates the wanted
-- world vector into the hull frame. A level hull gets its inputs back.
local M = {}

local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end

local function unit(v)
  local l = math.sqrt(dot(v, v))
  if l <= 0 then return nil end
  return { x = v.x / l, y = v.y / l, z = v.z / l }
end

-- s: telemetry with the hull axes s.up, s.fwd, s.right (world unit vectors).
-- a_up: lift acceleration wanted straight up (about g in a hover); a_fwd:
-- along the horizontal bow; a_side: along the horizontal starboard axis.
-- Returns the accelerations along the hull's up, forward and starboard axes.
function M.split(s, a_up, a_fwd, a_side)
  local hf = unit({ x = s.fwd.x, y = 0, z = s.fwd.z })
  if not hf then return a_up, a_fwd, a_side end -- bow straight up or down: nothing to rotate against
  local hr = { x = -hf.z, y = 0, z = hf.x }
  local w = {
    x = a_fwd * hf.x + a_side * hr.x,
    y = a_up,
    z = a_fwd * hf.z + a_side * hr.z,
  }
  return dot(w, s.up), dot(w, s.fwd), dot(w, s.right)
end

return M
