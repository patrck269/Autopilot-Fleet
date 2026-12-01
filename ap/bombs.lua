-- Bomb bays: which bombs a salvo drops, the interlocks, the doors and the
-- trigger pulses. Pure logic on the bay list of the ship profile; the
-- relays come in as a table relay name -> wrapped relay (nil when missing).
--
-- A ship has any number of bays. A bay has a list of door relays (or none:
-- always ready), a list of slots, one bomb each, and optionally an origin
-- (the shipyard block of its x = 0, y = 0 slot, for precision drops). A
-- slot has one or more trigger relays, a position (x blocks toward
-- starboard, y blocks toward the stern, from one fixed point of the hull
-- shared by all bays) and a kind: "bomb" (default) or "nuke". Conventional
-- drops and salvos only ever use bomb slots. A slot's key is its first
-- relay's name. Every relay of a slot (or of a bay's doors) is switched in
-- the same call.
local M = {}
local SIDES = { "top", "bottom", "left", "right", "front", "back" }
local DEFAULTS = {
  bomb_min_altitude = 200,
  bomb_min_interval = 5,
  door_settle = 1,
  door_close_delay = 10,
  bomb_pulse = 0.5,
}

local function setting(cfg, name)
  if cfg ~= nil and cfg[name] ~= nil then
    return cfg[name]
  end
  return DEFAULTS[name]
end

local function relay_ok(relay)
  return type(relay) == "table" and type(relay.setOutput) == "function"
end

local function set_all(relay, value)
  if not relay_ok(relay) then return end
  for _, side in ipairs(SIDES) do
    relay.setOutput(side, value)
  end
end

local function finite(v)
  return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- Index of the profile's bays (raises with the exact message on a bad
