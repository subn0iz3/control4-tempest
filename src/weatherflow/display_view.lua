--- Builds the Display's page model: everything the web page shows, already converted and formatted.
--- Pure Lua: no Control4 calls and no clock reads (the caller passes `now`).
local Icons = require("weatherflow.icons")
local Model = require("weatherflow.station_model")
local Units = require("weatherflow.units")

local DisplayView = {}

local DASH = "—"
local DEFAULT_STALE_AFTER = 3 * 3600
local MAX_HOURS = 48

local function num(x)
  if x == math.floor(x) then
    return string.format("%d", x)
  end
  return tostring(x)
end

local function isNumber(x)
  return type(x) == "number" and x == x
end

--- Thousands grouping for the integer part: 29922 -> "29,922".
local function grouped(text)
  local sign, int, rest = text:match("^(-?)(%d+)(.*)$")
  if not int then
    return text
  end
  int = int:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
  return sign .. int .. rest
end

--- Converted value plus the station's suffix, or "—". Brightness gets thousands grouping.
local function measure(value, quantity, units)
  if not isNumber(value) then
    return DASH
  end
  local text = num(Units.convert(value, quantity, units))
  if quantity == "lux" then
    text = grouped(text)
  end
  return text .. (Model.suffix(quantity, units) or "")
end

--- Whole percent with no space: 58%, rounding half up.
local function wholePercent(value)
  if not isNumber(value) then
    return DASH
  end
  return string.format("%d%%", math.floor(value + 0.5))
end

local function degrees(value, units)
  if not isNumber(value) then
    return DASH
  end
  return num(Units.convert(value, "temp", units)) .. "°"
end

local function clockText(hour, minute, clock24)
  if clock24 then
    return string.format("%02d:%02d", hour, minute)
  end
  local h = hour % 12
  if h == 0 then
    h = 12
  end
  return string.format("%d:%02d %s", h, minute, hour < 12 and "AM" or "PM")
end

--- An hour-strip label: "1 PM" or "13" on the hour, otherwise with its minutes.
local function hourLabel(epoch, clock24)
  if not isNumber(epoch) then
    return DASH
  end
  local t = os.date("*t", epoch)
  if t.min ~= 0 then
    return clockText(t.hour, t.min, clock24)
  end
  if clock24 then
    return string.format("%02d", t.hour)
  end
  return string.format("%d %s", t.hour % 12 == 0 and 12 or t.hour % 12, t.hour < 12 and "AM" or "PM")
end

local function epochTime(epoch, clock24)
  if not isNumber(epoch) then
    return DASH
  end
  local t = os.date("*t", epoch)
  return clockText(t.hour, t.min, clock24)
end

--- Time of day from a "%Y-%m-%d %H:%M:%S" stamp, or nil.
local function stampTime(stamp, clock24)
  if type(stamp) ~= "string" then
    return nil
  end
  local h, m = stamp:match("^%d+-%d+-%d+ (%d+):(%d+)")
  if not h then
    return nil
  end
  return clockText(tonumber(h), tonumber(m), clock24)
end

local function icon(name)
  if name == nil then
    return nil
  end
  return Icons.known(name)
end

local function empty()
  return {
    v = 1,
    stationStale = false,
    forecastOk = false,
    now = { wind = {}, temp = DASH, feels = DASH, high = DASH, low = DASH, humidity = DASH, pressure = DASH },
    details = {},
    hours = {},
    days = {},
    attribution = "Data: WeatherFlow Tempest",
  }
end

local function buildDetails(si, state, units, clock24, today)
  local u = units
  local lastStrike = DASH
  local strikeTime = stampTime(si["Last Strike Time"], clock24)
  if strikeTime then
    lastStrike = strikeTime
    if isNumber(si["Last Strike Distance"]) then
      lastStrike = strikeTime .. " · " .. measure(si["Last Strike Distance"], "distance", u)
    end
  end
  return {
    gusts = measure(si["Wind Gust"], "speed", u),
    dewPoint = degrees(si["Dew Point"], u),
    uv = isNumber(si["UV Index"]) and num(Units.convert(si["UV Index"], "uv", u)) or DASH,
    solar = measure(si["Solar Radiation"], "solar", u),
    brightness = measure(si["Brightness"], "lux", u),
    sunrise = today and epochTime(today.sunrise, clock24) or DASH,
    sunset = today and epochTime(today.sunset, clock24) or DASH,
    rainHour = measure(si["Rain Last Hour"], "rain", u),
    rainToday = measure(si["Rain Today"], "rain", u),
    rainYesterday = measure(si["Rain Yesterday"], "rain", u),
    rainRate = measure(si["Rain Rate"], "rainRate", u),
    rainSource = state.rainSource or DASH,
    strikesHour = measure(si["Strikes Last Hour"], "count", u),
    strikes3h = measure(si["Strikes Last 3 Hours"], "count", u),
    lastStrike = lastStrike,
  }
