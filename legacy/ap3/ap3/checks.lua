-- Start-up checks: every modem and peripheral the autopilot depends on.
-- Each function returns errors (fatal: the program will not fly)
-- and warnings (shown, but the program runs).
local actuators = require("ap3.actuators")

local M = {}

local TYPES = {
  motor = "electric_motor",
  relay = "redstone_relay",
}

local function has_type(P, name, wanted)
  if P.hasType then
    local ok, yes = pcall(P.hasType, name, wanted)
    if ok and yes ~= nil then return yes end
  end
  local types = { P.getType(name) }
  for _, t in ipairs(types) do
    if t == wanted then return true end
  end
  return false
end

-- Lists attached modems: { wired = {names}, wireless = {names} }
function M.modems(P)
  local found = { wired = {}, wireless = {} }
  for _, name in ipairs(P.getNames()) do
    if has_type(P, name, "modem") then
      local m = P.wrap(name)
      if m and m.isWireless and m.isWireless() then
        found.wireless[#found.wireless + 1] = name
      else
        found.wired[#found.wired + 1] = name
      end
    end
  end
  return found
end

-- Is motor id (a cfg.motors key) attached and an electric motor?
function M.motor_ok(cfg, P, id)
  local name = cfg.motors[id].name
  return P.isPresent(name) and has_type(P, name, TYPES.motor) or false
end

-- env = { peripheral = P, ship = ship API or nil, aero = aero API or nil }
-- Motors never block flight: the program flies with the ones present (the
-- motor bank reports the missing ones).
function M.flight(cfg, env)
  local P = env.peripheral
  local errors, warnings = {}, {}
  if env.ship == nil then
    errors[#errors + 1] = "No CC:VS ship API: this computer is not on a Valkyrien Skies ship"
  end
  if env.aero == nil then
    warnings[#warnings + 1] = "No CC:VS aero API: hover calibration will not scale with air density"
  end
  local modems = M.modems(P)
  if #modems.wired == 0 then
    errors[#errors + 1] = "No wired modem: the motors and relays are reached over a wired modem"
  end
  for _, id in ipairs(actuators.ORDER) do
    local c = cfg.motors[id]
    if P.isPresent(c.name) and not has_type(P, c.name, TYPES.motor) then
      warnings[#warnings + 1] = c.label .. " (" .. c.name .. ") is a " .. tostring(P.getType(c.name))
        .. ", expected " .. TYPES.motor
    end
  end
  -- The bomb bay never blocks flight: missing relays are warnings.
  local b = cfg.bombs
  local function relay_present(id)
    local name = b.relay_prefix .. id
    return P.isPresent(name) and has_type(P, name, TYPES.relay)
  end
  if not relay_present(b.door_relay) then
    warnings[#warnings + 1] = "Missing bomb door relay " .. b.relay_prefix .. b.door_relay .. ": drops refused"
  end
  local missing = {}
  for id = 13, 58 do
    if not relay_present(id) then missing[#missing + 1] = id end
  end
  if #missing > 0 then
    warnings[#warnings + 1] = "Missing bomb relays: " .. table.concat(missing, ",")
  end
  return errors, warnings
end

-- A monitor touching the computer and also wired to a modem is reached
-- under two names (left and monitor_15, say). Both write to the same
-- screen, so two MFDs on it would draw over each other. Names that share a
-- screen are found by setting the cursor through each name in turn and
-- reading it back through all of them: a shared screen reports the cursor
-- the later name set. Returns the names to use (the first of each screen)
-- and the list of { name, same_as } left out.
local function one_name_per_screen(P, names)
  local mons, tag = {}, 10000
  for i, name in ipairs(names) do
    local m = P.wrap(name)
    if m and m.setCursorPos and m.getCursorPos then
      mons[i] = m
      m.setCursorPos(1, tag + i)
    end
  end
  local first, keep, dropped = {}, {}, {}
  for i, name in ipairs(names) do
    local screen = i
    if mons[i] then
      local _, y = mons[i].getCursorPos()
      if y and y > tag and y <= tag + #names then screen = y - tag end
    end
    if first[screen] then
      dropped[#dropped + 1] = { name, first[screen] }
    else
      first[screen] = name
      keep[#keep + 1] = name
    end
  end
  return keep, dropped
end

-- Returns errors, warnings, list of monitor names to use.
function M.command(cfg, env)
  local P = env.peripheral
  local errors, warnings = {}, {}
  local names = {}
  local wanted = cfg.monitors or {}
  if #wanted == 0 then
    for _, name in ipairs(P.getNames()) do
      if has_type(P, name, "monitor") then names[#names + 1] = name end
    end
    table.sort(names)
  else
    for _, name in ipairs(wanted) do
      if P.isPresent(name) and has_type(P, name, "monitor") then
        names[#names + 1] = name
      else
        warnings[#warnings + 1] = "Missing MFD monitor " .. name
      end
    end
  end
  local dropped
  names, dropped = one_name_per_screen(P, names)
  for _, d in ipairs(dropped) do
    warnings[#warnings + 1] = d[1] .. " is the same monitor as " .. d[2] .. ": one MFD on it"
  end
  for _, name in ipairs(names) do
    local m = P.wrap(name)
    if m and m.isColor and not m.isColor() then
      warnings[#warnings + 1] = name .. " is not an advanced monitor: no touch or colour"
    end
  end
  if #names == 0 then
    warnings[#warnings + 1] = "No MFD monitors found: terminal only"
  end
  return errors, warnings, names
end

return M
