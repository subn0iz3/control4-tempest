--- WeatherFlow cloud: URL builders and response parsing. Pure; no I/O.
local Json = require("weatherflow.json")
local Link = require("weatherflow.link")

local Cloud = {}

Cloud.BASE = "https://swd.weatherflow.com/swd/rest"

-- The token goes in an Authorization header, never in a URL.
function Cloud.stationsUrl()
  return Cloud.BASE .. "/stations"
end

--- The forecast comes in whole degrees and whole wind speeds in whichever units it is asked for, so an Imperial
--- station asks for F and mph: converted from whole C they would sit up to a degree off the WeatherFlow app.
--- Pressure and rain stay SI, which is the finer of the two. parseForecast turns them all back into SI.
---@param system? string "Imperial" or "Metric" (default)
function Cloud.forecastUrl(stationId, system)
  local temp, wind = "c", "mps"
  if system == "Imperial" then
    temp, wind = "f", "mph"
  end
  return Cloud.BASE
    .. "/better_forecast?station_id="
    .. stationId
    .. "&units_temp="
    .. temp
    .. "&units_wind="
    .. wind
    .. "&units_pressure=mb&units_precip=mm&units_distance=km"
end

function Cloud.deviceObsUrl(deviceId, startEpoch, endEpoch)
  return Cloud.BASE .. "/observations/device/" .. deviceId .. "?time_start=" .. startEpoch .. "&time_end=" .. endEpoch
end

--- The request headers that carry the token. Never log them.
function Cloud.authHeaders(token)
  return { Authorization = "Bearer " .. token }
end

--- @return "ok"|"auth"|"rate"|"retry"
function Cloud.classify(code)
  if code == 200 then
    return "ok"
  elseif code == 401 or code == 403 then
    return "auth"
  elseif code == 429 then
    return "rate"
  end
  return "retry"
end

function Cloud.parseStations(text)
  local data, err = Json.decode(text)
  if type(data) ~= "table" then
    return nil, err or "not an object"
  end
  local stations = data.stations
  if type(stations) ~= "table" then
    stations = data.locations
  end
  if type(stations) ~= "table" then
    return nil, "no stations"
  end
  local map = {}
  for _, st in ipairs(stations) do
    local stationId = Json.scalar(st.station_id)
    for _, dev in ipairs(Json.list(st.devices)) do
      local serial = Json.scalar(dev.serial_number)
      if type(serial) == "string" and serial ~= "" then
        map[serial] = { stationId = stationId, deviceId = Json.scalar(dev.device_id) }
      end
    end
  end
  return map
end

local DAILY = {
  dayStart = "day_start_local",
  high = "air_temp_high",
  low = "air_temp_low",
  rainChance = "precip_probability",
  rainType = "precip_type",
  conditions = "conditions",
  icon = "icon",
  sunrise = "sunrise",
  sunset = "sunset",
}

local HOURLY = {
  time = "time",
  temp = "air_temperature",
  feels = "feels_like",
  rh = "relative_humidity",
  pressure = "station_pressure",
  seaPressure = "sea_level_pressure",
  rain = "precip",
  rainChance = "precip_probability",
  uv = "uv",
  windAvg = "wind_avg",
  windDir = "wind_direction",
  windGust = "wind_gust",
  conditions = "conditions",
  icon = "icon",
}

local function pick(src, fields)
  local out = {}
  for name, key in pairs(fields) do
    out[name] = Json.scalar(src[key])
  end
  return out
end

local MPS_PER_MPH = 0.44704

local function fToC(v)
  return type(v) == "number" and (v - 32) * 5 / 9 or v
end

local function mphToMps(v)
  return type(v) == "number" and v * MPS_PER_MPH or v
end

--- Parses a better_forecast answer into SI.
---@param system? string the units forecastUrl asked for: "Imperial" or "Metric" (default)
function Cloud.parseForecast(text, system)
  local data, err = Json.decode(text)
  if type(data) ~= "table" or type(data.forecast) ~= "table" then
    return nil, err or "no forecast"
  end
  local imperial = system == "Imperial"
  local out = { daily = {}, hourly = {} }
  for _, d in ipairs(Json.list(data.forecast.daily)) do
    local day = pick(d, DAILY)
    if imperial then
      day.high, day.low = fToC(day.high), fToC(day.low)
    end
    out.daily[#out.daily + 1] = day
  end
  for _, h in ipairs(Json.list(data.forecast.hourly)) do
    local hour = pick(h, HOURLY)
    if imperial then
      hour.temp, hour.feels = fToC(hour.temp), fToC(hour.feels)
      hour.windAvg, hour.windGust = mphToMps(hour.windAvg), mphToMps(hour.windGust)
    end
    out.hourly[#out.hourly + 1] = hour
  end
  return out
end

--- The part of a parsed forecast the display shows: the next Link.FULL_HOURS hours (the current hour stays)
--- and the first Link.FULL_DAYS days, in SI.
---@param fc table parseForecast's answer
---@param now integer epoch seconds
function Cloud.fullForecast(fc, now)
  local out = { hours = {}, days = {} }
  for _, h in ipairs(fc.hourly or {}) do
    if #out.hours >= Link.FULL_HOURS then
      break
    end
    if type(h.time) == "number" and h.time >= now - 3600 then
      out.hours[#out.hours + 1] = h
    end
  end
  for i, d in ipairs(fc.daily or {}) do
    if i > Link.FULL_DAYS then
      break
    end
    out.days[i] = d
  end
  return out
end

-- obs_st rows are 0-based in the WeatherFlow docs: 0 epoch, 19 NC rain, 21 analysis type.
local EPOCH, NC_RAIN, ANALYSIS = 1, 20, 22

function Cloud.parseNearcastRows(text)
  local data, err = Json.decode(text)
  if type(data) ~= "table" then
    return nil, nil, err or "not an object"
  end
  if type(data.obs) ~= "table" then
    return nil, nil, "no obs"
  end
  local rows, analysis = {}, nil
  for _, row in ipairs(data.obs) do
    if type(row) == "table" then
      local epoch, mm = Json.scalar(row[EPOCH]), Json.scalar(row[NC_RAIN])
      if type(epoch) == "number" and type(mm) == "number" then
        rows[#rows + 1] = { epoch = epoch, mm = mm }
        analysis = Json.scalar(row[ANALYSIS])
      end
    end
  end
  return rows, analysis
end

return Cloud
