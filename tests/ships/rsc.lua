-- Test hull: the Autopilot 2.0 ship (rotation speed controllers on one
-- engine, one elevation, one rear thrust, four RCS corners downstream of
-- the elevation). The emulator runs as computer 5.
return {
  name = "Test-RSC",
  computers = { [5] = "both" },
  preset = "rsc6",
  driver = "rsc",
  actuators = {
    thrust     = { name = "Create_RotationSpeedController_17", cap = 1500, sign = 1, label = "RSC17 REAR THR" },
    lift       = { name = "Create_RotationSpeedController_16", cap = 2750, sign = 1, label = "RSC16 ELEV" },
    bow_port   = { name = "Create_RotationSpeedController_13", cap = 2000, sign = 1, label = "RSC13 BOW PORT" },
    bow_stbd   = { name = "Create_RotationSpeedController_14", cap = 2000, sign = 1, label = "RSC14 BOW STBD" },
    stern_port = { name = "Create_RotationSpeedController_15", cap = 2000, sign = 1, label = "RSC15 STRN PORT" },
    stern_stbd = { name = "Create_RotationSpeedController_12", cap = 2000, sign = 1, label = "RSC12 STRN STBD" },
  },
  gauges = { speedometer = "Create_Speedometer_1", stressometer = "Create_Stressometer_2" },
  downstream = { lift = { "bow_port", "bow_stbd", "stern_port", "stern_stbd" } },
  monitors = { "monitor_4", "monitor_5", "monitor_6", "monitor_7" },
  monitor_min_blocks = nil,
  bays = {},
  damage = { reallocate = false },
  tuning = {},
}
