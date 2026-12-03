-- Tests for the Display page model.
--   ./test/run_test.sh test_wf_display_view.lua

local T = require("testlib")

require("c4_shim")
require("c4_json")()
local fixture = require("wf_fixture")
local Cloud = require("weatherflow.cloud")
local View = require("weatherflow.display_view")

local fc = assert(Cloud.parseForecast(fixture("cloud/forecast")))

local function utc(epoch)
  return os.date("!%Y-%m-%d", epoch)
end

local NOW = fc.hourly[5].time + 1800
local function forecast(now)
  local full = Cloud.fullForecast(fc, now or NOW)
  full.updated = now or NOW
  return full
end

local function state(extra)
  local s = {
    si = {
      Temperature = 11.5,
      ["Feels Like"] = 10,
      ["Dew Point"] = 4,
      Humidity = 61,
      Pressure = 1023.5,
      Brightness = 12000,
      ["UV Index"] = 3.2,
      ["Solar Radiation"] = 420,
      ["Wind Average"] = 2.2,
      ["Wind Gust"] = 4.5,
      ["Wind Direction"] = 270,
      ["Wind Cardinal"] = "W",
      ["Rain Last Hour"] = 0,
      ["Rain Today"] = 2.54,
      ["Rain Yesterday"] = 0,
      ["Rain Rate"] = 0,
      ["Strikes Last Hour"] = 0,
      ["Strikes Last 3 Hours"] = 2,
      ["Last Strike Distance"] = 10,
      ["Last Strike Time"] = "2023-11-14 16:39:00",
      ["Last Update"] = "2023-11-14 16:39:00",
    },
    units = "Imperial",
    rainSource = "NearCast",
    online = true,
    status = "OK",
    cloud = "OK",
    serial = "ST-00000001",
  }
  for k, v in pairs(extra or {}) do
    s[k] = v
  end
  return s
end

T.section("imperial and metric")
do
  local imp = View.build(state(), forecast(), NOW, { localDate = utc })
  T.eq("temp F", imp.now.temp, "52.7°")
  T.eq("wind mph", imp.now.wind.speed, "4.9 mph")
  T.eq("pressure", imp.now.pressure, "30.22 inHg")
  T.eq("rain today", imp.details.rainToday, "0.1 in")
  T.eq("rain source", imp.details.rainSource, "NearCast")
  local met = View.build(state({ units = "Metric" }), forecast(), NOW, { localDate = utc })
  T.eq("temp C", met.now.temp, "11.5°")
  T.eq("wind m/s", met.now.wind.speed, "2.2 m/s")
  T.eq("wind to", met.now.wind.to, 90)
  T.eq("cardinal", met.now.wind.cardinal, "W")
  T.eq("version", met.v, 1)
  T.eq("attribution", met.attribution, "Data: WeatherFlow Tempest")
  T.eq("no banner", met.banner, nil)
  T.eq("forecast ok", met.forecastOk, true)
end

T.section("24-hour clock")
do
  local a = View.build(state(), forecast(), NOW, { clock24 = true, localDate = utc })
  local b = View.build(state(), forecast(), NOW, { localDate = utc })
  T.eq("24h", a.details.lastStrike, "16:39 · 6.2 mi")
  T.eq("12h", b.details.lastStrike, "4:39 PM · 6.2 mi")
end

T.section("hour labels drop :00, other times keep minutes")
do
  local t0 = os.time({ year = 2023, month = 11, day = 14, hour = 13, min = 0, sec = 0 })
  local full =
    { hours = { { time = t0 }, { time = t0 + 3600 * 11 }, { time = t0 + 3600 * 12 + 1800 } }, days = {}, updated = t0 }
  local m12 = View.build(state(), full, t0 - 60, { localDate = utc })
  T.eq("12h labels", { m12.hours[1].time, m12.hours[2].time, m12.hours[3].time }, { "1 PM", "12 AM", "1:30 AM" })
  local m24 = View.build(state(), full, t0 - 60, { localDate = utc, clock24 = true })
  T.eq("24h labels", { m24.hours[1].time, m24.hours[2].time, m24.hours[3].time }, { "13", "00", "01:30" })
end

T.section("humidity and brightness text")
do
  local function with(si)
    local s = state()
    for k, v in pairs(si) do
      s.si[k] = v
    end
    return View.build(s, forecast(), NOW, { localDate = utc })
  end
  T.eq("humidity whole", with({ Humidity = 58 }).now.humidity, "58%")
  T.eq("humidity rounds half up", with({ Humidity = 57.5 }).now.humidity, "58%")
  T.eq("humidity rounds down", with({ Humidity = 57.4 }).now.humidity, "57%")
  T.eq("humidity missing", with({ Humidity = false }).now.humidity, "—")
  T.eq("brightness grouped", with({ Brightness = 29922 }).details.brightness, "29,922 lux")
  T.eq("brightness million", with({ Brightness = 1234567 }).details.brightness, "1,234,567 lux")
  T.eq("brightness small", with({ Brightness = 999 }).details.brightness, "999 lux")
  T.eq("brightness zero", with({ Brightness = 0 }).details.brightness, "0 lux")
