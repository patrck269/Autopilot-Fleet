-- Error isolation for the flight and command loops: one failing step is
-- reported as a fault and retried instead of stopping the program.
-- Ctrl+T ("Terminated") always stops the program.
local M = {}

local function terminated(err)
  return err == "Terminated"
end

-- pcall(fn, ...). Success: faults[key] = nil, returns true, results.
-- Failure: faults[key] = label .. " ERROR: " .. err, returns false.
function M.call(faults, key, label, fn, ...)
  local res = table.pack(pcall(fn, ...))
  if res[1] then
    faults[key] = nil
    return table.unpack(res, 1, res.n)
  end
  if terminated(res[2]) then error(res[2], 0) end
  faults[key] = label .. " ERROR: " .. tostring(res[2])
  return false
end

-- Watch for continuous failure: w:bad(now) is true once failures have gone on
-- for limit seconds without a w:good() in between.
function M.watch(limit)
  local w = { since = nil }
  function w:good() self.since = nil end
  function w:bad(now)
    if self.since == nil then self.since = now end
    return now - self.since >= limit
  end
  return w
end

-- A task that never ends: fn is run again 1 s after it errors or returns,
-- and the reason is written to log_path.
function M.forever(name, fn, log_path)
  return function()
    while true do
      local ok, err = pcall(fn)
      if not ok and terminated(err) then error(err, 0) end
      local line = string.format("%.1f %s: %s", os.clock(), name, ok and "returned" or tostring(err))
      pcall(function()
        local h = fs.open(log_path, "w")
        if h then
          h.write(line .. "\n")
          h.close()
        end
      end)
      sleep(1)
    end
  end
end

return M
