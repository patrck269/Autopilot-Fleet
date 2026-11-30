-- Flight computer program: checks peripherals, then runs the control loop,
-- the actuator writer, gauge polling (ships with gauges), the weapons (bomb
-- bays, precision drops, rockets; flares in their own task), the command
-- link and, on a flight-only computer, the terminal.
local util = require("ap.util")
local checks = require("ap.checks")
local telemetry = require("ap.telemetry")
local bankmod = require("ap.bank")
local layout = require("ap.layout")
local autopilot = require("ap.autopilot")
local weapons = require("ap.weapons")
local store = require("ap.store")
local cmdline = require("ap.cmdline")
local recorder = require("ap.recorder")
local guard = require("ap.guard")

local M = {}

-- Flight recorder commands.
local REC = { rec_on = true, rec_off = true }
-- Commands that change the saved waypoints or route.
local NAV_SAVE = { route_add = true, route_clear = true, wp_save = true, wp_del = true }

local function show_errors(title, errors, warnings)
  term.setBackgroundColor(colors.black)
  term.clear()
  term.setCursorPos(1, 1)
  term.setTextColor(colors.red)
  print(title)
  for _, e in ipairs(errors) do print("  ERROR: " .. e) end
  term.setTextColor(colors.orange)
  for _, w in ipairs(warnings) do print("  WARN:  " .. w) end
  term.setTextColor(colors.lightGray)
  print("")
  print("Fix the wiring or /ap_ship.lua; checking again")
  print("when a peripheral is attached (and every 2 s).")
  term.setTextColor(colors.white)
end

