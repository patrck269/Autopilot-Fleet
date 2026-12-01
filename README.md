# Autopilot 4.0 (Autopilot-Fleet)

A ComputerCraft autopilot for Valkyrien Skies airships that fly on Clockwork propellers. One codebase flies every ship in the fleet; each ship is described by a profile in `ships/` that names its hardware. It climbs to a typed block height and holds it, learning hover power on its own at any height. It flies a bearing at a set speed up to 35 m/s, with the target speed reached through a ramp that arrives within 15 s, and slows down with reverse thrust. NAV flies to world points and routes, and station keeping holds a point within half a block. Ships with bomb bays drop bombs in salvos. It notices actuators that stop making force, hits and mass changes, and can fly around them. Fighter-style MFDs run on every monitor, and commands are typed on the terminal, sent over rednet or dropped into a host inbox.

Needs CC: Tweaked and CC:VS (`ship` and `aero` APIs) on the ship's computers.

## The fleet

| Folder | What |
|---|---|
| `ap/` | The autopilot. Every ship runs the same files |
| `ap/defaults.lua` | Every setting that is the same for every ship |
| `ap/presets/` | Settings per hardware family: `motor10` and `rsc6` |
| `ap/drivers/` | How the actuators are written: `motor` and `rsc` |
| `ships/<name>.lua` | One profile per ship: its computers, hardware family, peripheral names, bomb bays, damage switches and tuning |
| `startup.lua`, `install.lua` | Boot entry and the in-game installer |
| `tools/` | `fleet.py` (deploy from the server host), `host.py` (host inbox), `rec_analyze.py` (flight recorder) |
| `tests/` | Desktop suites, hull models, test ships and the CraftOS-PC harnesses |

### Hardware families

| Family | Preset | Driver | Actuators | Ships |
|---|---|---|---|---|
| Electric motors | `motor10` | `motor`: Create Crafts & Additions `electric_motor`, written with `setSpeed`, read with `getSpeed` | Each prop on its own motor, no shared engine | Bomber-Proto |
| Rotation speed controllers | `rsc6` | `rsc`: Create `Create_RotationSpeedController`, written with `setTargetSpeed`, read with `getTargetSpeed` | Every controller on one engine network, with a speedometer and stressometer on the main engine | Original-Ship, OG-Mothership |

The presets hold only what differs between the two families; everything else is in `ap/defaults.lua`.

| Setting | `motor10` | `rsc6` |
|---|---|---|
| `actuator.slew` (largest RPM change per write: thrust, lift, RCS) | 900, 300, 7500 | 400, 300, 1000 |
| Controller protection (`actuator.flicker_*`, `lift_reserve`, `stress_*`, `foreign_hold`) | — | yes (see Controller protection) |
| `altitude.hold_band` / `reverse_lift` | 0.5 blocks / no (pullers, never below 0) | 1.0 blocks / yes (negative elevation pulls down when airborne) |
| `level` (four-corner levelling gains) | yes | — |
| `speed.ramp_time` / `stop_time` | 14 s / 9.8 s | 12 s / 10.8 s |
| `speed.int_limit`, `probe_force` | 0.5 m/s², 2 % | 2.0 m/s², 100 % |
| `speed.accel_full` / `max_accel_full` / `top_speed` (first guesses and bounds) | 30 / 250 m/s² / 900 m/s | 1.5 / 30 m/s² / 40 m/s |
| `speed.firm_brake` | — | 5 m/s |
| `heading.yaw_authority` (first guess, min, max; deg/s² at full RCS) | 140 (5.6–2800) | 2.5 (0.1–50) |
| `heading.sway_authority` (first guess, min; m/s² at full RCS) | 42 (1.1) | 0.75 (0.02) |
| `heading.sway_engage` / `sway_settle` | 0.2 / 0.08 m/s | 0.5 / 0.15 m/s |
| `heading.learn_min_force`, `learn_thrust_step`, `probe_limit` | 0.00053, 0.005, 0.0036 | 0.03, 0.05, 0.2 |
| `heading.turn_yield_speed` | — | 2 m/s (a cruise turn may slide) |
| `heading.yaw_lag` | 1.0 s | 0.8 s |
| `frame.vote_force`, `motion_min_sway` | 0.0125, 0.0009 | 0.1, 0.05 |
| `station.follow_until_learned` | no | yes |
| `rcs_check.rpm` | 2000 | 1000 |
| `mfd_defaults` (first page of displays 1–4) | PFD, BOMB, HSI, ENG | PFD, HSI, ENG, SYS |

### Ship profiles

A profile is a Lua file that returns one table. It is the repo's `ships/<name>.lua`, and on each of the ship's computers it is installed as `/ap_ship.lua`. Calibration and other saved data stay on the computer.

```lua
return {
  name = "Bomber-Proto",                -- letters, digits, '-' and '_', at most 24; equal to the file name
  computers = { [12] = "both" },        -- ONE line: computer id -> "flight" | "command" | "both"
  preset = "motor10",                   -- "motor10" | "rsc6"
  driver = "motor",                     -- "motor" | "rsc"
  actuators = {                         -- ids from the fixed vocabulary below
    lift_bow_port = { name = "electric_motor_7", cap = 5500, sign = 1, label = "E7 LIFT BOW PORT" },
    -- ...
  },
  gauges = nil,                         -- or { speedometer = "Create_Speedometer_1", stressometer = "Create_Stressometer_2" }
  downstream = nil,                     -- rsc: { lift = { "bow_port", "bow_stbd", "stern_port", "stern_stbd" } }
  monitors = {},                        -- {} = every attached monitor is an MFD; or a list of names
  monitor_min_blocks = nil,             -- or { 2, 2 }: only monitors at least 2 wide and 2 high
  bays = {},                            -- bomb bays (see Bomb bays); {} = none
  anchor = nil,                         -- or { relay = "redstone_relay_93" }: a Eureka anchor (see Anchor)
  damage = { reallocate = false },      -- merged over the damage defaults (see Damage tolerance)
  features = { attitude = false, bank = false }, -- held attitude, banked turns (four lift corners; see Held attitude)
  tuning = {},                          -- any setting, merged last
  draft = true,                         -- only on wizard-made profiles not yet adopted
}
```

- **Actuator ids.** RCS: `bow_port`, `bow_stbd`, `stern_port`, `stern_stbd`, all four. Lift: `lift` (one prop or controller) or `lift_bow_port`, `lift_bow_stbd`, `lift_stern_port`, `lift_stern_stbd` (four corners). Rear thrust: `thrust` (one) or `thrust_port`, `thrust_stbd` (two pushers). Each entry needs `name` (the peripheral) and `cap` (RPM); `sign` defaults to 1 and `label` to the id in capitals. Caps are equal within a group, and driver `rsc` supports only the single `lift`. A profile that breaks a rule stops the program with one of: `ship profile: lift needs 1 or 4 actuators`, `ship profile: thrust needs 1 or 2 actuators`, `ship profile: rcs needs bow_port, bow_stbd, stern_port, stern_stbd`, `ship profile: <group> caps differ`, `ship profile: driver rsc supports one lift controller`, `ship profile: unknown actuator <id>`.
- **The order actuators are written and shown in** comes from the profile: lift, then RCS then thrust on driver `motor`; lift, then thrust then RCS on driver `rsc`.
- **Settings.** `ap/config.lua` merges `ap/defaults.lua`, then `ap/presets/<preset>.lua`, then the profile's `tuning`. A table in `tuning` is merged key by key (`tuning = { speed = { max_brake = 4 } }` changes one value); a list replaces the whole list. `damage` is merged over the `damage` defaults the same way. Every value is read at program start: reboot after editing.
- **Editing a ship.** Edit `ships/<name>.lua` in the repo, commit it and deploy. An install or deploy writes the repo's profile over `/ap_ship.lua`, so edits made on the computer are lost.

| Ship | Computer | Family | Hardware |
|---|---|---|---|
| `Bomber-Proto` | 12 (`both`) | `motor10` | Four lift corners, four RCS corners, two pushers; bay `MAIN` with 46 bombs |
| `Original-Ship` | 3 (`both`) | `rsc6` | One elevation, one rear thrust, four RCS controllers (all `sign = -1`), all fed through the elevation; gauges `Create_Speedometer_0`, `Create_Stressometer_0` |
| `OG-Mothership` | 6 (`both`) | `rsc6` | One elevation, one rear thrust, four RCS controllers fed through the elevation; gauges `Create_Speedometer_1`, `Create_Stressometer_2`; MFDs only on monitors at least 2×2 blocks |

### Roles

| Role | Computer | Needs |
|---|---|---|
| `flight` | Flight computer | A wired modem to the actuators, gauges and relays, plus a modem (wired or wireless) for the command link |
| `command` | Command center | A modem for the link, plus advanced monitors |
| `both` | One computer does both | A wired modem; flight and command talk inside the computer |

A computer's role is its entry in the profile's `computers`. A computer not listed there takes the word in `/ap_role` (the installer writes it). `startup flight` (or `command`, `both`) starts in that role whatever the profile says; with no argument, no profile entry and no `/ap_role` the program stops with `this computer has no role in ship <name>: run install.lua, or start it as: startup flight | startup command | startup both`.

Flight and command computers talk over rednet (protocol `apfleet`). The flight computer takes rednet commands only when they carry its VS ship ID (`ship`): a command center on the ship sends its own ship's ID, one off the ship sends the ID from the status it shows. A command center can be locked to one flight computer ID with `tuning = { flight_id = <id> }`; otherwise it follows the flight computer on its own ship, else the first one heard.

## Hardware

### Bomber-Proto (`motor10`)

| Motor | Label | Role | Cap |
|---|---|---|---|
| `electric_motor_7` | E7 | Lift, bow port (puller) | 0–5500 |
| `electric_motor_2` | E2 | Lift, bow starboard (puller) | 0–5500 |
| `electric_motor_5` | E5 | Lift, stern port (puller) | 0–5500 |
| `electric_motor_3` | E3 | Lift, stern starboard (puller) | 0–5500 |
| `electric_motor_6` | R6 | RCS, bow port (puller) | 0–15000 |
| `electric_motor_1` | R1 | RCS, bow starboard (puller) | 0–15000 |
| `electric_motor_4` | R4 | RCS, stern port (puller) | 0–15000 |
| `electric_motor_0` | R0 | RCS, stern starboard (puller) | 0–15000 |
| `electric_motor_8` | L8 | Port pusher on the stern, facing aft. Positive RPM moves the ship forward; negative is reverse thrust | ±10000 |
| `electric_motor_9` | S9 | Starboard pusher on the stern, facing aft | ±10000 |
| `redstone_relay_59` | | Bomb bay doors. Every side on closes them; off opens them | |
| `redstone_relay_13` to `redstone_relay_58` | | One bomb each. Every side is pulsed to drop it | |

Each motor gets its own RPM, and the motors draw no rotational load from a shared engine. The bomber's pusher and RCS props are small: measured on 2026-11-22, both pushers at 10000 RPM give about 32 m/s² and a speed of 20 m/s needs only a few hundred RPM.

### Original-Ship and OG-Mothership (`rsc6`)

| Role | Original-Ship | OG-Mothership | Cap |
|---|---|---|---|
| Rear thrust. Positive RPM pushes forward; negative is reverse thrust | `Create_RotationSpeedController_10` | `_17` | ±1500 |
| Elevation | `_11` | `_16` | ±2750 |
| Bow port puller | `_6` | `_13` | 0–2000 |
| Bow starboard puller | `_9` | `_14` | 0–2000 |
| Stern port puller | `_8` | `_15` | 0–2000 |
| Stern starboard puller | `_7` | `_12` | 0–2000 |
| Main engine speed | `Create_Speedometer_0` | `Create_Speedometer_1` | |
| Main engine stress | `Create_Stressometer_0` | `Create_Stressometer_2` | |

`downstream` lists which controllers get their rotation through which: on both ships the four RCS controllers are fed through the elevation, and on Original-Ship the rear thrust too.

