--- Unit conversion from internal SI values to the user's display system.
local Units = {}

local function round(x, dp)
  local m = 10 ^ dp
  return math.floor(x * m + 0.5) / m
end

-- quantity -> { imperial = { factor, dp }, metric = { factor, dp } }
local SPECS = {
  speed = { { 2.236936, 1 }, { 1, 1 } },
  pressure = { { 0.0295300, 2 }, { 1, 1 } },
  rain = { { 1 / 25.4, 2 }, { 1, 1 } },
  rainRate = { { 1 / 25.4, 2 }, { 1, 1 } },
  distance = { { 0.621371, 1 }, { 1, 1 } },
  lux = { { 1, 0 }, { 1, 0 } },
  solar = { { 1, 0 }, { 1, 0 } },
  degrees = { { 1, 0 }, { 1, 0 } },
  count = { { 1, 0 }, { 1, 0 } },
  humidity = { { 1, 1 }, { 1, 1 } },
  uv = { { 1, 1 }, { 1, 1 } },
  percent = { { 1, 0 }, { 1, 0 } },
  volts = { { 1, 2 }, { 1, 2 } },
}

--- Convert an SI value for display. Nil in gives nil out.
---@param value number|nil
---@param quantity string
---@param system string "Imperial" or "Metric"
---@return number|nil
function Units.convert(value, quantity, system)
  if value == nil then
    return nil
  end
  local imperial = system == "Imperial"
  if quantity == "temp" then
    if imperial then
      return round(value * 9 / 5 + 32, 1)
    end
    return round(value, 1)
  end
  local spec = SPECS[quantity]
  if not spec then
    error("unknown quantity: " .. tostring(quantity))
  end
  local s = imperial and spec[1] or spec[2]
  return round(value * s[1], s[2])
end

return Units
