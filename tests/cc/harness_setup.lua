-- Runs inside CraftOS-PC (see tests/cc/run.py, scenario "setup"). No ship
-- profile is staged: the harness installs ten unlabelled fake electric
-- motors (driven by tests/world.lua), 47 relays, a wired modem and four
-- monitors, runs the real /ap/setup.lua wizard with scripted answers (a
-- stub read() that answers what the terminal asks; "which prop turned?" is
-- answered from the prop the world sees spinning), checks the draft
-- /ap_ship.lua, then boots the real /ap_start.lua on it and looks for the
-- PFD and the draft warning on SYS. Writes /report.txt and shuts down.
package.path = "/?.lua;/?/init.lua;" .. package.path

local SHIP = "Test-Draft"
-- Device -> flight control, as in tests/ships/bomber.lua.
local MAP = {
  electric_motor_7 = "lift_bow_port", electric_motor_2 = "lift_bow_stbd",
  electric_motor_5 = "lift_stern_port", electric_motor_3 = "lift_stern_stbd",
  electric_motor_6 = "bow_port", electric_motor_1 = "bow_stbd",
  electric_motor_4 = "stern_port", electric_motor_0 = "stern_stbd",
  electric_motor_8 = "thrust_port", electric_motor_9 = "thrust_stbd",
}
local CAP = { lift = 5500, rcs = 15000, thrust = 10000 }
local function group(id)
  return id:match("^lift") and "lift" or id:match("^thrust") and "thrust" or "rcs"
end

