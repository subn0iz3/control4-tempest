--- Derived weather values. All results are unrounded.
local Derived = {}

local COMPASS = { "N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW" }

--- Dew point in C (Magnus formula).
function Derived.dewPoint(tC, rh)
  if tC == nil or rh == nil or rh <= 0 then
    return nil
  end
  local a, b = 17.625, 243.04
  local g = math.log(rh / 100) + a * tC / (b + tC)
  return b * g / (a - g)
end

--- NWS Rothfusz heat index in F. Nil unless tF >= 80 and rh >= 40.
function Derived.heatIndexF(tF, rh)
  if tF == nil or rh == nil or tF < 80 or rh < 40 then
    return nil
  end
  local T, R = tF, rh
  return -42.379
    + 2.04901523 * T
    + 10.14333127 * R
    - 0.22475541 * T * R
    - 0.00683783 * T * T
    - 0.05481717 * R * R
    + 0.00122874 * T * T * R
    + 0.00085282 * T * R * R
    - 0.00000199 * T * T * R * R
end

--- NWS 2001 wind chill in F. Nil unless tF <= 50 and mph >= 3.
function Derived.windChillF(tF, mph)
  if tF == nil or mph == nil or tF > 50 or mph < 3 then
    return nil
  end
  local v = mph ^ 0.16
  return 35.74 + 0.6215 * tF - 35.75 * v + 0.4275 * tF * v
end

--- Apparent temperature in C: heat index, else wind chill, else the air temperature.
function Derived.feelsLike(tC, rh, windMs)
  if tC == nil then
    return nil
  end
  local tF = tC * 9 / 5 + 32
  local f = Derived.heatIndexF(tF, rh)
  if f == nil and windMs ~= nil then
    f = Derived.windChillF(tF, windMs * 2.236936)
  end
  if f == nil then
    return tC
  end
  return (f - 32) * 5 / 9
end

--- 16-point compass direction for a bearing in degrees.
function Derived.cardinal(deg)
  if deg == nil then
    return nil
  end
  local idx = math.floor((deg % 360) / 22.5 + 0.5) % 16
  return COMPASS[idx + 1]
end

return Derived
