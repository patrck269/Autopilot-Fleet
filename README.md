# Autopilot 2.0

A ComputerCraft autopilot for a Valkyrien Skies airship driven by Clockwork propellers through Create rotation speed controllers. It climbs to a typed block height and holds it, learning hover power on its own at any height. It flies a bearing at a set speed up to 35 m/s, with the target speed reached through a ramp that arrives within 15 s, and slows down with reverse thrust. A command center shows fighter-style MFDs on monitors.

Needs CC: Tweaked and CC:VS (`ship` and `aero` APIs) on the ship's computers.

## Hardware

| Controller | Role | Cap |
|---|---|---|
| `Create_RotationSpeedController_17` | Rear thrusters. Positive RPM pushes forward; negative is reverse thrust | ±1500 |
| `Create_RotationSpeedController_16` | Elevation | ±2750 |
| `Create_RotationSpeedController_13` | Bow port puller | 0–2000 |
| `Create_RotationSpeedController_14` | Bow starboard puller | 0–2000 |
| `Create_RotationSpeedController_15` | Stern port puller | 0–2000 |
| `Create_RotationSpeedController_12` | Stern starboard puller | 0–2000 |
| `Create_Speedometer_1` | Main engine speed | |
| `Create_Stressometer_2` | Main engine stress | |

Names, caps, and a per-controller `sign` flip are in `ap2/config.lua`. The MFD monitors default to `monitor_4` through `monitor_7`. With `monitors = {}` every attached monitor is an MFD; add `monitor_min_blocks = { 2, 2 }` to use only those at least 2 blocks wide and 2 high (SYS lists the smaller ones, and a monitor that grows past the size becomes an MFD).

## Install

On each computer, run one line in the shell (not the Lua prompt), with that computer's role:

```
wget run https://raw.githubusercontent.com/patrck269/Autopilot-2.0/master/install.lua flight
```

The installer looks up the latest commit, downloads every file from that exact commit, sets `role` in `ap2/config.lua`, and reboots. If any download fails, nothing on the computer changes. An existing `startup.lua` or `ap2/config.lua` that differs from the new one is kept as `.bak`, so copy any peripheral-name edits back from `ap2/config.lua.bak`. Re-run the same line to update. Add a commit SHA after the role to install that exact version. The installed commit is written to `ap2/VERSION`.

The role can also be changed later in `ap2/config.lua`, or passed to the program (`startup flight`):

| Role | Computer | Needs |
|---|---|---|
| `flight` | Flight computer | Wired modem to the six controllers and both gauges, plus a modem for the command link |
| `command` | Command center | A modem for the link, plus advanced monitors |
| `both` | One computer does both | Everything above except a separate link modem |

At start-up each program checks every modem and peripheral it needs. Anything missing is listed on the terminal, and on the MFDs when they can be drawn. The flight computer needs the CC:VS ship API and a wired modem; until both are there it writes nothing, then starts on its own as soon as the missing device is attached. A missing controller, speedometer or stressometer does not stop it: it flies with the controllers that are there and shows "MISSING <controller>" (or "LOST <controller> AT <rpm> RPM" for one that drops off in flight, modelled at its last RPM) and "ENGINE GAUGE READ FAILED". A controller that comes back is picked up again. The command center runs on the terminal alone if no monitor is found.

A Lua error does not stop either program. A failed control step holds the ship (elevation at the hover RPM, rear thrust and RCS at 0), shows the error, and is retried every step; after `fault_reboot` (5) s of continuous failure the computer reboots. Any task that stops is restarted after 1 s. The last such error is in `/ap2_crash.log`. Saves go to a `.tmp` file first and are moved into place, so a crash mid-save cannot corrupt the calibration, waypoints or MFD layout.

Rednet commands must carry the ship's ID (`ship`); a command center that is not on the ship sends the ID from the status it shows.

