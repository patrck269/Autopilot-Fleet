-- Driver for Create Crafts & Additions electric motors (one RPM per motor,
-- setSpeed/getSpeed). Pacing rules of service():
--   * RPM clamped to the motor cap and rounded to an integer
--   * each motor is written at most every min_interval[group] seconds
--     (fast_interval[group] while self.fast[group] is set: the levelling
--     asks for it), and changes smaller than deadband[group] are skipped
--   * each group (lift corners, RCS corners, pushers) is written as one
--     batch: the motors turning down go first, then the ones turning up, each
--     on consecutive ticks, so the hull never runs on a stray corner or a
--     lone pusher
--   * the lift goes first, then the largest weighted need
--   * kill() bypasses pacing so zero goes out immediately
local util = require("ap.util")
local base = require("ap.bank")

local M = setmetatable({}, { __index = base })
M.__index = M
M.GETTER = "getSpeed"

-- Seconds between writes to one motor of group.
local function interval(self, group)
  local fast = self.fast and self.fast[group] and self.cfg.fast_interval and self.cfg.fast_interval[group]
  return fast or self.cfg.min_interval[group]
end

-- Next value to write for channel c, or nil.
-- in_batch: candidate for a coordinated batch, so ignore deadband and check
-- the whole batch's interval eligibility in group_due before starting it.
function M:next_value(c, now, in_batch)
  if c.desired == nil or c.dev == nil then return nil end
  local have = c.applied
  if self.urgent and c.desired == 0 and have ~= 0 then return 0 end
  -- Another flight computer on this ship keeps control (lower ID).
  if self.locked then return nil end
  local want = c.desired
  if have == want then return nil end
  if not in_batch and now - c.last_write + 1e-6 < interval(self, c.group) then return nil end
  if have == nil then
    -- Unknown motor state (getSpeed failed): write the target as is.
    return want
  end
  local delta = want - have
  -- Deadband only between two running speeds: starting or stopping is always
  -- written. DEBUG (self.exact) writes exactly what it asks for.
  local deadband = (c.group == "lift" and self.fine_lift) and self.cfg.lift_fine or self.cfg.deadband[c.group]
  if not in_batch and not self.exact and want ~= 0 and have ~= 0 and math.abs(delta) < deadband then
    return nil
  end
  local slew = self.cfg.slew[c.group]
  local v = have + util.clamp(delta, -slew, slew)
  -- Reversing: stop at 0 on the way through, and never spend a write
  -- interval on a residue short of 0 (884 -> 484 -> 84 -> 0 -> -400).
  if have ~= 0 and want ~= 0 and util.sign(want) ~= util.sign(have) and math.abs(v) < slew / 2 then v = 0 end
  if have ~= 0 and v ~= 0 and util.sign(v) ~= util.sign(have) then v = 0 end
  return v
end

local function write(self, c, v, now)
  c.last_write = now
  c.writes = c.writes + 1
  local ok, err = pcall(c.dev.setSpeed, v * c.sign)
  -- setSpeed yields on the server thread. Pace from completion, not from
  -- the stale timestamp captured before that yield.
  c.last_write = math.max(now, self.clock())
  if ok then
    c.applied = v
    c.fault = nil
  else
    -- The motor still turns at its last known RPM: keep slewing from there.
    c.fault = tostring(err)
  end
  return c.id
end

