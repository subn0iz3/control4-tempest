-- drivers/weatherflow_display: the station binding, the page model pushed to the web page, the page
-- link (hello, ping, GET_ALL), the Navigator icon, status and the driver.xml that makes the button work.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_wf_display.lua

local T = require("testlib")
local Link = require("weatherflow.link")
local Json = require("weatherflow.json")
require("c4_shim")
require("c4_json")()
local F = require("c4_fixtures")
local fixture = require("wf_fixture")
local Cloud = require("weatherflow.cloud")
local Icons = require("weatherflow.icons")

local ROOT = F.repoRoot()
local DIR = ROOT .. "/drivers/weatherflow_display"
local ME = C4:GetDeviceID()
local STATION = 710
local STATION_NAME = "Back Yard"
local CLASS = Link.DISPLAY_CLASS
local PROXY = 5001

local fc = assert(Cloud.parseForecast(fixture("cloud/forecast")))
--- Half way through the fixture's fifth hour, so the strip has hours ahead and the 60 s timer
--- crosses no hour.
local NOW = fc.hourly[5].time + 1800

local function readXml()
  local fh = assert(io.open(DIR .. "/driver.xml", "rb"))
  local xml = fh:read("*a")
  fh:close()
  return xml
end

--- What C4:SendToProxy was asked to send, as { binding, command, params, callType, allowEmpty }.
local sent = {}
local realSendToProxy = C4.SendToProxy
C4.SendToProxy = function(self, binding, command, params, callType, allowEmpty, ...)
  sent[#sent + 1] = {
    binding = binding,
    command = command,
    params = params,
    callType = callType,
    allowEmpty = allowEmpty,
  }
  return realSendToProxy(self, binding, command, params, callType, allowEmpty, ...)
end

C4.UpdateProperty = function(_, name, value)
  Properties[name] = value
end