### Eureka helm brake: off

When nobody sits at the helm, Eureka pushes the ship toward a stop with a force capped near 0.84 m/s² (`linearStabilizeMaxAntiVelocity` in the server's `serverconfig/valkyrienskies/vs_eureka.toml`). It cancelled every small thrust (1500 RPM on both of the bomber's pushers only crept the ship at 0.08 m/s), so the server runs with it at `0.0` and the autopilot does all station keeping. Edit that file only while the server is stopped: the server writes its values back on shutdown. Measured with the brake off: about 0.05 m/s² of drag at 35 m/s, so the hull coasts.

## Install in game

On the computer, run one line in the shell (not the Lua prompt):

```
wget run https://raw.githubusercontent.com/patrck269/Autopilot-Fleet/master/install.lua [ship] [commit]
```

The ship name is the argument, else the name in an existing `/ap_ship.lua`, else it asks `Ship name: ` (letters, digits, `-` and `_`, at most 24 characters). The installer looks up the latest commit (or takes the SHA given), downloads every file from that exact commit, and only then writes anything: if a download fails, nothing on the computer changes. A `startup.lua` that differs from the new one is kept as `startup.lua.bak`. The installed commit is written to `/ap/VERSION`. It then fetches `ships/<ship>.lua` from the same commit:

| Repo profile | On this computer | What happens |
|---|---|---|
| Found | `/ap_ship.lua` of the same ship | Update: the code and the repo's profile are installed |
| Found | No profile of that name | It prints `'<name>' already exists in the fleet (computers <ids>).` and `Installing it here makes this computer part of that ship and uses its config.`, then asks `Type the name again to confirm, or Enter to cancel: `. Anything but the name cancels with nothing changed |
| Not found | A local profile of that name (a draft) | The code is updated and the local profile kept |
| Not found | Nothing of that name | A new ship: after the files are written the setup wizard runs (`/ap/setup.lua <name>`) |

A computer that the repo profile does not list in `computers` asks `Role (flight/command/both): ` and writes the answer to `/ap_role`. The computer reboots 3 s after a successful install.

### Setup wizard (new ships)

`/ap/setup.lua <name>` finds the flight controls by turning them one at a time:

1. `Props will turn at 15 RPM one at a time. Is the ship on the ground? (y/n)`: anything but `y` stops it.
2. It counts the attached `electric_motor`, `Create_RotationSpeedController`, `redstone_relay`, `monitor`, `Create_Speedometer` and `Create_Stressometer` peripherals.
3. Driver: `motor` with only electric motors, `rsc` with only controllers, else it asks.
4. The role of this computer.
5. `Lift props: 1 or 4` (driver `rsc`: one elevation controller) and `Rear thrusters: 1 or 2`.
6. Each actuator device in name order turns at 15 RPM; the wizard lists the ids still unassigned and asks which prop turned (`0 = not a flight control`), then sets it back to 0. If an id is left unassigned, nothing is written.
7. A cap per group (Enter takes the default: motor lift 5500, RCS 15000, thrust 10000; rsc 2750, 2000, 1500). Every `sign` is 1 and labels are written in the fleet's style (`E7 LIFT BOW PORT`, `RSC16 ELEV`).
8. Gauges: on driver `rsc` the only speedometer and stressometer, or a pick from a list; on driver `motor` only if asked for. Driver `rsc` also asks whether the RCS controllers are fed through the elevation (`downstream`).
9. Weapons: `Bomb bays (0-4)`, then per bay its name, door relays and the signal that opens each, rows and columns, the relays of every slot (`same+N` repeats the previous answer with each trailing number raised by N), nuclear slots and the bay origin; then `Flare relays` and `Rocket pods (0-8)` with name, relay, yaw, pitch and kind (`spear`, `peeler` or `cannon`); then the `Anchor relay` (empty = none). Every relay must be an attached `redstone_relay` and used once.
10. It writes `/ap_ship.lua` with `draft = true`, `computers = { [<this id>] = "<role>" }`, the preset of the driver, the bays, flares, pods and anchor answered, `monitors = {}` and `damage = { reallocate = false }`, loads it the way the flight program will (a profile that does not load is deleted), and prints `Run on the host: fleet.py adopt <name>`.

The ship flies on the draft; SYS shows `SHIP PROFILE IS A DRAFT: run fleet.py adopt <name>` until a profile from the repo replaces it. Run the DEBUG direction check before flying: the wizard does not know which motors turn backwards.

## Deploy from the host

`tools/fleet.py` runs on the server host from the repo root (standard-library Python). It reads the gitignored `tools/fleet.local.json`:

```json
{ "server_dir": "<Minecraft server folder>", "rcon_host": "<server address>" }
```

The world folder (`level-name`) and the RCON port and login come from `<server_dir>/server.properties` on every run; nothing secret is kept in the repo. Computer folders are `<world>/computercraft/computer/<id>`.

| Command | Does |
|---|---|
| `python tools/fleet.py list` | Every ship in `ships/`, each computer's role, what is installed (code folder and the first 7 characters of `VERSION`) and whether it is on, off or unloaded (RCON `computercraft dump`; `?` when RCON can't be reached) |
| `python tools/fleet.py status <ship>` | Sends `wp list` through each computer's host inbox and prints the reply and the fresh status snapshot |
| `python tools/fleet.py deploy <ship>` / `deploy --all` `[--force] [--wait MIN]` | Installs the committed `HEAD` on the ship's computers (see below) |
| `python tools/fleet.py adopt <name>` | Finds the computer folder whose `ap_ship.lua` has that `name` and `draft = true`, writes it to `ships/<name>.lua` without the draft line and prints the `git add` / `git commit` line. Refused if `ships/<name>.lua` exists |

`deploy` refuses a working tree that is not clean (`working tree is not clean: commit first`): computers get exactly what is committed, profile included. For each ship it first checks every running flight (or `both`) computer through the host inbox. A ship counts as safe when it is on the ground, in STBY or KILL, in HOVER under 0.5 m/s, or in NAV with phase ARRIVED under 0.5 m/s. Otherwise it prints `<ship> is flying (<mode>, gs <x>): not deployed` and skips the ship; `--wait MIN` checks again every 30 s for up to MIN minutes, and `--force` skips the check. Then, per computer (flight and `both` computers before command-only ones):

1. `computercraft shutdown #<id>` and wait (up to 10 s) until it reports off.
2. Copy the code folders, `startup.lua`, `ap_ship.lua` and every `ap*_*.dat` save to `<world>/computercraft/fleet-archive/<ship>/pre-<short sha>/` (`-1`, `-2`, … when that exists).
3. Delete the code folders (`ap/` and those of earlier autopilot installs), extract `git archive HEAD ap startup.lua` with the committed bytes, write `ap_ship.lua` from `ships/<ship>.lua` at `HEAD` and `ap/VERSION`, and byte-compare every file against git. Save files and `/ap_role` are never touched.
4. `computercraft turn-on #<id>`, only if it was on before, and wait up to 30 s for `wp list -> OK` in the host log. A computer that does not answer, or whose `/ap_crash.log` appeared or changed, fails the deploy.

Exit code 0: everything deployed; 2: a ship was flying and skipped; 1: an error.

## Save migration

On every boot `ap/migrate.lua` runs before anything else. For each of `cal.dat`, `mfd.dat`, `nav.dat` and `rcs.off`, if `/ap_<file>` does not exist it is copied from `/ap3_<file>` (Autopilot 3.0), else from `/ap2_<file>` (Autopilot 2.0). `/ap3_bombs.dat` becomes `/ap_bombs.dat` with each used bomb's relay number turned into its slot key (`25` → `redstone_relay_25`). A new file that already exists is never overwritten, the old files are left in place, and recorder, crash-log and host-inbox files are not carried over. A save that fails to migrate (a full disk) leaves the flight program to start from its first guesses.

## Start-up checks

At start-up the flight computer checks the ship API and a wired modem (and, in role `flight`, a modem for the link). Anything missing is listed on the terminal and on every MFD. Nothing is written to the actuators until the list is clear; the flight loop then starts on its own as soon as the missing device is attached. Actuators never hold up the start: the ship flies with the ones present, the alerts show "MISSING <label>" for one absent since boot, and a peripheral of the wrong type where an actuator should be is a warning. An actuator that disappears in flight shows "LOST <label> AT <rpm> RPM": it is modelled at its last RPM (a cut control line leaves it turning), the closed loops keep flying with what is left, and learning stops for the groups it affects. One that comes back is read again and used. A missing speedometer or stressometer is a warning and shows "ENGINE GAUGE READ FAILED". Missing bomb relays are only warnings ("Missing door relay <relay> (bay <name>)", "Missing bomb relays: …"): the ship still flies, and a bay whose door relays are not all there refuses to open. On start the flight loop switches every bomb trigger off and closes every bay's doors. The command center needs no monitors: without any it runs on the terminal alone.

### Faults in flight

A failing control step (no ship telemetry, or a Lua error in the autopilot) does not stop the program. The alerts show "SHIP TELEMETRY: …" or "CONTROL ERROR: …", NAV drops to HOVER, and the actuators get a safe hold: in a flying mode the lift at the learned hover RPM with rear thrust and RCS at 0, in KILL everything at 0, otherwise rear thrust and RCS at 0 and the lift left alone. Each step tries again; after 5 s of continuous failure (`fault_reboot`) the computer reboots and the reason goes to `/ap_crash.log`. A bomb bay, status, host inbox, recorder, command, writer or peripheral error is shown as "<PART> ERROR: …" and the rest runs on. If the flight loop or the command center stops anyway, it is started again after 1 s and the error is written to `/ap_crash.log`. A monitor that raises is reported as "DISPLAY ERROR" on the terminal and the monitors are scanned again; a monitor that comes back gets its pages back. In KILL an actuator whose write fails is retried every 0.5 s without holding up the others. Saves go to a `.tmp` file that then replaces the old one, so a cut-off save never leaves a damaged file; a failed calibration save shows "CALIBRATION SAVE FAILED" and is tried again 30 s later.

### A second flight computer

Each flight computer broadcasts its status. If one hears another flight computer on the same VS ship, the lower computer ID keeps control: on driver `rsc` the other stops writing and shows "CONTROLLERS LOCKED: ANOTHER FLIGHT COMPUTER DRIVES THIS SHIP". Before flying, make sure no other program writes to the ship's actuators.

## DEBUG direction check

Before the first flight, land and type `debug` (or SYS: DEBUG then CONF DEBUG). Every actuator turns at +15 RPM as written to the block. Positive RPM must pull on every lift corner (four-corner ships) and all four RCS corners, and push the rear thrust forward. An actuator that turns backwards gets `sign = -1` in the ship profile; deploy and restart. Then lift off in HOVER and type `rcs check` once: DEBUG shows which way each corner pulls, but not *where* each one sits.

The bow axis doesn't have to be right in `frame.forward` (default +X). The flight loop checks it against which way the rear thrust pushes the hull (not the RCS, which would mislead it if its corner labels were wrong). It snaps the result to the block grid; if that differs, it switches to it while keeping the ship pointing where it is, and remembers it. SYS shows "BOW AXIS CORRECTED: HEADING NOW TRUE", and CAL shows the axis as learned, or as "config, confirmed". A half-second window counts when its rear thrust pushes `frame.vote_force` of full thrust (0.0125 on `motor10`, 0.1 on `rsc6`), or `frame.vote_accel` (0.4 m/s²) at the learned thrust strength if that is less: on a strong hull a cruise never asks for a tenth of full thrust (Original-Ship, 29 m/s² at full, never confirmed its bow). Until the axis is confirmed, the sideways brake is held to 20%, the rear thrust only probes (`speed.probe_force`), four lift corners are not levelled, and HOVER holds no point: it only brakes drift over 0.8 m/s, so a hull under a steady push wanders (in the model 55 blocks in 2 minutes, and HOVER alone took 7 minutes to confirm the axis). Cruise forward once on a new hull: in the model the axis confirms within 10 s. The confirmed axis is saved, so later flights level and hold a point from the start.

