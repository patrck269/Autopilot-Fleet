-- Eureka anchor on a redstone relay (profile: anchor = { relay = <name>,
-- on_signal = true }). A powered Eureka anchor makes the ship static: VS
-- stops moving it until the anchor is unpowered. 'anchor' drops a flying
-- mode to STBY (the lift left as it is, nothing learned) and sets the
-- relay to on_signal on all six sides; the flying modes are refused while
-- it holds. 'anchor off' sets the relay back and, with the lift turning,
-- takes over in HOVER at the height the ship is at. The relay's output is
-- the state: it is read back whenever the relay is wrapped (start-up, a
-- peripheral attached). The relay is wrapped by ap/weapons.lua.
local util = require("ap.util")
local autopilot = require("ap.autopilot")

local M = {}
M.__index = M

local SIDES = { "top", "bottom", "left", "right", "front", "back" }

-- cfg: full config (cfg.anchor or nil). ap: the autopilot; ap.anchored is
-- the state.
function M.new(cfg, ap)
  return setmetatable({ c = cfg.anchor, debug_rpm = cfg.debug_rpm, ap = ap, relay = nil }, M)
end

local function on_signal(c)
  return c.on_signal ~= false
end

-- The wrapped relay (nil when missing); a present relay's output is read
-- back as the anchor's state.
function M:set_relay(relay)
  self.relay = relay
  if relay and relay.getOutput then
    local ok, out = pcall(relay.getOutput, SIDES[1])
    if ok then self.ap.anchored = out == on_signal(self.c) end
  end
end

local function write(self, value)
  for _, side in ipairs(SIDES) do pcall(self.relay.setOutput, side, value) end
end

-- 'anchor_on' / 'anchor_off'. s: latest telemetry. Returns ok, text.
function M:command(c, s)
  local cfg = self.c
  if not cfg then return false, "no anchor on this ship" end
  if not self.relay then return false, "anchor relay " .. cfg.relay .. " missing" end
  local ap = self.ap
  if c == "anchor_on" then
    if autopilot.FLYING[ap.mode] then ap:engage("STBY", s) end
    write(self, on_signal(cfg))
    ap.anchored = true
    ap:log("ANCHORED")
    return true, "anchored"
  end
  write(self, not on_signal(cfg))
  ap.anchored = false
  ap:log("ANCHOR RELEASED")
  -- The lift still turning: the ship is in the air, hold it there.
  if s and ap.mode == "STBY" and math.abs(ap.lift_now) > self.debug_rpm then
    ap.tgt.alt = util.round(s.y)
    ap:engage("HOVER", s)
    return true, "anchor released: HOVER at Y " .. util.fmt(ap.tgt.alt)
  end
  return true, "anchor released"
end

return M
