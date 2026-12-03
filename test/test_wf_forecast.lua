-- Tests for forecast slot computation.
--   ./test/run_test.sh test_wf_forecast.lua

local T = require("testlib")

require("c4_shim")
require("c4_json")()
local fixture = require("wf_fixture")
local Cloud = require("weatherflow.cloud")
local Forecast = require("weatherflow.forecast")

local function dateOf(epoch)
  return os.date("!%Y-%m-%d", epoch)
end

local fc = assert(Cloud.parseForecast(fixture("cloud/forecast")))

-- The fixture's 1.5 mm hours are hourly entries 31-34; find the date they fall on.
local rainDate = dateOf(fc.hourly[31].time)
for i = 31, 34 do
  T.eq(
    "fixture hour " .. i .. " is 1.5 mm on one date",
    { fc.hourly[i].rain, dateOf(fc.hourly[i].time) },
    { 1.5, rainDate }
  )
end
local function dayIndex(date)
  for i, d in ipairs(fc.daily) do
    if dateOf(d.dayStart) == date then
      return i
    end
  end
end
local rainDay = assert(dayIndex(rainDate), "no daily entry for the rain date")

T.section("next hour picks first entry at or after now")
do
  local now = fc.hourly[5].time
  local out = Forecast.compute(fc, now, dateOf)
  T.eq("exact match", out.NH_TEMP, fc.hourly[5].temp)
  T.eq("conditions", out.NH_CONDITIONS, fc.hourly[5].conditions)
  T.eq("wind avg", out.NH_WIND_AVG, fc.hourly[5].windAvg)
  T.eq("pressure", out.NH_PRESSURE, fc.hourly[5].pressure)
  local later = Forecast.compute(fc, now + 1, dateOf)
  T.eq("one second later moves on", later.NH_TEMP, fc.hourly[6].temp)
  T.eq("rain chance", later.NH_RAIN_CHANCE, fc.hourly[6].rainChance)
end

T.section("today and tomorrow match daily by date")
do
  local now = fc.daily[3].dayStart + 60
  local out = Forecast.compute(fc, now, dateOf)
  T.eq("today high", out.T_HIGH, fc.daily[3].high)
  T.eq("today low", out.T_LOW, fc.daily[3].low)
  T.eq("today rain chance", out.T_RAIN_CHANCE, fc.daily[3].rainChance)
  T.eq("today conditions", out.T_CONDITIONS, fc.daily[3].conditions)
  T.eq("today rain type", out.T_RAIN_TYPE, "Storm")
  T.eq("tomorrow high", out.M_HIGH, fc.daily[4].high)
  T.eq("tomorrow low", out.M_LOW, fc.daily[4].low)
  T.eq("tomorrow conditions", out.M_CONDITIONS, fc.daily[4].conditions)
end

T.section("expected rain sums the fixture's 1.5 mm hours")
do
  local function near(a, b)
    return a ~= nil and math.abs(a - b) < 1e-9
  end
  -- Sum of every hourly entry on a date at or after `from`, computed straight from the fixture.
  local function sumFrom(date, from)
    local sum = 0
    for _, h in ipairs(fc.hourly) do
      if dateOf(h.time) == date and h.time >= from then
        sum = sum + h.rain
      end
    end
    return sum
  end
  -- Tomorrow = whole date, including hours before now.
  local now = fc.daily[rainDay - 1].dayStart + 60
  local out = Forecast.compute(fc, now, dateOf)
  T.truthy("tomorrow sums every hour of the rain date", near(out.M_EXPECTED_RAIN, sumFrom(rainDate, 0)))
  T.truthy("and includes the 4 x 1.5 mm hours", out.M_EXPECTED_RAIN >= 6.0)
  -- Today = only hours from now on: start just before hour 31, then just after hour 34.
  out = Forecast.compute(fc, fc.hourly[31].time, dateOf)
  T.truthy("today counts hours from now", near(out.T_EXPECTED_RAIN, sumFrom(rainDate, fc.hourly[31].time)))
  local during = Forecast.compute(fc, fc.hourly[34].time + 1800, dateOf)
  T.truthy("the current hour still counts", near(out.T_EXPECTED_RAIN - during.T_EXPECTED_RAIN, 4.5))
  local after = Forecast.compute(fc, fc.hourly[34].time + 3600, dateOf)
  T.truthy("hours already past drop out", near(out.T_EXPECTED_RAIN - after.T_EXPECTED_RAIN, 6.0))
end

T.section("rain type None when chance is 0")
do
  local out = Forecast.compute(fc, fc.daily[1].dayStart + 60, dateOf)
  T.eq("day 1 has no chance", fc.daily[1].rainChance, 0)
  T.eq("None despite a rain type", out.T_RAIN_TYPE, "None")
  local synthetic = {
    daily = { { dayStart = 0, rainChance = 40, rainType = "snow" }, { dayStart = 86400, rainType = "rain" } },
    hourly = {},
  }
  local s = Forecast.compute(synthetic, 10, dateOf)
  T.eq("snow maps", s.T_RAIN_TYPE, "Snow")
  T.eq("missing chance is None", s.M_RAIN_TYPE, "None")
  synthetic.daily[1].rainType = "sleet"
  T.eq("sleet maps", Forecast.compute(synthetic, 10, dateOf).T_RAIN_TYPE, "Sleet")
  synthetic.daily[1].rainType = "hail"
  T.eq("unknown type is None", Forecast.compute(synthetic, 10, dateOf).T_RAIN_TYPE, "None")
