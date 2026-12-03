-- drivers/weatherflow_bridge: listener, routing to station bindings, registration and Add Station Drivers.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_wf_bridge.lua

local T = require("testlib")
local Link = require("weatherflow.link")
require("c4_shim")
require("c4_json")()
local F = require("c4_fixtures")
local fixture = require("wf_fixture")

local ROOT = F.repoRoot()
local DIR = ROOT .. "/drivers/weatherflow_bridge"
local ME = C4:GetDeviceID()
local CLASS = "WEATHER_STATION"

local function readXml()
  local fh = assert(io.open(DIR .. "/driver.xml", "rb"))
  local xml = fh:read("*a")
  fh:close()
  return xml
end

-- 2023-11-14 22:23:20 UTC, ten minutes after the forecast fixture's first day starts.
local START_MS = 1700000600 * 1000
local CONNECTING = "Connecting\226\128\166"
local MASK = "\226\128\162\226\128\162\226\128\162\226\128\162\226\128\162\226\128\162\226\128\162\226\128\162"

local POOL = {}
for i = 1, 16 do
  POOL[#POOL + 1] = { id = 1000 + i, type = "CONTROL", provider = true, name = "Station " .. i, class = CLASS }
end

--- What C4:SendToProxy was asked to send, as { binding, command, params, message, allowEmpty, at }.
local sent = {}
--- Every send since the suite began, for the token checks.
local allSent = {}
local realSendToProxy = C4.SendToProxy
C4.SendToProxy = function(self, binding, command, params, ...)
  local message, allowEmpty = ...
  local s = {
    binding = binding,
    command = command,
    params = params,
    message = message,
    allowEmpty = allowEmpty,
    at = C4:GetTime(),
  }
  sent[#sent + 1] = s
  allSent[#allSent + 1] = s
  return realSendToProxy(self, binding, command, params, ...)
end

-- Director stores what C4:UpdateProperty is given; the shim's is a no-op.
local propertyWrites = {}
--- Every property and variable value written, as "name=value", for the token checks.
local valueWrites = {}
--- A property name whose next write raises, to drive a handler's error path.
local raiseOnWrite
C4.UpdateProperty = function(_, name, value)
  if raiseOnWrite == name then
    raiseOnWrite = nil
    error("write failed for TESTTOKEN")
  end
  propertyWrites[#propertyWrites + 1] = name
  valueWrites[#valueWrites + 1] = tostring(name) .. "=" .. tostring(value)
  Properties[name] = value
end
local realSetVariable, realAddVariable = C4.SetVariable, C4.AddVariable
C4.SetVariable = function(self, name, value, ...)
  valueWrites[#valueWrites + 1] = tostring(name) .. "=" .. tostring(value)
  return realSetVariable(self, name, value, ...)
end
C4.AddVariable = function(self, name, value, ...)
  valueWrites[#valueWrites + 1] = tostring(name) .. "=" .. tostring(value)
  return realAddVariable(self, name, value, ...)
end

--- The fake Fetch: every request as { url, label }, answered by `respond(url)`, which returns
--- code, body, headers, err; or nil to leave the request unanswered.
local fetches = {}
local respond
local fetchErrors = {}
package.loaded["weatherflow.fetch"] = {
  get = function(url, done, label, headers)
    fetches[#fetches + 1] = { url = url, label = label, headers = headers, at = C4:GetTime() }
    local code, body, headers, err = respond(url)
    if code == nil then
      return
    end
    local ok, e = pcall(done, code, body, headers or {}, err)
    if not ok then
      fetchErrors[#fetchErrors + 1] = tostring(e)
    end
  end,
}

--- Answers like the cloud: the fixtures for each endpoint.
local function cloudOk(url)
  if url:find("/stations", 1, true) then
    return 200, fixture("cloud/stations"), {}
  elseif url:find("/better_forecast?", 1, true) then
    return 200, fixture("cloud/forecast"), {}
  elseif url:find("/observations/device/", 1, true) then
    return 200, fixture("cloud/obs_device"), {}
  end
  return 404, "", {}
end

local function offline()
  return 0, nil, {}, "error 28"
end

--- Fetches whose URL has `part`.
local function fetchesOf(part)
  local out = {}
  for _, f in ipairs(fetches) do
    if f.url:find(part, 1, true) then
      out[#out + 1] = f
    end
  end
  return out
end

--- How many times a property was written since `propertyWrites` was last cleared.
local function writesOf(names)
  local n = 0
  for _, w in ipairs(propertyWrites) do
    for _, name in ipairs(names) do
      n = n + (w == name and 1 or 0)
    end
  end
  return n
end

local handlerErrors = {}
ON_HANDLER_ERROR = function(source, err)
  handlerErrors[#handlerErrors + 1] = tostring(source) .. ": " .. tostring(err)
end

--- Sends of one command, as the bindings they went to, in order.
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

--- A fresh driver load. `opts.start` is what the stubbed Listener.start answers; `opts.bound` the pool
--- bindings with a station on them before late init. Returns { onDatagram, clock }.
local function load(opts)
  opts = opts or {}
  ShimResetDynamicBindings()
  ShimSetStaticBindings(POOL)
  for _, b in ipairs(opts.bound or {}) do
    C4:Bind(ME, b, 500 + b, 1, CLASS)
  end
  local env = {}
  package.loaded["weatherflow.listener"] = {
    PORT = 50222,
    start = function(onDatagram)
      env.onDatagram = onDatagram
      if opts.start then
        return opts.start()
      end
      return true
    end,
    stop = function()
      env.stops = (env.stops or 0) + 1
    end,
  }
  local xml = readXml()
  for k in pairs(Properties) do
    Properties[k] = nil
  end
  F.seedProperties(xml)
  for k, v in pairs(opts.properties or {}) do
    Properties[k] = v
  end
  F.answerConfig(xml)
  respond = opts.respond or cloudOk
  if not opts.keepPersist then
    local persist = require("lib.persist")
    persist:set("CloudToken", nil, true)
    persist:set("NearCast", nil)
    ShimPersistLand()
  end
  env.clock = F.virtualClock({ start = START_MS })
  sent, handlerErrors, propertyWrites, fetches, fetchErrors = {}, {}, {}, {}, {}
  F.dofileBuild(DIR .. "/driver.lua", "oss")
  OnDriverInit()
  ShimLateInit()
  return env
end

local CLOUD = { WX_FORECAST = true, WX_NEARCAST = true, WX_CLOUD_STATUS = true }

local function finish(env)
  T.eq("no handler errors", handlerErrors, {})
  T.eq("no fetch handler errors", fetchErrors, {})
  for _, s in ipairs(sent) do
    if CLOUD[s.command] then
      T.check(s.command .. " is a COMMAND that allows empty values", s.message == "COMMAND" and s.allowEmpty == true)
    end
  end
  T.eq("no timer errors", env.clock.errors, {})
  env.clock.restore()
end

local function register(binding, deviceId, serial, units, wantsFull)
  ReceivedFromProxy(binding, "WX_REGISTER", {
    SERIAL = serial,
    DEVICE_ID = tostring(deviceId),
    UNITS = units,
    WANTS_FULL = wantsFull and "1" or nil,
  })
end

T.section("obs is routed to the registered station")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000512")
  env.onDatagram(fixture("obs_st"))
  local packet = lastSent("WX_PACKET")
  T.eq("WX_PACKET sent on 1001", sentTo("WX_PACKET"), { 1001 })
  local msg = packet and Link.decodePacket(packet.params)
  T.eq("it carries the decoded obs", msg and msg.kind, "obs")
  T.eq("for the serial", msg and msg.serial, "ST-00000512")
  finish(env)
end

T.section("rapid wind, rain, strike and device status are routed too; hub status is not")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000512")
  for _, name in ipairs({ "rapid_wind", "evt_precip", "evt_strike", "device_status", "hub_status" }) do
    env.onDatagram(fixture(name))
  end
  T.eq("four packets on 1001", sentTo("WX_PACKET"), { 1001, 1001, 1001, 1001 })
  finish(env)
end

T.section("unknown serial is not routed")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00099999")
  env.onDatagram(fixture("obs_st"))
  T.eq("no WX_PACKET", sentTo("WX_PACKET"), {})
  finish(env)
end

T.section("new tempest broadcasts WX_DEVICES")
do
  local env = load({ bound = { 1001, 1004 } })
  env.onDatagram(fixture("obs_st"))
  T.eq("WX_DEVICES on each bound pool binding", sentTo("WX_DEVICES"), { 1001, 1004 })
  T.eq("listing the tempest", lastSent("WX_DEVICES").params.SERIALS, "ST-00000512")
  T.eq("Driver Status counts it", Properties["Driver Status"], "Listening (1 station)")
  sent = {}
  env.onDatagram(fixture("obs_st"))
  T.eq("not again for a tempest already known", sentTo("WX_DEVICES"), {})
  finish(env)
end

T.section("no WX_DEVICES before any tempest is heard")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000512")
  env.onDatagram(fixture("hub_status"))
  env.clock.run(30000)
  T.eq("no WX_DEVICES", sentTo("WX_DEVICES"), {})
  finish(env)
end

T.section("register replies WX_DEVICES on that binding")
do
  local env = load({ bound = { 1001, 1002 } })
  env.onDatagram(fixture("obs_st"))
  sent = {}
  register(1002, 600, "ST-00000512")
  T.eq("WX_DEVICES on 1002 only", sentTo("WX_DEVICES"), { 1002 })
  T.eq("listing the tempests", lastSent("WX_DEVICES").params.SERIALS, "ST-00000512")
  T.eq("no WX_DUPLICATE", sentTo("WX_DUPLICATE"), {})
  finish(env)
end

T.section("duplicate register sends WX_DUPLICATE to the higher device id")
do
  local env = load({ bound = { 1001, 1002 } })
  register(1001, 700, "ST-00000512")
  register(1002, 600, "ST-00000512")
  T.eq("WX_DUPLICATE on 1001 only", sentTo("WX_DUPLICATE"), { 1001 })
  env.onDatagram(fixture("obs_st"))
  T.eq("packets go to the lower device id", sentTo("WX_PACKET"), { 1002 })
  finish(env)
end

T.section("proxy commands on 5001 are ignored without error")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000512")
  sent = {}
  ReceivedFromProxy(5001, "SOME_PROXY_HOUSEKEEPING", { FOO = "bar" })
  register(5001, 599, "ST-00000512")
  T.eq("nothing sent", sent, {})
  env.onDatagram(fixture("obs_st"))
  T.eq("still routed to 1001 only", sentTo("WX_PACKET"), { 1001 })
  finish(env)
end

T.section("unbinding a pool binding unregisters it")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000512")
  C4:Unbind(1501, 1)
  OnBindingChanged(1001, CLASS, false, 1501, 1)
  env.onDatagram(fixture("obs_st"))
  T.eq("no WX_PACKET", sentTo("WX_PACKET"), {})
  finish(env)
end

T.section("late init says hello on every bound pool binding")
do
  local env = load({ bound = { 1001, 1003 } })
  T.eq("WX_HELLO on 1001 and 1003", sentTo("WX_HELLO"), { 1001, 1003 })
  T.eq("Driver Status", Properties["Driver Status"], "Listening (0 stations)")
  finish(env)
end

T.section("add station drivers builds one need per unassigned serial")
do
  local env = load()
  local companions = require("lib.companions")
  local realSetup = companions.setup
  local needs
  companions.setup = function(_, n)
    needs = n
    return resolve({ kept = 0, rebound = 0, spares = 0, added = #n, failed = 0, missing = {} })
  end
  env.onDatagram(fixture("obs_st"))
  ExecuteCommand("LUA_ACTION", { ACTION = "ADD_STATION_DRIVERS" })
  companions.setup = realSetup
  T.eq("one need", needs and #needs, 1)
  T.eq("the need", needs and needs[1], {
    binding = 1001,
    file = "weatherflow_station.c4z",
    consumer = 1,
    class = CLASS,
    name = "Tempest ST-00000512",
  })
  finish(env)
end

T.section("add station drivers names a new companion the need's name when the controller ignored it")
do
  local env = load({ bound = { 1001 } })
  local companions = require("lib.companions")
  local realSetup = companions.setup
  companions.setup = function(_, n)
    for _, need in ipairs(n) do
      ShimSetDevices({ [7001] = { deviceName = "WeatherFlow Station", driverFileName = "weatherflow_station.c4z" } })
      C4:Bind(ME, need.binding, 7001, need.consumer, need.class)
    end
    return resolve({ kept = 0, rebound = 0, spares = 0, added = #n, failed = 0, missing = {} })
  end
  env.onDatagram(fixture("obs_st"))
  ExecuteCommand("LUA_ACTION", { ACTION = "ADD_STATION_DRIVERS" })
  companions.setup = realSetup
  T.eq("renamed", C4:GetDeviceDisplayName(7001), "Tempest ST-00000512")
  finish(env)
end

T.section("add station drivers keeps a name the user gave")
do
  local env = load({ bound = { 1001 } })
  local companions = require("lib.companions")
  local realSetup = companions.setup
  companions.setup = function(_, n)
    for _, need in ipairs(n) do
      ShimSetDevices({ [7002] = { deviceName = "Back Yard", driverFileName = "weatherflow_station.c4z" } })
      C4:Bind(ME, need.binding, 7002, need.consumer, need.class)
    end
    return resolve({ kept = 0, rebound = 1, spares = 0, added = 0, failed = 0, missing = {} })
  end
  env.onDatagram(fixture("obs_st"))
  ExecuteCommand("LUA_ACTION", { ACTION = "ADD_STATION_DRIVERS" })
  companions.setup = realSetup
  T.eq("kept", C4:GetDeviceDisplayName(7002), "Back Yard")
  finish(env)
end

T.section("add station drivers skips bound pool bindings and sends WX_SET_SERIAL once bound")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000001")
  local companions = require("lib.companions")
  local realSetup = companions.setup
  local needs
  companions.setup = function(_, n)
    needs = n
    for _, need in ipairs(n) do
      C4:Bind(ME, need.binding, 2000 + need.binding, need.consumer, need.class)
    end
    return resolve({ kept = 0, rebound = 0, spares = 0, added = #n, failed = 0, missing = {} })
  end
  env.onDatagram(fixture("obs_st"))
  sent = {}
  ExecuteCommand("LUA_ACTION", { ACTION = "ADD_STATION_DRIVERS" })
  companions.setup = realSetup
  T.eq("the need takes the next free binding", needs and needs[1] and needs[1].binding, 1002)
  T.eq("WX_SET_SERIAL on it", sentTo("WX_SET_SERIAL"), { 1002 })
  T.eq("with the serial", lastSent("WX_SET_SERIAL").params, { SERIAL = "ST-00000512" })
  finish(env)
end

T.section("add station drivers with nothing unassigned does nothing")
do
  local env = load()
  local companions = require("lib.companions")
  local realSetup = companions.setup
  local called = false
  companions.setup = function()
    called = true
    return resolve({})
  end
  ExecuteCommand("LUA_ACTION", { ACTION = "ADD_STATION_DRIVERS" })
  companions.setup = realSetup
  T.falsy("setup is not run", called)
  finish(env)
end

T.section("Driver Status is plural only for other than one station")
do
  local env = load({ bound = { 1001 } })
  T.eq("none", Properties["Driver Status"], "Listening (0 stations)")
  env.onDatagram(fixture("obs_st"))
  T.eq("one", Properties["Driver Status"], "Listening (1 station)")
  finish(env)
end

local HUB_DETAILS = {
  "Hub Serial",
  "Hub Status",
  "Hub IP",
  "Hub Firmware",
  "Hub RSSI",
  "Hub Uptime",
  "Hub Last Reset",
}

local function hubPacket(serial)
  return '{"serial_number":"'
    .. serial
    .. '","type":"hub_status","firmware_revision":"1","uptime":1,"rssi":-50,'
    .. '"timestamp":1,"reset_flags":"POR","seq":1}'
end

T.section("refresh timer fills the hub details and the hub variables")
do
  local env = load()
  for _, name in ipairs(HUB_DETAILS) do
    T.eq(name .. " with no hub", Properties[name], "-")
  end
  env.onDatagram(fixture("hub_status"), "192.168.1.50", "50222")
  env.onDatagram(fixture("obs_st"), "192.168.1.50", "50222")
  env.clock.run(30000)
  T.eq("Hub Serial", Properties["Hub Serial"], "HB-00013030")
  T.eq("Hub Status", Properties["Hub Status"], "Online")
  T.eq("Hub IP", Properties["Hub IP"], "192.168.1.50")
  T.eq("Hub Firmware", Properties["Hub Firmware"], "35")
  T.eq("Hub RSSI", Properties["Hub RSSI"], "-62 dBm")
  T.eq("Hub Uptime", Properties["Hub Uptime"], "19d 7h 55m")
  T.eq("Hub Last Reset", Properties["Hub Last Reset"], "BOR (brownout), PIN (pin reset), POR (power on)")
  T.eq("Hub Online", Variables["Hub Online"], "1")
  T.eq("Hub Count", Variables["Hub Count"], "1")
  T.eq("Station Count", Variables["Station Count"], "1")
  T.eq("Hub Online property", Properties["Hub Online"], "Yes")
  T.eq("Hub Count property", Properties["Hub Count"], "1")
  T.eq("Station Count property", Properties["Station Count"], "1")
  env.clock.run(90000)
  T.eq("the hub goes offline", Properties["Hub Status"], "Offline")
  T.eq("Hub Online off", Variables["Hub Online"], "0")
  T.eq("Hub Online property off", Properties["Hub Online"], "No")
  finish(env)
end

T.section("a hub never heard from shows IP -")
do
  local env = load()
  env.onDatagram(fixture("hub_status"))
  env.clock.run(30000)
  T.eq("Hub IP", Properties["Hub IP"], "-")
  T.eq("Hub Firmware", Properties["Hub Firmware"], "35")
  finish(env)
end

T.section("with several hubs the first online one in sorted order is shown")
do
  local env = load()
  env.onDatagram(hubPacket("HB-90000001"), "192.168.1.60")
  env.onDatagram(fixture("hub_status"), "192.168.1.50")
  env.clock.run(30000)
  T.eq("sorted first", Properties["Hub Serial"], "HB-00013030")
  -- Only the second hub keeps reporting, so the first goes offline.
  for _ = 1, 3 do
    env.clock.run(30000)
    env.onDatagram(hubPacket("HB-90000001"), "192.168.1.60")
  end
  T.eq("the online one is shown", Properties["Hub Serial"], "HB-90000001")
  T.eq("its IP", Properties["Hub IP"], "192.168.1.60")
  finish(env)
end

T.section("a refresh with nothing changed writes no hub detail")
do
  local env = load()
  env.onDatagram(fixture("hub_status"), "192.168.1.50")
  env.onDatagram(fixture("obs_st"), "192.168.1.50")
  env.clock.run(30000)
  propertyWrites = {}
  env.clock.run(30000)
  T.eq("no writes", writesOf(HUB_DETAILS), 0)
  finish(env)
end

T.section("an unsupported device is warned about once per serial")
do
  local log = require("lib.logging")
  local realWarn = log.warn
  local warnings = {}
  log.warn = function(_, fmt, ...)
    warnings[#warnings + 1] = string.format(fmt, ...)
  end
  local env = load()
  env.onDatagram(fixture("obs_air"))
  env.onDatagram(fixture("obs_air"))
  env.onDatagram(fixture("obs_st"))
  log.warn = realWarn
  local air = {}
  for _, w in ipairs(warnings) do
    if w:find("is an Air", 1, true) then
      air[#air + 1] = w
    end
  end
  T.eq("one warning", #air, 1)
  T.truthy(
    "names the serial and says it is unsupported",
    air[1] and air[1]:find("AR%-%d+ is an Air, which this driver doesn't support")
  )
  T.eq("only that one", #warnings, 1)
  finish(env)
end

T.section("routed packets carry the hub's IP but not the source port")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000512")
  env.onDatagram(fixture("obs_st"), "192.168.1.50", "61234")
  local params = lastSent("WX_PACKET").params
  T.eq("HUB_IP", params.HUB_IP, "192.168.1.50")
  T.eq("hubIp decodes", Link.decodePacket(params).hubIp, "192.168.1.50")
  for k, v in pairs(params) do
    T.falsy("no port in " .. k, tostring(v):find("61234", 1, true))
  end
  finish(env)
end

T.section("Listening Port is shown at init")
do
  local env = load()
  T.eq("Listening Port", Properties["Listening Port"], "50222")
  finish(env)
end

T.section("driver.xml lays out the Status section")
do
  local xml = readXml()
  local order = {}
  for block in xml:gmatch("<property>(.-)</property>") do
    local name = block:match("<name>(.-)</name>")
    if block:find("<type>LABEL</type>", 1, true) then
      name = "== " .. name
    elseif not block:find("<readonly>true</readonly>", 1, true) then
      name = name .. " (writable)"
    end
    order[#order + 1] = name
  end
  T.eq("layout", order, {
    "== Driver Settings",
    "Driver Status",
    "Driver Version",
    "Log Level (writable)",
    "Log Mode (writable)",
    "Automatic Updates (writable)",
    "Update Channel (writable)",
    "== WeatherFlow Account",
    "Token (writable)",
    "Account Status",
    "Last Cloud Update",
    "== Status",
    "Listening Port",
    "Hub Online",
    "Hub Count",
    "Station Count",
    "== Hub Details",
    "Hub Serial",
    "Hub Status",
    "Hub IP",
    "Hub Firmware",
    "Hub RSSI",
    "Hub Uptime",
    "Hub Last Reset",
  })
end

T.section("driver.xml reuses no property name from an earlier version")
do
  -- Director keeps a removed property's value, so a name that was once a property must never come back.
  local legacy = {}
  for _, name in ipairs({
    "Hubs",
    "Discovered Devices",
    "HUB_ONLINE",
    "HUB_COUNT",
    "STATION_COUNT",
    "Hub Summary",
    "Select Hub",
    "Device Details",
    "Device Summary",
    "Select Device",
    "Device Type",
    "Device Hub",
    "Device Firmware",
    "Device Last Seen",
    "Device Assigned To",
  }) do
    legacy[name] = true
  end
  -- Every current name, so a new property is added here, and checked against the legacy list, on purpose.
  local allowed = {}
  for _, name in ipairs({
    "Driver Settings",
    "Driver Status",
    "Driver Version",
    "Log Level",
    "Log Mode",
    "Automatic Updates",
    "Update Channel",
    "WeatherFlow Account",
    "Token",
    "Account Status",
    "Last Cloud Update",
    "Status",
    "Listening Port",
    "Hub Online",
    "Hub Count",
    "Station Count",
    "Hub Details",
    "Hub Serial",
    "Hub Status",
    "Hub IP",
    "Hub Firmware",
    "Hub RSSI",
    "Hub Uptime",
    "Hub Last Reset",
  }) do
    T.falsy("allowed name " .. name .. " is not legacy", legacy[name])
    allowed[name] = true
  end
  local seen = {}
  for block in readXml():gmatch("<property>(.-)</property>") do
    local name = block:match("<name>(.-)</name>")
    T.falsy("legacy name " .. name, legacy[name])
    T.truthy("known name " .. name, allowed[name])
    T.falsy("duplicate name " .. name, seen[name])
    seen[name] = true
    if block:find("<type>LABEL</type>", 1, true) then
      T.eq(name .. " label shows its own name", block:match("<default>(.-)</default>"), name)
    end
  end
end

T.section("malformed datagram is dropped without error")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000512")
  sent = {}
  local ok, err = pcall(function()
    env.onDatagram("not json")
    env.onDatagram('{"type":"rapid_wind","serial_number":"ST-00000512","ob":5}')
    env.onDatagram('{"type":"obs_st","obs":[[1]]}')
  end)
  T.check("no error: " .. tostring(err), ok)
  T.eq("nothing sent", #sent, 0)
  finish(env)
end

T.section("listener failure shows in status")
do
  local env = load({
    start = function()
      return false, "boom"
    end,
  })
  T.eq("Driver Status", Properties["Driver Status"], "Error: boom")
  finish(env)
end

T.section("a failed listener start is retried on refresh")
do
  local attempts = 0
  local env = load({
    start = function()
      attempts = attempts + 1
      if attempts == 1 then
        return false, "bind to UDP 50222 failed: address already in use"
      end
      return true
    end,
  })
  T.eq("Driver Status", Properties["Driver Status"], "Error: bind to UDP 50222 failed: address already in use")
  env.clock.run(30000)
  T.eq("retried", attempts, 2)
  T.eq("Driver Status restored", Properties["Driver Status"], "Listening (0 stations)")
  env.clock.run(30000)
  T.eq("not retried once running", attempts, 2)
  finish(env)
end

T.section("a listener that keeps failing keeps the error")
do
  local attempts = 0
  local env = load({
    start = function()
      attempts = attempts + 1
      return false, "boom " .. attempts
    end,
  })
  env.clock.run(60000)
  T.eq("retried each refresh", attempts, 3)
  T.eq("Driver Status", Properties["Driver Status"], "Error: boom 3")
  finish(env)
end

T.section("OnDriverDestroyed stops the listener and the refresh timer")
do
  local env = load()
  env.stops = 0
  OnDriverDestroyed()
  T.eq("Listener.stop called", env.stops, 1)
  Properties["Hub Summary"] = "sentinel"
  env.clock.run(60000)
  T.eq("no refresh after destroy", Properties["Hub Summary"], "sentinel")
  finish(env)
end

T.section("Token is a masked password property")
do
  local token
  for block in readXml():gmatch("<property>(.-)</property>") do
    if block:match("<name>(.-)</name>") == "Token" then
      token = block
    end
  end
  T.truthy("declared", token)
  T.truthy("a STRING", token and token:find("<type>STRING</type>", 1, true))
  T.truthy("masked by Composer", token and token:find("<password>true</password>", 1, true))
  T.falsy("not read-only", token and token:find("<readonly>true</readonly>", 1, true))
end

-- Cloud jobs. The fake Fetch answers synchronously, so a job's sends happen inside the tick that runs it.

local function setToken(value)
  Properties["Token"] = value
  OnPropertyChanged("Token")
end

local function sentOf(command, binding)
  local out = {}
  for _, s in ipairs(sent) do
    if s.command == command and (binding == nil or s.binding == binding) then
      out[#out + 1] = s
    end
  end
  return out
end

local function statusesTo(binding)
  local out = {}
  for _, s in ipairs(sentOf("WX_CLOUD_STATUS", binding)) do
    out[#out + 1] = s.params.STATUS
  end
  return out
end

--- A registered Tempest on 1001 and a token: discovery runs at once, then the data jobs on the next tick.
local function connected(opts)
  local env = load(opts or { bound = { 1001 } })
  register(1001, 600, "ST-00000512")
  setToken("TESTTOKEN")
  env.clock.run(60000)
  return env
end

T.section("discovery sends ok status to a registered station")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000512")
  T.eq("not configured before a token", statusesTo(1001), { "not configured" })
  T.eq("Account Status", Properties["Account Status"], "Not configured")
  sent = {}
  setToken("TESTTOKEN")
  T.eq("one stations fetch at once", #fetchesOf("/stations"), 1)
  T.eq("ok", statusesTo(1001), { "ok" })
  T.eq("V", lastSent("WX_CLOUD_STATUS").params.V, Link.VERSION)
  T.eq("Account Status", Properties["Account Status"], "Connected (1 station)")
  T.eq("Last Cloud Update is local time", Properties["Last Cloud Update"], os.date("%Y-%m-%d %H:%M:%S", 1700000600))
  T.eq("Token property masked", Properties["Token"], MASK)
  finish(env)
end

T.section("serial not in account sends not-in-account status")
do
  local env = load({ bound = { 1001, 1002 } })
  register(1001, 600, "ST-00099999")
  register(1002, 601, "ST-00000512")
  sent = {}
  setToken("TESTTOKEN")
  T.eq("not in account", statusesTo(1001), { "not in account" })
  T.eq("the other is ok", statusesTo(1002), { "ok" })
  env.clock.run(60000)
  T.eq("no forecast for the unknown serial", #sentOf("WX_FORECAST", 1001), 0)
  T.eq("no nearcast for the unknown serial", #sentOf("WX_NEARCAST", 1001), 0)
  T.eq("one device fetch, for the known Tempest", #fetchesOf("/observations/device/"), 1)
  finish(env)
end

T.section("forecast job sends WX_FORECAST flat slots")
do
  local Forecast = require("weatherflow.forecast")
  local env = connected()
  local forecasts = fetchesOf("/better_forecast")
  T.eq("one forecast fetch", #forecasts, 1)
  T.truthy("for the account's station", forecasts[1] and forecasts[1].url:find("station_id=100001", 1, true))
  local msgs = sentOf("WX_FORECAST", 1001)
  T.eq("one WX_FORECAST", #msgs, 1)
  local p = msgs[1] and msgs[1].params or {}
  T.truthy("T_HIGH", p.T_HIGH ~= nil and p.T_HIGH ~= "", p.T_HIGH)
  T.eq("T_HIGH value (SI)", tonumber(p.T_HIGH), 12)
  T.truthy("NH_TEMP", p.NH_TEMP ~= nil and p.NH_TEMP ~= "", p.NH_TEMP)
  T.eq("no DATA key", p.DATA, nil)
  for _, slot in ipairs(Forecast.SLOTS) do
    T.eq(slot.key .. " is a string", type(p[slot.key]), "string")
  end
  T.eq("UPDATED is the fetch time", p.UPDATED, "1700000660")
  T.eq("V", p.V, Link.VERSION)
  for k, v in pairs(p) do
    T.eq("flat string " .. k, type(v), "string")
  end
  finish(env)
end

T.section("hourly resend without fetch")
do
  local env = connected()
  local first = lastSent("WX_FORECAST")
  -- From here every request fails, so a WX_FORECAST can only come from the stored forecast.
  respond = offline
  sent = {}
  local topOfHour = 1700002800 * 1000
  env.clock.run(topOfHour - env.clock.now() - 1)
  T.eq("nothing before the hour", #sentOf("WX_FORECAST"), 0)
  env.clock.run(60000)
  local resends = sentOf("WX_FORECAST", 1001)
  T.eq("one resend at the top of the hour", #resends, 1)
  T.truthy(
    "within the minute after it",
    resends[1] and resends[1].at >= topOfHour and resends[1].at < topOfHour + 60000
  )
  T.eq("same forecast", resends[1] and resends[1].params.UPDATED, first.params.UPDATED)
  T.eq("same slots", resends[1] and resends[1].params.T_HIGH, first.params.T_HIGH)
  sent = {}
  env.clock.run(30 * 60000)
  T.eq("not again within the hour", #sentOf("WX_FORECAST"), 0)
  finish(env)
end

T.section("the hourly resend follows the controller's local hour, so half-hour zones roll at local midnight")
do
  -- Every local date and time reads 30 min ahead, as in a zone with a half-hour offset from this one.
  local realDate = os.date
  os.date = function(fmt, t)
    if type(fmt) == "string" and fmt:sub(1, 1) ~= "!" then
      return realDate(fmt, (t or os.time()) + 1800)
    end
    return realDate(fmt, t)
  end
  local ok, err = pcall(function()
    local env = connected()
    respond = offline
    sent = {}
    local localHour = 1700002800 - 1800 -- 22:30 by the controller's clock reads 23:00 local
    env.clock.run(localHour * 1000 - env.clock.now() - 1)
    T.eq("nothing before the local hour", #sentOf("WX_FORECAST"), 0)
    env.clock.run(60000)
    T.eq("one resend at the local hour", #sentOf("WX_FORECAST", 1001), 1)
    sent = {}
    env.clock.run(30 * 60000)
    T.eq("none at the top of the UTC hour", #sentOf("WX_FORECAST"), 0)
    finish(env)
  end)
  os.date = realDate
  assert(ok, err)
end

T.section("nearcast job sends four totals")
do
  local persist = require("lib.persist")
  local env = connected()
  local device = fetchesOf("/observations/device/")
  T.eq("one 48 h fetch", #device, 1)
  local t = 1700000660
  T.truthy(
    "for the Tempest's device over the last 48 h",
    device[1]
      and device[1].url:find("/observations/device/200002?time_start=" .. (t - 172800) .. "&time_end=" .. t, 1, true),
    device[1] and device[1].url
  )
  local msgs = sentOf("WX_NEARCAST", 1001)
  T.eq("one WX_NEARCAST", #msgs, 1)
  local p = msgs[1] and msgs[1].params or {}
  for _, k in ipairs({ "LAST_HOUR", "TODAY", "LAST_24H", "YESTERDAY" }) do
    T.truthy(k .. " is a number", tonumber(p[k]) ~= nil, p[k])
  end
  T.truthy("TODAY has the fixture's rain", (tonumber(p.TODAY) or 0) > 3, p.TODAY)
  T.eq("UPDATED", p.UPDATED, tostring(t))
  T.eq("AVAILABLE", p.AVAILABLE, "1")
  T.eq("V", p.V, Link.VERSION)
  -- The poll comes 15 min after the 48 h refresh's offset, over a fixed 6 h window.
  fetches = {}
  env.clock.run(17 * 60000)
  local polls = fetchesOf("/observations/device/")
  T.eq("one 6 h poll", #polls, 1)
  local pollAt = polls[1] and math.floor(polls[1].at / 1000)
  T.truthy(
    "window is the last 6 h",
    polls[1] and polls[1].url:find("time_start=" .. (pollAt - 21600) .. "&time_end=" .. pollAt, 1, true),
    polls[1] and polls[1].url
  )
  T.eq("WX_NEARCAST again", #sentOf("WX_NEARCAST", 1001), 2)
  env.clock.run(60000)
  ShimPersistLand()
  local saved = persist:get("NearCast")
  T.truthy("persisted by serial", type(saved) == "table" and type(saved["ST-00000512"]) == "table")
  finish(env)
end

--- The device fetches over the full 48 h window.
local function refreshes()
  local out = {}
  for _, f in ipairs(fetchesOf("/observations/device/")) do
    local from, to = f.url:match("time_start=(%d+)&time_end=(%d+)")
    if tonumber(to) - tonumber(from) == 172800 then
      out[#out + 1] = f
    end
  end
  return out
end

--- The epoch of the local midnight after `t`.
local function nextMidnight(t)
  local d = os.date("*t", t)
  return os.time({ year = d.year, month = d.month, day = d.day + 1, hour = 0, min = 0, sec = 0 })
end

T.section("the 48 h refresh runs at start and once a day just after local midnight")
do
  local env = connected()
  T.eq("one at start", #refreshes(), 1)
  local midnight = nextMidnight(math.floor(env.clock.now() / 1000))
  local untilMidnight = midnight * 1000 - env.clock.now() - 1000
  env.clock.run(untilMidnight)
  T.eq("none more before local midnight", #refreshes(), 1)
  -- How long that is depends on the runner's TZ (START_MS is 22:23 UTC), so count against it.
  local expected = math.floor(untilMidnight / (15 * 60000)) - 1
  T.truthy(
    "the 15 min polls ran meanwhile",
    #fetchesOf("/observations/device/") >= expected,
    #fetchesOf("/observations/device/") .. " < " .. expected
  )
  env.clock.run(15 * 60000)
  local r = refreshes()
  T.eq("one just after midnight", #r, 2)
  T.truthy(
    "within minutes after it",
    r[2] and r[2].at >= midnight * 1000 and r[2].at <= (midnight + 600) * 1000,
    r[2] and r[2].at / 1000 - midnight
  )
  local following = nextMidnight(midnight + 3600)
  env.clock.run(following * 1000 - env.clock.now() - 1000)
  T.eq("none during the day", #refreshes(), 2)
  env.clock.run(15 * 60000)
  T.eq("one after the next midnight", #refreshes(), 3)
  finish(env)
end

T.section("a failed 48 h refresh keeps the NearCast totals")
do
  local env = connected()
  local before = lastSent("WX_NEARCAST").params
  respond = function(url)
    if url:find("/observations/device/", 1, true) then
      return 500, "", {}
    end
    return cloudOk(url)
  end
  sent = {}
  register(1001, 600, "ST-00000512")
  local again = lastSent("WX_NEARCAST")
  T.eq("the cached totals are resent", again and again.params.TODAY, before.TODAY)
  env.clock.run(4 * 3600 * 1000)
  for _, s in ipairs(sentOf("WX_NEARCAST")) do
    T.eq("never a changed total", s.params.TODAY, before.TODAY)
  end
  T.eq("Account Status", Properties["Account Status"], "Offline, retrying")
  finish(env)
end

--- A device observations body with one NearCast row per epoch, each with `mm` of NearCast rain.
local function obsBody(epochs, mm)
  local rows = {}
  for _, e in ipairs(epochs) do
    local row = {}
    for i = 1, 22 do
      row[i] = "0"
    end
    row[1], row[20] = tostring(e), tostring(mm)
    rows[#rows + 1] = "[" .. table.concat(row, ",") .. "]"
  end
  return '{"device_id":200002,"obs":[' .. table.concat(rows, ",") .. "]}"
end

T.section("Cloud Data hears offline and rate limited while discovery is known")
do
  local env = connected()
  T.eq("ok first", statusesTo(1001)[#statusesTo(1001)], "ok")
  respond = offline
  sent = {}
  env.clock.run(30 * 60000)
  T.eq("Account Status", Properties["Account Status"], "Offline, retrying")
  T.eq("the station hears the same, once", statusesTo(1001), { "Offline, retrying" })
  respond = function()
    return 429, "", { ["Retry-After"] = "600" }
  end
  sent = {}
  env.clock.run(3 * 3600 * 1000)
  T.eq("rate limited", statusesTo(1001)[1], "Rate limited, retrying")
  respond = cloudOk
  sent = {}
  env.clock.run(3 * 3600 * 1000)
  T.eq("Account Status back", Properties["Account Status"], "Connected (1 station)")
  T.eq("ok again", statusesTo(1001)[#statusesTo(1001)], "ok")
  finish(env)
end

T.section("a serial not in the account still hears not in account while offline")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00099999")
  setToken("TESTTOKEN")
  respond = offline
  sent = {}
  env.clock.run(7 * 3600 * 1000) -- past the next discovery
  T.eq("Account Status", Properties["Account Status"], "Offline, retrying")
  T.eq("still not in account", statusesTo(1001), {})
  finish(env)
end

T.section("an empty NearCast batch neither refreshes UPDATED nor decays the totals")
do
  local env = connected()
  local before = lastSent("WX_NEARCAST").params
  respond = function(url)
    if url:find("/observations/device/", 1, true) then
      return 200, '{"device_id":200002,"obs":[]}', {}
    end
    return cloudOk(url)
  end
  sent = {}
  env.clock.run(2 * 3600 * 1000)
  T.eq("nothing sent for an empty batch", #sentOf("WX_NEARCAST"), 0)
  T.truthy("the polls ran", #fetchesOf("/observations/device/") > 3)
  register(1001, 600, "ST-00000512")
  local again = lastSent("WX_NEARCAST")
  T.eq("UPDATED kept", again and again.params.UPDATED, before.UPDATED)
  T.eq("not decayed", again and again.params.LAST_HOUR, before.LAST_HOUR)
  T.eq("unavailable past an hour", again and again.params.AVAILABLE, "0")
  finish(env)
end

T.section("NearCast UPDATED is the newest minute it has, not the fetch time")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000512")
  respond = function(url)
    if url:find("/observations/device/", 1, true) then
      local at = math.floor(C4:GetTime() / 1000)
      return 200, obsBody({ at - 300, at - 120 }, 0.1), {}
    end
    return cloudOk(url)
  end
  setToken("TESTTOKEN")
  env.clock.run(60000)
  local device = fetchesOf("/observations/device/")
  local msg = lastSent("WX_NEARCAST")
  T.eq("UPDATED", msg and msg.params.UPDATED, device[1] and tostring(math.floor(device[1].at / 1000) - 120))
  T.eq("AVAILABLE", msg and msg.params.AVAILABLE, "1")
  finish(env)
end

T.section("an offline Tempest's NearCast goes unavailable after an hour")
do
  local env = connected()
  local wentOffline = math.floor(env.clock.now() / 1000)
  local lastUpdated = lastSent("WX_NEARCAST").params.UPDATED
  respond = function(url)
    if url:find("/observations/device/", 1, true) then
      -- the 6 h window still holds the rows from before it went offline
      return 200, obsBody({ wentOffline - 120, wentOffline - 60 }, 0.1), {}
    end
    return cloudOk(url)
  end
  sent = {}
  env.clock.run(30 * 60000)
  local msgs = sentOf("WX_NEARCAST", 1001)
  T.truthy("polls still answer", #msgs >= 1, #msgs)
  T.eq("UPDATED does not move on to the fetch time", msgs[#msgs] and msgs[#msgs].params.UPDATED, lastUpdated)
  T.eq("available within the hour", msgs[#msgs] and msgs[#msgs].params.AVAILABLE, "1")
  sent = {}
  env.clock.run(45 * 60000)
  msgs = sentOf("WX_NEARCAST", 1001)
  T.eq("UPDATED never moves on", msgs[#msgs] and msgs[#msgs].params.UPDATED, lastUpdated)
  T.eq("unavailable after an hour", msgs[#msgs] and msgs[#msgs].params.AVAILABLE, "0")
  finish(env)
end

T.section("register resends cached data")
do
  local env = connected()
  local forecastsBefore, devicesBefore = #fetchesOf("/better_forecast"), #fetchesOf("/observations/device/")
  sent = {}
  register(1001, 600, "ST-00000512")
  T.eq("WX_FORECAST", #sentOf("WX_FORECAST", 1001), 1)
  T.eq("WX_NEARCAST", #sentOf("WX_NEARCAST", 1001), 1)
  T.eq("WX_CLOUD_STATUS ok", statusesTo(1001), { "ok" })
  T.eq("no new forecast fetch", #fetchesOf("/better_forecast"), forecastsBefore)
  T.eq("no new device fetch", #fetchesOf("/observations/device/"), devicesBefore)
  finish(env)
end

T.section("a station registering after the data jobs ran gets its data on the next tick")
do
  local env = load({ bound = { 1001 } })
  setToken("TESTTOKEN")
  env.clock.run(5 * 60000)
  T.eq("no forecast fetch with no station", #fetchesOf("/better_forecast"), 0)
  register(1001, 600, "ST-00000512")
  T.eq("status at once", statusesTo(1001), { "ok" })
  env.clock.run(60000)
  T.eq("forecast fetched", #fetchesOf("/better_forecast"), 1)
  T.eq("WX_FORECAST", #sentOf("WX_FORECAST", 1001), 1)
  T.eq("WX_NEARCAST", #sentOf("WX_NEARCAST", 1001), 1)
  finish(env)
end

T.section("the forecast is fetched in the station's units and sent as SI")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000512", "Imperial")
  setToken("TESTTOKEN")
  env.clock.run(60000)
  local forecasts = fetchesOf("/better_forecast")
  T.eq("one forecast fetch", #forecasts, 1)
  T.truthy("in Fahrenheit", forecasts[1] and forecasts[1].url:find("units_temp=f&units_wind=mph", 1, true))
  local p = lastSent("WX_FORECAST") and lastSent("WX_FORECAST").params or {}
  -- The fixture's daily high is 12, read as 12 F here: sent as its Celsius value.
  T.check("T_HIGH converted to C", math.abs((tonumber(p.T_HIGH) or 0) - (12 - 32) * 5 / 9) < 1e-6, p.T_HIGH)
  finish(env)
end

T.section("a Units change on the station fetches the forecast again in the new units")
do
  local env = load({ bound = { 1001 } })
  register(1001, 600, "ST-00000512", "Metric")
  setToken("TESTTOKEN")
  env.clock.run(60000)
  T.eq("one Metric fetch", #fetchesOf("units_temp=c"), 1)
  register(1001, 600, "ST-00000512", "Imperial")
  env.clock.run(60000)
  T.eq("then an Imperial fetch", #fetchesOf("units_temp=f"), 1)
  register(1001, 600, "ST-00000512", "Imperial")
  env.clock.run(60000)
  T.eq("the same units fetch nothing new", #fetchesOf("/better_forecast"), 2)
  finish(env)
end

T.section("no network keeps retrying with backoff and writes no forecast")
do
  local env = load({ bound = { 1001 }, respond = offline })
  register(1001, 600, "ST-00000512")
  sent = {}
  setToken("TESTTOKEN")
  env.clock.run(6 * 3600 * 1000)
  local tries = fetchesOf("/stations")
  T.truthy("a few discovery tries, not a loop", #tries >= 5 and #tries <= 8, #tries)
  local lastGap = 0
  for i = 2, #tries do
    local gap = (tries[i].at - tries[i - 1].at) / 1000
    T.truthy("gap " .. i .. " grows", gap > lastGap, gap)
    T.truthy("gap " .. i .. " at most 2 h plus jitter and a tick", gap <= 7200 + 60 + 60, gap)
    lastGap = gap
  end
  T.eq("no forecast or device fetch without discovery", #fetches, #tries)
  T.eq("no WX_FORECAST", #sentOf("WX_FORECAST"), 0)
  T.eq("no WX_NEARCAST", #sentOf("WX_NEARCAST"), 0)
  T.eq("Account Status", Properties["Account Status"], "Offline, retrying")
  T.eq("the station hears why, once", statusesTo(1001), { "Offline, retrying" })
  T.eq("Last Cloud Update untouched", Properties["Last Cloud Update"], "")
  finish(env)
end

T.section("a 401 shows Token rejected and stops every job")
do
  local env = connected()
  respond = function()
    return 401, "", {}
  end
  sent = {}
  fetches = {}
  env.clock.run(30 * 60000)
  T.eq("Account Status", Properties["Account Status"], "Token rejected")
  T.eq("the station hears it", statusesTo(1001), { "Token rejected" })
  local n = #fetches
  T.truthy("the failing job ran", n >= 1, n)
  env.clock.run(12 * 3600 * 1000)
  T.eq("nothing more is fetched", #fetches, n)
  finish(env)
end

T.section("a 429 shows Rate limited and waits Retry-After")
do
  local env = connected()
  respond = function()
    return 429, "", { ["Retry-After"] = "5400" }
  end
  fetches = {}
  env.clock.run(30 * 60000)
  T.eq("Account Status", Properties["Account Status"], "Rate limited, retrying")
  local forecasts = fetchesOf("/better_forecast")
  T.eq("one forecast try", #forecasts, 1)
  local triedAt = forecasts[1].at
  respond = cloudOk
  env.clock.run(5400 * 1000 - (env.clock.now() - triedAt) - 1000)
  T.eq("no forecast retry before Retry-After", #fetchesOf("/better_forecast"), 1)
  env.clock.run(2 * 60000)
  T.eq("retried after it", #fetchesOf("/better_forecast"), 2)
  T.eq("connected again", Properties["Account Status"], "Connected (1 station)")
  finish(env)
end

T.section("token change restarts discovery")
do
  local env = connected()
  respond = function()
    return 401, "", {}
  end
  env.clock.run(30 * 60000)
  T.eq("rejected", Properties["Account Status"], "Token rejected")
  respond = cloudOk
  fetches, sent = {}, {}
  setToken("OTHERTOKEN")
  local discovery = fetchesOf("/stations")
  T.eq("discovery at once", #discovery, 1)
  T.eq("with the new token", discovery[1] and discovery[1].headers, { Authorization = "Bearer OTHERTOKEN" })
  T.eq("connected", Properties["Account Status"], "Connected (1 station)")
  T.eq("ok sent", statusesTo(1001), { "ok" })
  env.clock.run(60000)
  T.eq("the data jobs run again", #fetchesOf("/better_forecast"), 1)
  T.eq("masked", Properties["Token"], MASK)
  finish(env)
end

T.section("empty token stops jobs")
do
  local persist = require("lib.persist")
  local env = connected()
  fetches, sent = {}, {}
  setToken("")
  T.eq("Account Status", Properties["Account Status"], "Not configured")
  T.eq("not configured sent", statusesTo(1001), { "not configured" })
  T.eq("stored token deleted", persist:get("CloudToken", nil, true), nil)
  env.clock.run(12 * 3600 * 1000)
  T.eq("nothing fetched", #fetches, 0)
  T.eq("no forecast sent", #sentOf("WX_FORECAST"), 0)
  sent = {}
  register(1001, 600, "ST-00000512")
  T.eq("register hears not configured", statusesTo(1001), { "not configured" })
  T.eq("and no stale forecast", #sentOf("WX_FORECAST"), 0)
  finish(env)
end

T.section("the stored token survives a restart")
do
  local env = connected()
  ShimPersistLand()
  finish(env)
  env = load({ bound = { 1001 }, keepPersist = true, properties = { Token = MASK } })
  T.eq("discovery at init", #fetchesOf("/stations"), 1)
  T.eq("with the stored token", fetches[1] and fetches[1].headers, { Authorization = "Bearer TESTTOKEN" })
  T.eq("connected", Properties["Account Status"], "Connected (1 station)")
  T.eq("still masked", Properties["Token"], MASK)
  sent = {}
  register(1001, 600, "ST-00000512")
  local nc = lastSent("WX_NEARCAST")
  T.truthy("persisted NearCast resent after the restart", nc and tonumber(nc.params.TODAY))
  T.eq("its age is kept", nc and nc.params.UPDATED, "1700000660")
  finish(env)
end

T.section("token never logged or sent")
do
  local log = require("lib.logging")
  local persist = require("lib.persist")
  local realErrorLog, realDebugLog = C4.ErrorLog, C4.DebugLog
  local c4Logs = {}
  C4.ErrorLog = function(_, m)
    c4Logs[#c4Logs + 1] = tostring(m)
  end
  C4.DebugLog = function(_, m)
    c4Logs[#c4Logs + 1] = tostring(m)
  end
  DEBUGPRINT = true
  allSent, valueWrites = {}, {}
  local env
  local ok, err, output = T.capture(function()
    env = load({ bound = { 1001 } })
    log:allowTraceAndUltra(true)
    log:setLogMode("Print and Log")
    log:setLogLevel("6 - Ultra")
    register(1001, 600, "ST-00000512")
    setToken("TESTTOKEN")
    env.clock.run(4 * 3600 * 1000)
    respond = function(url)
      if url:find("better_forecast", 1, true) then
        return 429, "", { ["Retry-After"] = "60" }
      end
      return offline()
    end
    env.clock.run(3600 * 1000)
    respond = function()
      return 401, "", {}
    end
    env.clock.run(3600 * 1000)
    register(1001, 600, "ST-00000512")
    setToken(MASK)
    OnDriverDestroyed()
  end)
  DEBUGPRINT = nil
  C4.ErrorLog, C4.DebugLog = realErrorLog, realDebugLog
  local level = log:getLogLevel()
  log:setLogMode("Off")
  log:setLogLevel("3 - Info")
  T.check("ran: " .. tostring(err), ok)
  T.truthy("requests were made", #fetches > 3, #fetches)
  for i, f in ipairs(fetches) do
    T.eq("request " .. i .. " carries the token in its header", f.headers, { Authorization = "Bearer TESTTOKEN" })
    T.falsy("request " .. i .. " has no token in its URL", f.url:find("TESTTOKEN", 1, true))
    T.falsy("request " .. i .. " has no token= at all", f.url:find("token=", 1, true))
  end
  T.truthy("something was logged", #output > 0 and #c4Logs > 0)
  T.truthy("Ultra was on", level == log.LogLevel.ULTRA, level)
  T.falsy("not in printed output", output:find("TESTTOKEN", 1, true))
  T.falsy("not in the C4 log", table.concat(c4Logs, "\n"):find("TESTTOKEN", 1, true))
  T.truthy("link messages were sent", #allSent > 0)
  for _, s in ipairs(allSent) do
    for k, v in pairs(s.params or {}) do
      T.falsy("not in " .. s.command .. " " .. tostring(k), (tostring(k) .. tostring(v)):find("TESTTOKEN", 1, true))
    end
  end
  T.truthy("properties and variables were written", #valueWrites > 0)
  T.falsy("not in a property or variable write", table.concat(valueWrites, "\n"):find("TESTTOKEN", 1, true))
  for k, v in pairs(Properties) do
    T.falsy("not in property " .. k, tostring(v):find("TESTTOKEN", 1, true))
  end
  for k, v in pairs(Variables) do
    T.falsy("not in variable " .. k, tostring(v):find("TESTTOKEN", 1, true))
  end
  ShimPersistLand()
  T.eq("only in the encrypted store", persist:get("CloudToken", nil, true), "TESTTOKEN")
  T.falsy("which is not plain text", tostring(C4:PersistGetValue("CloudToken")):find("TESTTOKEN", 1, true))
  T.falsy("nor in NearCast's", tostring(C4:PersistGetValue("NearCast")):find("TESTTOKEN", 1, true))
  finish(env)
end

T.section("OnDriverDestroyed cancels the cloud timer")
do
  local env = connected()
  OnDriverDestroyed()
  fetches = {}
  env.clock.run(12 * 3600 * 1000)
  T.eq("nothing fetched after destroy", #fetches, 0)
  finish(env)
end

T.section("Account Status shows Connecting until discovery answers")
do
  local env = load({
    bound = { 1001 },
    respond = function()
      return nil
    end,
  })
  register(1001, 600, "ST-00000512")
  T.eq("not configured", Properties["Account Status"], "Not configured")
  setToken("TESTTOKEN")
  T.eq("connecting", Properties["Account Status"], CONNECTING)
  finish(env)
  env = connected()
  respond = function()
    return 401, "", {}
  end
  env.clock.run(30 * 60000)
  T.eq("rejected", Properties["Account Status"], "Token rejected")
  respond = function()
    return nil
  end
  setToken("OTHERTOKEN")
  T.eq("connecting again, not the old outcome", Properties["Account Status"], CONNECTING)
  finish(env)
end

T.section("an error after the token is stored is logged truthfully and without the token")
do
  local log = require("lib.logging")
  local persist = require("lib.persist")
  local env = load({ bound = { 1001 } })
  log:setLogMode("Print")
  log:setLogLevel("3 - Info")
  raiseOnWrite = "Token"
  local _, _, output = T.capture(function()
    setToken("TESTTOKEN")
  end)
  log:setLogMode("Off")
  raiseOnWrite = nil
  T.eq("the token was stored", persist:get("CloudToken", nil, true), "TESTTOKEN")
  T.truthy("the failure is logged", output:find("Applying the Token failed", 1, true), output)
  T.falsy("not as a storage failure", output:find("could not be stored", 1, true))
  T.falsy("without the token", output:find("TESTTOKEN", 1, true))
  finish(env)
end

local function stationsWithout()
  return function(url)
    if url:find("/stations", 1, true) then
      return 200, '{"stations":[],"status":{"status_code":0}}', {}
    end
    return cloudOk(url)
  end
end

T.section("a serial no longer in the account loses its cached data")
do
  local persist = require("lib.persist")
  local env = connected()
  T.eq("had a forecast", #sentOf("WX_FORECAST", 1001), 1)
  respond = stationsWithout()
  sent = {}
  env.clock.run(6 * 3600 * 1000)
  T.eq("not in account", statusesTo(1001), { "not in account" })
  sent = {}
  register(1001, 600, "ST-00000512")
  T.eq("status", statusesTo(1001), { "not in account" })
  T.eq("no forecast", #sentOf("WX_FORECAST"), 0)
  T.eq("no nearcast", #sentOf("WX_NEARCAST"), 0)
  env.clock.run(60000)
  ShimPersistLand()
  local saved = persist:get("NearCast")
  T.falsy("dropped from persist", type(saved) == "table" and saved["ST-00000512"])
  finish(env)
end

T.section("a token for another account drops the old account's data")
do
  local env = connected()
  respond = stationsWithout()
  setToken("OTHERTOKEN")
  sent = {}
  register(1001, 600, "ST-00000512")
  env.clock.run(60000)
  T.eq("not in account", statusesTo(1001), { "not in account" })
  T.eq("no forecast", #sentOf("WX_FORECAST"), 0)
  T.eq("no nearcast", #sentOf("WX_NEARCAST"), 0)
  finish(env)
end

T.section("a restored NearCast is not resent to a station not in the account")
do
  local env = connected()
  ShimPersistLand()
  finish(env)
  env = load({ bound = { 1001 }, keepPersist = true, properties = { Token = MASK }, respond = stationsWithout() })
  sent = {}
  register(1001, 600, "ST-00000512")
  T.eq("not in account", statusesTo(1001), { "not in account" })
  T.eq("no nearcast", #sentOf("WX_NEARCAST"), 0)
  finish(env)
end

T.section("a restored NearCast reaches a station once a late discovery answers")
do
  local env = connected()
  ShimPersistLand()
  finish(env)
  env = load({ bound = { 1001 }, keepPersist = true, properties = { Token = MASK }, respond = offline })
  sent = {}
  register(1001, 600, "ST-00000512")
  T.eq("nothing before discovery", #sentOf("WX_NEARCAST"), 0)
  respond = cloudOk
  env.clock.run(7 * 60000)
  local nc = sentOf("WX_NEARCAST", 1001)[1]
  T.truthy("the restored totals are sent", nc and tonumber(nc.params.TODAY))
  finish(env)
end

T.section("two Tempests on one station share one forecast fetch")
do
  local env = load({
    bound = { 1001, 1002 },
    respond = function(url)
      if url:find("/stations", 1, true) then
        return 200,
          '{"stations":[{"station_id":100001,"devices":['
            .. '{"device_id":200002,"device_type":"ST","serial_number":"ST-00000512"},'
            .. '{"device_id":200004,"device_type":"ST","serial_number":"ST-00000001"}]}]}',
          {}
      end
      return cloudOk(url)
    end,
  })
  register(1001, 600, "ST-00000512")
  register(1002, 601, "ST-00000001")
  setToken("TESTTOKEN")
  T.eq("connected", Properties["Account Status"], "Connected (1 station)")
  env.clock.run(60000)
  T.eq("one forecast fetch", #fetchesOf("/better_forecast"), 1)
  T.eq("WX_FORECAST to 1001", #sentOf("WX_FORECAST", 1001), 1)
  T.eq("WX_FORECAST to 1002", #sentOf("WX_FORECAST", 1002), 1)
  T.eq("a device fetch each", #fetchesOf("/observations/device/"), 2)
  finish(env)
end

T.section("WX_FORECAST_FULL only to stations that want it")
do
  local env = load({ bound = { 1001, 1002 } })
  register(1001, 600, "ST-00000512", nil, true)
  register(1002, 601, "ST-00000512")
  setToken("TESTTOKEN")
  env.clock.run(60000)
  T.eq("one to the display", #sentOf("WX_FORECAST_FULL", 1001), 1)
  T.eq("none to the other", #sentOf("WX_FORECAST_FULL", 1002), 0)
  local params = sentOf("WX_FORECAST_FULL", 1001)[1].params
  local body = C4:JsonDecode(params.JSON)
  T.eq("48 hours", #body.hours, 48)
  T.eq("10 days", #body.days, 10)
  T.eq("updated is the fetch time", body.updated, 1700000660)
  T.truthy("small enough", #params.JSON < 30000, #params.JSON)
  T.eq("V", params.V, Link.VERSION)
  sent = {}
  register(1001, 600, "ST-00000512", nil, true)
  T.eq("one more on re-register", #sentOf("WX_FORECAST_FULL", 1001), 1)
  finish(env)
end

--- Load the bridge as item `ME` among `bridges` (device ids), counting UpdateDrivers calls.
local function loadForUpdates(properties, bridges)
  local devices = {}
  for _, id in ipairs(bridges or { ME }) do
    devices[id] = { deviceName = "Bridge " .. id, driverFileName = C4:GetDriverFileName() }
  end
  ShimSetDevices(devices)
  local env = load({ properties = properties })
  env.checks = 0
  UpdateDrivers = function() -- luacheck: ignore
    env.checks = env.checks + 1
  end
  return env
end

T.section("The lowest-numbered bridge checks for updates every 30 minutes while Automatic Updates is On")
do
  local env = loadForUpdates({ ["Automatic Updates"] = "On" })
  env.clock.run(29 * 60000)
  T.eq("none in the first 29 minutes", env.checks, 0)
  env.clock.run(2 * 60000)
  T.eq("one by 31 minutes", env.checks, 1)
  env.clock.run(30 * 60000)
  T.eq("another by 61", env.checks, 2)
  finish(env)
end

T.section("Another bridge, or Automatic Updates Off, checks nothing")
do
  local env = loadForUpdates({ ["Automatic Updates"] = "On" }, { ME, ME - 1 })
  env.clock.run(31 * 60000)
  T.eq("not the lowest-numbered", env.checks, 0)
  finish(env)

  env = loadForUpdates({ ["Automatic Updates"] = "Off" })
  env.clock.run(31 * 60000)
  T.eq("Automatic Updates Off", env.checks, 0)
  finish(env)
  ShimResetDevices()
end

T.section("Update settings and the Update Drivers action")
do
  local xml = readXml()
  T.truthy("Automatic Updates defaults On", xml:find("<name>Automatic Updates</name>.-<default>On</default>"))
  T.truthy(
    "Update Channel defaults Production",
    xml:find("<name>Update Channel</name>%s*<type>LIST</type>%s*<default>Production</default>")
  )
  T.truthy("Update Drivers action", xml:find("<command>Update_Drivers</command>", 1, true))

  local env = loadForUpdates({ ["Automatic Updates"] = "On" })
  local forced
  UpdateDrivers = function(force) -- luacheck: ignore
    forced = force
  end
  ExecuteCommand("Update_Drivers", {})
  T.eq("the action forces an update", forced, true)

  ExecuteCommand("SET_UPDATE_SETTING", { Name = "Update Channel", Value = "Prerelease" })
  T.eq("another item's channel is taken", Properties["Update Channel"], "Prerelease")
  finish(env)
end

T.finish()