end

T.section("past hours dropped")
do
  local m = View.build(state(), forecast(), NOW, { localDate = utc })
  T.eq("first hour", m.hours[1].time, (os.date("%I:%M %p", fc.hourly[5].time):gsub("^0", "")))
  T.truthy("at most 48", #m.hours <= 48 and #m.hours > 0)
  local later = View.build(state(), forecast(NOW + 7200), NOW + 7200, { localDate = utc })
  T.truthy("later start differs", later.hours[1].time ~= m.hours[1].time)
end

T.section("day label on each new day")
do
  local m = View.build(state(), forecast(), NOW, { localDate = utc })
  local full = forecast()
  local prev
  for i, h in ipairs(m.hours) do
    local date = utc(full.hours[i + (#full.hours - #m.hours)].time)
    local want = (prev ~= date)
    T.eq("hour " .. i .. " label", h.day ~= nil, want)
    prev = date
  end
end

T.section("today rolls at local midnight")
do
  local full = forecast()
  local d3 = full.days[3].dayStart
  local m = View.build(state(), full, d3 + 100, { localDate = utc })
  full.updated = d3 + 100
  m = View.build(state(), full, d3 + 100, { localDate = utc })
  T.eq("today", m.days[1].name, "Today")
  T.eq("earlier dropped", #m.days, #full.days - 2)
  T.neq("next is a weekday", m.days[2].name, "Today")
end

T.section("banners")
do
  local m = View.build(nil, nil, NOW, { bound = false })
  T.eq("unbound", m.banner, "Not connected to a station")
  T.eq("empty", { #m.hours, #m.days }, { 0, 0 })
  T.eq("waiting", View.build(nil, nil, NOW, {}).banner, "Waiting for the station")
  local nf = View.build(state(), nil, NOW, { localDate = utc })
  T.eq("no forecast", nf.banner, "Forecast unavailable")
  T.eq("no forecast hours", #nf.hours, 0)
  local nc = View.build(state({ cloud = "Not configured" }), nil, NOW, { localDate = utc })
  T.eq("cloud text", nc.banner, "Forecast unavailable: Not configured")
end

T.section("forecast stale")
do
  local full = forecast()
  full.updated = NOW - 4 * 3600
  local m = View.build(state(), full, NOW, { localDate = utc })
  T.eq("not ok", m.forecastOk, false)
  T.eq("banner", m.banner, "Forecast unavailable")
  T.eq("empty", { #m.hours, #m.days }, { 0, 0 })
  T.eq("icon", m.now.icon, nil)
  T.eq("high", m.now.high, "—")
  T.eq("low", m.now.low, "—")
end

T.section("station offline")
do
  local m = View.build(state({ online = false }), forecast(), NOW, { localDate = utc })
  T.eq("stale", m.stationStale, true)
  T.eq("banner", m.banner, "Station offline since 4:39 PM")
  local m24 = View.build(state({ online = false }), forecast(), NOW, { localDate = utc, clock24 = true })
  T.eq("banner 24h", m24.banner, "Station offline since 16:39")
  local both = View.build(state({ online = false }), nil, NOW, { localDate = utc })
  T.eq("station wins", both.banner, "Station offline since 4:39 PM")
  T.eq("forecast still reported", both.forecastOk, false)
end

T.section("range bars")
do
  local m = View.build(state(), forecast(), NOW, { localDate = utc })
  local lo, hi = 100, 0
  local minLow, maxHigh = math.huge, -math.huge
  for _, d in ipairs(m.days) do
    lo = math.min(lo, d.barFrom)
    hi = math.max(hi, d.barTo)
  end
  T.eq("lowest at 0", lo, 0)
  T.eq("highest at 100", hi, 100)
end

T.section("unknown icon")
do
  local full = forecast()
  full.hours[1].icon = "no-such-icon"
  local m = View.build(state(), full, NOW, { localDate = utc })
  T.eq("hour icon", m.hours[1].icon, "cloudy")
  T.eq("now icon", m.now.icon, "cloudy")
end

T.section("missing values")
do
  local m = View.build(state({ si = {} }), forecast(), NOW, { localDate = utc })
  T.eq("temp", m.now.temp, "—")
  T.eq("strike", m.details.lastStrike, "—")
  T.eq("gusts", m.details.gusts, "—")
  T.eq("wind to", m.now.wind.to, nil)
end

T.finish()
