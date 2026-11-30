-- MFD format slots: every display keeps three different formats and every
-- page is shown on at most one display, whatever is pressed or loaded.
-- Run from the repo root: lua tests/test_mfd.lua
package.path = "./?.lua;" .. package.path
colors = setmetatable({}, { __index = function() return 1 end })
local mfd = require("ap.mfd")
local DEFAULTS = dofile("tests/cfg.lua")("bomber").mfd_defaults

local IDS = { "PFD", "AP", "HSI", "NAV", "DOCK", "ENG", "BOMB", "CAL", "SYS", "UFC" }
local pages = {}
for _, id in ipairs(IDS) do pages[#pages + 1] = { id = id, title = id, draw = function() end } end
local function displays(n)
  local list = {}
  for i = 1, n do list[i] = { name = "monitor_" .. i, w = 57, h = 24, mon = {} } end
  return list
end

local failures = 0
local function check(m, label)
  local shown = {}
  for _, d in ipairs(m.displays) do
    local s = d.slots
    if s[1] == s[2] or s[1] == s[3] or s[2] == s[3] then
      failures = failures + 1
      print(string.format("FAIL  %s: %s holds %s/%s/%s", label, d.name, s[1], s[2], s[3]))
    end
    local id = m:shown(d)
    if shown[id] then
      failures = failures + 1
      print(string.format("FAIL  %s: %s shown on %s and %s", label, id, shown[id], d.name))
    end
    shown[id] = d.name
  end
end

-- Every page picked from the menu on every display, then every format
-- button, on four- and six-display cockpits.
for _, n in ipairs({ 4, 6 }) do
  local m = mfd.new(displays(n), pages, nil, DEFAULTS)
  check(m, n .. " displays at start")
  for _, d in ipairs(m.displays) do
    for _, id in ipairs(IDS) do
      m:show(d, id)
      check(m, n .. " displays, " .. id .. " from the menu on " .. d.name)
    end
    for k = 1, 3 do
      m:select(d, k)
      check(m, n .. " displays, format " .. k .. " on " .. d.name)
    end
    m:swap(d)
    check(m, n .. " displays, SWAP on " .. d.name)
  end
end

-- A layout saved by the old menu, with repeated formats, loads clean and
-- keeps the pages that were on screen.
local saved = {
  monitor_1 = { slots = { "HSI", "HSI", "CAL" }, sel = 2 },
  monitor_2 = { slots = { "UFC", "UFC", "UFC" }, sel = 2 },
  monitor_3 = { slots = { "SYS", "ENG", "ENG" }, sel = 2 },
}
local m = mfd.new(displays(3), pages, saved, DEFAULTS)
check(m, "saved layout with repeats")
local was = { "HSI", "UFC", "ENG" }
for i, d in ipairs(m.displays) do
  if m:shown(d) ~= was[i] then
    failures = failures + 1
    print("FAIL  saved layout: " .. d.name .. " shows " .. m:shown(d) .. ", was " .. was[i])
  end
end

-- monitor_min_blocks: monitors are measured in blocks from their size in
-- characters at their own text scale (CC:Tweaked's sizes), and with an empty
-- monitors list only those at least that big become MFDs.
do
  local checks = require("ap.checks")
  local MONS = { -- name = { chars wide, chars high, text scale, blocks wide, blocks high }
    left = { 7, 5, 1, 1, 1 }, monitor_1 = { 36, 24, 0.5, 2, 2 }, monitor_2 = { 36, 10, 0.5, 2, 1 },
    monitor_3 = { 29, 12, 1, 3, 2 }, monitor_4 = { 164, 81, 0.5, 8, 6 }, monitor_5 = { 15, 67, 0.5, 1, 5 },
  }
  local P = {
    getNames = function() local n = {} for k in pairs(MONS) do n[#n + 1] = k end return n end,
    getType = function() return "monitor" end,
    isPresent = function(name) return MONS[name] ~= nil end,
    wrap = function(name)
      local d, cy = MONS[name], 1
      return { getSize = function() return d[1], d[2] end, getTextScale = function() return d[3] end,
        setCursorPos = function(_, y) cy = y end, getCursorPos = function() return 1, cy end }
    end,
  }
  for name, d in pairs(MONS) do
    local bw, bh = checks.monitor_blocks(P.wrap(name))
    if bw ~= d[4] or bh ~= d[5] then
      failures = failures + 1
      print(string.format("FAIL  %s measures %sx%s blocks, is %dx%d", name, tostring(bw), tostring(bh), d[4], d[5]))
    end
  end
  local _, warnings, names = checks.command({ monitors = {}, monitor_min_blocks = { 2, 2 } }, { peripheral = P }, "both")
  local got = table.concat(names, ",")
  if got ~= "monitor_1,monitor_3,monitor_4" then
    failures = failures + 1
    print("FAIL  2x2 and bigger as MFDs: got " .. got)
  end
  local said = table.concat(warnings, " | ")
  if not said:find("left 1x1, monitor_2 2x1, monitor_5 1x5", 1, true) then
    failures = failures + 1
    print("FAIL  the smaller monitors are listed: " .. said)
  end
  _, _, names = checks.command({ monitors = {} }, { peripheral = P }, "both")
  if #names ~= 6 then
    failures = failures + 1
    print("FAIL  without monitor_min_blocks every monitor is an MFD: got " .. #names)
  end
end

print(failures == 0 and "ALL MFD CHECKS PASSED" or (failures .. " MFD CHECK(S) FAILED"))
os.exit(failures == 0 and 0 or 1)
