-- Bomb bays on the flight computer: wraps the bays' redstone relays (from
-- the ship profile), keeps the record of used bombs and the salvo size on
-- disk ({ used = { slot keys }, size = n|"all" }), and turns bay commands
-- into ap/bombs.lua calls.
local bombs = require("ap.bombs")

local M = {}
M.__index = M

local SIDES = { "top", "bottom", "left", "right", "front", "back" }

local function size_ok(sizes, v)
  for _, s in ipairs(sizes) do
    if s == v then return true end
  end
  return false
end

local function sizes_text(sizes)
  local parts = {}
  for i, s in ipairs(sizes) do parts[i] = tostring(s) end
  if #parts > 1 then
    return table.concat(parts, ", ", 1, #parts - 1) .. " or " .. parts[#parts]
  end
  return parts[1] or ""
end

-- cfg: full config. P: peripheral API. store: ap/store.lua.
function M.new(cfg, P, store)
  local idx = bombs.index(cfg.bays)
  local self = setmetatable({
    cfg = cfg.bombs,
    file = cfg.bomb_file,
    P = P,
    store = store,
    idx = idx,
    b = bombs.new(idx),
    relays = {},
    preview = nil,
    preview_key = nil,
  }, M)
  local saved = store.load(self.file)
  if type(saved) == "table" and type(saved.used) == "table" and size_ok(self.cfg.sizes, saved.size) then
    local ok = true
    for _, key in ipairs(saved.used) do
      if type(key) ~= "string" or not idx.by_key[key] then ok = false end
    end
    if ok then
      for _, key in ipairs(saved.used) do self.b.used[key] = true end
      self.b.size = saved.size
    end
  end
  return self
end

-- Wrap every present relay; a missing one (or another block type) is nil.
function M:scan()
  local P = self.P
  self.relays = {}
  for _, name in ipairs(bombs.relay_names(self.idx)) do
    local present = P.isPresent(name)
    if present and P.hasType then
      local ok, yes = pcall(P.hasType, name, "redstone_relay")
      present = ok and yes == true
    elseif present then
      present = P.getType(name) == "redstone_relay"
    end
    self.relays[name] = present and P.wrap(name) or nil
  end
  self.preview_key = nil
end

-- Every trigger off and every bay's doors closed: nothing left firing or
-- open by a restart.
function M:safe()
  local function out(name, value)
    local r = self.relays[name]
    if r then
      for _, side in ipairs(SIDES) do pcall(r.setOutput, side, value) end
    end
  end
  for _, bay in ipairs(self.idx.bays) do
    for _, d in ipairs(bay.doors) do out(d.relay, not d.open_signal) end
  end
  for _, s in ipairs(self.idx.slots) do
    for _, r in ipairs(s.relays) do out(r, false) end
  end
end

function M:used_keys()
  local keys = {}
  for _, s in ipairs(self.idx.slots) do
    if self.b.used[s.key] then keys[#keys + 1] = s.key end
  end
  return keys
end

function M:save()
  self.store.save(self.file, { used = self:used_keys(), size = self.b.size })
end

-- Bay number for a command's bay name: nil for none given, false and the
-- reply for an unknown name.
local function which(self, name)
  if name == nil then return nil end
  local i = bombs.find_bay(self.idx, name)
  if not i then return false, "no bay named " .. tostring(name) end
  return i
end

-- Handle a bay command. s: latest telemetry. Returns ok, text.
--   doors { state = "open"|"close", bay = name|nil } (a plain "open" or
--         "close" is accepted too); no bay: every bay with doors
--   drop  bay name or nil; salvo n|"all"; reload bay name or nil
function M:command(c, v, s, now)
  local b, cfg, idx = self.b, self.cfg, self.idx
  if c == "doors" then
    if type(v) == "string" then v = { state = v } end
    if type(v) ~= "table" or (v.state ~= "open" and v.state ~= "close") then
      return false, "doors open|close [bay]"
    end
    local one, err = which(self, v.bay)
    if one == false then return false, err end
    local targets = {}
    for i, bay in ipairs(idx.bays) do
      if (one == nil or one == i) and #bay.doors > 0 then targets[#targets + 1] = i end
    end
    if #targets == 0 then
      return false, one and ("bay " .. idx.bays[one].name .. " has no doors") or "no bay has doors"
    end
    if v.state == "open" then
      for _, i in ipairs(targets) do
        if not bombs.doors_present(idx, i, self.relays) then return false, "doors relay missing" end
      end
      for _, i in ipairs(targets) do bombs.open_doors(b, now, idx, i, self.relays) end
      return true, "doors open"
    end
    if b.pulse ~= nil then return false, "drop in progress" end
    for _, i in ipairs(targets) do bombs.close_doors(b, idx, i, self.relays) end
    return true, "doors closed"
  elseif c == "drop" then
    local one, err = which(self, v)
    if one == false then return false, err end
    local keys, reason = bombs.drop(b, now, s and s.y, idx, self.relays, cfg, one, function() self:save() end)
    self.preview_key = nil
    if not keys then return false, reason end
    return true, "dropped " .. table.concat(keys, ",")
  elseif c == "salvo" then
    if not size_ok(cfg.sizes, v) then return false, "salvo must be " .. sizes_text(cfg.sizes) end
    b.size = v
    self:save()
    return true, "salvo " .. tostring(v)
  elseif c == "reload" then
    local one, err = which(self, v)
    if one == false then return false, err end
    local ok, reason = bombs.reload(b, idx, one)
    if not ok then return false, reason end
    self.preview_key = nil
    self:save()
    return true, one and ("bay " .. idx.bays[one].name .. " reloaded") or "bombs reloaded"
  end
  return false, "unknown bay command " .. tostring(c)
end

-- Ends trigger pulses and closes the doors when due. Call every loop.
function M:update(now)
  bombs.update(self.b, now, self.idx, self.relays, self.cfg)
end

-- Bay state for the displays. y: current altitude.
function M:status(now, y)
  local b, cfg, idx = self.b, self.cfg, self.idx
  local available = bombs.available(b, idx, self.relays)
  local used = self:used_keys()
  -- A 10-bomb selection is too slow to run every status: cache it until the
  -- salvo size, the used bombs, the ready bays or the relays change.
  local reason, ready = bombs.check(b, now, y, idx, self.relays, cfg)
  local ready_keys = {}
  for i in pairs(ready or {}) do ready_keys[#ready_keys + 1] = i end
  table.sort(ready_keys)
  local key = tostring(b.size) .. ":" .. table.concat(used, ",") .. ":" .. table.concat(ready_keys, ",")
  if key ~= self.preview_key then
    self.preview_key = key
    local pool = ready and bombs.available(b, idx, self.relays, ready) or available
    local keys, why = bombs.select(idx, pool, b.size)
    self.preview, self.preview_why = keys or {}, (not keys) and why or nil
  end
  local list = {}
  for i, bay in ipairs(idx.bays) do
    local d = b.doors[i]
    local slots = {}
    for _, n in ipairs(bay.slots) do
      local sl = idx.slots[n]
      slots[#slots + 1] = { key = sl.key, x = sl.x, y = sl.y, used = b.used[sl.key] == true,
        present = bombs.slot_present(sl, self.relays) }
    end
    list[i] = {
      name = bay.name,
      has_doors = #bay.doors > 0,
      door_present = bombs.doors_present(idx, i, self.relays),
      doors_open = d.open,
      door_open_for = d.open and d.opened_at and (now - d.opened_at) or nil,
      slots = slots,
    }
  end
  return {
    size = b.size,
    sizes = cfg.sizes,
    reason = reason or self.preview_why,
    preview = self.preview,
    total = #idx.slots,
    left = #available,
    list = list,
  }
end

return M
