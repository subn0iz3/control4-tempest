require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local Json = require("weatherflow.json")
local bindings = require("lib.bindings")
local values = require("lib.values")
local persist = require("lib.persist")
local Model = require("weatherflow.station_model")
local Link = require("weatherflow.link")
local Units = require("weatherflow.units")
local Forecast = require("weatherflow.forecast")

--- The consumer binding to the bridge declared in driver.xml.
local BRIDGE_BINDING = 1
--- The provider binding to a WeatherFlow Display driver declared in driver.xml.
local DISPLAY_BINDING = 2
local TOTALS_KEY = "Totals"
local TOTALS_WRITE_BEHIND_MS = 300000
local VALUES_WRITE_BEHIND_MS = 60000
local ONLINE_TIMER = "WeatherFlowOnline"
local ONLINE_MS = 30000
--- The only station model this driver supports.
local MODEL = "Tempest"
--- A forecast older than this (seconds) is shown as stale and its slots are blank.
local FORECAST_STALE_SECONDS = 3 * 3600
--- Cloud Data text for the bridge's status codes; any other status is an error text shown as sent.
local CLOUD_TEXT =
  { ["ok"] = "OK", ["not configured"] = "Not configured", ["not in account"] = "Not in WeatherFlow account" }
--- Statuses under which the bridge will send no cloud data for this station: NearCast and the forecast blank.
local NO_CLOUD = { ["not configured"] = true, ["not in account"] = true }

local VAR_TYPES = {}
for _, v in ipairs(Model.VARIABLES) do
  VAR_TYPES[v.name] = v.varType
end
--- Forecast slots by variable name, and the WX_FORECAST keys decoded as numbers.
local SLOT_BY_NAME, FORECAST_NUMERIC = {}, { UPDATED = true }
for _, slot in ipairs(Forecast.SLOTS) do
  VAR_TYPES[slot.name] = slot.varType
  SLOT_BY_NAME[slot.name] = slot
  if slot.varType == "NUMBER" then
    FORECAST_NUMERIC[slot.key] = true
  end
end
local NEARCAST_NUMERIC = { LAST_HOUR = true, TODAY = true, LAST_24H = true, YESTERDAY = true, UPDATED = true }

--- @type table|nil
local model = nil
--- The last WX_FORECAST_FULL params from the bridge, re-sent to a Display that asks.
--- @type table|nil
local fullForecast = nil
--- Whether the last display state sent said the station was online, so a change is sent from the timer.
local displayOnline = nil
--- Whether the bridge reported another station holding this serial.
local duplicate = false
--- Controller time (seconds) of the last obs, or nil before the first.
local lastObsAt = nil
--- The serial the model holds data for.
local modelSerial = ""
--- The last WX_FORECAST values (SI), kept to re-emit on a Units change, or nil before the first.
--- @type table|nil
local forecast = nil
--- The bridge's UPDATED epoch of the last forecast, or nil before the first.
local forecastUpdated = nil
--- The controller's local date when the last forecast arrived: Today and Tomorrow are blank on any other date.
local forecastDate = nil
--- Whether Cloud Data says the bridge has no cloud data for this station (no token, not in the account).
local noCloud = false
--- Which forecast slots were last written as live (see forecastState), so the timer rewrites them only on a change.
local forecastShown = nil

local function now()
  return math.floor(C4:GetTime() / 1000)
end

local function isBound()
  return (tonumber(C4:GetBoundProviderDevice(C4:GetDeviceID(), BRIDGE_BINDING)) or 0) ~= 0
end

local function isDisplayBound()
  -- Binding 2 is a provider binding: GetBoundProviderDevice would answer the station's own id even when
  -- unbound, so ask for the bound consumers instead.
  return next(C4:GetBoundConsumerDevices(C4:GetDeviceID(), DISPLAY_BINDING) or {}) ~= nil
end

--- The Units in effect: Project follows the Control4 project's temperature scale.
--- @return string "Imperial"|"Metric"
local function resolvedUnits()
  local units = Properties["Units"]
  if units == "Project" or units == nil or units == "" then
    return C4:GetProjectProperty("TemperatureScale") == "CELSIUS" and "Metric" or "Imperial"
  end
  return units
end

local function stamp(epoch)
  return os.date("%Y-%m-%d %H:%M:%S", epoch)
end

local function localDate(epoch)
  return os.date("%Y-%m-%d", epoch)
end

local function serial()
  return Properties["Station Serial"] or ""
end

