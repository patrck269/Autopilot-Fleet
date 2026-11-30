-- OG-Mothership: an Autopilot 2.0 ship (Create rotation speed controllers on
-- one engine: one elevation, one rear thrust, four RCS corners fed through
-- the elevation). Every monitor at least 2x2 blocks is an MFD.
return {
  name = "OG-Mothership",
  computers = { [6] = "both" },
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
  monitors = {},
  monitor_min_blocks = { 2, 2 },
  bays = {},
  damage = { reallocate = false },
  tuning = {},
}