Before the first flight, check controller direction with DEBUG (every prop at +15 RPM): positive RPM must pull on all four RCS corners and push the rear thrusters forward. A controller that turns backwards gets `sign = -1`. Then run `rcs check` once in a hover (below): DEBUG shows which way each corner pulls, but not *where* each controller sits.

The bow axis doesn't have to be right in `frame.forward` (default +X). The flight computer checks it against which way the rear thrusters push the hull (not the RCS, which would mislead it if its corner labels were wrong). It snaps the result to the block grid; if that differs, it switches to it while keeping the ship pointing where it is, and remembers it. SYS shows "BOW AXIS CORRECTED: HEADING NOW TRUE", and CAL shows the axis as learned, or as "config, confirmed". Until the axis is confirmed, the sideways brake is held to 20%.

### RCS check

If the heading isn't held and the ship strafes when it should turn, the RCS corner labels are probably wrong. For example, if RSC 15 really sits at stern *starboard*, the "right turn" pair (bow starboard + stern port) pulls both starboard corners and the ship strafes. SYS then shows "TURN COMMANDS DO NOT TURN THE SHIP: RUN 'rcs check'".

In HOVER, type `rcs check` (or SYS: RCS CHECK, then CONF CHECK). Each of the four controllers pulls at 1000 RPM for 4 s, one at a time, about 45 s in all. The elevation holds altitude; heading, sideslip and rear thrust rest. For each controller it measures which way the hull slides and turns. The side it slides toward is its side. Of the two on a side, the bow one swings the nose toward that side more than the stern one does. The SYS event log shows each reading and the result:

- "RCS LAYOUT MATCHES CONFIG": nothing to do.
- "RCS LAYOUT DIFFERS", with e.g. "STERN_STBD IS RSC15": type `rcs apply` (or SYS: RCS APPLY). The layout is saved with the calibration and the flight computer restarts with it. The lift keeps spinning, so it takes over in HOVER. The saved layout overrides the controller names in `ap2/config.lua` and survives reinstalls.
- "RCS CHECK UNCLEAR": a corner didn't move the hull clearly; nothing changes.

The sideways brake never gives up. If a drift grows while it brakes, the bow axis or the corner labels are wrong: run `rcs check`.

## Flying

| Command (terminal) | MFD | Effect |
|---|---|---|
| `alt 150` | AP: ALT ±1/±10, UFC: ALT SET | Target altitude (world Y) |
| `brg 90` | AP: BRG ±5, HSI: BRG ±1/±10/SYNC, UFC: BRG SET | Target bearing, 0 = N, 90 = E |
| `spd 30` | AP: SPD ±1/±5, SPD 0, UFC: SPD SET | Target speed, −35 to 35 m/s; negative backs up without turning |
| `hover` | HOVR | Climb or descend to the altitude and hold it. Brake to a stop, then hold that spot (station keeping) and the heading |
| `cruise` | CRZ | Altitude, bearing, and speed together |
| `stby` | STBY | Autopilot off: rear thrust and RCS to 0, elevation left as it is |
| `kill` | SYS: KILL then CONF KILL | Every controller to 0 immediately |
| `debug` | SYS: DEBUG then CONF DEBUG | Every controller at +15 RPM as written to the block (config `sign` not applied), to see which way each prop pushes. **The elevation drops to 15 RPM too, so an airborne ship falls.** Learning is paused. Leave with any other mode |
| `sync` | PFD: SYNC | Targets become the current altitude and heading |
| `recal` | CAL: RECAL then CONF | Forget the hover calibration: back to the 430 RPM first guess, learned again in flight |
| `rcs check` | SYS: RCS CHECK then CONF CHECK | In HOVER: find which controller sits at which RCS corner (see RCS check) |
| `rcs apply` | SYS: RCS APPLY | Use the layout the check found; saved, then the flight computer restarts |
| `rcs reset` | CAL: RCS RESET then CONF | Forget the learned RCS turning and sideways strength: back to the first guesses, learned again in flight. The corner layout from `rcs apply` and the bow axis stay |
| `rcs off` / `rcs on` | | Release the RCS (and fore/aft station keeping) to the Eureka helm, or take it back. Survives a reboot |
| `goto X Z [Y] [BRG]` / `goto <name>` | NAV: NAV GO | Fly to a point (NAV mode): climb to Y 500 or higher, transit bow-on, brake, station-keep onto the point, descend last, turn to the bearing |
| `wp save\|del <name>`, `wp list` | | Named waypoints (up to 30, saved in `/ap2_nav.dat`) |
| `route add X Z [Y] [BRG]\|<name>`, `route go\|clear\|list` | NAV: NAV GO, CLR ROUTE | A stored route of up to 20 legs; a leg with a bearing (and the last leg) is a stop, the others are flown through |
| `dock fwd\|aft\|port\|stbd\|up\|down N`, `dock turn N`, `dock here` | DOCK page | Move the held point N blocks along one ship axis or turn N degrees, from HOVER or a NAV stop |
| `rec on` / `rec off` | | Flight recorder: one CSV row every 0.2 s to `/ap2_rec.csv`, for `tools/rec_analyze.py`: state, targets, phases and the RPM on every controller, then air density (`rho`), the learned turning strength (`yaw_b`), the heading integral and yaw-rate command (`hdg_int`, `hdg_rcmd`), the speed phase (`spd_phase`) and the RPM asked of the RCS and rear thrust before pacing and slew (`d_rbp` … `d_thr`) |
| `help`, `help 2` | | Paged command list: up/down, PgUp/PgDn or the mouse wheel scroll it, Enter closes it |

