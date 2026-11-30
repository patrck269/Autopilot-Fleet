-- First-boot save migration (ap/migrate.lua) against a fake fs. Run from
-- the repo root: lua tests/test_migrate.lua
package.path = "./?.lua;" .. package.path
local A = dofile("tests/assert.lua")
local migrate = require("ap.migrate")

-- textutils stand-in: a Lua table literal is enough for these tables.
local function serialize(v)
  if type(v) == "table" then
    local parts = {}
    for k, x in pairs(v) do
      local key = type(k) == "number" and ("[" .. k .. "]") or ("[" .. string.format("%q", k) .. "]")
      parts[#parts + 1] = key .. "=" .. serialize(x)
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return type(v) == "string" and string.format("%q", v) or tostring(v)
end
local ser = {
  serialize = serialize,
  unserialize = function(text) return load("return " .. text, "save", "t", {})() end,
}

local function fakefs(files)
  local fs = { files = files }
  function fs.exists(p) return files[p] ~= nil end
  function fs.copy(a, b)
    assert(files[b] == nil, "copy over an existing file")
    files[b] = files[a]
  end
  function fs.open(p, mode)
    if mode == "r" then
      if files[p] == nil then return nil end
      return { readAll = function() return files[p] end, close = function() end }
    end
    local buf = {}
    return { write = function(t) buf[#buf + 1] = t end, close = function() files[p] = table.concat(buf) end }
  end
  return fs
end

-- 3.0 saves are copied to the new names; old files stay.
do
  local files = { ["/ap3_cal.dat"] = "CAL3", ["/ap3_mfd.dat"] = "MFD3", ["/ap3_nav.dat"] = "NAV3", ["/ap3_rcs.off"] = "OFF3" }
  migrate.run(fakefs(files), ser)
  A.eq(files["/ap_cal.dat"], "CAL3", "cal copied")
  A.eq(files["/ap_mfd.dat"], "MFD3", "mfd copied")
  A.eq(files["/ap_nav.dat"], "NAV3", "nav copied")
  A.eq(files["/ap_rcs.off"], "OFF3", "rcs.off copied")
  A.eq(files["/ap3_cal.dat"], "CAL3", "old cal left in place")
end

-- 2.0 saves likewise.
do
  local files = { ["/ap2_cal.dat"] = "CAL2", ["/ap2_nav.dat"] = "NAV2" }
  migrate.run(fakefs(files), ser)
  A.eq(files["/ap_cal.dat"], "CAL2", "2.0 cal copied")
  A.eq(files["/ap_nav.dat"], "NAV2", "2.0 nav copied")
  A.eq(files["/ap_mfd.dat"], nil, "nothing invented")
  A.eq(files["/ap2_cal.dat"], "CAL2", "old 2.0 cal left in place")
end

-- 3.0 wins over 2.0 when both are there.
do
  local files = { ["/ap3_cal.dat"] = "CAL3", ["/ap2_cal.dat"] = "CAL2" }
  migrate.run(fakefs(files), ser)
  A.eq(files["/ap_cal.dat"], "CAL3", "3.0 cal preferred")
end

-- A new file already present is untouched.
do
  local files = { ["/ap_cal.dat"] = "NEW", ["/ap3_cal.dat"] = "CAL3", ["/ap_bombs.dat"] = "NEWB",
    ["/ap3_bombs.dat"] = serialize({ used = { 25 }, size = 3 }) }
  migrate.run(fakefs(files), ser)
  A.eq(files["/ap_cal.dat"], "NEW", "existing cal untouched")
  A.eq(files["/ap_bombs.dat"], "NEWB", "existing bombs untouched")
end

-- 3.0 used bombs (relay numbers) become slot keys (relay names).
do
  local files = { ["/ap3_bombs.dat"] = serialize({ used = { 25, 47 }, size = "all" }) }
  migrate.run(fakefs(files), ser)
  local got = ser.unserialize(files["/ap_bombs.dat"])
  A.eq(#got.used, 2, "two used bombs")
  A.eq(got.used[1], "redstone_relay_25", "first key")
  A.eq(got.used[2], "redstone_relay_47", "second key")
  A.eq(got.size, "all", "salvo size kept")
  A.eq(files["/ap3_bombs.dat"] ~= nil, true, "old bombs file left in place")
end

-- Recorder, crash and host files are not carried over.
do
  local files = { ["/ap3_rec.csv"] = "x", ["/ap3_crash.log"] = "y", ["/ap3_host.log"] = "z" }
  migrate.run(fakefs(files), ser)
  A.eq(files["/ap_rec.csv"], nil, "recorder not migrated")
  A.eq(files["/ap_crash.log"], nil, "crash log not migrated")
  A.eq(files["/ap_host.log"], nil, "host log not migrated")
end

-- A damaged bombs file is skipped, the rest still migrates.
do
  local files = { ["/ap3_bombs.dat"] = "{{{", ["/ap3_cal.dat"] = "CAL3" }
  migrate.run(fakefs(files), ser)
  A.eq(files["/ap_bombs.dat"], nil, "damaged bombs file skipped")
  A.eq(files["/ap_cal.dat"], "CAL3", "cal still copied")
end

print("ALL MIGRATE CHECKS PASSED")