end

local function percent(chance)
  if not isNumber(chance) or chance <= 0 then
    return nil
  end
  return num(chance) .. "%"
end

local function buildHours(full, now, units, clock24, localDate)
  local hours, prevDate = {}, nil
  for _, h in ipairs(full.hours or {}) do
    if isNumber(h.time) and h.time + 3600 > now and #hours < MAX_HOURS then
      local date = localDate(h.time)
      local rain = percent(h.rainChance)
      hours[#hours + 1] = {
        time = hourLabel(h.time, clock24),
        day = date ~= prevDate and os.date("%a", h.time):upper() or nil,
        icon = icon(h.icon or "cloudy"),
        temp = degrees(h.temp, units),
        rain = rain or "0%",
        dry = rain == nil,
        _raw = h,
      }
      prevDate = date
    end
  end
  return hours
end

local function buildDays(full, today, units, localDate)
  local kept = {}
  for _, d in ipairs(full.days or {}) do
    if isNumber(d.dayStart) and localDate(d.dayStart) >= today then
      kept[#kept + 1] = d
    end
  end
  local minLow, maxHigh = math.huge, -math.huge
  for _, d in ipairs(kept) do
    if isNumber(d.low) then
      minLow = math.min(minLow, d.low)
    end
    if isNumber(d.high) then
      maxHigh = math.max(maxHigh, d.high)
    end
  end
  local span = maxHigh - minLow
  local function pos(v, fallback)
    if not isNumber(v) or span ~= span or span <= 0 then
      return fallback
    end
    return math.floor((v - minLow) / span * 100 + 0.5)
  end
  local days = {}
  for i, d in ipairs(kept) do
    days[i] = {
      name = (localDate(d.dayStart) == today) and "Today" or os.date("%a", d.dayStart),
      icon = icon(d.icon or "cloudy"),
      rain = percent(d.rainChance),
      low = degrees(d.low, units),
      high = degrees(d.high, units),
      barFrom = pos(d.low, 0),
      barTo = pos(d.high, 100),
    }
  end
  return days, kept[1] and localDate(kept[1].dayStart) == today and kept[1] or nil
end

---@param state table|nil decoded WX_DISPLAY_STATE
---@param full table|nil decoded WX_FORECAST_FULL
---@param now number epoch seconds
---@param opts table|nil { clock24, localDate, staleAfter, bound }
---@return table model
function DisplayView.build(state, full, now, opts)
  opts = opts or {}
  local clock24 = opts.clock24 and true or false
  local localDate = opts.localDate or function(epoch)
    return os.date("%Y-%m-%d", epoch)
  end
  local staleAfter = opts.staleAfter or DEFAULT_STALE_AFTER

  local model = empty()
  if type(state) ~= "table" then
    model.banner = opts.bound == false and "Not connected to a station" or "Waiting for the station"
    return model
  end

  local units = state.units == "Metric" and "Metric" or "Imperial"
  local si = type(state.si) == "table" and state.si or {}

  model.forecastOk = type(full) == "table" and isNumber(full.updated) and now - full.updated <= staleAfter
  model.stationStale = state.online == false

  local today
  if model.forecastOk then
    local todayDate = localDate(now)
    model.hours = buildHours(full, now, units, clock24, localDate)
    model.days, today = buildDays(full, todayDate, units, localDate)
  end

  local first = model.hours[1] and model.hours[1]._raw
  for _, h in ipairs(model.hours) do
    h._raw = nil
  end

  local wind = model.now.wind
  wind.to = isNumber(si["Wind Direction"]) and (si["Wind Direction"] + 180) % 360 or nil
  wind.speed = measure(si["Wind Average"], "speed", units)
  wind.cardinal = si["Wind Cardinal"] or DASH

  model.now.icon = first and icon(first.icon or "cloudy") or nil
  model.now.condition = first and first.conditions or nil
  model.now.temp = degrees(si["Temperature"], units)
  model.now.feels = degrees(si["Feels Like"], units)
  model.now.high = today and degrees(today.high, units) or DASH
  model.now.low = today and degrees(today.low, units) or DASH
  model.now.humidity = wholePercent(si["Humidity"])
  model.now.pressure = measure(si["Pressure"], "pressure", units)

  model.details = buildDetails(si, state, units, clock24, today)

  if model.stationStale then
    local since = stampTime(si["Last Update"], clock24)
    model.banner = since and ("Station offline since " .. since) or "Station offline"
  elseif not model.forecastOk then
    local cloud = state.cloud
    if type(cloud) == "string" and cloud ~= "" and cloud ~= "OK" then
      model.banner = "Forecast unavailable: " .. cloud
    else
      model.banner = "Forecast unavailable"
    end
  end
  return model
end

return DisplayView
