-- Autopilot 4.0 installer. In game:
--   wget run https://raw.githubusercontent.com/patrck269/Autopilot-Fleet/master/install.lua [ship] [commit]
-- Installs the latest commit (or the one given), pinned by SHA so every file
-- comes from the same revision, with the ship's profile from ships/<ship>.lua
-- as /ap_ship.lua, and reboots. A ship that is not in the fleet yet gets the
-- setup wizard (ap/setup.lua), which writes a draft profile.
local REPO = "patrck269/Autopilot-Fleet"
local SHIP_FILE = "/ap_ship.lua"
local ROLE_FILE = "/ap_role"
local FILES = {
  "startup.lua",
  "ap/alloc.lua",
  "ap/altitude.lua",
  "ap/anchor.lua",
  "ap/autopilot.lua",
  "ap/bank.lua",
  "ap/bombbay.lua",
  "ap/bombs.lua",
  "ap/canvas.lua",
  "ap/ccrp.lua",
  "ap/checks.lua",
  "ap/cmdline.lua",
  "ap/command.lua",
  "ap/config.lua",
  "ap/damage.lua",
  "ap/defaults.lua",
  "ap/drivers/motor.lua",
  "ap/drivers/rsc.lua",
  "ap/flares.lua",
  "ap/flight.lua",
  "ap/guard.lua",
  "ap/heading.lua",
  "ap/layout.lua",
  "ap/level.lua",
  "ap/link.lua",
  "ap/mfd.lua",
  "ap/migrate.lua",
  "ap/motion.lua",
  "ap/nav.lua",
  "ap/pages.lua",
  "ap/presets/motor10.lua",
  "ap/presets/rsc6.lua",
  "ap/rcscheck.lua",
  "ap/recorder.lua",
  "ap/rls.lua",
  "ap/rockets.lua",
  "ap/setup.lua",
  "ap/speed.lua",
  "ap/station.lua",
  "ap/store.lua",
  "ap/telemetry.lua",
  "ap/util.lua",
  "ap/weapons.lua",
}

local ship, commit = ...

if not http then
  printError("HTTP is disabled in the ComputerCraft server config.")
  return
end

-- body, or nil, error text, HTTP status code (when the server answered).
local function get(url)
  local h, err, failed = http.get(url, nil, true)
  if not h then
    local code = failed and failed.getResponseCode and failed.getResponseCode()
    if failed then failed.close() end
    return nil, err, code
  end
  local body = h.readAll()
  h.close()
  return body
end

-- Run a profile's text in an empty environment: the table, or nil.
local function profile_of(fn)
  if not fn then return nil end
  local ok, p = pcall(fn)
  if ok and type(p) == "table" then return p end
  return nil
end

local function local_profile()
  if not fs.exists(SHIP_FILE) then return nil end
  return profile_of(loadfile(SHIP_FILE, "t", {}))
end

local function valid_name(name)
  return type(name) == "string" and #name <= 24 and name:match("^[%w][%w_-]*$") ~= nil
end

local function ask(prompt, ok)
  while true do
    write(prompt)
    local answer = read()
    if ok(answer) then return answer end
  end
end

local here = local_profile()
if ship and not valid_name(ship) then
  printError("Ship names are letters, digits, '-' and '_', at most 24 characters.")
  return
end
if not ship and here and valid_name(here.name) then ship = here.name end
if not ship then
  ship = ask("Ship name: ", valid_name)
end

if not commit then
  write("Finding latest version... ")
  local body, err = get("https://api.github.com/repos/" .. REPO .. "/commits/master")
  local info = body and textutils.unserialiseJSON(body)
  commit = info and info.sha
  if not commit then
    print("failed")
    printError(tostring(err or "no commit in the GitHub reply"))
    return
  end
  print(commit:sub(1, 7))
end

