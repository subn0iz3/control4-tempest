-- Tests for WeatherFlow cloud URL builders and response parsing.
--
-- Run from the driver root:
--   ./test/run_test.sh test_wf_cloud.lua

local T = require("testlib")

require("c4_shim")
require("c4_json")()
local fixture = require("wf_fixture")
local Cloud = require("weatherflow.cloud")

T.section("parseStations")
do
  local map, err = Cloud.parseStations(fixture("cloud/stations"))
  T.truthy("parsed", map, err)
  T.eq("ST-00000512 maps to station and device", map["ST-00000512"], { stationId = 100001, deviceId = 200002 })
  T.eq("HB-00013030 is mapped too", map["HB-00013030"], { stationId = 100001, deviceId = 200001 })
  local n = 0
  for _ in pairs(map) do
    n = n + 1
  end
  T.eq("device without serial skipped", n, 2)
  local alt = Cloud.parseStations('{"locations":[{"station_id":7,"devices":[{"device_id":9,"serial_number":"ST-1"}]}]}')
  T.eq("locations key also accepted", alt and alt["ST-1"], { stationId = 7, deviceId = 9 })
  local bad, berr = Cloud.parseStations("nope")
  T.eq("bad text gives nil", bad, nil)
  T.truthy("and an error", berr)
end

