--- Per-station state: turns decoded Tempest messages into variable, event and property updates.
-- Pure Lua. Everything held internally is SI; Units converts on the way out.
local Units = require("weatherflow.units")
local Derived = require("weatherflow.derived")
local Totals = require("weatherflow.totals")
local SensorStatus = require("weatherflow.sensor_status")

local Model = {}
Model.__index = Model

local N, S, B = "NUMBER", "STRING", "BOOL"

--- Each reading's variable, mirrored into the same-named read-only property declared in driver.xml.
---@type {name: string, varType: string, quantity: string|nil}[]
Model.VARIABLES = {
  { name = "Temperature", varType = N, quantity = "temp" },
  { name = "Feels Like", varType = N, quantity = "temp" },
  { name = "Dew Point", varType = N, quantity = "temp" },
  { name = "Humidity", varType = N, quantity = "humidity" },
  { name = "Pressure", varType = N, quantity = "pressure" },
  { name = "Brightness", varType = N, quantity = "lux" },
  { name = "UV Index", varType = N, quantity = "uv" },
  { name = "Solar Radiation", varType = N, quantity = "solar" },
  { name = "Wind Average", varType = N, quantity = "speed" },
  { name = "Wind Gust", varType = N, quantity = "speed" },
  { name = "Wind Speed", varType = N, quantity = "speed" },
  { name = "Wind Direction", varType = N, quantity = "degrees" },
  { name = "Wind Cardinal", varType = S },
  { name = "Rain Rate", varType = N, quantity = "rainRate" },
  { name = "Rain Last Hour", varType = N, quantity = "rain" },
  { name = "Rain Today", varType = N, quantity = "rain" },
  { name = "Rain Last 24 Hours", varType = N, quantity = "rain" },
  { name = "Rain Yesterday", varType = N, quantity = "rain" },
  { name = "Precipitation Type", varType = S },
  { name = "Raining", varType = B },
  { name = "Hailing", varType = B },
  { name = "Last Strike Distance", varType = N, quantity = "distance" },
  { name = "Last Strike Time", varType = S },
  { name = "Strikes Last Hour", varType = N, quantity = "count" },
  { name = "Strikes Last 3 Hours", varType = N, quantity = "count" },
  { name = "Battery", varType = N, quantity = "volts" },
  { name = "Online", varType = B },
  { name = "Last Update", varType = S },
}

local QUANTITY, VAR_TYPE = {}, {}
for _, v in ipairs(Model.VARIABLES) do
  QUANTITY[v.name] = v.quantity
  VAR_TYPE[v.name] = v.varType
end

--- The property's unit suffix per quantity, as { Imperial, Metric }. A quantity not listed has none.
local SUFFIX = {
  temp = { " °F", " °C" },
  humidity = { " %", " %" },
  pressure = { " inHg", " mb" },
  lux = { " lux", " lux" },
  solar = { " W/m²", " W/m²" },
  speed = { " mph", " m/s" },
  degrees = { " °", " °" },
  rainRate = { " in/h", " mm/h" },
  rain = { " in", " mm" },
  percent = { " %", " %" },
  distance = { " mi", " km" },
  volts = { " V", " V" },
}
local YES_NO = { [true] = "Yes", [false] = "No" }

--- A quantity's unit suffix in `system`, or nil when it has none.
---@param quantity string|nil
---@param system string "Imperial" or "Metric"
---@return string|nil
function Model.suffix(quantity, system)
  local suffix = SUFFIX[quantity]
  if suffix then
    return system == "Imperial" and suffix[1] or suffix[2]
  end
  return nil
end

--- How a variable's mirrored property shows its value: a unit suffix in `system`, Yes/No labels for a
--- flag, or nil for plain text.
---@param name string a Model.VARIABLES name
---@param system string "Imperial" or "Metric"
---@return string|table|nil
function Model.propertyFormat(name, system)
  if VAR_TYPE[name] == B then
    return YES_NO
  end
  return Model.suffix(QUANTITY[name], system)
end

--- Last values only an event sets, which a new model cannot recompute: they are kept (in SI) with the
--- totals so a Units change after a restart re-emits them. Each name maps to its stored Lua type.
local KEPT = { ["Last Strike Distance"] = "number", ["Last Strike Time"] = "string" }

