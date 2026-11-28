-- Autopilot 2.0 entry point. Runs at boot; the role comes from ap2/config.lua
-- or from the first argument: startup flight | startup command | startup both
package.path = "/?.lua;/?/init.lua;" .. package.path

local cfg = require("ap2.config")
local role = (...) or cfg.role
local link_mod = require("ap2.link")
local guard = require("ap2.guard")

-- Each task restarts 1 s after an error (logged to cfg.crash_file) instead of
-- ending the program; Ctrl+T still stops it.
local function flight(link, terminal)
  return guard.forever("flight", function()
    require("ap2.flight").run(cfg, { link = link, role = role, terminal = terminal })
  end, cfg.crash_file)
end
local function command(link)
  return guard.forever("command", function()
    require("ap2.command").run(cfg, { link = link, role = role, terminal = true })
  end, cfg.crash_file)
end

if role == "flight" then
  flight(link_mod.new(cfg, { loopback = false }), true)()
elseif role == "command" then
  command(link_mod.new(cfg, { loopback = false }))()
elseif role == "both" then
  local link = link_mod.new(cfg, { loopback = true })
  parallel.waitForAny(flight(link, false), command(link))
else
  printError("Unknown role '" .. tostring(role) .. "'. Use flight, command or both.")
end
