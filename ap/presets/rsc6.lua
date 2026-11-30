-- Hardware family "rsc6": Create rotation speed controllers on one engine
-- network (Autopilot 2.0's ships: one elevation controller, one rear thrust
-- controller, four RCS corners), with speedometer and stressometer gauges.
-- Values that differ from the motor10 family; everything else is in
-- ap/defaults.lua.
return {
  frame = {
    vote_force = 0.1,     -- share of full rear thrust a window needs to vote on the bow axis
  },

  -- Rotation speed controller protection (see ap/drivers/rsc.lua for how
  -- Create destroys them). Create breaks a controller above 128 flicker
  -- points; the score decays 1 per tick (20 a second). A write costs the
  -- written controller and every controller downstream of it 10 points
  -- (the downstream layout is in the ship profile).
  actuator = {
    slew = { thrust = 400, lift = 300, rcs = 1000 }, -- largest RPM change per write
    flicker_cost = 10,    -- points per write, on the written controller and everything downstream
    flicker_risk = 10,    -- extra points on every controller per write near the stress limit
                          -- (overstress may flip) or with no stress reading
    flicker_decay = 20,   -- points recovered per second
    flicker_limit = 60,   -- no write may take any controller's score past this. KILL bypasses it;
                          -- its zero writes add at most ~30 more, so the worst case stays near 90
    lift_reserve = 20,    -- RCS score kept free for elevation writes
    stress_high = 0.85,   -- normal thrust may not push stress past this share of capacity
    stress_rcs_high = 0.95, -- steering may use this share; rear thrust yields first
    stress_quiet = 0.75,  -- below this share a write cannot flip overstress
    foreign_hold = 5,     -- seconds to leave alone a controller something else changed
  },

  altitude = {
    hold_band = 1.0,      -- within this many blocks (and |vy| < 0.4) the phase shows HOLD
    reverse_lift = true,  -- allow negative elevation RPM (pull down) when airborne
  },

  speed = {
    ramp_time = 12,       -- reference reaches the new target in this many s (requirement: within 15 s)
    stop_time = 10.8,     -- a stop's reference reaches 0 in this many s; braking ends within 15 s
    int_limit = 2.0,      -- integral limit, m/s^2
    -- A stop faster than this (m/s) brakes at max_brake while still too
    -- fast; the proportional law brings the last part in.
    firm_brake = 5,
    probe_force = 1,      -- share of full thrust allowed until the bow axis is confirmed (this ship's rear thrust is weak)
    accel_full = 1.5,     -- first guess: m/s^2 at full rear thrust
    max_accel_full = 30,  -- largest believed (a save above it is discarded)
    top_speed = 40,       -- first guess: speed where full thrust equals drag
  },

  heading = {
    -- Positive RPM pulls on every RCS corner (fixed). Only the strength is
    -- learned in flight; these are the first guesses at full RCS.
    yaw_authority = 2.5,  -- deg/s^2 of yaw at full RCS
    min_authority = 0.1,  -- smallest yaw strength believed (deg/s^2)
    max_authority = 50,   -- largest yaw strength believed; a saved value past it is discarded
    -- Turn force (share of full) a 0.5 s window needs before the strength is
    -- learned. Keep it under what a turn commands at max_authority (about
    -- 0.06), so a high estimate can still come down.
    learn_min_force = 0.03,
    -- Rear thrust force change (share of full) in a 0.5 s window that stops
    -- the turning strength being learned from it and the next one: 335 RPM
    -- from rest (one 400 RPM write passes it), 0.1 m/s^2 of push at Y 500-600,
    -- while one 15 RPM trim moves at most 0.02. A paced ramp near 1000 RPM
    -- moves ~0.2 a window.
    learn_thrust_step = 0.05,
    probe_limit = 0.2,    -- sideways force allowed until the bow axis is confirmed
    -- Sideslip: outside station keeping, drift past sway_engage (m/s) is braked
    -- with the same-side pullers until it is under sway_settle, then the sway
    -- force rests.
    sway_authority = 0.75, -- first guess: m/s^2 sideways at full RCS
    min_sway_authority = 0.02,
    sway_engage = 0.5,    -- m/s
    sway_settle = 0.15,   -- m/s
    turn_yield_speed = 2, -- m/s: the turn yields to sideways drift only below this forward speed (a cruise turn slides by design)
    yaw_lag = 0.8,        -- s: lead on yaw rate for turn force still spinning up or down
  },

  station = {
    -- The hold's strengths follow the speed and sway loops' beliefs until the
    -- first windows pin them: kept at the loops' first guess when nothing was
    -- learned (a still hover), the 2.0 model's stop after a 400 block transit
    -- believed the rear thrust 2.6x weaker than the speed loop had learned it
    -- (1.5 against 3.83) and passed the point by 1.87 blocks.
    follow_until_learned = true,
  },

  -- Sideways force (share of full) a bow-axis window needs to learn from.
  motion_min_sway = 0.05,

  rcs_check = { rpm = 1000 },

  -- Default formats per MFD: the first entry is shown.
  mfd_defaults = {
    { "PFD", "AP", "UFC" },
    { "HSI", "AP", "CAL" },
    { "ENG", "CAL", "SYS" },
    { "SYS", "UFC", "CAL" },
    { "AP", "UFC", "PFD" },
    { "CAL", "SYS", "ENG" },
  },
}
