-- New-ship wizard: /ap/setup.lua <ship name>
-- Run by install.lua for a ship that is not in the fleet yet. It finds the
-- flight controls by turning each motor (or rotation speed controller) at
-- 15 RPM and asking which prop turned, asks the caps, the role of this
-- computer and the weapons (bomb bays, flares, rocket pods, all by typed
-- relay names), and writes a draft profile /ap_ship.lua. The draft is
-- adopted into the repo on the host with: fleet.py adopt <name>
--
-- The pieces take an io table ({ read, write, print }) and the peripheral
-- API, so the desktop tests can drive them; require("ap.setup") returns
-- the module without running anything.
local M = {}

M.TYPES = {
  "electric_motor", "Create_RotationSpeedController", "redstone_relay",
  "monitor", "Create_Speedometer", "Create_Stressometer",
}
-- Actuator device type, its RPM setter, preset and default caps per driver.
M.DRIVERS = {
  motor = { type = "electric_motor", set = "setSpeed", preset = "motor10",
    caps = { lift = 5500, rcs = 15000, thrust = 10000 } },
  rsc = { type = "Create_RotationSpeedController", set = "setTargetSpeed", preset = "rsc6",
    caps = { lift = 2750, rcs = 2000, thrust = 1500 } },
}
M.ROLES = { flight = true, command = true, both = true }
M.TEST_RPM = 15
M.LIFT4 = { "lift_bow_port", "lift_bow_stbd", "lift_stern_port", "lift_stern_stbd" }
M.RCS = { "bow_port", "bow_stbd", "stern_port", "stern_stbd" }
M.THRUST2 = { "thrust_port", "thrust_stbd" }

local GROUP = { lift = "lift", thrust = "thrust" }
for _, id in ipairs(M.LIFT4) do GROUP[id] = "lift" end
for _, id in ipairs(M.RCS) do GROUP[id] = "rcs" end
for _, id in ipairs(M.THRUST2) do GROUP[id] = "thrust" end
M.GROUP = GROUP

-- Label text after the device number, in today's style.
local ROLE_TEXT = {
  lift_bow_port = "LIFT BOW PORT", lift_bow_stbd = "LIFT BOW STBD",
  lift_stern_port = "LIFT STRN PORT", lift_stern_stbd = "LIFT STRN STBD",
  bow_port = "BOW PORT", bow_stbd = "BOW STBD", stern_port = "STRN PORT", stern_stbd = "STRN STBD",
  thrust_port = "PUSH PORT", thrust_stbd = "PUSH STBD",
}
local MOTOR_PREFIX = { thrust_port = "L", thrust_stbd = "S", thrust = "P", lift = "E" }

local function trim(s)
  return (s or ""):match("^%s*(.-)%s*$")
end

-- Ask until check(answer) returns a value (not nil); returns that value.
function M.ask(io, prompt, check)
  while true do
    io.write(prompt)
    local answer = io.read()
    if answer == nil then error("input ended", 0) end
    local v = check(trim(answer))
    if v ~= nil then return v end
  end
end

local function yes_no(a)
  a = a:lower()
  if a == "y" or a == "yes" then return true end
  if a == "n" or a == "no" then return false end
  return nil
end

-- Trailing number of a peripheral name ("electric_motor_7" -> 7), or nil.
function M.number(name)
  return tonumber(name:match("_(%d+)$") or name:match("(%d+)$"))
end

