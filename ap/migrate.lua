-- First boot after moving to Autopilot 4.0: copy the saves of Autopilot 3.0
-- (/ap3_*) or 2.0 (/ap2_*) to the new names (/ap_*). A new file that is
-- already there is never overwritten, and the old files are left in place.
-- Recorder, crash log and host inbox files are not carried over.
local M = {}

local FILES = { "cal.dat", "mfd.dat", "nav.dat", "rcs.off" }
local PREFIXES = { "ap3", "ap2" } -- 3.0 first: a computer with both is a 3.0 ship

local function read(fs, path)
  local h = fs.open(path, "r")
  if not h then return nil end
  local text = h.readAll()
  h.close()
  return text
end

-- 3.0's used bombs are relay numbers; 4.0 names a slot by its relay.
local function convert_bombs(fs, ser, from, to)
  local ok, saved = pcall(ser.unserialize, read(fs, from) or "")
  if not ok or type(saved) ~= "table" or type(saved.used) ~= "table" then return false end
  local used = {}
  for _, id in ipairs(saved.used) do
    if type(id) == "number" then used[#used + 1] = "redstone_relay_" .. id end
  end
  local h = fs.open(to, "w")
  if not h then return false end
  h.write(ser.serialize({ used = used, size = saved.size }))
  h.close()
  return true
end

-- fsapi, ser: the fs and textutils APIs (injected by the tests). Returns the
-- list of files written.
function M.run(fsapi, ser)
  fsapi = fsapi or fs
  ser = ser or textutils
  local done = {}
  -- A failure part way (a full disk) leaves the rest unmigrated: the flight
  -- program then starts from the first guesses, as on a new computer.
  pcall(function()
    for _, prefix in ipairs(PREFIXES) do
      for _, f in ipairs(FILES) do
        local new, old = "/ap_" .. f, "/" .. prefix .. "_" .. f
        if not fsapi.exists(new) and fsapi.exists(old) then
          fsapi.copy(old, new)
          done[#done + 1] = new
        end
      end
    end
    if not fsapi.exists("/ap_bombs.dat") and fsapi.exists("/ap3_bombs.dat") then
      if convert_bombs(fsapi, ser, "/ap3_bombs.dat", "/ap_bombs.dat") then done[#done + 1] = "/ap_bombs.dat" end
    end
  end)
  return done
end

return M
