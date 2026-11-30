-- Tiny persistence for learned calibration and MFD layout (textutils format).
-- A save goes to path .. ".tmp" first and is then moved over path, so a
-- crash mid-save leaves either the old file or the new one in place.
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

function M.load(path)
  if not fs then return nil end
  return read(path) or read(path .. ".tmp")
end

function M.save(path, value)
  if not fs then return false end
  local tmp = path .. ".tmp"
  local ok, done = pcall(function()
    local h = fs.open(tmp, "w")
    if not h then return false end
    h.write(textutils.serialize(value))
    h.close()
    if fs.exists(path) then fs.delete(path) end
    fs.move(tmp, path)
    return true
  end)
  return ok and done == true
end

return M
