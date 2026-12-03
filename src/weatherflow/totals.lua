--- Rolling rain and lightning totals, measured against the newest observation epoch.
-- Pure Lua. state() returns plain data (string keys) so it survives persist.
-- Buckets are sparse: a minute with 0 has no key, so a dry day stores nothing.
local Totals = {}
Totals.__index = Totals

local RAIN_KEEP_SECONDS = 24 * 3600
local STRIKE_KEEP_SECONDS = 3 * 3600

local function defaultDateOf(epoch)
  return os.date("%Y-%m-%d", epoch)
end

local function keyOf(minute)
  return tostring(minute)
end

--- Copy with string keys, leaving out zero (and non-numeric) buckets.
local function copyMap(src)
  local out = {}
  for k, v in pairs(src or {}) do
    if type(v) == "number" and v ~= 0 then
      out[tostring(k)] = v
    end
  end
  return out
end

--- Create totals, optionally restored from a previous state().
function Totals.new(state, opts)
  local self = setmetatable({}, Totals)
  self._dateOf = (opts and opts.dateOf) or defaultDateOf
  state = state or {}
  self._newest = state.newest
  self._rain = copyMap(state.rain)
  self._strikes = copyMap(state.strikes)
  self._day = copyMap(state.day)
  self._dates = {} -- day bucket key -> date, so each bucket's date is computed once
  if self._newest then
    self:_prune()
  end
  return self
end

--- Date of a day bucket key, cached for as long as the bucket is kept.
function Totals:_keyDate(k)
  local date = self._dates[k]
  if date == nil then
    date = self._dateOf(tonumber(k) * 60)
    self._dates[k] = date
  end
  return date
end

function Totals:_prune()
  local newestMin = math.floor(self._newest / 60)
  for map, keep in pairs({ [self._rain] = RAIN_KEEP_SECONDS, [self._strikes] = STRIKE_KEEP_SECONDS }) do
    local oldest = newestMin - keep / 60 + 1
    for k in pairs(map) do
      if tonumber(k) < oldest then
        map[k] = nil
      end
    end
  end
  -- Day buckets are kept for today and yesterday only, keyed by minute (idempotent).
  local today = self._dateOf(self._newest)
  if today == self._today then
    return -- same date as last time: nothing has left the two-day span
  end
  local yesterday = self:_dayBefore(today)
  for k in pairs(self._day) do
    local date = self:_keyDate(k)
    if date ~= today and date ~= yesterday then
      self._day[k] = nil
      self._dates[k] = nil
    end
  end
  self._today, self._yesterday = today, yesterday
end

--- Calendar date string before `date` ("YYYY-MM-DD"), or nil if unparseable.
function Totals:_dayBefore(date)
  local year, month, day = tostring(date):match("^(%d+)-(%d+)-(%d+)$")
  if not year then
    return nil
  end
  -- noon avoids DST edge cases; pure calendar arithmetic, independent of dateOf's timezone
  return os.date(
    "%Y-%m-%d",
    os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day) - 1, hour = 12 })
  )
end

--- Sets a sparse bucket: 0 (or nil) removes the key.
local function put(map, key, value)
  if value == nil or value == 0 then
    map[key] = nil
  else
    map[key] = value
  end
end

--- Record one observation. Same-minute reports overwrite; nil values count as 0.
function Totals:addObs(epoch, rainMm, strikes)
  if self._newest and epoch < self._newest - RAIN_KEEP_SECONDS then
    return
  end
  local key = keyOf(math.floor(epoch / 60))
  put(self._rain, key, rainMm)
  put(self._strikes, key, strikes)
  put(self._day, key, rainMm)
  if self._day[key] == nil then
    self._dates[key] = nil
  end
  if not self._newest or epoch > self._newest then
    self._newest = epoch
  end
  self:_prune()
end

--- How far back from its end a batch is kept: two days, so a 48 h batch fills yesterday.
local BATCH_KEEP_SECONDS = 48 * 3600

--- Record a batch of {epoch, mm} rain rows (no strikes) in one go, then move "now" to `batchEnd` (or the newest
--- row) and prune once, so a long batch costs O(n) rather than a prune per row. Rows may come in any order; rows
--- more than 48 h before the batch end are skipped. Same-minute rows overwrite, as addObs does.
---@param rows {epoch: number, mm: number|nil}[]
---@param batchEnd number|nil
function Totals:addBatch(rows, batchEnd)
  if rows == nil or rows[1] == nil then
    if batchEnd then
      self:advance(batchEnd)
    end
    return
  end
  local newest = batchEnd
  for _, row in ipairs(rows) do
    if newest == nil or row.epoch > newest then
      newest = row.epoch
    end
  end
  local oldest = newest - BATCH_KEEP_SECONDS
  for _, row in ipairs(rows) do
    if row.epoch >= oldest then
      local key = keyOf(math.floor(row.epoch / 60))
      put(self._rain, key, row.mm)
      put(self._day, key, row.mm)
      if self._day[key] == nil then
        self._dates[key] = nil
      end
    end
  end
  if not self._newest or newest > self._newest then
    self._newest = newest
  end
  -- Rows can fill dates the last prune never saw, so the day buckets are pruned in full.
  self._today = nil
  self:_prune()
end

--- Moves "now" forward to `epoch` with no observation, so the windows decay and the date rolls over
--- while no data arrives. Never moves backwards, and does nothing before the first observation.
function Totals:advance(epoch)
  if self._newest and epoch > self._newest then
    self._newest = epoch
    self:_prune()
  end
end

--- Epoch the totals are measured against, or nil before the first observation.
function Totals:newest()
  return self._newest
end

local function windowSum(map, newest, seconds)
  if not newest then
    return 0
  end
  -- a window of S seconds is exactly S/60 minute buckets ending at the newest minute
  local oldest = math.floor(newest / 60) - math.floor(seconds / 60) + 1
  local sum = 0
  for k, v in pairs(map) do
    if tonumber(k) >= oldest then
      sum = sum + v
    end
  end
  return sum
end

--- Rain in mm over the last `seconds` (up to 24 h).
function Totals:rainWindow(seconds)
  return windowSum(self._rain, self._newest, seconds)
end

--- Rain in mm over the last hour.
function Totals:rainLastHour()
  return self:rainWindow(3600)
end

--- Sum of day buckets whose date equals `date`.
function Totals:_dayTotal(date)
  local sum = 0
  if date == nil then
    return sum
  end
  for k, v in pairs(self._day) do
    if self:_keyDate(k) == date then
      sum = sum + v
    end
  end
  return sum
end

--- Today's and yesterday's dates, from the newest observation (computed once per date change).
function Totals:_todayAndYesterday()
  if self._today == nil then
    self._today = self._dateOf(self._newest)
    self._yesterday = self:_dayBefore(self._today)
  end
  return self._today, self._yesterday
end

--- Rain in mm since local midnight (date of the newest observation).
function Totals:rainToday()
  if not self._newest then
    return 0
  end
  return self:_dayTotal((self:_todayAndYesterday()))
end

--- Rain in mm for the calendar day before the newest observation's date.
function Totals:rainYesterday()
  if not self._newest then
    return 0
  end
  local _, yesterday = self:_todayAndYesterday()
  return self:_dayTotal(yesterday)
end

--- Lightning strikes within the last `seconds`.
function Totals:strikes(seconds)
  return windowSum(self._strikes, self._newest, seconds)
end

--- Plain serializable snapshot.
function Totals:state()
  return {
    newest = self._newest,
    rain = copyMap(self._rain),
    strikes = copyMap(self._strikes),
    day = copyMap(self._day),
  }
end

return Totals
