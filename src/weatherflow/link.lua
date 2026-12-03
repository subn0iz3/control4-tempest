--- Bridge/station link protocol: command names and message (de)serialisation.
-- Pure Lua; the bridge driver sends these as proxy commands on the station class.
-- Per-packet messages travel as flat string params; the full forecast and the Display state as one JSON param.
local Link = {
  CLASS = "WEATHER_STATION",
  PACKET = "WX_PACKET",
  DEVICES = "WX_DEVICES",
  SET_SERIAL = "WX_SET_SERIAL",
  HELLO = "WX_HELLO",
  DUPLICATE = "WX_DUPLICATE",
  REGISTER = "WX_REGISTER",
  FORECAST = "WX_FORECAST",
  NEARCAST = "WX_NEARCAST",
  CLOUD_STATUS = "WX_CLOUD_STATUS",
  FORECAST_FULL = "WX_FORECAST_FULL",
  DISPLAY_HELLO = "WX_DISPLAY_HELLO",
  DISPLAY_STATE = "WX_DISPLAY_STATE",
  DISPLAY_CLASS = "WEATHER_DISPLAY",
  PAGE_HELLO = "WX_PAGE_HELLO",
  PAGE_PING = "WX_PAGE_PING",
  PAGE_STATE = "WX_PAGE_STATE",
  FULL_HOURS = 48,
  FULL_DAYS = 10,
  VERSION = "1",
}

-- Every Message field packet.lua can produce (plus hubIp, set by the bridge): { field, PARAM, numeric }.
local FIELDS = {
  { "kind", "KIND" },
  { "serial", "SERIAL" },
  { "hub", "HUB" },
  { "time", "TIME", true },
  { "hubIp", "HUB_IP" },
  { "type", "TYPE" },
  { "firmware", "FIRMWARE", true },
  { "windLull", "WIND_LULL", true },
  { "windAvg", "WIND_AVG", true },
  { "windGust", "WIND_GUST", true },
  { "windDir", "WIND_DIR", true },
  { "windInterval", "WIND_INTERVAL", true },
  { "pressure", "PRESSURE", true },
  { "temp", "TEMP", true },
  { "humidity", "HUMIDITY", true },
  { "lux", "LUX", true },
  { "uv", "UV", true },
  { "solar", "SOLAR", true },
  { "rainMinute", "RAIN_MINUTE", true },
  { "precipType", "PRECIP_TYPE", true },
  { "strikeDist", "STRIKE_DIST", true },
  { "strikeCount", "STRIKE_COUNT", true },
  { "battery", "BATTERY", true },
  { "interval", "INTERVAL", true },
  { "speed", "SPEED", true },
  { "dir", "DIR", true },
  { "distance", "DISTANCE", true },
  { "energy", "ENERGY", true },
  { "uptime", "UPTIME", true },
  { "voltage", "VOLTAGE", true },
  { "rssi", "RSSI", true },
  { "hubRssi", "HUB_RSSI", true },
  { "sensorStatus", "SENSOR_STATUS", true },
  { "resetFlags", "RESET_FLAGS" },
  { "seq", "SEQ", true },
  { "radioStatus", "RADIO_STATUS", true },
}

local function str(v)
  if v == nil then
    return ""
  end
  return tostring(v)
end

--- Encode a table of numbers, strings and nils into flat string params; nil becomes "".
---@param values table<string, number|string|nil>
---@return table<string,string>
function Link.encodeFlat(values)
  local out = {}
  for k, v in pairs(values) do
    out[k] = str(v)
  end
  return out
end

--- Decode flat params: keys in numericKeys go through tonumber, "" becomes nil.
---@param params table
---@param numericKeys table<string, boolean>
---@return table
function Link.decodeFlat(params, numericKeys)
  local out = {}
  if type(params) ~= "table" then
    return out
  end
  for k, v in pairs(params) do
    if v ~= "" and v ~= nil then
      if numericKeys[k] then
        out[k] = tonumber(v)
      else
        out[k] = v
      end
    end
  end
  return out
end

--- Encode a decoded Message into flat params.
---@param msg table
---@return table<string,string>
function Link.encodePacket(msg)
  local out = { V = Link.VERSION }
  for _, f in ipairs(FIELDS) do
    out[f[2]] = str(msg[f[1]])
  end
  return out
end

--- Decode flat params into a Message, or nil when KIND or SERIAL is missing.
---@param params table
---@return table|nil
function Link.decodePacket(params)
  if type(params) ~= "table" or (params.KIND or "") == "" or (params.SERIAL or "") == "" then
    return nil
  end
  local msg = {}
  for _, f in ipairs(FIELDS) do
    local v = params[f[2]]
    if v ~= nil and v ~= "" then
      if f[3] then
        msg[f[1]] = tonumber(v)
      else
        msg[f[1]] = v
      end
    end
  end
  return msg
end

return Link
