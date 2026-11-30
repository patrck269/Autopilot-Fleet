-- Bomb selection, interlocks and the bay wrapper. Run from the repo root:
--   lua tests/test_bombs.lua
package.path = "./?.lua;" .. package.path
local A = dofile("tests/assert.lua")
local bombs = require("ap.bombs")
local bombbay = require("ap.bombbay")
local CFG = dofile("tests/cfg.lua")("bomber")
local cfg = CFG.bombs
-- Bay MAIN alone (the test bomber also has a nuclear bay, tests/test_weapons.lua).
local IDX = bombs.index({ CFG.bays[1] })

local function R(id) return "redstone_relay_" .. id end
local function names(ids)
  local out = {}
  for i, id in ipairs(ids) do out[i] = R(id) end
  return table.concat(out, ",")
end

-- The bomber's bay: column x (0 port, 1 starboard), row y from the bow.
local expected_layout = {
  [14]={0,1}, [34]={0,21}, [13]={0,22}, [35]={0,23},
  [36]={1,23}, [58]={1,1},
}
local seen = {}
for id = 13, 58 do
  local slot = IDX.by_key[R(id)]
  A.eq(slot ~= nil, true, "layout id " .. id)
  local key = slot.x .. ":" .. slot.y
  A.eq(seen[key], nil, "unique layout " .. key)
  seen[key] = id
end
for id, cell in pairs(expected_layout) do
  A.eq(IDX.by_key[R(id)].x, cell[1], "layout col " .. id)
  A.eq(IDX.by_key[R(id)].y, cell[2], "layout row " .. id)
