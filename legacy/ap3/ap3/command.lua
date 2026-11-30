-- Command center: MFDs on the monitors and typed commands on the terminal,
-- talking to the flight loop on this computer over the link.
local util = require("ap3.util")
local checks = require("ap3.checks")
local mfd = require("ap3.mfd")
local pages = require("ap3.pages")
local store = require("ap3.store")
local cmdline = require("ap3.cmdline")

local M = {}

-- opts = { link = link object }
function M.run(cfg, opts)
  local P = peripheral
  local link = opts.link
  local env = { peripheral = P }
  -- Nothing here is required: without monitors the terminal still commands.
  local errors, warnings, names = checks.command(cfg, env)

  -- Pages per monitor name. Entries of monitors that are gone are kept, so
  -- a monitor that comes back shows its pages again.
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
    mgr = mfd.new(displays, pages.LIST, layout)
  end
  build()

  local st_time = -math.huge
  local seq = 0

  local ctx = {
    st = nil, age = math.huge, now = os.clock(),
    ufc = { text = "" }, arm = {}, reply = nil,
    local_errors = errors, local_warnings = warnings,
  }
  function ctx.send(c, v)
    seq = seq + 1
    link:send_command({ c = c, v = v, seq = seq })
    ctx.reply = "sent " .. c .. ((v ~= nil and type(v) ~= "table") and (" " .. tostring(v)) or "")
    return true
  end

  -- Monitors again from scratch (zero is allowed: the terminal still works).
  local function rescan()
    local errs, warns, found = checks.command(cfg, env)
    ctx.local_errors, ctx.local_warnings, warnings = errs, warns, warns
    names = found
    build()
  end

  -- A monitor that raises (removed mid-draw, its chunk unloading) must not
  -- stop the command center: the error is shown on the terminal and the
  -- monitors are scanned again, at most every 2 s.
  local last_rescan = -math.huge
  local function display(fn, ...)
    local ok, res = pcall(fn, ...)
    if ok then return res end
    if res == "Terminated" then error(res, 0) end
    ctx.reply = "DISPLAY ERROR: " .. tostring(res)
    if fn ~= rescan and ctx.now - last_rescan >= 2 then
      last_rescan = ctx.now
      display(rescan)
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
    line(1, "AUTOPILOT 3.0 COMMAND CENTER", colors.yellow)
    local st = ctx.st
    local y = 2
    if st and st.s and ctx.age < 3 then
      local s = st.s
      line(2, tostring(st.slug) .. "  mode " .. st.mode, colors.lime)
      line(3, string.format("Y %s -> %s  VS %s", util.fmt(s.y, 1), util.fmt(st.tgt.alt, 0), util.fmt(s.vy, 2)))
      line(4, string.format("HDG %s -> %s  SPD %s -> %s", util.compass(s.hdg), util.compass(st.tgt.brg),
        util.fmt(s.v_fwd, 1), util.fmt(st.tgt.spd, 0)))
      y = 5
      local b = st.bomb
      if b then
        line(5, string.format("Bombs %d/46  salvo %s  doors %s  next %s", b.left, tostring(b.size),
          b.doors_open and "OPEN" or "SHUT", b.reason or "READY"), b.reason and colors.orange or colors.lime)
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
      line(2, "FLIGHT START-UP CHECK FAILED:", colors.red)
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
    local kind, msg = link:parse(ev)
    if kind == "status" then
      ctx.st = msg
      st_time = ctx.now
      ctx.age = 0
    elseif kind == "reply" then
      ctx.reply = (msg.ok and "" or "REJECTED: ") .. tostring(msg.text)
    elseif ev[1] == "timer" and ev[2] == redraw then
      redraw = os.startTimer(0.2)
      local full = ctx.now >= refresh_at
      if full then refresh_at = ctx.now + cfg.monitor_refresh end
      display(mgr.draw_all, mgr, ctx, full)
      if ctx.now - term_at >= 0.5 then
        term_at = ctx.now
        draw_terminal()
      end
    elseif ev[1] == "monitor_touch" then
      local changed = display(mgr.touch, mgr, ev[2], ev[3], ev[4], ctx)
      if changed == "layout" then
        remember()
        store.save(cfg.mfd_file, layout)
      end
      if changed then display(mgr.draw_all, mgr, ctx) end
    elseif ev[1] == "monitor_resize" then
      build()
      display(mgr.draw_all, mgr, ctx)
    elseif ev[1] == "peripheral" or ev[1] == "peripheral_detach" then
      display(rescan)
      display(mgr.draw_all, mgr, ctx)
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