-- profile): { bays = { { name, origin, doors = { { relay, open_signal } }, slots = { n } } },
-- slots = { { key, relays, bay, n, x, y, kind } } in listing order, by_key,
-- centre = { x, y } (mean bomb slot position: nukes do not count) }.
-- extra: { flares = { relay names }, pods = { { name, relay, yaw, pitch } },
-- anchor = { relay, on_signal } } or nil; their relays count toward "listed
-- once in the whole ship".
function M.index(bays, extra)
  local idx = { bays = {}, slots = {}, by_key = {}, centre = { x = 0, y = 0 } }
  local seen = {}
  local function claim(relay)
    if seen[relay] then error("bomb relay " .. relay .. " is listed twice", 0) end
    seen[relay] = true
  end
  for bi, bay in ipairs(bays or {}) do
    local name = tostring(bay.name or ("BAY" .. bi))
    local entry = { name = name, doors = {}, slots = {} }
    local o = bay.origin
    if o ~= nil then
      if type(o) ~= "table" or not finite(o.x) or not finite(o.y) or not finite(o.z) then
        error("bomb bay " .. name .. ": origin needs x, y and z", 0)
      end
      entry.origin = { x = o.x, y = o.y, z = o.z }
    end
    for di, d in ipairs(bay.doors or {}) do
      if type(d) ~= "table" or type(d.relay) ~= "string" or type(d.open_signal) ~= "boolean" then
        error("bomb bay " .. name .. ": door " .. di .. " needs relay and open_signal", 0)
      end
      claim(d.relay)
      entry.doors[#entry.doors + 1] = { relay = d.relay, open_signal = d.open_signal }
    end
    for si, s in ipairs(bay.slots or {}) do
      if type(s) ~= "table" or type(s.relays) ~= "table" or #s.relays == 0 or not finite(s.x) or not finite(s.y) then
        error("bomb bay " .. name .. ": slot " .. si .. " needs relays, x and y", 0)
      end
      if s.kind ~= nil and s.kind ~= "bomb" and s.kind ~= "nuke" then
        error("bomb bay " .. name .. ": slot " .. si .. " kind must be bomb or nuke", 0)
      end
      local relays = {}
      for _, r in ipairs(s.relays) do
        if type(r) ~= "string" then error("bomb bay " .. name .. ": slot " .. si .. " needs relays, x and y", 0) end
        claim(r)
        relays[#relays + 1] = r
      end
      local slot = { key = relays[1], relays = relays, bay = bi, n = #idx.slots + 1, x = s.x, y = s.y,
        kind = s.kind or "bomb" }
      idx.slots[#idx.slots + 1] = slot
      idx.by_key[slot.key] = slot
      entry.slots[#entry.slots + 1] = slot.n
    end
    idx.bays[bi] = entry
  end
  if extra then
    for i, r in ipairs(extra.flares or {}) do
      if type(r) ~= "string" then error("flare relay " .. i .. " must be a relay name", 0) end
      claim(r)
    end
    for i, p in ipairs(extra.pods or {}) do
      if type(p) ~= "table" or type(p.name) ~= "string" or type(p.relay) ~= "string"
        or not finite(p.yaw) or not finite(p.pitch) then
        error("rocket pod " .. i .. " needs name, relay, yaw and pitch", 0)
      end
      if p.kind ~= nil and p.kind ~= "fire_spear" and p.kind ~= "armor_peeler" and p.kind ~= "battle_cannon" then
        error("rocket pod " .. i .. " kind must be fire_spear, armor_peeler or battle_cannon", 0)
      end
      claim(p.relay)
    end
    local a = extra.anchor
    if a ~= nil then
      if type(a) ~= "table" or type(a.relay) ~= "string" or (a.on_signal ~= nil and type(a.on_signal) ~= "boolean") then
        error("anchor needs relay (and on_signal true or false)", 0)
      end
      claim(a.relay)
    end
  end
  local sx, sy, n = 0, 0, 0
  for _, s in ipairs(idx.slots) do
    if s.kind == "bomb" then sx, sy, n = sx + s.x, sy + s.y, n + 1 end
  end
  if n > 0 then idx.centre = { x = sx / n, y = sy / n } end
  return idx
end

-- Bay number of name (case-insensitive), or nil.
function M.find_bay(idx, name)
  if name == nil then return nil end
  local want = tostring(name):upper()
  for i, bay in ipairs(idx.bays) do
    if bay.name:upper() == want then return i end
  end
  return nil
end

function M.new(idx)
  local b = {
    used = {},          -- slot key -> true
    size = 1,
    doors = {},         -- per bay: { open, opened_at, close_at }
    last_drop_at = nil,
    pulse = nil,        -- { keys, bays, ends_at }
  }
  for i in ipairs(idx.bays) do b.doors[i] = { open = false } end
  return b
end

-- Every relay of a slot present?
function M.slot_present(slot, relays)
  for _, r in ipairs(slot.relays) do
    if not relay_ok(relays[r]) then return false end
  end
  return true
end

-- Every door relay of bay i present? A bay without doors has none missing.
function M.doors_present(idx, i, relays)
  for _, d in ipairs(idx.bays[i].doors) do
    if not relay_ok(relays[d.relay]) then return false end
  end
  return true
end

-- Keys of unused slots of kind (default "bomb") whose relays are all
-- present, in listing order, optionally only of the bays in only (set of
-- bay numbers).
function M.available(b, idx, relays, only, kind)
  kind = kind or "bomb"
  local keys = {}
  for _, s in ipairs(idx.slots) do
    if s.kind == kind and (only == nil or only[s.bay]) and not b.used[s.key] and M.slot_present(s, relays) then
      keys[#keys + 1] = s.key
    end
  end
  return keys
end

-- Does bay i hold any slot of kind?
function M.bay_has(idx, i, kind)
  for _, n in ipairs(idx.bays[i].slots) do
    if idx.slots[n].kind == kind then return true end
  end
  return false
end

local function distance_squared(idx, a, b)
  local sa, sb = idx.by_key[a], idx.by_key[b]
  local dx, dy = sa.x - sb.x, sa.y - sb.y
  return dx * dx + dy * dy
end

local function by_order(idx, keys)
  local copy = {}
  for i, k in ipairs(keys) do copy[i] = k end
  table.sort(copy, function(a, b) return idx.by_key[a].n < idx.by_key[b].n end)
  return copy
end

local function score(idx, keys, picks)
  local min_pair = math.huge
  if #picks > 1 then
    for i = 1, #picks - 1 do
      for j = i + 1, #picks do
        min_pair = math.min(min_pair, distance_squared(idx, picks[i], picks[j]))
      end
    end
  end
  local picked = {}
  for _, k in ipairs(picks) do picked[k] = true end
  local sx, sy, remaining = 0, 0, 0
  for _, k in ipairs(keys) do
    if not picked[k] then
      local s = idx.by_key[k]
      sx, sy, remaining = sx + s.x, sy + s.y, remaining + 1
    end
  end
  local balance = 0
  if remaining > 0 then
    local dx, dy = sx / remaining - idx.centre.x, sy / remaining - idx.centre.y
    balance = math.sqrt(dx * dx + dy * dy)
  end
  local order = {}
  for i, k in ipairs(by_order(idx, picks)) do order[i] = idx.by_key[k].n end
  return { -min_pair, balance, order }
end

local function score_less(a, b)
  if b == nil then return true end
  if a[1] ~= b[1] then return a[1] < b[1] end
  if a[2] ~= b[2] then return a[2] < b[2] end
  for i = 1, #a[3] do
    if a[3][i] ~= b[3][i] then
      return a[3][i] < b[3][i]
    end
  end
  return false
end

-- The bombs of one salvo of size (a number or "all") from keys: the picks
-- as far apart as possible (largest smallest pair distance), then leaving
-- the remaining bombs' centre closest to the hull's bomb centre, then the
-- lowest slots. Returns keys in listing order, or nil, reason.
function M.select(idx, keys, size)
  keys = by_order(idx, keys)
  if #keys == 0 then
    return nil, "no bombs left"
  end
  if size == "all" then
    return keys
  end
  if #keys < size then
    return nil, "only " .. #keys .. " left"
  end
  local best, best_score
  for _, seed in ipairs(keys) do
    local picks = { seed }
    local chosen = { [seed] = true }
    while #picks < size do
      local farthest, farthest_distance
      for _, candidate in ipairs(keys) do
        if not chosen[candidate] then
          local nearest = math.huge
          for _, pick in ipairs(picks) do
            nearest = math.min(nearest, distance_squared(idx, candidate, pick))
          end
          if farthest == nil or nearest > farthest_distance
              or (nearest == farthest_distance and idx.by_key[candidate].n < idx.by_key[farthest].n) then
            farthest = candidate
            farthest_distance = nearest
          end
        end
      end
      picks[#picks + 1] = farthest
      chosen[farthest] = true
    end
    local candidate_score = score(idx, keys, picks)
    if score_less(candidate_score, best_score) then
      best = by_order(idx, picks)
      best_score = candidate_score
    end
  end
  return best
end

-- Why bay i cannot drop now (doors), or nil when it can.
function M.bay_reason(b, idx, i, now, relays, cfg)
  if #idx.bays[i].doors == 0 then return nil end
  if not M.doors_present(idx, i, relays) then
    return "doors relay missing"
  end
  local d = b.doors[i]
  if not d.open then
    return "doors closed"
  end
  local remaining = setting(cfg, "door_settle") - (now - d.opened_at)
  if remaining > 0 then
    return "doors opening " .. math.ceil(remaining) .. "s"
  end
  return nil
end

-- Why a drop cannot start now, or nil and the set of ready bays. bay: a
-- bay number (only that bay), or nil (every ready bay). kind: the slots
-- the drop is for ("bomb", the default, or "nuke"): bays without any are
-- left out.
function M.check(b, now, altitude, idx, relays, cfg, bay, kind)
  kind = kind or "bomb"
  if b.pulse ~= nil then
    return "drop in progress"
  end
  if #idx.bays == 0 then
    return "no bomb bay on this ship"
  end
  local ready, first_reason, any = {}, nil, false
  for i in ipairs(idx.bays) do
    if (bay == nil or bay == i) and M.bay_has(idx, i, kind) then
      any = true
      local why = M.bay_reason(b, idx, i, now, relays, cfg)
      if why then
        first_reason = first_reason or why
      else
        ready[i] = true
      end
    end
  end
  if not any then
    local what = kind == "nuke" and "nukes" or "bombs"
    return bay and ("bay " .. idx.bays[bay].name .. " has no " .. what) or ("no " .. what .. " on this ship")
  end
  if next(ready) == nil then return first_reason or "no bomb bay ready" end
  if type(altitude) ~= "number" then
    return "no altitude"
  end
  local minimum = setting(cfg, "bomb_min_altitude")
  if altitude < minimum then
    return "below " .. minimum .. " (Y " .. math.floor(altitude) .. ")"
  end
  if b.last_drop_at ~= nil then
    local remaining = setting(cfg, "bomb_min_interval") - (now - b.last_drop_at)
    if remaining > 0 then
      return "wait " .. math.ceil(remaining) .. "s"
    end
  end
  return nil, ready
end

-- Drop one salvo from the ready bays (or bay). before_fire(keys) runs
-- before any trigger turns on (to save the used bombs first). Returns the
-- keys dropped, or nil, reason.
function M.drop(b, now, altitude, idx, relays, cfg, bay, before_fire)
  local reason, ready = M.check(b, now, altitude, idx, relays, cfg, bay)
  if reason ~= nil then return nil, reason end
  local keys, select_reason = M.select(idx, M.available(b, idx, relays, ready), b.size)
  if keys == nil then return nil, select_reason end
  return M.release(b, now, idx, relays, cfg, keys, before_fire)
end

-- Fire the given slots (already checked) at once: mark them used, start
-- their trigger pulse, cancel the pending door close of their bays.
-- before_fire(keys) runs before any trigger turns on. Returns keys.
function M.release(b, now, idx, relays, cfg, keys, before_fire)
  local bays = {}
  for _, k in ipairs(keys) do
    b.used[k] = true
    bays[idx.by_key[k].bay] = true
  end
  b.pulse = { keys = keys, bays = bays, ends_at = now + setting(cfg, "bomb_pulse") }
  b.last_drop_at = now
  for i in pairs(bays) do b.doors[i].close_at = nil end
  if before_fire ~= nil then before_fire(keys) end
  for _, k in ipairs(keys) do
    for _, r in ipairs(idx.by_key[k].relays) do set_all(relays[r], true) end
  end
  return keys
end

-- Switch every door relay of bay i to open or closed at once (each relay to
-- its own open_signal, or the opposite).
local function set_doors(idx, i, relays, open)
  for _, d in ipairs(idx.bays[i].doors) do
    local value = d.open_signal
    if not open then value = not value end
    set_all(relays[d.relay], value)
  end
end

function M.open_doors(b, now, idx, i, relays)
  set_doors(idx, i, relays, true)
  local d = b.doors[i]
  if not d.open then d.opened_at = now end
  d.open = true
end

function M.close_doors(b, idx, i, relays)
  if b.pulse ~= nil then return nil, "drop in progress" end
  set_doors(idx, i, relays, false)
  local d = b.doors[i]
  d.open, d.opened_at, d.close_at = false, nil, nil
  return true
end

-- Ends the trigger pulse and closes the doors door_close_delay s after it.
function M.update(b, now, idx, relays, cfg)
  if b.pulse ~= nil and now >= b.pulse.ends_at then
    for _, k in ipairs(b.pulse.keys) do
      for _, r in ipairs(idx.by_key[k].relays) do set_all(relays[r], false) end
    end
    for i in pairs(b.pulse.bays) do
      if #idx.bays[i].doors > 0 and b.doors[i].open then
        b.doors[i].close_at = now + setting(cfg, "door_close_delay")
      end
    end
    b.pulse = nil
  end
  if b.pulse == nil then
    for i, d in ipairs(b.doors) do
      if d.close_at ~= nil and now >= d.close_at then M.close_doors(b, idx, i, relays) end
    end
  end
end

-- Mark the bombs of bay (or of every bay) loaded again.
function M.reload(b, idx, bay)
  if b.pulse ~= nil then return nil, "drop in progress" end
  for _, s in ipairs(idx.slots) do
    if bay == nil or s.bay == bay then b.used[s.key] = nil end
  end
  return true
end

-- Every relay a bay switches (doors and triggers), for the start-up check.
function M.relay_names(idx)
  local names = {}
  for _, bay in ipairs(idx.bays) do
    for _, d in ipairs(bay.doors) do names[#names + 1] = d.relay end
  end
  for _, s in ipairs(idx.slots) do
    for _, r in ipairs(s.relays) do names[#names + 1] = r end
  end
  return names
end

M.set_doors = set_doors
M.set_all = set_all

return M
