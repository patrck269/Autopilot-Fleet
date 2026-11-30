-- The configuration of a test hull (tests/ships/<name>.lua, default the
-- bomber) as its flight computer builds it, with role "both".
-- Usage: local CFG = dofile("tests/cfg.lua")("bomber")
return function(name)
  return require("ap.config").build(dofile("tests/ships/" .. (name or "bomber") .. ".lua"), "both")
end
