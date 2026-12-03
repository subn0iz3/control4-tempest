-- Tests for unit conversion and derived weather values.
--   ./test/run_test.sh test_wf_units.lua

local T = require("testlib")

local Units = require("weatherflow.units")
local Derived = require("weatherflow.derived")

local function near(a, b, tol)
  return a ~= nil and math.abs(a - b) < tol
end

T.section("Units.convert")
T.eq("temp F", Units.convert(22.37, "temp", "Imperial"), 72.3)
T.eq("temp C", Units.convert(22.37, "temp", "Metric"), 22.4)
T.eq("pressure inHg", Units.convert(1017.57, "pressure", "Imperial"), 30.05)
T.eq("pressure mb", Units.convert(1017.57, "pressure", "Metric"), 1017.6)
T.eq("speed mph", Units.convert(10, "speed", "Imperial"), 22.4)
T.eq("speed m/s", Units.convert(10, "speed", "Metric"), 10)
T.eq("rain in", Units.convert(25.4, "rain", "Imperial"), 1.0)
T.eq("rainRate in/h", Units.convert(25.4, "rainRate", "Imperial"), 1.0)
T.eq("distance mi", Units.convert(10, "distance", "Imperial"), 6.2)
T.eq("distance km", Units.convert(10, "distance", "Metric"), 10)
T.eq("negative rounds toward zero", Units.convert(-0.04, "temp", "Metric"), 0)
T.eq("negative rounding", Units.convert(-0.06, "temp", "Metric"), -0.1)
T.eq("lux 0dp", Units.convert(1234.6, "lux", "Imperial"), 1235)
T.eq("humidity 1dp", Units.convert(55.55, "humidity", "Metric"), 55.6)
T.eq("percent 0dp, imperial", Units.convert(79.6, "percent", "Imperial"), 80)
T.eq("percent 0dp, metric", Units.convert(79.4, "percent", "Metric"), 79)
T.eq("volts 2dp", Units.convert(2.456, "volts", "Metric"), 2.46)
T.eq("nil in", Units.convert(nil, "temp", "Metric"), nil)

T.section("Derived")
T.truthy("dewPoint", near(Derived.dewPoint(20, 50), 9.26, 0.05))
T.eq("dewPoint nil", Derived.dewPoint(nil, 50), nil)
T.truthy("heatIndex", near(Derived.heatIndexF(90, 50), 94.6, 0.5))
T.eq("heatIndex low temp", Derived.heatIndexF(79, 90), nil)
T.eq("heatIndex low rh", Derived.heatIndexF(90, 39), nil)
T.truthy("windChill", near(Derived.windChillF(20, 10), 8.9, 0.2))
T.eq("windChill warm", Derived.windChillF(51, 20), nil)
T.eq("windChill calm", Derived.windChillF(20, 2), nil)
T.eq("feelsLike plain", Derived.feelsLike(22.37, 50, 1), 22.37)
T.eq("feelsLike nil", Derived.feelsLike(nil, 50, 1), nil)
T.truthy("feelsLike hot", Derived.feelsLike(32, 60, 1) > 32)
T.truthy("feelsLike cold", Derived.feelsLike(-5, 50, 5) < -5)
T.truthy("feelsLike nil rh", Derived.feelsLike(-5, nil, 5) < -5)
T.eq("feelsLike nil wind", Derived.feelsLike(-5, 50, nil), -5)
T.eq("N", Derived.cardinal(0), "N")
T.eq("NNE", Derived.cardinal(11.3), "NNE")
T.eq("SE", Derived.cardinal(144), "SE")
T.eq("359", Derived.cardinal(359), "N")
T.eq("nil", Derived.cardinal(nil), nil)

T.finish()
