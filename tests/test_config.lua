-- Ship profile validation (ap/config.lua): each malformed profile is refused
-- with its own message, and a computer with no role is told to install.
-- Run from the repo root: lua tests/test_config.lua
package.path = "./?.lua;" .. package.path
local config = require("ap.config")

-- A fresh copy of the test bomber's profile for each case (util.copy is
-- shallow: the actuator entries would be shared).
local function bomber() return dofile("tests/ships/bomber.lua") end

local failures = 0
local function check(cond, label, detail)
  if cond then
    print("  ok    " .. label)
  else
    failures = failures + 1
    print("  FAIL  " .. label .. (detail and ("  (" .. detail .. ")") or ""))
  end
end

-- build(p, role) on the bomber changed by edit: refused with want.
local function refused(label, edit, want, role)
  local p = bomber()
  edit(p)
  local ok, err = pcall(config.build, p, role)
  check(ok == false and err == want, label, ok and "accepted" or tostring(err))
end

print("C1. Malformed profiles")
do
  local ok, err = pcall(config.build, bomber(), "both")
  check(ok, "the test bomber itself is accepted", tostring(err))
  refused("a lift corner missing", function(p) p.actuators.lift_bow_port = nil end,
    "ship profile: lift needs 1 or 4 actuators", "both")
  refused("a pusher missing", function(p) p.actuators.thrust_stbd = nil end,
    "ship profile: thrust needs 1 or 2 actuators", "both")
  refused("an RCS corner missing", function(p) p.actuators.bow_port = nil end,
    "ship profile: rcs needs bow_port, bow_stbd, stern_port, stern_stbd", "both")
  refused("lift caps differ", function(p) p.actuators.lift_bow_port.cap = p.actuators.lift_bow_port.cap + 1 end,
    "ship profile: lift caps differ", "both")
  refused("rsc driver with four lift corners", function(p) p.driver = "rsc" end,
    "ship profile: driver rsc supports one lift controller", "both")
  refused("an unknown actuator", function(p) p.actuators.foo = { name = "x", cap = 1 } end,
    "ship profile: unknown actuator foo", "both")
  refused("an anchor without a relay name", function(p) p.anchor = { relay = 93 } end,
    "anchor needs relay (and on_signal true or false)", "both")
  refused("the anchor on the flare relay", function(p) p.anchor = { relay = p.flares[1] } end,
    "bomb relay " .. bomber().flares[1] .. " is listed twice", "both")
end

print("C2. No role for this computer")
do
  -- Desktop Lua has no os.getComputerID and no /ap_role: nothing names a role.
  refused("no role, not lenient", function() end,
    "this computer has no role in ship " .. bomber().name .. ": run install.lua", nil)
end

print(failures == 0 and "ALL CONFIG CHECKS PASSED" or (failures .. " CONFIG CHECK(S) FAILED"))
os.exit(failures == 0 and 0 or 1)
