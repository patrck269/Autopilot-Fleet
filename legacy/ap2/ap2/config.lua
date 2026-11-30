-- Autopilot 2.0 configuration. Edit peripheral names and tuning here.
-- Every value is read at program start; reboot the computer after editing.
return {
  -- "flight":  this computer drives the controllers (flight computer).
  -- "command": this computer runs the MFD command center.
  -- "both":    one computer does both (flight control plus MFDs).
  role = "flight",

  -- rednet protocol shared by flight and command computers.
  protocol = "ap2",
  -- Optional: lock the command center to one flight computer ID. nil = the
  -- flight computer on the same VS ship (matched by ship ID), else the first heard.
  flight_id = nil,

  -- Rotation speed controllers on the flight computer's wired network.
  -- cap is the absolute RPM limit; sign flips a controller that runs backwards.
  controllers = {
    thrust     = { name = "Create_RotationSpeedController_17", cap = 1500, sign = 1, label = "RSC17 REAR THR" },
    lift       = { name = "Create_RotationSpeedController_16", cap = 2750, sign = 1, label = "RSC16 ELEV" },
    bow_port   = { name = "Create_RotationSpeedController_13", cap = 2000, sign = 1, label = "RSC13 BOW PORT" },
    bow_stbd   = { name = "Create_RotationSpeedController_14", cap = 2000, sign = 1, label = "RSC14 BOW STBD" },
    stern_port = { name = "Create_RotationSpeedController_15", cap = 2000, sign = 1, label = "RSC15 STRN PORT" },
    stern_stbd = { name = "Create_RotationSpeedController_12", cap = 2000, sign = 1, label = "RSC12 STRN STBD" },
  },
  speedometer = "Create_Speedometer_1",   -- main engine speed
  stressometer = "Create_Stressometer_2", -- main engine stress

  -- Command center monitors used as MFDs, in display order. SWAP exchanges
  -- displays 1<->2 and 3<->4 (an odd last display swaps with display 1).
  -- An empty list uses every attached monitor, or with monitor_min_blocks
  -- = { w, h } every attached monitor at least w blocks wide and h high.
  monitors = { "monitor_4", "monitor_5", "monitor_6", "monitor_7" },
  monitor_scale = 0.5,
  monitor_min_blocks = nil,

  -- Every this many seconds each MFD is written in full. A player who joins
  -- (or comes into range of the ship) can miss the screen contents: the
  -- client holds ship chunks back until it knows the ship and drops monitor
  -- data that arrives meanwhile. A screen that never changes would stay
  -- blank for them until this rewrite.
  monitor_refresh = 5,

  -- Ship-local axes as they were when the hull was assembled. forward points
  -- out of the bow, up out of the deck. Compass bearing: 0 = north (-Z),
  -- 90 = east (+X), 180 = south, 270 = west. forward is only the first
  -- guess: the flight computer learns the real bow axis from which way the
  -- rear thrusters push the hull, snaps it to the block grid, switches to it
  -- and remembers it (SYS shows "BOW AXIS CORRECTED").
  frame = {
    forward = { x = 1, y = 0, z = 0 },
    up = { x = 0, y = 1, z = 0 },
    bow_samples = 8,      -- 0.5 s windows with rear thrust before the bow axis is trusted
    bow_min_accel = 0.05, -- m/s^2 at full thrust: smaller responses are not trusted
    bow_snap_deg = 25,    -- the learned direction must be this close to a grid axis
    bow_streak = 4,       -- and give the same axis this many windows running
    vote_force = 0.1,     -- share of full rear thrust a window needs to vote on the bow axis
  },

  loop_period = 0.1,    -- control loop period, seconds
  status_period = 0.25, -- telemetry broadcast period, seconds
  gravity = 10,         -- VS gravity, m/s^2
  fault_reboot = 5,     -- s of continuous control failure (safe hold meanwhile) before the computer reboots

  -- Rotation speed controller protection (see ap2/actuators.lua for how Create
  -- destroys them). Create breaks a controller above 128 flicker points; the
  -- score decays 1 per tick (20 a second). A write costs the written
  -- controller and every controller downstream of it 10 points.
  actuator = {
    -- Which controllers get their rotation through which. On this ship the
    -- four RCS controllers are downstream of the elevation controller (not of
    -- each other); add the rear thrust here if it is fed through another one.
    downstream = {
      lift = { "bow_port", "bow_stbd", "stern_port", "stern_stbd" },
    },
    flicker_cost = 10,    -- points per write, on the written controller and everything downstream
    flicker_risk = 10,    -- extra points on every controller per write near the stress limit
                          -- (overstress may flip) or with no stress reading
    flicker_decay = 20,   -- points recovered per second
    flicker_limit = 60,   -- no write may take any controller's score past this. KILL bypasses it;
                          -- its zero writes add at most ~30 more, so the worst case stays near 90
    lift_reserve = 20,    -- RCS score kept free for elevation writes
    prop_slew = 32,       -- Clockwork props change spin by at most this RPM per tick
    min_interval = { lift = 1.0, thrust = 1.0, rcs = 1.0 }, -- seconds between writes to one controller
    deadband = { lift = 10, thrust = 15, rcs = 100 },       -- smallest RPM change worth a write
    lift_fine = 5,        -- elevation deadband while station keeping (10 cycles altitude half a block)
    lift_priority = 20,   -- an elevation step this big (RPM) is written before rear thrust and RCS
    weight = { lift = 3, thrust = 2, rcs = 1.5 },            -- who gets the next write
    slew = { thrust = 400, lift = 300, rcs = 1000 },         -- largest RPM change per write
    stress_high = 0.85,   -- normal thrust may not push stress past this share of capacity
    stress_rcs_high = 0.95, -- steering may use this share; rear thrust yields first
    stress_quiet = 0.75,  -- below this share a write cannot flip overstress
    foreign_hold = 5,     -- seconds to leave alone a controller something else changed
    rcs_min_rpm = 100,    -- smaller RCS commands are sent as 0 (finer pulses for a strong RCS)
  },

  altitude = {
    climb_rate = 6,       -- max climb, m/s
    descent_rate = 5,     -- max descent, m/s
    brake_accel = 1.0,    -- deceleration planned when arriving, m/s^2
    pos_gain = 0.5,       -- (m/s) per block of altitude error
    vel_gain = 1.0,       -- (m/s^2) per m/s of vertical speed error
    max_accel = 3,        -- largest commanded climb acceleration, m/s^2
    min_accel = -6,       -- largest commanded sink acceleration (reverse lift below -g)
    int_gain = 0.02,      -- altitude integral, (m/s^2) per block-second
    int_limit = 1.0,      -- integral limit, m/s^2
    int_zone = 6,         -- integral runs inside this many blocks
    hold_band = 1.0,      -- within this many blocks (and |vy| < 0.4) the phase shows HOLD
    reverse_lift = true,  -- allow negative elevation RPM (pull down) when airborne
    -- Hover calibration. Lift = k * airDensity(y) * rpm^2 / (1 + climb_loss * vy), learned in flight.
    default_hover_rpm = 430, -- first guess at sea-level density, before any learning
    min_hover_rpm = 100,  -- a calibration that says the hull hovers below this (at sea level) is not believed
    cal_window = 1.0,     -- seconds per calibration sample
    cal_rate = 0.5,       -- fraction of each sample applied (0..1)
    cal_max_vy = 15,      -- samples taken only while |vy| is below this, m/s
    liftoff_step = 0.88,  -- grounded and asked to climb: k *= this per window (+6.6% RPM)
    liftoff_accel = 1.0,  -- climb acceleration asked for while still on the ground, m/s^2
    -- Lift lost to the climb: the props climb into their own air. On 3.0
    -- (same Clockwork props; 2026-11-28, Y 200-550) a corner's lift fell to
    -- 0.64 of its hover value at 5.7 m/s up and rose to 1.11 at 1 m/s down:
    -- hover lift / (1 + 0.1 * vy) at every RPM and density. Unmodelled, k
    -- learned on the climb was 37 % low and the capture at Y 550 overshot 4
    -- blocks. The loss is learned on the first steady climb of each flight.
    -- Start from 0: a guess above the hull's real loss drives the climb on.
    -- Reverse lift is taken to lose it sinking (not measured in game).
    climb_loss = 0,       -- share of hover lift lost per m/s of climb at start (then learned): lift = hover lift / (1 + climb_loss * vy)
    climb_loss_max = 0.2, -- the learned climb loss stays within 0 .. this
    loss_vy = 2,          -- steady calibration windows faster than this (m/s) learn the climb loss, slower ones set the k it is learned against
    loss_lead = 0.75,     -- the lift share is taken for the speed this many s ahead at the commanded acceleration (one lift write a second)
  },

  speed = {
    max = 35,             -- hard speed cap, m/s
    cap_margin = 0.5,     -- the speed reference stops this far under the cap
    ramp_time = 12,       -- reference reaches the new target in this many s (requirement: within 15 s)
    stop_time = 10.8,     -- a stop's reference reaches 0 in this many s; braking ends within 15 s
    min_ramp = 0.3,       -- slowest reference ramp, m/s^2
    jerk = 0.5,           -- m/s^3: the speed reference eases into its target this gently
    vel_gain = 1.0,       -- (m/s^2) per m/s of predicted speed error
    thrust_lag = 1.2,     -- minimum preview horizon; grows if paced RPM ramp-down needs longer
    int_gain = 0.15,      -- integral (m/s^2) per (m/s * s)
    int_limit = 2.0,      -- integral limit, m/s^2
    max_accel = 4,        -- largest acceleration asked for beyond drag, m/s^2
    max_brake = 5,        -- and the largest deceleration while a stop slows the hull, m/s^2
    firm_brake = 5,       -- a stop faster than this (m/s) brakes at max_brake while still too fast; the proportional law brings the last part in
    stop_band = 0.2,      -- stopped: brake drift down to this (m/s), then the rear thrusters rest
    hover_engage = 0.8,   -- stopped: drift (m/s) that wakes the rear thrusters again
    hold_band = 0.3,      -- cruising within this of the target speed (m/s): thrust is held
    hold_release = 0.5,   -- release early enough to stay near either signed target, including the cap margin
    pitch_limit = 6,      -- degrees of acceleration-induced nose dip before thrust is held back
    probe_force = 1,      -- share of full thrust allowed until the bow axis is confirmed (this ship's rear thrust is weak)
    -- Thrust model a = A*f - D*v|v| (f = normalised force, rpm^2/cap^2), learned in flight
    -- and kept at sea-level air density (scaled by the density at the hull).
    accel_full = 1.5,     -- first guess: m/s^2 at full rear thrust
    min_accel_full = 0.3, -- m/s^2 at full thrust: a learned or saved value below this is not believed
    max_accel_full = 30,  -- and above this (a save above it is discarded)
    top_speed = 40,       -- first guess: speed where full thrust equals drag
  },

  heading = {
    bearing_gain = 0.2,   -- (deg/s) of yaw rate per degree of bearing error
    max_rate = 15,        -- max commanded yaw rate, deg/s (yaw_accel limits how much of it a turn uses)
    yaw_accel = 0.15,     -- yaw deceleration planned when arriving, deg/s^2 (RCS updates lag ~3 s)
    rate_gain = 0.4,      -- (deg/s^2) per deg/s of yaw-rate error
    int_gain = 0.1,       -- integral (deg/s^2) per (deg/s * s)
    int_limit = 3,        -- integral limit, deg/s^2
    -- Station keeping: a correction starts when the heading is off by more than
    -- the deadzone (or the hull turns faster than engage_rate), and stops once
    -- within settle_deg and turning slower than settle_rate. In between the RCS
    -- holds a steady trim against any steady torque, or rests.
    hover_deadzone = 2,   -- degrees, HOVER
    cruise_deadzone = 1,  -- degrees, CRUISE
    settle_deg = 0.5,
    settle_rate = 0.2,    -- deg/s
    engage_rate = 0.5,    -- deg/s
    high_speed = 20,      -- above this ground speed the heading integral works harder
    high_speed_gain = 2.0,
    -- Positive RPM pulls on every RCS corner (fixed). Only the strength is
    -- learned in flight; these are the first guesses at full RCS.
    yaw_authority = 2.5,  -- deg/s^2 of yaw at full RCS
    min_authority = 0.1,  -- smallest yaw strength believed (deg/s^2)
    max_authority = 50,   -- largest yaw strength believed; a saved value past it is discarded
    -- Turn force (share of full) a 0.5 s window needs before the strength is
    -- learned. Weaker windows mostly measure yaw from something else (a bump,
    -- an off-centre thrust line). Keep it under what a turn commands at
    -- max_authority (about 0.06), so a high estimate can still come down.
    learn_min_force = 0.03,
    -- Rear thrust force change (share of full) in a 0.5 s window that stops
    -- the turning strength being learned from it and the next one: 335 RPM
    -- from rest (one 400 RPM write passes it), 0.1 m/s^2 of push at Y 500-600
    -- (the hull model's 4 m/s^2 at full at sea level is about 2 there), while
    -- one 15 RPM trim moves at most 0.02. A paced ramp near 1000 RPM moves
    -- ~0.2 a window. (3.0 picked 0.005 the same way for its 10000 RPM
    -- pushers: 700 RPM from rest, 0.1 m/s^2 at Y 550.)
    learn_thrust_step = 0.05,
    -- Largest share of the turning strength one 0.5 s window may take away
    -- (on 3.0, 4 windows took it from 294 to its floor; at 0.1 a drop to half
    -- takes 3.3 s, from max_authority to the guess 14 s).
    learn_max_fall = 0.1,
    probe_limit = 0.2,    -- sideways force allowed until the bow axis is confirmed
    -- Sideslip: outside station keeping, drift past sway_engage (m/s) is braked
    -- with the same-side pullers until it is under sway_settle, then the sway
    -- force rests.
    sway_authority = 0.75, -- first guess: m/s^2 sideways at full RCS
    min_sway_authority = 0.02,
    sway_gain = 0.3,      -- (m/s^2) per m/s of sideslip
    sway_engage = 0.5,    -- m/s
    sway_settle = 0.15,   -- m/s
    sway_lag = 1.0,       -- s: drift the props' current spin will still add (they spin down slowly)
    sway_alert_time = 10, -- s of braking with the drift still growing before SIDEWAYS DRIFT GROWING shows
    turn_yield_drift = 0.5, -- m/s sideways (off target): the turn slows and the sideways force gets the RCS first
    turn_yield_rate = 3,  -- deg/s: turn rate cap while yielding
    turn_yield_speed = 2, -- m/s: only below this forward speed (turning in place; a cruise turn slides by design)
    yaw_lag = 0.8,        -- s: lead on yaw rate for turn force still spinning up or down
  },

  -- Identical position and velocity for this many seconds: the ship is not
  -- being simulated (chunk not ticking); control and learning pause.
  freeze_time = 1.0,

  -- NAV: 'goto' and routes (see ap2/nav.lua).
  nav = {
    speed = 25,            -- default transit speed, m/s ('spd' changes it while NAV flies)
    min_speed = 5,         -- slowest transit speed 'spd' may set
    min_transit_alt = 500, -- CLIMB and TRANSIT fly at least this high (ground Warium fire); a stop's Y is reached over the point
    brake_accel = 0.5,     -- planned deceleration approaching a stop, m/s^2
    stop_margin = 4,       -- blocks short of a stop where the transit profile reaches 0
    align_deg = 20,        -- no forward speed while the bow is further than this off the course
    capture = 8,           -- stop waypoint: HOLD takes over inside this distance
    pass_radius = 12,      -- fly-through waypoint: the next leg starts inside this distance
    translate_radius = 24, -- a stop this close when its leg starts is reached by translation alone
    climb_band = 1.5,      -- CLIMB ends within this many blocks of the transit altitude
    arrive = 1.0,          -- a stop counts as reached within this many blocks (with bearing and altitude)
    stop_speed = 0.5,      -- HOLD: the speed loop brakes until ground speed is under this (m/s)
    stop_push = 0.05,      -- and the rear thrust's props push under this (m/s^2); then station keeping holds the point
    pause_vy = 0.3,        -- a paused descent holds the height where its vertical speed fell under this (m/s)
    settle_time = 3,       -- s settled at a stop before the next leg starts
    max_legs = 20,
    max_points = 30,
    max_range = 20000,     -- blocks: a leg further than this from the ship (or the previous leg) is refused
  },

  -- Station keeping (HOVER, NAV HOLD, DOCK): see ap2/station.lua.
  station = {
    capture = 0.5,         -- HOVER takes its point once ground speed drops under this (m/s), where the hull will stop
    lead = 1.0,            -- s: steer on the hull's position this far ahead (server delay, paced writes, prop spin)
    pos_gain = 0.25,       -- (m/s) wanted per block of error
    plan_accel = 0.08,     -- m/s^2: the wanted speed slows at this rate approaching the point
    vel_gain = 0.4,        -- m/s^2 per m/s of speed error
    int_gain = 0.004,      -- m/s^2 per block-second (cancels steady pushes)
    int_limit = 0.08,      -- m/s^2
    int_zone = 2,          -- blocks: the integral only runs this close to the point
    max_accel = 0.15,      -- m/s^2 asked of the rear thrust or the RCS
    fwd_max = 2,           -- fastest fore/aft move, m/s
    side_max = 1.5,        -- fastest sideways move, m/s
    delay = 0.4,           -- s from a write to the props answering (fitted from recordings)
    learn_window = 0.5,    -- s per sample of each axis' learned gain
    learn_forget = 0.98,   -- per sample (about 25 s memory)
    learn_min_accel = 0.01, -- m/s^2 of modelled push needed to learn from a sample
    min_gain = 0.2,        -- learned gain bounds (real strength / the strength the speed and sway loops learned)
    max_gain = 8,
  },

  -- Flight recorder ('rec on'): one CSV row every 'every' control steps.
  rec = { every = 2, min_free = 100000 }, -- stops itself when the disk has less than min_free bytes

  -- Host inbox: commands in terminal syntax, one per line, written into this
  -- computer's folder on the server host. Replies are appended to log (started
  -- afresh once it is over log_max bytes); while the inbox was used in the last
  -- 'active' s, a status snapshot is written every 'poll' s.
  host = { inbox = "/ap2_host.in", log = "/ap2_host.log", status = "/ap2_host.status", poll = 1, active = 900,
    log_max = 20000 },

  -- DEBUG mode RPM for every controller (written to the block as is).
  debug_rpm = 15,

  -- RCS check (terminal 'rcs check' or SYS RCS CHECK, in HOVER): finds which
  -- controller is at which corner. Each corner pulls at rpm for 'on' s, then
  -- coasts while its effect is measured, then the hull settles.
  rcs_check = {
    rpm = 1000, on = 4, coast = 2, settle = 4,
    min_v = 0.03,         -- m/s: smaller changes in speed are not a reading
    min_deg = 0.1,        -- degrees: the two corners on a side must turn the hull this differently
  },

  -- Files on the flight computer.
  cal_file = "/ap2_cal.dat",
  mfd_file = "/ap2_mfd.dat",
  rcs_off_file = "/ap2_rcs.off",  -- present while the helm steers (rcs off)
  nav_file = "/ap2_nav.dat",      -- waypoints and the stored route
  rec_file = "/ap2_rec.csv",      -- flight recorder output
  crash_file = "/ap2_crash.log",  -- last error that stopped or restarted a task
}