local function updateStatus()
  local status
  if not isBound() then
    status = "Not connected to bridge"
  elseif serial() == "" then
    status = "Select a station"
  elseif duplicate then
    status = "Duplicate serial"
  elseif lastObsAt == nil then
    status = "Waiting for data"
  elseif model and model:snapshot()["Online"] == true then
    status = "Online"
  else
    status = string.format("Offline (no data for %d min)", math.floor((now() - lastObsAt) / 60))
  end
  if Properties["Driver Status"] ~= status then
    UpdateProperty("Driver Status", status)
  end
end

local function register()
  if not isBound() then
    return
  end
  log:debug("Registering serial '%s' with the bridge", serial())
  -- UNITS lets the bridge fetch the forecast in the units shown here, so it matches the WeatherFlow app.
  local params = {
    SERIAL = serial(),
    DEVICE_ID = C4:GetDeviceID(),
    UNITS = resolvedUnits(),
    WANTS_FULL = isDisplayBound() and "1" or "0",
  }
  SendToProxy(BRIDGE_BINDING, Link.REGISTER, params, "COMMAND", true)
end

--- Sets a reading's or forecast slot's variable and its same-named property, shown with the Units suffix
--- or Yes/No.
--- @param name string a Model.VARIABLES or Forecast.SLOTS name
--- @param value any
local function setVar(name, value)
  local slot = SLOT_BY_NAME[name]
  local units = model and model:units() or resolvedUnits()
  local format
  if slot then
    format = Model.suffix(slot.quantity, units)
  else
    format = Model.propertyFormat(name, units)
  end
  values:update(name, value, VAR_TYPES[name], nil, format)
end

local function setProperty(name, value)
  if Properties[name] ~= value then
    UpdateProperty(name, value)
  end
end

--- Writes an Update from the model: variables (blanking those it names), events and changed diagnostic properties.
--- @param up table
local function apply(up)
  for name, value in pairs(up.vars or {}) do
    setVar(name, value)
  end
  for _, name in ipairs(up.blank or {}) do
    setVar(name, VAR_TYPES[name] == "STRING" and "" or nil)
  end
  for name, value in pairs(up.props or {}) do
    setProperty(name, value)
  end
  for _, name in ipairs(up.events or {}) do
    log:info("Event: %s", name)
    C4:FireEvent(name)
  end
end

--- Sends the Display the whole state: SI readings and what it needs to render them. Only while a Display is bound.
local function sendDisplayState()
  if model == nil or not isDisplayBound() then
    return
  end
  local snapshot = model:snapshot()
  displayOnline = snapshot["Online"] == true
  local state = {
    si = snapshot,
    units = resolvedUnits(),
    rainSource = Properties["Rain Source In Use"],
    online = displayOnline,
    status = Properties["Driver Status"],
    cloud = Properties["Cloud Data"],
    serial = serial(),
  }
  SendToProxy(DISPLAY_BINDING, Link.DISPLAY_STATE, { JSON = Json.encode(state) }, "COMMAND", true)
end

--- Saves the rolling totals, the kept last values (SI), the last NearCast data and the forecast's
--- time with the serial they belong to.
local function saveTotals()
  persist:set(TOTALS_KEY, {
    serial = modelSerial,
    totals = model:totalsState(),
    last = model:lastValues(),
    nearcast = model:nearcastState(),
    forecast = forecast,
    forecastUpdated = forecastUpdated,
    forecastDate = forecastDate,
  })
end

--- Which forecast slots are live at `t`: "all"; "next hour" once the local date has moved on from the day the
--- forecast arrived, so Today and Tomorrow would name the wrong days; or "none" when the forecast is stale or Cloud
--- Data says there is none for this station.
local function forecastState(t)
  if noCloud or forecastUpdated == nil or t - forecastUpdated > FORECAST_STALE_SECONDS then
    return "none"
  elseif forecastDate ~= localDate(t) then
    return "next hour"
  end
  return "all"
end

--- Writes every forecast slot variable from the last received forecast, in the current Units. A slot that isn't live
--- is blank: a NUMBER cleared, a STRING "", so programming reads no value rather than an old one. Forecast Updated
--- always shows the last fetch.
local function emitForecast()
  local state = forecastState(now())
  forecastShown = state
  if forecast == nil and state ~= "none" then
    return -- nothing to show yet; restored variables keep their values
  end
  local fc = forecast or {}
  for _, slot in ipairs(Forecast.SLOTS) do
    local v = fc[slot.key]
    local live = state == "all" or (state == "next hour" and slot.key:sub(1, 3) == "NH_")
    if slot.key == "UPDATED" then
      v = v and stamp(v) or Variables[slot.name]
    elseif not live then
      v = nil
    elseif slot.varType == "NUMBER" then
      v = Units.convert(v, slot.quantity, model:units())
    end
    if v == nil and slot.varType ~= "NUMBER" then
      v = "" -- lib.values would show a nil STRING as "nil"
    end
    setVar(slot.name, v)
  end
