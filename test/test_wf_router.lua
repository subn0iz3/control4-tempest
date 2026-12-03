-- Tests for the bridge router and link protocol.
local T = require("testlib")
require("drivers-common-public.global.lib") -- the vendored JSON needs its tostring_return_period
JSON = JSON or require("JSON")
require("c4_shim")
require("c4_json")()

local Router = require("weatherflow.router")
local Link = require("weatherflow.link")

T.section("wantsFull follows the primary binding")
do
  local r = Router.new()
  r:register(1001, 50, "ST-1", "Imperial", true)
  T.eq("primary wants it", r:wantsFull("ST-1"), true)
  r:register(1002, 40, "ST-1", "Imperial", false)
  T.eq("lower id does not", r:wantsFull("ST-1"), false)
  T.eq("unknown serial", r:wantsFull("ST-9"), false)
end

T.section("routes by registered serial")
do
  local r = Router.new()
  r:register(1001, 50, "ST-1")
  r:register(1002, 51, "ST-2")
  T.eq("ST-1", r:targetFor("ST-1"), 1001)
  T.eq("ST-2", r:targetFor("ST-2"), 1002)
  T.eq("unknown", r:targetFor("ST-9"), nil)
  r:register(1001, 50, "ST-3")
  T.eq("re-register replaces serial", r:targetFor("ST-1"), nil)
  T.eq("new serial routed", r:targetFor("ST-3"), 1001)
  r:register(1002, 51, "")
  T.eq("empty serial not routed", r:targetFor("ST-2"), nil)
end

T.section("serials lists each registered serial once, sorted")
do
  local r = Router.new()
  T.eq("none", r:serials(), {})
  r:register(1003, 52, "ST-2")
  r:register(1001, 50, "ST-1")
  r:register(1002, 51, "ST-1")
  r:register(1004, 53, "")
  T.eq("sorted, no duplicates, no empty", r:serials(), { "ST-1", "ST-2" })
  r:unregister(1003)
  T.eq("unregistered dropped", r:serials(), { "ST-1" })
end

T.section("unitsFor gives the primary station's units")
do
  local r = Router.new()
  T.eq("unknown serial", r:unitsFor("ST-1"), nil)
  r:register(1001, 50, "ST-1", "Imperial")
  T.eq("registered units", r:unitsFor("ST-1"), "Imperial")
  r:register(1002, 40, "ST-1", "Metric")
  T.eq("the primary binding's units win", r:unitsFor("ST-1"), "Metric")
  r:register(1003, 60, "ST-2")
  T.eq("no units registered", r:unitsFor("ST-2"), nil)
  r:register(1001, 50, "ST-1", "Metric")
  r:register(1002, 40, "ST-1", "Imperial")
  T.eq("a re-register updates them", r:unitsFor("ST-1"), "Imperial")
end

T.section("duplicate serial routes to lowest device id")
do
  local r = Router.new()
  r:register(1001, 50, "ST-1")
  r:register(1002, 40, "ST-1")
  T.eq("lowest id wins", r:targetFor("ST-1"), 1002)
  T.eq("higher id is duplicate", r:isDuplicate(1001), true)
  T.eq("lowest id is not duplicate", r:isDuplicate(1002), false)
end

T.section("tied and nil device ids are deterministic")
do
  local r = Router.new()
  r:register(1005, 7, "ST-1")
  r:register(1003, 7, "ST-1")
  T.eq("lower binding wins tie", r:targetFor("ST-1"), 1003)
  T.eq("lower binding not duplicate", r:isDuplicate(1003), false)
  T.eq("other binding duplicate", r:isDuplicate(1005), true)
  local r2 = Router.new()
  r2:register(1001, nil, "ST-1")
  r2:register(1002, 99, "ST-1")
  T.eq("numbered beats nil id", r2:targetFor("ST-1"), 1002)
  T.eq("nil id is duplicate", r2:isDuplicate(1001), true)
  local r3 = Router.new()
  r3:register(1001, nil, "ST-1")
  T.eq("lone nil id routes", r3:targetFor("ST-1"), 1001)
  T.eq("lone nil id not duplicate", r3:isDuplicate(1001), false)
end

T.section("unregister removes route")
do
  local r = Router.new()
  r:register(1001, 50, "ST-1")
  r:unregister(1001)
  T.eq("no target", r:targetFor("ST-1"), nil)
  T.eq("not duplicate", r:isDuplicate(1001), false)
end

