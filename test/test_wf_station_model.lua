-- Tests for src/weatherflow/station_model.lua.
--   ./test/run_test.sh test_wf_station_model.lua

local T = require("testlib")
JSON = JSON or require("JSON")
require("c4_shim")
require("c4_json")()
local Packet = require("weatherflow.packet")
local Model = require("weatherflow.station_model")
local fixture = require("wf_fixture")

--- Controller time near the fixtures' epochs (obs_st is 1588948614), so no obs looks far in the future.
local NOW = 1588948614

local function decode(name, mutate)
  local msgs = assert(Packet.decode(fixture(name)))
  local m = msgs[1]
  if mutate then
    mutate(m)
  end
  return m
end

local function has(list, item)
  for _, v in ipairs(list) do
    if v == item then
      return true
    end
  end
  return false
end

T.section("obs sets current vars in Imperial")
do
  local m = Model.new({ units = "Imperial" })
  local up = m:handle(decode("obs_st"), NOW)
  T.eq("temp", up.vars["Temperature"], 72.3)
  T.eq("humidity", up.vars["Humidity"], 50.3)
  T.eq("pressure", up.vars["Pressure"], 30.05)
  T.eq("wind avg", up.vars["Wind Average"], 0.5)
  T.eq("precip type", up.vars["Precipitation Type"], "None")
  T.eq("raining", up.vars["Raining"], false)
  T.eq("online var", up.vars["Online"], true)
  T.eq("online flag", up.online, true)
  T.truthy("online event", has(up.events, "Station Online"))
  local again = m:handle(decode("obs_st"), NOW + 60)
  T.falsy("no second online event", has(again.events, "Station Online"))
end

T.section("null temperature leaves Temperature out of the update")
do
  local m = Model.new({ units = "Imperial" })
  local up = m:handle(decode("obs_st_nulls"), NOW)
  T.eq("temp nil", up.vars["Temperature"], nil)
  T.eq("feels nil", up.vars["Feels Like"], nil)
  T.truthy("pressure present", up.vars["Pressure"] ~= nil)
end

T.section("setUnits re-emits all current values")
do
  local m = Model.new({ units = "Imperial" })
  m:handle(decode("obs_st"), NOW)
  local up = m:setUnits("Metric")
  T.eq("temp", up.vars["Temperature"], 22.4)
  T.eq("pressure", up.vars["Pressure"], 1017.6)
end

T.section("rain start fires once")
do
  local m = Model.new({ units = "Metric" })
  T.truthy("first", has(m:handle(decode("evt_precip"), NOW).events, "Rain Start"))
  T.falsy("second", has(m:handle(decode("evt_precip"), NOW + 1).events, "Rain Start"))
end

