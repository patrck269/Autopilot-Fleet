-- Actuator bank: one channel per actuator of the ship's layout (the lift,
-- RCS and rear thrust props), each driven by one peripheral.
--
-- The flight loop only records desired RPM (set); the writer coroutine calls
-- service(), which writes at most one actuator per call: the peripheral call
-- runs on the server thread and stalls for a tick. How writes are paced and
-- ordered depends on the hardware, so service() and its helpers live in the
-- driver the ship profile names (ap/drivers/motor.lua for electric motors,
-- ap/drivers/rsc.lua for rotation speed controllers). This file holds what
-- both share: the channels, the modelled prop spin and the group views.
local util = require("ap.util")
local layout = require("ap.layout")

local M = {}
M.__index = M

local RCS = { "bow_port", "bow_stbd", "stern_port", "stern_stbd" }

local CORNER_NAME = {
  bow_port = "BOW PORT", bow_stbd = "BOW STBD", stern_port = "STRN PORT", stern_stbd = "STRN STBD",
}
M.CORNER_NAME = CORNER_NAME

-- Label prefix of an RCS corner per driver (followed by the peripheral number).
local PREFIX = { motor = "R", rsc = "RSC" }

-- Use the RCS layout found by an RCS check: map[corner] = peripheral name of
-- the actuator whose props really sit at that corner. Changes cfg in place
-- (call before wrapping devices). Returns true if anything moved.
function M.apply_layout(cfg, map)
  if type(map) ~= "table" then return false end
  local known = {}
  for _, id in ipairs(RCS) do known[cfg.actuators[id].name] = true end
  for _, id in ipairs(RCS) do
    if type(map[id]) ~= "string" or not known[map[id]] then return false end
  end
  local moved = false
  for _, id in ipairs(RCS) do
    local c = cfg.actuators[id]
    if c.name ~= map[id] then moved = true end
    c.name = map[id]
    c.label = (PREFIX[cfg.driver] or "R") .. (map[id]:match("(%d+)$") or "?") .. " " .. CORNER_NAME[id]
  end
  return moved
end

-- devices: map channel -> wrapped peripheral (nil when missing).
-- clock: time source for pacing after a yielding write (default os.clock).
-- The bank's methods come from the driver, which inherits these.
function M.new(cfg, devices, clock)
  local driver = require("ap.drivers." .. cfg.driver)
  local self = setmetatable({
    cfg = cfg.actuator,
    clock = clock or os.clock,
    lay = layout.of(cfg),
    ch = {},
    urgent = false,
    locked = false, -- another flight computer drives this ship: write nothing
    batch = {},     -- writes still to make in the running group batch
  }, driver)
  for _, id in ipairs(self.lay.order) do
    local c = cfg.actuators[id]
    self.ch[id] = {
      id = id,
      name = c.name,
      label = c.label,
      cap = c.cap,
      sign = c.sign or 1,
      group = self.lay.group_of[id],
      dev = devices[id],
      applied = nil,  -- last RPM known to be on the actuator
      desired = nil,  -- nil = leave the actuator alone
      last_write = -math.huge,
      writes = 0,
      fault = nil,
      prop = nil,     -- modelled spin of the props behind it (RPM)
    }
  end
  if driver.init then driver.init(self, cfg) end
  return self
end

-- Read the current speeds so the first writes slew from where the ship is.
-- With only set, just that channel (an actuator that came back).
function M:seed(only)
  local getter = self.GETTER
  for _, id in ipairs(self.lay.order) do
    local c = self.ch[id]
    if (only == nil or id == only) and c.dev and c.dev[getter] then
      local ok, v = pcall(c.dev[getter])
      if ok and util.finite(v) then
        c.applied = util.round(v * c.sign)
        c.prop = c.applied -- assume a running ship's props are already at speed
      end
    end
  end
end

-- dev nil: the actuator is gone. Its last RPM stays in applied (a cut
-- control line leaves it spinning), so the model keeps counting its push.
function M:set_device(id, dev)
  local c = self.ch[id]
  c.dev = dev
  if dev == nil then c.fault = nil end
end

-- Is any actuator of group name gone?
function M:group_lost(name)
  for _, id in ipairs(self.lay.groups[name]) do
    if self.ch[id].dev == nil then return true end
  end
  return false
end

function M:set(id, rpm)
  local c = self.ch[id]
  if rpm == nil then
    c.desired = nil
    return
  end
  if not util.finite(rpm) then rpm = 0 end
  c.desired = util.clamp(util.round(rpm), -c.cap, c.cap)
end

-- Emergency: every actuator to zero, ignoring pacing.
function M:kill()
  for _, id in ipairs(self.lay.order) do
    self.ch[id].desired = 0
    self.ch[id].kill_at = nil
  end
  self.urgent = true
  self.batch = {}
end

function M:applied(id)
  return self.ch[id].applied or 0
end

-- Advance the modelled prop spin to time now. Clockwork's propeller bearing
-- (PropellerBearingBlockEntity.tick) moves its spin half way to the target
-- each tick, at most 32 RPM per tick: 2000 RPM takes about 3.1 s.
function M:spin(now)
  local t = self.spin_t or now
  local steps = math.min(200, math.floor((now - t) / 0.05 + 1e-6))
  if steps <= 0 and self.spin_t then return end
  self.spin_t = (self.spin_t or now) + steps * 0.05
  local slew = self.cfg.prop_slew
  for _, id in ipairs(self.lay.order) do
    local c = self.ch[id]
    local target = c.applied or 0
    local p = c.prop or target
    for _ = 1, steps do
      p = p + util.clamp((target - p) / 2, -slew, slew)
    end
    c.prop = p
  end
end

-- Modelled RPM the props behind actuator id are really turning at.
function M:prop(id, now)
  if now then self:spin(now) end
  return self.ch[id].prop or self.ch[id].applied or 0
end

-- One collective RPM for a group: the RPM that, on every actuator of the
-- group, makes the same total force (mean of rpm|rpm|). With now: the
-- modelled prop spin; without: the RPM on the actuators.
function M:effective(group, now)
  local ids = self.lay.groups[group]
  local sum = 0
  for _, id in ipairs(ids) do
    -- An actuator found dead (self.dead, damage tolerance) makes no force.
    if not (self.dead and self.dead[id]) then
      local v = now and self:prop(id, now) or self:applied(id)
      sum = sum + util.ssq(v)
    end
  end
  return util.ssqrt(sum / #ids)
end

-- Measured overstress of the drive network (nothing turns). Only drivers
-- with a stress gauge know; the others never are.
function M:overstressed()
  return false
end

return M
