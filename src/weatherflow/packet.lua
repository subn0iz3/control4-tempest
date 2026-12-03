--- Decoder for WeatherFlow Tempest UDP (v171) broadcast packets.
local Json = require("weatherflow.json")

local Packet = {}
local scalar = Json.scalar

-- 1-based positions in an obs_st row.
local OBS_FIELDS = {
  { 2, "windLull" },
  { 3, "windAvg" },
  { 4, "windGust" },
  { 5, "windDir" },
  { 6, "windInterval" },
  { 7, "pressure" },
  { 8, "temp" },
  { 9, "humidity" },
  { 10, "lux" },
  { 11, "uv" },
  { 12, "solar" },
  { 13, "rainMinute" },
  { 14, "precipType" },
  { 15, "strikeDist" },
  { 16, "strikeCount" },
  { 17, "battery" },
  { 18, "interval" },
}

local function decodeObs(msg, pkt)
  local out = {}
  if type(pkt.obs) ~= "table" then
    return out
  end
  -- JSON null decodes to an empty table, so read every slot through scalar() and skip null rows.
  for r = 1, #pkt.obs do
    local row = pkt.obs[r]
    if type(row) == "table" and next(row) ~= nil then
      local m = {
        kind = "obs",
        serial = msg.serial,
        hub = msg.hub,
        time = scalar(row[1]),
        firmware = scalar(pkt.firmware_revision),
      }
      for _, f in ipairs(OBS_FIELDS) do
        m[f[2]] = scalar(row[f[1]])
      end
      out[#out + 1] = m
    end
  end
  return out
end

---@param text string
---@return table[]|nil msgs
---@return string? err
function Packet.decode(text)
  if type(text) ~= "string" then
    return nil, "packet is not a string"
  end
  local pkt = Json.decode(text)
  if type(pkt) ~= "table" then
    return nil, "not valid JSON"
  end
  if type(pkt.type) ~= "string" then
    return nil, "missing type"
  end
  local serial = scalar(pkt.serial_number)
  if type(serial) ~= "string" then
    return nil, "missing serial_number"
  end

  local t = pkt.type
  local msg = { serial = serial, hub = scalar(pkt.hub_sn) }

  if t == "obs_st" then
    return decodeObs(msg, pkt)
  elseif t == "rapid_wind" then
    if type(pkt.ob) ~= "table" then
      return nil, "missing ob"
    end
    local ob = pkt.ob
    msg.kind, msg.time, msg.speed, msg.dir = "wind", scalar(ob[1]), scalar(ob[2]), scalar(ob[3])
  elseif t == "evt_precip" then
    if type(pkt.evt) ~= "table" then
      return nil, "missing evt"
    end
    local evt = pkt.evt
    msg.kind, msg.time = "rain_start", scalar(evt[1])
  elseif t == "evt_strike" then
    if type(pkt.evt) ~= "table" then
      return nil, "missing evt"
    end
    local evt = pkt.evt
    msg.kind, msg.time, msg.distance, msg.energy = "strike", scalar(evt[1]), scalar(evt[2]), scalar(evt[3])
  elseif t == "device_status" then
    msg.kind, msg.time = "device_status", scalar(pkt.timestamp)
    msg.uptime, msg.voltage, msg.firmware = scalar(pkt.uptime), scalar(pkt.voltage), scalar(pkt.firmware_revision)
    msg.rssi, msg.hubRssi, msg.sensorStatus = scalar(pkt.rssi), scalar(pkt.hub_rssi), scalar(pkt.sensor_status)
  elseif t == "hub_status" then
    msg.kind, msg.time = "hub_status", scalar(pkt.timestamp)
    msg.hub = serial
    msg.uptime, msg.rssi = scalar(pkt.uptime), scalar(pkt.rssi)
    local fw = scalar(pkt.firmware_revision)
    msg.firmware = tonumber(fw) or fw
    msg.resetFlags, msg.seq = scalar(pkt.reset_flags), scalar(pkt.seq)
    if type(pkt.radio_stats) == "table" then
      msg.radioStatus = scalar(pkt.radio_stats[4])
    end
  else
    msg.kind, msg.type = "unsupported", t
  end
  return { msg }
end

return Packet
