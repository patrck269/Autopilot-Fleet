-- Error isolation helpers (ap/guard.lua) with a fake fs, clock and sleep.
-- Run from the repo root: lua tests/test_guard.lua
package.path = "./?.lua;" .. package.path
local A = require("tests.assert")

local files, clock, slept = {}, 0, 0
_G.fs = {
  open = function(path, mode)
    assert(mode == "w", "unexpected mode " .. tostring(mode))
    local buf = {}
    return {
      write = function(t) buf[#buf + 1] = t end,
      close = function() files[path] = table.concat(buf) end,
    }
  end,
}
os.clock = function() return clock end
_G.sleep = function(s) slept = slept + s end

local guard = require("ap.guard")

-- call: an error becomes a fault, the next success clears it.
do
  local faults = {}
  local ok = guard.call(faults, "k", "X", function() error("boom", 0) end)
  A.eq(ok, false, "failed call returns false")
  A.eq(faults.k, "X ERROR: boom", "fault text")
  local good, a, b = guard.call(faults, "k", "X", function(x) return x, x + 1 end, 4)
  A.eq(good, true, "successful call returns true")
  A.eq(a, 4, "first result passed through")
  A.eq(b, 5, "second result passed through")
  A.eq(faults.k, nil, "success clears the fault")
end

-- call: Ctrl+T still stops the program.
do
  local faults = {}
  local ok, err = pcall(guard.call, faults, "k", "X", function() error("Terminated", 0) end)
  A.eq(ok, false, "Terminated propagates")
  A.eq(err, "Terminated", "Terminated propagates unchanged")
  A.eq(faults.k, nil, "Terminated is not a fault")
end

-- watch: true once failures have lasted the limit; good() starts over.
do
  local w = guard.watch(5)
  A.eq(w:bad(0), false, "bad(0)")
  A.eq(w:bad(4.9), false, "bad(4.9)")
  A.eq(w:bad(5), true, "bad(5)")
  w:good()
  A.eq(w:bad(6), false, "bad(6) after good()")
  A.eq(w:bad(10.9), false, "bad(10.9) after good() at 6")
  A.eq(w:bad(11), true, "bad(11) after good() at 6")
end

-- forever: runs fn again after each failure and logs the last error.
do
  local calls = 0
  local task = guard.forever("flight", function()
    calls = calls + 1
    clock = clock + 1
    if calls <= 2 then error("fail " .. calls, 0) end
    coroutine.yield("blocked")
  end, "/crash.log")
  local co = coroutine.create(task)
  local ok, what = coroutine.resume(co)
  A.eq(ok, true, "forever does not raise")
  A.eq(what, "blocked", "third run blocks")
  A.eq(calls, 3, "fn called 3 times")
  A.eq(slept, 2, "one second between runs")
  A.eq(files["/crash.log"], "2.0 flight: fail 2", "log holds the last error")
end

-- forever: Ctrl+T ends it.
do
  local task = guard.forever("command", function() error("Terminated", 0) end, "/crash.log")
  local ok, err = pcall(task)
  A.eq(ok, false, "forever rethrows Terminated")
  A.eq(err, "Terminated", "Terminated unchanged")
end

print("ALL GUARD CHECKS PASSED")