T.section("older strike ignored")
do
  local m = Model.new({ units = "Metric" })
  local up = m:handle(decode("evt_strike"), NOW)
  T.truthy("first", has(up.events, "Lightning Strike"))
  T.eq("distance", up.vars["Last Strike Distance"], 27)
  T.eq("time", up.vars["Last Strike Time"], os.date("%Y-%m-%d %H:%M:%S", 1588948614))
  local older = m:handle(
    decode("evt_strike", function(x)
      x.time = x.time - 10
    end),
    NOW + 1
  )
  T.eq("no events", #older.events, 0)
end

T.section("hail sets Hailing")
do
  local m = Model.new({ units = "Metric" })
  local up = m:handle(
    decode("obs_st", function(x)
      x.precipType = 2
    end),
    NOW
  )
  T.eq("hailing", up.vars["Hailing"], true)
  T.eq("raining", up.vars["Raining"], false)
  T.eq("type", up.vars["Precipitation Type"], "Hail")
end

T.section("goes offline after 3 intervals")
do
  local m = Model.new({ units = "Metric" })
  m:handle(decode("obs_st"), NOW)
  T.eq("not yet", m:checkOnline(NOW + 179).online, nil)
  local up = m:checkOnline(NOW + 181)
  T.eq("offline flag", up.online, false)
  T.eq("Online", up.vars["Online"], false)
  T.truthy("event", has(up.events, "Station Offline"))
  local again = m:checkOnline(NOW + 300)
  T.eq("nothing more", #again.events, 0)
  T.eq("no online", again.online, nil)
  local back = m:handle(decode("obs_st"), NOW + 400)
  T.truthy("online again", has(back.events, "Station Online"))
end

T.section("device_status fills diagnostics")
do
  local m = Model.new({ units = "Metric" })
  local up = m:handle(decode("device_status"), NOW)
  T.eq("sensor status", up.props["Sensor Status"], "lightning disturber, humidity failed")
  T.eq("hub serial", up.props["Hub Serial"], "HB-00013030")
  T.eq("uptime", up.props["Uptime"], "36m")
  T.eq("station rssi", up.props["Station RSSI"], "-17")
  T.eq("no old RSSI prop", up.props["RSSI"], nil)
end

T.section("wind only emits on change")
do
  local m = Model.new({ units = "Metric" })
  local first = m:handle(decode("rapid_wind"), NOW)
  T.eq("speed", first.vars["Wind Speed"], 2.3)
  T.eq("cardinal", first.vars["Wind Cardinal"], "SE")
  local second = m:handle(decode("rapid_wind"), NOW + 3)
  T.eq("empty", next(second.vars), nil)
end

T.section("obs wind direction yields to a recent wind message")
do
  local m = Model.new({ units = "Metric" })
  m:handle(decode("rapid_wind"), NOW)
  T.eq("recent wind wins", m:handle(decode("obs_st"), NOW + 30).vars["Wind Direction"], nil)
  T.eq("stale wind", m:handle(decode("obs_st"), NOW + 100).vars["Wind Direction"], 144)
end

T.section("hub_status and unsupported are empty")
do
  local m = Model.new({ units = "Metric" })
  local up = m:handle(decode("hub_status"), NOW)
  T.eq("vars", next(up.vars), nil)
  T.eq("events", #up.events, 0)
  T.eq("props", next(up.props), nil)
end

T.section("totals feed rain and lightning vars")
do
  local m = Model.new({ units = "Metric" })
  local up = m:handle(
    decode("obs_st", function(x)
      x.rainMinute = 0.5
      x.strikeCount = 2
    end),
    NOW
  )
  T.eq("rate", up.vars["Rain Rate"], 30)
  T.eq("1h", up.vars["Rain Last Hour"], 0.5)
  T.eq("strikes", up.vars["Strikes Last Hour"], 2)
  T.eq("raining", up.vars["Raining"], true)
  T.eq("obs emits 24h", up.vars["Rain Last 24 Hours"], 0.5)
  T.eq("obs emits yesterday", up.vars["Rain Yesterday"], 0)
  T.truthy("state", m:totalsState().newest ~= nil)
  T.eq("snapshot SI", m:snapshot()["Temperature"], 22.37)
end

T.section("obs does not overwrite Last Strike Distance")
do
  local m = Model.new({ units = "Metric" })
  m:handle(decode("evt_strike"), NOW)
  local up = m:handle(
    decode("obs_st", function(x)
      x.strikeDist = 10
      x.strikeCount = 2
    end),
    NOW + 1
  )
  T.eq("no distance", up.vars["Last Strike Distance"], nil)
  T.eq("kept", m:snapshot()["Last Strike Distance"], 27)
end

T.section("device_status first does not mark online")
do
  local m = Model.new({ units = "Metric" })
  local up = m:handle(decode("device_status"), NOW)
  T.eq("no event", #up.events, 0)
  T.eq("no Online", up.vars["Online"], nil)
  T.eq("no Last Update", up.vars["Last Update"], nil)
  T.eq("battery", up.vars["Battery"], 3.5)
end

T.section("setUnits re-emits totals and strike vars")
do
  local m = Model.new({ units = "Imperial" })
  m:handle(decode("evt_strike"), NOW)
  m:handle(
    decode("obs_st", function(x)
      x.rainMinute = 0.5
      x.strikeCount = 2
    end),
    NOW + 1
  )
  local up = m:setUnits("Metric")
  T.eq("1h", up.vars["Rain Last Hour"], 0.5)
  T.eq("today", up.vars["Rain Today"], 0.5)
  T.eq("24h", up.vars["Rain Last 24 Hours"], 0.5)
  T.eq("yesterday", up.vars["Rain Yesterday"], 0)
  T.eq("distance", up.vars["Last Strike Distance"], 27)
  T.eq("count", up.vars["Strikes Last Hour"], 2)
end

T.section("the last strike is kept in SI and seeds a new model, which re-emits it on a Units change")
do
  local m = Model.new({ units = "Imperial" })
  T.eq("nothing before a strike", m:lastValues(), {})
  m:handle(decode("evt_strike"), NOW)
  local last = m:lastValues()
  T.eq("distance in km", last["Last Strike Distance"], 27)
  T.eq("time", last["Last Strike Time"], os.date("%Y-%m-%d %H:%M:%S", 1588948614))
  local restored = Model.new({ units = "Imperial", last = last })
  T.eq("units", restored:units(), "Imperial")
  local up = restored:setUnits("Metric")
  T.eq("units changed", restored:units(), "Metric")
  T.eq("distance re-emitted in km", up.vars["Last Strike Distance"], 27)
  T.eq("time re-emitted", up.vars["Last Strike Time"], last["Last Strike Time"])
  T.eq("back in miles", restored:setUnits("Imperial").vars["Last Strike Distance"], 16.8)
  local other = Model.new({ units = "Metric", last = { ["Temperature"] = 20, ["Last Strike Distance"] = "x" } })
  T.eq("only the kept names, as numbers where SI", other:lastValues(), {})
end

T.section("a model seeded online goes offline after 3 intervals with no obs")
do
  local m = Model.new({ units = "Metric", online = true, lastObs = NOW, raining = true, hailing = true })
  T.eq("Online seeded", m:snapshot()["Online"], true)
  T.eq("Raining seeded", m:snapshot()["Raining"], true)
  T.eq("Hailing seeded", m:snapshot()["Hailing"], true)
  T.eq("not yet", #m:checkOnline(NOW + 179).events, 0)
  local up = m:checkOnline(NOW + 181)
  T.eq("offline", up.online, false)
  T.truthy("Station Offline", has(up.events, "Station Offline"))
  local back = m:handle(decode("obs_st"), NOW + 240)
  T.truthy("Station Online on the next obs", has(back.events, "Station Online"))
end

T.section("a model seeded online fires no Station Online on its first obs")
do
  local m = Model.new({ units = "Metric", online = true, lastObs = NOW })
  local up = m:handle(decode("obs_st"), NOW + 60)
  T.falsy("no Station Online", has(up.events, "Station Online"))
  T.eq("no Online re-emit", up.vars["Online"], nil)
end

T.section("going offline clears the rain flags and rate")
do
  local m = Model.new({ units = "Metric" })
  m:handle(
    decode("obs_st", function(x)
      x.rainMinute = 0.5
      x.precipType = 3
    end),
    NOW
  )
  local up = m:checkOnline(NOW + 181)
  T.eq("Raining", up.vars["Raining"], false)
  T.eq("Hailing", up.vars["Hailing"], false)
  T.eq("Rain Rate", up.vars["Rain Rate"], 0)
  T.eq("snapshot Raining", m:snapshot()["Raining"], false)
end

T.section("rain totals decay against controller time while offline")
do
  local obsTime = 1588948614 -- the fixture's epoch
  local m = Model.new({
    units = "Metric",
    dateOf = function(e)
      return os.date("!%Y-%m-%d", e)
    end,
  })
  m:handle(
    decode("obs_st", function(x)
      x.rainMinute = 0.5
    end),
    obsTime
  )
  T.eq("today", m:snapshot()["Rain Today"], 0.5)
  m:checkOnline(obsTime + 181) -- offline
  local up = m:checkOnline(obsTime + 2 * 3600)
  T.eq("1h decayed", up.vars["Rain Last Hour"], 0)
  T.eq("24h kept", up.vars["Rain Last 24 Hours"], 0.5)
  up = m:checkOnline(obsTime + 25 * 3600)
  T.eq("24h decayed", up.vars["Rain Last 24 Hours"], 0)
  T.eq("today reset on the controller's date", up.vars["Rain Today"], 0)
  T.eq("yesterday has it", up.vars["Rain Yesterday"], 0.5)
end

T.section("no totals vars while offline before any obs")
do
  local m = Model.new({ units = "Metric" })
  local up = m:checkOnline(NOW)
  T.eq("nothing", next(up.vars), nil)
end

T.section("an obs far in the future is ignored")
do
  local m = Model.new({ units = "Metric" })
  local up = m:handle(
    decode("obs_st", function(x)
      x.time = NOW + 3 * 86400
      x.rainMinute = 0.5
    end),
    NOW
  )
  T.eq("no vars", next(up.vars), nil)
  T.eq("no events", #up.events, 0)
  T.truthy("dropped reason", up.dropped)
  T.eq("no totals", m:totalsState().newest, nil)
  up = m:handle(
    decode("obs_st", function(x)
      x.time = NOW
      x.rainMinute = 0.2
    end),
    NOW
  )
  T.eq("a normal obs counts", up.vars["Rain Today"], 0.2)
  T.truthy("and brings it online", has(up.events, "Station Online"))
  local edge = Model.new({ units = "Metric" })
  up = edge:handle(
    decode("obs_st", function(x)
      x.time = NOW + 86400 + 3600
    end),
    NOW
  )
  T.eq("an obs at the bound is kept", up.vars["Online"], true)
end

T.section("calm rapid wind keeps the last direction")
do
  local m = Model.new({ units = "Metric" })
  m:handle(decode("rapid_wind"), NOW)
  local up = m:handle(
    decode("rapid_wind", function(x)
      x.speed = 0
      x.dir = 0
    end),
    NOW + 3
  )
  T.eq("speed 0", up.vars["Wind Speed"], 0)
  T.eq("no direction", up.vars["Wind Direction"], nil)
  T.eq("no cardinal", up.vars["Wind Cardinal"], nil)
  T.eq("direction kept", m:snapshot()["Wind Direction"], 128)
  T.eq("cardinal kept", m:snapshot()["Wind Cardinal"], "SE")
end

T.section("variable names are the readable property names")
do
  local names = {}
  for _, v in ipairs(Model.VARIABLES) do
    names[#names + 1] = v.name
  end
  T.eq("names", names, {
    "Temperature",
    "Feels Like",
    "Dew Point",
    "Humidity",
    "Pressure",
    "Brightness",
    "UV Index",
    "Solar Radiation",
    "Wind Average",
    "Wind Gust",
    "Wind Speed",
    "Wind Direction",
    "Wind Cardinal",
    "Rain Rate",
    "Rain Last Hour",
    "Rain Today",
    "Rain Last 24 Hours",
    "Rain Yesterday",
    "Precipitation Type",
    "Raining",
    "Hailing",
    "Last Strike Distance",
    "Last Strike Time",
    "Strikes Last Hour",
    "Strikes Last 3 Hours",
    "Battery",
    "Online",
    "Last Update",
  })
end

T.section("propertyFormat gives each reading's unit suffix per system, and Yes/No for flags")
do
  local cases = {
    { "Temperature", " °F", " °C" },
    { "Feels Like", " °F", " °C" },
    { "Dew Point", " °F", " °C" },
    { "Humidity", " %", " %" },
    { "Pressure", " inHg", " mb" },
    { "Brightness", " lux", " lux" },
    { "UV Index", nil, nil },
    { "Solar Radiation", " W/m²", " W/m²" },
    { "Wind Average", " mph", " m/s" },
    { "Wind Gust", " mph", " m/s" },
    { "Wind Speed", " mph", " m/s" },
    { "Wind Direction", " °", " °" },
    { "Wind Cardinal", nil, nil },
    { "Rain Rate", " in/h", " mm/h" },
    { "Rain Last Hour", " in", " mm" },
    { "Rain Today", " in", " mm" },
    { "Rain Last 24 Hours", " in", " mm" },
    { "Rain Yesterday", " in", " mm" },
    { "Precipitation Type", nil, nil },
    { "Last Strike Distance", " mi", " km" },
    { "Last Strike Time", nil, nil },
    { "Strikes Last Hour", nil, nil },
    { "Strikes Last 3 Hours", nil, nil },
    { "Battery", " V", " V" },
    { "Last Update", nil, nil },
  }
  for _, c in ipairs(cases) do
    T.eq(c[1] .. " Imperial", Model.propertyFormat(c[1], "Imperial"), c[2])
    T.eq(c[1] .. " Metric", Model.propertyFormat(c[1], "Metric"), c[3])
  end
  for _, name in ipairs({ "Raining", "Hailing", "Online" }) do
    T.eq(name .. " labels", Model.propertyFormat(name, "Imperial"), { [true] = "Yes", [false] = "No" })
  end
end

T.section("Hub IP comes from the routed message")
do
  local m = Model.new({ units = "Metric" })
  for _, name in ipairs({ "obs_st", "rapid_wind", "device_status", "evt_strike", "evt_precip" }) do
    local up = m:handle(
      decode(name, function(x)
        x.hubIp = "192.168.1.50"
      end),
      NOW
    )
    T.eq(name .. " Hub IP", up.props["Hub IP"], "192.168.1.50")
  end
  T.eq("absent without hubIp", m:handle(decode("rapid_wind"), NOW + 5).props["Hub IP"], nil)
end

T.section("obs reports Last Update as a variable, not a direct property")
do
  local m = Model.new({ units = "Metric" })
  local up = m:handle(decode("obs_st"), NOW)
  T.eq("var", up.vars["Last Update"], os.date("%Y-%m-%d %H:%M:%S", 1588948614))
  T.eq("no prop", up.props["Last Update"], nil)
end

local NC = { LAST_HOUR = 1, TODAY = 2, LAST_24H = 3, YESTERDAY = 4 }
local IN_USE = "Rain Source In Use"
local UNAVAILABLE = "Local Station (NearCast unavailable)"

local function rainy(m, t)
  return m:handle(
    decode("obs_st", function(x)
      x.time = t
      x.rainMinute = 0.5
    end),
    t
  )
end

T.section("nearcast feeds the main rain vars by default; local goes to the Local Rain props")
do
  local m = Model.new({ units = "Metric" })
  local up = rainy(m, NOW)
  T.eq("local before NearCast", up.vars["Rain Today"], 0.5)
  T.eq("Local Rain Today", up.props["Local Rain Today"], "0.5 mm")
  T.eq("in use before NearCast", up.props[IN_USE], UNAVAILABLE)
  up = m:setNearcast(NC, NOW, NOW)
  T.eq("Rain Last Hour", up.vars["Rain Last Hour"], 1)
  T.eq("Rain Today", up.vars["Rain Today"], 2)
  T.eq("Rain Last 24 Hours", up.vars["Rain Last 24 Hours"], 3)
  T.eq("Rain Yesterday", up.vars["Rain Yesterday"], 4)
  T.eq("NearCast Rain Today", up.props["NearCast Rain Today"], "2 mm")
  T.eq("NearCast Rain Last 24 Hours", up.props["NearCast Rain Last 24 Hours"], "3 mm")
  T.eq("in use", up.props[IN_USE], "NearCast")
  up = rainy(m, NOW + 60)
  T.eq("an obs leaves the NearCast value", m:snapshot()["Rain Today"], 2)
  T.eq("and re-emits the NearCast one", up.vars["Rain Today"], 2)
  T.eq("Local Rain Today counts on", up.props["Local Rain Today"], "1 mm")
end

T.section("Local Station source uses the local totals")
do
  local m = Model.new({ units = "Metric", rainSource = "Local Station" })
  rainy(m, NOW)
  local up = m:setNearcast(NC, NOW, NOW)
  T.eq("main var stays local", m:snapshot()["Rain Today"], 0.5)
  T.eq("NearCast prop shown anyway", up.props["NearCast Rain Today"], "2 mm")
  T.eq("in use", up.props[IN_USE], "Local Station")
  up = m:setRainSource("NearCast")
  T.eq("switch to NearCast", up.vars["Rain Today"], 2)
  T.eq("in use NearCast", up.props[IN_USE], "NearCast")
  up = m:setRainSource("Local Station")
  T.eq("switch back", up.vars["Rain Today"], 0.5)
  T.eq("in use Local", up.props[IN_USE], "Local Station")
end

T.section("NearCast older than an hour falls back to local")
do
  local m = Model.new({ units = "Metric" })
  rainy(m, NOW)
  m:setNearcast(NC, NOW, NOW)
  local up = m:checkNearcast(NOW + 3600)
  T.eq("fresh at an hour: nothing changes, nothing is emitted", up, { vars = {}, blank = {}, events = {}, props = {} })
  up = m:checkNearcast(NOW + 3601)
  T.eq("stale after", up.props[IN_USE], UNAVAILABLE)
  T.eq("local value", up.vars["Rain Today"], 0.5)
  T.eq("NearCast props kept", up.props["NearCast Rain Today"], nil)
  up = m:setNearcast(NC, NOW + 3700, NOW + 3700)
  T.eq("fresh again", up.props[IN_USE], "NearCast")
  T.eq("NearCast value", up.vars["Rain Today"], 2)
  up = m:setNearcast(NC, NOW, NOW + 3700)
  T.eq("an old message is unavailable at once", up.props[IN_USE], UNAVAILABLE)
end

T.section("no NearCast falls back to local and blanks the NearCast props")
do
  local m = Model.new({ units = "Metric" })
  rainy(m, NOW)
  m:setNearcast(NC, NOW, NOW)
  local up = m:setNearcast(nil, nil, NOW)
  T.eq("in use", up.props[IN_USE], UNAVAILABLE)
  T.eq("local value", up.vars["Rain Today"], 0.5)
  T.eq("NearCast prop blank", up.props["NearCast Rain Today"], "")
  T.eq("no state kept", m:nearcastState(), nil)
end

T.section("NearCast state seeds a new model")
do
  local m = Model.new({ units = "Metric" })
  m:setNearcast(NC, NOW, NOW)
  local state = m:nearcastState()
  T.eq("received at", state.receivedAt, NOW)
  local restored = Model.new({ units = "Metric", nearcast = state, now = NOW + 60 })
  local up = restored:setRainSource("NearCast")
  T.eq("restored value", up.vars["Rain Today"], 2)
  T.eq("in use", up.props[IN_USE], "NearCast")
  local old = Model.new({ units = "Metric", nearcast = state, now = NOW + 7200 })
  T.eq("restored but stale", old:setRainSource("NearCast").props[IN_USE], UNAVAILABLE)
  local junk = Model.new({ units = "Metric", nearcast = { values = "x" }, now = NOW })
  T.eq("junk ignored", junk:nearcastState(), nil)
end

T.section("setUnits re-emits the NearCast and Local Rain props")
do
  local m = Model.new({ units = "Metric" })
  rainy(m, NOW)
  m:setNearcast({ LAST_HOUR = 25.4, TODAY = 25.4, LAST_24H = 25.4, YESTERDAY = 25.4 }, NOW, NOW)
  local up = m:setUnits("Imperial")
  T.eq("NearCast Rain Today", up.props["NearCast Rain Today"], "1 in")
  T.eq("Local Rain Today", up.props["Local Rain Today"], "0.02 in")
  T.eq("main var", up.vars["Rain Today"], 1)
end

T.section("suffix gives a quantity's unit, including percent")
do
  T.eq("percent", Model.suffix("percent", "Imperial"), " %")
  T.eq("temp", Model.suffix("temp", "Metric"), " °C")
  T.eq("none", Model.suffix(nil, "Metric"), nil)
end

T.section("a restored model falls back to its restored local totals before any obs")
do
  local m = Model.new({ units = "Metric" })
  rainy(m, NOW)
  m:setNearcast(NC, NOW, NOW)
  local totals, state = m:totalsState(), m:nearcastState()
  local restored = Model.new({ units = "Metric", totals = totals, nearcast = state, now = NOW + 60 })
  local up = restored:setRainSource("Local Station")
  T.eq("Local Station gives the restored local value", up.vars["Rain Today"], 0.5)
  T.eq("Rain Last 24 Hours", up.vars["Rain Last 24 Hours"], 0.5)
  restored = Model.new({ units = "Metric", totals = totals, nearcast = state, now = NOW + 60 })
  T.eq("NearCast first", restored:setRainSource("NearCast").vars["Rain Today"], 2)
  up = restored:checkNearcast(NOW + 3601)
  T.eq("stale NearCast falls back to the restored local value", up.vars["Rain Today"], 0.5)
  T.eq("in use", up.props[IN_USE], UNAVAILABLE)
end

T.section("a NearCast message missing a total is unavailable")
do
  local m = Model.new({ units = "Metric" })
  rainy(m, NOW)
  local up = m:setNearcast({ LAST_HOUR = 1, TODAY = 2, LAST_24H = 3 }, NOW, NOW)
  T.eq("in use", up.props[IN_USE], UNAVAILABLE)
  T.eq("Rain Today local", up.vars["Rain Today"], 0.5)
  T.eq("Rain Yesterday local", up.vars["Rain Yesterday"], 0)
  T.eq("the totals it has still show", up.props["NearCast Rain Today"], "2 mm")
  T.eq("the missing one is blank", up.props["NearCast Rain Yesterday"], "")
end

local RAIN_VARS = { "Rain Last Hour", "Rain Today", "Rain Last 24 Hours", "Rain Yesterday" }

local function sortedCopy(list)
  local out = {}
  for i, v in ipairs(list or {}) do
    out[i] = v
  end
  table.sort(out)
  return out
end

T.section("a new model with no rain data blanks the main rain vars")
do
  local m = Model.new({ units = "Metric" })
  local up = m:setRainSource("Local Station")
  T.eq("all four blank", sortedCopy(up.blank), sortedCopy(RAIN_VARS))
  T.eq("no value written", up.vars["Rain Today"], nil)
  up = m:setRainSource("NearCast")
  T.eq("NearCast unavailable: still blank", sortedCopy(up.blank), sortedCopy(RAIN_VARS))
end

T.section("NearCast before any obs, then Local Station, blanks the main rain vars")
do
  local m = Model.new({ units = "Metric" })
  local up = m:setNearcast(NC, NOW, NOW)
  T.eq("NearCast value", up.vars["Rain Today"], 2)
  T.eq("nothing blank", up.blank, {})
  up = m:setRainSource("Local Station")
  T.eq("blank, not the NearCast value", sortedCopy(up.blank), sortedCopy(RAIN_VARS))
  T.eq("snapshot has none", m:snapshot()["Rain Today"], nil)
  up = rainy(m, NOW + 60)
  T.eq("the first obs fills it", up.vars["Rain Today"], 0.5)
  T.eq("and blanks nothing", up.blank, {})
end

T.section("checkNearcast emits only when NearCast's availability changes")
do
  local m = Model.new({ units = "Metric" })
  rainy(m, NOW)
  m:setNearcast(NC, NOW, NOW)
  local empty = { vars = {}, blank = {}, events = {}, props = {} }
  T.eq("fresh, then fresh: nothing", m:checkNearcast(NOW + 30), empty)
  local up = m:checkNearcast(NOW + 3601)
  T.eq("goes stale: in use changes", up.props[IN_USE], UNAVAILABLE)
  T.eq("and the local value is written", up.vars["Rain Today"], 0.5)
  T.eq("stale, then stale: nothing", m:checkNearcast(NOW + 3631), empty)
  local loc = Model.new({ units = "Metric", rainSource = "Local Station" })
  rainy(loc, NOW)
  loc:setNearcast(NC, NOW, NOW)
  T.eq("Local Station: NearCast going stale changes nothing shown", loc:checkNearcast(NOW + 3601).vars, {})
end

T.finish()