end

--- Forecast Status: OK, or stale once the forecast is older than FORECAST_STALE_SECONDS. The slots are rewritten
--- when which of them are live changes (stale, a new local date, Cloud Data).
local function checkForecast()
  if forecastState(now()) ~= forecastShown then
    emitForecast()
  end
  if forecastUpdated == nil then
    return
  end
  if now() - forecastUpdated > FORECAST_STALE_SECONDS then
    setProperty("Forecast Status", "Stale since " .. stamp(forecastUpdated))
  else
    setProperty("Forecast Status", "OK")
  end
end

--- A fresh model for the current serial, from the saved totals and last values when given. `restored` seeds it from the
--- variables kept across a restart, so a station that was online stays so (without a second Station
--- Online) until its next obs or the offline timeout, and the conditionals match the variables.
--- @param saved table|nil the persisted Totals record for this serial
--- @param restored boolean|nil
local function newModel(saved, restored)
  modelSerial = serial()
  lastObsAt = nil
  saved = saved or {}
  local opts = {
    units = resolvedUnits(),
    totals = saved.totals,
    last = saved.last,
    rainSource = Properties["Rain Source"],
    nearcast = saved.nearcast,
    now = now(),
  }
  if restored then
    if Variables["Online"] == "1" then
      lastObsAt = now()
      opts.online, opts.lastObs = true, lastObsAt
    end
    opts.raining = Variables["Raining"] == "1"
    opts.hailing = Variables["Hailing"] == "1"
  end
  model = Model.new(opts)
end

local function checkOnline()
  if model then
    local t = now()
    apply(model:checkOnline(t))
    apply(model:checkNearcast(t))
  end
  checkForecast()
  updateStatus()
  if model and (model:snapshot()["Online"] == true) ~= displayOnline then
    sendDisplayState()
  end
end

--- Whether `state` satisfies a BOOL conditional, honouring a VALUE parameter when Director gives one.
--- @param state boolean
--- @param tParams table|nil
--- @return boolean
local function testBool(state, tParams)
  local want = type(tParams) == "table" and tParams.VALUE or nil
  if want == nil or want == "" then
    return state
  end
  return state == toboolean(want)
end

local function modelFlag(name)
  return model ~= nil and model:snapshot()[name] == true
end

function OnDriverInit()
  C4:AllowExecute(true)
  gInitialized = false
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")
  bindings:restoreBindings()
  values:restoreValues()
  values:setWriteBehind(VALUES_WRITE_BEHIND_MS)
end

function OnDriverDestroyed()
  log:trace("OnDriverDestroyed()")
  CancelTimer(ONLINE_TIMER)
  values:flush()
  persist:flush()
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end

  if Properties["Model"] ~= MODEL then
    UpdateProperty("Model", MODEL)
  end
  persist:setWriteBehind(TOTALS_KEY, TOTALS_WRITE_BEHIND_MS)
  local saved = persist:get(TOTALS_KEY)
  if type(saved) ~= "table" or saved.serial ~= serial() or type(saved.totals) ~= "table" then
    saved = nil
  end
  newModel(saved, true)
  if saved and type(saved.forecastUpdated) == "number" then
    forecastUpdated = saved.forecastUpdated
    forecast = type(saved.forecast) == "table" and saved.forecast or nil
    forecastDate = type(saved.forecastDate) == "string" and saved.forecastDate or nil
  end
  -- Create any variable not restored; a restored one keeps its last value.
  local function create(name, varType)
    if Variables[name] == nil then
      -- lib.values stringifies nil to "nil" for a STRING variable, so those start empty.
      setVar(name, varType == "STRING" and "" or nil)
    end
  end
  for _, v in ipairs(Model.VARIABLES) do
    create(v.name, v.varType)
  end
  for _, slot in ipairs(Forecast.SLOTS) do
    create(slot.name, slot.varType)
  end
  if Variables["Online"] ~= "1" then
    setVar("Online", false)
  end

  -- Show the restored NearCast data; Rain Source In Use follows from it in the property loop below.
  local nc = model:nearcastState()
  if nc then
    apply(model:setNearcast(nc.values, nc.receivedAt, now()))
  end

  -- Fire OnPropertyChanged once per property to set initial globals; each handler runs in its own xpcall.
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true

  SetTimer(ONLINE_TIMER, ONLINE_MS, checkOnline, true)
  checkForecast()
  updateStatus()
