-- Original-Ship: Autopilot 2.0's first ship (Create rotation speed
-- controllers on one engine: one elevation, one rear thrust, four RCS
-- corners fed through the elevation, as is the rear thrust).
return {
  name = "Original-Ship",
  computers = { [3] = "both" },
  preset = "rsc6",
  driver = "rsc",
  actuators = {
    thrust     = { name = "Create_RotationSpeedController_10", cap = 1500, sign = 1,  label = "RSC10 REAR THR" },
    lift       = { name = "Create_RotationSpeedController_11", cap = 2750, sign = 1,  label = "RSC11 ELEV" },
    bow_port   = { name = "Create_RotationSpeedController_6",  cap = 2000, sign = -1, label = "RSC6 BOW PORT" },
    bow_stbd   = { name = "Create_RotationSpeedController_9",  cap = 2000, sign = -1, label = "RSC9 BOW STBD" },
    stern_port = { name = "Create_RotationSpeedController_8",  cap = 2000, sign = -1, label = "RSC8 STRN PORT" },
    stern_stbd = { name = "Create_RotationSpeedController_7",  cap = 2000, sign = -1, label = "RSC7 STRN STBD" },
  },
  gauges = { speedometer = "Create_Speedometer_0", stressometer = "Create_Stressometer_0" },
  downstream = { lift = { "bow_port", "bow_stbd", "stern_port", "stern_stbd", "thrust" } },
  monitors = {},
  monitor_min_blocks = nil,
  bays = {},
  damage = { reallocate = false },
  tuning = {},
}
