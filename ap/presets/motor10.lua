-- Hardware family "motor10": Create Crafts & Additions electric motors, one
-- RPM per motor (Autopilot 3.0's ship: four lift corners at 5500 RPM, four
-- RCS corners at 15000, two pushers at 10000). Values that differ from the
-- rsc6 family; everything else is in ap/defaults.lua.
return {
  frame = {
    vote_force = 0.0125,  -- share of full rear thrust a window needs to count (0.4 m/s^2 at 32 m/s^2)
  },

  actuator = {
    slew = { thrust = 900, lift = 300, rcs = 7500 }, -- largest RPM change per write
    -- The lift corners are written every 0.5 s once the hull is found not
    -- to level itself (no Eureka helm, ap/level.lua): then they alone hold
    -- it, and a second's wait let it swing and flip (2026-11-30). A write
    -- adds up to 10 to the downstream bearings' flicker score, which loses
    -- 10 in 0.5 s, so it never builds up.
    fast_interval = { lift = 0.5 },
  },

  altitude = {
    hold_band = 0.5,      -- within this many blocks (and |vy| < 0.4) the phase shows HOLD
    reverse_lift = false, -- the lift props are pullers: never written below 0
  },

  -- Four-corner levelling (ap/level.lua): the lift corners are spread apart
  -- to hold the attitude target. Held by a helm: fractions of the
  -- collective lift RPM per degree (kp) and per deg/s (kd). Once the hull
  -- tilts away from the target on its own (more than unstable_tilt deg and
  -- faster than unstable_rate deg/s: no helm), the predictive loop instead:
  -- authority is deg/s^2 of pitch or roll per unit share of the total lift
  -- moved to one end or side (in game, with the helm just removed, about
  -- 50); it steers on where the hull will be lead s ahead and asks for a
  -- return at omega rad/s with damping zeta; resid_time: s over which the
  -- acceleration the props do not explain is averaged; max_spread: largest
  -- corner factor away from 1. In the model it holds a helm-less hull for a
  -- true authority from 25 to 125. ki is how fast (per degree-second) each
  -- corner's own scale learns an off-centre load, within
  -- scale_min..scale_max. ki_att: integral (per degree-second) that holds a
  -- commanded tilt against the hull's own stability (the scales do not
  -- learn while tilted).
  level = { kp = 0.0087, kd = 0.0052, unstable_tilt = 2, unstable_rate = 2,
    authority = 50, omega = 0.8, zeta = 0.8, lead = 0.5, resid_time = 1.0, resid_cancel = 0.5, max_spread = 0.45,
    ki = 0.0017, scale_min = 0.5, scale_max = 1.5, ki_att = 0.004 },

  speed = {
    ramp_time = 14,       -- reference reaches the new target in this many s (requirement: within 15 s)
    -- A stop's reference reaches 0 in this many s; braking ends within 15 s.
    -- At 10.8 a 35 -> 0 stop in the model ended in 13.7-16.4 s depending on
    -- when it was asked for (the pushers need ~5 s to spin up the brake);
    -- at 9.8 in 13.5-14.3 s.
    stop_time = 9.8,
    int_limit = 0.5,      -- integral limit, m/s^2
    probe_force = 0.02,   -- share of full thrust allowed until the bow axis is confirmed (0.64 m/s^2 at 32 m/s^2)
    -- First guesses measured on the 3.0 ship (2026-11-22, 10000 RPM cap):
    -- about 32 m/s^2 at full thrust, and (Eureka helm brake off) 0.05 m/s^2 of drag at 35 m/s.
    accel_full = 30,      -- first guess: m/s^2 at full pusher thrust, sea-level air density
    max_accel_full = 250, -- largest believed (sea level; in-game fits gave 37-166; a save above it is discarded)
    top_speed = 900,      -- first guess: speed where full thrust equals drag
  },

  heading = {
    -- Positive RPM pulls on every RCS corner (fixed). Only the strength is
    -- learned in flight; these are the first guesses at full RCS.
    yaw_authority = 140,  -- deg/s^2 at full RCS; doubling RPM quadruples force
    min_authority = 5.6,  -- smallest yaw strength believed (deg/s^2)
    max_authority = 2800, -- largest yaw strength believed; a saved value past it is discarded
    -- Turn force (share of full) a 0.5 s window needs before the strength is
    -- learned. Weaker windows mostly measure yaw from something else (a bump,
    -- an off-centre thrust line). Keep it under what a turn commands at
    -- max_authority (about 0.001), so a high estimate can still come down.
    -- These keep the absolute forces they had at the 4000 RPM cap: force
    -- goes with RPM squared, so at 15000 the shares are (4000/15000)^2 of them.
    learn_min_force = 0.00053, -- same absolute learning force as 3% at 2000 RPM
    -- Pusher force change (share of full) in a 0.5 s window that stops the
    -- turning strength being learned from it and the next one: about 700 RPM
    -- from rest, under 0.1 m/s^2 of push at Y 550 (the trip reached 4.6 m/s^2
    -- at 5051 RPM there). A paced ramp near 5000 RPM moves ~0.08 a window; in
    -- game one took the learned strength from 294 to its floor.
    learn_thrust_step = 0.005,
    probe_limit = 0.0036, -- same absolute sideways probe as 20% at 2000 RPM
    -- Sideslip: drift past sway_engage (m/s) is braked with the same-side
    -- pullers until it is under sway_settle, then the sway force rests.
    sway_authority = 42,  -- first guess: m/s^2 sideways at full RCS
    min_sway_authority = 1.1,
    sway_engage = 0.2,    -- m/s
    sway_settle = 0.08,   -- m/s
    yaw_lag = 1.0,        -- s: lead on yaw rate, including the enforced per-motor write interval
  },

  station = {
    follow_until_learned = false, -- the hold's strengths start from the loops' and are then its own
  },

  -- Sideways force (share of full) a bow-axis window needs to learn from:
  -- the same absolute force as 5% at 2000 RPM (15000 RPM cap).
  motion_min_sway = 0.0009,

  rcs_check = { rpm = 2000 },

  -- Default formats per MFD: the first entry is shown.
  mfd_defaults = {
    { "PFD", "AP", "UFC" },
    { "BOMB", "HSI", "ENG" },
    { "HSI", "AP", "CAL" },
    { "ENG", "CAL", "SYS" },
    { "SYS", "UFC", "BOMB" },
    { "CAL", "SYS", "ENG" },
  },
}
