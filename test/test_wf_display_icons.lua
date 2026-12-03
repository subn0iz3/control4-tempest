-- Tests for the weather icon names and the icon files shipped for them.
--   ./test/run_test.sh test_wf_display_icons.lua

local T = require("testlib")

local Icons = require("weatherflow.icons")

local REL = "drivers/weatherflow_display/www/icons/weather/"

local function exists(path)
  local f = io.open(path, "rb")
  if f then
    f:close()
  end
  return f ~= nil
end

-- Run from the repo root (make test) or from test/ (run_test.sh).
local DIR = REL
if not exists(DIR .. "clear-day.svg") then
  DIR = "../" .. REL
end

T.section("Icons.NAMES")
T.eq("count", #Icons.NAMES, 19)

T.section("every icon has svg and three pngs")
for _, name in ipairs(Icons.NAMES) do
  T.truthy(name .. ".svg", exists(DIR .. name .. ".svg"))
  for _, size in ipairs({ 70, 90, 300 }) do
    T.truthy(name .. "_" .. size .. ".png", exists(DIR .. name .. "_" .. size .. ".png"))
  end
end

T.section("Icons.known")
T.eq("known name", Icons.known("rainy"), "rainy")
T.eq("bogus falls back", Icons.known("bogus"), "cloudy")
T.eq("nil falls back", Icons.known(nil), "cloudy")
T.eq("default", Icons.DEFAULT, "cloudy")

T.finish()