-- Download everything before touching the disk, so a failed download leaves
-- the current install as it was.
local base = "https://raw.githubusercontent.com/" .. REPO .. "/" .. commit .. "/"
local got = {}
for i, file in ipairs(FILES) do
  write(string.format("[%2d/%d] %s ", i, #FILES, file))
  local body, err = get(base .. file)
  if not body then
    print("failed")
    printError(tostring(err))
    printError("Nothing was changed.")
    return
  end
  got[file] = body
  print("ok")
end

write("Ship " .. ship .. " ")
local fleet_text, err, code = get(base .. "ships/" .. ship .. ".lua")
if not fleet_text and code ~= 404 then
  print("failed")
  printError(tostring(err))
  printError("Nothing was changed.")
  return
end
print(fleet_text and "is in the fleet" or "is new")

-- Decide what happens to /ap_ship.lua (and /ap_role) and confirm it before
-- anything is written.
local ROLES = { flight = true, command = true, both = true }
local same = here ~= nil and here.name == ship
local profile_text, role, setup = nil, nil, false
if fleet_text then
  local fleet = profile_of(load(fleet_text, "=ships/" .. ship .. ".lua", "t", {}))
  if not fleet or type(fleet.computers) ~= "table" then
    printError("ships/" .. ship .. ".lua is not a valid ship profile.")
    printError("Nothing was changed.")
    return
  end
  local ids = {}
  for id in pairs(fleet.computers) do ids[#ids + 1] = tostring(id) end
  table.sort(ids, function(a, b) return (tonumber(a) or 0) < (tonumber(b) or 0) end)
  if not same then
    print("'" .. ship .. "' already exists in the fleet (computers " .. table.concat(ids, ", ") .. ").")
    print("Installing it here makes this computer part of that ship and uses its config.")
    write("Type the name again to confirm, or Enter to cancel: ")
    if read() ~= ship then
      print("Cancelled. Nothing was changed.")
      return
    end
  end
  -- A computer the fleet file does not list needs its role here.
  if fleet.computers[os.getComputerID()] == nil and (not same or not fs.exists(ROLE_FILE)) then
    role = ask("Role (flight/command/both): ", function(a) return ROLES[a] ~= nil end)
  end
  profile_text = fleet_text
elseif not same then
  -- A new ship on a computer that belongs to another one: the wizard would
  -- write over that ship's profile.
  if here ~= nil and here.name then
    print("This computer is part of ship '" .. tostring(here.name) .. "'.")
    print("Setting up '" .. ship .. "' here replaces that ship's profile on this computer.")
    write("Type the new name again to confirm, or Enter to cancel: ")
    if read() ~= ship then
      print("Cancelled. Nothing was changed.")
      return
    end
  end
  setup = true
end

local function backup(path)
  if fs.exists(path) then
    local old = fs.open(path, "rb")
    local text = old.readAll()
    old.close()
    if text ~= got[path:sub(2)] then
      if fs.exists(path .. ".bak") then fs.delete(path .. ".bak") end
      fs.copy(path, path .. ".bak")
      print("Kept the old " .. path:sub(2) .. " as " .. path:sub(2) .. ".bak")
    end
  end
end
backup("/startup.lua")

local function put(path, text)
  fs.makeDir(fs.getDir(path))
  local h = fs.open(path, "wb")
  h.write(text)
  h.close()
end
for _, file in ipairs(FILES) do put("/" .. file, got[file]) end
put("/ap/VERSION", commit .. "\n")
if profile_text then put(SHIP_FILE, profile_text) end
if role then put(ROLE_FILE, role .. "\n") end

print("Autopilot 4.0 " .. commit:sub(1, 7) .. " installed for " .. ship .. ".")
if setup then
  shell.run("/ap/setup.lua", ship)
  if not fs.exists(SHIP_FILE) or (local_profile() or {}).name ~= ship then
    printError("No ship profile was written. Run /ap/setup.lua " .. ship .. " again.")
    return
  end
elseif same and not fleet_text then
  print("Kept the local profile of " .. ship .. (here.draft and " (draft)." or "."))
end
print("Rebooting in 3 seconds...")
sleep(3)
os.reboot()
