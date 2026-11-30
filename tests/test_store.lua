-- Atomic saves (ap/store.lua) against a fake fs and textutils.
-- Run from the repo root: lua tests/test_store.lua
package.path = "./?.lua;" .. package.path
local A = require("tests.assert")

local files = {}
local fail = {}
_G.fs = {
  exists = function(path) return files[path] ~= nil end,
  open = function(path, mode)
    if fail.open == path then error("No space left", 0) end
    if mode == "r" then
      if files[path] == nil then return nil end
      local text = files[path]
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
    assert(files[to] == nil, "move onto an existing file")
    files[to], files[from] = files[from], nil
  end,
}
-- Values are stored as Lua source; anything that does not parse is nil.
_G.textutils = {
  serialize = function(v) return "return { n = " .. tostring(v.n) .. " }" end,
  unserialize = function(text)
    local f = load(text)
    if not f then return nil end
    local ok, v = pcall(f)
    return ok and v or nil
  end,
}

local store = require("ap.store")
local P = "/cal.dat"

-- Round trip, no .tmp left behind.
A.eq(store.save(P, { n = 1 }), true, "save works")
A.eq(store.load(P).n, 1, "load returns the saved value")
A.eq(files[P .. ".tmp"], nil, "no .tmp left")
A.eq(store.save(P, { n = 2 }), true, "second save replaces the file")
A.eq(store.load(P).n, 2, "second value loaded")

-- A cut-off main file: the .tmp from an interrupted save is used.
files[P] = "return { n ="
files[P .. ".tmp"] = "return { n = 3 }"
A.eq(store.load(P).n, 3, "damaged file falls back to .tmp")
files[P] = nil
A.eq(store.load(P).n, 3, "missing file falls back to .tmp")
files[P .. ".tmp"] = nil
A.eq(store.load(P), nil, "nothing saved: nil")

-- The .tmp cannot be written (disk full): false, the previous file stays.
store.save(P, { n = 4 })
fail.open = P .. ".tmp"
A.eq(store.save(P, { n = 5 }), false, "failed write returns false")
A.eq(store.load(P).n, 4, "previous value kept after a failed write")
fail.open = nil

-- The move fails after the old file is gone: false, and the new value is
-- still found in the .tmp (never nil).
fail.move = true
A.eq(store.save(P, { n = 6 }), false, "failed move returns false")
A.eq(store.load(P).n, 6, "value from .tmp after a failed move")
fail.move = nil
A.eq(store.save(P, { n = 7 }), true, "next save recovers")
A.eq(store.load(P).n, 7, "recovered value")
A.eq(files[P .. ".tmp"], nil, "no .tmp left after recovery")

print("ALL STORE CHECKS PASSED")
