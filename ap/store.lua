-- Tiny persistence for learned calibration and MFD layout (textutils format).
-- A save goes to path .. ".tmp" first and then replaces path, so a reboot
-- or a full disk part way through never leaves a cut-off file behind.
local M = {}

local function read(path)
  if not fs.exists(path) then return nil end
  local h = fs.open(path, "r")
  if not h then return nil end
  local text = h.readAll()
  h.close()
  local ok, value = pcall(textutils.unserialize, text)
  if ok and type(value) == "table" then return value end
  return nil
end

-- The saved table, or nil. A missing or damaged file falls back to the
-- .tmp left by a save that stopped between its two steps.
function M.load(path)
  if not fs then return nil end
  local ok, value = pcall(read, path)
  if ok and value then return value end
  ok, value = pcall(read, path .. ".tmp")
  if ok then return value end
  return nil
end

-- Returns true once the file is in place, false on any error.
function M.save(path, value)
  if not fs then return false end
  local tmp = path .. ".tmp"
  local ok, done = pcall(function()
    local text = textutils.serialize(value)
    local h = fs.open(tmp, "w")
    if not h then return false end
    local wrote, err = pcall(h.write, text)
    h.close()
    if not wrote then error(err, 0) end
    if fs.exists(path) then fs.delete(path) end
    fs.move(tmp, path)
    return true
  end)
  return ok and done == true
end

return M