-- opts = { link = link object, role = "flight"|"both", terminal = bool }
function M.run(cfg, opts)
  local P = peripheral
  local link = opts.link
  local env = { peripheral = P, ship = ship, aero = aero }
  local warnings

  -- An RCS layout found by an earlier RCS check overrides the config names.
  local saved = store.load(cfg.cal_file)
  local lay = layout.of(cfg)
  if saved and bankmod.apply_layout(cfg, saved.rcs_map) then
    print("RCS layout from the last RCS check is in use")
  end

  -- 1. Required modems and APIs. Actuators that are missing are flown
  --    without (the bank reports them); nothing is driven until this passes.
  while true do
    local errors
    errors, warnings = checks.flight(cfg, env, opts.role)
    if #errors == 0 then break end
    if opts.terminal then show_errors("AUTOPILOT 4.0 FLIGHT: START-UP CHECK FAILED", errors, warnings) end
    link:send_status({ errors = errors, warnings = warnings })
    local timer = os.startTimer(2)
    while true do
      local ev = os.pullEvent()
      if ev == "peripheral" or ev == "peripheral_detach" or ev == "timer" then break end
    end
    os.cancelTimer(timer)
  end

  local devices = {}
  for id, c in pairs(cfg.actuators) do
    devices[id] = checks.motor_ok(cfg, P, id) and P.wrap(c.name) or nil
  end
  local bank = bankmod.new(cfg, devices, os.clock)
  bank:seed()
  local tel = telemetry.new(cfg, { ship = ship, aero = aero, clock = os.clock })
  local ap = autopilot.new(cfg, saved, tel.rho_at(62), tel,
    { rcs_off = fs.exists(cfg.rcs_off_file), nav = store.load(cfg.nav_file) })
  -- Weapons: their relays, with every trigger, flare and pod off and the
  -- bay doors shut.
  local arms = weapons.new(cfg, P, store, ap, tel)
  arms:scan()
  arms:safe()
  local rec = recorder.new(cfg)
  local ship_id = ship.getId and ship.getId() or nil
  local others = {} -- other flight computers heard on this ship: id -> time
  local slug = ship.getSlug and ship.getSlug() or "ship"

  local last_s = tel.read()
  -- A reboot in the air leaves the lift spinning: take over in HOVER at the
  -- current altitude instead of letting the hull drift. Anchored (the relay
  -- says so), the ship stays in STBY: 'anchor off' takes over.
  local lift = bank:effective("lift")
  if lift > 0 then
    -- Seed the hover from the lift only without a saved calibration: a ship
    -- that was not ticking leaves it wherever a wound-up loop put it. A
    -- missing lift actuator makes the collective say nothing about the hover.
    if math.abs(last_s.vy) < 0.5 and not (saved and saved.k) and not bank:group_lost("lift") then
      ap.alt:seed_from_hover(lift, last_s.rho)
    end
    if not ap.anchored then
      ap.tgt.alt = util.round(last_s.y)
      ap:engage("HOVER", last_s)
    end
  end

  local gauges = { rpm = nil, su = nil, cap = nil }
  local faults = {}
  local message = "ready"
  local last_saved = ap:saved()
  local sent_at = -math.huge

  local function status(now)
    local s = last_s
    local a = ap.alt
    local alerts = ap:alerts(s, now)
    for _, f in pairs(faults) do alerts[#alerts + 1] = f end
    for _, a in ipairs(bank:alerts(now)) do alerts[#alerts + 1] = a end
    for _, a in ipairs(arms:alerts()) do alerts[#alerts + 1] = a end
    local w = arms:status(now, s)
    if rec.full then alerts[#alerts + 1] = "RECORDER FULL: " .. cfg.rec_file end
    if rec.h then alerts[#alerts + 1] = "RECORDING" end
    local names = ap.nav:names()
    while #names > 10 do table.remove(names) end
    local tgt_alt = ap.tgt.alt or s.y
    local rho_t = tel.rho_at(tgt_alt)
    return {
      ship = ship_id, slug = slug, t = now,
      mode = ap.mode,
      tgt = { alt = ap.tgt.alt, brg = ap.tgt.brg, spd = ap.tgt.spd },
      s = {
        x = s.x, y = s.y, z = s.z, vy = s.vy,
        gs = s.ground.gs, v_fwd = s.ground.v_fwd, v_side = s.ground.v_side,
        hdg = s.hdg, track = s.ground.track, pitch = s.pitch, roll = s.roll, yaw_rate = s.yaw_rate,
        rho = s.rho, mass = s.mass,
      },
      alt = {
        phase = autopilot.FLYING[ap.mode] and a.phase or "OFF",
        k = a.k, hover_now = a:hover_rpm(s.rho), hover_tgt = a:hover_rpm(rho_t), rho_tgt = rho_t,
        grounded = a.grounded, samples = a.samples, saturated = a.saturated, integ = a.integ,
      },
      spd = {
        phase = (ap.mode == "CRUISE" or ap.mode == "NAV") and ap.spd.phase or (ap.mode == "HOVER" and "STOP" or "OFF"),
        v_ref = ap.spd.v_ref, A = ap.spd.A, drag35 = ap.spd:drag(35), pitch_hold = ap.spd.pitch_hold,
      },
      hdg = {
        err = ap.hdg.err, r_cmd = ap.hdg.r_cmd,
        yaw_b = ap.hdg:authority(),
        sway_auth = ap.motion:sway_authority(), frame_ok = ap.motion.frame_ok or ap.bow_learned,
        sway_active = ap.hdg.sway_active, drift = ap.hdg.drift,
        bow = util.axis_name(tel.forward), bow_learned = ap.bow_learned,
        rcs_checking = ap.check ~= nil, rcs_found = ap.rcs_found ~= nil, rcs_layout = ap.rcs_map ~= nil,
      },
      act = bank:snapshot(now),
      damage = {
        dead = ap.damage:dead_list(), weak = ap.damage.weak, sinking = ap.sinking == true,
        impact = ap.damage.impact_until ~= nil, reallocate = cfg.damage.reallocate,
      },
      eng = cfg.gauges and gauges or nil,
      level = ap.level and { scale = ap.level.scale } or nil,
      att = { pitch = ap.att.pitch, roll = ap.att.roll, tgt_pitch = ap.tgt.pitch, tgt_roll = ap.tgt.roll,
        auto_roll = ap.auto_roll, on = ap:alloc_on() },
      bays = w.bays, ccrp = w.ccrp, rockets = w.rockets, target = w.target, flares = w.flares,
      ship_name = cfg.ship,
      draft = cfg.draft,
      nav = {
        phase = ap.nav.phase,
        last = ap.nav.last,
        speed = ap.nav.speed,
        docking = ap.nav.docking,
        points = names,
        route_n = #ap.nav.route,
      },
      rec = { on = rec.h ~= nil, rows = rec.rows, full = rec.full },
      rcs_off = ap.rcs_off,
      alerts = alerts,
      warnings = warnings,
      events = ap.events,
      msg = message,
    }
  end

  local reboot_at = nil
  local function handle(msg, from)
    if type(msg) ~= "table" then return end
    if msg.ship and ship_id and msg.ship ~= ship_id then return end
    -- Over rednet only commands addressed to this ship are taken.
    if type(from) == "number" and not (ship_id ~= nil and msg.ship == ship_id) then return end
    local ok, text
    if weapons.COMMANDS[msg.c] then
      ok, text = arms:command(msg.c, msg.v, last_s, os.clock())
    elseif REC[msg.c] then
      if msg.c == "rec_on" then
        ok, text = rec:start()
      else
        rec:stop()
        ok, text = true, "recording stopped (" .. rec.rows .. " rows)"
      end
    else
      ok, text = ap:command({ c = msg.c, v = msg.v }, last_s)
      if ok and NAV_SAVE[msg.c] then store.save(cfg.nav_file, ap.nav:saved()) end
      if ok and msg.c == "mode" and msg.v == "KILL" then bank:kill() end
      if ok and msg.c == "rcs_apply" then
        -- The layout picks which peripheral drives which corner: save it and
        -- restart so every actuator is wrapped under its new corner. The lift
        -- keeps spinning, so the restarted program takes over in HOVER.
        store.save(cfg.cal_file, ap:saved())
        reboot_at = os.clock() + 1
      end
      -- The helm keeps steering after a reboot until 'rcs on'.
      if ok and msg.c == "rcs_off" then store.save(cfg.rcs_off_file, { off = true }) end
      if ok and msg.c == "rcs_on" and fs.exists(cfg.rcs_off_file) then fs.delete(cfg.rcs_off_file) end
      -- Save at once, so a restart cannot bring the old strength back.
      if ok and msg.c == "rcs_reset" then store.save(cfg.cal_file, ap:saved()) end
    end
    message = text
    if from and from ~= "terminal" and from ~= "host" then link:reply(from, { ok = ok, text = text, seq = msg.seq }) end
    link:send_status(status(os.clock()))
    sent_at = os.clock()
    return ok, text
  end

  -- Host inbox: terminal-syntax commands written into this computer's
  -- folder from the server host, one per line. Replies go to host.log; a
  -- status snapshot is kept in host.status while the inbox is in use.
  local host_seen = -math.huge
  local function host_snapshot(now)
    local s = last_s
    local g = s.ground or {}
    return {
      t = now, mode = ap.mode, x = s.x, y = s.y, z = s.z, vy = s.vy, hdg = s.hdg,
      gs = g.gs, v_fwd = g.v_fwd, v_side = g.v_side, pitch = s.pitch, roll = s.roll, yaw_rate = s.yaw_rate,
      tgt = { alt = ap.tgt.alt, brg = ap.tgt.brg, spd = ap.tgt.spd },
      alt_phase = ap.alt.phase, grounded = ap.alt.grounded, spd_phase = ap.spd.phase, v_ref = ap.spd.v_ref,
      nav = ap.nav.phase, rec = { on = rec.h ~= nil, rows = rec.rows, full = rec.full },
      alerts = ap:alerts(s, now), msg = message,
    }
  end
  local function host_poll(now)
    local hc = cfg.host
    if fs.exists(hc.inbox) then
      local h = fs.open(hc.inbox, "r")
      local text = h and h.readAll() or ""
      if h then h.close() end
      fs.delete(hc.inbox)
      host_seen = now
      if fs.exists(hc.log) and fs.getSize(hc.log) > hc.log_max then fs.delete(hc.log) end
      local log = fs.open(hc.log, "a")
      for line in text:gmatch("[^\r\n]+") do
        local cmd, err = cmdline.parse(line)
        local ok, reply
        if type(cmd) == "table" then
          ok, reply = handle(cmd, "host")
        else
          ok, reply = false, cmd == "help" and "help is terminal-only" or err
        end
        if log then log.writeLine(string.format("%.1f %s -> %s %s", now, line, ok and "OK" or "REJECTED", tostring(reply))) end
      end
      if log then log.close() end
    end
    if now - host_seen < hc.active then store.save(hc.status, host_snapshot(now)) end
  end

  -- Periodic calibration save: nil when nothing changed, else whether the
  -- save worked (a failed one is tried again next time).
  local function save_cal()
    local cur = ap:saved()
    local function moved(a, b, tol)
      if a == nil or b == nil then return a ~= b end
      return math.abs(a - b) > tol * math.max(math.abs(b), 1e-9)
    end
    local st, st0 = cur.station or {}, last_saved.station or {}
    -- A lift corner scale that moved by 0.01 or more.
    local scale_moved = false
    local ls, ls0 = cur.lift_scale or {}, last_saved.lift_scale or {}
    for id, v in pairs(ls) do
      if ls0[id] == nil or math.abs(v - ls0[id]) >= 0.01 then scale_moved = true end
    end
    if scale_moved or moved(cur.k, last_saved.k, 0.005) or moved(cur.A, last_saved.A, 0.01)
      or moved(cur.yaw_b, last_saved.yaw_b, 0.05) or cur.rcs_cap ~= last_saved.rcs_cap
      or cur.thrust_cap ~= last_saved.thrust_cap
      or moved(st.f, st0.f, 0.05) or moved(st.s, st0.s, 0.05)
      or (cur.bow ~= nil) ~= (last_saved.bow ~= nil)
      or (cur.bow and last_saved.bow and util.dot(cur.bow, last_saved.bow) < 0.9) then
      if not store.save(cfg.cal_file, cur) then return false end
      last_saved = cur
      return true
    end
    return nil
  end

  local function control()
    local period = cfg.loop_period
    local timer = os.startTimer(period)
    local last = os.clock()
    local save_at = os.clock() + 30
    local host_at = os.clock()
    local watch = guard.watch(cfg.fault_reboot)
    while true do
      local ev, id = os.pullEvent("timer")
      if id == timer then
        timer = os.startTimer(period)
        local now = os.clock()
        local dt = util.clamp(now - last, 0.05, 0.5)
        last = now
        local me, locked = os.getComputerID(), false
        for id, t in pairs(others) do
          if now - t > 5 then others[id] = nil elseif id < me then locked = true end
        end
        bank.locked = locked
        -- One control step. If telemetry or the autopilot fails, the ship is
        -- held safely (hover lift, no thrust or RCS) and the step is retried;
        -- after fault_reboot s of continuous failure the computer reboots.
        local out
        local ok, s = pcall(tel.read)
        if ok then
          faults.telemetry = nil
          last_s = s
          local good, res = pcall(ap.step, ap, s, now, dt, bank)
          if good then
            faults.control = nil
            out = res
          else
            if res == "Terminated" then error(res, 0) end
            faults.control = "CONTROL ERROR: " .. tostring(res)
            if ap.mode == "NAV" then pcall(ap.engage, ap, "HOVER", s) end
          end
        else
          if s == "Terminated" then error(s, 0) end
          faults.telemetry = "SHIP TELEMETRY: " .. tostring(s)
        end
        if out then
          watch:good()
        else
          local safe_ok, safe = pcall(ap.safe_out, ap, last_s)
          out = safe_ok and type(safe) == "table" and safe or {}
          if watch:bad(now) then
            guard.log(cfg.crash_file, "flight", string.format("control failed for %g s: %s", cfg.fault_reboot,
              tostring(faults.control or faults.telemetry)))
            os.reboot()
          end
        end
        for _, ch in ipairs(lay.order) do bank:set(ch, out[ch]) end
        if ok and rec.h and not guard.call(faults, "rec", "RECORDER", rec.sample, rec, now, s, ap, bank) then
          pcall(rec.stop, rec)
        end
        guard.call(faults, "weapons", "WEAPONS", arms.step, arms, last_s, now)
        if now - sent_at >= cfg.status_period then
          guard.call(faults, "status", "STATUS", function() link:send_status(status(now)) end)
          sent_at = now
        end
        if now >= host_at then
          host_at = now + cfg.host.poll
          guard.call(faults, "host", "HOST INBOX", host_poll, now)
        end
        if reboot_at and now >= reboot_at then os.reboot() end
        if now >= save_at then
          save_at = now + 30
          local done, saved_ok = guard.call(faults, "save", "SAVE", save_cal)
          if done and saved_ok == false then faults.save = "CALIBRATION SAVE FAILED" end
        end
      end
    end
  end

  -- Writes the actuators. A failing write is reported and retried after a
  -- tick, so one bad actuator cannot spin this loop.
  local function writer()
    while true do
      local ok, id = pcall(bank.service, bank, os.clock())
      if not ok then
        if id == "Terminated" then error(id, 0) end
        faults.writer = "WRITER ERROR: " .. tostring(id)
        sleep(0.05)
      else
        faults.writer = nil
        if id == nil or bank.ch[id].fault then sleep(0.05) end
      end
    end
  end

  -- Ships with gauges (cfg.gauges): engine speed and stress every 0.5 s.
  local function gauge_poll()
    while true do
      local speedo, stress = P.wrap(cfg.gauges.speedometer), P.wrap(cfg.gauges.stressometer)
      local rpm, su, cap
      if speedo then
        local ok, v = pcall(speedo.getSpeed)
        if ok then rpm = v end
      end
      if stress then
        local ok, v = pcall(stress.getStress)
        if ok then su = v end
        local ok2, c = pcall(stress.getStressCapacity)
        if ok2 then cap = c end
      end
      gauges.rpm, gauges.su, gauges.cap = rpm, su, cap
      if bank.set_stress then bank:set_stress(su, cap, os.clock()) end
      faults.gauges = (rpm == nil or su == nil) and "ENGINE GAUGE READ FAILED" or nil
      sleep(0.5)
    end
  end

  -- An actuator that comes back is wrapped and read again; one that goes is
  -- modelled at its last RPM (see bank.set_device). Bay relays likewise.
  local function rescan()
    for id, c in pairs(cfg.actuators) do
      local present = checks.motor_ok(cfg, P, id)
      if present and bank.ch[id].dev == nil then
        bank:set_device(id, P.wrap(c.name))
        bank:seed(id)
      elseif not present and bank.ch[id].dev ~= nil then
        bank:set_device(id, nil)
      end
    end
    arms:scan()
  end

  local function receiver()
    while true do
      local ev = { os.pullEvent() }
      local kind, msg, from = link:parse(ev)
      if kind == "cmd" then
        guard.call(faults, "cmd", "COMMAND", handle, msg, from)
      elseif kind == "status" and from ~= "local" and type(from) == "number"
        and msg.ship ~= nil and msg.ship == ship_id then
        -- Another flight computer on this ship. Two writers would fight over
        -- every actuator; the lower computer ID keeps control.
        others[from] = os.clock()
      elseif ev[1] == "peripheral" or ev[1] == "peripheral_detach" then
        guard.call(faults, "periph", "PERIPHERALS", rescan)
      end
    end
  end

  local function terminal()
    local prompt = cmdline.prompt()
    local help_top = nil -- first help line on screen; nil while help is closed
    local function help_size()
      local _, h = term.getSize()
      return h - 4 -- title row, footer row, reply row and prompt row
    end
    local redraw = os.startTimer(0.5)
    local function draw()
      local st = status(os.clock())
      local w, h = term.getSize()
      term.setBackgroundColor(colors.black)
      term.clear()
      local function line(y, text, color)
        term.setCursorPos(1, y)
        term.setTextColor(color or colors.white)
        term.write(text:sub(1, w))
      end
      if help_top then
        local lines, top, page, pages = cmdline.help_view(help_top, help_size())
        help_top = top
        line(1, string.format("HELP  page %d/%d", page, pages), colors.yellow)
        for i, hl in ipairs(lines) do line(1 + i, hl, colors.lightGray) end
        line(h - 2, "up/down, PgUp/PgDn, wheel: scroll  Enter: close", colors.gray)
      else
        local s = st.s
        line(1, "AUTOPILOT 4.0 FLIGHT  " .. cfg.ship .. "  " .. st.slug, colors.yellow)
        line(2, "Mode " .. st.mode .. "   ALT " .. st.alt.phase .. "   SPD " .. st.spd.phase,
          st.mode == "KILL" and colors.red or colors.lime)
        line(3, string.format("Y %s -> %s  VS %s m/s", util.fmt(s.y, 1), util.fmt(st.tgt.alt, 0), util.fmt(s.vy, 2)))
        line(4, string.format("HDG %s -> %s  SPD %s -> %s m/s", util.compass(s.hdg), util.compass(st.tgt.brg),
          util.fmt(s.v_fwd, 1), util.fmt(st.tgt.spd, 0)))
        line(5, string.format("Pitch %s  Roll %s  Hover %s RPM", util.fmt(s.pitch, 1), util.fmt(s.roll, 1),
          util.fmt(st.alt.hover_now, 0)))
        local y = 6
        for _, id in ipairs(lay.order) do
          local r = st.act[id]
          line(y, string.format("%-16s %6s / %6s", r.label, util.fmt(r.app, 0), util.fmt(r.des, 0)),
            r.present and colors.lightGray or colors.red)
          y = y + 1
        end
        for i = 1, math.min(#st.alerts, h - y - 2) do
          line(y, st.alerts[i], colors.orange)
          y = y + 1
        end
      end
      line(h - 1, message or "type help for commands (help 2 for page 2)", colors.lightGray)
      line(h, "> " .. prompt.text, colors.white)
      term.setCursorPos(math.min(w, 3 + #prompt.text), h)
      term.setCursorBlink(true)
    end
    while true do
      local ev = { os.pullEvent() }
      if ev[1] == "timer" and ev[2] == redraw then
        redraw = os.startTimer(0.5)
        draw()
      elseif help_top and (ev[1] == "mouse_scroll"
        or (ev[1] == "key" and (ev[2] == keys.up or ev[2] == keys.down or ev[2] == keys.pageUp or ev[2] == keys.pageDown))) then
        local size = help_size()
        local step = ev[1] == "mouse_scroll" and ev[2]
          or ev[2] == keys.up and -1 or ev[2] == keys.down and 1
          or ev[2] == keys.pageUp and -size or size
        help_top = help_top + step
        draw()
      else
        local line = prompt.handle(ev)
        if line then
          local cmd, err = cmdline.parse(line)
          help_top = nil
          if cmd == "help" then
            help_top = ((err or 1) - 1) * help_size() + 1
          elseif cmd then
            handle(cmd, "terminal")
          elseif err ~= "" then
            message = err
          end
          draw()
        elseif ev[1] == "char" or ev[1] == "key" then
          draw()
        end
      end
    end
  end

  local tasks = { control, writer, receiver }
  if cfg.gauges then tasks[#tasks + 1] = guard.forever("gauges", gauge_poll, cfg.crash_file) end
  -- Flares: one relay step per game tick while a run is on.
  if #cfg.flares > 0 then
    tasks[#tasks + 1] = guard.forever("flares", function()
      while true do
        arms:tick(os.clock())
        sleep(0.05)
      end
    end, cfg.crash_file)
  end
  if opts.terminal then tasks[#tasks + 1] = guard.forever("terminal", terminal, cfg.crash_file) end
  parallel.waitForAny(table.unpack(tasks))
end

return M
