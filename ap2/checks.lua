-- Start-up checks: every modem and peripheral the autopilot depends on.
-- Each function returns errors (fatal: the program will not fly or connect)
-- and warnings (shown, but the program runs).
local M = {}

local TYPES = {
  rsc = "Create_RotationSpeedController",
  speedometer = "Create_Speedometer",
  stressometer = "Create_Stressometer",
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

local function device(P, list, label, name, wanted)
  if not P.isPresent(name) then
    list[#list + 1] = "Missing " .. label .. " (" .. name .. ")"
  elseif not has_type(P, name, wanted) then
    list[#list + 1] = label .. " (" .. name .. ") is a " .. tostring(P.getType(name)) .. ", expected " .. wanted
  end
end

-- Is controller id present and a rotation speed controller?
function M.motor_ok(cfg, P, id)
  local name = cfg.controllers[id].name
  return P.isPresent(name) and has_type(P, name, TYPES.rsc)
end

-- env = { peripheral = P, ship = ship API or nil, aero = aero API or nil }
function M.flight(cfg, env, role)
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
    errors[#errors + 1] = "No wired modem: the controllers and gauges are reached over a wired modem"
  end
  if role == "flight" and #modems.wired + #modems.wireless == 0 then
    errors[#errors + 1] = "No modem for the command center link (wired or wireless)"
  end
  -- The program flies with the controllers that are there; a missing one is
  -- reported by the bank (MISSING / LOST alerts).
  local ids = { "thrust", "lift", "bow_port", "bow_stbd", "stern_port", "stern_stbd" }
  for _, id in ipairs(ids) do
    local c = cfg.controllers[id]
    if P.isPresent(c.name) and not M.motor_ok(cfg, P, id) then
      warnings[#warnings + 1] = c.label .. " (" .. c.name .. ") is a " .. tostring(P.getType(c.name)) .. ", expected " .. TYPES.rsc
    end
  end
  -- Without the gauges the flight loop reports ENGINE GAUGE READ FAILED.
  device(P, warnings, "Speedometer (main engine speed)", cfg.speedometer, TYPES.speedometer)
  device(P, warnings, "Stressometer (main engine stress)", cfg.stressometer, TYPES.stressometer)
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

-- A monitor's size in blocks, from its size in characters at its text
-- scale (CC:Tweaked's ServerMonitor: a 0.3125-block border, characters 6/64
-- by 9/64 of a block at scale 1). nil if the monitor does not answer.
function M.monitor_blocks(m)
  local ok, w, h = pcall(m.getSize)
  local ok2, scale = pcall(m.getTextScale)
  if not (ok and ok2 and w and h and scale) then return nil end
  local border = 2 * (2 + 0.5) / 16
  return math.floor(w * 6 * scale / 64 + border + 0.5), math.floor(h * 9 * scale / 64 + border + 0.5)
end

-- Returns errors, warnings, list of monitor names to use.
function M.command(cfg, env, role)
  local P = env.peripheral
  local errors, warnings = {}, {}
  local modems = M.modems(P)
  if role == "command" and #modems.wired + #modems.wireless == 0 then
    errors[#errors + 1] = "No modem for the flight computer link (wired or wireless)"
  end
  local names = {}
  local wanted = cfg.monitors or {}
  if #wanted == 0 then
    local min = cfg.monitor_min_blocks
    local small = {}
    for _, name in ipairs(P.getNames()) do
      if has_type(P, name, "monitor") then
        local bw, bh
        if min then bw, bh = M.monitor_blocks(P.wrap(name)) end
        if min and not (bw and bw >= min[1] and bh >= min[2]) then
          small[#small + 1] = name .. (bw and (" " .. bw .. "x" .. bh) or "")
        else
          names[#names + 1] = name
        end
      end
    end
    table.sort(names)
    if #small > 0 then
      table.sort(small)
      warnings[#warnings + 1] = "Not MFDs (under " .. min[1] .. "x" .. min[2] .. " blocks): " .. table.concat(small, ", ")
    end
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
