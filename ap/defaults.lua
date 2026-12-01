-- Configuration shared by every ship. ap/config.lua merges, in order:
-- these defaults, the hardware family's preset (ap/presets/<preset>.lua),
-- then the ship profile's tuning table. Peripheral names live in the ship
-- profile (ships/<name>.lua in the repo, /ap_ship.lua on the computer).
return {
  version = "4.0",
  -- rednet protocol shared by the flight and command computers of a ship.
  protocol = "apfleet",
  -- Optional: lock the command center to one flight computer ID. nil = the
  -- flight computer on the same VS ship (matched by ship ID), else the first heard.
  flight_id = nil,

  monitor_scale = 0.5,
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
  -- rear thrust pushes the hull, snaps it to the block grid, switches to it
  -- and remembers it (SYS shows "BOW AXIS CORRECTED").
  frame = {
    forward = { x = 1, y = 0, z = 0 },
    up = { x = 0, y = 1, z = 0 },
    bow_samples = 8,      -- 0.5 s windows with rear thrust before the bow axis is trusted
    bow_min_accel = 0.05, -- m/s^2 at full thrust: smaller responses are not trusted
    bow_snap_deg = 25,    -- the learned direction must be this close to a grid axis
    bow_streak = 4,       -- and give the same axis this many windows running
    -- A window also votes on the bow axis when its rear thrust should push
    -- this hard at the believed strength (m/s^2), even under the preset's
    -- frame.vote_force: that share of full thrust was 3 m/s^2 on a
    -- 30 m/s^2 rsc6 hull, which a cruise never asked for, so its bow never
    -- confirmed.
    vote_accel = 0.4,
  },

  loop_period = 0.1,    -- control loop period, seconds
  status_period = 0.25, -- telemetry broadcast period, seconds
  gravity = 10,         -- VS gravity, m/s^2

  -- Actuator pacing (see ap/bank.lua and ap/drivers/).
  actuator = {
    prop_slew = 32,       -- Clockwork props change spin by at most this RPM per tick
    min_interval = { lift = 1.0, thrust = 1.0, rcs = 1.0 }, -- seconds between writes to one actuator
    deadband = { lift = 10, thrust = 15, rcs = 100 },       -- smallest RPM change worth a write
    lift_fine = 5,        -- lift deadband while station keeping (10 cycled altitude 0.5 blocks live)
    lift_priority = 20,   -- a lift step this big (RPM) is written before rear thrust and RCS ...
    starve = 0.3,         -- ... unless they have waited this many s
    weight = { lift = 3, thrust = 2, rcs = 1.5 },            -- which group gets the next write
    rcs_min_rpm = 100,    -- smaller RCS commands are sent as 0 (finer pulses for a strong RCS)
  },

  altitude = {
    climb_rate = 6,       -- max climb, m/s
    descent_rate = 5,     -- max descent, m/s
    brake_accel = 1.0,    -- deceleration planned when arriving, m/s^2
    pos_gain = 0.5,       -- (m/s) per block of altitude error
    vel_gain = 1.0,       -- (m/s^2) per m/s of vertical speed error
    max_accel = 3,        -- largest commanded climb acceleration, m/s^2
    min_accel = -6,       -- largest commanded sink acceleration
    int_gain = 0.02,      -- altitude integral, (m/s^2) per block-second
    int_limit = 1.0,      -- integral limit, m/s^2
    int_zone = 6,         -- integral runs inside this many blocks
    -- Hover calibration. Lift = k * airDensity(y) * rpm^2 per prop, learned in flight.
    -- Keep the first guess low: on the ground the RPM is raised step by step
    -- until the hull lifts, but a guess far above the real hover launches it.
    default_hover_rpm = 430, -- first guess at sea-level density, before any learning
    min_hover_rpm = 100,  -- a calibration that says the hull hovers below this (at sea level) is not believed
    cal_window = 1.0,     -- seconds per calibration sample
    cal_rate = 0.5,       -- fraction of each sample applied (0..1)
    cal_max_vy = 15,      -- samples taken only while |vy| is below this, m/s
    liftoff_step = 0.88,  -- grounded and asked to climb: k *= this per window (+6.6% RPM)
    liftoff_accel = 1.0,  -- climb acceleration asked for while still on the ground, m/s^2
    -- Lift lost to the climb: the props climb into their own air. In game
    -- (2026-11-28, Y 200-550) a corner's lift fell to 0.64 of its hover
    -- value at 5.7 m/s up and rose to 1.11 at 1 m/s down: hover lift /
    -- (1 + 0.1 * vy) at every RPM and density. Unmodelled, k learned on the
    -- climb was 37 % low and the capture at Y 550 overshot 4 blocks. The
    -- loss is learned on the first steady climb of each flight. Start from
    -- 0: a guess above the hull's real loss drives the climb on (a light
    -- hull in the model flew off to Y 6000). Reverse lift is taken to lose
    -- it sinking (not measured in game).
    climb_loss = 0,       -- share of hover lift lost per m/s of climb at start (then learned): lift = hover lift / (1 + climb_loss * vy)
    climb_loss_max = 0.2, -- the learned climb loss stays within 0 .. this
    loss_vy = 2,          -- steady calibration windows faster than this (m/s) learn the climb loss, slower ones set the k it is learned against
    loss_lead = 0.75,     -- the lift share is taken for the speed this many s ahead at the commanded acceleration (one lift write a second)
  },

  speed = {
    max = 35,             -- hard speed cap, m/s
    cap_margin = 0.5,     -- the speed reference stops this far under the cap
    min_ramp = 0.3,       -- slowest reference ramp, m/s^2
    vel_gain = 1.0,       -- (m/s^2) per m/s of predicted speed error
    thrust_lag = 1.2,     -- minimum preview horizon; grows if paced RPM ramp-down needs longer
    int_gain = 0.15,      -- integral (m/s^2) per (m/s * s)
    stop_band = 0.2,      -- stopped: brake drift down to this (m/s), then the rear thrust rests
    hover_engage = 0.8,   -- stopped: drift (m/s) that wakes the rear thrust again
    hold_band = 0.3,      -- cruising within this of the target speed (m/s): thrust is held
    hold_release = 0.5,   -- release early enough to stay near either signed target, including the cap margin
    pitch_limit = 6,      -- degrees of acceleration-induced nose dip before thrust is held back
    jerk = 0.5,           -- m/s^3: the speed reference eases into its target this gently
    max_accel = 4,        -- largest acceleration asked for beyond drag, m/s^2 (strong thrusters spin up and down slowly)
    max_brake = 5,        -- and the largest deceleration while slowing down, m/s^2
    -- Thrust model a = A*f - D*v|v| (f = normalised force, rpm^2/cap^2),
    -- learned in flight and kept at sea-level air density.
    min_accel_full = 0.3, -- m/s^2 at full thrust: a learned or saved value below this is not believed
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
    -- Largest share of the turning strength one 0.5 s window may take away
    -- (in game 4 windows took it from 294 to its floor; at 0.1 a drop to
    -- half takes 3.3 s, from max_authority to the guess 14 s).
    learn_max_fall = 0.1,
    sway_gain = 0.3,      -- (m/s^2) per m/s of sideslip
    sway_lag = 1.0,       -- s: drift the props' current spin will still add (they spin down slowly)
    turn_yield_drift = 0.5, -- m/s sideways (off target): the turn slows and the sideways force gets the RCS first
    turn_yield_rate = 3,  -- deg/s: turn rate cap while yielding
    sway_alert_time = 10, -- s: a sideways brake this long (since engaging or the last turn) with the drift growing raises an alert
  },

  -- Identical position and velocity for this many seconds: the ship is not
  -- being simulated (chunk not ticking); control and learning pause.
  freeze_time = 1.0,

  -- A control step that keeps failing (Lua error or no ship telemetry) holds
  -- the ship safely; after this many seconds of continuous failure the
  -- computer reboots. The reason is written to crash_file.
  fault_reboot = 5,

  -- NAV: 'goto' and routes (see ap/nav.lua).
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
    max_range = 20000,     -- blocks: a leg further than this (from the ship or the previous leg) is refused as a typo
  },

  -- Station keeping (HOVER, NAV HOLD, DOCK): see ap/station.lua.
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
  -- afresh once it is over log_max bytes); while the inbox was used in the
  -- last 'active' s, a status snapshot is written every 'poll' s.
  host = { inbox = "/ap_host.in", log = "/ap_host.log", status = "/ap_host.status", poll = 1, active = 900,
    log_max = 20000 },

  -- DEBUG mode RPM for every actuator (written to the block as is).
  debug_rpm = 15,

  -- RCS check (terminal 'rcs check' or SYS RCS CHECK, in HOVER): finds which
  -- actuator is at which corner. Each corner pulls at rpm (preset) for 'on'
  -- s, then coasts while its effect is measured, then the hull settles.
  rcs_check = {
    on = 4, coast = 2, settle = 4,
    min_v = 0.03,         -- m/s: smaller changes in speed are not a reading
    min_deg = 0.1,        -- degrees: the two corners on a side must turn the hull this differently
  },

  -- Bomb bays (the bays themselves are in the ship profile). Drops need the
  -- doors open for door_settle s, Y >= bomb_min_altitude and
  -- bomb_min_interval s since the last salvo. Triggers pulse for bomb_pulse
  -- s; the doors close door_close_delay s after the pulse ends.
  -- Nuclear slots (kind = "nuke") are never used by drop or salvo: 'nuke'
  -- needs Y >= nuke_min_altitude and 'nuke confirm' within nuke_confirm s;
  -- the flares then fire nuke_flare_before s before the release and
  -- nuke_flare_after s after it.
  bombs = {
    bomb_min_altitude = 200,
    bomb_min_interval = 5,
    door_settle = 1,
    door_close_delay = 10,
    bomb_pulse = 0.5,
    sizes = { 1, 3, 5, 10, "all" },
    nuke_min_altitude = 250,
    nuke_flare_before = 2,
    nuke_flare_after = 1,
    nuke_confirm = 10,
  },

  -- Precision drop (CCRP, ap/ccrp.lua): the slot is released once it has
  -- been within tolerance blocks of the target centre, at a ground speed
  -- of at most max_speed m/s and level within 2 deg, for settle s.
  ccrp = { tolerance = 0.3, max_speed = 0.2, settle = 0.5 },

  -- Rocket pods and gun batteries (ap/rockets.lua), per pod kind. Flight
  -- law (blocks, per tick, read from Warium 1.3.5's code): the round
  -- appears spawn blocks ahead of the pod at speed, then each tick moves,
  -- velocity x drag, y - gravity, velocity x boost; the rockets detonate
  -- after life ticks (a shell is followed that long). A pod refires after
  -- cooldown s (its own cooldown plus a margin); its relay is on for pulse
  -- s. range_trim scales the range a solution aims for ('rocket trim').
  --   fire_spear:    Fire Spear missile hardpoint (cooldown 5 ticks)
  --   armor_peeler:  rocket pod with Armor Peeler rockets (5 ticks; they
  --                  detonate after 60 ticks instead of 70)
  --   battle_cannon: battle cannon breech with one barrel, firing AP: an
  --                  arrow-like shell at (3.3 + barrels / 1.25) x 2 blocks
  --                  per tick (x 2 with Ritchie's Projectile Library, which
  --                  Create Big Cannons brings), no boost, 20 ticks to
  --                  reload; it spawns barrels + 1.5 blocks ahead
  -- Warium also scatters each shot: about +-1 deg for the rockets (spread
  -- 2), +-2 deg for the cannon (spread 4); the solution aims the centre.
  -- An attack spreads count rounds over radius blocks; a round goes once
  -- heading and tilt are within aim_tol deg.
  rockets = {
    pulse = 0.1, radius = 8, count = 12, aim_tol = 0.5,
    kinds = {
      fire_spear = { speed = 6, drag = 0.99, gravity = 0.05, boost = 1.01, life = 70, spawn = 2, cooldown = 0.3, range_trim = 1 },
      armor_peeler = { speed = 6, drag = 0.99, gravity = 0.05, boost = 1.01, life = 60, spawn = 2, cooldown = 0.3, range_trim = 1 },
      battle_cannon = { speed = 8.2, drag = 0.99, gravity = 0.05, boost = 1, life = 200, spawn = 2.5, cooldown = 1.1, range_trim = 1 },
    },
  },

  -- Ship abilities switched on per ship in the profile (features = { ... }).
  -- Both need four independent lift corners.
  --   attitude: hold a commanded pitch and roll ('pitch', 'roll', 'level'),
  --             with the forces shared out over the tilted hull (ap/alloc.lua)
  --   bank:     bank into turns in CRUISE and NAV transit (needs attitude)
  features = { attitude = false, bank = false },

  -- Held attitude: largest commanded tilt (deg), how fast the target moves
  -- (deg/s), and the error (deg) counted as reached.
  attitude = { max_tilt = 60, rate = 10, settle = 1 },

  -- Banked turns: above min_speed (m/s) the hull rolls into the turn by up
  -- to max deg; slip_gain (m/s^2 per m/s) also banks against sideslip
  -- (0.3 left 4.4 m/s of sideslip in a 90 deg turn at 25 m/s in the model;
  -- 0.5 holds it under 3).
  bank = { min_speed = 10, max = 25, slip_gain = 0.5 },

  -- Damage tolerance (see ap/damage.lua). The ship profile's damage table
  -- is merged over this one. Detection always runs; reallocate switches on
  -- flying around what is found (driving the actuators differently).
  damage = {
    detect = true,
    reallocate = false,
    -- (The plan had 4 deg for 1.5 s. In the model an off-centre load tilts
    -- the hull to 4.9 deg for 1.5 s before the lift scales learn it; a dead corner
    -- passes 10 deg within 1 s, and two dead corners pass 25 deg, the
    -- impact limit, 0.7 s after 8.)
    tilt_deg = 8,         -- |pitch| + |roll| this far toward one corner (both at least 1 deg) ...
    tilt_time = 0.5,      -- ... for this many s: that lift corner is dead
    confirm = 4,          -- windows in a row a single lift or an RCS corner must look dead
    lift_dead = 0.3,      -- single lift: measured lift under this share of the model
    rcs_dead = 0.3,       -- RCS corner: effectiveness under this share of the best corner
    thrust_half = { 0.35, 0.65 }, -- two pushers: thrust ratio inside this band is one pusher out
    thrust_dead = 0.2,    -- one thruster: ratio under this
    thrust_yaw_min = 0.1, -- yaw coupling change (share of the turning strength) that names the side (plan: 0.15; the model's lone pusher reached 0.13)
    rcs_share = 0.7,      -- one pusher out: thrust allowed up to this share of the RCS turning strength
    sink_time = 3,        -- s at the lift cap and sinking (or off the cap again) to enter (leave) the descent
    sink_vy = -0.5,       -- m/s: sinking faster than this
    impact_dv = 3,        -- m/s change of any velocity component in one step: a hit
    impact_spin = 20,     -- deg/s change of yaw rate in one step
    impact_tilt = 25,     -- deg of pitch or roll
    impact_hold = 3,      -- s the recovery holds after the last sign of the hit
    impact_boost = 10,    -- s of faster relearning after it
    mass_step = 0.02,     -- share of the mass changed in one step
  },

  -- Files on the computer.
  cal_file = "/ap_cal.dat",
  mfd_file = "/ap_mfd.dat",
  bomb_file = "/ap_bombs.dat",   -- bombs used and salvo size
  rcs_off_file = "/ap_rcs.off",  -- present while the helm steers (rcs off)
  nav_file = "/ap_nav.dat",      -- waypoints and the stored route
  rec_file = "/ap_rec.csv",      -- flight recorder output
  crash_file = "/ap_crash.log",  -- why the flight program last restarted or rebooted
  role_file = "/ap_role",        -- this computer's role when the ship profile does not list it
  ship_file = "/ap_ship.lua",    -- the ship profile
}