### RCS check

If the heading isn't held and the ship strafes when it should turn, the RCS corner labels are probably wrong. For example, if R4 really sits at stern *starboard*, the "right turn" pair (bow starboard + stern port) pulls both starboard corners and the ship strafes. SYS then shows "TURN COMMANDS DO NOT TURN THE SHIP: RUN 'rcs check'".

In HOVER, type `rcs check` (or SYS: RCS CHECK, then CONF CHECK). Each of the four RCS corners pulls for 4 s, one at a time (2000 RPM on `motor10`, 1000 on `rsc6`: `rcs_check.rpm`), about 45 s in all. The lift holds altitude; heading, sideslip and rear thrust rest. For each corner it measures which way the hull slides and turns. The side it slides toward is its side. Of the two on a side, the bow one swings the nose toward that side more than the stern one does. The SYS event log shows each reading and the result:

- "RCS LAYOUT MATCHES CONFIG": nothing to do.
- "RCS LAYOUT DIFFERS", with e.g. "STERN_STBD IS R4": type `rcs apply` (or SYS: RCS APPLY). The layout is saved with the calibration and the computer restarts with it. The lift keeps spinning, so it takes over in HOVER. The saved layout overrides the RCS names in the profile and survives reinstalls.
- "RCS CHECK UNCLEAR": the observations do not identify one layout; nothing changes. A bearing change still counts as evidence when sideways motion is too small. With outward-facing pullers, right yaw indicates bow starboard or stern port (`BS/SP`); left yaw indicates bow port or stern starboard (`BP/SS`). Other corners' slide measurements can resolve the remaining choice. Yaw alone cannot distinguish a misplaced actuator from reversed thrust, so it never saves an arbitrary layout.

For yaw-only responses, the log also reports the lateral pull direction **if the named mounting location is correct**. For example, a right turn from a correctly mounted bow-port corner indicates a starboard pull, not its expected port pull. This is a direction warning, not proof that its mounting label is correct.

The sideways brake never gives up. If a drift grows while it brakes, the bow axis or the corner labels are wrong: run `rcs check`.

## Flying

