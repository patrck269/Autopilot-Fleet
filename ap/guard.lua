-- Error isolation: one failing part (a Lua error in a control step, a
-- peripheral that raises, a full disk) is reported as a fault instead of
-- stopping the flight program. Ctrl+T ("Terminated") always gets through.
local M = {}

local function rethrow(err)
  if err == "Terminated" then error(err, 0) end
end

-- Crash note: one line that replaces the previous one. Never raises.
function M.log(path, name, text)
  pcall(function()
    local h = fs.open(path, "w")
    if h then
      h.write(string.format("%.1f %s: %s", os.clock(), name, tostring(text)))
      h.close()
    end
  end)
end

-- pcall(fn, ...). Success: faults[key] = nil, returns true and fn's results.
-- Error: faults[key] = label .. " ERROR: " .. err, returns false.
function M.call(faults, key, label, fn, ...)
  local res = table.pack(pcall(fn, ...))
  if res[1] then
    faults[key] = nil
    return table.unpack(res, 1, res.n)
  end
  rethrow(res[2])
  faults[key] = label .. " ERROR: " .. tostring(res[2])
  return false
end

-- Continuous-failure timer: bad(now) is true once failures have gone on
-- for limit seconds without a good() in between.
function M.watch(limit)
  local w = { limit = limit, since = nil }
  function w:good() self.since = nil end
  function w:bad(now)
    if self.since == nil then self.since = now end
    return now - self.since >= self.limit
  end
  return w
end

-- A task for parallel.waitForAny that never ends: fn is run again 1 s
-- after it raises (or returns), and the reason is written to log_path.
function M.forever(name, fn, log_path)
  return function()
    while true do
      local ok, err = pcall(fn)
      if not ok then rethrow(err) end
      M.log(log_path, name, ok and "returned" or err)
      sleep(1)
    end
  end
end

return M
