require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local Json = require("weatherflow.json")
local Icons = require("weatherflow.icons")
local Link = require("weatherflow.link")
local DisplayView = require("weatherflow.display_view")

--- The consumer binding to a WeatherFlow Station declared in driver.xml.
local STATION_BINDING = 1
--- The uibutton proxy: the Experience button and its web page.
local PROXY_BINDING = 5001
--- The DataToUI command the page listens for.
local PAGE_STATE = Link.PAGE_STATE
local REFRESH_TIMER = "DisplayRefresh"
--- The model is rebuilt this often, so the forecast goes stale and past hours drop off with no new data.
local REFRESH_MS = 60000
--- The page the button opens; the same URL as web_view_url in driver.xml.
local WEB_VIEW_URL = "controller://driver/weatherflow_display/index.html"
--- The Navigator icon while the station reports rain right now.
local RAINING_ICON = "rainy"

--- Whether binding 1 is bound to a station, and to which device (0 when not). Always read from the controller:
--- a binding can carry more than one connection, so OnBindingChanged's bIsBound is only a cue to look again.
local bound = false
local boundStation = 0
--- The last WX_DISPLAY_STATE from the station, decoded, or nil before the first.
--- @type table|nil
local state = nil
--- The last WX_FORECAST_FULL from the station, decoded, or nil before the first.
--- @type table|nil
local full = nil
--- The current page model, its JSON, and its revision: rev goes up each time the JSON changes.
--- @type table|nil
local model = nil
local modelJson = nil
local rev = 0
--- A page rev above this (or not a finite number) is ignored.
local MAX_REV = 2 ^ 31
--- The icon last sent with ICON_CHANGED, or nil before the first.
local shownIcon = nil

local function now()
  return math.floor(C4:GetTime() / 1000)
end

local function stationId()
  return tonumber(C4:GetBoundProviderDevice(C4:GetDeviceID(), STATION_BINDING)) or 0
end

local function updateStatus()
  local status
  if not bound then
    status = "Not connected to a station"
  elseif state == nil then
    status = "Waiting for the station"
  else
    local id = stationId()
    local name = id ~= 0 and C4:GetDeviceDisplayName(id) or nil
    status = "Connected to " .. (name or "the station")
  end
  if Properties["Driver Status"] ~= status then
    UpdateProperty("Driver Status", status)
  end
end

--- Sends the page the current model. `page` is the id from the page's hello, or nil for a push to every page.
--- @param page any
local function sendPage(page)
  if model == nil then
    return
  end
  local text = Json.encode({ device = C4:GetDeviceID(), page = page, rev = rev, model = model })
  C4:SendDataToUI(PAGE_STATE, { json = text })
end

--- Switches the Experience button's icon, only when it changes. The proxy takes ICON_CHANGED only as a notification.
local function updateIcon()
  local icon = model.now.icon or Icons.DEFAULT
  if icon == shownIcon then
    return
  end
  shownIcon = icon
  log:debug("Icon '%s'", icon)
  SendToProxy(
    PROXY_BINDING,
    "ICON_CHANGED",
    { icon = icon, icon_description = model.now.condition or "" },
    "NOTIFY",
    true
  )
end

local function build()
  local m = DisplayView.build(bound and state or nil, bound and full or nil, now(), {
    clock24 = C4:GetProjectProperty("Use24HourClock") == "true",
    bound = bound,
  })
  -- The station's live rain outranks the forecast's next hour.
  if bound and type(state) == "table" and type(state.si) == "table" and state.si["Raining"] == true then
    m.now.icon = RAINING_ICON
    m.now.condition = "Raining"
  end
  return m
end

--- Rebuilds the model; when its JSON changed, bumps rev and pushes it to the page. Then the icon and status.
local function refresh()
  local m = build()
  local text = Json.encode(m)
  if text ~= modelJson then
    model, modelJson, rev = m, text, rev + 1
    sendPage(nil)
  end
  updateIcon()
  updateStatus()
end