--- The Rain Source choices, and what "Rain Source In Use" shows when NearCast cannot be used.
Model.NEARCAST = "NearCast"
Model.LOCAL = "Local Station"
Model.LOCAL_FALLBACK = "Local Station (NearCast unavailable)"
--- NearCast data older than this (seconds) is not used.
local NEARCAST_FRESH_SECONDS = 3600

--- The four rain totals each source gives: the main variable, and the NearCast key.
local RAIN = {
  { var = "Rain Last Hour", key = "LAST_HOUR" },
  { var = "Rain Today", key = "TODAY" },
  { var = "Rain Last 24 Hours", key = "LAST_24H" },
  { var = "Rain Yesterday", key = "YESTERDAY" },
}

local PRECIP_NAMES = { [0] = "None", "Rain", "Hail", "Rain and Hail" }
local WIND_FRESH_SECONDS = 60
local OFFLINE_INTERVALS = 3
--- An obs more than this far past controller time is ignored: it would push the totals' "now" ahead.
local MAX_FUTURE_SECONDS = 86400 + 3600

local function stamp(epoch)
  return os.date("%Y-%m-%d %H:%M:%S", epoch)
end

local function uptimeText(seconds)
  local minutes = math.floor(seconds / 60)
  local d = math.floor(minutes / 1440)
  local h = math.floor(minutes % 1440 / 60)
  local m = minutes % 60
  if d > 0 then
    return string.format("%dd %dh %dm", d, h, m)
  elseif h > 0 then
    return string.format("%dh %dm", h, m)
  end
  return string.format("%dm", m)
end

--- An Update: `vars` to write, `blank` the names of variables to clear (no value), `events` to fire, `props` to show.
local function newUpdate()
  return { vars = {}, blank = {}, events = {}, props = {} }
end

---@param opts {units: string, totals: table|nil, dateOf: function|nil, online: boolean|nil, lastObs: integer|nil, raining: boolean|nil, hailing: boolean|nil, last: table|nil, rainSource: string|nil, nearcast: table|nil, now: integer|nil}
-- `online`, `lastObs`, `raining` and `hailing` seed the state restored after a restart, so the
-- conditionals match the restored variables and a restored online station still times out. `last` is
-- what lastValues() returned before the restart, and `nearcast` what nearcastState() returned; `now`
-- (controller seconds) judges whether that NearCast data is still fresh.
function Model.new(opts)
  opts = opts or {}
  local self = setmetatable({}, Model)
  self._units = opts.units or "Imperial"
  self._totals = Totals.new(opts.totals, { dateOf = opts.dateOf })
  self._si = {} -- name -> SI (or raw string/boolean) value
  self._online = opts.online == true
  self._lastObs = opts.lastObs -- controller time of last obs
  self._interval = 1 -- minutes
  self._lastRain = nil
  self._lastStrike = nil
  self._lastWindTime = nil -- controller time of last wind message
  if self._online then
    self._si["Online"] = true
  end
  if opts.raining ~= nil then
    self._si["Raining"] = opts.raining == true
  end
  if opts.hailing ~= nil then
    self._si["Hailing"] = opts.hailing == true
  end
  for name, kind in pairs(KEPT) do
    local v = type(opts.last) == "table" and opts.last[name] or nil
    if type(v) == kind then
      self._si[name] = v
    end
  end
  self._rainSource = opts.rainSource == Model.LOCAL and Model.LOCAL or Model.NEARCAST
  self._local = {} -- RAIN key -> local total (mm)
  if self._totals:newest() ~= nil then
    self:_computeLocal()
  end
  self._nearcast = nil -- RAIN key -> NearCast total (mm), from the bridge
  self._nearcastAt = nil -- the bridge's UPDATED epoch for _nearcast
  self._nearcastFresh = false
  local nc = opts.nearcast
  if type(nc) == "table" and type(nc.values) == "table" and type(nc.receivedAt) == "number" then
    self:_storeNearcast(nc.values, nc.receivedAt)
    self._nearcastFresh = self:_isFresh(opts.now)
  end
  return self
end

function Model:_storeNearcast(values, receivedAt)
  self._nearcast, self._nearcastAt = nil, nil
  if type(values) ~= "table" then
    return
  end
  local kept = {}
  for _, r in ipairs(RAIN) do
    if type(values[r.key]) == "number" then
      kept[r.key] = values[r.key]
    end
  end
  self._nearcast, self._nearcastAt = kept, receivedAt
