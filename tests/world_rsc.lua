-- Physics stand-in for a Valkyrien Skies hull on Clockwork propellers, with
-- fake Create rotation speed controllers and CC:VS ship/aero APIs. No
-- requires, so the same file runs in desktop Lua and inside CraftOS-PC.
--   * lift   = k * rho(y) * rpm|rpm|       (Clockwork blade thrust law)
--   * thrust = b * rho(y) * rpm|rpm| along the bow, linear + quadratic drag
--   * RCS pullers: sway force and yaw torque, yaw damping
--   * rear thrust that misses the centre of mass: yaw torque and nose dip
--   * props follow the controller with a short lag; the ground holds the hull
--   * Create flicker score per controller (+10 per change, -1 per tick)
local W = {}

local RAD = math.pi / 180

W.DEFAULTS = {
  hover_rpm_sea = 900,  -- true hover RPM at sea-level density
  thrust_full = 4.0,    -- forward m/s^2 at 1500 RPM, sea level
  drag1 = 0.01,         -- linear drag, 1/s
  drag2 = 0.001,        -- quadratic drag, 1/m
  side_drag = 0.3,
  rcs_accel = 0.6,      -- sway m/s^2 from one RCS at 2500 RPM
  yaw_accel = 2.0,      -- deg/s^2 from one RCS at 2500 RPM
  yaw_damp = 0.15,
  misalign = 0.0,       -- deg/s^2 of yaw per m/s^2 of rear thrust
  dip = 0.0,            -- deg/s^2 nose down per m/s^2 of rear thrust
  pitch_spring = 0.4,
  pitch_damp = 0.8,
  prop_slew = 32,       -- Clockwork bearing: spin moves half way to the target each tick, at most this RPM
  ground_y = 64,
  noise = 0,            -- +- m/s added to each velocity reading
  -- Engine network: capacity (SU) and stress per RPM of each controller's props.
  stress = { capacity = 1e7, lift = 120, thrust = 60, rcs = 30 },
  -- Which controllers get their rotation through which (the ship's layout):
  -- the four RCS are fed through the elevation controller, not each other.
  downstream = { lift = { "bow_port", "bow_stbd", "stern_port", "stern_stbd" } },
  v_side = 0,           -- starting sideways drift, m/s (+ = starboard)
  v_fwd = 0,            -- starting forward speed, m/s
  thrust_delay = 0,     -- ticks before a rear thrust write reaches the props (in game about 8)
  rcs_delay = 0,        -- the same for the RCS (not measured)
  push_x = 0,           -- steady world-frame push on the hull, m/s^2 (a slight tilt of the lift, say)
  push_z = 0,
  gust = 0,             -- +- m/s^2 random push each tick, independent per axis
  turn_slide = 0,       -- m/s^2 sideways (to starboard) per unit of right-turn RCS force: a turn pair that also slides the hull
  -- Lift lost to the climb: on 3.0 (same props) lift at a given RPM and
  -- density fell to 0.64 of its hover value climbing at 5.7 m/s and rose to
  -- 1.11 sinking at 1 m/s, 1 / (1 + vy / 10) at every RPM from 1270 to 3000
  -- (2026-11-28). Reverse lift loses it sinking (along its own thrust).
  lift_inflow = 0,      -- m/s; > 0 scales lift by 1 / (1 + vy * sign(rpm) / lift_inflow)
}

-- Diagonal RCS partners: one corner pulling alone strafes instead of turning.
local PARTNER = { bow_stbd = "stern_port", bow_port = "stern_stbd" }

local function ssq(x) return x * math.abs(x) end

local function qmul(a, b)
  return {
    w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
    x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
    y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
    z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
  }
end

local function axis_angle(x, y, z, ang)
  local s = math.sin(ang / 2)
  return { x = x * s, y = y * s, z = z * s, w = math.cos(ang / 2) }
end

-- Orientation for compass heading psi and pitch theta (degrees), bow = local +X.
function W.quat(psi, theta)
  return qmul(axis_angle(0, 1, 0, (90 - psi) * RAD), axis_angle(0, 0, 1, theta * RAD))
end

function W.rho(y)
  return 1.225 * math.exp(-(y - 62) / 700)
end

-- controllers: cfg.actuators. opts: overrides of DEFAULTS plus y, psi, rpm.
function W.new(controllers, opts, gravity)
  opts = opts or {}
  local p = {}
  for k, v in pairs(W.DEFAULTS) do p[k] = v end
  for k, v in pairs(opts) do p[k] = v end
  gravity = gravity or 10

  local sea = W.rho(62)
  local w = {
    p = p,
    x = 0, y = opts.y or p.ground_y, z = 0,
    vx = 0, vy = 0, vz = 0,
    psi = opts.psi or 0, r = 0, theta = 0, q = 0,
    rpm = {}, cmd = {}, flick = {}, peak = {}, writes = 0,
    devices = {},
    over = false, toggles = 0, destroyed = {},
    -- Damage: dead[id] = true makes that prop push nothing (the controller
    -- still takes writes); mass scales the hull's mass (prop and RCS
    -- accelerations divide by it).
    dead = {}, mass = 1,
    queue = {}, ticks = 0, lonely = 0, lonely_run = 0, lonely_max = 0, -- RCS corner pulling without its diagonal partner
  }
  do
    local a = w.psi * RAD
    w.vx = p.v_fwd * math.sin(a) + p.v_side * math.cos(a)
    w.vz = -p.v_fwd * math.cos(a) + p.v_side * math.sin(a)
  end
  local k_lift = gravity / (sea * p.hover_rpm_sea ^ 2)
  local k_thrust = p.thrust_full / (sea * 1500 ^ 2)
  local rcs_cap = controllers.bow_stbd and controllers.bow_stbd.cap or 2000
  local group = { lift = "lift", thrust = "thrust" }

  -- Create flicker: a block whose score passes 128 is destroyed.
  local function bump(id, n)
    w.flick[id] = w.flick[id] + n
    if w.flick[id] > w.peak[id] then w.peak[id] = w.flick[id] end
    if w.flick[id] > 128 then w.destroyed[id] = true end
  end

  for id, c in pairs(controllers) do
    w.rpm[id] = opts.rpm and opts.rpm[id] or (id == "lift" and opts.lift) or 0
    w.cmd[id] = w.rpm[id]
    w.flick[id] = 0
    w.peak[id] = 0
    w.devices[id] = {
      setTargetSpeed = function(v)
        if w.destroyed[id] then error("No peripheral attached: " .. id) end
        assert(type(v) == "number", "setTargetSpeed expects a number")
        assert(v == math.floor(v), "setTargetSpeed should get an integer, got " .. v)
        assert(math.abs(v) <= c.cap, id .. " over cap: " .. v)
        -- The RCS pullers only ever pull: positive RPM (or 0).
        if id ~= "lift" and id ~= "thrust" then assert(v >= 0, id .. " given negative RPM: " .. v) end
        if v ~= w.cmd[id] then
          -- Create detaches the controller and re-attaches it: every block
          -- that gets rotation through it (its own props, and every
          -- controller downstream of it) drops to 0 (+5) and comes back
          -- (+5). The network re-syncs overstress at each step; every switch
          -- costs every block +5.
          bump(id, 10)
          for _, other in ipairs(p.downstream[id] or {}) do bump(other, 10) end
          w.cmd[id] = 0
          w.sync_overstress()
          w.cmd[id] = v
          w.sync_overstress()
        end
        w.cmd[id] = v
        local delay = id == "thrust" and p.thrust_delay or (id ~= "lift" and p.rcs_delay or 0)
        w.queue[#w.queue + 1] = { at = w.ticks + delay, id = id, v = v }
        w.writes = w.writes + 1
      end,
      getTargetSpeed = function() return w.cmd[id] end,
    }
  end

  -- Stress on the one engine network: impact per RPM times |RPM| for each
  -- controller's props (opts.stress = { capacity =, lift =, thrust =, rcs = }).
  function w.stress()
    local st = p.stress
    if not st then return nil, nil end
    local s = 0
    for i, v in pairs(w.cmd) do
      s = s + st[group[i] or "rcs"] * math.abs(v)
    end
    return s, st.capacity
  end

  function w.sync_overstress()
    local s, capacity = w.stress()
    local over = s ~= nil and s > capacity
    if over ~= w.over then
      w.over = over
      w.toggles = w.toggles + 1
      for i in pairs(w.cmd) do bump(i, 5) end
    end
  end

  w.ship = {
    getId = function() return 7 end,
    getSlug = function() return "test-hull" end,
    getWorldspacePosition = function() return { x = w.x, y = w.y, z = w.z } end,
    getVelocity = function()
      local function jitter() return (math.random() * 2 - 1) * p.noise end
      return { x = w.vx + jitter(), y = w.vy + jitter(), z = w.vz + jitter() }
    end,
    -- CC:VS's rom/apis/ship.lua wraps the native {x,y,z,w} as a quaternion
    -- object: vector part in .v, scalar part in .a.
    getQuaternion = function()
      local q = W.quat(w.psi, w.theta)
      return { v = { x = q.x, y = q.y, z = q.z }, a = q.w }
    end,
    getAngularVelocity = function() return { x = 0, y = -w.r * RAD, z = 0 } end,
    getMass = function() return 50000 * w.mass end,
  }
  w.aero = { getAirDensity = function(y) return W.rho(y or w.y) end }

  -- A hit: velocity change (m/s) and yaw rate change (deg/s) at once.
  function w.kick(dvx, dvy, dvz, dr)
    w.vx, w.vy, w.vz, w.r = w.vx + (dvx or 0), w.vy + (dvy or 0), w.vz + (dvz or 0), w.r + (dr or 0)
  end

  -- Advance the hull by dt seconds (one game tick is 0.05).
  local target = {}
  for id in pairs(controllers) do target[id] = w.cmd[id] end
  function w.step(dt)
    -- w.frozen: the ship's chunk is not ticking (nothing moves; controllers still take writes).
    if w.frozen then return end
    local rho = W.rho(w.y)
    -- Writes reach the props thrust_delay or rcs_delay ticks later.
    local keep = {}
    for _, q in ipairs(w.queue) do
      if q.at <= w.ticks then target[q.id] = q.v else keep[#keep + 1] = q end
    end
    w.queue = keep
    for id, v in pairs(target) do
      -- PropellerBearingBlockEntity.tick: omega += clamp((target - omega) / 2, +-32 RPM)
      w.rpm[id] = w.rpm[id] + math.max(-p.prop_slew, math.min(p.prop_slew, (v - w.rpm[id]) / 2))
      w.flick[id] = math.max(0, w.flick[id] - 1)
    end
    w.ticks = w.ticks + 1
    local alone = false
    for a, b in pairs(PARTNER) do
      if (w.cmd[a] ~= 0) ~= (w.cmd[b] ~= 0) then alone = true end
    end
    if alone then
      w.lonely = w.lonely + 1
      w.lonely_run = w.lonely_run + 1
      if w.lonely_run > w.lonely_max then w.lonely_max = w.lonely_run end
    else
      w.lonely_run = 0
    end
    -- Overstress stops the whole network.
    w.sync_overstress()
    local function f(id)
      if w.over or w.destroyed[id] or w.dead[id] then return 0 end
      return ssq(w.rpm[id])
    end
    local m = w.mass
    local F = f("lift")
    local a_lift = k_lift * rho * F / m - gravity
    if p.lift_inflow > 0 then
      local dir = F < 0 and -1 or 1
      a_lift = k_lift * rho * F / m / math.max(0.2, 1 + dir * w.vy / p.lift_inflow) - gravity
    end
    local a_thr = k_thrust * rho * f("thrust") / m
    local rc = 1 / (2500 * 2500)
    -- p.at: which controller's props really sit at each corner (default: the
    -- one named for it). Lets a test build a hull whose labels are wrong.
    local function at(position) return f(p.at and p.at[position] or position) * rc end
    local bs, bp = at("bow_stbd"), at("bow_port")
    local ss, sp = at("stern_stbd"), at("stern_port")
    -- Right-turn force as the autopilot counts it (normalised to the RCS cap).
    local u_turn = ((bs + sp) - (bp + ss)) * 2500 * 2500 / (2 * rcs_cap * rcs_cap)
    local a_side = (p.rcs_accel * (bs + ss - bp - sp) + p.turn_slide * u_turn) * rho / sea / m
    local yaw_acc = p.yaw_accel * ((bs - bp) - (ss - sp)) * rho / sea / m
      - p.yaw_damp * w.r + p.misalign * a_thr

    local fx, fz = math.sin(w.psi * RAD), -math.cos(w.psi * RAD)
    local rx, rz = -fz, fx
    local vf = w.vx * fx + w.vz * fz
    local vs = w.vx * rx + w.vz * rz
    local af = a_thr - p.drag1 * vf - p.drag2 * vf * math.abs(vf)
    local as = a_side - p.side_drag * vs
    local gx = p.push_x + (p.gust > 0 and (math.random() * 2 - 1) * p.gust or 0)
    local gz = p.push_z + (p.gust > 0 and (math.random() * 2 - 1) * p.gust or 0)
    w.vx = w.vx + (af * fx + as * rx + gx) * dt
    w.vz = w.vz + (af * fz + as * rz + gz) * dt
    w.vy = w.vy + a_lift * dt
    w.x = w.x + w.vx * dt
    w.z = w.z + w.vz * dt
    w.y = w.y + w.vy * dt
    if w.y <= p.ground_y then
      w.y = p.ground_y
      if w.vy < 0 then w.vy = 0 end
      w.vx, w.vz = w.vx * 0.9, w.vz * 0.9
    end
    w.r = w.r + yaw_acc * dt
    w.psi = (w.psi + w.r * dt) % 360
    local q_acc = -p.dip * a_thr - p.pitch_spring * w.theta - p.pitch_damp * w.q
    w.q = w.q + q_acc * dt
    w.theta = w.theta + w.q * dt
  end

  function w.peak_flicker()
    local m = 0
    for _, v in pairs(w.peak) do if v > m then m = v end end
    return m
  end

  return w
end

return W
