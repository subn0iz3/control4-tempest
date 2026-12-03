--- Names of the weather icons shipped with the Display, one per condition.
--- Each name has an SVG and PNGs at 70, 90 and 300 px under
--- www/icons/weather/. Pure Lua: no Control4 calls.
local Icons = {}

Icons.NAMES = {
  "clear-day",
  "clear-night",
  "cloudy",
  "foggy",
  "partly-cloudy-day",
  "partly-cloudy-night",
  "possibly-rainy-day",
  "possibly-rainy-night",
  "possibly-sleet-day",
  "possibly-sleet-night",
  "possibly-snow-day",
  "possibly-snow-night",
  "possibly-thunderstorm-day",
  "possibly-thunderstorm-night",
  "rainy",
  "sleet",
  "snow",
  "thunderstorm",
  "windy",
}

--- The icon for a condition we have no artwork for.
Icons.DEFAULT = "cloudy"

local KNOWN = {}
for _, name in ipairs(Icons.NAMES) do
  KNOWN[name] = true
end

--- The name itself when we have an icon for it, otherwise the default.
---@param name string|nil
---@return string
function Icons.known(name)
  if name ~= nil and KNOWN[name] then
    return name
  end
  return Icons.DEFAULT
end

return Icons
