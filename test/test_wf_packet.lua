-- Tests for the WeatherFlow UDP packet decoder and sensor-status text.
--
-- Run from the driver root:
--   ./test/run_test.sh test_wf_packet.lua

local T = require("testlib")

require("c4_shim")
require("c4_json")()
local fixture = require("wf_fixture")
local Packet = require("weatherflow.packet")
local SensorStatus = require("weatherflow.sensor_status")

local function decode(name)
  local msgs, err = Packet.decode(fixture(name))
  assert(msgs, err)
  return msgs
end

T.section("decode obs_st")
do
  local msgs = decode("obs_st")
  T.eq("one message per row", #msgs, 1)
  local m = msgs[1]
  T.eq("kind", m.kind, "obs")
  T.eq("temp", m.temp, 22.37)
  T.eq("humidity", m.humidity, 50.26)
  T.eq("pressure", m.pressure, 1017.57)
  T.eq("windDir", m.windDir, 144)
  T.eq("interval", m.interval, 1)
  T.eq("serial", m.serial, "ST-00000512")
  T.eq("hub", m.hub, "HB-00013030")
  T.eq("firmware", m.firmware, 129)
  T.eq("time", m.time, 1588948614)
  T.eq("windLull", m.windLull, 0.18)
  T.eq("windAvg", m.windAvg, 0.22)
  T.eq("windGust", m.windGust, 0.27)
  T.eq("windInterval", m.windInterval, 6)
  T.eq("lux", m.lux, 328)
  T.eq("uv", m.uv, 0.03)
  T.eq("solar", m.solar, 3)
  T.eq("rainMinute", m.rainMinute, 0.0)
  T.eq("precipType", m.precipType, 0)
  T.eq("strikeDist", m.strikeDist, 0)
  T.eq("strikeCount", m.strikeCount, 0)
  T.eq("battery", m.battery, 2.41)
end

T.section("decode keeps nil for null slots")
do
  local m = decode("obs_st_nulls")[1]
  T.eq("temp nil", m.temp, nil)
  T.eq("humidity nil", m.humidity, nil)
  T.eq("pressure survives", m.pressure, 1017.57)
  T.eq("later slots survive", m.lux, 328)
  T.eq("last slot survives", m.interval, 1)
end

T.section("decode tolerates null hub_sn and null rows")
do
  local m = Packet.decode(
    '{"serial_number":"ST-00000512","type":"obs_st","hub_sn":null,"obs":[[1,0.1,0.2,0.3,4,6,1000,20,50,1,1,1,0,0,0,0,2.4,1]]}'
  )[1]
  T.eq("hub_sn null is nil", m.hub, nil)
  local rows = Packet.decode(
    '{"serial_number":"ST-00000512","type":"obs_st","obs":[null,[1,0.1,0.2,0.3,4,6,1000,20,50,1,1,1,0,0,0,0,2.4,1]]}'
  )
  T.eq("null row skipped", #rows, 1)
  T.eq("real row kept", rows[1].time, 1)
end

T.section("decode rapid_wind / evt_precip / evt_strike")
do
  local w = decode("rapid_wind")[1]
  T.eq("wind kind", w.kind, "wind")
  T.eq("speed", w.speed, 2.3)
  T.eq("dir", w.dir, 128)
  T.eq("rain_start kind", decode("evt_precip")[1].kind, "rain_start")
  local s = decode("evt_strike")[1]
  T.eq("strike kind", s.kind, "strike")
  T.eq("distance", s.distance, 27)
  T.eq("energy", s.energy, 3848)
end

T.section("decode device_status / hub_status")
do
  local d = decode("device_status")[1]
  T.eq("kind", d.kind, "device_status")
  T.eq("uptime", d.uptime, 2189)
  T.eq("voltage", d.voltage, 3.5)
  T.eq("rssi", d.rssi, -17)
  T.eq("hubRssi", d.hubRssi, -87)
  T.eq("sensorStatus", d.sensorStatus, 36)
  T.eq("firmware", d.firmware, 129)
  local h = decode("hub_status")[1]
  T.eq("kind", h.kind, "hub_status")
  T.eq("serial", h.serial, "HB-00013030")
  T.eq("hub", h.hub, "HB-00013030")
  T.eq("firmware normalised to number", h.firmware, 35)
  T.eq("uptime", h.uptime, 1670133)
  T.eq("rssi", h.rssi, -62)
  T.eq("resetFlags", h.resetFlags, "BOR,PIN,POR")
  T.eq("seq", h.seq, 2)
  T.eq("radioStatus", h.radioStatus, 3)
end

T.section("obs_air is unsupported")
do
  local m = decode("obs_air")[1]
  T.eq("kind", m.kind, "unsupported")
  T.eq("type", m.type, "obs_air")
  T.eq("serial", m.serial, "AR-00004049")
end

T.section("garbage is rejected")
do
  local msgs, err = Packet.decode("{not json")
  T.eq("bad json", msgs, nil)
  T.eq("reason", type(err), "string")
  T.eq("no serial", (Packet.decode('{"type":"obs_st"}')), nil)
  T.eq("no type", (Packet.decode('{"serial_number":"X"}')), nil)
  T.eq("null serial", (Packet.decode('{"type":"obs_st","serial_number":null,"obs":[]}')), nil)
  T.eq("null hub serial", (Packet.decode('{"type":"hub_status","serial_number":null}')), nil)
  T.eq("numeric serial", (Packet.decode('{"type":"hub_status","serial_number":7}')), nil)
end

T.section("sensor status text")
do
  T.eq("zero", SensorStatus.describe(0), "OK")
  T.eq("36", SensorStatus.describe(36), "lightning disturber, humidity failed")
  T.eq("booster detected ignored", SensorStatus.describe(0x200), "OK")
  T.eq("mixed", SensorStatus.describe(0x8000 + 64), "wind failed, power booster depleted")
  T.eq("shore", SensorStatus.describe(0x10000), "power booster shore power")
  T.truthy("fault", SensorStatus.isFault(36))
  T.falsy("booster not a fault", SensorStatus.isFault(0x8000))
  T.falsy("ok", SensorStatus.isFault(0))
end

T.finish()