If the flight computer reboots while the elevation is spinning, it takes over in HOVER at the current altitude (NAV never resumes on its own). If the ship stops being simulated (its chunk not ticking: position and velocity repeat exactly for 1 s), control and learning pause with "SHIP NOT MOVING (CHUNK NOT TICKING?): CONTROL PAUSED": the elevation waits at the believed hover RPM and the rear thrust and RCS rest.

Commands can also be written from the server host into `ap2_host.in` in the flight computer's folder; replies go to `ap2_host.log` (started afresh past `host.log_max` bytes) and a status snapshot to `ap2_host.status` (`python tools/ap2_host.py <folder> send "<command>"`; `send` refuses to overwrite a command file the computer has not taken within 3 s).

## MFDs

Each monitor is one MFD with option-select buttons around the edge. Top-row and side buttons belong to the page on screen. The bottom row is **MENU**, three format buttons (the lit one is shown), and **SWAP**.

- A format button shows that page. Pressing the lit one, or MENU, opens the format menu, which lists every page.
- A page is only shown on one MFD at a time. Picking a page that another MFD is showing moves it here and sends this MFD's old page there.
- SWAP exchanges two MFDs: 1↔2 and 3↔4, with an odd last display swapping with display 1.
- The layout is saved and comes back after a reboot.
- A monitor reached under two names (touching the computer and also wired to a modem) carries one MFD; SYS lists the second name.
- Pages fit any monitor size: they draw only inside the area between the buttons, and on narrow monitors (two blocks wide) AP, CAL, PFD and HSI move their extra columns onto extra lines.
- Every 5 s each MFD is written in full (`monitor_refresh`), so a player who joins or comes into range sees every page within 5 s. Without it a page that does not change could stay blank for them: the client holds ship chunks back until it knows the ship and drops monitor contents that arrive meanwhile.

| Page | Shows |
|---|---|
| PFD | Attitude (pitch ladder, roll), heading and bearing, ground and forward speed, altitude, target, vertical speed, altitude and speed phases |
| AP | Mode, every target against its actual value, bearing error, speed reference, hover RPM here and at the target, alerts |
| HSI | Heading-up compass rose with bearing bug and track, ground speed, drift, X/Z position |
| ENG | Main engine RPM, stress against capacity, each controller's applied and desired RPM against its cap. Orange: held by the stress limit. Magenta: changed by another computer. Red: missing |
| CAL | Ground or airborne, sample count, hover RPM here and at target, air density, lift constant, altitude trim, mass, learned thrust and drag, learned RCS turning and sideways strength, bow axis (learned or config). RECAL and RCS RESET |
| SYS | Link health, start-up errors and warnings, live alerts, event log (RCS check results), RCS CHECK, RCS APPLY, DEBUG, KILL |
| UFC | Keypad: type a number, then ALT, BRG, or SPD SET |