T.section("unsupported listed not routed")
do
  local r = Router.new()
  r:heard({ kind = "unsupported", type = "obs_air", serial = "AR-1", hub = "HB-1" }, 1000)
  r:heard({ kind = "obs", serial = "ST-1", hub = "HB-1", firmware = 171 }, 1000)
  T.eq("tempests", #r:tempests(), 1)
  T.eq("only the Tempest", r:tempests()[1], "ST-1")
  T.eq("hub from hub field", r:hubList(1000)[1].serial, "HB-1")
end

T.section("unassigned lists tempests without a station")
do
  local r = Router.new()
  r:heard({ kind = "obs", serial = "ST-2" }, 1)
  r:heard({ kind = "obs", serial = "ST-1" }, 1)
  r:register(1001, 50, "ST-1")
  T.eq("one unassigned", #r:unassigned(), 1)
  T.eq("ST-2", r:unassigned()[1], "ST-2")
  T.eq("sorted tempests", r:tempests()[1], "ST-1")
end

T.section("hub offline after 60 s")
do
  local r = Router.new()
  r:heard({ kind = "hub_status", serial = "HB-1", uptime = 5, rssi = -50, firmware = "194", resetFlags = "BOR" }, 1000)
  local h = r:hubList(1060)[1]
  T.eq("serial", h.serial, "HB-1")
  T.eq("online at 60", h.online, true)
  T.eq("uptime", h.uptime, 5)
  T.eq("rssi", h.rssi, -50)
  T.eq("firmware", h.firmware, "194")
  T.eq("resetFlags", h.resetFlags, "BOR")
  T.eq("offline at 61", r:hubList(1061)[1].online, false)
  r:heard({ kind = "obs", serial = "ST-1", hub = "HB-2" }, 2000)
  T.eq("station msg does not refresh hub", r:hubList(2000)[2].online, false)
end

T.section("hub IP is recorded from the datagram address")
do
  local r = Router.new()
  r:heard({ kind = "obs", serial = "ST-1", hub = "HB-1", firmware = 171 }, 1000, "192.168.1.50")
  r:heard({ kind = "hub_status", serial = "HB-2", firmware = "194" }, 1000)
  T.eq("hub ip from a station's packet", r:hubList(1000)[1].ip, "192.168.1.50")
  T.eq("unknown ip", r:hubList(1000)[2].ip, nil)
  r:heard({ kind = "hub_status", serial = "HB-2", firmware = "194" }, 1001, "192.168.1.51")
  T.eq("hub ip from its own status", r:hubList(1001)[2].ip, "192.168.1.51")
end

local fixture = require("wf_fixture")
local Packet = require("weatherflow.packet")

T.section("packet round-trips through flat params")
do
  for _, name in ipairs({
    "obs_st",
    "obs_st_nulls",
    "rapid_wind",
    "evt_precip",
    "evt_strike",
    "device_status",
    "hub_status",
  }) do
    for i, m in ipairs(assert(Packet.decode(fixture(name)))) do
      m.hubIp = "192.168.1.50"
      local params = Link.encodePacket(m)
      for k, v in pairs(params) do
        T.eq(name .. " " .. k .. " is a string", type(v), "string")
      end
      T.eq(name .. " #" .. i, Link.decodePacket(params), m)
    end
  end
  T.eq("version", Link.encodePacket({ kind = "obs", serial = "ST-1" }).V, "1")
end

T.section("nil fields survive as nil")
do
  local params = Link.encodePacket({ kind = "obs", serial = "ST-1", temp = 20 })
  T.eq("encoded as empty", params.HUMIDITY, "")
  local n = Link.decodePacket(params)
  T.eq("humidity nil", n.humidity, nil)
  T.eq("temp", n.temp, 20)
end

T.section("floats keep precision")
do
  local f = Link.decodePacket(
    Link.encodePacket({ kind = "obs", serial = "ST-1", temp = 0.1, pressure = 1013.25, windAvg = 12.345678901 })
  )
  T.check("temp", math.abs(f.temp - 0.1) < 1e-9, f.temp)
  T.check("pressure", math.abs(f.pressure - 1013.25) < 1e-9, f.pressure)
  T.check("windAvg", math.abs(f.windAvg - 12.345678901) < 1e-9, f.windAvg)
end

T.section("missing KIND gives nil")
do
  T.eq("no params", Link.decodePacket({}), nil)
  T.eq("no KIND", Link.decodePacket({ SERIAL = "ST-1" }), nil)
  T.eq("empty KIND", Link.decodePacket({ KIND = "", SERIAL = "ST-1" }), nil)
  T.eq("no SERIAL", Link.decodePacket({ KIND = "obs" }), nil)
end

T.section("flat helpers round-trip numbers, strings and nil")
do
  local flat = Link.encodeFlat({ N = 1.5, S = "abc", Z = nil, I = 3 })
  T.eq("number as string", flat.N, "1.5")
  T.eq("string", flat.S, "abc")
  local back = Link.decodeFlat(flat, { N = true, I = true })
  T.eq("number", back.N, 1.5)
  T.eq("integer", back.I, 3)
  T.eq("string kept", back.S, "abc")
  T.eq("empty is nil", Link.decodeFlat({ N = "" }, { N = true }).N, nil)
  T.eq("commands", Link.FORECAST .. Link.NEARCAST .. Link.CLOUD_STATUS, "WX_FORECASTWX_NEARCASTWX_CLOUD_STATUS")
  T.eq("class", Link.CLASS, "WEATHER_STATION")
end

T.finish()