end
A.eq(#IDX.slots, 46, "46 slots")
A.eq(IDX.centre.x, 0.5, "balance centre x")
A.eq(IDX.centre.y, 12, "balance centre y")

local all = {}
for id = 13, 58 do all[#all + 1] = R(id) end
local function ids_text(keys) return table.concat(keys, ",") end
local selections = {
  [1]=names({25}), [3]=names({14,35,47}), [5]=names({19,25,31,36,58}),
  [10]=names({16,19,23,26,31,34,36,43,51,58}),
}
for size, expected in pairs(selections) do
  A.eq(ids_text(bombs.select(IDX, all, size)), expected, "full selection " .. size)
end
local remaining = { table.unpack(all) }
local singles = {}
for _ = 1, 6 do
  local pick = bombs.select(IDX, remaining, 1)[1]
  singles[#singles + 1] = pick
  for index, key in ipairs(remaining) do
    if key == pick then table.remove(remaining, index) break end
  end
end
A.eq(ids_text(singles), names({25,47,24,46,26,48}), "successive singles")
local none, reason = bombs.select(IDX, {R(13),R(14)}, 3)
A.eq(none, nil, "insufficient selection")
A.eq(reason, "only 2 left", "insufficient reason")

local function relay(id, log)
  return {
    setOutput = function(side, value)
      log[#log + 1] = { id=id, side=side, value=value }
    end,
  }
end
local log, relays = {}, {}
for id = 13, 59 do relays[R(id)] = relay(id, log) end
local b = bombs.new(IDX)
A.eq(bombs.check(b, 0, 250, IDX, relays, cfg), "doors closed", "closed check")
bombs.open_doors(b, 0, IDX, 1, relays)
for _, event in ipairs(log) do A.eq(event.value, false, "door open removes signal") end
A.eq(bombs.check(b, 0.999, 250, IDX, relays, cfg) ~= nil, true, "drop blocked before one second")
A.eq(bombs.check(b, 1, 250, IDX, relays, cfg), nil, "drop unlocked at one second")
A.eq(bombs.check(b, 3, 199.5, IDX, relays, cfg), "below 200 (Y 199)", "altitude check")
A.eq(bombs.check(b, 3, 200, IDX, relays, cfg), nil, "minimum altitude")

log = {}
for id = 13, 59 do relays[R(id)] = relay(id, log) end
b = bombs.new(IDX)
b.doors[1].open, b.doors[1].opened_at, b.last_drop_at = true, -3, 0
A.eq(bombs.check(b, 4, 250, IDX, relays, cfg), "wait 1s", "interval check")
A.eq(bombs.check(b, 5, 250, IDX, relays, cfg), nil, "interval elapsed")
b.last_drop_at = nil
local dropped = bombs.drop(b, 5, 250, IDX, relays, cfg)
A.eq(ids_text(dropped), names({25}), "drop selection")
A.eq(#log, 6, "six trigger sides")
for _, event in ipairs(log) do A.eq(event.value, true, "trigger on") end
bombs.update(b, 5.5, IDX, relays, cfg)
A.eq(b.pulse, nil, "pulse completed")
A.eq(b.doors[1].close_at, 15.5, "close scheduled")
A.eq(#log, 12, "six trigger sides off")
for index = 7, 12 do A.eq(log[index].value, false, "trigger off") end
bombs.update(b, 15.5, IDX, relays, cfg)
A.eq(b.doors[1].open, false, "doors auto-close")
for index = 13, 18 do A.eq(log[index].value, true, "auto-close applies signal") end

b = bombs.new(IDX)
b.doors[1].open, b.doors[1].opened_at = true, -3
bombs.drop(b, 0, 250, IDX, relays, cfg)
bombs.update(b, 0.5, IDX, relays, cfg)
bombs.drop(b, 6, 250, IDX, relays, cfg)
bombs.update(b, 6.5, IDX, relays, cfg)
A.eq(b.doors[1].close_at, 16.5, "second drop moves close")

-- ap.bombbay with a fake peripheral API and store. calls logs every relay
-- output and every save, in order. relays: relay name -> true (default: the
-- bomber's 13..59); missing: names left out.
local function bay_world(opts)
  opts = opts or {}
  local profile_cfg = opts.cfg or CFG
  local calls, files = {}, { [profile_cfg.bomb_file] = opts.file }
  local present = {}
  if opts.relays then
    for _, name in ipairs(opts.relays) do present[name] = true end
  else
    for id = 13, 59 do present[R(id)] = true end
  end
  for name in pairs(opts.missing or {}) do present[name] = nil end
  local devices = {}
  for name in pairs(present) do
    devices[name] = {
      setOutput = function(side, value)
        calls[#calls + 1] = { kind = "out", name = name, id = tonumber(name:match("(%d+)$")), side = side, value = value }
      end,
    }
  end
  local P = {
    isPresent = function(name) return devices[name] ~= nil end,
    hasType = function(name, t) return devices[name] ~= nil and t == "redstone_relay" end,
    getType = function(name) return devices[name] and "redstone_relay" or nil end,
    wrap = function(name) return devices[name] end,
  }
  local store = {
    load = function(path) return files[path] end,
    save = function(path, value)
      calls[#calls + 1] = { kind = "save", value = value }
      files[path] = value
      return true
    end,
  }
  local bay = bombbay.new(profile_cfg, P, store)
  bay:scan()
  return bay, calls, files
end

do
  local bay, calls = bay_world()
  bay:safe()
  for _, event in ipairs(calls) do
    A.eq(event.value, event.id == 59, "startup closes doors without firing bombs")
  end
  local before = #calls
  bay:command("doors", "open", { y = 250 }, 0)
  for i = before + 1, #calls do A.eq(calls[i].value, false, "manual open removes signal") end
  before = #calls
  bay:command("doors", "close", { y = 250 }, 4)
  for i = before + 1, #calls do A.eq(calls[i].value, true, "manual close applies signal") end
end

do
  local bay, calls, files = bay_world()
  A.eq(bay:command("doors", "open", { y = 250 }, 0), true, "bay doors open")
  local before = #calls
  local ok, text = bay:command("drop", nil, { y = 250 }, 1)
  A.eq(ok, true, "bay drop")
  A.eq(text, "dropped " .. R(25), "bay drop text")
  local saved_at, fired_at
  for i = before + 1, #calls do
    local c = calls[i]
    if c.kind == "save" and not saved_at then saved_at = i end
    if c.kind == "out" and c.value == true and c.id ~= 59 and not fired_at then fired_at = i end
  end
  A.eq(saved_at ~= nil and fired_at ~= nil and saved_at < fired_at, true, "salvo saved before any trigger fires")
  A.eq(files[CFG.bomb_file].used[1], R(25), "saved used list")
  local st = bay:status(3, 250)
  A.eq(st.left, 45, "one bomb gone")
  A.eq(st.list[1].slots[13].used, true, "used map")
end

do
  local bay = bay_world({ file = { used = { R(99) }, size = 3 } })
  A.eq(bay:status(0, 250).left, 46, "file with id 99 ignored")
  A.eq(bay:status(0, 250).size, 1, "its salvo size ignored too")
  local good = bay_world({ file = { used = { R(14), R(58) }, size = 5 } })
  A.eq(good:status(0, 250).left, 44, "valid file loaded")
  A.eq(good:status(0, 250).size, 5, "valid salvo size loaded")
end

do
  local bay = bay_world({ missing = { [R(59)] = true } })
  local ok, text = bay:command("doors", "open", { y = 250 }, 0)
  A.eq(ok, false, "doors refused without relay 59")
  A.eq(text, "doors relay missing", "doors refusal text")
  A.eq(bay:status(0, 250).reason, "doors relay missing", "drop reason without relay 59")
end

do
  local bay = bay_world()
  local ok, text = bay:command("salvo", 4, nil, 0)
  A.eq(ok, false, "salvo 4 rejected")
  A.eq(text, "salvo must be 1, 3, 5, 10 or all", "salvo rejection text")
  A.eq(bay:command("salvo", "all", nil, 0), true, "salvo all accepted")
  A.eq(bay:status(0, 250).size, "all", "salvo all set")
end

-- A config with the given bays (everything else the bomber's).
local function with_bays(bays)
  local c = {}
  for k, v in pairs(CFG) do c[k] = v end
  c.bays = bays
  return c
end

-- (a) Two bays: 3x2 with doors, 1x4 without. A salvo draws from both;
-- closing the first leaves the second droppable; the BOMB page draws.
do
  local slots_a, slots_b, all_relays = {}, {}, { "relay_door_a" }
  for row = 0, 2 do
    for col = 0, 1 do
      local name = "relay_a" .. (row * 2 + col + 1)
      slots_a[#slots_a + 1] = { relays = { name }, x = col, y = row }
      all_relays[#all_relays + 1] = name
    end
  end
  for row = 0, 3 do
    local name = "relay_b" .. (row + 1)
    slots_b[#slots_b + 1] = { relays = { name }, x = 4, y = 6 + row }
    all_relays[#all_relays + 1] = name
  end
  local two = with_bays({
    { name = "FWD", doors = { { relay = "relay_door_a", open_signal = true } }, slots = slots_a },
    { name = "AFT", doors = {}, slots = slots_b },
  })
  local bay = bay_world({ cfg = two, relays = all_relays })
  A.eq(bay:command("doors", { state = "open" }, { y = 250 }, 0), true, "every bay with doors opens")
  A.eq(bay:command("salvo", 3, nil, 0), true, "salvo 3")
  local ok, text = bay:command("drop", nil, { y = 250 }, 2)
  A.eq(ok, true, "two-bay drop: " .. tostring(text))
  local from = {}
  for key in text:gmatch("relay_(%a)%d+") do from[key] = true end
  A.eq(from.a and from.b, true, "the salvo draws from both bays: " .. text)
  bay:update(2.6)
  A.eq(bay:command("doors", { state = "close", bay = "fwd" }, { y = 250 }, 8), true, "close FWD by name, any case")
  A.eq(bay:command("salvo", 1, nil, 8), true, "salvo 1")
  ok, text = bay:command("drop", nil, { y = 250 }, 9)
  A.eq(ok, true, "AFT (no doors) still drops: " .. tostring(text))
  A.eq(text:find("relay_a", 1, true), nil, "nothing from the closed bay")
  A.eq(select(2, bay:command("drop", "middle", { y = 250 }, 20)), "no bay named middle", "unknown bay")
  -- The page draws both bays at 36x24 and 57x24.
  _G.colors = _G.colors or setmetatable({}, { __index = function() return 1 end })
  local pages = require("ap.pages")
  bay:update(20) -- the AFT drop at 9 s has ended
  local st = bay:status(20, 250)
  for _, size in ipairs({ { 36, 24 }, { 57, 24 } }) do
    for shown = 1, 2 do
      local canvas = { write = function() end, fill = function() end }
      local ctx = { st = { bays = st, s = { y = 250 }, mode = "HOVER" }, age = 0, now = 20, arm = {} }
      local d = { bay = shown }
      local ok_draw, err = pcall(pages.BOMB.draw, canvas, { x = 1, y = 1, w = size[1], h = size[2] }, ctx, d)
      A.eq(ok_draw, true, "BOMB page draws bay " .. shown .. " at " .. size[1] .. "x" .. size[2] .. ": " .. tostring(err))
      local buttons = pages.BOMB.osb(ctx, d)
      A.eq(buttons.R2 ~= nil, true, "BAY n/m button with two bays")
      -- DROP and RELOAD act on the bay shown, and DROP shows that bay's state.
      local name = shown == 1 and "FWD" or "AFT"
      local sent = {}
      local x = { now = 20, arm = ctx.arm, send = function(c, v) sent[#sent + 1] = { c, v } end }
      buttons.L2.action(x)
      A.eq(sent[1] and sent[1][1] .. " " .. tostring(sent[1][2]), "drop " .. name, "DROP on bay " .. name)
      A.eq(buttons.L2.warn, shown == 2, "DROP ready only on the open (doorless) bay " .. name)
      buttons.R1.action(x)
      buttons = pages.BOMB.osb(ctx, d)
      buttons.R1.action(x)
      A.eq(sent[2] and sent[2][1] .. " " .. tostring(sent[2][2]), "reload " .. name, "CONF RELOAD on bay " .. name)
      ctx.arm.reload = nil
      -- CCRP too: the precision drop from the bay shown.
      buttons.L4.action(x)
      local v = sent[3] and sent[3][2]
      A.eq(sent[3] and sent[3][1], "ccrp", "CCRP sends ccrp")
      A.eq(type(v) == "table" and v.bay, name, "CCRP on bay " .. name)
      A.eq(type(v) == "table" and v.nuke, false, "CCRP is not a nuke")
      A.eq(#st.list[shown].preview, 1, "bay " .. name .. " previews one bomb (salvo 1)")
      for _, key in ipairs(st.list[shown].preview) do
        A.eq(key:find(shown == 1 and "relay_a" or "relay_b", 1, true) ~= nil, true, "bay " .. name .. " preview " .. key)
      end
    end
  end
end

-- (b) A bay with two door relays of opposite open signals and a slot with
-- two relays: both switched in one call; one key saved for the slot.
-- (c) One of the slot's relays missing: unavailable; one door relay missing:
-- doors open refused.
do
  local twin = with_bays({ {
    name = "TWIN",
    doors = { { relay = "door_l", open_signal = false }, { relay = "door_r", open_signal = true } },
    slots = { { relays = { "trig_1a", "trig_1b" }, x = 0, y = 0 } },
  } })
  local relays = { "door_l", "door_r", "trig_1a", "trig_1b" }
  local bay, calls, files = bay_world({ cfg = twin, relays = relays })
  local before = #calls
  A.eq(bay:command("doors", "open", { y = 250 }, 0), true, "twin doors open")
  local got = {}
  for i = before + 1, #calls do got[calls[i].name] = got[calls[i].name] or {}; got[calls[i].name][calls[i].value] = true end
  A.eq(got.door_l and got.door_l[false] and not got.door_l[true], true, "door_l to its open signal (off)")
  A.eq(got.door_r and got.door_r[true] and not got.door_r[false], true, "door_r to its open signal (on)")
  before = #calls
  local ok, text = bay:command("drop", nil, { y = 250 }, 2)
  A.eq(ok, true, "twin drop: " .. tostring(text))
  local on = {}
  for i = before + 1, #calls do
    local c = calls[i]
    if c.kind == "out" and c.value then on[c.name] = (on[c.name] or 0) + 1 end
  end
  A.eq(on.trig_1a, 6, "first slot relay on, six sides, in the drop call")
  A.eq(on.trig_1b, 6, "second slot relay on, six sides, in the drop call")
  before = #calls
  bay:update(2 + CFG.bombs.bomb_pulse)
  local off = {}
  for i = before + 1, #calls do
    local c = calls[i]
    if c.kind == "out" and c.value == false then off[c.name] = (off[c.name] or 0) + 1 end
  end
  A.eq(off.trig_1a == 6 and off.trig_1b == 6, true, "both slot relays off after bomb_pulse")
  A.eq(#files[twin.bomb_file].used, 1, "one key saved for the slot")
  A.eq(files[twin.bomb_file].used[1], "trig_1a", "the slot key is its first relay")

  local half = bay_world({ cfg = twin, relays = relays, missing = { trig_1b = true } })
  local st = half:status(0, 250)
  A.eq(st.left, 0, "slot with a missing relay is unavailable")
  A.eq(st.list[1].slots[1].present, false, "and shown as not present")
  local nodoor = bay_world({ cfg = twin, relays = relays, missing = { door_r = true } })
  local okd, why = nodoor:command("doors", "open", { y = 250 }, 0)
  A.eq(okd, false, "doors open refused with one door relay missing")
  A.eq(why, "doors relay missing", "refusal text")
end

-- Profile errors.
do
  local function err(bays)
    local ok, e = pcall(bombs.index, bays)
    return not ok and e or nil
  end
  A.eq(err({ { name = "X", slots = { { relays = {}, x = 0, y = 0 } } } }), "bomb bay X: slot 1 needs relays, x and y", "slot needs relays")
  A.eq(err({ { name = "X", doors = { { relay = "d" } }, slots = {} } }), "bomb bay X: door 1 needs relay and open_signal", "door needs signal")
  A.eq(err({ { name = "X", doors = { { relay = "d", open_signal = true } }, slots = { { relays = { "d" }, x = 0, y = 0 } } } }),
    "bomb relay d is listed twice", "relay used twice")
end

print("ALL BOMB CHECKS PASSED")
