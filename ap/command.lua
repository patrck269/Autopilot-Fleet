-- Command center program: MFDs on the monitors, typed commands on the
-- terminal, telemetry from the flight computer over the link.
local util = require("ap.util")
local checks = require("ap.checks")
local ship_layout = require("ap.layout")
local mfd = require("ap.mfd")
local pages = require("ap.pages")
local store = require("ap.store")
local cmdline = require("ap.cmdline")

local M = {}

local function paint_errors(P, cfg, errors, warnings)
  local lines = { { "AUTOPILOT 4.0 COMMAND: START-UP CHECK FAILED", colors.red } }
  for _, e in ipairs(errors) do lines[#lines + 1] = { "ERROR: " .. e, colors.red } end
  for _, w in ipairs(warnings) do lines[#lines + 1] = { "WARN:  " .. w, colors.orange } end
  lines[#lines + 1] = { "Checking again when a peripheral is attached.", colors.lightGray }
  local targets = { term }
  for _, name in ipairs(cfg.monitors or {}) do
    if P.isPresent(name) and P.getType(name) == "monitor" then targets[#targets + 1] = P.wrap(name) end
  end
  for _, t in ipairs(targets) do
    if t ~= term and t.setTextScale then t.setTextScale(cfg.monitor_scale) end
    t.setBackgroundColor(colors.black)
    t.clear()
    for i, l in ipairs(lines) do
      t.setCursorPos(1, i)
      t.setTextColor(l[2])
      t.write(l[1])
    end
  end
  term.setTextColor(colors.white)
end

-- opts = { link = link object, role = "command"|"both", terminal = bool }
function M.run(cfg, opts)
  local P = peripheral
  local link = opts.link
  local env = { peripheral = P }
  local errors, warnings, names

  local function wait_peripheral()
    local timer = os.startTimer(2)
    while true do
      local ev = os.pullEvent()
      if ev == "peripheral" or ev == "peripheral_detach" or ev == "timer" then break end
    end
    os.cancelTimer(timer)
  end

  while true do
    errors, warnings, names = checks.command(cfg, env, opts.role)
    if #errors == 0 then break end
    paint_errors(P, cfg, errors, warnings)
    wait_peripheral()
  end

  -- Pages per monitor name, kept for monitors that are gone for now, so one
  -- that comes back gets its pages back.
  local layout = store.load(cfg.mfd_file) or {}
  local mgr
  local function remember()
    for name, state in pairs(mgr:layout_state()) do layout[name] = state end
  end
  local function build()
    if mgr then remember() end
    local displays = {}
    for _, name in ipairs(names) do
      local mon = P.wrap(name)
      local ok, w, h = false, nil, nil
      if mon then
        ok, w, h = pcall(function()
          mon.setTextScale(cfg.monitor_scale)
          mon.setBackgroundColor(colors.black)
          mon.clear()
          return mon.getSize()
        end)
      end
      if ok then displays[#displays + 1] = { name = name, mon = mon, w = w, h = h } end
    end
    mgr = mfd.new(displays, pages.list(cfg), layout, cfg.mfd_defaults)
  end
  build()

  local own_ship = ship and ship.getId and ship.getId() or nil
  local flight_id = cfg.flight_id
  if opts.role == "both" then flight_id = "local" end
  local st_time = -math.huge
  local seq = 0

  local ctx = {
    st = nil, age = math.huge, now = os.clock(),
    ufc = { text = "" }, arm = {}, reply = nil,
    local_errors = errors, local_warnings = warnings, flight_id = flight_id,
    lay = ship_layout.of(cfg),
  }
  function ctx.send(c, v)
    if flight_id == nil then
      ctx.reply = "no flight computer heard yet"
      return false
    end
    seq = seq + 1
    -- A command center off the ship addresses the ship whose status it shows.
    link:send_command({ c = c, v = v, seq = seq, ship = own_ship or (ctx.st and ctx.st.ship) }, flight_id)
    ctx.reply = "sent " .. c .. ((v ~= nil and type(v) ~= "table") and (" " .. tostring(v)) or "")
    return true
  end

  -- Peripherals changed: check again and rebuild the MFDs (none is fine).
  local function rescan()
    local errs, warns, found = checks.command(cfg, env, opts.role)
    ctx.local_errors, ctx.local_warnings, warnings = errs, warns, warns
    names = found
    build()
  end

  -- MFD drawing and touches: a monitor that fails (detached mid-draw, say) is
  -- reported and the displays are rebuilt, at most once per 2 s.
  local last_rescan = -math.huge
  local function display(fn, ...)
    local ok, res = pcall(fn, ...)
    if ok then return res end
    if res == "Terminated" then error(res, 0) end
    ctx.reply = "DISPLAY ERROR: " .. tostring(res)
    if os.clock() - last_rescan >= 2 then
      last_rescan = os.clock()
      local rok, rerr = pcall(rescan)
      if not rok and rerr == "Terminated" then error(rerr, 0) end
    end
    return nil
  end

  local prompt = cmdline.prompt()
  local help_top = nil -- first help line on screen; nil while help is closed
  local function help_size()
    local _, h = term.getSize()
    return h - 4 -- title row, footer row, reply row and prompt row
  end

  local function draw_terminal()
    if not opts.terminal then return end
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
      line(h - 1, ctx.reply or "", colors.lightGray)
      line(h, "> " .. prompt.text, colors.white)
      term.setCursorPos(math.min(w, 3 + #prompt.text), h)
      term.setCursorBlink(true)
      return
    end
    line(1, "AUTOPILOT 4.0 COMMAND CENTER", colors.yellow)
    local st = ctx.st
    local y = 2
    if st and st.s and ctx.age < 3 then
      local s = st.s
      line(2, cfg.ship .. "  flight #" .. tostring(flight_id) .. " " .. tostring(st.slug) .. "  mode " .. st.mode, colors.lime)
      line(3, string.format("Y %s -> %s  VS %s", util.fmt(s.y, 1), util.fmt(st.tgt.alt, 0), util.fmt(s.vy, 2)))
      line(4, string.format("HDG %s -> %s  SPD %s -> %s", util.compass(s.hdg), util.compass(st.tgt.brg),
        util.fmt(s.v_fwd, 1), util.fmt(st.tgt.spd, 0)))
      y = 5
      local b = st.bays
      if b then
        local open = 0
        for _, bay in ipairs(b.list) do
          if bay.doors_open then open = open + 1 end
        end
        line(5, string.format("Bombs %d/%d  salvo %s  doors %s  next %s", b.left, b.total, tostring(b.size),
          open > 0 and "OPEN" or "SHUT", b.reason or "READY"), b.reason and colors.orange or colors.lime)
        y = 6
      end
      if st.mode == "NAV" and st.nav and st.nav.last then
        local l = st.nav.last
        line(y, string.format("NAV %d/%d %s  dist %s  brg %s", l.i, l.n, tostring(st.nav.phase),
          util.fmt(l.d, 0), util.compass(l.brg_to)), colors.cyan)
        y = y + 1
      end
      for _, a in ipairs(st.alerts or {}) do
        if y < h - 2 then line(y, a, colors.red); y = y + 1 end
      end
    elseif st and st.errors then
      line(2, "Flight computer start-up failed:", colors.red)
      y = 3
      for _, e in ipairs(st.errors) do
        if y < h - 2 then line(y, e, colors.orange); y = y + 1 end
      end
    else
      line(2, "No flight data", colors.red)
      y = 3
    end
    local warns = {}
    for _, wmsg in ipairs(st and st.warnings or {}) do warns[#warns + 1] = wmsg end
    for _, wmsg in ipairs(warnings) do warns[#warns + 1] = wmsg end
    for _, wmsg in ipairs(warns) do
      if y < h - 2 then line(y, wmsg, colors.orange); y = y + 1 end
    end
    line(h - 1, ctx.reply or "type help for commands (help 2 for page 2)", colors.lightGray)
    line(h, "> " .. prompt.text, colors.white)
    term.setCursorPos(math.min(w, 3 + #prompt.text), h)
    term.setCursorBlink(true)
  end

  local redraw = os.startTimer(0.2)
  local term_at = 0
  local refresh_at = 0
  while true do
    local ev = { os.pullEvent() }
    ctx.now = os.clock()
    ctx.age = ctx.now - st_time
    local kind, msg, from = link:parse(ev)
    if kind == "status" then
      local mine = true
      if msg.ship and own_ship and msg.ship ~= own_ship then mine = false end
      if cfg.flight_id and from ~= cfg.flight_id then mine = false end
      if opts.role == "both" and from ~= "local" then mine = false end
      if mine then
        flight_id = from
        ctx.flight_id = from
        ctx.st = msg
        st_time = ctx.now
        ctx.age = 0
      end
    elseif kind == "reply" then
      ctx.reply = (msg.ok and "" or "REJECTED: ") .. tostring(msg.text)
    elseif ev[1] == "timer" and ev[2] == redraw then
      redraw = os.startTimer(0.2)
      local full = ctx.now >= refresh_at
      if full then refresh_at = ctx.now + cfg.monitor_refresh end
      display(function() mgr:draw_all(ctx, full) end)
      if ctx.now - term_at >= 0.5 then
        term_at = ctx.now
        draw_terminal()
      end
    elseif ev[1] == "monitor_touch" then
      display(function()
        local changed = mgr:touch(ev[2], ev[3], ev[4], ctx)
        if changed == "layout" then
          remember()
          store.save(cfg.mfd_file, layout)
        end
        if changed then mgr:draw_all(ctx) end
      end)
    elseif ev[1] == "monitor_resize" then
      -- Scanned again: with monitor_min_blocks a monitor that has grown
      -- (its blocks joined up after loading) may now be an MFD.
      display(function()
        rescan()
        mgr:draw_all(ctx)
      end)
    elseif ev[1] == "peripheral" or ev[1] == "peripheral_detach" then
      display(function()
        rescan()
        mgr:draw_all(ctx)
      end)
    elseif help_top and (ev[1] == "mouse_scroll"
      or (ev[1] == "key" and (ev[2] == keys.up or ev[2] == keys.down or ev[2] == keys.pageUp or ev[2] == keys.pageDown))) then
      local size = help_size()
      local step = ev[1] == "mouse_scroll" and ev[2]
        or ev[2] == keys.up and -1 or ev[2] == keys.down and 1
        or ev[2] == keys.pageUp and -size or size
      help_top = help_top + step
      draw_terminal()
    else
      local line = prompt.handle(ev)
      if line then
        local cmd, err = cmdline.parse(line)
        help_top = nil
        if cmd == "help" then
          help_top = ((err or 1) - 1) * help_size() + 1
        elseif cmd then
          ctx.send(cmd.c, cmd.v)
        elseif err ~= "" then
          ctx.reply = err
        end
        draw_terminal()
      elseif ev[1] == "char" or ev[1] == "key" or ev[1] == "paste" then
        draw_terminal()
      end
    end
  end
end

return M
