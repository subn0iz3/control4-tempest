-- Writes test/page/fixtures/{full,no-forecast,offline,empty,empty-lists}.json: page models built by DisplayView.build over the
-- cloud fixture, so the page's checks and the Lua module agree on the shape.
--   TZ=UTC ./test/run_test.sh page/make_fixtures.lua
-- (tools/page-check runs this before every check.)

require("c4_shim")
require("drivers-common-public.global.lib") -- the vendored JSON needs its tostring_return_period
require("c4_json")()
local F = require("c4_fixtures")
local fixture = require("wf_fixture")
local Cloud = require("weatherflow.cloud")
local View = require("weatherflow.display_view")

local fc = assert(Cloud.parseForecast(fixture("cloud/forecast")))
local NOW = fc.hourly[1].time + 1800

local function forecast()
  local full = Cloud.fullForecast(fc, NOW)
  full.updated = NOW
  return full
end

local function state(extra)
  local s = {
    si = {
      Temperature = 12.2,
      ["Feels Like"] = 11.4,
      ["Dew Point"] = 6.1,
      Humidity = 66,
      Pressure = 1023.6,
      Brightness = 49959,
      ["UV Index"] = 1.7,
      ["Solar Radiation"] = 417,
      ["Wind Average"] = 2.2,
      ["Wind Gust"] = 3.1,
      ["Wind Direction"] = 200,
      ["Wind Cardinal"] = "SSW",
      ["Rain Last Hour"] = 0,
      ["Rain Today"] = 2.54,
      ["Rain Yesterday"] = 0,
      ["Rain Rate"] = 0,
      ["Strikes Last Hour"] = 0,
      ["Strikes Last 3 Hours"] = 2,
      ["Last Strike Distance"] = 10,
      ["Last Strike Time"] = "2023-11-15 14:39:00",
      ["Last Update"] = "2023-11-15 14:14:00",
    },
    units = "Imperial",
    rainSource = "NearCast",
    online = true,
    status = "OK",
    cloud = "OK",
  }
  for k, v in pairs(extra or {}) do
    s[k] = v
  end
  return s
end

local models = {
  full = View.build(state(), forecast(), NOW),
  ["no-forecast"] = View.build(state({ cloud = "No token" }), nil, NOW),
  offline = View.build(state({ online = false }), forecast(), NOW),
  empty = View.build(nil, nil, NOW),
  -- The controller's encoder writes an empty Lua list as {}, so the page can get {} where it expects an array.
  ["empty-lists"] = View.build(state(), forecast(), NOW),
}
models["empty-lists"].hours = "__EMPTY_OBJECT__"
models["empty-lists"].days = "__EMPTY_OBJECT__"

local dir = F.repoRoot() .. "/test/page/fixtures/"
for name, model in pairs(models) do
  local fh = assert(io.open(dir .. name .. ".json", "wb"))
  fh:write((JSON:encode_pretty(model):gsub('"__EMPTY_OBJECT__"', "{}")), "\n")
  fh:close()
  print("wrote " .. dir .. name .. ".json")
end
