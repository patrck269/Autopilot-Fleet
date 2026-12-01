-- Rocket pods and gun batteries for an area attack (ships with four
-- independent lift corners and features.attitude). The pods are fixed to
-- the hull at their own angles (cfg.pods: { name, relay, yaw = deg to
-- starboard of the bow, pitch = deg above the deck, kind }); the hull is
-- turned and tilted so a pod group points along the launch elevation that
-- lands on the target, from where the ship hovers. Pods with equal yaw,
-- pitch and kind form a group and fire in turn.
--
-- Kinds (cfg.rockets.kinds, read from Warium 1.3.5's code): fire_spear (a
-- Fire Spear missile hardpoint), armor_peeler (a rocket pod with Armor
-- Peeler rockets), battle_cannon (a battle cannon breech with one barrel,
-- firing AP). Each is redstone-fired. Flight law per game tick: move by the
-- velocity, the velocity x drag, y velocity - gravity, the velocity x
-- boost; the round spawns `spawn` blocks ahead of the pod at `speed`
-- blocks/tick and is followed for `life` ticks (the rockets detonate then).
local util = require("ap.util")

local M = {}
M.__index = M

local SIDES = { "top", "bottom", "left", "right", "front", "back" }
local atan2 = math.atan2 or math.atan
local DEG = 180 / math.pi
-- Pod kinds; the default for a pod without one.
M.KINDS = { "fire_spear", "armor_peeler", "battle_cannon" }
M.DEFAULT_KIND = "fire_spear"
-- Words for a kind in commands.
M.KIND_WORDS = {
  spear = "fire_spear", fire_spear = "fire_spear",
  peeler = "armor_peeler", armor_peeler = "armor_peeler",
  cannon = "battle_cannon", battle_cannon = "battle_cannon",
}

local function kind_of(pod)
  return pod.kind or M.DEFAULT_KIND
end

-- One flight of kind k at elevation e (deg) in the vertical plane of the
-- shot. Returns the height at horizontal distance R (or nil when the round
-- does not get that far), the flight time to there (s), and the farthest
-- horizontal distance at which the path crosses height dh (or nil).
local function fly(k, e, R, dh)
  local ce, se = math.cos(e / DEG), math.sin(e / DEG)
  local x, y = k.spawn * ce, k.spawn * se
  local vx, vy = k.speed * ce, k.speed * se
  local at_r, t_r, cross
  for tick = 1, k.life do
    local nx, ny = x + vx, y + vy
    if at_r == nil and R and nx >= R and x < R then
      local f = (R - x) / (nx - x)
      at_r, t_r = y + f * (ny - y), (tick - 1 + f) / 20
    end
    if ny ~= y and (y - dh) * (ny - dh) <= 0 then
      local f = (dh - y) / (ny - y)
      local cx = x + f * (nx - x)
      if cross == nil or cx > cross then cross = cx end
    end
    x, y = nx, ny
    vx, vy = vx * k.drag, vy * k.drag
    vy = vy - k.gravity
    vx, vy = vx * k.boost, vy * k.boost
  end
  return at_r, t_r, cross
end

