-- Autopilot 4.0 entry point. Runs at boot. The ship comes from /ap_ship.lua;
-- this computer's role from the profile's computers list (else /ap_role),
-- or from the first argument: startup flight | startup command | startup both
package.path = "/?.lua;/?/init.lua;" .. package.path

-- Saves of Autopilot 3.0 / 2.0 are copied to the 4.0 names on first boot.
require("ap.migrate").run()

local cfg = require("ap.config")
local role = (...) or cfg.role
local link_mod = require("ap.link")
local guard = require("ap.guard")

-- Each task restarts 1 s after an error (logged to cfg.crash_file) instead of
-- ending the program; Ctrl+T still stops it.
local function flight(link, terminal)
  return guard.forever("flight", function()
    require("ap.flight").run(cfg, { link = link, role = role, terminal = terminal })
  end, cfg.crash_file)
end
local function command(link)
  return guard.forever("command", function()
    require("ap.command").run(cfg, { link = link, role = role, terminal = true })
  end, cfg.crash_file)
end

if role == "flight" then
  flight(link_mod.new(cfg, { loopback = false }), true)()
elseif role == "command" then
  command(link_mod.new(cfg, { loopback = false }))()
elseif role == "both" then
  local link = link_mod.new(cfg, { loopback = true })
  parallel.waitForAny(flight(link, false), command(link))
elseif role == nil then
  printError("this computer has no role in ship " .. tostring(cfg.ship)
    .. ": run install.lua, or start it as: startup flight | startup command | startup both")
else
  printError("Unknown role '" .. tostring(role) .. "'. Use flight, command or both.")
end