-- Device names sorted by trailing number, then name.
function M.sorted(names)
  local list = {}
  for _, n in ipairs(names) do list[#list + 1] = n end
  table.sort(list, function(a, b)
    local na, nb = M.number(a), M.number(b)
    if na and nb and na ~= nb then return na < nb end
    if (na == nil) ~= (nb == nil) then return na ~= nil end
    return a < b
  end)
  return list
end

local function has_type(per, name, t)
  if per.hasType then return per.hasType(name, t) == true end
  return per.getType(name) == t
end

-- Peripheral names per type (M.TYPES), printed as counts.
function M.scan(io, per)
  local found = {}
  for _, t in ipairs(M.TYPES) do found[t] = {} end
  for _, name in ipairs(per.getNames()) do
    for _, t in ipairs(M.TYPES) do
      if has_type(per, name, t) then table.insert(found[t], name) end
    end
  end
  io.print("Found:")
  for _, t in ipairs(M.TYPES) do
    found[t] = M.sorted(found[t])
    io.print(string.format("  %3d %s", #found[t], t))
  end
  return found
end

-- "motor" or "rsc", or nil when there is nothing to drive.
function M.driver(io, found)
  local motors = #found.electric_motor
  local rscs = #found.Create_RotationSpeedController
  if motors == 0 and rscs == 0 then return nil end
  if rscs == 0 then return "motor" end
  if motors == 0 then return "rsc" end
  return M.ask(io, "Driver (motor/rsc): ", function(a) return M.DRIVERS[a] and a or nil end)
end

function M.role(io)
  return M.ask(io, "Role of this computer (flight/command/both): ", function(a) return M.ROLES[a] and a or nil end)
end

-- The actuator ids this ship has, in the order they are offered.
function M.ids(io, driver)
  local ids = {}
  if driver == "rsc" then
    io.print("Driver rsc: one lift (elevation) controller.")
    ids[1] = "lift"
  else
    local n = M.ask(io, "Lift props: 1 or 4 ", function(a) return (a == "1" or a == "4") and tonumber(a) or nil end)
    if n == 1 then ids[1] = "lift" else for _, id in ipairs(M.LIFT4) do ids[#ids + 1] = id end end
  end
  for _, id in ipairs(M.RCS) do ids[#ids + 1] = id end
  local t = M.ask(io, "Rear thrusters: 1 or 2 ", function(a) return (a == "1" or a == "2") and tonumber(a) or nil end)
  if t == 1 then ids[#ids + 1] = "thrust" else for _, id in ipairs(M.THRUST2) do ids[#ids + 1] = id end end
  return ids
end

-- Turn each device at TEST_RPM and ask which prop it is. Returns
-- { [id] = device name }, or nil and the list of ids nobody claimed.
function M.walk(io, per, driver, devices, ids)
  local setter = M.DRIVERS[driver].set
  local function spin(name, rpm)
    local ok, err = pcall(per.call, name, setter, rpm)
    if not ok then io.print("  could not set " .. name .. ": " .. tostring(err)) end
  end
  local left = {}
  for _, id in ipairs(ids) do left[#left + 1] = id end
  local assigned = {}
  for _, name in ipairs(devices) do
    if #left == 0 then break end
    spin(name, M.TEST_RPM)
    io.print(name .. ": which prop turned?")
    for i, id in ipairs(left) do io.print(string.format("%2d = %s", i, id)) end
    io.print(" 0 = not a flight control")
    local ok, choice = pcall(M.ask, io, "> ", function(a)
      local n = tonumber(a)
      if n and n == math.floor(n) and n >= 0 and n <= #left then return n end
      return nil
    end)
    spin(name, 0)
    if not ok then error(choice, 0) end
    if choice > 0 then
      assigned[table.remove(left, choice)] = name
    end
  end
  if #left > 0 then return nil, left end
  return assigned
end

-- Cap per group: { lift =, rcs =, thrust = }.
function M.caps(io, driver)
  local caps = {}
  for _, group in ipairs({ "lift", "rcs", "thrust" }) do
    local default = M.DRIVERS[driver].caps[group]
    caps[group] = M.ask(io, string.format("Cap RPM for %s [%d]: ", group, default), function(a)
      if a == "" then return default end
      local n = tonumber(a)
      if n and n > 0 and n == math.floor(n) then return n end
      return nil
    end)
  end
  return caps
end

function M.label(driver, id, name)
  local n = M.number(name)
  n = n and tostring(n) or ""
  if driver == "rsc" then
    local text = (id == "lift" and "ELEV") or (id == "thrust" and "REAR THR") or ROLE_TEXT[id]
    return "RSC" .. n .. " " .. text
  end
  local prefix = MOTOR_PREFIX[id] or (GROUP[id] == "lift" and "E") or "R"
  local text = (id == "lift" and "LIFT") or (id == "thrust" and "PUSH") or ROLE_TEXT[id]
  return prefix .. n .. " " .. text
end

-- Pick one name from a list: the only one, or asked from a numbered list.
local function pick(io, what, names)
  if #names == 1 then return names[1] end
  io.print(what .. ":")
  for i, n in ipairs(names) do io.print(string.format("%2d = %s", i, n)) end
  local i = M.ask(io, "> ", function(a)
    local n = tonumber(a)
    return n and names[n] and n or nil
  end)
  return names[i]
end

-- { speedometer =, stressometer = } or nil.
function M.gauges(io, driver, found)
  local speedos, stress = found.Create_Speedometer, found.Create_Stressometer
  if #speedos == 0 or #stress == 0 then
    if driver == "rsc" then io.print("No speedometer and stressometer pair found: engine gauges off.") end
    return nil
  end
  if driver == "motor" then
    if not M.ask(io, "Use engine gauges? (y/n) ", yes_no) then return nil end
  end
  return {
    speedometer = pick(io, "Speedometer", speedos),
    stressometer = pick(io, "Stressometer", stress),
  }
end

function M.downstream(io, driver)
  if driver ~= "rsc" then return nil end
  if M.ask(io, "Are the RCS controllers fed through the elevation controller? (y/n) ", yes_no) then
    return { lift = { "bow_port", "bow_stbd", "stern_port", "stern_stbd" } }
  end
  return nil
end

------------------------------------------------------------------ weapons
-- Every weapon relay (and the anchor's) is typed by name; it must be a
-- redstone_relay peripheral and may be used once in the whole ship (door,
-- slot, flare, pod or anchor). relays: { [name] = true } of the scanned
-- relays; used: the names taken so far (filled in as answers are accepted).

local function split_names(a)
  local list = {}
  for part in a:gmatch("[^,]+") do
    local n = trim(part)
    if n ~= "" then list[#list + 1] = n end
  end
  return list
end

-- Check a list of relay names; nil and the reason when one is unusable.
local function check_relays(list, relays, used)
  local here = {}
  for _, n in ipairs(list) do
    if not relays[n] then return nil, n .. " is not a redstone relay on this computer" end
    if used[n] or here[n] then return nil, n .. " is already used" end
    here[n] = true
  end
  return list
end

local function take(list, used)
  for _, n in ipairs(list) do used[n] = true end
  return list
end

-- Ask for a comma separated relay list (empty allowed); re-asks with the
-- reason until every name is usable. parse(a) may turn the answer into the
-- list first (nil, reason to re-ask).
local function ask_relays(io, prompt, relays, used, parse)
  local list = M.ask(io, prompt, function(a)
    local names, why = (parse or split_names)(a)
    if names then names, why = check_relays(names, relays, used) end
    if not names then io.print("  " .. why) end
    return names
  end)
  return take(list, used)
end

local function whole(lo, hi)
  return function(a)
    local n = tonumber(a)
    if n and n == math.floor(n) and n >= lo and n <= hi then return n end
    return nil
  end
end

local function number_in(lo, hi)
  return function(a)
    local n = tonumber(a)
    if n and n == n and n >= lo and n <= hi then return n end
    return nil
  end
end

-- "same+N": the last slot's relays with every trailing number increased by N.
function M.same_plus(answer, previous)
  local n = answer:lower():match("^same%s*%+%s*(%d+)$")
  if not n then return nil end
  if not previous or #previous == 0 then return nil, "there are no relays before this slot to repeat" end
  local out = {}
  for _, name in ipairs(previous) do
    local head, num = name:match("^(.-)(%d+)$")
    if not num then return nil, name .. " has no number to increase" end
    out[#out + 1] = head .. tostring(tonumber(num) + tonumber(n))
  end
  return out
end

-- "r,c r,c ..." -> { [r .. "," .. c] = true }, or nil and the reason.
local function parse_cells(a, rows, cols, filled)
  local cells = {}
  for r, c in a:gmatch("(%-?%d+)%s*,%s*(%-?%d+)") do
    r, c = tonumber(r), tonumber(c)
    if r < 1 or r > rows or c < 1 or c > cols then
      return nil, string.format("%d,%d is outside the %d x %d bay", r, c, rows, cols)
    end
    if not filled[r .. "," .. c] then return nil, string.format("row %d col %d has no bomb", r, c) end
    cells[r .. "," .. c] = true
  end
  local rest = a:gsub("%-?%d+%s*,%s*%-?%d+", ""):gsub("%s", "")
  if rest ~= "" then return nil, "write the slots as row,col pairs separated by spaces" end
  return cells
end

-- One bomb bay. last: { previous slot answer } shared by every bay.
local function ask_bay(io, i, relays, used, names, last)
  io.print("Bomb bay " .. i .. ":")
  local bay = {}
  bay.name = M.ask(io, "Name: ", function(a)
    if a == "" then return nil end
    if names[a:upper()] then io.print("  a bay is already called " .. a); return nil end
    return a
  end)
  names[bay.name:upper()] = true
  bay.doors = {}
  for _, relay in ipairs(ask_relays(io, "Door relays (names, comma separated; empty = none): ", relays, used)) do
    local on = M.ask(io, "Signal that opens " .. relay .. " (on/off): ", function(a)
      a = a:lower()
      if a == "on" then return true end
      if a == "off" then return false end
      return nil
    end)
    bay.doors[#bay.doors + 1] = { relay = relay, open_signal = on }
  end
  local rows = M.ask(io, "Rows along the hull: ", whole(1, 64))
  local cols = M.ask(io, "Columns across: ", whole(1, 64))
  local slots, filled = {}, {}
  for r = 1, rows do
    for c = 1, cols do
      local prompt = string.format("Relays for row %d col %d (comma separated; empty = no bomb here): ", r, c)
      local list = ask_relays(io, prompt, relays, used, function(a)
        local same, why = M.same_plus(a, last.list)
        if same or why then return same, why end
        return split_names(a)
      end)
      if #list > 0 then
        last.list = list
        local slot = { relays = list, x = c - 1, y = r - 1 }
        slots[#slots + 1] = slot
        filled[r .. "," .. c] = slot
      end
    end
  end
  bay.slots = slots
  local nukes = M.ask(io, "Nuclear slots (r,c r,c ...; empty = none): ", function(a)
    local cells, why = parse_cells(a, rows, cols, filled)
    if not cells then io.print("  " .. why) end
    return cells
  end)
  for key in pairs(nukes) do filled[key].kind = "nuke" end
  bay.origin = M.ask(io, "Origin X Y Z of row 1 col 1 (F3 Targeted Block; empty = skip): ", function(a)
    if a == "" then return false end
    local x, y, z = a:match("^(%-?%d+)[%s,]+(%-?%d+)[%s,]+(%-?%d+)$")
    if not x then io.print("  three whole numbers, e.g. 10 64 -3"); return nil end
    return { x = tonumber(x), y = tonumber(y), z = tonumber(z) }
  end) or nil
  return bay
end

-- Bays, flares, rocket pods and the anchor: bays, flares, pods (lists, maybe
-- empty), anchor ({ relay } or nil).
function M.weapons(io, found)
  local relays, used = {}, {}
  for _, n in ipairs(found.redstone_relay) do relays[n] = true end
  local bays, names, last = {}, {}, {}
  for i = 1, M.ask(io, "Bomb bays (0-4): ", whole(0, 4)) do
    bays[i] = ask_bay(io, i, relays, used, names, last)
  end
  local flares = ask_relays(io, "Flare relays (comma separated; empty = none): ", relays, used)
  local pods, pod_names = {}, {}
  for i = 1, M.ask(io, "Rocket pods (0-8): ", whole(0, 8)) do
    io.print("Rocket pod " .. i .. ":")
    local pod = {}
    pod.name = M.ask(io, "Name: ", function(a)
      if a == "" then return nil end
      if pod_names[a] then io.print("  a pod is already called " .. a); return nil end
      return a
    end)
    pod_names[pod.name] = true
    pod.relay = ask_relays(io, "Relay: ", relays, used, function(a)
      local list = split_names(a)
      if #list ~= 1 then return nil, "one relay name" end
      return list
    end)[1]
    pod.yaw = M.ask(io, "Yaw (deg to starboard of the bow): ", number_in(-180, 180))
    pod.pitch = M.ask(io, "Pitch (deg above the deck): ", number_in(-90, 90))
    pod.kind = M.ask(io, "Kind (spear, peeler or cannon; empty = spear): ", function(a)
      if a == "" then return "fire_spear" end
      return require("ap.rockets").KIND_WORDS[a:lower()]
    end)
    pods[i] = pod
  end
  -- A powered Eureka anchor holds the ship: the relay powers it directly.
  local anchor = ask_relays(io, "Anchor relay (Eureka anchor; empty = none): ", relays, used, function(a)
    local list = split_names(a)
    if #list > 1 then return nil, "one relay name, or empty" end
    return list
  end)[1]
  return bays, flares, pods, anchor and { relay = anchor } or nil
end

-- The ids in profile order: lift, RCS, thrust.
local ORDER = { "lift", "lift_bow_port", "lift_bow_stbd", "lift_stern_port", "lift_stern_stbd",
  "bow_port", "bow_stbd", "stern_port", "stern_stbd", "thrust", "thrust_port", "thrust_stbd" }

local function names_list(t)
  local parts = {}
  for _, s in ipairs(t) do parts[#parts + 1] = string.format("%q", s) end
  return "{ " .. table.concat(parts, ", ") .. " }"
end

-- The profile as the text of /ap_ship.lua.
function M.render(p)
  local out = {}
  local function add(s) out[#out + 1] = s end
  add("-- Draft ship profile made by ap/setup.lua. Adopt it on the host:")
  add("--   fleet.py adopt " .. p.name)
  add("return {")
  add(string.format("  name = %q,", p.name))
  add("  draft = true,")
  local cids = {}
  for id, role in pairs(p.computers) do cids[#cids + 1] = string.format("[%d] = %q", id, role) end
  table.sort(cids)
  add("  computers = { " .. table.concat(cids, ", ") .. " },")
  add(string.format("  preset = %q,", p.preset))
  add(string.format("  driver = %q,", p.driver))
  add("  actuators = {")
  for _, id in ipairs(ORDER) do
    local a = p.actuators[id]
    if a then
      add(string.format("    %-15s = { name = %q, cap = %d, sign = %d, label = %q },",
        id, a.name, a.cap, a.sign, a.label))
    end
  end
  add("  },")
  if p.gauges then
    add(string.format("  gauges = { speedometer = %q, stressometer = %q },", p.gauges.speedometer, p.gauges.stressometer))
  else
    add("  gauges = nil,")
  end
  if p.downstream then
    add("  downstream = { lift = " .. names_list(p.downstream.lift) .. " },")
  else
    add("  downstream = nil,")
  end
  add("  monitors = {},")
  add("  monitor_min_blocks = nil,")
  add("  bays = {")
  for _, bay in ipairs(p.bays) do
    add("    {")
    add(string.format("      name = %q,", bay.name))
    local doors = {}
    for _, d in ipairs(bay.doors) do
      doors[#doors + 1] = string.format("{ relay = %q, open_signal = %s }", d.relay, tostring(d.open_signal))
    end
    add("      doors = " .. (#doors > 0 and ("{ " .. table.concat(doors, ", ") .. " }") or "{}") .. ",")
    add("      slots = {")
    for _, s in ipairs(bay.slots) do
      add(string.format("        { relays = %s, x = %d, y = %d%s },", names_list(s.relays), s.x, s.y,
        s.kind and string.format(", kind = %q", s.kind) or ""))
    end
    add("      },")
    if bay.origin then
      add(string.format("      origin = { x = %d, y = %d, z = %d },", bay.origin.x, bay.origin.y, bay.origin.z))
    end
    add("    },")
  end
  add("  },")
  add("  flares = " .. (#p.flares > 0 and names_list(p.flares) or "{}") .. ",")
  add("  pods = {")
  for _, pod in ipairs(p.pods) do
    add(string.format("    { name = %q, relay = %q, yaw = %.15g, pitch = %.15g, kind = %q },", pod.name, pod.relay,
      pod.yaw, pod.pitch, pod.kind))
  end
  add("  },")
  if p.anchor then
    add(string.format("  anchor = { relay = %q },", p.anchor.relay))
  end
  add("  damage = { reallocate = false },")
  add("  tuning = {},")
  add("}")
  return table.concat(out, "\n") .. "\n"
end

-- The whole conversation. Returns the profile table, or nil and the reason.
function M.run(io, per, name, computer_id)
  io.write("Props will turn at 15 RPM one at a time. Is the ship on the ground? (y/n) ")
  local a = io.read()
  if trim(a):lower() ~= "y" then return nil, "Cancelled: nothing written." end
  local found = M.scan(io, per)
  local driver = M.driver(io, found)
  if not driver then return nil, "No electric motors or rotation speed controllers found: nothing written." end
  local role = M.role(io)
  local ids = M.ids(io, driver)
  local assigned, missing = M.walk(io, per, driver, found[M.DRIVERS[driver].type], ids)
  if not assigned then
    return nil, "Not every flight control was found (" .. table.concat(missing, ", ") .. "): nothing written."
  end
  local caps = M.caps(io, driver)
  local actuators = {}
  for id, dev in pairs(assigned) do
    actuators[id] = { name = dev, cap = caps[GROUP[id]], sign = 1, label = M.label(driver, id, dev) }
  end
  local gauges = M.gauges(io, driver, found)
  local downstream = M.downstream(io, driver)
  local bays, flares, pods, anchor = M.weapons(io, found)
  return {
    name = name,
    draft = true,
    computers = { [computer_id] = role },
    preset = M.DRIVERS[driver].preset,
    driver = driver,
    actuators = actuators,
    gauges = gauges,
    downstream = downstream,
    monitors = {},
    bays = bays,
    flares = flares,
    pods = pods,
    anchor = anchor,
    damage = { reallocate = false },
    tuning = {},
  }
end

if (...) == "ap.setup" then return M end

-- Run as a program on a computer.
package.path = "/?.lua;/?/init.lua;" .. package.path
local name = ...
if not name then
  printError("Usage: /ap/setup.lua <ship name>")
  return
end
local ship_file = require("ap.defaults").ship_file
local term_io = { read = function() return read() end, write = write, print = print }
local ok, profile, reason = pcall(M.run, term_io, peripheral, name, os.getComputerID())
if not ok then
  printError("Setup stopped: " .. tostring(profile))
  printError("Nothing was written.")
  return
end
if not profile then
  printError(reason)
  return
end
local h = fs.open(ship_file, "w")
h.write(M.render(profile))
h.close()
-- Load it the way the flight program will.
package.loaded["ap.config"] = nil
local built, cfg = pcall(require, "ap.config")
package.loaded["ap.config"] = nil
if not built or type(cfg) ~= "table" or cfg.ship ~= name then
  printError("The profile does not load: " .. tostring(cfg))
  fs.delete(ship_file)
  printError("Nothing was written.")
  return
end
print("Wrote " .. ship_file .. " (draft).")
print("Run on the host: fleet.py adopt " .. name)