end

OBC[BRIDGE_BINDING] = function(_, _, bIsBound)
  log:debug("Bridge binding %s", bIsBound and "bound" or "unbound")
  if bIsBound then
    register()
  end
  updateStatus()
end

-- A Display binding change tells the bridge whether to send the full forecast.
OBC[DISPLAY_BINDING] = function(_, _, bIsBound)
  log:debug("Display binding %s", bIsBound and "bound" or "unbound")
  register()
  if bIsBound then
    sendDisplayState()
  end
end

--- Wraps a link command handler so it runs only for the bridge binding. RFP routes by command name, so a
--- command arriving on the proxy binding (5001) with the same name is ignored.
--- @param handler function
--- @return function
local function fromBridge(handler)
  return function(idBinding, strCommand, ...)
    if tonumber(idBinding) ~= BRIDGE_BINDING then
      log:debug("Ignoring %s on binding %s", tostring(strCommand), tostring(idBinding))
      return
    end
    return handler(idBinding, strCommand, ...)
  end
end

--- Like fromBridge, for a command from the Display binding.
--- @param handler function
--- @return function
local function fromDisplay(handler)
  return function(idBinding, strCommand, ...)
    if tonumber(idBinding) ~= DISPLAY_BINDING then
      log:debug("Ignoring %s on binding %s", tostring(strCommand), tostring(idBinding))
      return
    end
    return handler(idBinding, strCommand, ...)
  end
end

RFP[Link.DISPLAY_HELLO] = fromDisplay(function()
  sendDisplayState()
  if fullForecast and isDisplayBound() then
    SendToProxy(DISPLAY_BINDING, Link.FORECAST_FULL, fullForecast, "COMMAND", true)
  end
end)

RFP[Link.HELLO] = fromBridge(function()
  register()
end)

RFP[Link.DUPLICATE] = fromBridge(function()
  log:warn("Another station driver has serial '%s'", serial())
  duplicate = true
  updateStatus()
end)