local report = {}
local failures = 0
local function check(cond, label, detail)
  if not cond then failures = failures + 1 end
  report[#report + 1] = (cond and "ok    " or "FAIL  ") .. label .. (detail and ("  (" .. tostring(detail) .. ")") or "")
end

local defaults = require("ap.defaults")
local W = dofile("/tests/world.lua")
local mfd = require("ap.mfd")
local motors = {}
for name, id in pairs(MAP) do motors[id] = { name = name, cap = CAP[group(id)] } end
local w = W.new(motors, { hover_rpm_sea = 900 }, defaults.gravity)
_G.ship = w.ship
_G.aero = w.aero

-- Fake monitor: records text written by blit/write.
local monitors = {}
local function fake_monitor(name, mw, mh)
  local m = { rows = {}, x = 1, y = 1 }
  local function blank()
    for y = 1, mh do m.rows[y] = string.rep(" ", mw) end
  end
  blank()
  local function put(text)
    local row = m.rows[m.y]
    if not row then return end
    local before = row:sub(1, m.x - 1)
    local after = row:sub(m.x + #text)
    m.rows[m.y] = (before .. text .. after):sub(1, mw)
    m.x = m.x + #text
  end
  m.obj = {
    setTextScale = function() end, getTextScale = function() return 0.5 end,
    getSize = function() return mw, mh end,
    setBackgroundColor = function() end, setTextColor = function() end,
    setBackgroundColour = function() end, setTextColour = function() end,
    clear = blank, setCursorBlink = function() end,
    setCursorPos = function(x, y) m.x, m.y = x, y end,
    getCursorPos = function() return m.x, m.y end,
    write = function(t) put(tostring(t)) end,
    blit = function(t) put(t) end,
    isColor = function() return true end, isColour = function() return true end,
  }
  m.w, m.h = mw, mh
  monitors[name] = m
end
fake_monitor("monitor_4", 57, 24)
fake_monitor("monitor_5", 57, 24)
fake_monitor("monitor_6", 36, 24)
fake_monitor("monitor_7", 36, 24)
local MONITORS = { "monitor_4", "monitor_5", "monitor_6", "monitor_7" }

local function screen(name)
  return table.concat(monitors[name].rows, "\n")
end
-- The content area of a monitor as one line (wrapped text joined again).
local function content(name)
  local m = monitors[name]
  local a = mfd.layout(m.w, m.h).content
  local parts = {}
  for y = a.y, a.y + a.h - 1 do
    local t = (m.rows[y] or ""):sub(a.x, a.x + a.w - 1):match("^%s*(.-)%s*$")
    if t ~= "" then parts[#parts + 1] = t end
  end
  return table.concat(parts, " ")
end

-- Every speed each motor was given: spins[name] = { v, ... }
local spins = {}
local fake = {}
for name, id in pairs(MAP) do
  spins[name] = {}
  local dev = w.devices[id]
  fake[name] = { "electric_motor", {
    setSpeed = function(v)
      table.insert(spins[name], v)
      return dev.setSpeed(v)
    end,
    getSpeed = dev.getSpeed,
  } }
end
for id = 13, 59 do
  fake["redstone_relay_" .. id] = { "redstone_relay", { setOutput = function() end } }
end
local opened = {}
fake.back = { "modem", {
  isWireless = function() return false end,
  open = function(ch) opened[ch] = true end,
  close = function(ch) opened[ch] = nil end,
  isOpen = function(ch) return opened[ch] == true end,
  closeAll = function() opened = {} end,
  transmit = function() end,
  getNamesRemote = function() return {} end,
} }
for name, m in pairs(monitors) do fake[name] = { "monitor", m.obj } end

peripheral.getNames = function()
  local list = {}
  for name in pairs(fake) do list[#list + 1] = name end
  table.sort(list)
  return list
end
peripheral.isPresent = function(name) return fake[name] ~= nil end
peripheral.getType = function(name) return fake[name] and fake[name][1] end
peripheral.hasType = function(name, t)
  if not fake[name] then return nil end
  return fake[name][1] == t
end
peripheral.wrap = function(name) return fake[name] and fake[name][2] end
peripheral.call = function(name, method, ...)
  if not fake[name] then error("No peripheral attached: " .. tostring(name)) end
  local f = fake[name][2][method]
  if not f then error("fake " .. name .. " has no method " .. tostring(method)) end
  return f(...)
end

-- The terminal goes to a window so the harness can read what is asked.
local tw, th = term.getSize()
local twin = window.create(term.current(), 1, 1, tw, th)
term.redirect(twin)
local function tline(y)
  return ((twin.getLine(y)) or ""):match("^%s*(.-)%s*$")
end

-- Scripted answers, chosen by the nearest question above the cursor.
local spun_while_asked = {}
local function walk_answer(from, to)
  local id
  for i, v in pairs(w.cmd) do
    if v == 15 then
      if id then return "?" end -- two props turning at once: wrong
      id = i
    end
  end
  if not id then return "?" end
  spun_while_asked[id] = true
  for y = from, to do
    local n, which = tline(y):match("^(%d+) = ([%w_]+)$")
    if which == id then return n end
  end
  return "?"
end
-- Answers given in turn to a question asked more than once.
local function queue(list)
  local i = 0
  return function()
    i = i + 1
    return list[i] or "?"
  end
end
-- The first flare answer reuses a slot relay: it must be refused with the
-- reason and asked again.
local flare_refusal
local flare_answers = queue({ "redstone_relay_13", "redstone_relay_50" })
local function flare_answer(y, cy)
  local a = flare_answers()
  if a == "redstone_relay_50" then
    for k = cy - 1, math.max(1, cy - 3), -1 do
      if tline(k):find("redstone_relay_13 is already used", 1, true) then flare_refusal = tline(k) end
    end
  end
  return a
end
-- Patterns are matched against the trimmed screen text, so no trailing
-- spaces; the more specific of two overlapping patterns comes first.
local ANSWERS = {
  { "on the ground", "y" },
  { "Driver (motor/rsc)", "motor" },
  { "Role of this computer", "both" },
  { "Lift props", "4" },
  { "Rear thrusters", "2" },
  { "which prop turned", walk_answer },
  { "Cap RPM", "" },
  { "Use engine gauges", "n" },
  { "Bomb bays (0-4):", "1" },
  { "Name:", queue({ "MAIN", "L" }) },
  { "Door relays (names, comma separated; empty = none):", "redstone_relay_59" },
  { "Signal that opens redstone_relay_59 (on/off):", "off" },
  { "Rows along the hull:", "2" },
  { "Columns across:", "2" },
  { "Relays for row 1 col 1 (comma separated; empty = no bomb here):", "redstone_relay_13" },
  { "Relays for row", "same+1" },
  { "Nuclear slots (r,c r,c ...; empty = none):", "2,2" },
  { "Origin X Y Z of row 1 col 1 (F3 Targeted Block; empty = skip):", "10 64 -3" },
  { "Flare relays (comma separated; empty = none):", flare_answer },
  { "Rocket pods (0-8):", "1" },
  { "Relay:", "redstone_relay_51" },
  { "Yaw (deg to starboard of the bow):", "0" },
  { "Pitch (deg above the deck):", "0" },
  { "Kind (spear, peeler or cannon; empty = spear):", "peeler" },
  { "Anchor relay (Eureka anchor; empty = none):", "redstone_relay_52" },
}
local asked, unknown = 0, nil
local function stub_read()
  asked = asked + 1
  if asked > 80 then error("the wizard asked more than 80 questions", 0) end
  local _, cy = twin.getCursorPos()
  local text = ""
  for y = cy, 1, -1 do
    text = tline(y) .. (text == "" and "" or " ") .. text
    for _, a in ipairs(ANSWERS) do
      if text:find(a[1], 1, true) then
        local answer = a[2]
        if type(answer) == "function" then answer = answer(y, cy) end
        print(answer)
        return answer
      end
    end
  end
  unknown = tline(cy)
  error("unexpected question: " .. unknown, 0)
end

local function setup_part()
  local real_read = _G.read
  _G.read = stub_read
  local ok, err = pcall(shell.run, "/ap/setup.lua", SHIP)
  _G.read = real_read
  check(ok, "setup wizard ran", err)
  check(unknown == nil, "every question was expected", unknown)

  for name, id in pairs(MAP) do
    local s = spins[name]
    check(#s == 2 and s[1] == 15 and s[2] == 0 and spun_while_asked[id],
      name .. " turned at 15 RPM while asked, then stopped", table.concat(s, ","))
  end

  check(fs.exists("/ap_ship.lua"), "/ap_ship.lua written")
  if not fs.exists("/ap_ship.lua") then return false end
  local h = fs.open("/ap_ship.lua", "r")
  local text = h.readAll()
  h.close()
  check(text:find("\n  draft = true,", 1, true) ~= nil, "profile is marked draft = true")
  check(text:find('computers = { [5] = "both" },', 1, true) ~= nil, "computers on one line with this computer as both")
  local ok2, cfg = pcall(require, "ap.config")
  package.loaded["ap.config"] = nil
  check(ok2 and type(cfg) == "table", "draft builds through ap.config", not ok2 and cfg or nil)
  if not (ok2 and type(cfg) == "table") then return false end
  check(cfg.ship == SHIP and cfg.draft == true and cfg.role == "both" and cfg.driver == "motor"
    and cfg.preset == "motor10", "config: ship, draft, role both, motor driver and preset")
  local right = true
  for name, id in pairs(MAP) do
    local a = cfg.actuators[id]
    if not (a and a.name == name and a.cap == CAP[group(id)]) then right = false end
  end
  check(right, "every flight control has its device and default cap")
  check(cfg.actuators.lift_bow_port.label == "E7 LIFT BOW PORT" and cfg.actuators.thrust_stbd.label == "S9 PUSH STBD"
    and cfg.actuators.stern_stbd.label == "R0 STRN STBD", "labels in the usual style")
  check(cfg.gauges == nil, "no gauges")
  check(flare_refusal ~= nil, "a relay used twice is refused with the reason and asked again")

  -- Weapons, as written in the profile.
  local p = dofile("/ap_ship.lua")
  local bay = p.bays and p.bays[1]
  check(type(p.bays) == "table" and #p.bays == 1 and bay.name == "MAIN", "one bomb bay MAIN")
  if bay then
    local d = bay.doors and bay.doors[1]
    check(#bay.doors == 1 and d.relay == "redstone_relay_59" and d.open_signal == false,
      "one door relay, opened by signal off")
    local want = {
      { "redstone_relay_13", 0, 0 }, { "redstone_relay_14", 1, 0 },
      { "redstone_relay_15", 0, 1 }, { "redstone_relay_16", 1, 1, "nuke" },
    }
    local slots_ok = #bay.slots == 4
    for i, s in ipairs(want) do
      local got = bay.slots[i]
      if not (got and #got.relays == 1 and got.relays[1] == s[1] and got.x == s[2] and got.y == s[3]
        and got.kind == s[4]) then slots_ok = false end
    end
    check(slots_ok, "four slots in row-major order from 'same+1', the last one nuclear",
      textutils.serialize(bay.slots, { compact = true }))
    local o = bay.origin
    check(o and o.x == 10 and o.y == 64 and o.z == -3, "bay origin 10 64 -3")
  end
  check(type(p.flares) == "table" and #p.flares == 1 and p.flares[1] == "redstone_relay_50", "one flare relay")
  local pod = p.pods and p.pods[1]
  check(type(p.pods) == "table" and #p.pods == 1 and pod.name == "L" and pod.relay == "redstone_relay_51"
    and pod.yaw == 0 and pod.pitch == 0 and pod.kind == "armor_peeler", "one rocket pod L, an Armor Peeler pod")
  check(type(p.anchor) == "table" and p.anchor.relay == "redstone_relay_52", "anchor on redstone_relay_52")
  check(#cfg.bays == 1 and #cfg.flares == 1 and #cfg.pods == 1 and cfg.anchor and cfg.anchor.relay == "redstone_relay_52",
    "config carries the bay, flare, pod and anchor")
  return true
end

-- In game os.clock() counts server ticks; here the world steps once per
-- 0.05 s of os.clock (see harness_motor.lua).
local steps, start_clock = 0, os.clock()
local function physics()
  while true do
    sleep(0.05)
    local due = math.floor((os.clock() - start_clock) / 0.05)
    while steps < due do
      w.step(0.05)
      steps = steps + 1
    end
  end
end

local function press(name, pos)
  local m = monitors[name]
  local r = mfd.layout(m.w, m.h).osb[pos]
  os.queueEvent("monitor_touch", name, r.x + math.floor(r.w / 2), r.y + math.floor(r.h / 2))
  sleep(0.3)
end

local DRAFT = "SHIP PROFILE IS A DRAFT: run fleet.py adopt " .. SHIP
local function boot_script()
  sleep(3)
  local pfd
  for _, name in ipairs(MONITORS) do
    if screen(name):find("PITCH ", 1, true) then pfd = name end
  end
  check(pfd ~= nil, "the flight program boots on the draft and shows the PFD")
  -- SYS is one of the three formats (B2..B4, labelled with the page id) of
  -- some MFD; pressing an unlit format button shows it.
  local sys
  for _, name in ipairs(MONITORS) do
    if not sys and screen(name):find("SYSTEM", 1, true) then sys = name end
  end
  for _, name in ipairs(MONITORS) do
    local m = monitors[name]
    for _, b in ipairs({ "B2", "B3", "B4" }) do
      local r = mfd.layout(m.w, m.h).osb[b]
      local label = ""
      for y = r.y, r.y + r.h - 1 do label = label .. m.rows[y]:sub(r.x, r.x + r.w - 1) end
      if not sys and label:find("SYS", 1, true) then
        press(name, b)
        if screen(name):find("SYSTEM", 1, true) then sys = name end
      end
    end
  end
  check(sys ~= nil, "an MFD shows SYS")
  if sys then
    sleep(1)
    check(content(sys):find(DRAFT, 1, true) ~= nil, "SYS shows the draft warning", content(sys))
  end
  report[#report + 1] = "---- monitors"
  for _, name in ipairs(MONITORS) do
    report[#report + 1] = "[" .. name .. "]"
    report[#report + 1] = screen(name)
  end
end

local ok, err = pcall(function()
  if setup_part() then
    parallel.waitForAny(physics, function()
      shell.run("/ap_start.lua")
      local rows = {}
      for y = 1, th do rows[#rows + 1] = tline(y) end
      check(false, "the flight program kept running", (table.concat(rows, " | "):gsub("[\128-\255]", "?")))
    end, boot_script)
  end
end)
if not ok then
  failures = failures + 1
  report[#report + 1] = "FAIL  harness error: " .. tostring(err)
end
report[#report + 1] = failures == 0 and "ALL CC CHECKS PASSED" or (failures .. " CC CHECK(S) FAILED")
local h = fs.open("/report.txt", "w")
h.write(table.concat(report, "\n"))
h.close()
os.shutdown()