-- Launch elevation (deg) for kind k whose path passes horizontal distance
-- range * trim at height dh (blocks, + = above the pod): searched from +30
-- down to -80 deg in 0.25 deg steps, the first (flattest) hit refined by
-- bisection. hint: the last elevation for this attack (searched around
-- first). Returns { elevation, time, range, dh }, or nil and the largest
-- range reachable at this dh (0 when none).
function M.solve(k, range, dh, trim, hint)
  local R = range * (trim or k.range_trim)
  local function g(e)
    local h, t = fly(k, e, R, dh)
    if h == nil then return nil end
    return h - dh, t
  end
  local function bisect(hi, lo, ghi)
    for _ = 1, 24 do
      local mid = (hi + lo) / 2
      local gm = g(mid)
      if gm ~= nil and (gm > 0) == (ghi > 0) then hi, ghi = mid, gm else lo = mid end
    end
    local e = (hi + lo) / 2
    local _, t = g(e)
    if t == nil then e = hi; _, t = g(e) end
    return { elevation = e, time = t, range = range, dh = dh }
  end
  local function scan(top, bottom)
    local prev_e, prev_g
    local e = top
    while e >= bottom - 1e-9 do
      local ge = g(e)
      if ge ~= nil and ge == 0 then return { e = e } end
      if ge ~= nil and prev_g ~= nil and (ge > 0) ~= (prev_g > 0) then return { hi = prev_e, lo = e, ghi = prev_g } end
      prev_e, prev_g = e, ge
      e = e - 0.25
    end
    return nil
  end
  local found
  if hint then found = scan(math.min(30, hint + 1), math.max(-80, hint - 1)) end
  found = found or scan(30, -80)
  if found then
    if found.e then
      local _, t = g(found.e)
      return { elevation = found.e, time = t, range = range, dh = dh }
    end
    return bisect(found.hi, found.lo, found.ghi)
  end
  local best = 0
  local e = 30
  while e >= -80 - 1e-9 do
    local _, _, cross = fly(k, e, nil, dh)
    if cross and cross > best then best = cross end
    e = e - 0.25
  end
  return nil, best / (trim or k.range_trim)
end

-- cfg: full config. ap: the autopilot (bearing and attitude targets).
function M.new(cfg, ap)
  local trims = {}
  for _, kind in ipairs(M.KINDS) do trims[kind] = cfg.rockets.kinds[kind].range_trim end
  local self = setmetatable({
    cfg = cfg,
    rc = cfg.rockets,
    ap = ap,
    pods = cfg.pods or {},
    relays = {},
    trims = trims,   -- kind -> range trim for the session
    state = "OFF",   -- OFF | AIMING | READY | DONE
    armed = false,
    target = nil,    -- { x, z, y, radius, count }
    group = nil,     -- { name, kind, yaw, pitch, pods = { pod indices } }
    sol = nil,       -- last solution (+ brg, pitch, roll, group)
    shot = 0, fired = 0,
    next_pod = 1,    -- index into group.pods
    last_fire = {},  -- pod index -> time of its last pulse
    pulses = {},     -- pod index -> pulse end time
  }, M)
  return self
end

function M:set_relays(relays)
  self.relays = relays or {}
end

local function out(relay, value)
  if relay then
    for _, side in ipairs(SIDES) do pcall(relay.setOutput, side, value) end
  end
end

-- Every pod relay off.
function M:safe()
  for _, p in ipairs(self.pods) do out(self.relays[p.relay], false) end
  self.pulses = {}
end

function M:active()
  return self.state == "AIMING" or self.state == "READY"
end