end

--- Fresh NearCast data has all four totals and is at most NEARCAST_FRESH_SECONDS old; a message missing
--- any total is wholly unavailable, so no main variable keeps an older value under "NearCast".
function Model:_isFresh(now)
  if self._nearcast == nil then
    return false
  end
  for _, r in ipairs(RAIN) do
    if self._nearcast[r.key] == nil then
      return false
    end
  end
  return type(self._nearcastAt) == "number"
    and type(now) == "number"
    and now - self._nearcastAt <= NEARCAST_FRESH_SECONDS
end

--- What "Rain Source In Use" shows.
function Model:_inUse()
  if self._rainSource == Model.LOCAL then
    return Model.LOCAL
  elseif self._nearcastFresh then
    return Model.NEARCAST
  end
  return Model.LOCAL_FALLBACK
end

-- A rain total in mm as property text in the current units, or "" for none.
function Model:_rainText(mm)
  if mm == nil then
    return ""
  end
  return tostring(Units.convert(mm, "rain", self._units)) .. Model.suffix("rain", self._units)
end

-- Writes the four main rain variables from the active source, and Rain Source In Use. A total the source doesn't
-- have is blanked rather than left showing another source's (or another station's) value.
function Model:_emitRain(up)
  local inUse = self:_inUse()
  local from = inUse == Model.NEARCAST and self._nearcast or self._local
  for _, r in ipairs(RAIN) do
    local v = from[r.key]
    if v == nil then
      self._si[r.var] = nil
      up.blank[#up.blank + 1] = r.var
    else
      self:_set(up, r.var, v)
    end
  end
  up.props["Rain Source In Use"] = inUse
end

function Model:_emitNearcastProps(up)
  local nc = self._nearcast or {}
  for _, r in ipairs(RAIN) do
    up.props["NearCast " .. r.var] = self:_rainText(nc[r.key])
  end
end

function Model:_emitLocalProps(up)
  for _, r in ipairs(RAIN) do
    up.props["Local " .. r.var] = self:_rainText(self._local[r.key])
  end
end

--- New NearCast totals from the bridge, or nil when there are none (e.g. the station is not in the
--- account). They feed the main rain variables while fresh and Rain Source is NearCast.
---@param values {LAST_HOUR: number|nil, TODAY: number|nil, LAST_24H: number|nil, YESTERDAY: number|nil}|nil mm
---@param receivedAt integer|nil the bridge's UPDATED epoch for them
---@param now integer controller time in seconds
---@return table Update
function Model:setNearcast(values, receivedAt, now)
  local up = newUpdate()
  self:_storeNearcast(values, receivedAt)
  self._nearcastFresh = self:_isFresh(now)
  self:_emitNearcastProps(up)
  self:_emitRain(up)
  return up
end

--- Marks NearCast unavailable once its data is more than an hour old. Emits only when that changes what Rain
--- Source In Use shows, so the 30 s timer writes nothing while nothing changes.
---@param now integer controller time in seconds
---@return table Update
function Model:checkNearcast(now)
  local up = newUpdate()
  local before = self:_inUse()
  self._nearcastFresh = self:_isFresh(now)
  if self:_inUse() ~= before then
    self:_emitRain(up)
  end
  return up
end

---@param source string "NearCast" or "Local Station"
---@return table Update
function Model:setRainSource(source)
  local up = newUpdate()
  self._rainSource = source == Model.LOCAL and Model.LOCAL or Model.NEARCAST
  self:_emitRain(up)
  return up
end

--- The NearCast data to pass back as Model.new's `nearcast`, or nil when there is none.
---@return {values: table, receivedAt: integer}|nil
function Model:nearcastState()
  if self._nearcast == nil then
    return nil
  end
  local values = {}
  for k, v in pairs(self._nearcast) do
    values[k] = v
  end
  return { values = values, receivedAt = self._nearcastAt }
end

--- The display system the model converts to.
---@return string "Imperial" or "Metric"
function Model:units()
  return self._units
end

--- The kept last values (SI), keyed by variable name, to pass back as Model.new's `last`.
---@return table<string, number|string>
function Model:lastValues()
  local out = {}
  for name in pairs(KEPT) do
    out[name] = self._si[name]
  end
  return out
end

function Model:_out(name)
  local v = self._si[name]
  local q = QUANTITY[name]
  if q then
    return Units.convert(v, q, self._units)
  end
  return v
end

-- Store an SI value and write its converted form into the update.
function Model:_set(up, name, value)
  if value == nil then
    return
  end
  self._si[name] = value
  up.vars[name] = self:_out(name)
end

function Model:_setOnline(up, now)
  self._lastObs = now
  if not self._online then
    self._online = true
    up.online = true
    self:_set(up, "Online", true)
    up.events[#up.events + 1] = "Station Online"
  end
end

-- Recomputes the local rain totals (mm) from the Totals.
function Model:_computeLocal()
  local l = self._local
  l.LAST_HOUR = self._totals:rainLastHour()
  l.TODAY = self._totals:rainToday()
  l.LAST_24H = self._totals:rainWindow(24 * 3600)
  l.YESTERDAY = self._totals:rainYesterday()
end

-- Writes the local rain totals (to the main rain variables only while they are the active source) and
-- the lightning totals into the update.
function Model:_setTotals(up)
  self:_computeLocal()
  self:_emitLocalProps(up)
  self:_emitRain(up)
  self:_set(up, "Strikes Last Hour", self._totals:strikes(3600))
  self:_set(up, "Strikes Last 3 Hours", self._totals:strikes(3 * 3600))
end

function Model:_handleObs(msg, now)
  local up = newUpdate()
  if msg.time ~= nil and msg.time - now > MAX_FUTURE_SECONDS then
    up.dropped = string.format("obs time %d is %d s ahead of the controller", msg.time, msg.time - now)
    return up
  end
  self:_setOnline(up, now)
  self._interval = math.max(1, tonumber(msg.interval) or 1)

  local function set(name, v)
    self:_set(up, name, v)
  end
  set("Temperature", msg.temp)
  set("Humidity", msg.humidity)
  set("Pressure", msg.pressure)
  set("Brightness", msg.lux)
  set("UV Index", msg.uv)
  set("Solar Radiation", msg.solar)
  set("Wind Average", msg.windAvg)
  set("Wind Gust", msg.windGust)
  set("Battery", msg.battery)
  if msg.temp ~= nil and msg.humidity ~= nil then
    set("Dew Point", Derived.dewPoint(msg.temp, msg.humidity))
  end
  if msg.temp ~= nil then
    set("Feels Like", Derived.feelsLike(msg.temp, msg.humidity, msg.windAvg))
  end

  if msg.windDir ~= nil and (self._lastWindTime == nil or now - self._lastWindTime >= WIND_FRESH_SECONDS) then
    set("Wind Direction", msg.windDir)
    set("Wind Cardinal", Derived.cardinal(msg.windDir))
  end

  if msg.rainMinute ~= nil then
    set("Rain Rate", msg.rainMinute * 60)
  end
  if msg.precipType ~= nil then
    set("Precipitation Type", PRECIP_NAMES[msg.precipType])
    set("Hailing", msg.precipType == 2 or msg.precipType == 3)
  end
  if msg.precipType ~= nil or msg.rainMinute ~= nil then
    set("Raining", msg.precipType == 1 or msg.precipType == 3 or (msg.rainMinute or 0) > 0)
  end
  -- Last Strike Distance comes only from strike messages: obs strikeDist is an interval average.

  if msg.time ~= nil then
    self._totals:addObs(msg.time, msg.rainMinute, msg.strikeCount)
    set("Last Update", stamp(msg.time))
  end
  self:_setTotals(up)

  if msg.firmware ~= nil then
    up.props["Firmware"] = tostring(msg.firmware)
  end
  if msg.hub ~= nil then
    up.props["Hub Serial"] = msg.hub
  end
  return up
end

function Model:_handleWind(msg, now)
  local up = newUpdate()
  self._lastWindTime = now
  -- Wind Speed is fed only by rapid_wind. SI is always stored; the var is emitted only on change.
  if msg.speed ~= nil then
    local before = self:_out("Wind Speed")
    self._si["Wind Speed"] = msg.speed
    if self:_out("Wind Speed") ~= before then
      up.vars["Wind Speed"] = self:_out("Wind Speed")
    end
  end
  -- At 0 speed the vane reports no real direction, so the last one is kept.
  if msg.dir ~= nil and msg.speed ~= 0 then
    local before = self:_out("Wind Direction")
    self._si["Wind Direction"] = msg.dir
    self._si["Wind Cardinal"] = Derived.cardinal(msg.dir)
    if self:_out("Wind Direction") ~= before then
      up.vars["Wind Direction"] = self:_out("Wind Direction")
      up.vars["Wind Cardinal"] = self._si["Wind Cardinal"]
    end
  end
  return up
end

function Model:_handleStatus(msg)
  local up = newUpdate()
  local p = up.props
  if msg.firmware ~= nil then
    p["Firmware"] = tostring(msg.firmware)
  end
  if msg.hub ~= nil then
    p["Hub Serial"] = msg.hub
  end
  if msg.rssi ~= nil then
    p["Station RSSI"] = tostring(msg.rssi)
  end
  if msg.hubRssi ~= nil then
    p["Hub RSSI"] = tostring(msg.hubRssi)
  end
  if msg.uptime ~= nil then
    p["Uptime"] = uptimeText(msg.uptime)
  end
  if msg.sensorStatus ~= nil then
    p["Sensor Status"] = SensorStatus.describe(msg.sensorStatus)
  end
  self:_set(up, "Battery", msg.voltage)
  return up
end

---@param msg table decoded Packet message
---@param now integer controller time in seconds (staleness only)
---@return table Update
function Model:handle(msg, now)
  local up = self:_handleKind(msg, now)
  -- The bridge adds the IPv4 address the hub sent from.
  if msg.hubIp ~= nil and not up.dropped then
    up.props["Hub IP"] = tostring(msg.hubIp)
  end
  return up
end

function Model:_handleKind(msg, now)
  local kind = msg.kind
  if kind == "obs" then
    return self:_handleObs(msg, now)
  elseif kind == "wind" then
    return self:_handleWind(msg, now)
  elseif kind == "device_status" then
    return self:_handleStatus(msg)
  end

  local up = newUpdate()
  if kind == "rain_start" then
    if msg.time ~= nil and (self._lastRain == nil or msg.time > self._lastRain) then
      self._lastRain = msg.time
      up.events[#up.events + 1] = "Rain Start"
    end
  elseif kind == "strike" then
    if msg.time ~= nil and (self._lastStrike == nil or msg.time > self._lastStrike) then
      self._lastStrike = msg.time
      up.events[#up.events + 1] = "Lightning Strike"
      self:_set(up, "Last Strike Distance", msg.distance)
      self:_set(up, "Last Strike Time", stamp(msg.time))
    end
  end
  return up
end

---@param now integer controller time in seconds
---@return table Update
function Model:checkOnline(now)
  local up = newUpdate()
  if self._online and self._lastObs and now - self._lastObs > OFFLINE_INTERVALS * 60 * self._interval then
    self._online = false
    up.online = false
    self:_set(up, "Online", false)
    -- Nothing says it is still raining: clear what would otherwise stay frozen.
    self:_set(up, "Raining", false)
    self:_set(up, "Hailing", false)
    self:_set(up, "Rain Rate", 0)
    up.events[#up.events + 1] = "Station Offline"
  end
  -- While offline the totals follow controller time, so the windows decay and the day rolls over.
  if not self._online and self._totals:newest() ~= nil then
    self._totals:advance(now)
    self:_setTotals(up)
  end
  return up
end

---@param system string "Imperial" or "Metric"
---@return table Update re-emitting every var that has a value
function Model:setUnits(system)
  self._units = system
  local up = newUpdate()
  for _, v in ipairs(Model.VARIABLES) do
    if self._si[v.name] ~= nil then
      up.vars[v.name] = self:_out(v.name)
    end
  end
  if next(self._local) ~= nil then
    self:_emitLocalProps(up)
  end
  if self._nearcast ~= nil then
    self:_emitNearcastProps(up)
  end
  return up
end

--- Copy of the SI state, keyed by variable name.
function Model:snapshot()
  local out = {}
  for k, v in pairs(self._si) do
    out[k] = v
  end
  return out
end

function Model:totalsState()
  return self._totals:state()
end

return Model
