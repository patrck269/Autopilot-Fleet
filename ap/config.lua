-- Configuration loader. A ship is described by its profile (ships/<name>.lua
-- in the repo, installed on each of its computers as /ap_ship.lua): which
-- hardware family it is (preset), which driver talks to its actuators, the
-- peripheral names, bomb bays, and any tuning that differs from the preset.
-- The flight and command programs read one merged table:
--   ap/defaults.lua <- ap/presets/<preset>.lua <- profile.tuning
-- plus the hardware from the profile (cfg.actuators, cfg.gauges, cfg.bays,
-- ...). Every value is read at program start; reboot after editing.
--
-- On a computer require("ap.config") returns the merged table for
-- /ap_ship.lua. Elsewhere (the desktop tests) it returns this module, whose
-- build(profile, role) does the same merge on a given profile.
local M = {}

-- The fixed actuator vocabulary, by group.
M.IDS = {
  lift = { "lift", "lift_bow_port", "lift_bow_stbd", "lift_stern_port", "lift_stern_stbd" },
  rcs = { "bow_port", "bow_stbd", "stern_port", "stern_stbd" },
  thrust = { "thrust", "thrust_port", "thrust_stbd" },
}
M.LIFT4 = { "lift_bow_port", "lift_bow_stbd", "lift_stern_port", "lift_stern_stbd" }
M.THRUST2 = { "thrust_port", "thrust_stbd" }
M.DRIVERS = { motor = true, rsc = true }
M.ROLES = { flight = true, command = true, both = true }

local GROUP_OF = {}
for group, ids in pairs(M.IDS) do
  for _, id in ipairs(ids) do GROUP_OF[id] = group end
end

local function copy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, x in pairs(v) do out[k] = copy(x) end
  return out
end
M.copy = copy

-- An array (list) is replaced as a whole by a merge; a map is merged key by key.
local function is_list(t)
  return type(t) == "table" and (next(t) == nil or t[1] ~= nil)
end

-- Merge src over dst (in place; src is copied, never shared).
local function merge(dst, src)
  for k, v in pairs(src) do
    if type(v) == "table" and type(dst[k]) == "table" and not is_list(v) and not is_list(dst[k]) then
      merge(dst[k], v)
    else
      dst[k] = copy(v)
    end
  end
  return dst
end
M.merge = merge

local function has_all(set, ids)
  for _, id in ipairs(ids) do
    if not set[id] then return false end
  end
  return true
end

local function count(set)
  local n = 0
  for _ in pairs(set) do n = n + 1 end
  return n
end

-- Check the profile's actuators; raises with the exact message on a problem.
local function validate(profile)
  local acts = profile.actuators
  if type(acts) ~= "table" then error("ship profile: actuators missing", 0) end
  local by_group = { lift = {}, rcs = {}, thrust = {} }
  for id, a in pairs(acts) do
    local group = GROUP_OF[id]
    if not group then error("ship profile: unknown actuator " .. tostring(id), 0) end
    if type(a) ~= "table" or type(a.name) ~= "string" or type(a.cap) ~= "number" or a.cap <= 0 then
      error("ship profile: actuator " .. id .. " needs name and cap", 0)
    end
    by_group[group][id] = a
  end
  local lift = by_group.lift
  if not ((count(lift) == 1 and lift.lift) or (count(lift) == 4 and has_all(lift, M.LIFT4))) then
    error("ship profile: lift needs 1 or 4 actuators", 0)
  end
  local thrust = by_group.thrust
  if not ((count(thrust) == 1 and thrust.thrust) or (count(thrust) == 2 and has_all(thrust, M.THRUST2))) then
    error("ship profile: thrust needs 1 or 2 actuators", 0)
  end
  if count(by_group.rcs) ~= 4 or not has_all(by_group.rcs, M.IDS.rcs) then
    error("ship profile: rcs needs bow_port, bow_stbd, stern_port, stern_stbd", 0)
  end
  for _, group in ipairs({ "lift", "rcs", "thrust" }) do
    local cap
    for _, a in pairs(by_group[group]) do
      if cap and a.cap ~= cap then error("ship profile: " .. group .. " caps differ", 0) end
      cap = a.cap
    end
  end
  if profile.driver == "rsc" and not lift.lift then
    error("ship profile: driver rsc supports one lift controller", 0)
  end
end

function M.no_role(name)
  return "this computer has no role in ship " .. tostring(name) .. ": run install.lua"
end

local function computer_id()
  if os and os.getComputerID then return os.getComputerID() end
  return nil
end

local function read_role(path)
  if not (fs and fs.exists and fs.exists(path)) then return nil end
  local h = fs.open(path, "r")
  if not h then return nil end
  local text = h.readAll() or ""
  h.close()
  return text:match("^%s*(%a+)%s*$")
end

-- profile: the ship profile table. role: this computer's role, or nil to
-- take it from profile.computers (by computer ID), else /ap_role. lenient:
-- no role found leaves cfg.role nil (startup.lua may get it as an argument)
-- instead of raising.
function M.build(profile, role, lenient)
  if type(profile) ~= "table" then error("ship profile: not a table", 0) end
  if type(profile.name) ~= "string" or profile.name == "" then error("ship profile: name missing", 0) end
  if not M.DRIVERS[profile.driver] then error("ship profile: driver must be motor or rsc", 0) end
  validate(profile)
  local defaults = require("ap.defaults")
  local ok, preset = pcall(require, "ap.presets." .. tostring(profile.preset))
  if not ok or type(preset) ~= "table" then error("ship profile: unknown preset " .. tostring(profile.preset), 0) end
  local cfg = merge(merge(copy(defaults), preset), profile.tuning or {})

  cfg.ship = profile.name
  cfg.preset = profile.preset
  cfg.driver = profile.driver
  cfg.draft = profile.draft == true
  cfg.computers = copy(profile.computers or {})
  cfg.actuators = {}
  for id, a in pairs(profile.actuators) do
    cfg.actuators[id] = {
      id = id, group = GROUP_OF[id], name = a.name, cap = a.cap, sign = a.sign or 1,
      label = a.label or (id:upper():gsub("_", " ")),
    }
  end
  cfg.gauges = copy(profile.gauges)
  -- Raises on a malformed bay, flare list, rocket pod or anchor, or a relay
  -- used twice.
  require("ap.bombs").index(profile.bays, { flares = profile.flares, pods = profile.pods, anchor = profile.anchor })
  cfg.bays = copy(profile.bays or {})
  cfg.monitors = copy(profile.monitors or {})
  cfg.monitor_min_blocks = copy(profile.monitor_min_blocks)
  cfg.actuator.downstream = copy(profile.downstream or {})
  cfg.damage = merge(cfg.damage or {}, profile.damage or {})
  cfg.features = merge(cfg.features or {}, profile.features or {})
  cfg.flares = copy(profile.flares or {})
  cfg.pods = copy(profile.pods or {})
  cfg.anchor = copy(profile.anchor)

  if role == nil then
    local id = computer_id()
    role = id ~= nil and cfg.computers[id] or nil
    if role == nil then role = read_role(cfg.role_file) end
  end
  if not M.ROLES[role] then
    if lenient then
      cfg.role = nil
      return cfg
    end
    error(M.no_role(profile.name), 0)
  end
  cfg.role = role
  return cfg
end

-- On a computer: the merged configuration of this computer's ship.
if os and os.getComputerID and fs then
  local path = require("ap.defaults").ship_file
  if not fs.exists(path) then error("no ship profile (" .. path .. "): run install.lua", 0) end
  return M.build(dofile(path), nil, true)
end
return M
