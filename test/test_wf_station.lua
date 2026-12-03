-- drivers/weatherflow_station: registration with the bridge, packets to variables, events and
-- properties, status, conditionals, units, persisted totals and the offline timer.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_wf_station.lua

local T = require("testlib")
local Link = require("weatherflow.link")
require("c4_shim")
require("c4_json")()
local F = require("c4_fixtures")
local fixture = require("wf_fixture")
local Packet = require("weatherflow.packet")

local ROOT = F.repoRoot()
local DIR = ROOT .. "/drivers/weatherflow_station"
local ME = C4:GetDeviceID()
local BRIDGE = 700
local CLASS = "WEATHER_STATION"
local DISPLAY = 710
local DISPLAY_CLASS = "WEATHER_DISPLAY"
local SERIAL = "ST-00000512"
--- Controller time (ms) at the fixtures' epoch (obs_st is 1588948614), so no obs looks far in the future.
local CLOCK_START = 1588948614 * 1000
--- The station's totals write-behind interval.
local TOTALS_FLUSH_MS = 300000

local function readXml()
  local fh = assert(io.open(DIR .. "/driver.xml", "rb"))
  local xml = fh:read("*a")
  fh:close()
  return xml
end

--- What C4:SendToProxy was asked to send, as { binding, command, params }.
local sent = {}
local realSendToProxy = C4.SendToProxy
C4.SendToProxy = function(self, binding, command, params, ...)
  sent[#sent + 1] = { binding = binding, command = command, params = params }
  return realSendToProxy(self, binding, command, params, ...)
end

--- Each C4:UpdateProperty call, as { name, value }. Director stores what it is given; the shim's is a no-op.
local propertyWrites = {}
C4.UpdateProperty = function(_, name, value)
  propertyWrites[#propertyWrites + 1] = { name = name, value = value }
  Properties[name] = value
end

--- The lists C4:UpdatePropertyList was given, by property, and the current value passed with each.
local propertyLists = {}
local propertyListValues = {}
C4.UpdatePropertyList = function(_, name, value, current)
  propertyLists[name] = value
  propertyListValues[name] = current
end

-- The shim declares events (ShimEvents) but has no C4:FireEvent; record what is fired.
local fired = {}
C4.FireEvent = function(_, name)
  fired[#fired + 1] = name
end

local handlerErrors = {}
ON_HANDLER_ERROR = function(source, err)
  handlerErrors[#handlerErrors + 1] = tostring(source) .. ": " .. tostring(err)
end

local function sentTo(command)
  local out = {}
  for _, s in ipairs(sent) do
    if s.command == command then
      out[#out + 1] = s.binding
    end
  end
  return out
end

local function lastSent(command)
  for i = #sent, 1, -1 do
    if sent[i].command == command then
      return sent[i]
    end
  end
end

local function count(list, item)
  local n = 0
  for _, v in ipairs(list) do
    if v == item then
      n = n + 1
    end
  end
  return n
end

local function writesOf(name)
  local n = 0
  for _, w in ipairs(propertyWrites) do
    if w.name == name then
      n = n + 1
    end
  end
  return n
end

--- A fresh driver load. `opts.serial` seeds Station Serial; `opts.bound` binds binding 1 to the bridge
--- before late init; `opts.scale` is the project's TemperatureScale (default FAHRENHEIT); `opts.restart` keeps
--- what persist stored (a Director restart) instead of wiping it.
local function load(opts)
  opts = opts or {}
  local start = opts.clockStart or CLOCK_START
  ShimRestartDirector()
  -- A new load rebuilds every library cache, so persist reads storage as it does after a reboot.
  T.unload("^lib%.", "^weatherflow%.", "^drivers%-common%-public")
  if not opts.restart then
    require("lib.persist"):reset({ "Totals", "Values" })
    ShimPersistLand()
  end
  ShimResetDynamicBindings()
  ShimSetStaticBindings({
    { id = 1, type = "CONTROL", provider = false, name = "WeatherFlow Bridge", class = CLASS },
    { id = 2, type = "CONTROL", provider = true, name = "WeatherFlow Display", class = DISPLAY_CLASS },
  })
  ShimSetProjectProperty("TemperatureScale", opts.scale or "FAHRENHEIT")
  if opts.bound ~= false then
    C4:Bind(BRIDGE, 1001, ME, 1, CLASS)
  end
  local xml = readXml()
  for k in pairs(Properties) do
    Properties[k] = nil
  end
  F.seedProperties(xml)
  F.answerConfig(xml)
  Properties["Station Serial"] = opts.serial or ""
  if opts.units then
    Properties["Units"] = opts.units
  end
  local env = { clock = F.virtualClock({ start = start }) }
  sent, handlerErrors, fired, propertyWrites, propertyLists, propertyListValues = {}, {}, {}, {}, {}, {}
  F.dofileBuild(DIR .. "/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
  return env
end

local function finish(env)
  T.eq("no handler errors", handlerErrors, {})
  T.eq("no timer errors", env.clock.errors, {})
  env.clock.restore()
end

--- A decoded fixture message, optionally changed, as the bridge sends it.
local function packet(name, mutate)
  local msg = assert(Packet.decode(fixture(name)))[1]
  if mutate then
    mutate(msg)
  end
  ReceivedFromProxy(1, "WX_PACKET", Link.encodePacket(msg))
end

T.section("driver.xml declares the events and conditionals")
do
  local xml = readXml()
  for id, name in ipairs({ "Rain Start", "Lightning Strike", "Station Offline", "Station Online" }) do
    T.truthy("event " .. name, xml:find("<id>" .. id .. "</id>%s*<name>" .. name .. "</name>"))
  end
  for order, name in ipairs({ "IS_RAINING", "IS_HAILING", "IS_ONLINE" }) do
    local block = xml:match("<conditional>%s*<id>%d+</id>%s*<name>" .. name .. "</name>(.-)</conditional>")
    T.truthy("conditional " .. name, block)
    T.truthy(name .. " is BOOL", block and block:find("<type>BOOL</type>", 1, true))
    T.truthy(name .. " sort_order", block and block:find("<sort_order>" .. order .. "</sort_order>", 1, true))
  end
end

T.section("driver.xml declares a read-only STRING property for every variable")
do
  local xml = readXml()
  local Model = require("weatherflow.station_model")
  local props = {}
  for block in xml:gmatch("<property>(.-)</property>") do
    props[block:match("<name>(.-)</name>")] = block
  end
  for _, v in ipairs(Model.VARIABLES) do
    local block = props[v.name]
    T.truthy(v.name .. " declared", block)
    T.truthy(v.name .. " is STRING", block and block:find("<type>STRING</type>", 1, true))
    T.truthy(v.name .. " is read-only", block and block:find("<readonly>true</readonly>", 1, true))
  end
end

T.section("driver.xml lays the properties out in labelled sections")
do
  local xml = readXml()
  local order = {}
  for block in xml:gmatch("<property>(.-)</property>") do
    local name = block:match("<name>(.-)</name>")
    if block:find("<type>LABEL</type>", 1, true) then
      name = "== " .. name
    end
    order[#order + 1] = name
  end
  T.eq("layout", order, {
    "== Driver Settings",
    "Driver Status",
    "Driver Version",
    "Log Level",
    "Log Mode",
    "== Station",
    "Station Serial",
    "Units",
    "== Current Conditions",
    "Temperature",
    "Feels Like",
    "Dew Point",
    "Humidity",
    "Pressure",
    "Brightness",
    "UV Index",
    "Solar Radiation",
    "== Wind",
    "Wind Speed",
    "Wind Gust",
    "Wind Average",
    "Wind Direction",
    "Wind Cardinal",
    "== Rain",
    "Rain Rate",
    "Rain Last Hour",
    "Rain Today",
    "Rain Last 24 Hours",
    "Rain Yesterday",
    "Precipitation Type",
    "Raining",
    "Hailing",
    "Rain Source",
    "Rain Source In Use",
    "NearCast Rain Last Hour",
    "NearCast Rain Today",
    "NearCast Rain Last 24 Hours",
    "NearCast Rain Yesterday",
    "Local Rain Last Hour",
    "Local Rain Today",
    "Local Rain Last 24 Hours",
    "Local Rain Yesterday",
    "== Lightning",
    "Last Strike Distance",
    "Last Strike Time",
    "Strikes Last Hour",
    "Strikes Last 3 Hours",
    "== Forecast",
    "Forecast Temperature",
    "Forecast Feels Like",
    "Forecast Rain Chance",
    "Forecast Humidity",
    "Forecast Pressure",
    "Forecast UV",
    "Forecast Wind Average",
    "Forecast Wind Direction",
    "Forecast Conditions",
    "Today High",
    "Today Low",
    "Today Rain Chance",
    "Today Rain Type",
    "Today Conditions",
    "Today Expected Rain",
    "Tomorrow High",
    "Tomorrow Low",
    "Tomorrow Rain Chance",
    "Tomorrow Rain Type",
    "Tomorrow Conditions",
    "Tomorrow Expected Rain",
    "Forecast Updated",
    "Forecast Status",
    "Cloud Data",
    "== Station Info",
    "Model",
    "Firmware",
    "Hub Serial",
    "Hub IP",
    "Station RSSI",
    "Hub RSSI",
    "Battery",
    "Uptime",
    "Sensor Status",
    "Online",
    "Last Update",
  })
end

T.section("driver.xml reuses no property name from an earlier version")
do
  -- Director keeps a removed property's value, so a name that was once a property must never come back.
  -- No station property has been removed yet; add each one here when it is.
  local legacy = {}
  local xml = readXml()
  for block in xml:gmatch("<property>(.-)</property>") do
    local name = block:match("<name>(.-)</name>")
    T.falsy(name .. " is not a legacy name", legacy[name])
  end
end

T.section("driver.xml declares a read-only STRING property for every forecast slot, and the Rain Source list")
do
  local xml = readXml()
  local Forecast = require("weatherflow.forecast")
  local props = {}
  for block in xml:gmatch("<property>(.-)</property>") do
    props[block:match("<name>(.-)</name>")] = block
  end
  for _, slot in ipairs(Forecast.SLOTS) do
    local block = props[slot.name]
    T.truthy(slot.name .. " declared", block)
    T.truthy(slot.name .. " is read-only", block and block:find("<readonly>true</readonly>", 1, true))
  end
  local source = props["Rain Source"] or ""
  T.truthy("Rain Source is a LIST", source:find("<type>LIST</type>", 1, true))
  T.truthy("default NearCast", source:find("<default>NearCast</default>", 1, true))
  local items = {}
  for item in source:gmatch("<item>(.-)</item>") do
    items[#items + 1] = item
  end
  T.eq("items", items, { "NearCast", "Local Station" })
  T.falsy("writable", source:find("<readonly>", 1, true))
end

T.section("no serial shows Select a station")
do
  local env = load({ serial = "" })
  T.eq("Driver Status", Properties["Driver Status"], "Select a station")
  finish(env)
end

T.section("late init creates STRING variables empty, not as the text nil")
do
  local env = load({ serial = SERIAL })
  local Model = require("weatherflow.station_model")
  local n = 0
  for _, v in ipairs(Model.VARIABLES) do
    if v.varType == "STRING" then
      n = n + 1
      T.eq(v.name .. " is empty", Variables[v.name], "")
    end
  end
  T.check("there are STRING variables", n > 0)
  finish(env)
end

T.section("unbound shows Not connected to bridge")
do
  local env = load({ serial = SERIAL, bound = false })
  T.eq("Driver Status", Properties["Driver Status"], "Not connected to bridge")
  T.eq("no WX_REGISTER while unbound", sentTo("WX_REGISTER"), {})
  finish(env)
end

T.section("a bound station with a serial waits for data and registers at init")
do
  local env = load({ serial = SERIAL })
  T.eq("Driver Status", Properties["Driver Status"], "Waiting for data")
  T.eq("WX_REGISTER on 1", sentTo("WX_REGISTER"), { 1 })
  finish(env)
end

T.section("WX_HELLO triggers WX_REGISTER")
do
  local env = load({ serial = SERIAL })
  sent = {}
  ReceivedFromProxy(1, "WX_HELLO", {})
  T.eq("WX_REGISTER on 1", sentTo("WX_REGISTER"), { 1 })
  local params = lastSent("WX_REGISTER").params
  T.eq("serial", params.SERIAL, SERIAL)
  T.eq("device id", tonumber(params.DEVICE_ID), ME)
  T.eq("units", params.UNITS, "Imperial")
  finish(env)
end

T.section("changing Units registers again with the new units")
do
  local env = load({ serial = SERIAL })
  sent = {}
  UpdateProperty("Units", "Metric", true)
  T.eq("WX_REGISTER on 1", sentTo("WX_REGISTER"), { 1 })
  T.eq("with the new units", lastSent("WX_REGISTER").params.UNITS, "Metric")
  finish(env)
end

T.section("binding and changing the serial each register")
do
  local env = load({ serial = SERIAL, bound = false })
  C4:Bind(BRIDGE, 1001, ME, 1, CLASS)
  OnBindingChanged(1, CLASS, true, BRIDGE, 1001)
  T.eq("WX_REGISTER on bind", sentTo("WX_REGISTER"), { 1 })
  T.eq("Driver Status once bound", Properties["Driver Status"], "Waiting for data")
  sent = {}
  UpdateProperty("Station Serial", "ST-00000999", true)
  T.eq("WX_REGISTER on serial change", sentTo("WX_REGISTER"), { 1 })
  T.eq("with the new serial", lastSent("WX_REGISTER").params.SERIAL, "ST-00000999")
  C4:Unbind(ME, 1)
  OnBindingChanged(1, CLASS, false, BRIDGE, 1001)
  T.eq("Driver Status once unbound", Properties["Driver Status"], "Not connected to bridge")
  finish(env)
end

T.section("packet for this serial sets variables and fires events")
do
  local env = load({ serial = SERIAL })
  packet("obs_st")
  T.eq("Temperature", Variables["Temperature"], "72.3")
  T.eq("Humidity", tonumber(Variables["Humidity"]), 50.3)
  T.eq("Precipitation Type", Variables["Precipitation Type"], "None")
  T.eq("Raining", Variables["Raining"], "0")
  T.eq("Online", Variables["Online"], "1")
  T.eq("Station Online fired once", count(fired, "Station Online"), 1)
  T.eq("Driver Status", Properties["Driver Status"], "Online")
  T.eq("Firmware", Properties["Firmware"], "129")
  T.eq("Hub Serial", Properties["Hub Serial"], "HB-00013030")
  T.truthy("Last Update", (Properties["Last Update"] or "") ~= "")
  finish(env)
end

T.section("readings are mirrored into properties with the unit suffix, switching with Units")
do
  local env = load({ serial = SERIAL })
  packet("obs_st", function(m)
    m.hubIp = "192.168.1.50"
  end)
  packet("rapid_wind")
  packet("evt_strike")
  T.eq("Temperature", Properties["Temperature"], "72.3 °F")
  T.eq("Humidity", Properties["Humidity"], "50.3 %")
  T.eq("Pressure", Properties["Pressure"], "30.05 inHg")
  T.eq("Wind Speed", Properties["Wind Speed"], Variables["Wind Speed"] .. " mph")
  T.eq("Wind Direction", Properties["Wind Direction"], Variables["Wind Direction"] .. " °")
  T.eq("Wind Cardinal has no suffix", Properties["Wind Cardinal"], Variables["Wind Cardinal"])
  T.eq("Rain Today", Properties["Rain Today"], "0 in")
  T.eq("Rain Rate", Properties["Rain Rate"], "0 in/h")
  T.eq("Last Strike Distance", Properties["Last Strike Distance"], Variables["Last Strike Distance"] .. " mi")
  T.eq("UV Index has no suffix", Properties["UV Index"], Variables["UV Index"])
  T.eq("Battery", Properties["Battery"], Variables["Battery"] .. " V")
  T.eq("Precipitation Type", Properties["Precipitation Type"], "None")
  T.eq("Last Update", Properties["Last Update"], Variables["Last Update"])
  T.truthy("Last Update set", Variables["Last Update"] ~= "")
  UpdateProperty("Units", "Metric", true)
  T.eq("Temperature in C", Properties["Temperature"], "22.4 °C")
  T.eq("Pressure in mb", Properties["Pressure"], "1017.6 mb")
  T.eq("Wind Speed in m/s", Properties["Wind Speed"], Variables["Wind Speed"] .. " m/s")
  T.eq("Rain Today in mm", Properties["Rain Today"], "0 mm")
  T.eq("Rain Rate in mm/h", Properties["Rain Rate"], "0 mm/h")
  T.eq("Last Strike Distance in km", Properties["Last Strike Distance"], Variables["Last Strike Distance"] .. " km")
  UpdateProperty("Units", "Imperial", true)
  T.eq("Temperature back in F", Properties["Temperature"], "72.3 °F")
  finish(env)
end

T.section("Raining, Hailing and Online show Yes or No")
do
  local env = load({ serial = SERIAL })
  T.eq("Online before data", Properties["Online"], "No")
  packet("obs_st", function(m)
    m.precipType = 1
    m.rainMinute = 0.2
  end)
  T.eq("Raining", Properties["Raining"], "Yes")
  T.eq("Hailing", Properties["Hailing"], "No")
  T.eq("Online", Properties["Online"], "Yes")
  packet("obs_st", function(m)
    m.time = m.time + 60
    m.precipType = 0
    m.rainMinute = 0
  end)
  T.eq("Raining stopped", Properties["Raining"], "No")
  finish(env)
end

T.section("Model is set at init, and Hub IP from the routed message")
do
  local env = load({ serial = SERIAL })
  T.eq("Model", Properties["Model"], "Tempest")
  packet("obs_st", function(m)
    m.hubIp = "192.168.1.50"
  end)
  T.eq("Hub IP", Properties["Hub IP"], "192.168.1.50")
  local before = writesOf("Hub IP")
  packet("rapid_wind", function(m)
    m.hubIp = "192.168.1.50"
  end)
  T.eq("not rewritten when unchanged", writesOf("Hub IP"), before)
  packet("device_status", function(m)
    m.hubIp = "192.168.1.51"
  end)
  T.eq("Hub IP changes", Properties["Hub IP"], "192.168.1.51")
  finish(env)
end

T.section("rain start, lightning strike and device status")
do
  local env = load({ serial = SERIAL })
  packet("evt_precip")
  packet("evt_precip")
  T.eq("Rain Start fired once (a repeat is ignored)", count(fired, "Rain Start"), 1)
  packet("evt_strike")
  T.eq("Lightning Strike fired", count(fired, "Lightning Strike"), 1)
  T.truthy("Last Strike Distance set", tonumber(Variables["Last Strike Distance"]) ~= nil)
  packet("device_status")
  T.eq("Station RSSI", Properties["Station RSSI"], "-17")
  T.eq("Hub RSSI", Properties["Hub RSSI"], "-87")
  T.truthy("Uptime", (Properties["Uptime"] or "") ~= "")
  T.truthy("Sensor Status", (Properties["Sensor Status"] or "") ~= "")
  T.eq("Battery", tonumber(Variables["Battery"]), 3.5)
  finish(env)
end

T.section("diagnostic properties are written only when they change")
do
  local env = load({ serial = SERIAL })
  packet("device_status")
  local before = writesOf("Station RSSI")
  packet("device_status")
  T.eq("Station RSSI not rewritten", writesOf("Station RSSI"), before)
  packet("device_status", function(m)
    m.rssi = -20
  end)
  T.eq("Station RSSI rewritten on change", writesOf("Station RSSI"), before + 1)
  T.eq("Station RSSI", Properties["Station RSSI"], "-20")
  finish(env)
end

T.section("packet for another serial ignored")
do
  local env = load({ serial = "ST-00000999" })
  packet("obs_st")
  T.eq("Temperature untouched", Variables["Temperature"], "")
  T.eq("no events", fired, {})
  T.eq("Driver Status", Properties["Driver Status"], "Waiting for data")
  finish(env)
end

T.section("malformed packet is dropped")
do
  local env = load({ serial = SERIAL })
  ReceivedFromProxy(1, "WX_PACKET", { SERIAL = "ST-00000512" })
  ReceivedFromProxy(1, "WX_PACKET", {})
  T.eq("no events", fired, {})
  finish(env)
end

T.section("WX_DEVICES fills the Station Serial list")
do
  local env = load({ serial = "" })
  ReceivedFromProxy(1, "WX_DEVICES", { SERIALS = "ST-00000512,ST-00000999" })
  T.eq("list", propertyLists["Station Serial"], "ST-00000512,ST-00000999")
  T.eq("current value passed", propertyListValues["Station Serial"], "")
  finish(env)
end

T.section("WX_DEVICES keeps the current serial in the list")
do
  local env = load({ serial = SERIAL })
  ReceivedFromProxy(1, "WX_DEVICES", { SERIALS = "ST-00000999" })
  T.eq("serial added", propertyLists["Station Serial"], "ST-00000999," .. SERIAL)
  T.eq("current value passed", propertyListValues["Station Serial"], SERIAL)
  ReceivedFromProxy(1, "WX_DEVICES", { SERIALS = "" })
  T.eq("empty list holds the serial", propertyLists["Station Serial"], SERIAL)
  ReceivedFromProxy(1, "WX_DEVICES", {})
  T.eq("missing list holds the serial", propertyLists["Station Serial"], SERIAL)
  ReceivedFromProxy(1, "WX_DEVICES", { SERIALS = SERIAL .. ",ST-00000999" })
  T.eq("not added twice", propertyLists["Station Serial"], SERIAL .. ",ST-00000999")
  ReceivedFromProxy(1, "WX_DEVICES", { SERIALS = SERIAL .. "9" })
  T.eq("a longer serial is another serial", propertyLists["Station Serial"], SERIAL .. "9," .. SERIAL)
  finish(env)
end

T.section("SET_SERIAL fills only an empty serial")
do
  local env = load({ serial = "" })
  sent = {}
  ReceivedFromProxy(1, "WX_SET_SERIAL", { SERIAL = SERIAL })
  T.eq("serial set", Properties["Station Serial"], SERIAL)
  T.eq("registered with it", lastSent("WX_REGISTER") and lastSent("WX_REGISTER").params.SERIAL, SERIAL)
  ReceivedFromProxy(1, "WX_SET_SERIAL", { SERIAL = "ST-00000999" })
  T.eq("a set serial is kept", Properties["Station Serial"], SERIAL)
  finish(env)
end

T.section("proxy commands on 5001 are ignored without error")
do
  local env = load({ serial = SERIAL })
  sent = {}
  ReceivedFromProxy(5001, "SOME_PROXY_HOUSEKEEPING", { FOO = "bar" })
  ReceivedFromProxy(5001, "WX_SET_SERIAL", { SERIAL = "ST-00000999" })
  ReceivedFromProxy(5001, "WX_DUPLICATE", {})
  ReceivedFromProxy(5001, "WX_HELLO", {})
  ReceivedFromProxy(5001, "WX_PACKET", Link.encodePacket(assert(Packet.decode(fixture("obs_st")))[1]))
  T.eq("serial kept", Properties["Station Serial"], SERIAL)
  T.eq("no WX_REGISTER", sentTo("WX_REGISTER"), {})
  T.eq("Driver Status", Properties["Driver Status"], "Waiting for data")
  T.eq("Temperature untouched", Variables["Temperature"], "")
  OnBindingChanged(5001, "WEATHER_STATION", true, 900, 1)
  T.eq("no WX_REGISTER on a proxy binding change", sentTo("WX_REGISTER"), {})
  finish(env)
end

T.section("WX_DUPLICATE shows Duplicate serial until this station's packets arrive")
do
  local env = load({ serial = SERIAL })
  ReceivedFromProxy(1, "WX_DUPLICATE", {})
  T.eq("Driver Status", Properties["Driver Status"], "Duplicate serial")
  env.clock.run(30000)
  T.eq("kept across the status timer", Properties["Driver Status"], "Duplicate serial")
  packet("obs_st")
  T.eq("cleared by a packet for this serial", Properties["Driver Status"], "Online")
  finish(env)
end

T.section("Units change re-emits variables")
do
  local env = load({ serial = SERIAL })
  packet("obs_st")
  UpdateProperty("Units", "Metric", true)
  T.eq("Temperature in C", tonumber(Variables["Temperature"]), 22.4)
  T.eq("Pressure in mb", tonumber(Variables["Pressure"]), 1017.6)
  UpdateProperty("Units", "Imperial", true)
  T.eq("Temperature in F", tonumber(Variables["Temperature"]), 72.3)
  finish(env)
end

T.section("conditionals read the model")
do
  local env = load({ serial = SERIAL })
  T.falsy("IS_ONLINE before data", TestCondition("IS_ONLINE", {}))
  packet("obs_st", function(m)
    m.precipType = 3
  end)
  T.truthy("IS_RAINING", TestCondition("IS_RAINING", {}))
  T.truthy("IS_HAILING", TestCondition("IS_HAILING", {}))
  T.truthy("IS_ONLINE", TestCondition("IS_ONLINE", {}))
  T.falsy("IS_RAINING tested against False", TestCondition("IS_RAINING", { VALUE = "False" }))
  T.truthy("IS_RAINING tested against True", TestCondition("IS_RAINING", { VALUE = "True" }))
  packet("obs_st", function(m)
    m.time = m.time + 60
    m.precipType = 0
  end)
  T.falsy("IS_RAINING after it stops", TestCondition("IS_RAINING", {}))
  T.falsy("IS_HAILING after it stops", TestCondition("IS_HAILING", {}))
  T.truthy("IS_RAINING tested against False", TestCondition("IS_RAINING", { VALUE = "False" }))
  finish(env)
end

T.section("totals persist and restore")
do
  local env = load({ serial = SERIAL })
  packet("obs_st", function(m)
    m.rainMinute = 0.5
  end)
  local today = tonumber(Variables["Rain Today"])
  T.truthy("rain counted", today and today > 0, Variables["Rain Today"])
  env.clock.run(TOTALS_FLUSH_MS) -- the write-behind interval
  finish(env)
  env = load({ serial = SERIAL, restart = true })
  T.eq("Rain Today unchanged after restart", tonumber(Variables["Rain Today"]), today)
  packet("obs_st", function(m)
    m.time = m.time + 60
    m.rainMinute = 0
  end)
  T.eq("restored totals carry on", tonumber(Variables["Rain Today"]), today)
  finish(env)
end

T.section("a Units change after a restart re-emits the restored last strike")
do
  local env = load({ serial = SERIAL })
  packet("evt_strike")
  env.clock.run(TOTALS_FLUSH_MS)
  T.eq("Last Strike Distance in mi", Properties["Last Strike Distance"], "16.8 mi")
  local time = Variables["Last Strike Time"]
  finish(env)
  env = load({ serial = SERIAL, restart = true })
  T.eq("restored in mi", Properties["Last Strike Distance"], "16.8 mi")
  UpdateProperty("Units", "Metric", true)
  T.eq("Last Strike Distance variable in km", tonumber(Variables["Last Strike Distance"]), 27)
  T.eq("Last Strike Distance property in km", Properties["Last Strike Distance"], "27 km")
  T.eq("Last Strike Time kept", Variables["Last Strike Time"], time)
  finish(env)
end

T.section("properties take their unit suffix from the model's units")
do
  local env = load({ serial = SERIAL })
  packet("obs_st")
  -- Properties["Units"] can differ from what the model holds, e.g. before OnPropertyChanged runs.
  Properties["Units"] = "Metric"
  packet("obs_st", function(m)
    m.time = m.time + 60
  end)
  T.eq("Temperature", Properties["Temperature"], "72.3 °F")
  finish(env)
end

T.section("totals are written only after obs or a strike")
do
  local env = load({ serial = SERIAL })
  local writes = 0
  local realSet = C4.PersistSetValue
  C4.PersistSetValue = function(self, key, ...)
    if key == "Totals" then
      writes = writes + 1
    end
    return realSet(self, key, ...)
  end
  packet("rapid_wind")
  packet("device_status")
  env.clock.run(TOTALS_FLUSH_MS)
  T.eq("not after wind or status", writes, 0)
  packet("obs_st")
  env.clock.run(TOTALS_FLUSH_MS - 1000)
  T.eq("not before the write-behind interval", writes, 0)
  env.clock.run(1000)
  T.eq("once after an obs", writes, 1)
  C4.PersistSetValue = realSet
  finish(env)
end

T.section("goes offline via timer")
do
  local env = load({ serial = SERIAL })
  packet("obs_st")
  fired = {}
  env.clock.run(4 * 60000)
  T.eq("Online", Variables["Online"], "0")
  T.eq("Station Offline fired", fired, { "Station Offline" })
  T.truthy("Driver Status", (Properties["Driver Status"] or ""):match("^Offline %(no data for %d+ min%)$"))
  T.falsy("IS_ONLINE", TestCondition("IS_ONLINE", {}))
  packet("obs_st", function(m)
    m.time = m.time + 300
  end)
  T.eq("Station Online fired again", fired, { "Station Offline", "Station Online" })
  T.eq("back Online", Properties["Driver Status"], "Online")
  finish(env)
end

T.section("variable changes from rapid wind wait for the write-behind")
do
  local env = load({ serial = SERIAL })
  packet("obs_st")
  packet("rapid_wind")
  env.clock.run(60000) -- every variable exists and every write has gone out
  local writes = 0
  local realSet = C4.PersistSetValue
  C4.PersistSetValue = function(self, key, ...)
    if key == "Values" then
      writes = writes + 1
    end
    return realSet(self, key, ...)
  end
  for i = 1, 5 do
    packet("rapid_wind", function(m)
      m.speed = 2 + i
      m.dir = 100 + i * 10
    end)
  end
  T.eq("Wind Speed updated", tonumber(Variables["Wind Speed"]) ~= nil, true)
  T.eq("no immediate Values writes", writes, 0)
  env.clock.run(60000)
  T.eq("one write at the flush", writes, 1)
  C4.PersistSetValue = realSet
  finish(env)
end

T.section("changing Station Serial clears the old station's data")
do
  local env = load({ serial = SERIAL })
  packet("obs_st", function(m)
    m.rainMinute = 0.5
    m.precipType = 1
  end)
  ReceivedFromProxy(1, "WX_NEARCAST", {
    LAST_HOUR = "0",
    TODAY = "25.4",
    LAST_24H = "25.4",
    YESTERDAY = "0",
    UPDATED = tostring(CLOCK_START / 1000),
    AVAILABLE = "1",
  })
  T.eq("NearCast in use", Properties["Rain Source In Use"], "NearCast")
  T.truthy("raining", TestCondition("IS_RAINING", {}))
  ReceivedFromProxy(1, "WX_FORECAST", {
    T_HIGH = "25",
    NH_TEMP = "20",
    UPDATED = tostring(CLOCK_START / 1000),
    V = "1",
  })
  T.eq("forecast shown", tonumber(Variables["Today High"]), 77)
  env.clock.run(60000)
  UpdateProperty("Station Serial", "ST-00000999", true)
  T.eq("the old station's forecast blank", Variables["Today High"], "")
  T.eq("its next hour blank", Variables["Forecast Temperature"], "")
  ShimPersistLand()
  T.eq("saved totals deleted", C4:PersistGetValue("Totals"), nil)
  T.eq("NearCast of the old station cleared", Properties["NearCast Rain Today"], "")
  T.eq("Rain Source In Use", Properties["Rain Source In Use"], "Local Station (NearCast unavailable)")
  T.eq("Online", Variables["Online"], "0")
  T.falsy("Raining cleared", TestCondition("IS_RAINING", {}))
  T.eq("Driver Status", Properties["Driver Status"], "Waiting for data")
  T.eq("current conditions left in place", Variables["Temperature"], "72.3")
  T.eq("the old station's Rain Today blank", Variables["Rain Today"], "")
  T.eq("its Rain Last 24 Hours blank", Variables["Rain Last 24 Hours"], "")
  T.eq("its Rain Today property blank", Properties["Rain Today"], "")
  env.clock.run(4 * 60000)
  T.eq("still Waiting for data until the new station's obs", Properties["Driver Status"], "Waiting for data")
  fired = {}
  packet("obs_st", function(m)
    m.serial = "ST-00000999"
    m.time = m.time + 300
    m.rainMinute = 0
  end)
  T.eq("Rain Today starts again", tonumber(Variables["Rain Today"]), 0)
  T.eq("Station Online for the new station", fired, { "Station Online" })
  finish(env)
end

T.section("saved totals of another serial are not restored")
do
  local env = load({ serial = SERIAL })
  packet("obs_st", function(m)
    m.rainMinute = 0.5
  end)
  env.clock.run(TOTALS_FLUSH_MS)
  finish(env)
  env = load({ serial = "ST-00000999", restart = true })
  packet("obs_st", function(m)
    m.serial = "ST-00000999"
    m.time = m.time + 60
    m.rainMinute = 0
  end)
  T.eq("Rain Today", tonumber(Variables["Rain Today"]), 0)
  finish(env)
end

T.section("no Station Online event after a restart when the station was online")
do
  local env = load({ serial = SERIAL })
  packet("obs_st")
  env.clock.run(60000)
  finish(env)
  env = load({ serial = SERIAL, restart = true })
  T.eq("Online kept", Variables["Online"], "1")
  packet("obs_st", function(m)
    m.time = m.time + 120
  end)
  T.eq("no Station Online", fired, {})
  T.eq("Online", Variables["Online"], "1")
  T.eq("Driver Status", Properties["Driver Status"], "Online")
  fired = {}
  env.clock.run(4 * 60000)
  T.eq("offline still detected", fired, { "Station Offline" })
  finish(env)
end

T.section("an offline station restarted fires Station Online on its first obs")
do
  local env = load({ serial = SERIAL })
  packet("obs_st")
  env.clock.run(4 * 60000)
  T.eq("offline", Variables["Online"], "0")
  env.clock.run(60000)
  finish(env)
  env = load({ serial = SERIAL, restart = true })
  packet("obs_st", function(m)
    m.time = m.time + 600
  end)
  T.eq("Station Online", fired, { "Station Online" })
  finish(env)
end

T.section("OnDriverDestroyed flushes waiting writes and stops the timer")
do
  local env = load({ serial = SERIAL })
  packet("obs_st", function(m)
    m.rainMinute = 0.5
  end)
  OnDriverDestroyed()
  ShimPersistLand()
  local saved = require("lib.persist"):get("Totals")
  T.eq("Totals written with the serial", type(saved) == "table" and saved.serial, SERIAL)
  local stored = C4:PersistGetValue("Values")
  T.truthy("Values written", stored ~= nil and stored ~= "")
  fired = {}
  env.clock.run(10 * 60000)
  T.eq("no offline check after destroy", fired, {})
  finish(env)
end

T.section("a restored online station with no obs goes offline after 3 minutes")
do
  local env = load({ serial = SERIAL })
  packet("obs_st")
  env.clock.run(60000)
  finish(env)
  env = load({ serial = SERIAL, restart = true })
  T.eq("Online kept", Variables["Online"], "1")
  T.truthy("IS_ONLINE kept", TestCondition("IS_ONLINE", {}))
  T.eq("Driver Status", Properties["Driver Status"], "Online")
  env.clock.run(4 * 60000)
  T.eq("Station Offline fired", fired, { "Station Offline" })
  T.eq("Online", Variables["Online"], "0")
  T.falsy("IS_ONLINE", TestCondition("IS_ONLINE", {}))
  T.truthy("Driver Status", (Properties["Driver Status"] or ""):match("^Offline %(no data for %d+ min%)$"))
  finish(env)
end

T.section("conditionals match the restored rain flags")
do
  local env = load({ serial = SERIAL })
  packet("obs_st", function(m)
    m.precipType = 3
    m.rainMinute = 0.2
  end)
  env.clock.run(60000)
  finish(env)
  env = load({ serial = SERIAL, restart = true })
  T.eq("Raining variable", Variables["Raining"], "1")
  T.truthy("IS_RAINING conditional before any obs", TestCondition("IS_RAINING", {}))
  T.truthy("IS_HAILING conditional before any obs", TestCondition("IS_HAILING", {}))
  finish(env)
end

T.section("going offline clears rain and the totals decay")
do
  local env = load({ serial = SERIAL })
  packet("obs_st", function(m)
    m.precipType = 1
    m.rainMinute = 0.5
  end)
  T.eq("Raining", Variables["Raining"], "1")
  T.truthy("Rain Last 24 Hours counted", tonumber(Variables["Rain Last 24 Hours"]) > 0)
  env.clock.run(4 * 60000)
  T.eq("Raining cleared", Variables["Raining"], "0")
  T.falsy("IS_RAINING conditional", TestCondition("IS_RAINING", {}))
  T.eq("Rain Rate", tonumber(Variables["Rain Rate"]), 0)
  env.clock.run(25 * 3600 * 1000)
  T.eq("Rain Last 24 Hours decayed", tonumber(Variables["Rain Last 24 Hours"]), 0)
  T.eq("Rain Last Hour decayed", tonumber(Variables["Rain Last Hour"]), 0)
  T.eq("Rain Today reset on the controller's new date", tonumber(Variables["Rain Today"]), 0)
  finish(env)
end

T.section("an obs far in the future is ignored")
do
  local env = load({ serial = SERIAL })
  packet("obs_st", function(m)
    m.time = m.time + 3 * 86400
    m.rainMinute = 0.5
  end)
  T.eq("no events", fired, {})
  T.eq("Temperature untouched", Variables["Temperature"], "")
  T.eq("Driver Status", Properties["Driver Status"], "Waiting for data")
  packet("obs_st")
  T.eq("a normal obs counts", tonumber(Variables["Rain Today"]), 0)
  T.eq("Station Online", fired, { "Station Online" })
  finish(env)
end

--- Controller time at CLOCK_START, in seconds.
local T0 = CLOCK_START / 1000

--- WX_FORECAST params as the bridge sends them: every slot present, "" for none.
local function forecastParams(over)
  local Forecast = require("weatherflow.forecast")
  local p = { V = "1" }
  for _, slot in ipairs(Forecast.SLOTS) do
    p[slot.key] = ""
  end
  p.NH_TEMP = "20"
  p.NH_RAIN_CHANCE = "40"
  p.NH_CONDITIONS = "Partly Cloudy"
  p.T_HIGH = "25"
  p.T_LOW = "10"
  p.T_RAIN_CHANCE = "60"
  p.T_RAIN_TYPE = "Rain"
  p.T_EXPECTED_RAIN = "12.7"
  p.UPDATED = tostring(T0)
  for k, v in pairs(over or {}) do
    p[k] = v
  end
  return p
end

local function nearcast(over)
  local p = {
    LAST_HOUR = "1",
    TODAY = "25.4",
    LAST_24H = "50.8",
    YESTERDAY = "2",
    UPDATED = tostring(T0),
    AVAILABLE = "1",
    V = "1",
  }
  for k, v in pairs(over or {}) do
    p[k] = v
  end
  ReceivedFromProxy(1, "WX_NEARCAST", p)
end

local function rainyObs()
  packet("obs_st", function(m)
    m.rainMinute = 0.254
  end)
end

T.section("forecast params become variables with units")
do
  local env = load({ serial = SERIAL })
  ReceivedFromProxy(1, "WX_FORECAST", forecastParams())
  T.eq("Today High variable is numeric", tonumber(Variables["Today High"]), 77)
  T.eq("Today High property", Properties["Today High"], "77 °F")
  T.eq("Today Low", Properties["Today Low"], "50 °F")
  T.eq("Today Rain Chance", Properties["Today Rain Chance"], "60 %")
  T.eq("Today Expected Rain", Properties["Today Expected Rain"], "0.5 in")
  T.eq("Today Rain Type", Variables["Today Rain Type"], "Rain")
  T.eq("Forecast Conditions", Properties["Forecast Conditions"], "Partly Cloudy")
  T.eq("Forecast Temperature", tonumber(Variables["Forecast Temperature"]), 68)
  T.eq("missing slot is empty", Variables["Tomorrow High"], "")
  T.eq("Forecast Updated", Variables["Forecast Updated"], os.date("%Y-%m-%d %H:%M:%S", T0))
  T.eq("Forecast Status", Properties["Forecast Status"], "OK")
  finish(env)
end

T.section("late init creates every forecast variable")
do
  local env = load({ serial = SERIAL })
  local Forecast = require("weatherflow.forecast")
  for _, slot in ipairs(Forecast.SLOTS) do
    T.truthy(slot.name .. " exists", Variables[slot.name] ~= nil)
    if slot.varType == "STRING" then
      T.eq(slot.name .. " empty", Variables[slot.name], "")
    end
  end
  finish(env)
end

T.section("units change re-emits forecast")
do
  local env = load({ serial = SERIAL })
  ReceivedFromProxy(1, "WX_FORECAST", forecastParams())
  UpdateProperty("Units", "Metric", true)
  T.eq("Today High in C", tonumber(Variables["Today High"]), 25)
  T.eq("Today High property in C", Properties["Today High"], "25 °C")
  T.eq("Today Expected Rain in mm", Properties["Today Expected Rain"], "12.7 mm")
  T.eq("text slot kept", Variables["Forecast Conditions"], "Partly Cloudy")
  finish(env)
end

T.section("nearcast is the default source")
do
  local env = load({ serial = SERIAL })
  T.eq("Rain Source default", Properties["Rain Source"], "NearCast")
  rainyObs()
  nearcast()
  T.eq("Rain Today from NearCast", tonumber(Variables["Rain Today"]), 1)
  T.eq("Rain Last 24 Hours from NearCast", tonumber(Variables["Rain Last 24 Hours"]), 2)
  T.eq("Rain Today property", Properties["Rain Today"], "1 in")
  T.eq("NearCast Rain Today", Properties["NearCast Rain Today"], "1 in")
  T.eq("Local Rain Today", Properties["Local Rain Today"], "0.01 in")
  T.eq("Rain Source In Use", Properties["Rain Source In Use"], "NearCast")
  packet("obs_st", function(m)
    m.time = m.time + 60
    m.rainMinute = 0.254
  end)
  T.eq("an obs keeps NearCast", tonumber(Variables["Rain Today"]), 1)
  T.eq("Local Rain Today counts", Properties["Local Rain Today"], "0.02 in")
  finish(env)
end

T.section("local station source uses local totals")
do
  local env = load({ serial = SERIAL })
  rainyObs()
  nearcast()
  UpdateProperty("Rain Source", "Local Station", true)
  T.eq("Rain Today local", tonumber(Variables["Rain Today"]), 0.01)
  T.eq("Rain Source In Use", Properties["Rain Source In Use"], "Local Station")
  T.eq("NearCast still shown", Properties["NearCast Rain Today"], "1 in")
  UpdateProperty("Rain Source", "NearCast", true)
  T.eq("back to NearCast", tonumber(Variables["Rain Today"]), 1)
  finish(env)
end

T.section("stale nearcast falls back to local")
do
  local env = load({ serial = SERIAL })
  rainyObs()
  nearcast()
  env.clock.run(3600 * 1000)
  T.eq("fresh at an hour", Properties["Rain Source In Use"], "NearCast")
  env.clock.run(30000) -- the first 30 s check past 3601 s
  T.eq("Rain Source In Use", Properties["Rain Source In Use"], "Local Station (NearCast unavailable)")
  T.eq("Rain Today local", tonumber(Variables["Rain Today"]), 0.01)
  finish(env)
end

T.section("an old bridge with no cloud messages uses local rain")
do
  local env = load({ serial = SERIAL })
  rainyObs()
  T.eq("Rain Today local", tonumber(Variables["Rain Today"]), 0.01)
  T.eq("Rain Source In Use", Properties["Rain Source In Use"], "Local Station (NearCast unavailable)")
  finish(env)
end

T.section("not in account falls back to local rain")
do
  local env = load({ serial = SERIAL })
  rainyObs()
  nearcast()
  ReceivedFromProxy(1, "WX_CLOUD_STATUS", { STATUS = "not in account", V = "1" })
  T.eq("Cloud Data", Properties["Cloud Data"], "Not in WeatherFlow account")
  T.eq("Rain Today local", tonumber(Variables["Rain Today"]), 0.01)
  T.eq("Rain Source In Use", Properties["Rain Source In Use"], "Local Station (NearCast unavailable)")
  T.eq("NearCast Rain Today blank", Properties["NearCast Rain Today"], "")
  ReceivedFromProxy(1, "WX_CLOUD_STATUS", { STATUS = "not configured", V = "1" })
  T.eq("Cloud Data not configured", Properties["Cloud Data"], "Not configured")
  ReceivedFromProxy(1, "WX_CLOUD_STATUS", { STATUS = "Token rejected", V = "1" })
  T.eq("an error shows as sent", Properties["Cloud Data"], "Token rejected")
  ReceivedFromProxy(1, "WX_CLOUD_STATUS", { STATUS = "ok", V = "1" })
  T.eq("ok", Properties["Cloud Data"], "OK")
  finish(env)
end

T.section("nearcast values survive restart")
do
  local env = load({ serial = SERIAL })
  rainyObs()
  nearcast()
  env.clock.run(TOTALS_FLUSH_MS)
  finish(env)
  env = load({ serial = SERIAL, restart = true, clockStart = CLOCK_START + TOTALS_FLUSH_MS })
  T.eq("Rain Source In Use", Properties["Rain Source In Use"], "NearCast")
  T.eq("NearCast Rain Today", Properties["NearCast Rain Today"], "1 in")
  packet("obs_st", function(m)
    m.time = m.time + 360
    m.rainMinute = 0
  end)
  T.eq("Rain Today still NearCast", tonumber(Variables["Rain Today"]), 1)
  finish(env)
end

T.section("forecast stale after 3h")
do
  local env = load({ serial = SERIAL })
  ReceivedFromProxy(1, "WX_FORECAST", forecastParams())
  env.clock.run(3 * 3600 * 1000)
  T.eq("OK at 3 h", Properties["Forecast Status"], "OK")
  env.clock.run(60000)
  T.eq("stale", Properties["Forecast Status"], "Stale since " .. os.date("%Y-%m-%d %H:%M:%S", T0))
  T.eq("Today High blank", Variables["Today High"], "")
  T.eq("Today High property blank", Properties["Today High"], "")
  T.eq("Today Rain Chance blank", Variables["Today Rain Chance"], "")
  T.eq("Forecast Temperature blank", Variables["Forecast Temperature"], "")
  T.eq("Forecast Conditions blank", Variables["Forecast Conditions"], "")
  T.eq("Today Rain Type blank", Variables["Today Rain Type"], "")
  T.eq("Forecast Updated kept", Variables["Forecast Updated"], os.date("%Y-%m-%d %H:%M:%S", T0))
  ReceivedFromProxy(1, "WX_FORECAST", forecastParams({ UPDATED = tostring(T0 + 3 * 3600 + 60) }))
  T.eq("OK again", Properties["Forecast Status"], "OK")
  T.eq("values back", tonumber(Variables["Today High"]), 77)
  T.eq("Forecast Temperature back", tonumber(Variables["Forecast Temperature"]), 68)
  finish(env)
end

T.section("a resent forecast already older than 3 h is blank at once")
do
  local env = load({ serial = SERIAL })
  ReceivedFromProxy(1, "WX_FORECAST", forecastParams({ UPDATED = tostring(T0 - 3 * 3600 - 60) }))
  T.eq("Today High blank", Variables["Today High"], "")
  T.eq("Forecast Temperature blank", Variables["Forecast Temperature"], "")
  T.eq(
    "Forecast Updated shows the fetch",
    Variables["Forecast Updated"],
    os.date("%Y-%m-%d %H:%M:%S", T0 - 3 * 3600 - 60)
  )
  T.eq("stale", Properties["Forecast Status"], "Stale since " .. os.date("%Y-%m-%d %H:%M:%S", T0 - 3 * 3600 - 60))
  finish(env)
end

T.section("Today and Tomorrow blank at local midnight until a forecast arrives that day")
do
  local d = os.date("*t", T0)
  local midnight = os.time({ year = d.year, month = d.month, day = d.day + 1, hour = 0, min = 0, sec = 0 })
  local start = midnight - 1800
  local env = load({ serial = SERIAL, clockStart = start * 1000 })
  ReceivedFromProxy(1, "WX_FORECAST", forecastParams({ UPDATED = tostring(start), M_HIGH = "18" }))
  T.eq("Today High", tonumber(Variables["Today High"]), 77)
  T.eq("Tomorrow High", tonumber(Variables["Tomorrow High"]), 64.4)
  env.clock.run(1800 * 1000 + 30000)
  T.eq("Today High blank after midnight", Variables["Today High"], "")
  T.eq("Today Rain Chance blank", Variables["Today Rain Chance"], "")
  T.eq("Tomorrow High blank", Variables["Tomorrow High"], "")
  T.eq("Today Rain Type blank", Variables["Today Rain Type"], "")
  T.eq("the next hour is kept", tonumber(Variables["Forecast Temperature"]), 68)
  T.eq("Forecast Status OK", Properties["Forecast Status"], "OK")
  ReceivedFromProxy(1, "WX_FORECAST", forecastParams({ UPDATED = tostring(start) }))
  T.eq("a resend after midnight fills Today again", tonumber(Variables["Today High"]), 77)
  finish(env)
end

T.section("not configured and not in account blank every forecast slot")
do
  for _, status in ipairs({ "not configured", "not in account" }) do
    local env = load({ serial = SERIAL })
    ReceivedFromProxy(1, "WX_FORECAST", forecastParams())
    ReceivedFromProxy(1, "WX_CLOUD_STATUS", { STATUS = status, V = "1" })
    T.eq(status .. ": Today High blank", Variables["Today High"], "")
    T.eq(status .. ": Forecast Temperature blank", Variables["Forecast Temperature"], "")
    T.eq(status .. ": Forecast Conditions blank", Variables["Forecast Conditions"], "")
    T.eq(status .. ": Forecast Updated kept", Variables["Forecast Updated"], os.date("%Y-%m-%d %H:%M:%S", T0))
    env.clock.run(60000)
    T.eq(status .. ": stays blank", Variables["Today High"], "")
    ReceivedFromProxy(1, "WX_CLOUD_STATUS", { STATUS = "Offline, retrying", V = "1" })
    T.eq(status .. ": still blank while offline", Variables["Today High"], "")
    ReceivedFromProxy(1, "WX_CLOUD_STATUS", { STATUS = "ok", V = "1" })
    T.eq(status .. ": ok shows the forecast again", tonumber(Variables["Today High"]), 77)
    finish(env)
  end
end

T.section("a stale forecast is still blank after a restart, and a fresh one converts on a Units change")
do
  local env = load({ serial = SERIAL })
  ReceivedFromProxy(1, "WX_FORECAST", forecastParams())
  env.clock.run(TOTALS_FLUSH_MS)
  finish(env)
  env = load({ serial = SERIAL, restart = true, clockStart = CLOCK_START + TOTALS_FLUSH_MS })
  T.eq("restored", tonumber(Variables["Today High"]), 77)
  UpdateProperty("Units", "Metric", true)
  T.eq("converted after the restart", tonumber(Variables["Today High"]), 25)
  finish(env)
  env = load({ serial = SERIAL, restart = true, clockStart = CLOCK_START + 4 * 3600 * 1000 })
  T.eq("blank at init once stale", Variables["Today High"], "")
  T.eq("stale", Properties["Forecast Status"], "Stale since " .. os.date("%Y-%m-%d %H:%M:%S", T0))
  finish(env)
end

T.section("unknown cloud command ignored")
do
  local env = load({ serial = SERIAL })
  ReceivedFromProxy(1, "WX_SOMETHING_NEW", { STATUS = "x", V = "1" })
  ReceivedFromProxy(1, "WX_CLOUD_STATUS", { V = "1" })
  ReceivedFromProxy(5001, "WX_FORECAST", forecastParams())
  ReceivedFromProxy(5001, "WX_NEARCAST", { TODAY = "1", UPDATED = tostring(T0), AVAILABLE = "1" })
  ReceivedFromProxy(5001, "WX_CLOUD_STATUS", { STATUS = "ok" })
  T.eq("Today High untouched", Variables["Today High"], "")
  T.eq("Cloud Data untouched", Properties["Cloud Data"], "")
  T.eq("no NearCast", Properties["NearCast Rain Today"] or "", "")
  finish(env)
end

T.section("switching to Local Station right after a restart uses the restored local totals")
do
  local env = load({ serial = SERIAL })
  rainyObs()
  nearcast()
  env.clock.run(TOTALS_FLUSH_MS)
  finish(env)
  env = load({ serial = SERIAL, restart = true, clockStart = CLOCK_START + TOTALS_FLUSH_MS })
  T.eq("NearCast after restart", tonumber(Variables["Rain Today"]), 1)
  UpdateProperty("Rain Source", "Local Station", true)
  T.eq("restored local value", tonumber(Variables["Rain Today"]), 0.01)
  T.eq("Rain Source In Use", Properties["Rain Source In Use"], "Local Station")
  finish(env)
end

T.section("a partial WX_NEARCAST falls back to local")
do
  local env = load({ serial = SERIAL })
  rainyObs()
  nearcast({ YESTERDAY = "" })
  T.eq("Rain Source In Use", Properties["Rain Source In Use"], "Local Station (NearCast unavailable)")
  T.eq("Rain Today local", tonumber(Variables["Rain Today"]), 0.01)
  finish(env)
end

--- Counts C4:PersistSetValue calls per key while `body` runs, landing nothing early.
local function persistWritesDuring(body)
  local writes = {}
  local realSet = C4.PersistSetValue
  C4.PersistSetValue = function(self, key, ...)
    writes[key] = (writes[key] or 0) + 1
    return realSet(self, key, ...)
  end
  local ok, err = pcall(body)
  C4.PersistSetValue = realSet
  assert(ok, err)
  return writes
end

T.section("cloud messages, Units and Rain Source wait for the write-behind")
do
  local env = load({ serial = SERIAL })
  rainyObs()
  ReceivedFromProxy(1, "WX_FORECAST", forecastParams())
  nearcast()
  UpdateProperty("Units", "Metric", true)
  UpdateProperty("Units", "Imperial", true)
  UpdateProperty("Rain Source", "Local Station", true)
  UpdateProperty("Rain Source", "NearCast", true)
  env.clock.run(TOTALS_FLUSH_MS) -- every variable exists and every write has gone out
  local writes = persistWritesDuring(function()
    ReceivedFromProxy(1, "WX_FORECAST", forecastParams({ T_HIGH = "26", UPDATED = tostring(T0 + 60) }))
  end)
  T.eq("Today High updated", tonumber(Variables["Today High"]), 78.8)
  T.eq("a forecast writes nothing at once", writes, {})
  writes = persistWritesDuring(function()
    nearcast({ TODAY = "30", UPDATED = tostring(T0 + 60) })
  end)
  T.eq("a NearCast writes nothing at once", writes, {})
  writes = persistWritesDuring(function()
    ReceivedFromProxy(1, "WX_CLOUD_STATUS", { STATUS = "Offline, retrying", V = "1" })
    ReceivedFromProxy(1, "WX_CLOUD_STATUS", { STATUS = "not in account", V = "1" })
  end)
  T.eq("a cloud status writes nothing at once", writes, {})
  writes = persistWritesDuring(function()
    UpdateProperty("Units", "Metric", true)
    UpdateProperty("Rain Source", "Local Station", true)
  end)
  T.eq("Units and Rain Source write nothing at once", writes, {})
  writes = persistWritesDuring(function()
    env.clock.run(TOTALS_FLUSH_MS)
  end)
  T.eq("one Totals write at the flush", writes.Totals, 1)
  T.eq("one Values write at the flush", writes.Values, 1)
  finish(env)
end

T.section("NearCast before any obs, then Local Station, blanks the main rain")
do
  local env = load({ serial = SERIAL })
  nearcast()
  T.eq("NearCast value", tonumber(Variables["Rain Today"]), 1)
  UpdateProperty("Rain Source", "Local Station", true)
  T.eq("blank, not NearCast's", Variables["Rain Today"], "")
  T.eq("property blank", Properties["Rain Today"], "")
  rainyObs()
  T.eq("the first obs fills it", tonumber(Variables["Rain Today"]), 0.01)
  finish(env)
end

local function bindDisplay(env)
  C4:Bind(ME, 2, DISPLAY, 1, DISPLAY_CLASS)
  OnBindingChanged(2, DISPLAY_CLASS, true, DISPLAY, 1)
  return env
end

local function displayStates()
  local out = {}
  for _, m in ipairs(sent) do
    if m.binding == 2 and m.command == "WX_DISPLAY_STATE" then
      out[#out + 1] = JSON:decode(m.params.JSON)
    end
  end
  return out
end

T.section("Units Project follows the project scale")
do
  local env = load({ serial = SERIAL, scale = "CELSIUS" })
  T.eq("default is Project", Properties["Units"], "Project")
  packet("obs_st")
  T.truthy("Temperature in C", (Properties["Temperature"] or ""):find("°C", 1, true) ~= nil)
  sent = {}
  ReceivedFromProxy(1, "WX_HELLO", {})
  T.eq("REGISTER UNITS", lastSent("WX_REGISTER").params.UNITS, "Metric")
  finish(env)
  env = load({ serial = SERIAL, scale = "FAHRENHEIT" })
  packet("obs_st")
  T.truthy("Temperature in F", (Properties["Temperature"] or ""):find("°F", 1, true) ~= nil)
  sent = {}
  ReceivedFromProxy(1, "WX_HELLO", {})
  T.eq("REGISTER UNITS", lastSent("WX_REGISTER").params.UNITS, "Imperial")
  finish(env)
end

T.section("REGISTER asks for the full forecast while a Display is bound")
do
  local env = load({ serial = SERIAL })
  ReceivedFromProxy(1, "WX_HELLO", {})
  T.eq("unbound", lastSent("WX_REGISTER").params.WANTS_FULL, "0")
  sent = {}
  bindDisplay(env)
  T.eq("one REGISTER on bind", sentTo("WX_REGISTER"), { 1 })
  T.eq("bound", lastSent("WX_REGISTER").params.WANTS_FULL, "1")
  sent = {}
  C4:Unbind(DISPLAY, 1)
  OnBindingChanged(2, DISPLAY_CLASS, false, DISPLAY, 1)
  T.eq("one REGISTER on unbind", sentTo("WX_REGISTER"), { 1 })
  T.eq("unbound again", lastSent("WX_REGISTER").params.WANTS_FULL, "0")
  finish(env)
end

T.section("WX_DISPLAY_HELLO gets state at once")
do
  local env = bindDisplay(load({ serial = SERIAL }))
  packet("obs_st")
  sent = {}
  ReceivedFromProxy(2, "WX_DISPLAY_HELLO", {})
  local states = displayStates()
  T.eq("one state", #states, 1)
  T.truthy("SI temperature", type(states[1].si.Temperature) == "number" and states[1].si.Temperature < 40)
  T.eq("units", states[1].units, "Imperial")
  T.eq("online", states[1].online, true)
  T.eq("serial", states[1].serial, SERIAL)
  T.eq("sent on the command channel", lastSent("WX_DISPLAY_STATE").binding, 2)
  finish(env)
end

T.section("going offline sends the Display one state with online false")
do
  local env = bindDisplay(load({ serial = SERIAL }))
  packet("obs_st")
  T.eq("online after the obs", displayStates()[#displayStates()].online, true)
  local before = #displayStates()
  env.clock.run(4 * 60000)
  T.eq("Online variable", Variables["Online"], "0")
  local states = displayStates()
  T.eq("exactly one new state", #states - before, 1)
  T.eq("it says offline", states[#states].online, false)
  finish(env)
end

T.section("obs sends display state, rapid_wind does not")
do
  local env = load({ serial = SERIAL })
  packet("obs_st")
  T.eq("nothing while unbound", sentTo("WX_DISPLAY_STATE"), {})
  bindDisplay(env)
  sent = {}
  packet("obs_st")
  T.eq("obs sends one", #displayStates(), 1)
  sent = {}
  packet("rapid_wind")
  T.eq("rapid_wind sends none", #displayStates(), 0)
  finish(env)
end

T.section("Units change resends display state")
do
  local env = bindDisplay(load({ serial = SERIAL }))
  packet("obs_st")
  sent = {}
  UpdateProperty("Units", "Metric", true)
  local states = displayStates()
  T.eq("one state", #states, 1)
  T.eq("units", states[1].units, "Metric")
  finish(env)
end

T.section("full forecast forwarded to the Display")
do
  local env = bindDisplay(load({ serial = SERIAL }))
  sent = {}
  ReceivedFromProxy(1, "WX_FORECAST_FULL", { JSON = '{"a":1}', V = "1" })
  T.eq("forwarded on 2", sentTo("WX_FORECAST_FULL"), { 2 })
  T.eq("identical JSON", lastSent("WX_FORECAST_FULL").params.JSON, '{"a":1}')
  sent = {}
  ReceivedFromProxy(2, "WX_DISPLAY_HELLO", {})
  T.eq("re-sent on hello", lastSent("WX_FORECAST_FULL").params.JSON, '{"a":1}')
  finish(env)
end

T.finish()
