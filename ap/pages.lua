-- MFD pages. Each page: id (button label), title, osb(ctx) -> buttons,
-- draw(canvas, area, ctx), optional touch(ctx, x, y, area) for its content.
--
-- ctx fields: st (latest flight status or nil), age (s since it arrived),
-- now, send(c, v), ufc = { text }, arm = {}, reply (last answer text),
-- local_errors / local_warnings (command center checks), flight_id ("local"
-- on a computer that flies itself), lay (the ship's actuator layout).
local util = require("ap.util")

local M = {}

local fmt = util.fmt
local compass = util.compass
local sin, cos, rad = math.sin, math.cos, math.rad

local MODE_COLOR = { STBY = colors.lightGray, HOVER = colors.cyan, CRUISE = colors.lime, NAV = colors.magenta,
  KILL = colors.red, DEBUG = colors.orange }

local function stale(ctx)
  return ctx.st == nil or ctx.st.s == nil or ctx.age > 3
end

-- Title row: page name on the left, mode on the right.
local function header(c, a, title, ctx)
  c:write(a.x, a.y, title, colors.yellow)
  local st = ctx.st
  if st and st.mode then
    local m = " " .. st.mode .. " "
    c:write(a.x + a.w - #m, a.y, m, colors.black, MODE_COLOR[st.mode] or colors.white)
  end
end

-- Split text into lines of at most width characters, breaking at spaces.
local function wrap(text, width)
  local lines, cur = {}, ""
  for word in string.gmatch(text, "%S+") do
    if cur == "" then
      cur = word
    elseif #cur + 1 + #word <= width then
      cur = cur .. " " .. word
    else
      lines[#lines + 1] = cur
      cur = word
    end
    while #cur > width do
      lines[#lines + 1] = cur:sub(1, width)
      cur = cur:sub(width + 1)
    end
  end
  if cur ~= "" then lines[#lines + 1] = cur end
  return lines
end

-- Draw a "no data" panel. Returns true when the page should stop drawing.
local function no_data(c, a, ctx)
  if not stale(ctx) then return false end
  local y = a.y + 2
  if ctx.st and ctx.st.errors then
    for i, part in ipairs(wrap("FLIGHT COMPUTER START-UP FAILED", a.w)) do
      if i > 1 then y = y + 1 end
      c:write(a.x, y, part, colors.red)
    end
    for _, e in ipairs(ctx.st.errors) do
      for _, part in ipairs(wrap(e, a.w)) do
        y = y + 1
        if y < a.y + a.h then c:write(a.x, y, part, colors.orange) end
      end
    end
    return true
  end
  c:write(a.x, y, "NO FLIGHT DATA", colors.red)
  if ctx.st then
    c:write(a.x, y + 1, "Last status " .. fmt(ctx.age, 0) .. " s ago", colors.orange)
  else
    c:write(a.x, y + 1, "Waiting for the flight computer", colors.orange)
  end
  return true
end

local function mode_buttons(ctx, b)
  local mode = ctx.st and ctx.st.mode
  b.T1 = { label = "HOVR", lit = mode == "HOVER", action = function(x) x.send("mode", "HOVER") end }
  b.T2 = { label = "CRZ", lit = mode == "CRUISE", action = function(x) x.send("mode", "CRUISE") end }
  b.T3 = { label = "STBY", lit = mode == "STBY", action = function(x) x.send("mode", "STBY") end }
  return b
end

local function step_button(label, c, v)
  return { label = label, action = function(x) x.send(c, v) end }
end

-- Signed bar: zero in the middle, filled toward the sign of value/cap.
local function bar(c, x, y, w, value, cap, color)
  c:fill(x, y, w, 1, colors.gray)
  local mid = x + math.floor(w / 2)
  c:put(mid, y, "|", colors.white, colors.gray)
  if not util.finite(value) or cap <= 0 then return end
  local n = math.floor(math.abs(value) / cap * (w / 2) + 0.5)
  if n <= 0 then return end
  if value > 0 then c:fill(mid + 1, y, math.min(n, x + w - mid - 1), 1, color) end
  if value < 0 then c:fill(mid - n, y, n, 1, color) end
end

------------------------------------------------------------------ PFD
M.PFD = {
  id = "PFD", title = "Primary flight display",
  osb = function(ctx)
    local b = mode_buttons(ctx, {})
    b.T5 = { label = "SYNC", action = function(x) x.send("sync") end }
    return b
  end,
  draw = function(c, a, ctx)
    header(c, a, "PFD", ctx)
    if no_data(c, a, ctx) then return end
    local st, s = ctx.st, ctx.st.s
    local att = "PITCH " .. fmt(s.pitch, 1) .. "  ROLL " .. fmt(s.roll, 1)
    local phases = st.alt.phase .. "/" .. st.spd.phase
    local one_line = #att + 2 + #phases <= a.w
    -- Attitude: sky above, ground below; horizon moves with pitch, tilts with roll.
    local top, bottom = a.y + 2, a.y + a.h - (one_line and 2 or 3)
    local cx = a.x + a.w / 2
    local cy = (top + bottom) / 2
    local slope = math.tan(rad(util.clamp(s.roll, -60, 60))) * 0.67
    for y = top, bottom do
      for x = a.x, a.x + a.w - 1 do
        local horizon = cy + s.pitch / 2.5 - (x - cx) * slope
        c:put(x, y, " ", nil, y < horizon and colors.lightBlue or colors.brown)
      end
    end
    -- Pitch ladder every 5 degrees (numbers only when there is room).
    local wide = a.w >= 34
    for deg = -20, 20, 5 do
      if deg ~= 0 then
        local y = cy + (s.pitch - deg) / 2.5
        if y >= top and y <= bottom then
          local mark = wide and (string.format("%3d", deg) .. "--") or "--"
          c:write(math.floor(cx) - (wide and 3 or 1), math.floor(y + 0.5), mark, colors.white)
        end
      end
    end
    c:write(math.floor(cx) - 2, math.floor(cy + 0.5), "-(^)-", colors.yellow)
    -- Heading row.
    c:center(a.x, a.y + 1, a.w, "HDG " .. compass(s.hdg) .. "  BRG " .. compass(st.tgt.brg), colors.white, colors.black)
    -- Speed box left, altitude box right.
    local function box(x, lines)
      for i, l in ipairs(lines) do c:write(x, top + i - 1, l[1], l[2] or colors.white, colors.black) end
    end
    box(a.x, {
      { "GS " .. fmt(s.gs, 1) },
      { "FWD" .. fmt(s.v_fwd, 1, 5) },
      { "TGT" .. fmt(st.tgt.spd, 0, 5), colors.cyan },
    })
    local ax = a.x + a.w - 9
    box(ax, {
      { "Y " .. fmt(s.y, 1, 7) },
      { "TGT" .. fmt(st.tgt.alt, 0, 6), colors.cyan },
      { "VS" .. fmt(s.vy, 1, 7), math.abs(s.vy) > 0.3 and colors.yellow or colors.white },
    })
    if one_line then
      c:write(a.x, a.y + a.h - 1, att .. "  " .. phases, colors.lightGray, colors.black)
    else
      c:write(a.x, a.y + a.h - 2, att, colors.lightGray, colors.black)
      c:write(a.x, a.y + a.h - 1, phases, colors.lightGray, colors.black)
    end
  end,
}

------------------------------------------------------------------ AP
M.AP = {
  id = "AP", title = "Autopilot targets and modes",
  osb = function(ctx)
    local b = mode_buttons(ctx, {})
    b.T4 = step_button("BRG\n-5", "brg_step", -5)
    b.T5 = step_button("BRG\n+5", "brg_step", 5)
    b.L1 = step_button("ALT\n+10", "alt_step", 10)
    b.L2 = step_button("ALT\n+1", "alt_step", 1)
    b.L3 = step_button("ALT\n-1", "alt_step", -1)
    b.L4 = step_button("ALT\n-10", "alt_step", -10)
    b.R1 = step_button("SPD\n+5", "spd_step", 5)
    b.R2 = step_button("SPD\n+1", "spd_step", 1)
    b.R0 = { label = "SPD 0", lit = ctx.st and ctx.st.tgt and ctx.st.tgt.spd == 0,
      action = function(x) x.send("spd", 0) end }
    b.R3 = step_button("SPD\n-1", "spd_step", -1)
    b.R4 = step_button("SPD\n-5", "spd_step", -5)
    return b
  end,
  draw = function(c, a, ctx)
    header(c, a, "AUTOPILOT", ctx)
    if no_data(c, a, ctx) then return end
    local st, s = ctx.st, ctx.st.s
    local x, y = a.x, a.y + 2
    -- Narrow display: the phase/error column goes under its row.
    local narrow = a.w < 34
    local function row(label, tgt, now, extra, color)
      c:write(x, y, label, colors.yellow)
      if tgt then c:write(x + 4, y, "TGT " .. tgt, colors.cyan) end
      c:write(x + 14, y, now, colors.white)
      if extra and narrow then
        y = y + 1
        c:write(x + 4, y, extra, color or colors.lightGray)
      elseif extra then
        c:write(x + 26, y, extra, color or colors.lightGray)
      end
      y = y + 1
    end
    row("ALT", fmt(st.tgt.alt, 0, 5), "Y " .. fmt(s.y, 1), st.alt.phase,
      st.alt.phase == "HOLD" and colors.lime or colors.orange)
    row("VS", nil, fmt(s.vy, 2) .. " m/s")
    row("BRG", "  " .. compass(st.tgt.brg), "HDG " .. fmt(s.hdg, 1), "ERR " .. fmt(st.hdg.err, 1))
    row("SPD", fmt(st.tgt.spd, 0, 5), "FWD " .. fmt(s.v_fwd, 1), st.spd.phase,
      st.spd.phase == "PITCH" and colors.red or colors.lightGray)
    row("REF", nil, fmt(st.spd.v_ref, 1) .. " m/s", "GS " .. fmt(s.gs, 1))
    if st.att and st.att.on then
      row("PIT", fmt(st.att.tgt_pitch, 0, 5), "P " .. fmt(s.pitch, 1))
      row("ROL", fmt(st.att.tgt_roll, 0, 5), "R " .. fmt(s.roll, 1),
        st.att.auto_roll ~= 0 and ("BANK " .. fmt(st.att.auto_roll, 0)) or nil)
    end
    y = y + 1
    local hover = "Hover " .. fmt(st.alt.hover_now, 0) .. " RPM here, " .. fmt(st.alt.hover_tgt, 0) .. " at target"
    for _, part in ipairs(wrap(hover, a.w)) do
      c:write(x, y, part, colors.lightGray)
      y = y + 1
    end
    y = y + 1
    for _, alert in ipairs(st.alerts) do
      for _, part in ipairs(wrap(alert, a.w)) do
        if y < a.y + a.h - 1 then
          c:write(x, y, part, colors.red)
          y = y + 1
        end
      end
    end
    if ctx.reply then c:write(x, a.y + a.h - 1, ctx.reply, colors.lightGray) end
  end,
}

------------------------------------------------------------------ HSI
local CARDINAL = { [0] = "N", [30] = "3", [60] = "6", [90] = "E", [120] = "12", [150] = "15",
  [180] = "S", [210] = "21", [240] = "24", [270] = "W", [300] = "30", [330] = "33" }

M.HSI = {
  id = "HSI", title = "Compass, bearing and position",
  osb = function(ctx)
    return {
      T1 = { label = "BRG\nSYNC", action = function(x)
        if x.st and x.st.s then x.send("brg", util.round(x.st.s.hdg)) end
      end },
      T2 = step_button("BRG\n-10", "brg_step", -10),
      T3 = step_button("BRG\n-1", "brg_step", -1),
      T4 = step_button("BRG\n+1", "brg_step", 1),
      T5 = step_button("BRG\n+10", "brg_step", 10),
    }
  end,
  draw = function(c, a, ctx)
    header(c, a, "HSI", ctx)
    if no_data(c, a, ctx) then return end
    local st, s = ctx.st, ctx.st.s
    local trk = "TRK " .. compass(s.track) .. " GS " .. fmt(s.gs, 1)
    local drift = "DRIFT " .. fmt(s.v_side, 1) .. " m/s"
    local pos = "X" .. fmt(s.x, 0) .. " Z" .. fmt(s.z, 0)
    -- Footer: the position shares the drift row when it fits, else its own.
    local footer = #drift + 1 + #pos <= a.w and 2 or 3
    local cx = a.x + a.w / 2
    local cy = a.y + 1 + (a.h - 1 - footer) / 2
    -- A character is about 1.5 times as tall as it is wide: rx = 1.5 * ry
    -- keeps the rose round, whichever side of the display limits it.
    local ry = math.max(2, (a.h - 3 - footer) / 2)
    local rx = math.min(ry * 1.5, a.w / 2 - 2)
    ry = math.max(2, math.min(ry, rx / 1.5))
    local function at(bearing, scale)
      local rel = rad(bearing - s.hdg)
      return cx + rx * scale * sin(rel), cy - ry * scale * cos(rel)
    end
    for deg = 0, 355, 10 do
      if not CARDINAL[deg] then
        local px, py = at(deg, 1)
        c:put(px, py, ".", colors.gray)
      end
    end
    for deg, label in pairs(CARDINAL) do
      local px, py = at(deg, 1)
      c:put(px - (#label - 1) / 2, py, label, deg % 90 == 0 and colors.white or colors.lightGray)
    end
    if st.tgt.brg then
      local bx, by = at(st.tgt.brg, 0.75)
      c:put(bx, by, "B", colors.cyan)
    end
    if s.track then
      local tx, ty = at(s.track, 0.5)
      c:put(tx, ty, "o", colors.magenta)
    end
    if st.mode == "NAV" and st.nav and st.nav.last then
      local wx, wy = at(st.nav.last.brg_to, 0.9)
      c:put(wx, wy, "W", colors.lime)
    end
    c:put(cx, cy - ry - 1 < a.y + 1 and a.y + 1 or cy - ry - 1, "v", colors.yellow)
    c:put(cx, cy, "^", colors.yellow)
    c:write(a.x, a.y + 1, "HDG " .. compass(s.hdg), colors.white)
    local brg = "BRG " .. compass(st.tgt.brg)
    c:write(a.x + a.w - #brg, a.y + 1, brg, colors.cyan)
    local fy = a.y + a.h - footer
    c:write(a.x, fy, trk, colors.magenta)
    c:write(a.x, fy + 1, drift, colors.lightGray)
    if footer == 2 then
      c:write(a.x + a.w - #pos, fy + 1, pos, colors.lightGray)
    else
      c:write(a.x, fy + 2, pos, colors.lightGray)
    end
  end,
}

------------------------------------------------------------------ NAV
M.NAV = {
  id = "NAV", title = "Navigation: waypoints, route, hold",
  osb = function(ctx)
    local b = mode_buttons(ctx, {})
    local mode = ctx.st and ctx.st.mode
    local armed = ctx.arm.route_clear and ctx.now - ctx.arm.route_clear < 3
    b.T4 = { label = "NAV\nGO", lit = mode == "NAV", action = function(x) x.send("route_go") end }
    b.T5 = { label = armed and "CONF\nCLEAR" or "CLR\nROUTE", warn = armed, action = function(x)
      if armed then
        x.arm.route_clear = nil
        x.send("route_clear")
      else
        x.arm.route_clear = x.now
      end
    end }
    b.L1 = step_button("SPD\n+5", "spd_step", 5)
    b.L2 = step_button("SPD\n-5", "spd_step", -5)
    return b
  end,
  draw = function(c, a, ctx)
    header(c, a, "NAV", ctx)
    if no_data(c, a, ctx) then return end
    local st = ctx.st
    local nav = st.nav or {}
    local l = nav.last
    local lines = {}
    if st.mode == "NAV" and l then
      local leg = l.leg or {}
      local to = leg.name or (fmt(leg.x, 0) .. "," .. fmt(leg.z, 0))
      lines[#lines + 1] = { "LEG " .. l.i .. "/" .. l.n .. "  " .. tostring(nav.phase), colors.white }
      lines[#lines + 1] = { "TO " .. to .. "  Y " .. (leg.y and fmt(leg.y, 0) or "-")
        .. "  BRG " .. (leg.brg and compass(leg.brg) or "-"), colors.cyan }
      lines[#lines + 1] = { "DIST " .. fmt(l.d, 0) .. "  BRG " .. compass(l.brg_to) .. "  ETA " .. fmt(l.eta, 0) .. " s",
        colors.white }
      if nav.phase == "HOLD" or nav.phase == "ARRIVED" then
        lines[#lines + 1] = { "HOLD FWD " .. fmt(l.along, 1) .. "  SIDE " .. fmt(l.side, 1), colors.lime }
      end
    else
      lines[#lines + 1] = { "NO ACTIVE NAV", colors.lightGray }
    end
    lines[#lines + 1] = { "NAV SPD " .. fmt(nav.speed, 0), colors.white }
    if st.target then
      local t = st.target
      local cc = st.ccrp
      lines[#lines + 1] = { "TARGET " .. fmt(t.x, 0) .. " " .. fmt(t.z, 0) .. (t.y and (" Y " .. fmt(t.y, 0)) or "")
        .. ((cc and cc.state ~= "OFF") and ("  CCRP " .. cc.state) or ""), colors.cyan }
    end
    lines[#lines + 1] = { "ROUTE " .. tostring(nav.route_n or 0) .. " legs", colors.white }
    lines[#lines + 1] = { "WPT " .. table.concat(nav.points or {}, " "), colors.lightGray }
    local y = a.y + 2
    for _, ln in ipairs(lines) do
      for _, part in ipairs(wrap(ln[1], a.w)) do
        if y < a.y + a.h - 1 then
          c:write(a.x, y, part, ln[2])
          y = y + 1
        end
      end
    end
    if ctx.reply then c:write(a.x, a.y + a.h - 1, ctx.reply, colors.lightGray) end
  end,
}

------------------------------------------------------------------ DOCK
local DOCK_STEPS = { 1, 2, 5, 10 }

M.DOCK = {
  id = "DOCK", title = "Docking: move N blocks, turn N degrees",
  osb = function(ctx)
    local step = ctx.dock_step or 1
    local b = {}
    for i, n in ipairs(DOCK_STEPS) do
      b["T" .. i] = { label = "STEP\n" .. n, lit = step == n, action = function(x) x.dock_step = n end }
    end
    b.T5 = { label = "HOLD\nHERE", action = function(x) x.send("dock", { move = "here" }) end }
    local function move(label, m, n)
      return { label = label, action = function(x) x.send("dock", { move = m, n = n }) end }
    end
    b.L1 = move("FWD\n" .. step, "fwd", step)
    b.L2 = move("AFT\n" .. step, "aft", step)
    b.L3 = move("PORT\n" .. step, "port", step)
    b.L4 = move("STBD\n" .. step, "stbd", step)
    b.R1 = move("UP\n" .. step, "up", step)
    b.R2 = move("DOWN\n" .. step, "down", step)
    b.R3 = move("BRG\n-" .. step, "turn", -step)
    b.R4 = move("BRG\n+" .. step, "turn", step)
    return b
  end,
  draw = function(c, a, ctx)
    header(c, a, "DOCK", ctx)
    if no_data(c, a, ctx) then return end
    local st, s = ctx.st, ctx.st.s
    local nav = st.nav or {}
    local l = nav.last
    local lines = { { "STEP " .. (ctx.dock_step or 1) .. " blocks / deg", colors.yellow } }
    local holding = st.mode == "NAV" and l and (nav.phase == "HOLD" or nav.phase == "ARRIVED") and l.i == l.n
    if holding then
      lines[#lines + 1] = { (nav.docking and "DOCK HOLD " or "NAV HOLD ") .. tostring(nav.phase),
        nav.phase == "ARRIVED" and colors.lime or colors.orange }
      lines[#lines + 1] = { "POINT FWD " .. fmt(l.along, 1) .. "  STBD " .. fmt(l.side, 1) .. "  DIST " .. fmt(l.d, 1),
        colors.white }
    elseif st.mode == "NAV" then
      lines[#lines + 1] = { "NAV FLYING: MOVES WAIT FOR ARRIVED", colors.orange }
    elseif st.mode == "HOVER" then
      lines[#lines + 1] = { "HOVER: A MOVE HOLDS FROM HERE", colors.lightGray }
    else
      lines[#lines + 1] = { "MOVES NEED HOVER OR A NAV HOLD", colors.red }
    end
    lines[#lines + 1] = { "Y " .. fmt(s.y, 1) .. " -> " .. fmt(st.tgt.alt, 0), colors.white }
    lines[#lines + 1] = { "HDG " .. fmt(s.hdg, 1) .. " -> " .. compass(st.tgt.brg), colors.white }
    lines[#lines + 1] = { "GS " .. fmt(s.gs, 2) .. "  DRIFT " .. fmt(s.v_side, 2), colors.lightGray }
    local y = a.y + 2
    for _, ln in ipairs(lines) do
      for _, part in ipairs(wrap(ln[1], a.w)) do
        if y < a.y + a.h - 1 then
          c:write(a.x, y, part, ln[2])
          y = y + 1
        end
      end
    end
    if ctx.reply then c:write(a.x, a.y + a.h - 1, ctx.reply, colors.lightGray) end
  end,
}

------------------------------------------------------------------ ENG
M.ENG = {
  id = "ENG", title = "Engine and actuators",
  draw = function(c, a, ctx)
    header(c, a, "ENGINE", ctx)
    if no_data(c, a, ctx) then return end
    local st = ctx.st
    local y = a.y + 2
    local e = st.eng
    if e then
      -- Ships with engine gauges: speed and stress of the main engine.
      c:write(a.x, y, "MAIN ENGINE " .. fmt(e.rpm, 0) .. " RPM", colors.white)
      y = y + 1
      local load = (e.su and e.cap and e.cap > 0) and e.su / e.cap or nil
      local stress = "STRESS " .. fmt(e.su, 0) .. " / " .. fmt(e.cap, 0) .. " SU"
      if #stress > a.w then stress = "SU " .. fmt(e.su, 0) .. "/" .. fmt(e.cap, 0) end
      c:write(a.x, y, stress, colors.white)
      y = y + 1
      if load then
        local w = a.w
        local n = math.floor(util.clamp(load, 0, 1) * w + 0.5)
        c:fill(a.x, y, w, 1, colors.gray)
        c:fill(a.x, y, n, 1, load > 0.9 and colors.red or (load > 0.75 and colors.orange or colors.green))
        c:write(a.x + 1, y, fmt(load * 100, 0) .. "%", colors.white)
      end
      y = y + 2
    end
    local dead = {}
    for _, id in ipairs(st.damage and st.damage.dead or {}) do dead[id] = true end
    local label_w = a.w >= 40 and 18 or 7
    local num_w = 12
    local bar_w = a.w - label_w - num_w - 1
    for _, id in ipairs(ctx.lay.order) do
      local r = st.act and st.act[id]
      if r and y < a.y + a.h then
        -- red: missing, magenta: changed by another computer, orange: held by the stress limit
        local color = colors.white
        if dead[id] then color = colors.red
        elseif not r.present then color = colors.red
        elseif r.foreign then color = colors.magenta
        elseif r.held then color = colors.orange end
        local label = label_w >= 16 and (r.label or id) or ctx.lay.short[id]
        c:write(a.x, y, label:sub(1, label_w - 1), color)
        c:write(a.x + label_w, y, dead[id] and "DEAD" or (fmt(r.app, 0, 5) .. "/" .. fmt(r.des, 0, 5)),
          dead[id] and colors.red or colors.lightGray)
        if bar_w >= 6 then
          bar(c, a.x + label_w + num_w + 1, y, bar_w, r.app, r.cap, r.fault and colors.red or colors.lime)
        end
        y = y + 1
      end
    end
    if y < a.y + a.h then
      c:write(a.x, a.y + a.h - 1, "applied/desired RPM", colors.gray)
    end
  end,
}

------------------------------------------------------------------ BOMB
-- One bay at a time (d.bay, R2 cycles when there are several). The grid
-- comes from the slot positions: across the hull (x) and along it (y).

-- Bay shown on MFD d (1 when unset or out of range).
local function shown_bay(b, d)
  local n = d and d.bay or 1
  if n < 1 or n > #b.list then n = 1 end
  return n
end

-- Cell label: the last two digits of the slot key.
local function cell_text(key)
  local digits = (tostring(key):match("(%d+)$") or tostring(key)):sub(-2)
  return #digits < 2 and ("0" .. digits) or digits
end

M.BOMB = {
  id = "BOMB", title = "Bomb bays, salvo, doors, drop and weapons",
  osb = function(ctx, d)
    local b = ctx.st and ctx.st.bays
    local size = b and b.size
    local bay = b and b.list[shown_bay(b, d)]
    local open = bay and bay.doors_open
    local armed = ctx.arm.reload and ctx.now - ctx.arm.reload < 3
    local buttons = {}
    for i, v in ipairs(b and b.sizes or {}) do
      if i <= 5 then
        buttons["T" .. i] = { label = v == "all" and "ALL" or tostring(v), lit = size == v,
          action = function(x) x.send("salvo", v) end }
      end
    end
    if bay and bay.has_doors then
      buttons.L1 = { label = open and "DOOR\nCLOSE" or "DOOR\nOPEN", lit = open,
        action = function(x) x.send("doors", { state = open and "close" or "open", bay = bay.name }) end }
    end
    -- DROP and RELOAD act on the bay shown. A ship with rocket pods and no
    -- bay has neither.
    local no_bays = ctx.st ~= nil and ctx.st.s ~= nil and b == nil
    if not no_bays then
      local name = bay and bay.name
      buttons.L2 = { label = "DROP\n" .. (bay and bay.preview and #bay.preview or 0),
        warn = bay ~= nil and bay.reason == nil,
        action = function(x) x.send("drop", name) end }
      buttons.R1 = { label = armed and "CONF\nRELOAD" or "RELOAD", warn = armed, action = function(x)
        if armed then
          x.arm.reload = nil
          x.send("reload", name)
        else
          x.arm.reload = x.now
        end
      end }
    end
    if b and #b.list > 1 and d then
      buttons.R2 = { label = "BAY\n" .. shown_bay(b, d) .. "/" .. #b.list,
        action = function() d.bay = shown_bay(b, d) % #b.list + 1 end }
    end
    -- Nuclear release from the shown bay: the second press within 3 s
    -- sends 'nuke' and 'nuke confirm'.
    if bay and bay.has_nukes then
      local nuke_armed = ctx.arm.nuke and ctx.now - ctx.arm.nuke < 3
      buttons.L3 = { label = nuke_armed and "CONF\nNUKE" or "NUKE", warn = true, action = function(x)
        if nuke_armed then
          x.arm.nuke = nil
          x.send("nuke", bay.name)
          x.send("nuke_confirm")
        else
          x.arm.nuke = x.now
        end
      end }
    end
    local st = ctx.st or {}
    local cc, rk = st.ccrp, st.rockets
    local cc_on = cc and cc.state ~= "OFF"
    if b then
      -- A precision drop from the bay shown; a precision nuke is started
      -- from the terminal ('ccrp nuke [bay]').
      buttons.L4 = { label = cc_on and "CCRP\nOFF" or "CCRP", lit = cc_on,
        action = function(x)
          x.send(cc_on and "ccrp_off" or "ccrp", not cc_on and { nuke = false, bay = bay and bay.name } or nil)
        end }
    end
    if rk and (rk.state == "AIMING" or rk.state == "READY") then
      if not rk.armed then
        buttons.R3 = { label = "RKT\nARM", warn = true, action = function(x) x.send("rockets_arm") end }
      end
      buttons.R4 = { label = "RKT\nOFF", action = function(x) x.send("rockets_off") end }
    elseif cc_on and cc.state ~= "RELEASED" and not cc.armed then
      -- A nuke needs the second press within 3 s ('ccrp arm', 'ccrp confirm').
      local arm_armed = ctx.arm.ccrp and ctx.now - ctx.arm.ccrp < 3
      buttons.R3 = { label = cc.nuke and (arm_armed and "CONF\nARM" or "ARM") or "ARM", warn = true,
        action = function(x)
          if not cc.nuke then
            x.send("ccrp_arm")
          elseif arm_armed then
            x.arm.ccrp = nil
            x.send("ccrp_arm")
            x.send("ccrp_confirm")
          else
            x.arm.ccrp = x.now
          end
        end }
    end
    return buttons
  end,
  draw = function(c, a, ctx, d)
    local b = ctx.st and ctx.st.bays
    local n = b and shown_bay(b, d) or 1
    local bay = b and b.list[n]
    header(c, a, (b and #b.list > 1 and bay) and ("BOMB BAY " .. bay.name .. " " .. n .. "/" .. #b.list) or "BOMB BAY", ctx)
    if no_data(c, a, ctx) then return end
    local st = ctx.st
    -- Weapon lines under the bay: rockets (second line), target, CCRP, nuke.
    local extra = {}
    local rk = st.rockets
    if rk then
      local tag = rk.kind == "battle_cannon" and "GUN " or (rk.kind == "armor_peeler" and "PLR " or "RKT ")
      local text = tag .. tostring(rk.state)
      if rk.state ~= "OFF" then
        text = text .. (rk.armed and " ARMED " or " ") .. tostring(rk.fired or 0) .. "/" .. tostring(rk.count or 0)
          .. "  EL " .. fmt(rk.elevation, 1) .. "  R " .. fmt(rk.range, 0)
      end
      extra[#extra + 1] = { text, rk.armed and colors.orange or colors.white }
    end
    if st.target then
      extra[#extra + 1] = { "TARGET " .. fmt(st.target.x, 0) .. " " .. fmt(st.target.z, 0)
        .. (st.target.y and (" Y " .. fmt(st.target.y, 0)) or ""), colors.cyan }
    end
    local cc = st.ccrp
    if cc and cc.state ~= "OFF" then
      extra[#extra + 1] = { "CCRP " .. cc.state .. (cc.nuke and " NUKE" or "") .. (cc.armed and " ARMED" or "")
        .. "  off " .. fmt(cc.err, 2) .. " blk", cc.state == "READY" and colors.lime or colors.orange }
    end
    if b and b.nuke and b.nuke.state ~= "OFF" then
      extra[#extra + 1] = { "NUKE " .. b.nuke.state .. " " .. tostring(b.nuke.key or ""), colors.red }
    end
    if not bay then
      local y = a.y + 2
      for _, l in ipairs(extra) do
        for _, part in ipairs(wrap(l[1], a.w)) do
          if y < a.y + a.h then
            c:write(a.x, y, part, l[2])
            y = y + 1
          end
        end
      end
      return
    end
    local next_set = {}
    for _, key in ipairs(bay.preview or {}) do next_set[key] = true end
    local function bg(sl)
      if not sl.present then return colors.red end
      if sl.used then return colors.gray end
      if sl.kind == "nuke" then return colors.orange end
      if next_set[sl.key] then return colors.yellow end
      return colors.lime
    end
    -- Grid cell of every slot: cx across (0 = port), cy along (0 = bow end).
    local minx, miny, maxcx, maxcy = math.huge, math.huge, 0, 0
    for _, sl in ipairs(bay.slots) do
      minx, miny = math.min(minx, sl.x), math.min(miny, sl.y)
    end
    local cells = {}
    for i, sl in ipairs(bay.slots) do
      local cx, cy = util.round(sl.x - minx), util.round(sl.y - miny)
      cells[i] = { cx = cx, cy = cy, sl = sl }
      maxcx, maxcy = math.max(maxcx, cx), math.max(maxcy, cy)
    end
    local ncols, nrows = maxcy + 1, maxcx + 1 -- horizontal grid: columns along the hull
    local y = a.y + 2
    local tx, tw = a.x, a.w -- where the text lines go
    local drawn = #bay.slots > 0
    local labelled = false -- slot numbers visible in the grid
    if drawn and a.w >= 2 + ncols then
      -- Bow on the left; starboard row on top.
      local cw = a.w >= 2 + 3 * ncols and 3 or 1
      c:write(a.x, y, "S", colors.white)
      if nrows > 1 then c:write(a.x, y + nrows - 1, "P", colors.white) end
      for _, cell in ipairs(cells) do
        local text = cw == 3 and (cell_text(cell.sl.key) .. " ") or " "
        c:write(a.x + 2 + cell.cy * cw, y + (maxcx - cell.cx), text:sub(1, cw), colors.black, bg(cell.sl))
      end
      y = y + nrows + 1
      labelled = cw == 3
    elseif drawn and a.h >= 3 + ncols then
      -- Narrow and tall: the bay stands upright, bow at the top, port on the
      -- left, the text beside it.
      local cw = a.w >= 3 * nrows + 12 and 3 or 1
      c:write(a.x, y, "P", colors.white)
      if nrows > 1 then c:write(a.x + (nrows - 1) * cw, y, "S", colors.white) end
      for _, cell in ipairs(cells) do
        local text = cw == 3 and cell_text(cell.sl.key) or " "
        c:write(a.x + cell.cx * cw, y + 1 + cell.cy, text, colors.black, bg(cell.sl))
      end
      tx = a.x + nrows * cw + 1
      tw = a.w - (tx - a.x)
      labelled = cw == 3
    end
    local doors
    if not bay.has_doors then
      doors = { "NO DOORS", colors.white }
    elseif not bay.door_present then
      doors = { "DOOR RELAY MISSING", colors.red }
    else
      doors = { bay.doors_open and ("DOORS OPEN " .. math.floor(bay.door_open_for or 0) .. "s") or "DOORS CLOSED",
        bay.doors_open and colors.orange or colors.white }
    end
    local preview = {}
    for i, key in ipairs(bay.preview or {}) do preview[i] = cell_text(key) end
    local lines = {
      { "LOADED " .. b.left .. "/" .. b.total .. "  SALVO " .. tostring(b.size), colors.white },
    }
    if rk then lines[#lines + 1] = table.remove(extra, 1) end
    lines[#lines + 1] = doors
    lines[#lines + 1] = { "NEXT DROP: " .. (bay.reason or "READY"), bay.reason and colors.red or colors.lime }
    if bay.has_nukes then
      lines[#lines + 1] = { "NUKES " .. bay.nukes_left, bay.nukes_left > 0 and colors.red or colors.gray }
    end
    for _, l in ipairs(extra) do lines[#lines + 1] = l end
    if not labelled then lines[#lines + 1] = { "Next: " .. table.concat(preview, ","), colors.yellow } end
    if ctx.reply then lines[#lines + 1] = { ctx.reply, colors.lightGray } end
    for _, l in ipairs(lines) do
      for _, part in ipairs(wrap(l[1], tw)) do
        if y < a.y + a.h then
          c:write(tx, y, part, l[2])
          y = y + 1
        end
      end
    end
  end,
}

------------------------------------------------------------------ CAL
M.CAL = {
  id = "CAL", title = "Hover, thrust and RCS calibration",
  osb = function(ctx)
    local armed = ctx.arm.recal and ctx.now - ctx.arm.recal < 3
    local rcs_armed = ctx.arm.rcs_reset and ctx.now - ctx.arm.rcs_reset < 3
    return {
      T1 = { label = armed and "CONF\nRECAL" or "RECAL", warn = armed, action = function(x)
        if armed then
          x.arm.recal = nil
          x.send("recal")
        else
          x.arm.recal = x.now
        end
      end },
      T2 = { label = rcs_armed and "CONF\nRESET" or "RCS\nRESET", warn = rcs_armed, action = function(x)
        if rcs_armed then
          x.arm.rcs_reset = nil
          x.send("rcs_reset")
        else
          x.arm.rcs_reset = x.now
        end
      end },
    }
  end,
  draw = function(c, a, ctx)
    header(c, a, "CALIBRATION", ctx)
    if no_data(c, a, ctx) then return end
    local st, s, al, sp = ctx.st, ctx.st.s, ctx.st.alt, ctx.st.spd
    local rows = {
      { "State", "State", (al.grounded and "ON GROUND" or "AIRBORNE") .. "  " .. al.phase },
      { "Samples", "Samples", fmt(al.samples, 0) },
      { "Hover RPM here", "Hover here", fmt(al.hover_now, 0) },
      { "Hover RPM @ tgt", "Hover @tgt", fmt(al.hover_tgt, 0) .. "  (Y " .. fmt(st.tgt.alt, 0) .. ")" },
      { "Air density", "Air dens", fmt(s.rho, 4) .. " / tgt " .. fmt(al.rho_tgt, 4) },
      { "Lift constant k", "Lift k", al.k and string.format("%.4g", al.k) or "---" },
      { "Alt integral", "Alt integ", fmt(al.integ, 2) .. " m/s2" },
      { "Ship mass", "Mass", fmt(s.mass, 0) .. " kg" },
      st.level and { "Lift scale", "Scale", string.format("BP %.2f BS %.2f SP %.2f SS %.2f",
        st.level.scale.lift_bow_port, st.level.scale.lift_bow_stbd, st.level.scale.lift_stern_port,
        st.level.scale.lift_stern_stbd) } or false,
      { "Thrust accel", "Thrust", fmt(sp.A, 2) .. " m/s2 at full" },
      { "Drag at 35", "Drag @35", fmt(sp.drag35, 2) .. " m/s2" },
      { "RCS yaw", "RCS yaw", fmt(st.hdg.yaw_b, 2) .. " deg/s2 at full" },
      { "RCS sideways", "RCS side", fmt(st.hdg.sway_auth, 2) .. " m/s2 at full" },
      { "Bow axis", "Bow axis", tostring(st.hdg.bow) .. (st.hdg.bow_learned and " (learned)"
        or (st.hdg.frame_ok and " (config, confirmed)" or " (config)")) },
    }
    for i = #rows, 1, -1 do
      if not rows[i] then table.remove(rows, i) end
    end
    local y = a.y + 2
    local last = a.y + a.h - (al.saturated and 2 or 1)
    -- Wide: label and value side by side. Narrow and tall: value under its
    -- label. Narrow and short: short labels, values cut at the edge.
    local wide = a.w >= 17 + 20
    local stacked = not wide and (last - y + 1) >= 2 * #rows
    for _, r in ipairs(rows) do
      if y > last then break end
      if wide then
        c:write(a.x, y, r[1], colors.lightGray)
        c:write(a.x + 17, y, r[3], colors.white)
      elseif stacked then
        c:write(a.x, y, r[1], colors.lightGray)
        y = y + 1
        c:write(a.x + 1, y, r[3], colors.white)
      else
        c:write(a.x, y, r[2], colors.lightGray)
        c:write(a.x + 11, y, r[3], colors.white)
      end
      y = y + 1
    end
    if al.saturated then c:write(a.x, a.y + a.h - 1, "ELEVATION AT RPM CAP", colors.red) end
  end,
}

------------------------------------------------------------------ SYS
M.SYS = {
  id = "SYS", title = "Status, alerts, RCS check, kill and debug",
  osb = function(ctx)
    local armed = ctx.arm.kill and ctx.now - ctx.arm.kill < 3
    local mode = ctx.st and ctx.st.mode
    local rcs_armed = ctx.arm.rcs and ctx.now - ctx.arm.rcs < 3
    local found = ctx.st and ctx.st.hdg and ctx.st.hdg.rcs_found
    local dbg_armed = ctx.arm.debug and ctx.now - ctx.arm.debug < 3
    return {
      L1 = { label = ctx.st and ctx.st.rcs_off and "RCS\nON" or "RCS\nOFF", warn = ctx.st and ctx.st.rcs_off,
        action = function(x) x.send(x.st and x.st.rcs_off and "rcs_on" or "rcs_off") end },
      T1 = { label = "STBY", lit = mode == "STBY", action = function(x) x.send("mode", "STBY") end },
      -- The check pulls one corner at a time (the ship strafes and turns a
      -- little), so it needs a second press too.
      T2 = { label = rcs_armed and "CONF\nCHECK" or "RCS\nCHECK", warn = rcs_armed,
        lit = ctx.st and ctx.st.hdg and ctx.st.hdg.rcs_checking,
        action = function(x)
          if rcs_armed then
            x.arm.rcs = nil
            x.send("rcs_check")
          else
            x.arm.rcs = x.now
          end
        end },
      T4 = { label = "RCS\nAPPLY", lit = found, action = function(x) x.send("rcs_apply") end },
      -- DEBUG drops the elevation to debug RPM too, so it needs a second press.
      T3 = { label = dbg_armed and "CONF\nDEBUG" or "DEBUG", lit = mode == "DEBUG", warn = dbg_armed,
        action = function(x)
          if dbg_armed then
            x.arm.debug = nil
            x.send("mode", "DEBUG")
          else
            x.arm.debug = x.now
          end
        end },
      T5 = { label = armed and "CONF\nKILL" or "KILL", warn = true, action = function(x)
        if armed then
          x.arm.kill = nil
          x.send("mode", "KILL")
        else
          x.arm.kill = x.now
        end
      end },
    }
  end,
  draw = function(c, a, ctx)
    header(c, a, "SYSTEM", ctx)
    local y = a.y + 2
    local function line(text, color)
      for _, part in ipairs(wrap(text, a.w)) do
        if y < a.y + a.h then
          c:write(a.x, y, part, color)
          y = y + 1
        end
      end
    end
    local st = ctx.st
    if st then
      local who = (ctx.flight_id == nil or ctx.flight_id == "local") and "Flight loop "
        or ("Flight #" .. tostring(ctx.flight_id) .. " ")
      line(who .. tostring(st.slug or "") .. "  " .. fmt(ctx.age, 1) .. " s",
        ctx.age > 3 and colors.red or colors.lime)
      if st.draft then
        line("SHIP PROFILE IS A DRAFT: run fleet.py adopt " .. tostring(st.ship_name), colors.orange)
      end
    else
      line(ctx.flight_id == "local" and "No flight data" or "No flight computer heard", colors.red)
    end
    for _, e in ipairs(ctx.local_errors or {}) do line("CMD ERROR " .. e, colors.red) end
    for _, w in ipairs(ctx.local_warnings or {}) do line("CMD " .. w, colors.orange) end
    if st then
      for _, e in ipairs(st.errors or {}) do line("FLT ERROR " .. e, colors.red) end
      for _, al in ipairs(st.alerts or {}) do line(al, colors.red) end
      for _, w in ipairs(st.warnings or {}) do line(w, colors.orange) end
      if st.msg then line("Last: " .. st.msg, colors.lightGray) end
      local ev = st.events or {}
      for i = #ev, 1, -1 do line(ev[i], colors.gray) end
    end
  end,
}

------------------------------------------------------------------ UFC
local KEYS = { { "7", "8", "9" }, { "4", "5", "6" }, { "1", "2", "3" }, { "-", "0", "." } }

local function key_grid(a)
  local top = a.y + 3
  local rows, cols = #KEYS, 3
  local kh = math.max(1, math.floor((a.y + a.h - top) / rows) - 1)
  local kw = math.max(3, math.floor(a.w / cols) - 1)
  return top, kw, kh
end

M.UFC = {
  id = "UFC", title = "Keypad: type a value, then set it",
  osb = function(ctx)
    local function set(c)
      return function(x)
        local v = tonumber(x.ufc.text)
        if v then
          x.send(c, v)
          x.ufc.text = ""
        else
          x.reply = "keypad: enter a number first"
        end
      end
    end
    return {
      L1 = { label = "ALT\nSET", action = set("alt") },
      L2 = { label = "BRG\nSET", action = set("brg") },
      L3 = { label = "SPD\nSET", action = set("spd") },
      R1 = { label = "CLR", action = function(x) x.ufc.text = "" end },
      R2 = { label = "BKSP", action = function(x) x.ufc.text = x.ufc.text:sub(1, -2) end },
      -- Held attitude (ships with it switched on).
      L4 = ctx.st and ctx.st.att and ctx.st.att.on and { label = "PIT\nSET", action = set("pitch") } or nil,
      R3 = ctx.st and ctx.st.att and ctx.st.att.on and { label = "ROL\nSET", action = set("roll") } or nil,
    }
  end,
  draw = function(c, a, ctx)
    header(c, a, "KEYPAD", ctx)
    c:fill(a.x, a.y + 1, a.w, 1, colors.gray)
    c:write(a.x + 1, a.y + 1, "> " .. ctx.ufc.text .. "_", colors.white, colors.gray)
    local top, kw, kh = key_grid(a)
    for r, row in ipairs(KEYS) do
      for col, k in ipairs(row) do
        local x = a.x + (col - 1) * (kw + 1)
        local y = top + (r - 1) * (kh + 1)
        if y + kh - 1 < a.y + a.h then
          c:fill(x, y, kw, kh, colors.gray)
          c:center(x, y + math.floor((kh - 1) / 2), kw, k, colors.white, colors.gray)
        end
      end
    end
    if ctx.reply then c:write(a.x, a.y + 2, ctx.reply, colors.lightGray) end
  end,
  touch = function(ctx, x, y, a)
    local top, kw, kh = key_grid(a)
    local gx = x - 1
    local gy = (a.y + y - 1) - top
    if gy < 0 then return end
    local col = math.floor(gx / (kw + 1)) + 1
    local r = math.floor(gy / (kh + 1)) + 1
    local k = KEYS[r] and KEYS[r][col]
    if not k then return end
    if #ctx.ufc.text < 8 then ctx.ufc.text = ctx.ufc.text .. k end
  end,
}

-- The pages this ship has: BOMB only with a bomb bay or rocket pods.
function M.list(cfg)
  local list = { M.PFD, M.AP, M.HSI, M.NAV, M.DOCK, M.ENG }
  if #cfg.bays > 0 or #(cfg.pods or {}) > 0 then list[#list + 1] = M.BOMB end
  for _, p in ipairs({ M.CAL, M.SYS, M.UFC }) do list[#list + 1] = p end
  return list
end

return M