RFP[Link.DEVICES] = fromBridge(function(_, _, tParams)
  local current = serial()
  local list, listed = {}, false
  for s in tostring((tParams or {}).SERIALS or ""):gmatch("[^,]+") do
    list[#list + 1] = s
    listed = listed or s == current
  end
  -- The selected serial stays selectable even while the bridge has not heard it.
  if current ~= "" and not listed then
    list[#list + 1] = current
  end
  C4:UpdatePropertyList("Station Serial", table.concat(list, ","), current)
end)

RFP[Link.SET_SERIAL] = fromBridge(function(_, _, tParams)
  local wanted = (tParams or {}).SERIAL
  if serial() ~= "" or type(wanted) ~= "string" or wanted == "" then
    return
  end
  log:info("Station Serial set by the bridge to '%s'", wanted)
  UpdateProperty("Station Serial", wanted, true)
end)

RFP[Link.PACKET] = fromBridge(function(_, _, tParams)
  local msg = Link.decodePacket(tParams)
  if msg == nil or model == nil then
    log:debug("Dropping undecodable packet")
    return
  end
  if msg.serial ~= serial() then
    return
  end
  -- Only the primary station for a serial receives packets, so this one is no longer a duplicate.
  duplicate = false
  local t = now()
  local up = model:handle(msg, t)
  if up.dropped then
    log:debug("Ignoring packet: %s", up.dropped)
    return
  end
  persist:defer(function()
    apply(up)
    if msg.kind == "obs" then
      lastObsAt = t
    end
    if msg.kind == "obs" or msg.kind == "strike" then
      saveTotals()
      sendDisplayState()
    end
  end)
  updateStatus()
end)

RFP[Link.FORECAST] = fromBridge(function(_, _, tParams)
  if model == nil then
    return
  end
  forecast = Link.decodeFlat(tParams, FORECAST_NUMERIC)
  forecastDate = localDate(now())
  if forecast.UPDATED ~= nil then
    forecastUpdated = forecast.UPDATED
  end
  -- Variable and totals writes wait for the write-behind, as a packet's do.
  persist:defer(function()
    emitForecast()
    saveTotals()
    checkForecast()
  end)
end)

RFP[Link.FORECAST_FULL] = fromBridge(function(_, _, tParams)
  fullForecast = tParams
  if isDisplayBound() then
    SendToProxy(DISPLAY_BINDING, Link.FORECAST_FULL, tParams, "COMMAND", true)
  end
end)

RFP[Link.NEARCAST] = fromBridge(function(_, _, tParams)
  if model == nil then
    return
  end
  -- Freshness is judged here by UPDATED against this controller's clock: the bridge sends nothing
  -- new while its polls fail, so AVAILABLE alone would never turn stale.
  local nc = Link.decodeFlat(tParams, NEARCAST_NUMERIC)
  persist:defer(function()
    apply(model:setNearcast(nc, nc.UPDATED, now()))
    saveTotals()
    sendDisplayState()
  end)
end)

RFP[Link.CLOUD_STATUS] = fromBridge(function(_, _, tParams)
  local status = (tParams or {}).STATUS
  if type(status) ~= "string" or status == "" then
    return
  end
  setProperty("Cloud Data", CLOUD_TEXT[status] or status)
  -- Only ok shows the forecast again; an error keeps it until it goes stale.
  if NO_CLOUD[status] then
    noCloud = true
  elseif status == "ok" then
    noCloud = false
  end
  if model == nil then
    return
  end
  persist:defer(function()
    checkForecast()
    if NO_CLOUD[status] and model:nearcastState() ~= nil then
      apply(model:setNearcast(nil, nil, now()))
      saveTotals()
    end
  end)
end)

TC.IS_RAINING = function(_, tParams)
  return testBool(modelFlag("Raining"), tParams)
end

TC.IS_HAILING = function(_, tParams)
  return testBool(modelFlag("Hailing"), tParams)
end

TC.IS_ONLINE = function(_, tParams)
  return testBool(modelFlag("Online"), tParams)
end

function OPC.Station_Serial(propertyValue)
  log:trace("OPC.Station_Serial('%s')", propertyValue)
  duplicate = false
  if gInitialized and model and (propertyValue or "") ~= modelSerial then
    -- Another station: drop the old one's totals, online state, NearCast and forecast. Readings stay until the new obs.
    log:info("Station Serial changed from '%s' to '%s'; clearing station data", modelSerial, propertyValue)
    newModel(nil)
    persist:set(TOTALS_KEY, nil)
    setVar("Online", false)
    apply(model:setNearcast(nil, nil, now()))
    forecast, forecastUpdated, forecastDate = nil, nil, nil
    checkForecast()
  end
  register()
  updateStatus()
end

function OPC.Units(propertyValue)
  log:trace("OPC.Units('%s')", propertyValue)
  if model then
    persist:defer(function()
      apply(model:setUnits(resolvedUnits()))
      emitForecast()
      sendDisplayState()
    end)
    -- Late init registers once on its own; a later change re-registers so the bridge refetches in these units.
    if gInitialized then
      register()
    end
  end
end

function OPC.Rain_Source(propertyValue)
  log:trace("OPC.Rain_Source('%s')", propertyValue)
  if model then
    persist:defer(function()
      apply(model:setRainSource(propertyValue))
    end)
  end
end

function OPC.Driver_Status(propertyValue)
  log:trace("OPC.Driver_Status('%s')", propertyValue)
  if not gInitialized then
    UpdateProperty("Driver Status", "Initializing", false)
    return
  end
end

function OPC.Driver_Version(propertyValue)
  log:trace("OPC.Driver_Version('%s')", propertyValue)
  C4:UpdateProperty("Driver Version", C4:GetDriverConfigInfo("version"))
end

function OPC.Log_Mode(propertyValue)
  log:trace("OPC.Log_Mode('%s')", propertyValue)
  log:setLogMode(propertyValue)
  CancelTimer("LogMode")
  if not log:isEnabled() then
    UpdateProperty("Log Level", "3 - Info", true)
    return
  end
  log:warn("Log mode '%s' will expire in 3 hours", propertyValue)
  SetTimer("LogMode", 3 * ONE_HOUR, function()
    log:warn("Setting log mode to 'Off' (timer expired)")
    UpdateProperty("Log Mode", "Off", true)
  end)
  OnPropertyChanged("Log Level")
end

function OPC.Log_Level(propertyValue)
  log:trace("OPC.Log_Level('%s')", propertyValue)
  log:setLogLevel(propertyValue)
end
