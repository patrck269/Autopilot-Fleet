-- Error isolation helpers (ap2/guard.lua) with a fake fs, clock and sleep.
-- Run from the repo root: lua tests/test_guard.lua
package.path = "./?.lua;" .. package.path
local A = require("tests.assert")

local files = {}
_G.fs = {
  open = function(path, mode)
    assert(mode == "w", "guard only writes whole files")
    local buf = {}
    return {
      write = function(t) buf[#buf + 1] = t end,
      close = function() files[path] = table.concat(buf) end,
    }
  end,
}
local clock = 0
os.clock = function() return clock end
_G.sleep = function(s) clock = clock + s end

local guard = require("ap2.guard")

-- call: a failure is a fault, the next success clears it.
local faults = {}
local ok = guard.call(faults, "k", "X", function() error("boom", 0) end)
A.eq(ok, false, "a failing call returns false")
A.eq(faults.k, "X ERROR: boom", "the failure is reported under its key")
local ok2, a, b = guard.call(faults, "k", "X", function(x, y) return x + y, "two" end, 1, 2)
A.eq(ok2, true, "a working call returns true")
A.eq(a, 3, "first result passed on")
A.eq(b, "two", "second result passed on")
A.eq(faults.k, nil, "success clears the fault")

-- Ctrl+T still stops the program.
local passed, err = pcall(guard.call, faults, "k", "X", function() error("Terminated", 0) end)
A.eq(passed, false, "Terminated propagates out of call")
A.eq(err, "Terminated", "Terminated is rethrown unchanged")
A.eq(faults.k, nil, "Terminated is not a fault")

-- watch: true once failures have been continuous for the limit.
local w = guard.watch(5)
A.eq(w:bad(0), false, "first failure")
A.eq(w:bad(4.9), false, "4.9 s of failure")
A.eq(w:bad(5), true, "5 s of failure")
w:good()
A.eq(w:bad(6), false, "a success starts the count again")

-- forever: a task that fails is run again and the last error is logged.
local calls = 0
local task = guard.forever("t", function()
  calls = calls + 1
  if calls <= 2 then error("fail " .. calls, 0) end
  error("Terminated", 0) -- stands in for blocking: ends the test
end, "/crash.log")
passed, err = pcall(task)
A.eq(err, "Terminated", "Terminated stops forever")
A.eq(calls, 3, "the task ran three times")
A.eq(files["/crash.log"], "1.0 t: fail 2\n", "the log holds the last error")

print("ALL GUARD CHECKS PASSED")