local handlerErrors = {}
ON_HANDLER_ERROR = function(source, err)
  handlerErrors[#handlerErrors + 1] = tostring(source) .. ": " .. tostring(err)
end

local function sentOf(command)
  local out = {}
  for _, s in ipairs(sent) do
    if s.command == command then
      out[#out + 1] = s
    end
  end
  return out
end

--- Every WX_PAGE_STATE sent to the page since the last reset, decoded.
local function pageStates()
  local out = {}
  for _, m in ipairs(ShimDataToUI()) do
    if m.command == "WX_PAGE_STATE" then
      out[#out + 1] = JSON:decode(m.params.json)
    end
  end
  return out
end

local function lastState()
  local states = pageStates()
  return states[#states]
end

--- A fresh driver load. `opts.bound` (default true) binds the station before late init; `opts.clock24` sets the
--- project's 24-hour clock.
local function load(opts)
  opts = opts or {}
  ShimRestartDirector()
  T.unload("^lib%.", "^weatherflow%.", "^drivers%-common%-public")
  ShimResetDynamicBindings()
  ShimSetStaticBindings({
    { id = 1, type = "CONTROL", provider = false, name = "WeatherFlow Station", class = CLASS },
  })
  ShimSetDevices({ [STATION] = { deviceName = STATION_NAME, driverFileName = "weatherflow_station.c4z" } })
  ShimSetProjectProperty("Use24HourClock", opts.clock24 and "true" or "false")
  if opts.bound ~= false then
    C4:Bind(STATION, 2, ME, 1, CLASS)
  end
  local xml = readXml()
  for k in pairs(Properties) do
    Properties[k] = nil
  end
  F.seedProperties(xml)
  F.answerConfig(xml)
  local env = { clock = F.virtualClock({ start = NOW * 1000 }) }
  sent, handlerErrors = {}, {}
  ShimResetDataToUI()
  F.dofileBuild(DIR .. "/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
  return env
end

local function finish(env)
  T.eq("no handler errors", handlerErrors, {})
  T.eq("no timer errors", env.clock.errors, {})
  OnDriverDestroyed()
  env.clock.restore()
end

local function reset()
  sent = {}
  ShimResetDataToUI()
end

local function bind()
  C4:Bind(STATION, 2, ME, 1, CLASS)
  OnBindingChanged(1, CLASS, true, STATION, 2)
end

local function unbind()
  C4:Unbind(ME, 1)
  OnBindingChanged(1, CLASS, false, STATION, 2)
end

local function stateTable(extra, si)
  local s = {
    si = {
      Temperature = 11.5,
      ["Feels Like"] = 10,
      Humidity = 61,
      Pressure = 1023.5,
      ["Wind Average"] = 2.2,
      ["Wind Direction"] = 270,
      ["Wind Cardinal"] = "W",
      Raining = false,
      Online = true,
    },
    units = "Imperial",
    rainSource = "NearCast",
    online = true,
    status = "Online",
    cloud = "OK",
    serial = "ST-00000001",
  }
  for k, v in pairs(extra or {}) do
    s[k] = v
  end
  for k, v in pairs(si or {}) do
    s.si[k] = v
  end
  return s
end

local function sendState(extra, si)
  ReceivedFromProxy(1, Link.DISPLAY_STATE, { JSON = Json.encode(stateTable(extra, si)) })
end

local function sendFull(updated)
  local full = Cloud.fullForecast(fc, updated or NOW)
  full.updated = updated or NOW
  ReceivedFromProxy(1, Link.FORECAST_FULL, { JSON = Json.encode(full), V = Link.VERSION })
end

T.section("driver.xml makes the button work")
do
  local xml = readXml()
  T.contains("named", xml, "<name>WeatherFlow Display</name>")
  local attrs, text = xml:match("<proxy(%s[^>]*)>(.-)</proxy>")
  T.eq("a uibutton proxy", text, "uibutton")
  attrs = attrs or ""
  T.eq("on 5001", attrs:match('proxybindingid="(%d+)"'), "5001")
  T.eq("primary", attrs:match('primary="(%a+)"'), "True")
  T.eq("proxy name", attrs:match('name="(.-)"'), "WeatherFlow Display")
  T.eq("images from the c4z", attrs:match('image_source="(.-)"'), "c4z")
  T.eq("small image", attrs:match('small_image="(.-)"'), "icons/device_sm.png")
  T.eq("large image", attrs:match('large_image="(.-)"'), "icons/device_lg.png")
  T.contains("device small icon", xml, '<small image_source="c4z">icons/device_sm.png</small>')
  T.contains("device large icon", xml, '<large image_source="c4z">icons/device_lg.png</large>')
  local conn = xml:match("<connection>%s*<id>5001</id>(.-)</connection>")
  T.truthy("a 5001 connection", conn)
  conn = conn or ""
  T.contains("type 2", conn, "<type>2</type>")
  T.contains("not a consumer", conn, "<consumer>False</consumer>")
  T.contains("hidden", conn, "<hidden>True</hidden>")
  T.contains("UIBUTTON name", conn, "<connectionname>UIBUTTON</connectionname>")
  T.contains("UIBUTTON class", conn, "<classname>UIBUTTON</classname>")
  T.contains(
    "web view",
    xml,
    '<web_view_url proxybindingid="5001">controller://driver/weatherflow_display/index.html</web_view_url>'
  )
  T.contains("mobile web view", xml, "<mobile_web_view_enabled>true</mobile_web_view_enabled>")
  local station = xml:match("<connection>%s*<id>1</id>(.-)</connection>")
  T.truthy("a station connection", station)
  station = station or ""
  T.contains("station name", station, "<connectionname>WeatherFlow Station</connectionname>")
  T.contains("a consumer", station, "<consumer>True</consumer>")
  T.contains("control", station, "<type>1</type>")
  T.contains("the display class", station, "<classname>" .. CLASS .. "</classname>")
  for _, name in ipairs({ "Driver Status", "Driver Version", "Log Level", "Log Mode" }) do
    T.contains("property " .. name, xml, "<name>" .. name .. "</name>")
  end
  local fh = io.open(DIR .. "/www/index.html", "rb")
  T.truthy("the web view page is packaged", fh)
  if fh then
    fh:close()
  end
end

T.section("driver.xml has a state per icon")
do
  local xml = readXml()
  local option = xml:match('<navigator_display_option proxybindingid="5001">(.-)</navigator_display_option>')
  T.truthy("a display option on 5001", option)
  option = option or ""
  local default = option:match("<display_icons>(.-)<state")
  T.truthy("default icons first", default)
  for _, n in ipairs({ 70, 90, 300 }) do
    T.contains(
      "default " .. n,
      default or "",
      string.format(
        '<Icon height="%d" width="%d">controller://driver/weatherflow_display/icons/weather/%s_%d.png</Icon>',
        n,
        n,
        Icons.DEFAULT,
        n
      )
    )
  end
  local states = 0
  for _ in option:gmatch("<state id=") do
    states = states + 1
  end
  T.eq("one state per icon", states, #Icons.NAMES)
  for _, name in ipairs(Icons.NAMES) do
    local block = option:match('<state id="' .. name:gsub("%-", "%%-") .. '">(.-)</state>')
    T.truthy("state " .. name, block)
    for _, n in ipairs({ 70, 90, 300 }) do
      local url = string.format("controller://driver/weatherflow_display/icons/weather/%s_%d.png", name, n)
      T.contains(name .. " " .. n, block or "", string.format('<Icon height="%d" width="%d">%s</Icon>', n, n, url))
      local fh = io.open(string.format("%s/www/icons/weather/%s_%d.png", DIR, name, n), "rb")
      T.truthy(name .. "_" .. n .. ".png shipped", fh)
      if fh then
        fh:close()
      end
    end
  end
end

T.section("hello on bind")
do
  local env = load({ bound = false })
  T.eq("no hello while unbound", #sentOf(Link.DISPLAY_HELLO), 0)
  T.eq("status unbound", Properties["Driver Status"], "Not connected to a station")
  T.eq("not connected model", lastState().model.banner, "Not connected to a station")
  reset()
  bind()
  local hellos = sentOf(Link.DISPLAY_HELLO)
  T.eq("one hello", #hellos, 1)
  T.eq("on the station binding", hellos[1] and hellos[1].binding, 1)
  T.eq("status waiting", Properties["Driver Status"], "Waiting for the station")
  T.eq("waiting model", lastState().model.banner, "Waiting for the station")
  sendState()
  T.eq("status connected", Properties["Driver Status"], "Connected to " .. STATION_NAME)
  finish(env)

  env = load()
  T.eq("hello at late init", #sentOf(Link.DISPLAY_HELLO), 1)
  T.eq("status waiting at init", Properties["Driver Status"], "Waiting for the station")
  finish(env)
end

T.section("state then forecast send payloads")
do
  local env = load()
  reset()
  sendState()
  local s = lastState()
  T.truthy("a state after the station state", s)
  T.eq("pushed with no page", s and s.page, nil)
  T.eq("from this device", s and s.device, ME)
  T.truthy("now.temp", s and s.model.now.temp ~= "—" and s.model.now.temp:find("°", 1, true))
  T.eq("no hours yet", s and #s.model.hours, 0)
  local firstRev = s and s.rev
  sendFull()
  s = lastState()
  T.truthy("hours > 0", s and #s.model.hours > 0)
  T.truthy("days > 0", s and #s.model.days > 0)
  T.truthy("rev goes up", s and firstRev and s.rev > firstRev)
  T.eq("forecast ok", s and s.model.forecastOk, true)
  T.eq("no banner", s and s.model.banner, nil)
  finish(env)
end

T.section("late init tells the proxy the web view URL")
do
  local env = load()
  local urls = sentOf("URL_CHANGED")
  T.eq("one URL_CHANGED", #urls, 1)
  local u = urls[1] or { params = {} }
  T.eq("to the button proxy", u.binding, 5001)
  T.eq("a notification", u.callType, "NOTIFY")
  local xmlUrl = readXml():match('<web_view_url proxybindingid="5001">(.-)</web_view_url>')
  T.eq("the driver.xml URL", u.params.url, xmlUrl)
  finish(env)
end

T.section("no forecast yet")
do
  local env = load()
  sendState()
  local m = lastState().model
  T.eq("banner", m.banner, "Forecast unavailable")
  T.eq("no hours", #m.hours, 0)
  T.eq("no days", #m.days, 0)
  T.eq("forecast not ok", m.forecastOk, false)
  T.eq("default button icon", sentOf("ICON_CHANGED")[#sentOf("ICON_CHANGED")].params.icon, "cloudy")
  finish(env)
end

T.section("page hello answered with its id")
do
  local env = load()
  sendState()
  sendFull()
  reset()
  ExecuteCommand("WX_PAGE_HELLO", { page = "p-1" })
  local states = pageStates()
  T.eq("one answer", #states, 1)
  T.eq("page id", states[1].page, "p-1")
  T.eq("device", states[1].device, ME)
  T.eq("model", states[1].model.v, 1)
  T.truthy("hours", #states[1].model.hours > 0)
  finish(env)
end

T.section("ping with an old rev resends")
do
  local env = load()
  sendState()
  sendFull()
  local rev = lastState().rev
  reset()
  ExecuteCommand("WX_PAGE_PING", { rev = tostring(rev) })
  T.eq("current rev: nothing", #pageStates(), 0)
  ExecuteCommand("WX_PAGE_PING", { rev = rev })
  T.eq("current rev as a number: nothing", #pageStates(), 0)
  ExecuteCommand("WX_PAGE_PING", { rev = tostring(rev - 1) })
  T.eq("old rev: the state again", #pageStates(), 1)
  T.eq("same rev", lastState().rev, rev)
  reset()
  ExecuteCommand("WX_PAGE_PING", {})
  T.eq("no rev: the state again", #pageStates(), 1)
  reset()
  -- A page that outlived a driver restart holds a rev this load never reached.
  ExecuteCommand("WX_PAGE_PING", { rev = tostring(rev + 50) })
  T.eq("rev ahead: the state again", #pageStates(), 1)
  T.truthy("with a rev past the page's", lastState().rev > rev + 50)
  local before = lastState().rev
  for _, bad in ipairs({ "1e309", "inf", "nan", tostring(2 ^ 40) }) do
    reset()
    ExecuteCommand("WX_PAGE_PING", { rev = bad })
    T.eq(bad .. ": answered with the state", #pageStates(), 1)
    T.eq(bad .. ": rev untouched", lastState().rev, before)
  end
  reset()
  ExecuteCommand("WX_PAGE_PING", { rev = tostring(before) })
  T.eq("the link still works after a bad rev", #pageStates(), 0)
  finish(env)
end

T.section("GET_ALL resends")
do
  local env = load()
  sendState()
  local rev = lastState().rev
  reset()
  ExecuteCommand("GET_ALL", {})
  T.eq("one state", #pageStates(), 1)
  T.eq("same rev", lastState().rev, rev)
  T.eq("a push", lastState().page, nil)
  finish(env)
end

T.section("an unchanged state is not pushed again")
do
  local env = load()
  sendState()
  sendFull()
  reset()
  sendState()
  sendFull()
  T.eq("nothing new", #pageStates(), 0)
  env.clock.run(60000)
  T.eq("nothing on the timer", #pageStates(), 0)
  finish(env)
end

T.section("forecast goes stale on the timer")
do
  local env = load()
  sendState()
  sendFull()
  T.eq("fresh", lastState().model.forecastOk, true)
  env.clock.run((3 * 3600 + 60) * 1000)
  local m = lastState().model
  T.eq("stale", m.forecastOk, false)
  T.eq("banner", m.banner, "Forecast unavailable")
  T.eq("no hours", #m.hours, 0)
  T.eq("button back to default", sentOf("ICON_CHANGED")[#sentOf("ICON_CHANGED")].params.icon, "cloudy")
  finish(env)
end

T.section("state in new units")
do
  local env = load()
  sendState()
  sendFull()
  local imperial = lastState().model.now.temp
  sendState({ units = "Metric" })
  local m = lastState().model
  T.eq("Celsius", m.now.temp, "11.5°")
  T.neq("changed", m.now.temp, imperial)
  T.contains("metric pressure", m.now.pressure, "mb")
  finish(env)
end

T.section("icon change is a NOTIFY")
do
  local env = load()
  reset()
  sendState()
  sendFull()
  local icons = sentOf("ICON_CHANGED")
  T.eq("one change", #icons, 1)
  local m = lastState().model
  local i = icons[1] or { params = {} }
  T.eq("to the proxy", i.binding, PROXY)
  T.eq("as a notification", i.callType, "NOTIFY")
  T.eq("empty values allowed", i.allowEmpty, true)
  T.eq("the model's icon", i.params.icon, m.now.icon)
  T.truthy("a known icon", i.params.icon == Icons.known(i.params.icon))
  T.eq("its description", i.params.icon_description, m.now.condition or "")
  finish(env)
end

T.section("icon changes only on change")
do
  local env = load()
  sendState()
  sendFull()
  reset()
  sendState({}, { Temperature = 12 })
  T.eq("model changed", #pageStates(), 1)
  T.eq("icon did not", #sentOf("ICON_CHANGED"), 0)
  env.clock.run(60000)
  T.eq("not on the timer", #sentOf("ICON_CHANGED"), 0)
  finish(env)
end

T.section("rainy while raining")
do
  local env = load()
  sendState()
  sendFull()
  local before = lastState().model.now.icon
  reset()
  sendState({}, { Raining = true })
  local icons = sentOf("ICON_CHANGED")
  T.eq("one change", #icons, 1)
  T.eq("rainy", icons[1] and icons[1].params.icon, "rainy")
  T.eq("the page agrees", lastState().model.now.icon, "rainy")
  reset()
  sendState({}, { Raining = true, Temperature = 10 })
  T.eq("still rainy: no change", #sentOf("ICON_CHANGED"), 0)
  sendState({}, { Raining = false })
  icons = sentOf("ICON_CHANGED")
  T.eq("back to the forecast's", icons[1] and icons[1].params.icon, before)
  finish(env)
end

T.section("unbind clears")
do
  local env = load()
  sendState()
  sendFull()
  reset()
  unbind()
  local m = lastState().model
  T.eq("banner", m.banner, "Not connected to a station")
  T.eq("no hours", #m.hours, 0)
  T.eq("no temperature", m.now.temp, "—")
  T.eq("status", Properties["Driver Status"], "Not connected to a station")
  T.eq("icon default", sentOf("ICON_CHANGED")[1] and sentOf("ICON_CHANGED")[1].params.icon, "cloudy")
  env.clock.run(60000)
  T.eq("stays cleared", lastState().model.banner, "Not connected to a station")
  reset()
  bind()
  T.eq("hello again", #sentOf(Link.DISPLAY_HELLO), 1)
  T.eq("waiting, not the old data", lastState().model.banner, "Waiting for the station")
  -- A state for the station binding arriving on another binding is ignored.
  ReceivedFromProxy(PROXY, Link.DISPLAY_STATE, { JSON = Json.encode(stateTable()) })
  T.eq("still waiting", lastState().model.banner, "Waiting for the station")
  finish(env)
end

T.section("a stale unbind on a still-connected binding keeps the station")
do
  local env = load()
  sendState()
  sendFull()
  reset()
  -- A binding can carry two connections (a leftover under an old class beside the current one). Removing one
  -- reports unbound although binding 1 is still connected to the station.
  OnBindingChanged(1, "LEFTOVER_CLASS", false, STATION, 2)
  T.eq("still connected", Properties["Driver Status"], "Connected to " .. STATION_NAME)
  T.eq("data kept: no new state", #pageStates(), 0)
  T.eq("hello anyway", #sentOf(Link.DISPLAY_HELLO), 1)
  env.clock.run(60000)
  T.eq("still connected on the timer", Properties["Driver Status"], "Connected to " .. STATION_NAME)
  -- The real unbind still clears.
  reset()
  unbind()
  T.eq("then a real unbind clears", lastState().model.banner, "Not connected to a station")
  T.eq("status", Properties["Driver Status"], "Not connected to a station")
  finish(env)
end

T.section("a rebind to another station clears the old one's data")
do
  local env = load()
  sendState()
  sendFull()
  reset()
  C4:Unbind(ME, 1)
  C4:Bind(STATION + 1, 2, ME, 1, CLASS)
  OnBindingChanged(1, CLASS, true, STATION + 1, 2)
  T.eq("waiting for the new station", lastState().model.banner, "Waiting for the station")
  T.eq("hello to it", #sentOf(Link.DISPLAY_HELLO), 1)
  finish(env)
end

T.section("24-hour project")
do
  local env = load({ clock24 = true })
  sendState()
  sendFull()
  local t = lastState().model.hours[1].time
  T.truthy("24-hour time " .. tostring(t), t:match("^%d%d:%d%d$"))
  finish(env)
  env = load()
  sendState()
  sendFull()
  t = lastState().model.hours[1].time
  T.truthy("12-hour time " .. tostring(t), t:match("^%d+:%d%d [AP]M$"))
  finish(env)
end

T.section("a tap is only logged")
do
  local env = load()
  reset()
  ReceivedFromProxy(PROXY, "SELECT", {})
  T.eq("nothing sent", #sent, 0)
  T.eq("nothing to the page", #pageStates(), 0)
  finish(env)
end

T.finish()