-- The writes for group name to make now, or nil: { id =, v = } for the
-- motors turning down (or, if none, the ones turning up). On the fast lift
-- cadence (no helm) the lift takes both in one batch, down first: the
-- levelling moves one end up and the other down, and with the up corners
-- left for a later batch they waited as long as any corner kept turning
-- down (in the model a helm-less hull's bow corners sat unwritten for 8 s
-- and it swung over). Every member must be
-- ready before any is written, preserving both cadence and paired motion.
function M:group_due(name, now)
  local due = false
  local down, up = {}, {}
  for _, id in ipairs(self.lay.groups[name]) do
    local c = self.ch[id]
    if self:next_value(c, now) ~= nil then due = true end
    local v = self:next_value(c, now, true)
    if v ~= nil then
      local list = math.abs(v) < math.abs(c.applied or 0) and down or up
      list[#list + 1] = { id = id, v = v }
    end
  end
  if not due then return nil end
  local list = #down > 0 and down or up
  if name == "lift" and #down > 0 and self.fast and self.fast.lift then
    for _, w in ipairs(up) do list[#list + 1] = w end
  end
  if #list == 0 then return nil end
  for i, w in ipairs(list) do
    local c = self.ch[w.id]
    -- Each peripheral write occupies at least one server tick. Check each
    -- member's earliest write slot, not all members against the first slot.
    if now + (i - 1) * 0.05 - c.last_write + 1e-6 < interval(self, name) then return nil end
  end
  return list
end

-- Write at most one motor. Returns the channel id written, or nil.
-- setSpeed runs on the server thread, so in game this call yields.
function M:service(now)
  self:spin(now)
  -- Emergency zeros first. A motor whose write fails is retried every 0.5 s
  -- without holding up the others.
  if self.urgent then
    local pending = false
    for _, id in ipairs(self.lay.order) do
      local c = self.ch[id]
      if c.dev and c.applied ~= 0 and c.desired == 0 then
        if now - (c.kill_at or -math.huge) >= 0.5 then
          c.kill_at = now
          return write(self, c, 0, now)
        end
        pending = true
      end
    end
    self.urgent = pending
  end

  -- A running group batch goes on, one motor per tick, with the values
  -- chosen when it started, so motors that move together stay equal.
  while #self.batch > 0 do
    local w = self.batch[1]
    local c = self.ch[w.id]
    if c.dev and c.desired ~= nil and c.applied ~= w.v then
      if now - c.last_write + 1e-6 < interval(self, c.group) then return nil end
      table.remove(self.batch, 1)
      return write(self, c, w.v, now)
    end
    table.remove(self.batch, 1)
  end

  -- Otherwise the lift, then the largest weighted need. A lift trim (no
  -- corner moving by lift_priority RPM) waits its turn like the others:
  -- holding altitude closed-loop trims the lift often, and fine trims
  -- jumping the queue would starve the pushers. Nor may a lift step: a
  -- group kept waiting starve s goes first (the levelling writes the
  -- corners every 0.5 s, and without this the pushers waited, a 35 m/s
  -- stop took 17 s).
  self.due_since = self.due_since or {}
  local best, best_need, best_name = nil, -1, nil
  for _, name in ipairs({ "lift", "rcs", "thrust" }) do
    local list = self:group_due(name, now)
    if list then
      self.due_since[name] = self.due_since[name] or now
      local need, step = 0, 0
      for _, w in ipairs(list) do
        local c = self.ch[w.id]
        need = math.max(need, math.abs((c.desired or 0) - (c.applied or 0)) / c.cap * self.cfg.weight[name])
        step = math.max(step, math.abs(w.v - (c.applied or 0)))
      end
      if name == "lift" and step >= self.cfg.lift_priority then need = need + 1000 end
      if name ~= "lift" and now - self.due_since[name] >= self.cfg.starve then need = need + 2000 end
      if need > best_need then best, best_need, best_name = list, need, name end
    else
      self.due_since[name] = nil
    end
  end
  if not best then return nil end
  self.due_since[best_name] = nil
  self.batch = {}
  for i = 2, #best do self.batch[#self.batch + 1] = best[i] end
  local first = best[1]
  return write(self, self.ch[first.id], first.v, now)
end

function M:snapshot(now)
  local out = {}
  for _, id in ipairs(self.lay.order) do
    local c = self.ch[id]
    out[id] = {
      label = c.label,
      cap = c.cap,
      des = c.desired,
      app = c.applied,
      writes = c.writes,
      fault = c.fault,
      present = c.dev ~= nil,
    }
  end
  return out
end

-- Warnings about the motors for the displays.
function M:alerts(now)
  local list = {}
  for _, id in ipairs(self.lay.order) do
    local c = self.ch[id]
    if c.dev == nil and c.applied ~= nil then
      list[#list + 1] = string.format("LOST %s AT %.0f RPM", c.label, c.applied)
    elseif c.dev == nil then
      list[#list + 1] = "MISSING " .. c.label
    end
    if c.fault then list[#list + 1] = c.label .. " WRITE FAILED" end
  end
  return list
end

return M