## How it flies

**Hover calibration.** Clockwork blade thrust is `0.5·ρ·v_tip²·C_L·area`, and tip speed is proportional to RPM, so lift in a hover is `k·ρ(y)·RPM²`. Climbing, the props lose lift to the air they climb into: on the 3.0 ship (same props; in game, Y 200–550) the lift at a given RPM fell to 0.64 of its hover value at 5.7 m/s up and rose to 1.11 at 1 m/s down, `1 / (1 + 0.1·vy)` at every RPM and density. So the lift is `k·ρ(y)·RPM² / (1 + c·vy)`; reverse elevation RPM pushes down, so it is taken to lose lift sinking instead (`vy` counted along its thrust; not measured in game). The flight computer measures vertical acceleration over 1-second windows against the RPM actually on the controller and refines the single constant `k`; steady windows faster than 2 m/s (`loss_vy`) learn the climb loss `c` instead, against the `k` of the last steady slow window, so a long climb does not teach `k` the climb's share (on 3.0 it did, and the capture at Y 550 then overshot 4 blocks with the props getting their lift back as the hull slowed). `c` starts at 0 (`climb_loss`; a guess above the hull's real loss drives a climb on) and stays under 0.2, so the first steady climb of a flight learns it. The RPM for an acceleration is taken at the speed the hull will have 0.75 s ahead (`loss_lead`). Hover RPM at any height is then `sqrt(g / (k·ρ(h)))`, with `ρ` from `aero.getAirDensity`. On the ground, while asked to climb, RPM steps up until the hull lifts. It only learns in HOVER and CRUISE: a parked ship with the elevation turning (STBY after DEBUG leaves it at 15 RPM) would otherwise learn that 15 RPM hovers. A calibration that puts the sea-level hover under `min_hover_rpm` (100) or over the elevation cap is never believed: learning stops at those limits, and such a saved value is replaced by the first guess at start-up. The learned values are saved to `/ap2_cal.dat`.

**Altitude.** The altitude error sets a vertical-speed command. That command is capped at 6 m/s up and 5 m/s down, and further limited near the target so the ship can still stop in time. A vertical-speed loop turns it into an acceleration, and the calibration turns that acceleration into RPM. Negative elevation RPM pulls down when the airborne hull needs more than gravity to slow a climb. The elevation is always closed-loop: holding a fixed RPM left a small force error that walked the hull out to the release band and back. The elevation deadband (10 RPM, 5 while station keeping) thins the writes, and a trim under 20 RPM does not jump ahead of rear thrust or RCS writes.

**Speed.** The signed speed reference ramps to the target in 12 s (a stop in 10.8 s), easing in at 0.5 m/s³, and stops 0.5 m/s inside either ±35 m/s cap. Control uses normalised force (`RPM²`) with acceleration and drag learned in flight from the change of world velocity along the bow (so a turn is not read as thrust), kept at sea-level air density and scaled by the density at the hull. A strength under 0.3 or over 30 m/s² at full is not believed. A preview of at least 1.2 s accounts for prop spin and the thrust still to shed; a stop's brake counts one more write interval, the time it keeps pushing before the next paced write can start winding it down (on 3.0 a brake left on backed the hull 15 blocks away from a NAV stop). Above 5 m/s (`firm_brake`) a stop that the preview says is still too fast brakes at `max_brake`, and the last 5 m/s are brought in proportionally: a 35 → 0 stop ends in 13.7–14.6 s however it is timed (14.7–15.6 s before). Slowing down uses negative RPM on the rear thrusters. Starting from rest, the reference waits while the props still push the other way. If acceleration pitches the nose past `pitch_limit` (6°), thrust is held back and the ramp pauses until the nose recovers. Once at cruise speed (within 0.3 m/s), the rear thrust is held at the RPM that balances drag and only recomputed if the speed drifts 0.5 m/s. Stopped (HOVER), the rear thrusters rest until drift passes 0.8 m/s, brake it under 0.2 m/s, and rest again.

