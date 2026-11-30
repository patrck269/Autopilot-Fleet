-- Atomic saves (ap2/store.lua) against a fake fs and textutils.
-- Run from the repo root: lua tests/test_store.lua
package.path = "./?.lua;" .. package.path
local A = require("tests.assert")

local files = {}
local fail = {} -- fs function name -> true: that call raises
_G.fs = {
  exists = function(path) return files[path] ~= nil end,
  open = function(path, mode)
    if fail.open then error("disk full", 0) end
    if mode == "r" then
      local text = files[path]
      if text == nil then return nil end
      return { readAll = function() return text end, close = function() end }
    end
    local buf = {}
    return {
      write = function(t) buf[#buf + 1] = t end,
      close = function() files[path] = table.concat(buf) end,
    }
  end,
  delete = function(path) files[path] = nil end,
  move = function(from, to)
    if fail.move then error("move failed", 0) end
    assert(files[to] == nil, "CC fs.move refuses an existing destination")
    files[to], files[from] = files[from], nil
  end,
}

local function serialize(v)
  if type(v) == "table" then
    local parts = {}
    for k, x in pairs(v) do parts[#parts + 1] = "[" .. serialize(k) .. "]=" .. serialize(x) end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return type(v) == "string" and string.format("%q", v) or tostring(v)
end
_G.textutils = {
  serialize = serialize,
  unserialize = function(text)
    local fn = load("return " .. text)
    if not fn then return nil end
    local ok, v = pcall(fn)
    return ok and v or nil
  end,
}

local store = require("ap2.store")
local P = "/cal.dat"

-- Round trip, no .tmp left behind.
A.eq(store.save(P, { k = 1.5, name = "a" }), true, "save works")
A.eq(files[P .. ".tmp"], nil, "no .tmp left after a save")
local v = store.load(P)
A.eq(v.k, 1.5, "load returns the saved number")
A.eq(v.name, "a", "load returns the saved string")
A.eq(store.save(P, { k = 2 }), true, "a second save replaces the file")
A.eq(store.load(P).k, 2, "load returns the second save")

-- Main file cut short by a crash, the .tmp complete: the .tmp is used.
files[P] = "{[\"k\"]=3"
files[P .. ".tmp"] = serialize({ k = 4 })
A.eq(store.load(P).k, 4, "a truncated file falls back to the .tmp")
files[P] = nil
A.eq(store.load(P).k, 4, "a missing file falls back to the .tmp")
files[P .. ".tmp"] = nil
A.eq(store.load(P), nil, "nothing saved loads as nil")

-- The move fails after the old file was deleted: save reports it and the new
-- value is still found in the .tmp.
store.save(P, { k = 5 })
fail.move = true
A.eq(store.save(P, { k = 6 }), false, "save returns false when the move fails")
fail.move = nil
A.eq(store.load(P).k, 6, "load finds the new value in the .tmp")

-- Writing the .tmp fails: save reports it and the previous file is kept.
store.save(P, { k = 7 })
fail.open = true
A.eq(store.save(P, { k = 8 }), false, "save returns false when the .tmp cannot be written")
fail.open = nil
A.eq(store.load(P).k, 7, "load still returns the previous value")

print("ALL STORE CHECKS PASSED")