T.section("parseForecast")
do
  local fc, err = Cloud.parseForecast(fixture("cloud/forecast"))
  T.truthy("parsed", fc, err)
  T.eq("10 daily", #fc.daily, 10)
  T.eq("72 hourly", #fc.hourly, 72)
  T.eq("station pressure used", fc.hourly[1].pressure, 1023.7)
  T.eq("sea pressure", fc.hourly[1].seaPressure, 1025.6)
  T.eq("hourly temp", fc.hourly[1].temp, 2.0)
  T.eq("hourly wind dir", fc.hourly[1].windDir, 170)
  T.eq("rain mm", fc.hourly[31].rain, 1.5)
  T.eq("daily high", fc.daily[1].high, 12.0)
  T.eq("daily dayStart", fc.daily[1].dayStart, 1700000000)
  T.eq("daily rainType", fc.daily[1].rainType, "rain")
  T.eq("daily sunset", fc.daily[1].sunset, 1700061200)
end

T.section("fullForecast")
do
  local fc = Cloud.parseForecast(fixture("cloud/forecast"))
  local full = Cloud.fullForecast(fc, fc.hourly[3].time)
  T.eq("48 hours", #full.hours, 48)
  T.eq("current hour stays", full.hours[1].time, fc.hourly[2].time)
  T.eq("10 days", #full.days, 10)
end

T.section("parseForecast in Imperial units gives SI back")
do
  local body = '{"forecast":{"daily":[{"air_temp_high":58.0,"air_temp_low":33.0}],'
    .. '"hourly":[{"air_temperature":55.0,"feels_like":50.0,"wind_avg":5.0,"wind_gust":8.0,'
    .. '"station_pressure":1024.4,"precip":0.3}]}}'
  local fc = Cloud.parseForecast(body, "Imperial")
  local function near(a, b)
    return type(a) == "number" and math.abs(a - b) < 1e-9
  end
  T.check("hourly temp in C", near(fc.hourly[1].temp, (55 - 32) * 5 / 9), fc.hourly[1].temp)
  T.check("hourly feels in C", near(fc.hourly[1].feels, (50 - 32) * 5 / 9), fc.hourly[1].feels)
  T.check("wind avg in m/s", near(fc.hourly[1].windAvg, 5 * 0.44704), fc.hourly[1].windAvg)
  T.check("wind gust in m/s", near(fc.hourly[1].windGust, 8 * 0.44704), fc.hourly[1].windGust)
  T.eq("pressure stays mb", fc.hourly[1].pressure, 1024.4)
  T.eq("rain stays mm", fc.hourly[1].rain, 0.3)
  T.check("daily high in C", near(fc.daily[1].high, (58 - 32) * 5 / 9), fc.daily[1].high)
  T.check("daily low in C", near(fc.daily[1].low, (33 - 32) * 5 / 9), fc.daily[1].low)
  local Units = require("weatherflow.units")
  T.eq("58 F survives the trip back", Units.convert(fc.daily[1].high, "temp", "Imperial"), 58)
  T.eq("33 F survives the trip back", Units.convert(fc.daily[1].low, "temp", "Imperial"), 33)
  T.eq("5 mph survives the trip back", Units.convert(fc.hourly[1].windAvg, "speed", "Imperial"), 5)
  T.eq("8 mph survives the trip back", Units.convert(fc.hourly[1].windGust, "speed", "Imperial"), 8)
  local metric = Cloud.parseForecast(body, "Metric")
  T.eq("Metric is taken as is", metric.hourly[1].temp, 55.0)
end

T.section("parseNearcastRows")
do
  local rows, atype, err = Cloud.parseNearcastRows(fixture("cloud/obs_device"))
  T.truthy("parsed", rows, err)
  T.eq("20 rows", #rows, 20)
  local sum = 0
  for _, r in ipairs(rows) do
    sum = sum + r.mm
  end
  T.check("sums 3.603 mm (3.602706) over 20 rows", math.abs(sum - 3.602706) < 1e-6)
  T.eq("first epoch", rows[1].epoch, 1700000000)
  T.eq("analysis type of last row", atype, 1)

  local text = '{"obs":[[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0.5,0,1],'
    .. "[2,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,null,0,1]]}"
  local r2 = Cloud.parseNearcastRows(text)
  T.eq("nearcast rows skip null rain", #r2, 1)
  T.eq("and keep the valid one", r2[1], { epoch = 1, mm = 0.5 })
end

T.section("classify")
do
  T.eq("200", Cloud.classify(200), "ok")
  T.eq("401", Cloud.classify(401), "auth")
  T.eq("403", Cloud.classify(403), "auth")
  T.eq("429", Cloud.classify(429), "rate")
  T.eq("500", Cloud.classify(500), "retry")
  T.eq("0", Cloud.classify(0), "retry")
  T.eq("nil", Cloud.classify(nil), "retry")
end

T.section("urls carry no token")
do
  T.eq("base", Cloud.BASE, "https://swd.weatherflow.com/swd/rest")
  T.eq("stations", Cloud.stationsUrl(), "https://swd.weatherflow.com/swd/rest/stations")
  T.eq(
    "forecast with no units given is all SI",
    Cloud.forecastUrl(100001),
    "https://swd.weatherflow.com/swd/rest/better_forecast?station_id=100001"
      .. "&units_temp=c&units_wind=mps&units_pressure=mb&units_precip=mm&units_distance=km"
  )
  T.eq(
    "forecast for an Imperial station: temperature and wind in its units, pressure and rain stay SI",
    Cloud.forecastUrl(100001, "Imperial"),
    "https://swd.weatherflow.com/swd/rest/better_forecast?station_id=100001"
      .. "&units_temp=f&units_wind=mph&units_pressure=mb&units_precip=mm&units_distance=km"
  )
  T.eq(
    "forecast for a Metric station",
    Cloud.forecastUrl(100001, "Metric"),
    "https://swd.weatherflow.com/swd/rest/better_forecast?station_id=100001"
      .. "&units_temp=c&units_wind=mps&units_pressure=mb&units_precip=mm&units_distance=km"
  )
  T.eq(
    "device obs",
    Cloud.deviceObsUrl(200002, 1000, 2000),
    "https://swd.weatherflow.com/swd/rest/observations/device/200002?time_start=1000&time_end=2000"
  )
end

T.section("auth header")
do
  T.eq("bearer", Cloud.authHeaders("TESTTOKEN"), { Authorization = "Bearer TESTTOKEN" })
end

T.finish()
