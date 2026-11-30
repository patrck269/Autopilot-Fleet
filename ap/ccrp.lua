-- Precision drop (CCRP): one bomb (or one nuke), released exactly over a
-- target block. The ship is moved by translation alone (the docking hold,
-- ap/nav.lua) until the chosen slot hangs over the target, then waits there:
-- the bomb leaves the hull at standstill, so no lead is applied.
--
-- The slot's world position comes from the bay origin (shipyard block of
-- its x = 0, y = 0 slot) plus the slot's x along the hull's starboard axis
-- and y along its stern axis, plus the block centre (0.5, 0.5, 0.5),
-- through CC:VS transformPositionToWorld. Each control step the held point
-- is the target centre minus the slot's offset from the ship's position.
--   POSITIONING  moving the slot over the target
--   READY        slot within tolerance, ground speed <= max_speed, level
--   RELEASED     the slot went; the hold goes on
-- 'ccrp arm' opens the doors (a nuke also needs 'ccrp confirm'); armed,
-- once READY has held settle s and the bay is ready, the slot is released
-- (a nuke through the flare sequence, ap/bombbay.lua).
local util = require("ap.util")
local bombs = require("ap.bombs")

local M = {}
M.__index = M

-- cfg: full config. ap: the autopilot. tel: telemetry (to_world, forward).
function M.new(cfg, ap, tel)
  return setmetatable({
    cfg = cfg, c = cfg.ccrp, ap = ap, tel = tel,
    state = "OFF",
    bay = nil,       -- bay number
    key = nil,       -- slot key
    nuke = false,
    armed = false,
    confirm_until = nil, -- nuke: 'ccrp confirm' accepted until then
    ready_since = nil,
    err = nil,       -- horizontal distance slot -> aim point (blocks)
    d = nil,         -- { x, z }: slot minus aim point
    legs = nil,      -- the docking leg list NAV is flying for us
  }, M)
end

function M:active()
  return self.state ~= "OFF"
end

-- Slot position in shipyard coordinates (block centre).
function M:shipyard(bayi, slot, bay)
  local o = bay.idx.bays[bayi].origin
  local up = self.cfg.frame.up
  local f = self.tel.forward or self.cfg.frame.forward
  local r = util.cross(f, up)
  return {
    x = o.x + slot.x * r.x - slot.y * f.x + 0.5,
    y = o.y + slot.x * r.y - slot.y * f.y + 0.5,
    z = o.z + slot.x * r.z - slot.y * f.z + 0.5,
  }
end

-- World position of the chosen slot, or nil.
function M:slot_world(bay)
  local sl = bay.idx.by_key[self.key]
  return self.tel.to_world(self:shipyard(self.bay, sl, bay))
end

function M:off(why)
  if self.state ~= "OFF" and why then self.ap:log(why) end
  self.state, self.armed, self.confirm_until, self.ready_since = "OFF", false, nil, nil
  self.legs = nil
end