**Heading and sideslip.** The RCS only pulls; no controller ever reverses. For a turn force `u` and a sideways force `s`, each corner gets `max(0, …)` of: bow starboard `u+s`, stern port `u−s`, bow port `−u−s`, stern starboard `s−u`. A pure turn is a diagonal pair (right: bow starboard + stern port; left: bow port + stern starboard), a pure strafe is a same-side pair (both starboard corners pull to starboard), and blends stay proportional. One corner on its own mostly strafes the hull, because the Eureka helm's stabilisation resists the turn. So RCS changes are written as one batch: corners turning down first, then corners turning up, each group on consecutive ticks and only started when the whole group fits the budget.

The bearing error sets a yaw-rate command, and a PI loop on yaw rate (taken from the change in heading between samples) gives a yaw acceleration, plus the learned yaw damping times the commanded rate (the torque that keeps a turn going against the hull's resistance). The integral only holds steady torques: it does not build while the turn profile limits the rate (a large turn in progress) until the hull has stopped turning; on the 3.0 ship it sat at its limit through a 130° turn and overshot the bearing by 10.8°. The turn profile and integral gain are limited for the 2000 RPM RCS so the ship does not bounce ±2° across a new bearing. The directions are fixed: positive RPM pulls on every corner. Only the turning and sideways *strength* is learned in flight, and commands are divided by it. Turning strength is only learned from half-second windows where the RCS makes at least 3% of its full turn force. Weaker windows mostly measure yaw from something else, such as an off-centre thrust line or a bump, and crediting that to a tiny RCS force inflates the strength. An inflated strength shrinks every turn command, and the ship stops turning. Windows in which the rear thrust's force moved by more than 0.05 of full, and the window after, are not learned from either (`learn_thrust_step`): an off-centre thrust line turns the hull while the push changes, which reads as the RCS turning it the wrong way (on the 3.0 ship it took the strength from 294 to its floor in 1.2 s). One window can lower the strength by at most 10% (`learn_max_fall`). The learned value stays between 0.1 and 50 deg/s² at full RCS. A saved value above 50 is discarded at start-up, and learning starts again from the first guess. If the RCS pulls at full for 3 s and the heading is still off, SYS shows "RCS AT FULL: HEADING NOT HELD".

Station keeping: a heading correction starts when the heading is more than 2° off (1° in CRUISE) or the hull turns faster than 0.5°/s, and stops within 0.5°. In between, the RCS holds the trim its integral learned (an off-centre thrust line, say) or rests. Outside station keeping, sideways drift over 0.5 m/s, including drift the ship already had when the autopilot took over, is braked with the same-side pair until it is under 0.15 m/s; then the sideways force rests. The smallest RCS pulse is 100 RPM. Heading gets first call on the RCS, except while turning in place with the hull sliding sideways faster than 0.5 m/s: then the turn is held to 3°/s and the sideways force goes first. The yaw-rate cap is 15°/s; the 0.15°/s² arrival deceleration still limits a 180° turn to about 9°/s. Turning and sideways strengths are kept at sea-level air density.

**Station keeping.** HOVER (once stopped under 0.5 m/s with the bow axis confirmed), NAV stops and DOCK hold a point with `ap2/station.lua`: fore/aft with the rear thrust, sideways with the RCS, without turning. Each axis steers on the hull's position 1 s ahead, asks for a capped speed toward the point and turns the speed error into at most 0.15 m/s², with an integral for steady pushes. Each axis learns its own strength at these small forces (m/s² at full, sea-level density, saved in the calibration) by least squares from half-second windows whose push at the believed strength reaches 0.01 m/s² (`learn_min_accel`). It starts from the saved strength, else follows the speed or sway loop's belief until the windows have pinned it (its spread under half the starting one), and is then kept absolute: those loops' beliefs only bound it (0.2–8 times theirs, `min_gain`/`max_gain`). Kept as a share of the sway loop's belief, it rose ninefold on the 3.0 ship when the transit taught the sway loop the RCS's real strength after the hold had taken its share against the first guess; at the stop the hold asked a seventh of the force it meant and swung ±4 blocks sideways for 86 s. `rcs reset` and a bow correction forget the strength per axis. In the hull model, with write delays, gusts and a steady push, it holds within 0.5 blocks.

**NAV.** CLIMB to the transit altitude (Y 500 or higher) while turning toward the point, holding the spot while it turns; TRANSIT bow-on at 25 m/s (`spd` changes it), braking along a 0.5 m/s² profile; HOLD inside 8 blocks of a stop: the speed loop brakes under 0.5 m/s first, going on down the transit's braking profile on the distance still ahead with a speed target that never rises (a sudden stop there braked harder than the rear thrust could unwind and backed the hull away from the point), then station keeping takes the point, the descent starts once within 3 blocks and nearly stopped (a drift pauses it at the height where it stops), and the ship turns to the bearing. Within 1 block for 3 s, the next leg starts; ARRIVED keeps holding. A stop within 24 blocks is reached by station keeping alone. The NAV and DOCK pages show the leg, distance and the held point.

Clockwork props don't follow the controller at once: the bearing changes spin by at most 32 RPM a tick, so 0 → 2000 RPM takes about 3.1 s, and spinning down takes as long. The flight computer models that spin. Every learner uses the force the props are really making, not the commanded RPM. The heading loop gets a lead for turn force still on its way, and the sideslip brake lets go early when the remaining spin will finish the job.

**Controller protection.** In Create 6.0.8 a rotation speed controller is destroyed when its flicker score passes 128; the score decays 1 per tick (20 a second). A target change detaches the controller and re-attaches it. Every block that gets its rotation *through* that controller drops to 0 (+5) and comes back (+5): its own props, and every controller downstream of it. On this ship the four RCS controllers are fed through the elevation controller but not through each other. So an elevation write costs the elevation and all four RCS +10 each, and an RCS write costs only itself. Every switch of the engine network between overstressed and not also costs every block +5. The layout is `actuator.downstream` in `ap2/config.lua`. The flight computer:

- models every controller's flicker score. A write charges 10 to the controller and everything downstream of it, plus 10 to every controller near the stress limit or with no stress reading. No write may take any score past 60. RCS and rear-thrust increases leave 20 of each RCS score free, so the elevation can always be written. KILL bypasses the budget; its zero writes add at most about 30, so the worst case stays near 90, under Create's 128
- writes each controller at most once a second. It skips changes under 10 RPM (elevation; 5 while station keeping), 15 (rear thrust) and 100 (RCS), but always writes a start or a stop. A running RCS batch goes first, then the elevation, then the largest need. Sign reversals pass through 0
- writes little when little is needed: two minutes of station keeping in calm air make 18 writes in the test world; with light gusts (±0.05 m/s²) about 3 a second, keeping every flicker score under 25
- reads the stressometer and learns stress per RPM. Consecutive writes to an RCS pair are learned together; otherwise the whole-network average would overestimate each corner and hold cruise steering near 181 RPM. Elevation gets first call on capacity. Coordinated RCS pairs get second call and may use up to 95%; rear thrust yields before steering is limited. Ordinary thrust remains under 85%. If the engine is overstressed anyway, rear thrust and RCS are cut to 0 and elevation is brought back under the limit
- re-reads every controller's target. If something else changed one (a player, another computer, the old autopilot), it leaves that controller alone for 5 s and shows it on SYS and ENG
- stops writing if another Autopilot 2.0 flight computer on the same ship is heard. The lower computer ID keeps control

If the engine can't hold a hover inside 85% at the target height, the ship stays lower (where the air is denser) and SYS shows "STRESS LIMIT: … HELD". Learning pauses while the engine is overstressed.

Before flying with Autopilot 2.0, make sure no other program writes to these controllers: shut down or clear the old autopilot computers, including its watchdog.

## Limits

- No controller can pitch the hull: the pullers are horizontal and the elevation is one shared controller. Nose dip is handled by limiting rear thrust, which can stretch an acceleration past 15 s on a hull that dips hard.
- RCS turning force is capped at 2000 RPM. A pulling pair at that cap gives about two-thirds of the force of the old 2500 RPM pushing-and-pulling arrangement. If the rear thrust line is far off the centre of mass, the heading can still drift during hard acceleration (SYS shows "RCS AT FULL").
- Gains are tuned against a simulated hull. In-flight learning covers lift, thrust, drag, and RCS strength and direction; the remaining gains are in `ap2/config.lua` if the real hull needs different ones.

## Tests

```
lua tests/test_flight.lua
lua tests/test_install.lua
lua tests/test_mfd.lua
lua tests/test_nav.lua
lua tests/test_actuators.lua
lua tests/test_store.lua
lua tests/test_guard.lua
python tests/cc/run.py <path to CraftOS-PC_console.exe>
```

`tests/test_flight.lua` flies the real control modules against `tests/world.lua`, a hull model with the Clockwork thrust law, air density, drag, RCS yaw, thrust misalignment, nose dip, prop lag, optional lift lost to climbing (`lift_inflow`), ground contact, and Create's flicker score. It checks liftoff, climbing and holding at several heights from wrong calibrations, cruise to 30 m/s within 15 s, the 35 m/s cap, reverse-thrust braking, heading hold, the pitch limit, KILL, and noisy telemetry. Cases 26–44 check `rcs off`, reverse cruise, closed-loop altitude, NAV (translation, climb first, descend last, routes, arrival braking, holding while turning), docking moves, station keeping within 0.5 blocks with write delays, gusts and wrong strengths, saved station strengths, density scaling, and pausing on a frozen ship. Case 53 climbs a hull that loses lift climbing from Y 199 to Y 550 under NAV (under 1 block of overshoot, the loss learned) and descends it to Y 200 within 1 block. Case 54 starts a NAV transit at Y 600 through an off-centre thrust line: the learned turning strength stays above 1 deg/s² through the rear thrust's ramps (it fell to the 0.1 floor before), and no RCS corner goes past 1800 RPM in the first 30 s. Case 55 turns 130° in place on a hull with strong yaw damping and stops within 1° of the bearing in under 60 s. Case 56 holds a stop at Y 600 with saved strengths after a sideways shove has taught the sway loop an RCS 10 times its first guess: sideways within 1 block, and within 0.5 blocks for good after 30 s. Case 57 stops a NAV leg at Y 600 with rear thrust 1.5 times the model's default and the in-game write delay: the hull backs away from the point under 2 blocks and never reverses faster than 0.5 m/s (5.7 blocks at up to 1.2 m/s before). `tests/test_nav.lua` checks the `goto`/`wp`/`route`/`rec`/`dock`/`help` parser and NAV state.

`tests/test_actuators.lua` checks KILL with a controller whose writes fail, slewing on after a failed write, and a controller lost in flight. `tests/test_store.lua` checks the atomic saves and `tests/test_guard.lua` the error isolation.

`tests/cc/run.py` boots the real `startup.lua` in [CraftOS-PC](https://www.craftos-pc.cc) with fake Create peripherals and monitors. It presses MFD buttons, types terminal and keypad commands, sends rednet commands (including one for another ship and one without a ship ID), flies a NAV leg, DOCK move and host inbox, and checks the missing-peripheral path and faults: an elevation controller missing at boot, a telemetry failure in cruise, a monitor that fails to draw, and every monitor detached.
