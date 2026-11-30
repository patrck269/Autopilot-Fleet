-- Autopilot 4.0 installer. In game:
--   wget run https://raw.githubusercontent.com/patrck269/Autopilot-Fleet/master/install.lua [commit]
-- Installs the latest commit (or the one given), pinned by SHA so every file
-- comes from the same revision, and reboots.
local REPO = "patrck269/Autopilot-Fleet"
local FILES = {
  "startup.lua",
  "ap/actuators.lua",
  "ap/altitude.lua",
  "ap/autopilot.lua",
  "ap/bombbay.lua",
  "ap/bombs.lua",
  "ap/canvas.lua",
  "ap/checks.lua",
  "ap/cmdline.lua",
  "ap/command.lua",
  "ap/config.lua",
  "ap/flight.lua",
  "ap/guard.lua",
  "ap/heading.lua",
  "ap/level.lua",
  "ap/link.lua",
  "ap/mfd.lua",
  "ap/motion.lua",
  "ap/nav.lua",
  "ap/pages.lua",
  "ap/rcscheck.lua",
  "ap/recorder.lua",
  "ap/rls.lua",
  "ap/speed.lua",
  "ap/station.lua",
  "ap/store.lua",
  "ap/telemetry.lua",
  "ap/util.lua",
}

local commit = ...

if not http then
  printError("HTTP is disabled in the ComputerCraft server config.")
  return
end

local function get(url)
  local h, err = http.get(url, nil, true)
  if not h then return nil, err end
  local body = h.readAll()
  h.close()
  return body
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
backup("/ap/config.lua")

for _, file in ipairs(FILES) do
  local path = "/" .. file
  fs.makeDir(fs.getDir(path))
  local h = fs.open(path, "wb")
  h.write(got[file])
  h.close()
end
local v = fs.open("/ap/VERSION", "w")
v.write(commit .. "\n")
v.close()

print("Autopilot 4.0 " .. commit:sub(1, 7) .. " installed.")
print("Peripheral names are in ap/config.lua.")
print("Rebooting in 3 seconds...")
sleep(3)
os.reboot()
