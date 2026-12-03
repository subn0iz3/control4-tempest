-- Binding classes and link commands carry neutral names: Composer matches bindings by class name,
-- so a WeatherFlow-specific identifier can't be changed once released.
local T = require("testlib")
local F = require("c4_fixtures")
local Link = require("weatherflow.link")

T.section("no WeatherFlow-specific link identifiers")
do
  for key, value in pairs(Link) do
    if type(value) == "string" and key ~= "VERSION" then
      T.truthy("Link." .. key .. " is neutral", value:match("^WX_") ~= nil or value:match("^WEATHER_") ~= nil)
    end
  end
  local root = F.repoRoot()
  local cmd = string.format(
    "cd %q && grep -rn 'WEATHERFLOW_STATION\\|WEATHERFLOW_DISPLAY\\|\"WF_' drivers src test"
      .. " | grep -v '^test/test_wf_link_names.lua:'",
    root
  )
  local pipe = assert(io.popen(cmd))
  local found = pipe:read("*a")
  pipe:close()
  T.eq("old identifiers left", found, "")
end

T.finish()