end

T.section("midnight shifts today and tomorrow")
do
  -- dateOf is UTC, so the date rolls over at the next UTC midnight after day 1's start.
  local midnight = (math.floor(fc.daily[1].dayStart / 86400) + 1) * 86400
  local before = Forecast.compute(fc, midnight - 1, dateOf)
  local after = Forecast.compute(fc, midnight + 1, dateOf)
  T.eq("before: today is day 1", before.T_HIGH, fc.daily[1].high)
  T.eq("before: tomorrow is day 2", before.M_HIGH, fc.daily[2].high)
  T.eq("after: today is day 2", after.T_HIGH, fc.daily[2].high)
  T.eq("after: tomorrow is day 3", after.M_HIGH, fc.daily[3].high)
end

T.section("missing day gives nil slots")
do
  local out = Forecast.compute(fc, fc.daily[#fc.daily].dayStart + 60, dateOf)
  T.truthy("last day is today", out.T_HIGH ~= nil)
  T.eq("no tomorrow high", out.M_HIGH, nil)
  T.eq("no tomorrow rain type", out.M_RAIN_TYPE, nil)
  T.eq("no tomorrow expected rain", out.M_EXPECTED_RAIN, nil)
  local none = Forecast.compute(fc, fc.hourly[#fc.hourly].time + 10 * 86400, dateOf)
  T.eq("past the forecast: no next hour", none.NH_TEMP, nil)
  T.eq("past the forecast: no today", none.T_HIGH, nil)
  T.eq("empty forecast", next(Forecast.compute({ daily = {}, hourly = {} }, 0, dateOf)), nil)
end

T.section("tomorrow survives a 23-hour day")
do
  -- Simulated spring-forward: the zone's date function runs a calendar day ahead after
  -- 2023-11-15 12:00 UTC, so dateOf(now + 86400) from the evening skips 2023-11-16.
  local cut = 1700049600 -- 2023-11-15 12:00 UTC
  local function skewed(epoch)
    return os.date("!%Y-%m-%d", epoch >= cut + 86400 and epoch + 86400 or epoch)
  end
  local now = cut + 11 * 3600 + 1800 -- 2023-11-15 23:30 UTC
  T.eq("setup: now+86400 skips a date", { skewed(now), skewed(now + 86400) }, { "2023-11-15", "2023-11-17" })
  local synthetic = {
    daily = {
      { dayStart = now, high = 1 },
      { dayStart = now + 3600, high = 2 },
      { dayStart = now + 86400, high = 3 },
    },
    hourly = {},
  }
  local days = {}
  local function dateOfDay(epoch)
    return days[epoch] or skewed(epoch)
  end
  days[synthetic.daily[1].dayStart] = "2023-11-15"
  days[synthetic.daily[2].dayStart] = "2023-11-16"
  days[synthetic.daily[3].dayStart] = "2023-11-17"
  days[now] = "2023-11-15"
  local out = Forecast.compute(synthetic, now, dateOfDay)
  T.eq("today", out.T_HIGH, 1)
  T.eq("tomorrow is the next calendar date", out.M_HIGH, 2)
end

T.section("expected rain edge cases")
do
  local synthetic = {
    daily = {
      { dayStart = 0, rainChance = 50, rainType = "rain" },
      { dayStart = 86400, rainChance = 50, rainType = "rain" },
    },
    hourly = { { time = 3600 }, { time = 7200, rain = 2 }, { time = 86400 + 3600 } },
  }
  local out = Forecast.compute(synthetic, 0, dateOf)
  T.eq("nil-rain hour skipped", out.T_EXPECTED_RAIN, 2)
  T.eq("day with only nil-rain hours is nil", out.M_EXPECTED_RAIN, nil)
  out = Forecast.compute(synthetic, 7200 + 1800, dateOf)
  T.eq("the current hour counts", out.T_EXPECTED_RAIN, 2)
  out = Forecast.compute(synthetic, 7200 + 3600, dateOf)
  T.eq("a covered day whose hours have all passed is 0, not nil", out.T_EXPECTED_RAIN, 0)
  synthetic.hourly = {}
  out = Forecast.compute(synthetic, 0, dateOf)
  T.eq("no hourly: today nil", out.T_EXPECTED_RAIN, nil)
  T.eq("no hourly: tomorrow nil", out.M_EXPECTED_RAIN, nil)
end

T.section("slots")
do
  local keys, seen = {}, {}
  for _, s in ipairs(Forecast.SLOTS) do
    T.falsy("unique " .. s.key, seen[s.key])
    seen[s.key] = true
    keys[#keys + 1] = s.key
    T.eq(s.key .. " quantity only for NUMBER", s.quantity == nil, s.varType == "STRING")
  end
  T.eq("count", #Forecast.SLOTS, 9 + 12 + 1)
  T.eq(
    "first",
    Forecast.SLOTS[1],
    { key = "NH_TEMP", name = "Forecast Temperature", varType = "NUMBER", quantity = "temp" }
  )
  T.eq("last", Forecast.SLOTS[#Forecast.SLOTS].key, "UPDATED")
end

T.section("percent rounds to whole numbers")
do
  local Units = require("weatherflow.units")
  T.eq("rounds up", Units.convert(79.6, "percent", "Imperial"), 80)
  T.eq("same in metric", Units.convert(79.4, "percent", "Metric"), 79)
end

T.finish()
