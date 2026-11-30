-- Flight recorder: 'rec on' writes one CSV row every rec.every control
-- steps to rec_file (overwritten), for analysis on the host with
-- tools/rec_analyze.py. It stops itself before the disk fills.
local layout = require("ap.layout")

local M = {}
M.__index = M

-- CSV column name of each actuator.
local COLUMN = {
  lift = "lift", lift_bow_port = "lbp", lift_bow_stbd = "lbs", lift_stern_port = "lsp", lift_stern_stbd = "lss",
  bow_port = "rbp", bow_stbd = "rbs", stern_port = "rsp", stern_stbd = "rss",
  thrust = "thr", thrust_port = "pp", thrust_stbd = "ps",
}

-- Header for this ship's layout: the RPM on every actuator in layout order
-- (lbp,lbs,lsp,lss or lift, rbp,rbs,rsp,rss, pp,ps or thr), then after the
-- learned values the RPM the autopilot asked of the RCS and thrust
-- (d_<column>; the actuators get it paced and slew-limited).
function M.header(lay)
  local cols = { "t,mode,x,y,z,vx,vy,vz,hdg,pitch,roll,yaw_rate,tgt_alt,tgt_brg,spd_tgt,v_ref,"
    .. "alt_phase,hdg_active,sway_active,nav_phase" }
  for _, id in ipairs(lay.order) do cols[#cols + 1] = COLUMN[id] end
  cols[#cols + 1] = "rho,yaw_b,hdg_int,hdg_rcmd,spd_phase"
  for _, id in ipairs(M.desired(lay)) do cols[#cols + 1] = "d_" .. COLUMN[id] end
  return table.concat(cols, ",")
end

-- Ids whose desired RPM is recorded: RCS, then thrust.
function M.desired(lay)
  local ids = {}
  for _, id in ipairs(lay.groups.rcs) do ids[#ids + 1] = id end
  for _, id in ipairs(lay.groups.thrust) do ids[#ids + 1] = id end
  return ids
end

function M.new(cfg)
  local lay = layout.of(cfg)
  return setmetatable({ cfg = cfg, lay = lay, desired = M.desired(lay), h = nil, rows = 0, full = false, n = 0 }, M)
end

-- Start a new recording. Returns ok, message.
function M:start()
  if self.h then self.h.close() end
  local h = fs.open(self.cfg.rec_file, "w")
  if not h then
    self.h = nil
    return false, "cannot open " .. self.cfg.rec_file
  end
  h.writeLine(M.header(self.lay))
  self.h, self.rows, self.full, self.n = h, 0, false, 0
  return true, "recording to " .. self.cfg.rec_file
end

function M:stop()
  if self.h then
    self.h.flush()
    self.h.close()
    self.h = nil
  end
end

local function num(fmt, v)
  if type(v) ~= "number" or v ~= v then return "" end
  return string.format(fmt, v)
end

local function flag(v)
  if v == nil then return "" end
  return v and "1" or "0"
end

-- One control step: write a row every rec.every steps while recording.
function M:sample(now, s, ap, bank)
  if not self.h then return end
  self.n = self.n + 1
  if self.n % self.cfg.rec.every ~= 0 then return end
  local row = {
    num("%.2f", now), ap.mode,
    num("%.3f", s.x), num("%.3f", s.y), num("%.3f", s.z),
    num("%.3f", s.vx), num("%.3f", s.vy), num("%.3f", s.vz),
    num("%.2f", s.hdg), num("%.2f", s.pitch), num("%.2f", s.roll), num("%.2f", s.yaw_rate),
    num("%.2f", ap.tgt.alt), num("%.2f", ap.tgt.brg), num("%.2f", ap.spd.target), num("%.2f", ap.spd.v_ref),
    ap.alt.phase or "", flag(ap.hdg.active), flag(ap.hdg.sway_active), ap.nav.phase or "",
  }
  for _, id in ipairs(self.lay.order) do row[#row + 1] = num("%.0f", bank:applied(id)) end
  -- Air density, the learned turning strength (deg/s^2 at full RCS, sea
  -- level), the heading loop's integral and yaw-rate command, speed phase.
  row[#row + 1] = num("%.4f", s.rho)
  row[#row + 1] = num("%.2f", ap.hdg:authority())
  row[#row + 1] = num("%.3f", ap.hdg.integ)
  row[#row + 1] = num("%.2f", ap.hdg.r_cmd)
  row[#row + 1] = ap.spd.phase or ""
  for _, id in ipairs(self.desired) do row[#row + 1] = num("%.0f", bank.ch[id].desired) end
  self.h.writeLine(table.concat(row, ","))
  self.rows = self.rows + 1
  if self.rows % 10 == 0 then self.h.flush() end
  if self.rows % 50 == 0 and fs.getFreeSpace("/") < self.cfg.rec.min_free then
    self:stop()
    self.full = true
  end
end

return M