local function hello()
  if bound then
    log:debug("Asking the station for its state")
    SendToProxy(STATION_BINDING, Link.DISPLAY_HELLO, {}, "COMMAND", true)
  end
end

--- Wraps a link command handler so it runs only for the station binding. RFP routes by command name, so a
--- command with the same name arriving on another binding is ignored.
--- @param handler function
--- @return function
local function fromStation(handler)
  return function(idBinding, strCommand, ...)
    if tonumber(idBinding) ~= STATION_BINDING then
      log:debug("Ignoring %s on binding %s", tostring(strCommand), tostring(idBinding))
      return
    end
    return handler(idBinding, strCommand, ...)
  end
end

--- The JSON param of a link message, decoded, or nil when it is missing or not an object.
local function decodeJson(tParams, what)
  local text = (tParams or {}).JSON
  if type(text) ~= "string" or text == "" then
    log:warn("%s without JSON", what)
    return nil
  end
  local ok, value = pcall(C4.JsonDecode, C4, text)
  if not ok or type(value) ~= "table" then
    log:warn("%s JSON could not be decoded", what)
    return nil
  end
  return value
end

function OnDriverInit()
  C4:AllowExecute(true)
  gInitialized = false
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")
end

function OnDriverDestroyed()
  log:trace("OnDriverDestroyed()")
  CancelTimer(REFRESH_TIMER)
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end

  -- Fire OnPropertyChanged once per property to set initial globals.
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true

  -- Navigators keep the web view URL of the capabilities they last saw, so after an in-place update they open a
  -- stale one. Telling the proxy the URL again fixes that at once.
  SendToProxy(PROXY_BINDING, "URL_CHANGED", { url = WEB_VIEW_URL }, "NOTIFY", true)

  boundStation = stationId()
  bound = boundStation ~= 0
  refresh()
  hello()
  SetTimer(REFRESH_TIMER, REFRESH_MS, refresh, true)
end

-- bIsBound describes one connection, not the binding, so ask the controller which station is bound now.
-- A different or lost station clears the old data; either way the station is asked for its state.
OBC[STATION_BINDING] = function(_, _, bIsBound)
  local id = stationId()
  log:debug("Station binding reported %s; bound to device %s", bIsBound and "bound" or "unbound", tostring(id))
  if id == 0 or id ~= boundStation then
    state, full = nil, nil
  end
  boundStation, bound = id, id ~= 0
  refresh()
  hello()
end

RFP[Link.DISPLAY_STATE] = fromStation(function(_, _, tParams)
  local value = decodeJson(tParams, Link.DISPLAY_STATE)
  if value then
    state = value
    refresh()
  end
end)

RFP[Link.FORECAST_FULL] = fromStation(function(_, _, tParams)
  local value = decodeJson(tParams, Link.FORECAST_FULL)
  if value then
    full = value
    refresh()
  end
end)

-- A tap on the Experience button; the Navigator opens the web page itself.
RFP.SELECT = function(idBinding)
  log:debug("SELECT on binding %s", tostring(idBinding))
end

-- The page's C4.sendCommand(name, json, true, true) arrives here, with the JSON's fields as tParams.

-- Said every 3 s by a page until it's answered; the answer carries its id so it knows the state is its own.
EC[Link.PAGE_HELLO] = function(tParams)
  sendPage((tParams or {}).page)
end

-- Said every 15 s by an answered page. A page behind gets the state again; a page ahead of this load (it
-- outlived a driver restart) lifts rev past its own first, or it would ignore every push from now on.
EC[Link.PAGE_PING] = function(tParams)
  tParams = tParams or {}
  local theirs = tonumber(tParams.rev)
  if theirs ~= nil and (theirs ~= theirs or theirs < 0 or theirs > MAX_REV) then
    theirs = nil -- not finite or absurd ("1e309", "nan"): treat as no rev, so it cannot wedge the link
  end
  if theirs == rev then
    return
  end
  if theirs ~= nil and theirs > rev then
    rev = math.floor(theirs) + 1
  end
  sendPage(tParams.page)
end

EC.GET_ALL = function()
  sendPage(nil)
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
