--- Picks the next-hour, today and tomorrow slots out of a parsed cloud forecast.
--- Everything is SI; the station converts for display.
local Forecast = {}

local function slot(key, name, varType, quantity)
  return { key = key, name = name, varType = varType, quantity = quantity }
end

local SLOTS = {
  slot("NH_TEMP", "Forecast Temperature", "NUMBER", "temp"),
  slot("NH_FEELS", "Forecast Feels Like", "NUMBER", "temp"),
  slot("NH_RAIN_CHANCE", "Forecast Rain Chance", "NUMBER", "percent"),
  slot("NH_RH", "Forecast Humidity", "NUMBER", "humidity"),
  slot("NH_PRESSURE", "Forecast Pressure", "NUMBER", "pressure"),
  slot("NH_UV", "Forecast UV", "NUMBER", "uv"),
  slot("NH_WIND_AVG", "Forecast Wind Average", "NUMBER", "speed"),
  slot("NH_WIND_DIR", "Forecast Wind Direction", "NUMBER", "degrees"),
  slot("NH_CONDITIONS", "Forecast Conditions", "STRING", nil),
}

for _, day in ipairs({ { "T", "Today" }, { "M", "Tomorrow" } }) do
  local p, label = day[1] .. "_", day[2] .. " "
  SLOTS[#SLOTS + 1] = slot(p .. "HIGH", label .. "High", "NUMBER", "temp")
  SLOTS[#SLOTS + 1] = slot(p .. "LOW", label .. "Low", "NUMBER", "temp")
  SLOTS[#SLOTS + 1] = slot(p .. "RAIN_CHANCE", label .. "Rain Chance", "NUMBER", "percent")
  SLOTS[#SLOTS + 1] = slot(p .. "RAIN_TYPE", label .. "Rain Type", "STRING", nil)
  SLOTS[#SLOTS + 1] = slot(p .. "CONDITIONS", label .. "Conditions", "STRING", nil)
  SLOTS[#SLOTS + 1] = slot(p .. "EXPECTED_RAIN", label .. "Expected Rain", "NUMBER", "rain")
end

SLOTS[#SLOTS + 1] = slot("UPDATED", "Forecast Updated", "STRING", nil)

Forecast.SLOTS = SLOTS

local RAIN_TYPES = { rain = "Rain", snow = "Snow", sleet = "Sleet", storm = "Storm" }

local function utcDate(epoch)
  return os.date("!%Y-%m-%d", epoch)
end

--- Calendar date after `date` ("YYYY-MM-DD"). Pure calendar arithmetic anchored at noon, so DST
--- and dateOf's timezone can't skip or repeat a date.
local function dayAfter(date)
  local year, month, day = tostring(date):match("^(%d+)-(%d+)-(%d+)$")
  if not year then
    return nil
  end
  return os.date(
    "%Y-%m-%d",
    os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day) + 1, hour = 12 })
  )
end

local function rainType(day)
  if not day.rainChance or day.rainChance == 0 then
    return "None"
  end
  return RAIN_TYPES[day.rainType] or "None"
end

local function findDay(daily, date, dateOf)
  for _, d in ipairs(daily) do
    if d.dayStart and dateOf(d.dayStart) == date then
      return d
    end
  end
end

--- Rain expected on `date` in the hours not yet over at `from` (the current hour counts), or nil when the forecast
--- has no hourly rain for that date at all. A covered date whose hours have all passed expects 0.
local function expectedRain(hourly, date, from, dateOf)
  local sum, covered = 0, false
  for _, h in ipairs(hourly) do
    if h.time and h.rain and dateOf(h.time) == date then
      covered = true
      if h.time + 3600 > from then
        sum = sum + h.rain
      end
    end
  end
  if covered then
    return sum
  end
end

local function fillDay(out, prefix, day, hourly, date, from, dateOf)
  if not day then
    return
  end
  out[prefix .. "HIGH"] = day.high
  out[prefix .. "LOW"] = day.low
  out[prefix .. "RAIN_CHANCE"] = day.rainChance
  out[prefix .. "RAIN_TYPE"] = rainType(day)
  out[prefix .. "CONDITIONS"] = day.conditions
  out[prefix .. "EXPECTED_RAIN"] = expectedRain(hourly, date, from, dateOf)
end

--- Compute slot values (SI) from a parsed forecast. Slots without data are nil.
---@param fc table {daily, hourly} from Cloud.parseForecast
---@param now integer epoch seconds
---@param dateOf? fun(epoch: integer): string local calendar date of an epoch (default UTC)
---@return table<string, number|string>
function Forecast.compute(fc, now, dateOf)
  dateOf = dateOf or utcDate
  local out = {}
  fc = fc or {}
  local daily, hourly = fc.daily or {}, fc.hourly or {}

  for _, h in ipairs(hourly) do
    if h.time and h.time >= now then
      out.NH_TEMP = h.temp
      out.NH_FEELS = h.feels
      out.NH_RAIN_CHANCE = h.rainChance
      out.NH_RH = h.rh
      out.NH_PRESSURE = h.pressure
      out.NH_UV = h.uv
      out.NH_WIND_AVG = h.windAvg
      out.NH_WIND_DIR = h.windDir
      out.NH_CONDITIONS = h.conditions
      break
    end
  end

  local today = dateOf(now)
  local tomorrow = dayAfter(today)
  fillDay(out, "T_", findDay(daily, today, dateOf), hourly, today, now, dateOf)
  fillDay(out, "M_", findDay(daily, tomorrow, dateOf), hourly, tomorrow, 0, dateOf)
  return out
end

return Forecast