-- Bay number for a precision drop: the named one, or the first bay with an
-- origin that has a slot of kind left. Returns bay number, or nil, reply.
local function pick_bay(bay, name, kind)
  local idx = bay.idx
  if name ~= nil then
    local i = bombs.find_bay(idx, name)
    if not i then return nil, "no bay named " .. tostring(name) end
    if not idx.bays[i].origin then return nil, "bay " .. idx.bays[i].name .. " has no origin: precision drop unavailable" end
    return i
  end
  local first_origin
  for i, b in ipairs(idx.bays) do
    if b.origin then
      first_origin = first_origin or i
      local left = kind == "nuke" and bay:nuke_slot(i)
        or (kind ~= "nuke" and #bombs.available(bay.b, idx, bay.relays, { [i] = true }) > 0)
      if left then return i end
    end
  end
  if first_origin then return first_origin end
  local first = idx.bays[1]
  return nil, "bay " .. (first and first.name or "?") .. " has no origin: precision drop unavailable"
end

-- 'ccrp [nuke] [bay]'. bay: ap/bombbay.lua object (nil: no bays).
function M:start(v, s, now, bay)
  local ap = self.ap
  if bay == nil then return false, "no bomb bay on this ship" end
  local tgt = ap.target
  if not tgt then return false, "no target: type 'target X Z [Y]' first" end
  if s == nil then return false, "no telemetry" end
  v = type(v) == "table" and v or {}
  local hold
  if ap.mode == "NAV" then
    hold = ap.nav:hold_point()
    if not hold then return false, "ccrp needs HOVER or a NAV stop" end
  elseif ap.mode ~= "HOVER" then
    return false, "ccrp needs HOVER or a NAV stop"
  end
  local kind = v.nuke and "nuke" or "bomb"
  local bi, err = pick_bay(bay, v.bay, kind)
  if not bi then return false, err end
  local key
  if kind == "nuke" then
    local sl = bay:nuke_slot(bi)
    if not sl then return false, "no nuke left in bay " .. bay.idx.bays[bi].name end
    key = sl.key
  else
    local pick = bombs.select(bay.idx, bombs.available(bay.b, bay.idx, bay.relays, { [bi] = true }), 1)
    if not pick then return false, "no bombs left in bay " .. bay.idx.bays[bi].name end
    key = pick[1]
  end
  self.bay, self.key, self.nuke = bi, key, kind == "nuke"
  if not self:slot_world(bay) then return false, "precision drop needs the CC:VS ship position API" end
  local p = {
    x = s.x, z = s.z,
    y = hold and hold.y or ap.tgt.alt or util.round(s.y),
    brg = hold and hold.brg or ap.tgt.brg or util.round(s.hdg) % 360,
    name = "ccrp",
  }
  local ok, text = ap:start_nav({ p }, s, true)
  if not ok then return false, text end
  self.legs = ap.nav.active
  self.state, self.armed, self.confirm_until, self.ready_since = "POSITIONING", false, nil, nil
  self:aim(s, bay)
  ap:log("CCRP " .. key)
  return true, "CCRP " .. key .. (self.nuke and " (NUKE)" or "") .. ": positioning over " ..
    util.fmt(tgt.x, 0) .. " " .. util.fmt(tgt.z, 0)
end

-- 'ccrp arm': open the doors; a nuke waits for 'ccrp confirm'.
function M:arm(now, bay)
  if self.state == "OFF" then return false, "ccrp is off: type 'ccrp' first" end
  if self.state == "RELEASED" then return false, "ccrp released: type 'ccrp' for the next" end
  if #bay.idx.bays[self.bay].doors > 0 then
    if not bombs.doors_present(bay.idx, self.bay, bay.relays) then return false, "doors relay missing" end
    bombs.open_doors(bay.b, now, bay.idx, self.bay, bay.relays)
  end
  if self.nuke then
    self.confirm_until = now + bay.cfg.nuke_confirm
    return true, "type 'ccrp confirm' within " .. bay.cfg.nuke_confirm .. " s"
  end
  self.armed = true
  self.ap:log("CCRP ARMED")
  return true, "CCRP armed: release over the target"
end

function M:confirm(now)
  if not (self.confirm_until and now <= self.confirm_until and self.state ~= "OFF") then
    return false, "no ccrp waiting for confirmation"
  end
  self.confirm_until = nil
  self.armed = true
  self.ap:log("CCRP ARMED (NUKE)")
  return true, "CCRP armed: nuclear release over the target"
end

-- Refresh the held point and the slot's miss from the aim point.
function M:aim(s, bay)
  local tgt = self.ap.target
  local pw = self:slot_world(bay)
  if not pw or not tgt then
    self.err, self.d = nil, nil
    return false
  end
  local ax, az = tgt.x + 0.5, tgt.z + 0.5
  self.d = { x = pw.x - ax, z = pw.z - az }
  self.err = math.sqrt(self.d.x * self.d.x + self.d.z * self.d.z)
  if self.state ~= "RELEASED" then
    local leg = self.legs and self.legs[1]
    if leg then leg.x, leg.z = ax - (pw.x - s.x), az - (pw.z - s.z) end
  end
  return true
end

-- READY conditions now.
function M:ready(s)
  local c = self.c
  return self.err ~= nil and self.err <= c.tolerance and s.gs <= c.max_speed
    and math.abs(s.pitch) <= 2 and math.abs(s.roll) <= 2
end

-- The release: its event, state RELEASED, disarmed.
function M:released()
  local d = self.release_d or self.d or { x = 0, z = 0 }
  self.release_d = nil
  self.ap:log(string.format("CCRP RELEASED %s %.2f %.2f", self.key, d.x, d.z))
  self.state, self.armed, self.ready_since = "RELEASED", false, nil
end

-- One control step (before the bay's update).
function M:step(s, now, bay)
  if self.state == "OFF" then return end
  local ap = self.ap
  if ap.mode ~= "NAV" or ap.nav.active ~= self.legs or ap.target == nil then
    self:off("CCRP ENDED")
    return
  end
  if self.confirm_until and now > self.confirm_until then self.confirm_until = nil end
  if not self:aim(s, bay) then
    self:off("CCRP ENDED: NO SLOT POSITION")
    return
  end
  if self.state == "RELEASED" then return end
  -- A nuclear release in progress: the bay's sequence decides.
  local n = bay.nuke
  if self.nuke and n and n.ccrp then
    if n.state == "RELEASED" then
      n.ccrp = nil
      self:released()
      return
    elseif n.state ~= "FLARES" then
      n.ccrp = nil
      self.armed = false
    end
  end
  if self:ready(s) then
    self.state = "READY"
    self.ready_since = self.ready_since or now
  else
    self.state = "POSITIONING"
    self.ready_since = nil
  end
  if not self.armed or (n and n.ccrp and n.state == "FLARES") then return end
  if self.state ~= "READY" or now - self.ready_since < self.c.settle then return end
  if bay:release_reason(self.key, now, s) then return end
  if self.nuke then
    bay:start_nuke(self.key, now, function()
      if self.state ~= "READY" then return "not READY" end
      self.release_d = { x = self.d.x, z = self.d.z }
      return nil
    end)
    bay.nuke.ccrp = true
  else
    bay:release_slot(self.key, now, s)
    self:released()
  end
end

function M:alerts()
  if self.armed then return { "CCRP ARMED: AUTO RELEASE" } end
  return {}
end

function M:status(bay)
  return {
    state = self.state,
    bay = self.bay and bay and bay.idx.bays[self.bay].name or nil,
    slot = self.key, nuke = self.nuke, armed = self.armed,
    confirm = self.confirm_until ~= nil,
    err = self.state ~= "OFF" and self.err or nil,
    target = self.ap.target,
  }
end

return M
