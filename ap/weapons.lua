-- Weapons on the flight computer: the bomb bays (ap/bombbay.lua), flares
-- (ap/flares.lua), the target, precision drops (ap/ccrp.lua) and rocket
-- attacks (ap/rockets.lua); also the anchor (ap/anchor.lua). Owns every
-- relay of the ship profile. The flight program calls command() for the
-- commands in COMMANDS, step() every control step, tick() every game tick
-- (flares) and status().
local util = require("ap.util")
local bombbay = require("ap.bombbay")
local flaresmod = require("ap.flares")
local ccrpmod = require("ap.ccrp")
local rocketsmod = require("ap.rockets")
local anchormod = require("ap.anchor")

local M = {}
M.__index = M

-- Commands handled here instead of by the autopilot.
M.COMMANDS = {
  doors = true, drop = true, salvo = true, reload = true,
  nuke = true, nuke_confirm = true, flare = true,
  target = true, target_clear = true,
  ccrp = true, ccrp_arm = true, ccrp_confirm = true, ccrp_off = true,
  rockets = true, rockets_arm = true, rockets_off = true, rocket_trim = true,
  anchor_on = true, anchor_off = true,
}
local BAY = { doors = true, drop = true, salvo = true, reload = true, nuke = true, nuke_confirm = true }

-- cfg: full config. P: peripheral API. store: ap/store.lua. ap: the
-- autopilot. tel: telemetry.
function M.new(cfg, P, store, ap, tel)
  local log = function(text) ap:log(text) end
  local self = setmetatable({
    cfg = cfg, P = P, ap = ap, tel = tel,
    bay = #cfg.bays > 0 and bombbay.new(cfg, P, store, log) or nil,
    flares = flaresmod.new(cfg.flares),
    ccrp = ccrpmod.new(cfg, ap, tel),
    rockets = rocketsmod.new(cfg, ap),
    anchor = anchormod.new(cfg, ap),
    relays = {}, -- flare, pod and anchor relays: name -> wrapped (nil when missing)
  }, M)
  if self.bay then self.bay.flares = self.flares end
  return self
end

-- Wrap every weapon relay; a missing one (or another block type) is nil.
function M:scan()
  if self.bay then self.bay:scan() end
  local P = self.P
  local names = {}
  for _, r in ipairs(self.cfg.flares) do names[#names + 1] = r end
  for _, p in ipairs(self.cfg.pods) do names[#names + 1] = p.relay end
  if self.cfg.anchor then names[#names + 1] = self.cfg.anchor.relay end
  self.relays = {}
  for _, name in ipairs(names) do
    local present = P.isPresent(name)
    if present and P.hasType then
      local ok, yes = pcall(P.hasType, name, "redstone_relay")
      present = ok and yes == true
    elseif present then
      present = P.getType(name) == "redstone_relay"
    end
    self.relays[name] = present and P.wrap(name) or nil
  end
  self.flares:set_relays(self.relays)
  self.rockets:set_relays(self.relays)
  if self.cfg.anchor then self.anchor:set_relay(self.relays[self.cfg.anchor.relay]) end
end

-- Nothing firing or open after a restart (the anchor stays as it is).
function M:safe()
  if self.bay then self.bay:safe() end
  self.flares:stop()
  self.rockets:safe()
end

local function target_text(t)
  return string.format("target %s %s%s", util.fmt(t.x, 0), util.fmt(t.z, 0), t.y and (" Y " .. util.fmt(t.y, 0)) or "")
end

-- Handle a weapon command. s: latest telemetry. Returns ok, text.
function M:command(c, v, s, now)
  local ap = self.ap
  if BAY[c] then
    if not self.bay then return false, "no bomb bay on this ship" end
    if (c == "nuke" or c == "nuke_confirm") and self.ccrp:active() and self.ccrp.nuke then
      return false, "precision nuke active: ccrp off first"
    end
    return self.bay:command(c, v, s, now)
  elseif c == "flare" then
    if #self.cfg.flares == 0 then return false, "no flare relays on this ship" end
    local n = v == nil and 2 or v
    if not util.finite(n) or n <= 0 or n > 10 then return false, "flare: 0 to 10 seconds" end
    self.flares:run(now, n)
    ap:log("FLARES " .. util.fmt(n, 1))
    return true, "flares for " .. util.fmt(n, 1) .. " s"
  elseif c == "target" then
    if type(v) ~= "table" or not (util.finite(v.x) and util.finite(v.z)) or (v.y ~= nil and not util.finite(v.y)) then
      return false, "target X Z [Y] | target clear"
    end
    ap.target = { x = math.floor(v.x), z = math.floor(v.z), y = v.y and math.floor(v.y) or nil }
    ap:log(target_text(ap.target):upper())
    return true, target_text(ap.target)
  elseif c == "target_clear" then
    ap.target = nil
    self.ccrp:off("CCRP ENDED: TARGET CLEARED")
    return true, "target cleared"
  elseif c == "ccrp" then
    if self.rockets:active() then return false, "rocket attack active: rockets off first" end
    if self.bay and self.bay:nuke_running() then return false, "nuke sequence running" end
    return self.ccrp:start(v, s, now, self.bay)
  elseif c == "ccrp_arm" then
    if not self.bay then return false, "no bomb bay on this ship" end
    return self.ccrp:arm(now, self.bay)
  elseif c == "ccrp_confirm" then
    return self.ccrp:confirm(now)
  elseif c == "ccrp_off" then
    self.ccrp:off("CCRP OFF")
    return true, "ccrp off"
  elseif c == "rockets" or c == "rockets_arm" or c == "rockets_off" or c == "rocket_trim" then
    if c == "rockets" and self.ccrp:active() then return false, "precision drop active: ccrp off first" end
    return self.rockets:command(c, v, s, now)
  elseif c == "anchor_on" or c == "anchor_off" then
    return self.anchor:command(c, s)
  end
  return false, "unknown weapon command " .. tostring(c)
end

-- One control step: precision drop, rocket attack, then the bays (pulses,
-- doors, the nuclear sequence).
function M:step(s, now)
  if self.bay then self.ccrp:step(s, now, self.bay) end
  self.rockets:step(s, now)
  if self.bay then self.bay:update(now, s) end
end

-- One game tick (the flight program's flare task).
function M:tick(now)
  self.flares:tick(now)
end

function M:alerts()
  return self.ccrp:alerts()
end

-- Displays: { bays, ccrp, rockets, target, flares }.
function M:status(now, s)
  return {
    bays = self.bay and self.bay:status(now, s and s.y) or nil,
    ccrp = self.ccrp:status(self.bay),
    rockets = #self.cfg.pods > 0 and self.rockets:status() or nil,
    target = self.ap.target,
    flares = #self.cfg.flares > 0 and { n = #self.cfg.flares, active = self.flares:active() } or nil,
  }
end

return M