-- Pod groups: pods with equal yaw, pitch and kind, in profile order.
function M:groups()
  local list, by = {}, {}
  for i, p in ipairs(self.pods) do
    local kind = kind_of(p)
    local key = tostring(p.yaw) .. "," .. tostring(p.pitch) .. "," .. kind
    if not by[key] then
      by[key] = { yaw = p.yaw, pitch = p.pitch, kind = kind, pods = {} }
      list[#list + 1] = by[key]
    end
    local g = by[key]
    g.pods[#g.pods + 1] = i
  end
  for _, g in ipairs(list) do
    local names = {}
    for j, i in ipairs(g.pods) do names[j] = self.pods[i].name end
    g.name = table.concat(names, "+")
  end
  return list
end

-- Hull tilt that points group g along elevation e: pitch, roll (deg).
local function tilt_for(g, e)
  local yaw = util.wrap180(g.yaw)
  if math.abs(yaw) <= 45 or math.abs(yaw) >= 135 then
    local sgn = math.cos(yaw / DEG) >= 0 and 1 or -1
    return (e - g.pitch) * sgn, 0
  end
  local sgn = math.sin(yaw / DEG) >= 0 and 1 or -1
  return 0, -(e - g.pitch) * sgn
end

-- The aim point of shot i of the attack (sunflower spread over the
-- radius), or the target itself for i = nil. Block centres.
function M:aim_point(i)
  local t = self.target
  local x, z = t.x + 0.5, t.z + 0.5
  if i then
    local r = t.radius * math.sqrt((i - 0.5) / t.count)
    local a = math.rad(i * 137.5)
    x, z = x + r * math.cos(a), z + r * math.sin(a)
  end
  return x, z
end

-- Solution from telemetry s to world point (x, z) at height y, for the
-- groups given (each with its own kind's flight law): the one needing the
-- least tilt. Returns sol (with brg, pitch, roll, group) or nil, reply.
function M:solve_for(s, x, z, y, groups)
  local dx, dz = x - s.x, z - s.z
  local range = math.sqrt(dx * dx + dz * dz)
  local dh = y - s.y
  local limit = self.cfg.attitude.max_tilt
  local best, best_need, rmax, tilt_need
  for _, gr in ipairs(groups) do
    local k = self.rc.kinds[gr.kind]
    local hint = self.sol and self.sol.group and self.sol.group.kind == gr.kind and self.sol.elevation or nil
    local sol, reach = M.solve(k, range, dh, self.trims[gr.kind], hint)
    if not sol then
      rmax = math.max(rmax or 0, reach)
    else
      local p, r = tilt_for(gr, sol.elevation)
      local need = math.max(math.abs(p), math.abs(r))
      if need > limit then
        tilt_need = math.min(tilt_need or need, need)
      elseif best == nil or need < best_need then
        sol.group, sol.pitch, sol.roll = gr, p, r
        best, best_need = sol, need
      end
    end
  end
  if not best then
    if tilt_need then
      return nil, string.format("solution needs %d deg of tilt (limit %d)", math.ceil(tilt_need), limit)
    end
    return nil, string.format("out of range: %d blocks, max %d from this height: close %d",
      math.floor(range), math.floor(rmax or 0), math.ceil(range - (rmax or 0)))
  end
  best.brg = util.wrap360((atan2(dx, -dz) * DEG) - best.group.yaw)
  return best
end

-- Point the hull for sol: bearing and held attitude.
function M:point(sol)
  local ap = self.ap
  ap.tgt.brg = sol.brg
  return ap:set_attitude(sol.pitch, sol.roll)
end

-- Leave the attack: pods off, back to level. why: event text or nil.
function M:off(why)
  local was = self.state
  self:safe()
  self.armed = false
  self.ap.aim_deadzone = nil
  if was == "AIMING" or was == "READY" then
    pcall(self.ap.set_attitude, self.ap, 0, 0)
    if why then self.ap:log(why) end
  end
  self.state = "OFF"
  self.sol = nil
end

-- Commands: rockets { x, z, y, radius, count, kind }, rockets_arm,
-- rockets_off, rocket_trim { f, kind }. Returns ok, text.
function M:command(c, v, s, now)
  local ap, rc = self.ap, self.rc
  if c == "rocket_trim" then
    local f, kind = v, nil
    if type(v) == "table" then f, kind = v.f, v.kind end
    if not util.finite(f) or f < 0.5 or f > 2 then return false, "rocket trim must be 0.5..2" end
    if kind ~= nil and not self.trims[kind] then return false, "unknown pod kind " .. tostring(kind) end
    for _, k in ipairs(M.KINDS) do
      if kind == nil or k == kind then self.trims[k] = f end
    end
    return true, "rocket range trim " .. util.fmt(f, 2) .. (kind and (" (" .. kind .. ")") or "")
  elseif c == "rockets_off" then
    self:off("ROCKETS OFF")
    return true, "rockets off: levelling"
  elseif c == "rockets_arm" then
    if not self:active() then return false, "no rocket solution: rockets X Z Y first" end
    if self.armed then return false, "rockets already armed" end
    self.armed, self.shot, self.fired, self.next_pod = true, 1, 0, 1
    ap:log("ROCKETS ARMED " .. self.target.count)
    return true, "rockets armed: " .. self.target.count .. " rounds"
  elseif c == "rockets" then
    if not ap.lay.independent_lift then return false, "needs independent lift engines" end
    if not self.cfg.features.attitude then return false, "attitude hold is off for this ship" end
    if #self.pods == 0 then return false, "no rocket pods on this ship" end
    if ap.mode ~= "HOVER" then return false, "rockets need HOVER" end
    if type(v) ~= "table" or not (util.finite(v.x) and util.finite(v.z) and util.finite(v.y)) then
      return false, "rockets [spear|peeler|cannon] X Z Y [radius] [count]"
    end
    if s == nil then return false, "no telemetry" end
    local groups = {}
    for _, g in ipairs(self:groups()) do
      if v.kind == nil or g.kind == v.kind then groups[#groups + 1] = g end
    end
    if #groups == 0 then return false, "no " .. tostring(v.kind) .. " pods on this ship" end
    local radius = v.radius == nil and rc.radius or v.radius
    local count = v.count == nil and rc.count or v.count
    if not util.finite(radius) or radius < 0 or radius > 100 then return false, "rocket radius must be 0..100" end
    if not util.finite(count) or count < 1 or count > 100 or count % 1 ~= 0 then return false, "rocket count must be 1..100" end
    local old_sol = self.sol
    self.sol = nil
    self.target = { x = v.x, z = v.z, y = v.y, radius = radius, count = count }
    local x, z = self:aim_point(nil)
    local sol, err = self:solve_for(s, x, z, v.y, groups)
    if not sol then
      self.sol = old_sol
      return false, err
    end
    local ok, text = self:point(sol)
    if not ok then return false, text end
    self.sol, self.group = sol, sol.group
    self.state, self.armed, self.fired, self.shot = "AIMING", false, 0, 0
    ap.aim_deadzone = rc.aim_tol
    ap:log(string.format("ROCKETS %s: EL %.1f", sol.group.name, sol.elevation))
    return true, string.format("%s: range %d blocks, %d high: elevation %.1f deg, flight %.1f s",
      sol.group.name, math.floor(sol.range), util.round(sol.dh), sol.elevation, sol.time)
  end
  return nil
end

-- Heading and tilt within aim_tol of sol?
function M:on_aim(s, sol)
  local tol = self.rc.aim_tol
  return math.abs(util.wrap180(sol.brg - s.hdg)) <= tol
    and math.abs(s.pitch - sol.pitch) <= tol and math.abs(s.roll - sol.roll) <= tol
end

-- One control step.
function M:step(s, now)
  for i, ends in pairs(self.pulses) do
    if now >= ends then
      out(self.relays[self.pods[i].relay], false)
      self.pulses[i] = nil
    end
  end
  if not self:active() then return end
  local ap = self.ap
  if ap.mode ~= "HOVER" then
    self:off("ROCKETS ENDED: MODE " .. tostring(ap.mode))
    return
  end
  local x, z = self:aim_point(self.armed and self.shot or nil)
  local sol, err = self:solve_for(s, x, z, self.target.y, { self.group })
  if not sol then
    self:off("ROCKETS ABORTED: " .. err)
    return
  end
  self.sol = sol
  local ok = self:point(sol)
  if not ok then
    self:off("ROCKETS ABORTED: ATTITUDE REFUSED")
    return
  end
  local on = self:on_aim(s, sol)
  self.state = on and "READY" or "AIMING"
  if not (self.armed and on) then return end
  local pods = self.group.pods
  local i = pods[self.next_pod]
  if self.last_fire[i] and now - self.last_fire[i] < self.rc.kinds[self.group.kind].cooldown then return end
  out(self.relays[self.pods[i].relay], true)
  self.pulses[i] = now + self.rc.pulse
  self.last_fire[i] = now
  self.fired = self.fired + 1
  self.next_pod = self.next_pod % #pods + 1
  if self.fired >= self.target.count then
    ap:log("ROCKETS DONE " .. self.fired)
    self.armed = false
    self.state = "DONE"
    ap.aim_deadzone = nil
    pcall(ap.set_attitude, ap, 0, 0)
  else
    self.shot = self.shot + 1
  end
end

function M:status()
  local sol = self.sol
  return {
    state = self.state, armed = self.armed,
    range = sol and sol.range, elevation = sol and sol.elevation,
    fired = self.fired, count = self.target and self.target.count,
    group = self.group and self.group.name, kind = self.group and self.group.kind,
    trim = self.group and self.trims[self.group.kind] or nil,
  }
end

return M
