-- Bomb bays on the flight computer: wraps the bays' redstone relays (from
-- the ship profile), keeps the record of used bombs and the salvo size on
-- disk ({ used = { slot keys }, size = n|"all" }), turns bay commands into
-- ap/bombs.lua calls, and runs the nuclear release: 'nuke' checks and asks
-- for 'nuke confirm' within nuke_confirm s; confirmed, the flares fire
-- (self.flares, ap/flares.lua) for nuke_flare_before s, the checks are made
-- again and the slot released, and the flares go on for nuke_flare_after s.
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

-- cfg: full config. P: peripheral API. store: ap/store.lua. log(text):
-- event log (optional).
function M.new(cfg, P, store, log)
  local idx = bombs.index(cfg.bays)
  local self = setmetatable({
    cfg = cfg.bombs,
    file = cfg.bomb_file,
    P = P,
    store = store,
    idx = idx,
    b = bombs.new(idx),
    relays = {},
    -- Cached next salvo: [0] of every ready bay, [i] of bay i alone.
    previews = {},
    log = log or function() end,
    flares = nil,  -- ap/flares.lua object (set by ap/weapons.lua), or nil
    -- Nuclear release: { state = "CONFIRM"|"FLARES"|"RELEASED"|"OFF", t, key,
    -- bay, t0, recheck } or nil.
    nuke = nil,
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
  self.previews = {}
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

-- The first unused nuclear slot whose relays are all present, of bay one
-- (a number) or of any bay: slot, or nil.
function M:nuke_slot(one)
  for _, sl in ipairs(self.idx.slots) do
    if sl.kind == "nuke" and (one == nil or sl.bay == one) and not self.b.used[sl.key]
      and bombs.slot_present(sl, self.relays) then
      return sl
    end
  end
  return nil
end

-- Why slot key (kind) cannot be released now, or nil. s: telemetry.
function M:release_reason(key, now, s)
  local sl = self.idx.by_key[key]
  if not sl then return "no slot " .. tostring(key) end
  if self.b.used[key] then return "slot " .. key .. " already used" end
  if not bombs.slot_present(sl, self.relays) then return "slot " .. key .. " relay missing" end
  local y = s and s.y
  if sl.kind == "nuke" then
    local min = self.cfg.nuke_min_altitude
    if type(y) ~= "number" or y < min then return "nuke needs Y >= " .. min end
  end
  return bombs.check(self.b, now, y, self.idx, self.relays, self.cfg, sl.bay, sl.kind)
end

-- Release one slot now (checked first). Returns true, or false and why.
function M:release_slot(key, now, s)
  local why = self:release_reason(key, now, s)
  if why then return false, why end
  bombs.release(self.b, now, self.idx, self.relays, self.cfg, { key }, function() self:save() end)
  self.previews = {}
  return true
end

-- Start the nuclear sequence for slot key: flares now, the release after
-- nuke_flare_before s if the checks (and recheck(), when given: nil or a
-- reason) still pass.
function M:start_nuke(key, now, recheck)
  local c = self.cfg
  local sl = self.idx.by_key[key]
  self.nuke = { state = "FLARES", t = now, t0 = now, key = key, bay = sl and sl.bay, recheck = recheck }
  if self.flares then self.flares:run(now, c.nuke_flare_before + c.nuke_flare_after) end
  self.log("NUKE " .. key .. " FLARES")
end

-- Is a nuclear sequence (flares, then the release) running?
function M:nuke_running()
  return self.nuke ~= nil and self.nuke.state == "FLARES"
end

-- Handle a bay command. s: latest telemetry. Returns ok, text.
--   doors { state = "open"|"close", bay = name|nil } (a plain "open" or
--         "close" is accepted too); no bay: every bay with doors
--   drop  bay name or nil; salvo n|"all"; reload bay name or nil
--   nuke  bay name or nil; nuke_confirm
function M:command(c, v, s, now)
  local b, cfg, idx = self.b, self.cfg, self.idx
  if c == "nuke" then
    if self:nuke_running() then return false, "nuke sequence running" end
    local one, err = which(self, v)
    if one == false then return false, err end
    local sl = self:nuke_slot(one)
    if not sl then return false, one and ("no nuke left in bay " .. idx.bays[one].name) or "no nuke left" end
    local why = self:release_reason(sl.key, now, s)
    if why then return false, why end
    self.nuke = { state = "CONFIRM", t = now, key = sl.key, bay = sl.bay }
    return true, "NUKE " .. sl.key .. " READY: type 'nuke confirm' within " .. cfg.nuke_confirm .. " s"
  elseif c == "nuke_confirm" then
    local n = self.nuke
    if not (n and n.state == "CONFIRM" and now - n.t <= cfg.nuke_confirm) then
      return false, "no nuke waiting for confirmation"
    end
    self:start_nuke(n.key, now)
    return true, "NUKE " .. n.key .. ": flares, release in " .. cfg.nuke_flare_before .. " s"
  end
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
    self.previews = {}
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
    self.previews = {}
    self:save()
    return true, one and ("bay " .. idx.bays[one].name .. " reloaded") or "bombs reloaded"
  end
  return false, "unknown bay command " .. tostring(c)
end

-- Ends trigger pulses and closes the doors when due, and runs the nuclear
-- sequence. s: latest telemetry (for the release checks). Call every loop.
function M:update(now, s)
  bombs.update(self.b, now, self.idx, self.relays, self.cfg)
  local n = self.nuke
  if not n then return end
  if n.state == "CONFIRM" and now - n.t > self.cfg.nuke_confirm then
    n.state, n.t = "OFF", now
  elseif n.state == "FLARES" and now >= n.t0 + self.cfg.nuke_flare_before then
    local why = self:release_reason(n.key, now, s) or (n.recheck and n.recheck())
    if why then
      if self.flares then self.flares:stop() end
      n.state, n.t, n.reason = "OFF", now, why
      self.log("NUKE ABORTED: " .. why)
    else
      bombs.release(self.b, now, self.idx, self.relays, self.cfg, { n.key }, function() self:save() end)
      self.previews = {}
      n.state, n.t = "RELEASED", now
      self.log("NUKE RELEASED " .. n.key)
    end
  end
end

-- Reason the next salvo of bay (a number, or nil for every ready bay)
-- cannot drop (or nil), and the keys it would release. A 10-bomb selection
-- is too slow to run every status: cached until the salvo size, the used
-- bombs or the ready bays change.
local function preview(self, now, y, used_text, bay)
  local b, idx = self.b, self.idx
  local reason, ready = bombs.check(b, now, y, idx, self.relays, self.cfg, bay)
  local ready_keys = {}
  for i in pairs(ready or {}) do ready_keys[#ready_keys + 1] = i end
  table.sort(ready_keys)
  local key = tostring(b.size) .. ":" .. used_text .. ":" .. table.concat(ready_keys, ",")
  local p = self.previews[bay or 0]
  if not p or p.key ~= key then
    local only = ready or (bay and { [bay] = true }) or nil
    local keys, why = bombs.select(idx, bombs.available(b, idx, self.relays, only), b.size)
    p = { key = key, keys = keys or {}, why = (not keys) and why or nil }
    self.previews[bay or 0] = p
  end
  return reason or p.why, p.keys
end

-- Bay state for the displays. y: current altitude. reason and preview are
-- for 'drop' (every ready bay); each bay's for 'drop <bay>'.
function M:status(now, y)
  local b, idx = self.b, self.idx
  local cfg = self.cfg
  local available = bombs.available(b, idx, self.relays)
  local used_text = table.concat(self:used_keys(), ",")
  local reason, keys = preview(self, now, y, used_text, nil)
  local list = {}
  local total = 0
  for i, bay in ipairs(idx.bays) do
    local d = b.doors[i]
    local slots = {}
    local nukes = 0
    for _, n in ipairs(bay.slots) do
      local sl = idx.slots[n]
      local present = bombs.slot_present(sl, self.relays)
      slots[#slots + 1] = { key = sl.key, x = sl.x, y = sl.y, kind = sl.kind, used = b.used[sl.key] == true,
        present = present }
      if sl.kind == "bomb" then total = total + 1 end
      if sl.kind == "nuke" and present and not b.used[sl.key] then nukes = nukes + 1 end
    end
    local bay_reason, bay_keys = reason, keys
    if #idx.bays > 1 then bay_reason, bay_keys = preview(self, now, y, used_text, i) end
    list[i] = {
      name = bay.name,
      has_doors = #bay.doors > 0,
      door_present = bombs.doors_present(idx, i, self.relays),
      doors_open = d.open,
      door_open_for = d.open and d.opened_at and (now - d.opened_at) or nil,
      has_origin = bay.origin ~= nil,
      has_nukes = bombs.bay_has(idx, i, "nuke"),
      nukes_left = nukes,
      reason = bay_reason,
      preview = bay_keys,
      slots = slots,
    }
  end
  local n = self.nuke
  return {
    size = b.size,
    sizes = cfg.sizes,
    reason = reason,
    preview = keys,
    total = total,
    left = #available,
    nukes_left = #bombs.available(b, idx, self.relays, nil, "nuke"),
    nuke = { state = n and n.state or "OFF", t = n and n.t, key = n and n.key },
    list = list,
  }
end

return M
