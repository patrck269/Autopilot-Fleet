-- Actuator layout of a ship, derived from its profile (cfg.actuators):
-- which ids it has, in which order they are written and shown, and the
-- group, cap and short ENG label of each.
--   order    ids: lift, then RCS then thrust (driver motor) or thrust then
--            RCS (driver rsc)
--   groups   { lift = {...}, rcs = {...}, thrust = {...} }
--   group_of id -> group
--   cap      group -> RPM cap (equal within a group)
--   short    id -> label for narrow ENG pages
local M = {}

local LIFT4 = { "lift_bow_port", "lift_bow_stbd", "lift_stern_port", "lift_stern_stbd" }
local RCS = { "bow_port", "bow_stbd", "stern_port", "stern_stbd" }
local THRUST2 = { "thrust_port", "thrust_stbd" }

local SHORT = {
  lift = "ELEV", thrust = "THR",
  lift_bow_port = "LFT BP", lift_bow_stbd = "LFT BS", lift_stern_port = "LFT SP", lift_stern_stbd = "LFT SS",
  thrust_port = "PSH P", thrust_stbd = "PSH S",
}
local SHORT_RCS = {
  motor = { bow_port = "RCS BP", bow_stbd = "RCS BS", stern_port = "RCS SP", stern_stbd = "RCS SS" },
  rsc = { bow_port = "BOW P", bow_stbd = "BOW S", stern_port = "STN P", stern_stbd = "STN S" },
}

local cache = setmetatable({}, { __mode = "k" })

function M.of(cfg)
  local acts = cfg.actuators
  local hit = cache[acts]
  if hit then return hit end
  local lift = acts.lift and { "lift" } or LIFT4
  local thrust = acts.thrust and { "thrust" } or THRUST2
  local order = {}
  local function add(ids)
    for _, id in ipairs(ids) do order[#order + 1] = id end
  end
  add(lift)
  if cfg.driver == "rsc" then
    add(thrust)
    add(RCS)
  else
    add(RCS)
    add(thrust)
  end
  local lay = {
    order = order,
    groups = { lift = lift, rcs = RCS, thrust = thrust },
    group_of = {},
    cap = { lift = acts[lift[1]].cap, rcs = acts.bow_port.cap, thrust = acts[thrust[1]].cap },
    short = {},
    independent_lift = #lift == 4, -- held attitude, banked turns and rocket attacks need it
  }
  for group, ids in pairs(lay.groups) do
    for _, id in ipairs(ids) do lay.group_of[id] = group end
  end
  local rcs_short = SHORT_RCS[cfg.driver] or SHORT_RCS.motor
  for _, id in ipairs(order) do lay.short[id] = SHORT[id] or rcs_short[id] end
  cache[acts] = lay
  return lay
end

return M
