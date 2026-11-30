-- Flare dispensers: the ship profile's flare relays (cfg.flares), fired in
-- turn. While a run is active, every game tick the next relay is switched
-- on (all six sides) and the one switched on the tick before is switched
-- off; a single relay alternates on and off. tick(now) is called once per
-- game tick by the flight program's own flare task (ap/flight.lua).
local M = {}
M.__index = M

local SIDES = { "top", "bottom", "left", "right", "front", "back" }

-- names: relay names, in firing order.
function M.new(names)
  return setmetatable({
    names = names or {},
    relays = {},    -- relay name -> wrapped relay (nil when missing)
    until_t = nil,  -- the run ends at this time; nil = not running
    lit = nil,      -- index of the relay switched on last tick (several relays)
    on = false,     -- single relay: its output now
  }, M)
end

function M:set_relays(relays)
  self.relays = relays or {}
end

local function out(relay, value)
  if relay then
    for _, side in ipairs(SIDES) do pcall(relay.setOutput, side, value) end
  end
end

function M:active()
  return self.until_t ~= nil
end

-- Fire for seconds from now (a running run is replaced). Returns false when
-- the ship has no flare relays.
function M:run(now, seconds)
  if #self.names == 0 then return false end
  self.until_t = now + seconds
  return true
end

-- Every flare relay off; the run ends.
function M:stop()
  for _, name in ipairs(self.names) do out(self.relays[name], false) end
  self.until_t, self.lit, self.on = nil, nil, false
end

-- One game tick.
function M:tick(now)
  if self.until_t == nil then return end
  if now >= self.until_t then
    self:stop()
    return
  end
  local n = #self.names
  if n == 1 then
    self.on = not self.on
    out(self.relays[self.names[1]], self.on)
  else
    local prev = self.lit
    local nxt = (prev or 0) % n + 1
    out(self.relays[self.names[nxt]], true)
    if prev then out(self.relays[self.names[prev]], false) end
    self.lit = nxt
  end
end

return M