| Command (terminal) | MFD | Effect |
|---|---|---|
| `alt 150` | AP: ALT ±1/±10, UFC: ALT SET | Target altitude (world Y) |
| `brg 90` | AP: BRG ±5, HSI: BRG ±1/±10/SYNC, UFC: BRG SET | Target bearing, 0 = N, 90 = E |
| `spd 30` / `spd -5` | AP: SPD ±1/±5, UFC: SPD SET | Signed target speed, clamped to −35…+35 m/s. Negative backs up while keeping the bow on the selected bearing; engage CRUISE to drive it. In NAV it sets the transit speed instead (5…35 m/s) |
| `spd 0` | AP: SPD 0, between SPD +1 and SPD −1 | Brake to a stop and rest the rear thrust while retaining altitude/heading control. With `rcs off`, release the rear thrust instead of station-keeping braking |
| `hover` | HOVR | Climb or descend to the altitude and hold it. Brake to a stop, hold heading, then hold the point where the ship came to rest (fore/aft with the rear thrust, sideways with the RCS) |
| `cruise` | CRZ | Altitude, bearing, and speed together |
| `stby` | STBY | Autopilot off: rear thrust and RCS to 0, lift left as it is |
| `kill` | SYS: KILL then CONF KILL | Every actuator to 0 immediately |
| `debug` | SYS: DEBUG then CONF DEBUG | Every actuator at +15 RPM as written to the block (profile `sign` not applied), to see which way each prop pushes. **The lift drops to 15 RPM too, so an airborne ship falls.** With the lift turning above 15 RPM, `debug` is refused unless the ship is on the ground in HOVER, CRUISE or NAV: type `debug confirm`. Learning is paused. Leave with any other mode |
| `sync` | PFD: SYNC | Targets become the current altitude and heading |
| `recal` | CAL: RECAL then CONF | Forget the hover calibration: back to the 430 RPM first guess, learned again in flight |
| `rcs check` | SYS: RCS CHECK then CONF CHECK | In HOVER: find which actuator sits at which RCS corner (see RCS check) |
| `rcs apply` | SYS: RCS APPLY | Use the layout the check found; saved, then the computer restarts |
| `rcs reset` | CAL: RCS RESET then CONF | Forget the learned RCS turning and sideways strength (station keeping's sideways strength too): back to the first guesses, learned again in flight. The corner layout from `rcs apply` and the bow axis stay. Refused while an RCS actuator is lost: `rcs check` needs all four |
| `rcs off` / `rcs on` | SYS: RCS OFF / RCS ON | Hand horizontal station keeping to the Eureka helm: corner RCS rests at 0, heading/sideslip control stops, and the rear thrust stops braking fore/aft drift in HOVER or zero-speed CRUISE. Nonzero CRUISE propulsion and altitude hold stay active. `rcs on` resumes from the current speed and heading. The setting survives a reboot (`/ap_rcs.off`) |
| `doors open [bay]` / `doors close [bay]` | BOMB: DOOR OPEN / DOOR CLOSE | Bomb bay doors: the named bay, or every bay with doors (see Bomb bays) |
| `salvo 1` (`3`, `5`, `10`, `all`) | BOMB: 1 3 5 10 ALL | Bombs per drop |
| `drop [bay]` | BOMB: DROP (the bay shown) | Drop one salvo from the named bay, or from every ready bay |
| `reload [bay]` | BOMB: RELOAD then CONF RELOAD (the bay shown) | Mark the bombs of the named bay (or of every bay) loaded again |
| `nuke [bay]`, then `nuke confirm` | BOMB: NUKE then CONF NUKE | Nuclear release from a `kind = "nuke"` slot, Y ≥ 250, with flares (see Nuclear slots and flares) |
| `flare [s]` | — | Fire the flare relays for s seconds (default 2, at most 10) |
| `target X Z [Y]` / `target clear` | — | The weapons target block (shown on BOMB and NAV; not saved) |
| `ccrp [nuke] [bay]`, `ccrp arm`, `ccrp confirm`, `ccrp off` | BOMB: CCRP / CCRP OFF, ARM (CONF ARM for a nuke) | Precision drop of one bomb exactly over the target (see Precision drop) |
| `rockets [spear\|peeler\|cannon] X Z Y [radius] [count]`, `rockets arm`, `rockets off`, `rocket trim <f> [kind]` | BOMB: RKT ARM, RKT OFF | Rocket or battle cannon attack from the hover (see Rocket pods and gun batteries) |
| `damage` / `damage clear` | — | List the actuators found dead; forget them (see Damage tolerance) |
| `anchor` (`anchor on`) / `anchor off` | — | Power the ship's Eureka anchor relay, or release it (see Anchor) |
| `pitch <deg>` / `roll <deg>` / `level` | UFC: PIT SET / ROL SET | Hold a nose angle (− = nose down) or a bank (+ = starboard down), within ±60°; `level` returns to level. HOVER, CRUISE or NAV, on ships with four lift corners and `features.attitude` (see Held attitude) |
| `goto X Z [Y] [BRG]` / `goto <name>` | — | NAV to a world point (see Navigation). It cruises at Y 500 or higher and descends to Y over the point; without Y it stays at the cruise altitude. With BRG the ship turns to it there. Y is clamped to −64…2000; a leg more than 20000 blocks (`nav.max_range`) from the ship or the previous leg is refused as a typo |
| `wp save <name>` / `wp del <name>` / `wp list` | — | Named waypoints: the current position, altitude and heading (up to 30, saved in `/ap_nav.dat`) |
| `route add X Z [Y] [BRG]` / `route add <name>` | — | Append a leg to the stored route (up to 20). A leg with BRG is a stop; others are flown through |
| `route go` / `route clear` / `route list` | NAV: NAV GO, CLR ROUTE then CONF CLEAR | Fly the stored route (it is kept), empty it, or show it |
| `rec on` / `rec off` | — | Flight recorder (see Flight recorder) |
| `dock fwd 5` (`aft`, `port`, `stbd`, `up`, `down`), `dock turn -10`, `dock here` | DOCK: STEP 1/2/5/10, FWD/AFT/PORT/STBD, UP/DOWN, BRG −/+, HOLD HERE | Docking: hold a point N blocks along one ship axis, or turn N degrees in place (see Docking) |

Type `help` for the list. It pages to fit the terminal: up/down, PgUp/PgDn or the mouse wheel scroll it, `help 2` opens page 2 and Enter closes it. If the flight computer reboots while the lift is spinning, it takes over in HOVER at the current altitude (NAV never resumes on its own), unless the anchor holds the ship (see Anchor). If the ship stops being simulated (its chunk not ticking: position and velocity repeat exactly for 1 s), control and learning pause with "SHIP NOT MOVING (CHUNK NOT TICKING?): CONTROL PAUSED": the lift waits at the believed hover RPM and the rear thrust and RCS rest.

## Held attitude and banked turns

Ships with four independent lift corners can hold a commanded attitude: `features = { attitude = true }` in the ship profile. Other ships answer `needs independent lift engines`; a ship with the feature off answers `attitude hold is off for this ship`.

- **Commands.** `pitch <deg>`, `roll <deg>` (each within ±`attitude.max_tilt`, 60) and `level`. The levelling holds the target with its PD loop plus an integral (`level.ki_att`) against the hull's own stability. AP shows PIT and ROL rows (target and actual), UFC has PIT SET and ROL SET.
- **Force allocation (`ap/alloc.lua`).** The altitude, speed, station keeping and sideways loops keep asking for accelerations in the level frame. Tilted, the lift, the pushers and the RCS push along the hull's own axes, so the wanted world acceleration is rotated into the hull frame: pitched nose down the lift leans forward and the pushers hold the ship back. The loops see the props' forces as the level frame gets them; nothing is learned while a tilt over 2° is held; a measured correction (`tilt_trim`) takes out what the thrust and lift models miss at that attitude.
- **The tilt waits for the props.** The attitude target moves at up to `attitude.rate` (10°/s) but holds while the pushers' or the RCS's props lag what the new tilt asks of them by more than 0.1 m/s², and stays within 2° (pitch) or 3° (roll) of the hull. The pushers' writes are paced (900 RPM a second), so in the model a −50° pitch takes about 55 s and the hull keeps within 2 blocks of its point; levelling out from −35° takes about 36 s within 1.5 blocks.
- **Alerts.** `ATTITUDE NOT REACHED: LIFT DIFFERENTIAL AT LIMIT` (tilt error from the commanded attitude over 5° for 10 s with a corner at 0 or at its cap), `ATTITUDE: THRUST CANNOT HOLD POSITION` (the allocated thrust or sideways force at its limit for 3 s). The first can take about three minutes on a hull too stiff for its lift: the levelling integral has to wind a corner to 0 or its cap first (in the model, with half the hull's lift-differential authority, a −60° pitch stops at −50° and the alert comes after about 185 s).
- **Leaving the flying modes.** STBY, KILL and DEBUG drop a commanded pitch or roll to 0; the next HOVER, CRUISE or NAV levels from the attitude the hull is in.
- **Banked turns** (`features = { attitude = true, bank = true }`). In CRUISE and NAV transit above `bank.min_speed` (10 m/s), with no commanded roll, the hull rolls into the turn: `atan(a_lat / g)` with `a_lat = v_fwd · r_cmd − bank.slip_gain · v_side`, at most `bank.max` (25°). The tilted lift then makes the turn's sideways force and the sideways brake is not used. In the model a 90° turn at 25 m/s keeps the sideslip under 3 m/s (7.7 without banking).

Attitude and banking are off on every ship until switched on in its profile.

## Anchor

A Eureka anchor makes the ship static while it is powered: VS stops moving it. Wired to a redstone relay, `anchor = { relay = "redstone_relay_93" }` in the profile (`on_signal = false` if the relay's output reaches the anchor inverted), the flight computer drives it:

- `anchor` (or `anchor on`) drops HOVER, CRUISE or NAV to STBY (rear thrust and RCS to 0, the lift left as it is, nothing learned) and sets the relay on all six sides. KILL and DEBUG stay as they are. While it holds, the alerts show `ANCHORED: TYPE 'anchor off' TO RELEASE` and HOVER, CRUISE, `goto` and `route go` answer `anchored: type 'anchor off' first`.
- `anchor off` sets the relay back. With the lift still turning (the ship anchored in the air), it takes over in HOVER at the height the ship is at and answers `anchor released: HOVER at Y <y>`; otherwise it stays in STBY.
- The relay's output is the anchor's state: it is read back at start-up and whenever the relay is attached again, so a computer that reboots anchored stays in STBY.
- A missing relay is a start-up warning (`Missing anchor relay <name>`) and the commands answer `anchor relay <name> missing`; a ship without one answers `no anchor on this ship`. The relay counts toward "used once in the whole ship"; a malformed entry stops the program with `anchor needs relay (and on_signal true or false)`.

A ship anchored by hand (a lever on the anchor) is not seen: put the autopilot in STBY first, or in HOVER it keeps raising lift that does nothing and learns a wrong hover.

## Navigation

`goto` and `route go` fly in NAV mode. They need RCS on, the ship in the air and a confirmed bow axis (cruise forward once on a new hull). While NAV flies, `alt`, `brg` and `sync` are refused; `hover` (or any other mode) takes over and ends NAV, and `rcs off` drops it to HOVER.

Each leg climbs first and descends last. The ship cruises at the highest of its altitude, the leg's Y and Y 500 (`nav.min_transit_alt`, above the reach of ground Warium fire), and only descends to a stop's Y once it is within 3 blocks of it. A stop without Y is held at the cruise altitude.

| Phase | What happens |
|---|---|
| CLIMB | Climb (or stay) at the transit altitude while turning toward the point; no forward speed. Once stopped, station keeping holds the spot while the ship turns |
| TRANSIT | Bow on the point at the NAV speed (25 m/s, `spd` changes it). Speed follows a 0.5 m/s² braking profile that reaches 0 four blocks short of the next stop; no forward speed while the bow is more than 20° off the course, and station keeping holds the spot while it turns. A fly-through leg hands over to the next one 12 blocks out |
| HOLD | Inside 8 blocks of a stop: the speed loop first brakes the ship to under 0.5 m/s with the rear thrust no longer pushing (or until it rests it). The brake goes on down the transit's braking profile on the distance still ahead, and its speed target never rises, so it never brakes harder than the rear thrust can unwind (in game a sudden stop there backed the hull 15 blocks away from the point). Then station keeping moves the hull onto the point without turning (rear thrust fore/aft up to 2 m/s, RCS sideways up to 1.5 m/s) and holds it within 0.5 blocks. The descent starts once the ship is within 3 blocks and nearly stopped; drifted further off, it brakes the descent and holds the height where it stopped (it does not climb back). The ship turns to the stop's bearing. Within 1 block, at the bearing and altitude for 3 s, the next leg starts |
| ARRIVED | The last stop is reached; the ship keeps holding there |

A stop closer than 24 blocks when its leg starts is reached in HOLD alone, sideways or backwards if need be, without the climb to Y 500 (that is not a cruise). A stop without a bearing keeps the heading the ship had when it got there. The last leg of a route is always a stop.

### Docking

The DOCK page (through MENU) moves the held point by the selected step: 1, 2, 5 or 10. FWD, AFT, PORT and STBD move it that many blocks along the ship's bow or beam, taken from the bearing being held, not the momentary heading. UP and DOWN move it that many blocks in Y. BRG − and BRG + turn the held bearing that many degrees, in place. HOLD HERE holds the current position. The same moves are typed as `dock fwd 5`, `dock turn -10` or `dock here`.

- **Where a move starts:** in HOVER, from the current position, target altitude and bearing. In a NAV hold (HOLD or ARRIVED at the last leg), from the held point, so repeated presses add up exactly: three FWD 10 presses hold 30 blocks ahead.
- **How it flies:** the new point is held in NAV by translation alone, however far it is: no climb to Y 500 and no turn toward it. A lower Y is reached once within 3 blocks of the point.
- **Refused:** in CRUISE, STBY and other modes, and while NAV is still climbing or in transit.
- **Precision:** station keeping holds the point within 0.5 blocks, so a 1-block step moves the hull 1 block.

## Flight recorder

`rec on` writes five rows a second to `/ap_rec.csv` (overwritten each time) until `rec off`: time, mode, position, API velocity, attitude, yaw rate, targets, speed reference, altitude phase, whether the heading correction and the sideways brake are active, NAV phase and the RPM on every actuator in the ship's order (`lbp lbs lsp lss` or `lift`, `rbp rbs rsp rss`, `pp ps` or `thr`), then air density (`rho`), the learned turning strength (`yaw_b`, deg/s² at full RCS at sea level), the heading loop's integral and yaw-rate command (`hdg_int`, `hdg_rcmd`), the speed phase (`spd_phase`) and the RPM the autopilot asked of the RCS and rear thrust (`d_rbp` … `d_pp d_ps` or `d_thr`; the actuators get it paced and slew-limited). The alert list shows RECORDING while it runs. It stops on its own, with "RECORDER FULL", when the computer has under 100 kB free.

On the host, `python tools/rec_analyze.py ap_rec.csv` prints (it reads either family's columns):

- `PHANTOM_VELOCITY yes|no`: the hull stood still (by position) for 5 s or more while the velocity API read over 0.5 m/s different (frozen rows do not count)
- `ALT_P2P`: the largest peak-to-peak altitude error over 30 s or more at one altitude target (climbs and descents left out)
- `HDG_P2P`: the same for heading error in HOVER, counted from the first time the heading is within 2° of the bearing (a commanded turn is not sway)
- `HDG_AFTER_PUSHER` / `HDG_AFTER_LIFT`: the share of HOVER heading corrections that started within 2 s of a rear thrust (or lift) RPM change
- `FROZEN_ROWS`: rows whose position and velocity equal the row before (the ship was not ticking)

## Host inbox

From the server host, commands can be dropped into the flight computer's folder in the world save (`computercraft/computer/<id>`): `ap_host.in` holds terminal-syntax commands, one per line. The flight loop runs them about once a second, deletes the file and appends each reply to `ap_host.log` as `<time> <command> -> OK|REJECTED <reply>` (started afresh once it is over 20000 bytes, `host.log_max`). For 15 minutes after the last command it also rewrites `ap_host.status` every second (mode, position, heading, targets, phases, alerts, recorder rows). `python tools/host.py <folder> send "hover" "rec on"` writes the inbox atomically and prints the replies; if an earlier inbox is still there after 3 s it stops with "inbox not consumed: is the computer running?". `status` and `log` print the other two files. `fleet.py status` and `fleet.py deploy` use the same inbox.

## Bomb bays

A ship has any number of bomb bays, or none (`bays = {}`: no BOMB page unless it has rocket pods, no bomb line on the command center, and bay commands answer "no bomb bay on this ship"). Each bay is listed in the profile:

```lua
bays = { {
  name = "MAIN",
  doors = { { relay = "redstone_relay_59", open_signal = false } },     -- {} = no doors (always ready)
  slots = { { relays = { "redstone_relay_14" }, x = 0, y = 1 }, ... },   -- one bomb per slot
} }
```

- **Doors.** A list of door relays, each with `open_signal`: the output (on all six sides) that opens that door. Opening a bay sets every door relay to its own `open_signal` in one call; closing sets every one to the opposite. A bay's doors count as present only if every door relay is there.
- **Slots.** One bomb each: a list of one or more trigger relays and a position, `x` blocks toward starboard and `y` blocks toward the stern, from one fixed point of the hull shared by all bays. A drop turns every relay of each chosen slot on (all six sides) in one call and off again 0.5 s later (`bombs.bomb_pulse`). A slot is available only if every one of its relays is there. A slot's **key** is its first relay name: it names the slot in the save file, the preview and the map.
- **Rules.** `doors` and `relays` are always lists. A relay may appear once in the whole ship. A bad bay stops the program with `bomb bay <name>: slot <n> needs relays, x and y`, `bomb bay <name>: door <n> needs relay and open_signal` or `bomb relay <relay> is listed twice`.
- **Bay names** in commands match in any case; an unknown name answers `no bay named <x>`.

| Command | Effect |
|---|---|
| `doors open [bay]` / `doors close [bay]` | The named bay's doors, or every bay with doors. Opening is refused ("doors relay missing") if a door relay of a target bay is missing; closing is refused while a drop is in progress |
| `salvo <n>` | Bombs per drop: 1, 3, 5, 10 or `all` (`bombs.sizes`) |
| `drop [bay]` | One salvo from the named bay, or from every ready bay together |
| `reload [bay]` | Mark the named bay's bombs (or every bay's) loaded again |

A bay is ready when it has no doors, or its doors have been open for 1 s (`door_settle`). A drop is refused, with the reason on the BOMB page and in the reply, when:

- a drop is still in progress
- no bay asked for is ready (doors relay missing, doors closed, or doors opening)
- the ship is below Y 200 (`bomb_min_altitude`)
- the last salvo was less than 5 s ago (`bomb_min_interval`)
- fewer bombs are left in the ready bays than the salvo size, or none

A salvo fires at once. The bombs are picked as far apart as the bays allow (largest smallest distance between any two), then so that the bombs left stay centred on the mean position of all slots, then the lowest slots in listing order. The used slots and the salvo size are saved to `/ap_bombs.dat` (`{ used = { slot keys }, size = n|"all" }`) before any trigger fires, so a crash mid-drop never re-drops a bomb. The doors of each bay that dropped close on their own 10 s after the trigger pulse ends (`door_close_delay`).

### Bomber-Proto's bay

Bay `MAIN` holds 46 bombs in two columns (`x` 0 = port, 1 = starboard) of 23 rows (`y` 1 at the bow end to 23 at the stern), behind one door relay (`redstone_relay_59`, powered = closed). The port column runs 14 to 34 from the bow, then 13, then 35; the starboard column runs 58 down to 36 from the bow. So the numbering starts at 14 in the port-bow corner and runs counterclockwise, with 13 between 34 and 35.

### Nuclear slots and flares

A slot with `kind = "nuke"` (default `"bomb"`) is never used by `drop` or a salvo; the BOMB page draws it orange and shows `NUKES <n>` for its bay. `nuke [bay]` picks the first unused nuclear slot (of the named bay, or any), checks it as for a drop plus Y ≥ 250 (`bombs.nuke_min_altitude`; else `nuke needs Y >= 250`) and answers `NUKE <key> READY: type 'nuke confirm' within 10 s` (`nuke_confirm`). Confirmed in time, the flares fire, 2 s later (`nuke_flare_before`) the checks are made again and the slot's relays pulse together (or the event log shows `NUKE ABORTED: <reason>` and nothing is released), and the flares go on for 1 s more (`nuke_flare_after`). One nuke per command; a late confirm answers `no nuke waiting for confirmation`. On the BOMB page NUKE (shown for a bay with nuclear slots) needs a second press within 3 s, CONF NUKE, which sends both commands.

Flare relays are listed in the profile, `flares = { "redstone_relay_60", ... }` (`{}` = none). While flares fire, every game tick the next relay is switched on (all six sides) and the one before off; a single relay alternates on and off. The flight computer runs them in their own task. `flare [s]` answers `no flare relays on this ship` without any.

### Precision drop (CCRP)

A bay with `origin = { x, y, z }` (the shipyard block of its `x = 0, y = 0` slot: the Targeted Block F3 shows when looking at that bomb) can drop one bomb exactly over a block. `target X Z [Y]` sets the block; `ccrp [nuke] [bay]` (in HOVER or at a NAV stop) picks the slot a salvo of 1 would drop from that bay (the first bay with an origin; with `nuke` its first unused nuclear slot) and holds the ship by translation alone (the docking hold), the point moved every step so that the slot hangs over the block centre: slot position = origin + `x` along the hull's starboard axis − `y` along its bow axis + 0.5, through CC:VS `transformPositionToWorld`. The state is POSITIONING, READY (slot within 0.3 blocks of the block centre, ground speed ≤ 0.2 m/s, pitch and roll within 2°: `ccrp.tolerance`, `ccrp.max_speed`) or RELEASED. `ccrp arm` opens the bay doors (a nuke also needs `ccrp confirm` within 10 s) and shows `CCRP ARMED: AUTO RELEASE`; once READY has held for 0.5 s (`ccrp.settle`) and the bay is ready, the slot is released (a nuke through the flare sequence, aborted if it is no longer READY), the event log shows `CCRP RELEASED <key> <dx> <dz>` (the slot's miss in blocks) and the hold goes on. No lead is applied: the bomb leaves at standstill. `ccrp off`, a mode change or `target clear` ends it. A bay without an origin answers `bay <name> has no origin: precision drop unavailable`. The hold runs as a one-leg NAV stop: `ccrp` from a NAV stop replaces the route. The BOMB page's CCRP button uses the bay shown; a precision nuke is started from the terminal (`ccrp nuke [bay]`).

### Rocket pods and gun batteries

Ships with four lift corners and `features.attitude` can fire weapons fixed to the hull and fired by a redstone relay, `pods = { { name = "L", relay = "redstone_relay_70", yaw = 0, pitch = 0, kind = "fire_spear" }, ... }` (`yaw` degrees to starboard of the bow, `pitch` degrees above the deck: the angle the weapon itself is set to fire at; `{}` = none). `kind` picks the flight law, read from Warium 1.3.5's code (`rockets.kinds.*`):

| `kind` | Weapon | Round | Life | Refire |
|---|---|---|---|---|
| `fire_spear` (default) | Fire Spear missile hardpoint | 6 blocks/tick, ×0.99 drag, −0.05 gravity, ×1.01 boost, from 2 blocks ahead | detonates after 70 ticks | 0.3 s |
| `armor_peeler` | Rocket pod with Armor Peeler rockets | the same | detonates after 60 ticks | 0.3 s |
| `battle_cannon` | Battle cannon breech with one barrel, AP | 8.2 blocks/tick (×2 from Ritchie's Projectile Library, which Create Big Cannons brings), ×0.99 drag, −0.05 gravity, from 2.5 blocks ahead | followed 200 ticks | 1.1 s (20-tick reload) |

From Y 300 on a target at Y 64 the Fire Spear reaches about 400 blocks, the Armor Peeler 330 and the battle cannon 640. Warium scatters each shot (spread 2 for the rockets, 4 for the cannon: about ±1° and ±2°); the solution aims the centre.

`rockets [spear|peeler|cannon] X Z Y [radius] [count]` (HOVER; defaults 8 blocks, 12 rounds) groups the pods by equal yaw, pitch and kind, solves the launch elevation for each group with its kind's flight law from where the ship hovers, and picks the group needing the least tilt (only that kind's groups when a kind is given; `no <kind> pods on this ship` without one). It turns to the bearing, holds the tilt (pitch for pods within 45° of the bow or stern, roll otherwise), and answers `<group>: range <R> blocks, <dh> high: elevation <e> deg, flight <t> s` (or `out of range: ...` with the distance to close, or `solution needs <n> deg of tilt (limit 60)`). The state is AIMING, then READY when heading and tilt are within 0.5° (`aim_tol`). `rockets arm` fires the rounds at points spread over the radius (a sunflower pattern), each once the hull is on its aim, the group's pods in turn, each pod at most once per its kind's refire time, its relay on for 0.1 s (`pulse`); after the last round (DONE) the hull levels. `rockets off` stops and levels. `rocket trim <f> [kind]` (0.5–2) scales the range aimed for, for the session, for that kind or every kind, after watching where a salvo lands (`tuning.rockets.kinds.<kind>.range_trim` for good). BOMB shows the attack as `RKT`, `PLR` or `GUN`. Other ships answer `needs independent lift engines`; a pod `kind` other than the three stops the program with `rocket pod <n> kind must be fire_spear, armor_peeler or battle_cannon`.

## Damage tolerance

`ap/damage.lua` watches for actuators that are present (their peripheral answers) but make no force, for hits on the hull and for mass changes. Detection runs on every ship (`damage.detect`, default on) while flying (HOVER, CRUISE, NAV, airborne, not during an RCS check or a frozen chunk). It only reads the control loops:

| Detector | What it looks for |
|---|---|
| Lift corner (four corners) | The lift turning at more than half the hover RPM and the hull tilted `damage.tilt_deg` (8°, `|pitch| + |roll|`) toward the same lowest corner for `tilt_time` (0.5 s): that corner is dead. Tilted along one axis only (the other under 1°), both corners at the low end or side are. On a hull without a helm (see Levelling) the hull must also accelerate toward that corner, beyond what the props' modelled spin explains, by over 0.2 `level.authority` (a dead corner makes about 0.5): its swings marked working corners dead. Only with a confirmed bow axis and no held tilt |
| Single lift | `confirm` (4) altitude windows in a row whose measured lift is under `lift_dead` (30 %) of what the props should make with the hover calibration of the last minute, while the lift turns at 80 % of the hover RPM or more |
| RCS corner | Each corner's effectiveness, fitted by least squares from the yaw and sideways acceleration of the same half-second windows the heading learner uses. A corner that pulls and stays under `rcs_dead` (30 %) of the best corner for `confirm` windows in a row is dead. A corner whose effectiveness turns negative (its props sit at another corner) is not counted dead: that is what `rcs check` is for |
| Rear thrust | The measured thrust against the strongest thrust model of the last minute, median of 6 windows. One thruster: under `thrust_dead` (20 %) is dead. Two pushers: inside `thrust_half` (35–65 %) the thrust is weak; the side is named from the yaw the thrust now makes (its change from the healthy thrust-to-yaw coupling of at least `thrust_yaw_min` of the turning strength): a hull pushed to turn right has lost its starboard pusher. Only with a confirmed bow axis and at least 0.3 m/s² of modelled thrust; the healthy coupling is the one recorded with the strongest thrust model of the last minute |
| Impact | In one control step a velocity change of `impact_dv` (3 m/s) on any axis, a yaw-rate change of `impact_spin` (20°/s), pitch or roll past `impact_tilt` (25°), or the mass changing by more than `mass_step` (2 %). The other detectors start afresh, and pause while the hold runs: `impact_hold` (3 s) after the last sign, extended while the hull spins faster than three times `heading.max_rate` or is tilted more than 10° |

A dead actuator stays dead until `damage clear` (or a reboot). `damage` lists them ("dead: …", "no damage found", or "no dead actuator; rear thrust weak"). Alerts:

- `DEAD <label>: NO FORCE` per dead actuator (ENG shows it red with `DEAD`)
- `THRUST WEAK: A PUSHER MAY BE OUT` while the side is not known
- `IMPACT: RECOVERING` while the hold runs
- `DAMAGE: RE-ALLOCATION OFF (ALERT ONLY)` when anything is dead and re-allocation is off

The SYS event log notes each finding once (`DEAD <label> (<why>)`, `THRUST WEAK`, `IMPACT: …`, `IMPACT RECOVERED`, `DAMAGE CLEARED`).

### Re-allocation

With `damage = { reallocate = true }` in the profile the autopilot flies around what is dead or gone (no peripheral). **Re-allocation is off on all three ships**; it is switched on per ship in its `ships/<name>.lua` and deployed. With it off nothing above changes how the actuators are driven.

- **Models.** A dead actuator's force counts as 0 in the bank's force model and the heading model.
- **Lift on three corners.** One corner out: the other three make the same total force and pitch and roll moments, the opposite corner carrying only what the levelling needs; the out corner is commanded 0 and the altitude loop's lift cap becomes `cap / √2` so no corner passes its cap. Two diagonal corners out: the same with the opposite corner at 0 too. Alert `LIFT ON THREE CORNERS`.
- **RCS on three corners.** One corner out: heading comes first. A request that needs the lost corner becomes a turn with an equal sideways force away from it (a sideways force toward it is cut to what the turn leaves reachable), made by the three corners left. Two or more out: the usual mix on what is left. Alerts `RCS ON THREE CORNERS`, `RCS: <n> CORNERS OUT`.
- **One pusher out** (two-pusher ships): the heading command feeds forward the yaw the lone pusher makes, its integral restarts, and the speed loop's force is limited to what `rcs_share` (70 %) of the RCS turning strength can hold against that yaw. The turning strength is not learned meanwhile. Alert `ONE PUSHER OUT: THRUST LIMITED`.
- **Not enough lift.** Entered when flying and airborne with the single lift out, three lift corners out (or two on one end or side), or the lift at the altitude loop's cap for `sink_time` (3 s) while sinking faster than 0.5 m/s below the target. While it lasts the lift does what the altitude loop asks (corners that are out get 0), rear thrust is 0, the RCS holds the heading and brakes sideways drift, NAV keeps its phase without stepping, and nothing is learned; the hover calibration goes back to the strongest of the last minute. It ends when the lift has been off its cap for 3 s with nothing out (after `damage clear`, or a lost actuator back), or the hull is on the ground; the mode carries on. Alert `NOT ENOUGH LIFT: DESCENDING`.
- **Impact recovery.** On entry the heading integral, the speed loop and station keeping are reset (HOVER takes a new point where the hull stops). While it holds and until the spin has stopped: rear thrust 0, the RCS turns only, toward zero yaw rate, and nothing is learned; then it turns back to the bearing from a fresh integral. After it ends, for `impact_boost` (10 s) the hover calibration learns twice as fast and the lift corner scales (reset to 1) four times as fast.
- **Mass change.** Entered like a hit; the hover calibration and the thrust model are scaled by old mass / new mass, once per change. A second change inside the same hold scales again but does not reset the loops a second time.

## MFDs

Each monitor is one MFD with option-select buttons around the edge. Top-row and side buttons belong to the page on screen. The bottom row is **MENU**, three format buttons (the lit one is shown), and **SWAP**.

- A format button shows that page. Pressing the lit one, or MENU, opens the format menu, which lists every page.
- Any number of MFDs may show the same page: picking a page, from the menu or a format button, changes only this MFD. The menu marks each page `(here)`, `(on <monitor>)` or `(on <n> MFDs)`. Confirm presses (CONF KILL, CONF RELOAD, …) and the UFC scratchpad are shared by the whole cockpit, so a page shown twice shows the same state on both.
- SWAP exchanges two MFDs: 1↔2 and 3↔4, with an odd last display swapping with display 1.
- The layout is saved (`/ap_mfd.dat`) and comes back after a reboot.
- A monitor reached under two names (touching the computer and also wired to a modem) carries one MFD; SYS lists the second name.
- `monitors = {}` in the profile makes every attached monitor an MFD; a list of names uses only those. With `monitor_min_blocks = { 2, 2 }` only monitors at least 2 blocks wide and 2 high are MFDs (SYS lists the smaller ones, and a monitor that grows past the size becomes one).
- Pages fit any monitor size: they draw only inside the area between the buttons. On narrow monitors (two blocks wide) AP, CAL, PFD and HSI move their extra columns onto extra lines, and on a narrow, tall one BOMB stands the bay map upright with the bow at the top.
- Every 5 s each MFD is written in full (`monitor_refresh`), so a player who joins or comes into range sees every page within 5 s. Without it a page that does not change could stay blank for them: the client holds ship chunks back until it knows the ship and drops monitor contents that arrive meanwhile.

At first start the displays take their formats from the preset (`mfd_defaults`): on `motor10` display 1 shows PFD, display 2 BOMB, display 3 HSI and display 4 ENG; on `rsc6` PFD, HSI, ENG and SYS. A default naming a page the ship lacks (BOMB without a bay) takes another page.

| Page | Shows |
|---|---|
| PFD | Attitude (pitch ladder, roll), heading and bearing, ground and forward speed, altitude, target, vertical speed, altitude and speed phases |
| AP | Mode, every target against its actual value, bearing error, speed reference, hover RPM here and at the target, alerts |
| HSI | Heading-up compass rose with bearing bug, track and (in NAV) a `W` toward the point, ground speed, drift, X/Z position |
| NAV | Leg, phase, the point (name or X,Z), its altitude and bearing, distance, bearing to it and ETA, the HOLD fore/aft and sideways offsets, NAV speed, route length and waypoint names. HOVR/CRZ/STBY, NAV GO (fly the route), CLR ROUTE then CONF CLEAR, SPD ±5. Reached through MENU |
| DOCK | Step size, the held point's offset ahead and to starboard, distance, altitude and heading against target, ground speed and drift. STEP 1/2/5/10, HOLD HERE, FWD/AFT/PORT/STBD, UP/DOWN, BRG −/+ by the step. Reached through MENU |
| ENG | With gauges: main engine RPM and stress against capacity. Each actuator's applied and desired RPM against its cap, in the ship's order. Red: missing, or `DEAD` when found dead. Magenta: changed by another computer. Orange: held by the stress limit. A red bar: the last write failed |
| BOMB | Only on ships with a bay. One bay at a time; with several, R2 `BAY n/m` steps through them. Bay map: lime loaded, yellow in the bay's next salvo, gray used, red relay missing. `LOADED <left>/<total>  SALVO <size>`, the doors (or `NO DOORS`) and how long they have been open, and the reason this bay's next drop would be refused or READY. Salvo size buttons, then DOOR, DROP (with the number of bombs it would release) and RELOAD then CONF RELOAD, each acting on the shown bay only |
| CAL | Ground or airborne, sample count, hover RPM here and at target, air density, lift constant, altitude integral, mass, lift scale of each corner (four lift corners), learned thrust and drag, learned RCS turning and sideways strength, bow axis (learned or config). RECAL and RCS RESET |
| SYS | Flight loop health (or `Flight #<id>` for a command center reading a remote flight computer), the draft-profile warning, start-up errors and warnings, live alerts, event log (RCS check results, damage), STBY, RCS OFF/ON, RCS CHECK, RCS APPLY, DEBUG, KILL |
| UFC | Keypad: type a number, then ALT, BRG, or SPD SET |

The BOMB map is drawn from the slot positions: each slot's cell is `x − smallest x` across and `y − smallest y` along. On a wide enough monitor the bow is on the left and starboard on top, with cells 3 characters wide showing the last two digits of the slot key when they fit (1 character otherwise); on a narrow, tall one the bay stands upright, bow at the top and port on the left; with room for neither only the text lines are shown. When the cells carry no numbers, a `Next:` line lists the next salvo.

The command center's terminal shows `AUTOPILOT 4.0 COMMAND CENTER`, the ship name, flight computer and mode, altitude, heading and speed, and on ships with bays a `Bombs <left>/<total>` line.

Horizontal readouts (`GS`, `FWD`, `DRIFT`, `TRK`) use the change in world X/Z position divided by elapsed sample time. Forward and sideways speed are projected onto the current bow; reverse movement gives negative `FWD`. The first sample shows `---` until a second position establishes speed. `REF` is the controller's ramped speed command, not measured movement. This changes display measurement only: flight control and vertical speed still use the CC:VS velocity API, so this does not repair an inaccurate API reading for control.

## How it flies

**Hover calibration.** Clockwork blade thrust is `0.5·ρ·v_tip²·C_L·area`, and tip speed is proportional to RPM, so a prop's lift in a hover is `k·ρ(y)·RPM²`. Climbing, the props lose lift to the air they climb into: on the bomber (in game, Y 200–550) the lift at a given RPM fell to 0.64 of its hover value at 5.7 m/s up and rose to 1.11 at 1 m/s down, `1 / (1 + 0.1·vy)` at every RPM and density. So the lift is `k·ρ(y)·RPM² / (1 + c·vy)`; reverse elevation RPM (`rsc6`) pushes down, so it is taken to lose lift sinking instead (not measured in game). The flight loop measures vertical acceleration over 1-second windows against the force the lift props are actually making and refines the single constant `k`; steady windows faster than 2 m/s (`loss_vy`) learn the climb loss `c` instead, against the `k` of the last steady slow window, so a long climb no longer teaches `k` the climb's share (it did, and the capture at Y 550 then overshot 4 blocks with the props getting their lift back as the hull slowed). `c` starts at 0 (`climb_loss`; a guess above the hull's real loss drives a climb on) and stays under 0.2, so the first steady climb of a flight learns it (0.096 from the in-game recording). The RPM for an acceleration is taken at the speed the hull will have 0.75 s ahead (`loss_lead`). Hover RPM at any height is then `sqrt(g / (k·ρ(h)))`, with `ρ` from `aero.getAirDensity`. The first guess is 430 RPM at sea level. On the ground, while asked to climb, RPM steps up until the hull lifts, so a low guess only costs a slower liftoff; a guess far above the real hover would launch the hull. It only learns in HOVER and CRUISE: a parked ship with the lift turning (STBY after DEBUG leaves it at 15 RPM) would otherwise learn that 15 RPM hovers. A calibration that puts the sea-level hover under `min_hover_rpm` (100) or over the lift cap is never believed: learning stops at those limits, and such a saved value is replaced by the first guess at start-up. The learned values are saved to `/ap_cal.dat`.

**Altitude.** The altitude error sets a vertical-speed command. That command is capped at 6 m/s up and 5 m/s down, and further limited near the target so the ship can still stop in time. A vertical-speed loop turns it into an acceleration, and the calibration turns that acceleration into one collective lift RPM. On `motor10` the lift props are pullers and never run below 0; on `rsc6` negative elevation RPM pulls down when the airborne hull needs more than gravity to slow a climb. The lift stays closed-loop when settled: holding a fixed RPM left a 0.5–1% force error (whole RPM, write deadband) that walked the hull out to the release band and back, about 2 blocks peak to peak. The lift deadband thins the writes instead: 10 RPM, or 5 while station keeping (at 10 each write moved the lift by about 0.15 m/s² and altitude cycled 0.5 blocks peak to peak in game). Within `hold_band` (0.5 blocks on `motor10`, 1.0 on `rsc6`) and 0.4 m/s the phase reads HOLD.

**Levelling (four lift corners).** The collective lift is spread over the four corners: bow port `L·(1+P−R)`, bow starboard `L·(1+P+R)`, stern port `L·(1−P−R)`, stern starboard `L·(1−P+R)`. `P` and `R` come from a PD loop on pitch and roll (positive pitch is nose up, positive roll is starboard down) and, per corner, a scale (0.5…1.5) that learns an off-centre load such as a half-empty bomb bay while the hull is held level: a corner that sits low grows, and the four keep a mean square of 1 so the collective force and the hover calibration do not change. The scales are saved with the calibration (`lift_scale` in `/ap_cal.dat`) and come back on the next flight; CAL shows them. Every other lift command (the safe hold, the three-corner mix) is multiplied by them too. A held tilt (see Held attitude) moves `P` and `R` toward the target instead of 0. Levelling waits until the bow axis is confirmed, because with `frame.forward` wrong it would tip the hull further. A ship with one lift (all `rsc6` ships) cannot pitch or roll the hull.

**Without a Eureka helm.** The helm levels the hull by itself; without it only the corners' lift difference turns the hull, and the PD loop (corners written once a second) let the bomber seesaw bow to stern, wider each time, and flip (in game, 2026-11-30). When the hull tilts away from its target on its own (more than `level.unstable_tilt`, 2°, and faster than `unstable_rate`, 2°/s) the log shows `HULL NOT SELF-LEVELLING (NO HELM?): LEVELLING TAKES OVER` and, until the computer restarts, a predictive loop flies the corners instead: it takes the lift difference to turn the hull at `level.authority` (50°/s² per unit share of the lift moved to one end or side, measured in game with the helm just removed), predicts where the hull will be `lead` (0.5 s) ahead from its rate, the acceleration the props' modelled spin makes and what they do not explain (averaged over `resid_time`, 1 s; half of it is cancelled at once, `resid_cancel`), asks for a damped return (`omega` 0.8 rad/s, `zeta` 0.8, each corner at most `max_spread` 45 % off), and the corners are written every 0.5 s (`actuator.fast_interval`). In the model it holds a helm-less hull level within 8° for a true strength 0.7 to 2 times `authority`, and the bomber's helm removed under a load within 10°. With a helm the PD loop flies as before. The corner scales learn only while the hull turns under 3°/s, and no learner (lift, thrust, drag, turning strength) learns while the hull is tilted more than 10° off its target: the swing taught the bomber a thirtieth of its turning strength, which it saved.

**Speed.** The signed speed reference ramps toward a moving target in `ramp_time` (14 s on `motor10`, 12 s on `rsc6`) and stops 0.5 m/s inside either ±35 m/s cap; it eases into the target at 0.5 m/s³ (`jerk`). Negative targets drive astern without turning the bow around. Two pushers get the same RPM. Control uses normalised force (`RPM²`) with acceleration and drag learned in flight, starting from the preset's first guess; a learned or saved full-thrust acceleration at or under 0.3 m/s² is not believed (it is the learner's floor, not a measurement), a save above `max_accel_full` is discarded, and a saved one is rescaled when the thrust cap changes. Learning reads the change of world velocity along the bow, so a turn is not mistaken for thrust. Strengths are kept at sea-level air density and scaled by the density at the hull each step (props push and drag acts in proportion to it, and the air at Y 600 is half as dense as at the ground); the same holds for the RCS turning and sideways strengths and station keeping's learned strengths. The loop asks for at most 4 m/s² beyond drag (`max_accel`), 5 m/s² while a stop slows the hull (`max_brake`): strong pushers need several seconds to spin up and down again (32 RPM a tick), so asking for more only overshoots. A stop's reference reaches 0 in `stop_time` (9.8 s on `motor10`, 10.8 s on `rsc6`), leaving time for the thrust to wind down inside 15 s. On `rsc6`, above 5 m/s (`firm_brake`) a stop that the preview says is still too fast brakes at `max_brake`, and the last 5 m/s are brought in proportionally. Until the bow axis is confirmed the rear thrust only probes, with `probe_force` of full thrust. A preview of at least 1.2 s tracks future reference and velocity, accounting for propeller spin and the force left while paced writes reduce RPM; the acceleration feed starts to fall a whole thrust ramp-down before the reference arrives. Starting from rest, the reference waits while the props still push the other way. Zero-speed requests reserve response time for braking, then rest the rear thrust. Pitch protection holds thrust back when acceleration tips the nose past 6° (`pitch_limit`). Cruise thrust is held once measured and projected speeds are within 0.3 m/s of target, or measured speed has stayed within 0.3 m/s for two write intervals, and released if either drifts 0.5 m/s. Its integral (`int_limit`) freezes while thrust is held. At zero speed with RCS enabled, fore/aft drift over 0.8 m/s wakes braking again; `rcs off` releases this station-keeping role.

**Station keeping.** With the helm brake off a stopped hull keeps drifting, so HOVER, NAV HOLD and ARRIVED, and DOCK hold a point with `ap/station.lua`, aiming for under 0.5 blocks of movement in any direction. In HOVER the point is taken once ground speed falls under 0.5 m/s and the bow axis is confirmed: where the hull will come to rest braking at 0.15 m/s². `rcs off`, an RCS check and any new mode drop it; DOCK moves from HOVER start from it. The saved strengths are rescaled when the thrust or RCS cap changes (force goes with RPM²); a corrected bow axis forgets both, `rcs reset` the sideways one.

It runs all the time, with no rest band: fore/aft with the rear thrust, sideways with the RCS, without turning. Each axis steers on where the hull will be 1 s ahead (`station.lead`: writes reach the props about 0.4 s late, then pace and spin), asks for a speed toward the point (`pos_gain` 0.25 m/s per block, at most `fwd_max` 2 / `side_max` 1.5 m/s, slowing at `plan_accel`), and turns the speed error into an acceleration (`vel_gain` 0.4 m/s² per m/s, at most `max_accel` 0.15 m/s²). A world-frame integral within 2 blocks of the point cancels steady pushes such as a slightly tilted lift. The rear thrust's strength at these small forces has measured from a quarter to four times what the speed loop learned at cruise forces, which made the old hold swing ±12 blocks, so each axis learns its own strength: half-second windows of the hull's real acceleration against the modelled prop push (delayed 0.4 s), with a slow bias term, by least squares, from windows whose push at the believed strength reaches 0.01 m/s² (`learn_min_accel`). It starts from the saved strength, else from the speed or sway loop's (on `rsc6` it follows that loop's belief until the windows have pinned it, `follow_until_learned`), and then stays absolute: those loops' beliefs bound it (0.2 to 8 times theirs) but do not scale it. Kept as a share of the sway loop's belief, it rose ninefold in game when the transit taught the sway loop the RCS's real strength after the hold had taken its share against the first guess; at the stop the hold asked a seventh of the force it meant and swung ±4 blocks sideways for 86 s. The learned strengths are saved in `/ap_cal.dat` (`station`), so a reboot starts from them. In the bomber's model, with 0.4 s write delay, gusts, a steady push and pushers or RCS 3 to 4 times off, the hull stays within 0.13 blocks and altitude within 0.11.

**Heading and sideslip.** The RCS only pulls; no corner ever reverses. For a turn force `u` and a sideways force `s`, each corner gets `max(0, …)` of: bow starboard `u+s`, stern port `u−s`, bow port `−u−s`, stern starboard `s−u`. A pure turn is a diagonal pair (right: bow starboard + stern port; left: bow port + stern starboard), a pure strafe is a same-side pair (both starboard corners pull to starboard), and blends stay proportional. One corner on its own mostly strafes the hull, because the Eureka helm's stabilisation resists the turn.

The bearing error sets a yaw-rate command, at most 15°/s; the planned 0.15°/s² arrival deceleration means a 180° turn peaks near 9°/s. A PI loop on yaw rate gives a yaw acceleration, plus the learned yaw damping times the commanded rate (the torque that keeps a turn going against the hull's resistance). The integral only holds steady torques: it does not build while the turn profile limits the rate (a large turn in progress) until the hull has stopped turning. In game it sat at its limit through a 130° turn and overshot the bearing by 10.8°. Commands are divided by the learned turning strength, which stays within the preset's bounds (5.6–2800 deg/s² at full RCS on `motor10`, 0.1–50 on `rsc6`); a saved value past the upper bound is discarded. On the bomber the RCS cap is 15000 RPM; strength guesses, bounds and force-share thresholds keep the absolute forces they had at the old 4000 RPM cap (force scales with RPM squared), and saved turning calibration rescales automatically using its recorded cap. Turning is learned from half-second windows with enough turn force (`learn_min_force`; weaker windows mostly measure yaw from something else, and crediting that to a tiny RCS force inflates the strength until the ship stops turning), except windows in which the rear thrust's force moved by more than `learn_thrust_step` of full and the window after: an off-centre thrust line turns the hull while the push changes, and in game that read as the RCS turning it the wrong way and took the strength from 294 to its floor in 1.2 s. One window can lower the strength by at most 10% (`learn_max_fall`). If the RCS pulls at full for 3 s and the heading is still off, SYS shows "RCS AT FULL: HEADING NOT HELD".

Station keeping: a heading correction starts when the heading is more than 2° off (1° in CRUISE and NAV TRANSIT) or the hull turns faster than 0.5°/s, and stops within 0.5°. In between, the RCS holds the trim its integral learned (an off-centre thrust line, say) or rests. Outside station keeping (which sets the sideways force itself) the sideways brake holds sideways velocity at 0. A drift over `sway_engage` (0.2 m/s on `motor10`, 0.5 on `rsc6`), including drift the ship already had when the autopilot took over, is braked with the same-side pair until it is under `sway_settle` (0.08 / 0.15 m/s); then the sideways force rests. The smallest RCS pulse is 100 RPM. Heading gets first call on the RCS, except while the hull slides sideways faster than 0.5 m/s (`turn_yield_drift`; on `rsc6` only below 2 m/s forward, `turn_yield_speed`): then the turn is held to 3°/s (`turn_yield_rate`) and the sideways force goes first, because the turning pair also slides the hull. If the brake has run for 10 s (`heading.sway_alert_time`, counted again after a turn or a probing push along an unconfirmed bow axis) and the drift has grown past 1.2 times its starting size plus 0.2 m/s, the brake is pushing the wrong way (RCS labels or bow axis wrong): it keeps running and the alerts show "SIDEWAYS DRIFT GROWING WHILE BRAKING: RUN 'rcs check'".

Clockwork props don't follow the actuator at once: the bearing changes spin by at most 32 RPM a tick, so 0 → 2000 RPM takes about 3.1 s, and spinning down takes as long. The flight loop models that spin. Every learner uses the force the props are really making, not the commanded RPM. The heading loop gets a lead for turn force still on its way (`yaw_lag`), and the sideslip brake lets go early when the remaining spin will finish the job. An actuator lost in flight is modelled at its last RPM, and the learners that would credit its group's force wrongly pause while it is gone: hover (lift), thrust strength (rear thrust), turning strength (RCS), bow axis and sideways strength (rear thrust or RCS), and station keeping's strengths (rear thrust or RCS). The control loops keep flying on the actuators that are left; `rcs check` is refused while an RCS actuator is lost.

**Actuator pacing.** A write runs on the server thread and stalls for a tick, so the flight loop only records the RPM each actuator should have, and a writer task sends at most one write per tick:

- each actuator is written at most once a second (the lift corners every 0.5 s once the levelling flies a hull without a helm). Changes under 10 RPM (lift; 5 while station keeping), 15 (rear thrust) and 100 (RCS) are skipped, but a start or a stop is always written. One write changes an actuator by at most the preset's slew: 300 RPM (lift), 900 (pushers) or 7500 (RCS) on `motor10`; 300, 400 and 1000 on `rsc6`. Sign reversals pass through 0
- the actuators move in groups: the lift, the four RCS corners and the rear thrust. A group is written as one batch, actuators turning down first, then those turning up, on consecutive ticks with the values chosen when the batch started. On the fast lift cadence the corners turning up go in the same batch, after those turning down (left for the next batch they waited as long as any corner kept turning down)
- a running batch goes first, then the lift, then the group with the largest need. A lift trim (under 20 RPM, `lift_priority`) does not jump the queue, and a group kept waiting `actuator.starve` (0.3 s) goes before the lift
- KILL bypasses all of it: every actuator goes to 0 at once

On driver `motor`, each motor must be eligible in its planned tick slot before its batch starts, and its interval is checked again at the write; a due motor cannot pull a recently written partner into another update, and intervals run from the completion of each yielding call. A remainder under half a step on the way to 0 goes straight to 0 (884 → 484 → 0, not → 84 → 0). Changing an electric motor's speed detaches and reattaches its kinetic network. Downstream bearings still incur Create's flicker score: a running-speed change adds up to 10, it decays by 1 per game tick, and scores above 128 destroy blocks. Normal one-second pacing prevents our writes from accumulating that score. This does not protect against independent power starvation or redstone cycling: an underfed motor can stop and restart even with its commanded RPM unchanged. Check power delivery if bearings still stutter or break.

**Controller protection (driver `rsc`).** In Create 6.0.8 a rotation speed controller is destroyed when its flicker score passes 128; the score decays 1 per tick (20 a second). A target change detaches the controller and re-attaches it. Every block that gets its rotation *through* that controller drops to 0 (+5) and comes back (+5): its own props, and every controller downstream of it (`downstream` in the profile). So an elevation write costs the elevation and all four RCS +10 each, and an RCS write costs only itself. Every switch of the engine network between overstressed and not also costs every block +5. The flight computer:

- models every controller's flicker score. A write charges 10 to the controller and everything downstream of it, plus 10 to every controller near the stress limit or with no stress reading. No write may take any score past 60. RCS and rear-thrust increases leave 20 of each RCS score free, so the elevation can always be written. KILL bypasses the budget; its zero writes add at most about 30, so the worst case stays near 90, under Create's 128
- writes little when little is needed: two minutes of station keeping in calm air make 18 writes in the test world; with light gusts (±0.05 m/s²) about 3 a second, keeping every flicker score under 25
- reads the stressometer and learns stress per RPM. Consecutive writes to an RCS pair are learned together. Elevation gets first call on capacity. Coordinated RCS pairs get second call and may use up to 95%; rear thrust yields before steering is limited. Ordinary thrust remains under 85%. If the engine is overstressed anyway ("ENGINE OVERSTRESSED: SHEDDING RCS AND THRUST"), rear thrust and RCS are cut to 0 and elevation is brought back under the limit. Without a stress reading writes slow down ("NO STRESS READING: WRITES SLOWED")
- re-reads every controller's target. If something else changed one (a player, another computer), it leaves that controller alone for 5 s and shows "<label> CHANGED BY ANOTHER COMPUTER" on SYS and magenta on ENG

If the engine can't hold a hover inside 85% at the target height, the ship stays lower (where the air is denser) and SYS shows "STRESS LIMIT: <label> HELD". Learning pauses while the engine is overstressed.

## Limits

- Peripheral names come from the ship profile. If SYS lists missing actuators or relays, read the real names from the wired modems and edit `ships/<name>.lua`.
- If an actuator's speed getter doesn't report its RPM, the computer can't tell after a reboot that the lift is spinning, so it doesn't take over in HOVER on its own.
- RCS turning force is capped by the RCS cap (15000 RPM on the bomber, 2000 on the controller ships). If the thrust line is far off the centre of mass, the heading can still drift during hard acceleration (SYS shows "RCS AT FULL").
- A ship with one elevation controller cannot pitch the hull: nose dip is handled by limiting rear thrust, which can stretch an acceleration past 15 s on a hull that dips hard.
- With the helm brake off, speed changes overshoot more than they did with drag: in the simulated bomber a 0 → 30 m/s cruise overshoots by about 1 m/s and a 35 → 0 stop takes close to the 15 s limit. Position holds keep within about 2 blocks.
- A hull without its helm is flown on `level.authority` from one in-game recording (about 50°/s²); the model holds it from 0.7 to 2 times that. Fly a helm-less hull low and carefully first.
- Gains are tuned against simulated hulls. In-flight learning covers lift, thrust, drag, and RCS strength and direction; the remaining gains are in `ap/defaults.lua` and `ap/presets/`, and a ship that needs different ones sets them in its profile's `tuning`.

## Tests

```
lua tests/test_flight_motor.lua
lua tests/test_flight_rsc.lua
lua tests/test_actuators_motor.lua
lua tests/test_actuators_rsc.lua
lua tests/test_damage.lua
lua tests/test_attitude.lua
lua tests/test_anchor.lua
lua tests/test_bombs.lua
lua tests/test_weapons.lua
lua tests/test_migrate.lua
lua tests/test_install.lua
lua tests/test_mfd.lua
lua tests/test_nav.lua
lua tests/test_rcscheck.lua
lua tests/test_telemetry.lua
lua tests/test_store.lua
lua tests/test_guard.lua
lua tests/test_config.lua
python tests/test_fleet.py
python tests/cc/run.py <CraftOS-PC_console.exe> [--ship motor|rsc] [scenario ...]
```

The suites fly the real `ap/` modules through `tests/plant.lua`, which builds the config from a test ship (`tests/ships/bomber.lua`, the bomber's motors and 46-slot bay; `tests/ships/rsc.lua`, an `rsc6` ship with gauges and downstream) and picks the hull model by driver: `tests/world_motor.lua` or `tests/world_rsc.lua`. Both models have knobs for damage: `w.dead[id]` (that actuator makes no force), `w.mass` and `w.kick(dvx, dvy, dvz, dr)`; the motor model also has `pusher_arm` (yaw from unequal pushers).

`tests/test_flight_motor.lua` flies the bomber against a hull model with the Clockwork thrust law per motor, air density, drag, RCS yaw, thrust misalignment, nose dip, corner lift torque, an off-centre load, prop lag, optional pusher and RCS write delays, optional lift lost to climbing (`lift_inflow`), steady and random horizontal pushes, a turning RCS pair that also slides the hull, and ground contact. It checks liftoff, climbing and holding at several heights from wrong calibrations, cruise to 30 m/s within 15 s, the 35 m/s cap, reverse-thrust braking, heading hold, the pitch limit, KILL and DEBUG on all ten motors, noisy telemetry, a wrong bow axis, wrong RCS labels with the RCS check, levelling under an off-centre load, and paired pushers. Cases 31–37 check the closed-loop altitude band with noisy velocity, the pusher-calibration floor, NAV HOLD translating onto a nearby point without turning, a 180° turn under the 15°/s cap, `goto` climbing first and ending at its bearing, descending last, a route through a fly-through waypoint, docking moves, and HOVER holding position on a hull with almost no drag. Case 42 holds a HOVER point within 0.5 blocks in every direction with writes reaching the props 0.4 s late, gusts, a steady push, and pushers or RCS 3 to 4 times off. Cases 44–46 check that NAV holds its spot while turning in place, stops before handing over at a stop, and that a pusher strength learned at Y 600 holds at Y 150. Case 47 freezes the hull for 10 minutes and checks that nothing is learned and the altitude holds when it ticks again. Cases 48–55 check the safe hold, a pusher or lift corner lost in flight, saved station strengths rescaled to today's caps, a damaged saved bow ignored, NAV's Y clamp and leg limit, `debug` refused in the air, and a saved bow axis that stays put through gusty turns. Cases 56–60 check the NAV stop brake, the turning strength through an off-centre pusher ramp, a 130° turn in place, a stop held after the sway loop has learned the RCS's real strength, and the NAV climb to Y 550 with lift lost to the climb.

`tests/test_flight_rsc.lua` flies an `rsc6` ship against a hull model with the Clockwork thrust law, air density, drag, RCS yaw, thrust misalignment, nose dip, prop lag, lift lost to climbing, ground contact, the engine's stress and Create's flicker score. It checks the same flight envelope, `rcs off`, reverse cruise, closed-loop altitude, NAV, docking, station keeping with write delays, gusts and wrong strengths, density scaling, a frozen ship, a controller lost in flight, and cases 53–58 (climb capture with climb loss, turning strength through rear-thrust ramps, a long turn in place, a hold after the sway loop learned, the NAV stop brake, the bow axis confirmed within 15 s of a cruise on a hull with 30 m/s² at full rear thrust).

Both flight suites end with a false-alarm check: no hull in any case may have an actuator found dead, except the cases that destroy or disconnect one on purpose.

`tests/test_damage.lua` (both families):

| Case | Checks |
|---|---|
| D1 | Detection only: a dead bomber lift corner raises `DEAD E7 LIFT BOW PORT: NO FORCE` and `DAMAGE: RE-ALLOCATION OFF (ALERT ONLY)` within 5 s, and every actuator command over 20 s is the same as with detection off |
| D2 | A dead lift corner with re-allocation: pitch and roll within 3°, altitude within 2 blocks, the opposite corner under 10 % of the two carriers, `LIFT ON THREE CORNERS` |
| D3 | A dead RCS corner on both families: reported within 20 s of a turn, right and left 90° turns within 3× and 1.5× the healthy time, heading then held, `RCS ON THREE CORNERS` |
| D4 | A dead starboard pusher in a 20 m/s cruise, then `spd 30`: found within 10 s, 30 ± 1 m/s within 40 s, heading held, `DEAD S9 PUSH STBD: NO FORCE` and `ONE PUSHER OUT: THRUST LIMITED` |
| D5 | The `rsc6` elevation dead for 5 s: `NOT ENOUGH LIFT: DESCENDING`, rear thrust 0, the hover calibration moved under 2 %; back within 2 blocks after `damage clear`. Two bow corners dead on the bomber: the same alert, both dead corners commanded 0 and the pushers 0 while it shows |
| D6 | A kick (6 m/s, 3 m/s, 40°/s): `IMPACT: RECOVERING` on the next step; 60 s later stopped, at the heading and altitude, with the hover, thrust and turning models within 5 % |
| D7 | The mass falls 20 %: the lift constant scaled by 1.25 on the next step; a second fall (to 70 %) inside the same hold scales again (to 1 / 0.7) without resetting the loops again; altitude within 3 blocks, and within 1 after 20 s |

`tests/test_actuators_motor.lua` checks staggered batch eligibility, pinned targets, per-motor write intervals under rapid requests, downstream bearing flicker, paired pushers, completion-time pacing, emergency zero interrupting a batch, KILL with a motor whose writes fail, slewing on after a failed write, and a lost motor kept at its last RPM and read again once back. `tests/test_actuators_rsc.lua` checks KILL with a controller whose writes fail, slewing on after a failed write, and a controller lost in flight.

`tests/test_bombs.lua` checks Bomber-Proto's bay layout, salvo selection, the interlocks, the trigger pulse and door timing, the bay wrapper (save before fire, bad save files, a missing door relay, salvo sizes), two bays (one with doors, one without) drawn from together and drawn on the BOMB page (DROP, RELOAD and CCRP acting on the bay shown), a bay with two door relays of opposite signals and a slot with two relays, missing relays, and the profile errors. `tests/test_config.lua` checks that each malformed ship profile is refused with its own message and that a computer with no role is told to run the installer. `tests/test_migrate.lua` checks the save migration against a fake `fs`. `tests/test_install.lua` checks that the installer's file list is exactly `ap/` plus `startup.lua`, holds every module `startup.lua` or the wizard can load, and no ship profile. `tests/test_mfd.lua` checks that every display keeps three different formats whatever is pressed or loaded, that a page picked on one display never changes another, that every display can show the same page, and that a saved layout with one page on two displays loads as it was. `tests/test_nav.lua` checks the command parser, waypoint-name rules, loading a saved waypoint file with bad entries, the Y clamp on legs, and which phase a leg starts in. `tests/test_rcscheck.lua` checks mixed slide/bearing inference across all corner permutations, refuses ambiguous or conflicting observations, and checks heading wraparound. `tests/test_telemetry.lua` checks stationary readings despite an accumulating physics velocity, signed and diagonal displacement, irregular sample times, bow changes and clock resets. `tests/test_store.lua` checks atomic saves and the `.tmp` fallback; `tests/test_guard.lua` the error wrapper, the 5 s failure timer and the restart loop with its crash log.

`tests/test_attitude.lua` flies the test bomber with forces tilting with the hull: A1 the lift scales learning an off-centre load and coming back from the save, A2 a ship with one lift refusing `pitch`, `roll` and `rockets` and flying a turn the same with banking on or off, A3 and A4 a held −50° pitch and 20° roll while station keeping (within 2 blocks, no attitude alert), A5 a NAV stop that does not overshoot, A6 `ATTITUDE NOT REACHED: LIFT DIFFERENTIAL AT LIMIT` on a hull too stiff for −60° (gone after `level`), A7 `ATTITUDE: THRUST CANNOT HOLD POSITION` with pushers too weak for −50°, A8 STBY ending a held −20° pitch and the next HOVER levelling from where the hull is without tilting further, B1 a banked 90° turn at 25 m/s, and C1–C4 a hull without its helm: the helm removed in a hover under a load (within 10°, logged, no corner marked dead), helm-less from the start at 0.7, 1 and 2 times the configured lift strength (within 8° for 3 minutes), starting from the scales the bomber saved after its flip, and a corner that really dies still found.

`tests/test_anchor.lua` drives the anchor through the weapons on a fake relay: the typed commands, anchoring in HOVER at Y 200 (STBY, every side on, pushers and RCS at 0, the lift as it was, the alert, HOVER, CRUISE and `goto` refused) and `anchor off` back into HOVER within 2 blocks; on the ground it stays STBY, KILL stays KILL, the relay's output read back as the state (also with `on_signal = false`), and a missing relay or a ship without an anchor refused.

`tests/test_weapons.lua` flies the test bomber (with a bay origin, a nuclear bay `SPECIAL`, a flare relay and two pods added to its profile) with forces tilting with the hull and fake relays: W1 a precision drop at headings 0 and 90 (one slot released, within 0.3 blocks of the block centre at ≤ 0.2 m/s, its fall ending within 0.5 blocks), W2 the nuclear release (refused below Y 250, nothing 11 s after an unconfirmed `nuke`, the flare relay changing every tick for 3 s, both relays of the slot pulsing together 2.0 s after the confirm, never in a salvo), W3 a six-round rocket attack from Y 300 on a point 250 blocks off (alternating pods, every path landing within 13 blocks, the hull within 3 blocks of its point, level again after), a far target refused, W4 `flare 1`, W5 the refusals of `pitch 70`, `rocket trim 3` and a pitch with attitude hold off, and W6 the weapon kinds: the typed kind words, each kind's reach, `rockets peeler` aiming the peeler pod alone, a trim for the cannon alone, a four-round battery attack 400 blocks off (the two cannons in turn, no rocket relay, at most once per 1.1 s each, every shell reaching Y 64 within 6 blocks), a kind the ship lacks and an unknown kind in the profile refused.

`tests/test_fleet.py` (unittest, temporary folders, a fake RCON server) checks the `computers` line parser, `server.properties`, the `computercraft dump` parser, the safe-state rules, RCON authentication, archive + install + byte compare, a deploy refused for a dirty tree or a flying ship, a deploy to a running computer (shut down, turned on, answering after boot), a crash log or no answer after boot failing the deploy, `--wait` deploying once the ship has stopped, and `adopt`.

`tests/cc/run.py` boots the real `startup.lua` in [CraftOS-PC](https://www.craftos-pc.cc) as computer 5 with fake peripherals and monitors. Without `--ship` it runs every scenario of both families, motor first:

| Family | Scenario | Checks |
|---|---|---|
| motor | `both` | MFD buttons (PFD picked on a second display stays on the first), terminal and keypad commands, a drop refused below Y 200, a drop at Y 210 and the relays |
| motor | `missing` | The wired modem and a lift motor held back (start-up failure on the monitors), then the modem attached (the flight loop starts, MISSING on the terminal), then the motor |
| motor | `velocity` | The world position held still while the velocity API increases, then moving forward, reversing and stopping: PFD/AP/HSI follow the world movement |
| motor | `nav` | A waypoint saved, `goto` 40 blocks east to bearing 90 (up to Y 500 and back down) until NAV shows ARRIVED, the recorder, then a DOCK move of 5 blocks to starboard |
| motor | `fault` | A lift motor missing at boot, telemetry failing in a 15 m/s cruise, a monitor that raises, every monitor detached |
| motor | `weapons` | BOMB shows NUKE only on the bay with nuclear slots and needs CONF NUKE (nothing fired on the ground); `target`, `ccrp`, `rockets`, `rockets arm` and `flare 1` answer, and the flare relay toggles every tick for 1 s; `anchor` sets relay 93 on all six sides and shows the alert, `hover` is refused, `anchor off` sets it off again |
| motor | `setup` | The wizard on ten unlabelled motors with scripted answers writes a draft `/ap_ship.lua` (with a bay, flare, an Armor Peeler pod and anchor) that loads; the ship boots to the PFD and SYS shows the draft warning |
| rsc | `both` | MFD buttons (PFD picked on a second display stays on the first), terminal and keypad commands, the altitude held within its band, and every controller's flicker score kept under Create's 128 |
| rsc | `missing` | The wired modem and the elevation controller held back (start-up failure on the monitors), then attached |
| rsc | `flight` | Role `flight` alone: status broadcast over rednet, rednet commands taken and those for another ship ignored, and a second flight computer with a lower ID taking control |
| rsc | `nav` | A NAV leg, a DOCK move and the host inbox |
| rsc | `fault` | An elevation controller missing at boot, a telemetry failure in cruise, a monitor that fails to draw, every monitor detached, and rednet commands without this ship's ID ignored |
