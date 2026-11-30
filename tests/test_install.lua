-- The installer's FILES list must hold every module startup.lua or the
-- setup wizard can load (following require("ap.x") through all modules),
-- be exactly the repo's ap/ tree plus startup.lua (presets and drivers are
-- required by computed names), and never hold a ships/ profile (those are
-- fetched one at a time). Run from the repo root: lua tests/test_install.lua
local function read(path)
  local h = io.open(path, "rb")
  if not h then return nil end
  local text = h:read("a")
  h:close()
  return text
end

local listed = {}
local block = read("install.lua"):match("local FILES = (%b{})")
for file in block:gmatch('"([^"]+)"') do listed[file] = true end

local failures = 0
for file in pairs(listed) do
  if not read(file) then
    failures = failures + 1
    print("FAIL  install.lua lists " .. file .. ", which is not in the repo")
  end
end

local seen, queue = {}, { "startup.lua", "ap/setup.lua" }
while #queue > 0 do
  local file = table.remove(queue)
  if not seen[file] then
    seen[file] = true
    if not listed[file] then
      failures = failures + 1
      print("FAIL  " .. file .. " is loaded at run time but install.lua does not download it")
    end
    for mod in (read(file) or ""):gmatch('require%("(ap%.[%w_]+)"%)') do
      queue[#queue + 1] = mod:gsub("%.", "/") .. ".lua"
    end
  end
end

-- Exactly the files git knows under ap/ plus startup.lua (new files not yet
-- committed count too, so the check holds while they are being added).
local tracked = {}
local git = io.popen("git ls-files --cached --others --exclude-standard ap startup.lua")
for line in git:lines() do tracked[line] = true end
git:close()
if next(tracked) == nil then
  failures = failures + 1
  print("FAIL  git ls-files listed nothing (run from the repo root)")
end
for file in pairs(tracked) do
  if not listed[file] then
    failures = failures + 1
    print("FAIL  " .. file .. " is in the repo but install.lua does not download it")
  end
end
for file in pairs(listed) do
  if not tracked[file] then
    failures = failures + 1
    print("FAIL  install.lua lists " .. file .. ", which git does not have under ap/ or as startup.lua")
  end
  if file:sub(1, 6) == "ships/" then
    failures = failures + 1
    print("FAIL  install.lua lists " .. file .. ": ship profiles are fetched by name, not in FILES")
  end
end

print(failures == 0 and "INSTALL LIST OK" or (failures .. " INSTALL LIST PROBLEM(S)"))
os.exit(failures == 0 and 0 or 1)
