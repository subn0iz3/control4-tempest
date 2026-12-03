-- Tests for src/weatherflow/totals.lua (rolling rain and lightning totals).
--   ./test/run_test.sh test_wf_totals.lua

local T = require("testlib")
local Totals = require("weatherflow.totals")

local t0 = 1700000040 -- on a minute boundary
local function near(a, b)
  return math.abs(a - b) < 1e-9
end

T.section("rain sums last hour")
do
  local x = Totals.new()
  x:addObs(t0, 0.1, 0)
  x:addObs(t0 + 60, 0.1, 0)
  x:addObs(t0 + 120, 0.1, 0)
  T.check("0.3 mm", near(x:rainLastHour(), 0.3), x:rainLastHour())
end

T.section("hour window drops old minutes")
do
  local x = Totals.new()
  x:addObs(t0, 0.5, 0)
  x:addObs(t0 + 3660, 0, 0)
  T.check("hour is 0", near(x:rainLastHour(), 0), x:rainLastHour())
  T.check("today keeps 0.5", near(x:rainToday(), 0.5), x:rainToday())
end

T.section("duplicate obs not double counted")
do
  local x = Totals.new()
  x:addObs(t0, 0.1, 1)
  x:addObs(t0, 0.1, 1)
  T.check("0.1 mm", near(x:rainLastHour(), 0.1), x:rainLastHour())
  T.eq("1 strike", x:strikes(3600), 1)
end

T.section("out of order obs counted once")
do
  local x = Totals.new()
  x:addObs(t0 + 60, 0.2, 0)
  x:addObs(t0, 0.1, 0)
  T.check("0.3 mm", near(x:rainLastHour(), 0.3), x:rainLastHour())
end

T.section("obs older than 24 h is ignored")
do
  local x = Totals.new()
  x:addObs(t0 + 25 * 3600, 0, 0)
  x:addObs(t0, 5, 5)
  T.check("no rain", near(x:rainToday(), 0), x:rainToday())
  T.eq("no strikes", x:strikes(10800), 0)
end

T.section("nil values store zero")
do
  local x = Totals.new()
  x:addObs(t0, nil, nil)
  T.check("rain 0", near(x:rainLastHour(), 0))
  T.eq("strikes 0", x:strikes(3600), 0)
end

T.section("strikes 1h and 3h")
do
  local x = Totals.new()
  x:addObs(t0, 0, 2)
  x:addObs(t0 + 7200, 0, 3)
  x:addObs(t0 + 7260, 0, 0)
  T.eq("1h", x:strikes(3600), 3)
  T.eq("3h", x:strikes(10800), 5)
end

T.section("restored state keeps today")
do
  local dateOf = function(e)
    return e < t0 + 100000 and "D1" or "D2"
  end
  local x = Totals.new(nil, { dateOf = dateOf })
  x:addObs(t0, 0.4, 1)
  x:addObs(t0 + 60, 0.1, 0)
  local y = Totals.new(x:state(), { dateOf = dateOf })
  T.check("same today", near(y:rainToday(), x:rainToday()), y:rainToday())
  T.check("today is 0.5", near(y:rainToday(), 0.5), y:rainToday())
  T.eq("strikes restored", y:strikes(3600), 1)
  -- date change after restore still drops the old day
  y:addObs(t0 + 100020, 0.2, 0)
  T.check("rolled after restore", near(y:rainToday(), 0.2), y:rainToday())
end

T.section("first obs on a new date resets today")
do
  local split = t0 + 600
  local dateOf = function(e)
    return e < split and "D1" or "D2"
  end
  local x = Totals.new(nil, { dateOf = dateOf })
  x:addObs(t0, 0.3, 0)
  x:addObs(t0 + 540, 0.2, 0)
  x:addObs(split, 0.1, 0)
  x:addObs(split + 60, 0.1, 0)
  T.check("only D2 minutes", near(x:rainToday(), 0.2), x:rainToday())
  T.check("hour still has all", near(x:rainLastHour(), 0.7), x:rainLastHour())
end

T.section("window boundaries cover exactly S/60 minutes")
do
  local x = Totals.new()
  for i = 0, 59 do
    x:addObs(t0 + i * 60, 0.1, 0)
  end
  T.check("60 obs make 6.0 mm", near(x:rainLastHour(), 6.0), x:rainLastHour())
  x:addObs(t0 + 60 * 60, 0.1, 0)
  T.check("61st obs keeps 6.0 mm", near(x:rainLastHour(), 6.0), x:rainLastHour())

  local y = Totals.new()
  y:addObs(t0, 0.5, 0)
  y:addObs(t0 + 3600, 0, 0)
  T.check("rain at +3600 s excluded", near(y:rainLastHour(), 0), y:rainLastHour())

  local z = Totals.new()
  z:addObs(t0, 0, 4)
  z:addObs(t0 + 10800, 0, 0)
  T.eq("strikes at +10800 s excluded", z:strikes(10800), 0)
  local w = Totals.new()
  w:addObs(t0, 0, 4)
  w:addObs(t0 + 10740, 0, 0)
  T.eq("strikes at +10740 s included", w:strikes(10800), 4)
end

T.section("restore from previous day then new date")
do
  local dateOf = function(e)
    return e < t0 + 600 and "D1" or "D2"
  end
  local x = Totals.new(nil, { dateOf = dateOf })
  x:addObs(t0, 0.7, 0)
  local y = Totals.new(x:state(), { dateOf = dateOf })
  y:addObs(t0 + 600, 0.2, 0)
  T.check("only new date rain", near(y:rainToday(), 0.2), y:rainToday())
end

T.section("rain 24h window")
do
  local x = Totals.new()
  for i = 0, 1440 do
    x:addObs(t0 + i * 60, 0.1, 0)
  end
  T.check("24h is 144.0", near(x:rainWindow(86400), 144.0), x:rainWindow(86400))
  T.check("1h alias", near(x:rainLastHour(), x:rainWindow(3600)), x:rainLastHour())
  T.check("1h is 6.0", near(x:rainWindow(3600), 6.0), x:rainWindow(3600))
end

local DAY = 86400
local d1 = 1700000040 - (1700000040 % DAY) + 12 * 3600 -- noon UTC
local function utcDate(e)
  return os.date("!%Y-%m-%d", e)
end

T.section("yesterday kept after rollover")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 1.0, 0)
  x:addObs(d1 + 60, 0.5, 0)
  T.check("none yet", near(x:rainYesterday(), 0), x:rainYesterday())
  x:addObs(d1 + DAY, 0, 0)
  T.check("yesterday 1.5", near(x:rainYesterday(), 1.5), x:rainYesterday())
  T.check("today 0", near(x:rainToday(), 0), x:rainToday())
end

T.section("yesterday zero after a gap")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 1.5, 0)
  x:addObs(d1 + 2 * DAY, 0, 0)
  T.check("gap gives 0", near(x:rainYesterday(), 0), x:rainYesterday())
end

T.section("yesterday survives restore")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 1.5, 0)
  x:addObs(d1 + DAY, 0.2, 0)
  local y = Totals.new(x:state(), { dateOf = utcDate })
  T.check("restored yesterday", near(y:rainYesterday(), 1.5), y:rainYesterday())
  T.check("restored today", near(y:rainToday(), 0.2), y:rainToday())
end

T.section("rollover applied on restore keeps yesterday and resets today")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 1.5, 0)
  local s = x:state()
  s.newest = d1 + DAY
  local y = Totals.new(s, { dateOf = utcDate })
  T.check("yesterday 1.5", near(y:rainYesterday(), 1.5), y:rainYesterday())
  T.check("today 0", near(y:rainToday(), 0), y:rainToday())
end

T.section("old state shape restores")
do
  -- From noon UTC, so the 2 h of rain stays in one day whatever the runner's TZ.
  local s = { newest = d1 + 7200, rain = {}, strikes = {}, day = {} }
  for i = 0, 120 do
    local k = tostring(math.floor((d1 + i * 60) / 60))
    s.rain[k] = 0.1
    s.strikes[k] = 1
    s.day[k] = 0.1
  end
  local ok, y = pcall(Totals.new, s, { dateOf = utcDate })
  T.truthy("loads", ok)
  T.check("yesterday 0", near(y:rainYesterday(), 0), y:rainYesterday())
  T.check("24h has all", near(y:rainWindow(86400), 12.1), y:rainWindow(86400))
end

T.section("strikes pruned at 3 h while rain accepted within 24 h")
do
  local y = Totals.new()
  y:addObs(t0 + 4 * 3600, 0, 0)
  y:addObs(t0 + 3600, 2, 3)
  T.check("accepted within 24h", near(y:rainWindow(86400), 2), y:rainWindow(86400))
  T.eq("old strikes not kept", y:strikes(86400), 0)
end

T.section("rollover is idempotent")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 1.0, 0)
  x:addObs(d1 + 60, 0.5, 0)
  x:addObs(d1 + DAY, 0, 0)
  x:addObs(d1, 1.0, 0) -- duplicate of counted D1 minute
  T.check("duplicate unchanged", near(x:rainYesterday(), 1.5), x:rainYesterday())
  x:addObs(d1, 2.0, 0) -- corrected value replaces
  T.check("corrected replaces", near(x:rainYesterday(), 2.5), x:rainYesterday())
  T.check("today untouched", near(x:rainToday(), 0), x:rainToday())
  x:addObs(d1 + 2 * DAY, 0, 0)
  T.check("D1 dropped at D3", near(x:rainYesterday(), 0), x:rainYesterday())
  local n = 0
  for _ in pairs(x:state().day) do
    n = n + 1
  end
  -- D1 is pruned and the D2 and D3 minutes were dry, so nothing is kept (zero buckets are sparse).
  T.eq("day map holds no D1 minutes", n, 0)
end

T.section("old persisted yesterday field is ignored")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 1.0, 0)
  local s = x:state()
  s.yesterday = { date = "2000-01-01", total = 99 }
  local y = Totals.new(s, { dateOf = utcDate })
  T.check("ignored", near(y:rainYesterday(), 0), y:rainYesterday())
end

T.section("state keys are strings")
do
  local x = Totals.new()
  x:addObs(t0, 0.1, 1)
  local s = x:state()
  local ok = true
  for _, name in ipairs({ "rain", "strikes", "day" }) do
    for k in pairs(s[name]) do
      if type(k) ~= "string" then
        ok = false
      end
    end
  end
  T.check("all bucket keys are strings", ok)
end

local function keyCount(state)
  local n = 0
  for _, name in ipairs({ "rain", "strikes", "day" }) do
    for _ in pairs(state[name]) do
      n = n + 1
    end
  end
  return n
end

T.section("a dry day stores almost nothing")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  for i = 0, 1439 do
    x:addObs(d1 + i * 60, 0, 0)
  end
  T.check("fewer than 10 bucket keys", keyCount(x:state()) < 10, keyCount(x:state()))
  T.eq("newest tracked", x:state().newest, d1 + 1439 * 60)
  T.check("today 0", near(x:rainToday(), 0), x:rainToday())
end

T.section("a zero overwriting a nonzero minute removes it")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 0.5, 2)
  x:addObs(d1, 0, 0)
  T.eq("no bucket keys", keyCount(x:state()), 0)
  T.check("hour 0", near(x:rainLastHour(), 0), x:rainLastHour())
  T.check("today 0", near(x:rainToday(), 0), x:rainToday())
  T.eq("strikes 0", x:strikes(3600), 0)
end

T.section("rollover works on dry days with no buckets")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 1.5, 0)
  x:addObs(d1 + DAY, 0, 0)
  T.check("yesterday 1.5", near(x:rainYesterday(), 1.5), x:rainYesterday())
  x:addObs(d1 + 2 * DAY, 0, 0)
  T.check("yesterday dry", near(x:rainYesterday(), 0), x:rainYesterday())
  T.eq("newest", x:state().newest, d1 + 2 * DAY)
end

T.section("zero buckets in a restored state are dropped")
do
  local k = tostring(math.floor(d1 / 60))
  local y = Totals.new(
    { newest = d1, rain = { [k] = 0 }, strikes = { [k] = 0 }, day = { [k] = 0 } },
    { dateOf = utcDate }
  )
  T.eq("no bucket keys", keyCount(y:state()), 0)
end

T.section("advance moves the windows and the date forward")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 1.0, 3)
  x:advance(d1 + 1800)
  T.check("hour still has it", near(x:rainLastHour(), 1.0), x:rainLastHour())
  x:advance(d1 + 3600)
  T.check("hour decays", near(x:rainLastHour(), 0), x:rainLastHour())
  T.check("24h keeps it", near(x:rainWindow(86400), 1.0), x:rainWindow(86400))
  T.eq("3h strikes kept", x:strikes(10800), 3)
  x:advance(d1 + DAY)
  T.check("today reset", near(x:rainToday(), 0), x:rainToday())
  T.check("yesterday has it", near(x:rainYesterday(), 1.0), x:rainYesterday())
  T.check("24h decays", near(x:rainWindow(86400), 0), x:rainWindow(86400))
  x:advance(d1) -- never backwards
  T.eq("newest kept", x:state().newest, d1 + DAY)
  local empty = Totals.new(nil, { dateOf = utcDate })
  empty:advance(d1)
  T.eq("no data, no newest", empty:state().newest, nil)
end

T.section("dates are computed per new bucket, not per bucket per obs")
do
  local calls = 0
  local dateOf = function(e)
    calls = calls + 1
    return utcDate(e)
  end
  local x = Totals.new(nil, { dateOf = dateOf })
  for i = 0, 119 do
    x:addObs(d1 + i * 60, 0.1, 0)
    x:rainToday() -- as the model reads it after every obs
  end
  calls = 0
  x:addObs(d1 + 120 * 60, 0.1, 0)
  x:rainToday()
  x:rainYesterday()
  T.check("a handful of dateOf calls", calls <= 5, calls)
end

T.section("addBatch inserts a batch and prunes once")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  local batchEnd = d1 + DAY -- noon the next day
  x:addBatch({
    { epoch = batchEnd - 49 * 3600, mm = 9.0 }, -- older than 48 h: skipped
    { epoch = d1 - 3600, mm = 0.5 }, -- 11:00 on d1's date: yesterday by batch end
    { epoch = batchEnd - 1800, mm = 0.25 }, -- today, last hour
    { epoch = batchEnd - 7200, mm = 0.125 }, -- today
  }, batchEnd)
  T.eq("newest is the batch end", x:newest(), batchEnd)
  T.check("last hour", near(x:rainLastHour(), 0.25), x:rainLastHour())
  T.check("today", near(x:rainToday(), 0.375), x:rainToday())
  T.check("yesterday", near(x:rainYesterday(), 0.5), x:rainYesterday())
  T.check("24 h drops the 25 h old minute", near(x:rainWindow(86400), 0.375), x:rainWindow(86400))
end

T.section("addBatch rows in any order give the same totals")
do
  local rows = {}
  for i = 0, 59 do
    rows[#rows + 1] = { epoch = d1 + i * 60, mm = 0.1 }
  end
  local a, b = Totals.new(nil, { dateOf = utcDate }), Totals.new(nil, { dateOf = utcDate })
  a:addBatch(rows, d1 + 3600)
  local reversed = {}
  for i = #rows, 1, -1 do
    reversed[#reversed + 1] = rows[i]
  end
  b:addBatch(reversed, d1 + 3600)
  T.eq("same state", a:state(), b:state())
end

T.section("addBatch is idempotent and merges with what is there")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 1.0, 2)
  local rows = { { epoch = d1 + 60, mm = 0.5 }, { epoch = d1 + 120, mm = 0.5 } }
  x:addBatch(rows, d1 + 180)
  x:addBatch(rows, d1 + 240)
  T.check("today counts each minute once", near(x:rainToday(), 2.0), x:rainToday())
  T.eq("strikes kept", x:strikes(3600), 2)
  x:addBatch({ { epoch = d1 + 60, mm = 0 } }, d1 + 240)
  T.check("a revised zero removes the minute", near(x:rainToday(), 1.5), x:rainToday())
end

T.section("addBatch rolls the date over and drops buckets before yesterday")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 1.0, 0)
  T.check("today before", near(x:rainToday(), 1.0), x:rainToday())
  -- A batch ending two days later, with a row three calendar days before its end (still within 48 h).
  local batchEnd = d1 + 2 * DAY - 11 * 3600 -- 01:00, two dates after d1
  x:addBatch({ { epoch = batchEnd - 47 * 3600, mm = 4.0 }, { epoch = batchEnd - 1800, mm = 0.5 } }, batchEnd)
  T.check("today", near(x:rainToday(), 0.5), x:rainToday())
  T.check("yesterday is empty", near(x:rainYesterday(), 0), x:rainYesterday())
  for k in pairs(x:state().day) do
    local date = utcDate(tonumber(k) * 60)
    T.check(
      "day bucket " .. k .. " is today or yesterday",
      date == utcDate(batchEnd) or date == utcDate(batchEnd - DAY),
      date
    )
  end
end

T.section("addBatch with no rows only advances")
do
  local x = Totals.new(nil, { dateOf = utcDate })
  x:addObs(d1, 1.0, 0)
  x:addBatch({}, d1 + 3600)
  T.eq("newest", x:newest(), d1 + 3600)
  T.check("hour decayed", near(x:rainLastHour(), 0), x:rainLastHour())
  local empty = Totals.new(nil, { dateOf = utcDate })
  empty:addBatch({}, d1)
  T.eq("an empty batch on empty totals sets nothing", empty:newest(), nil)
end

T.section("addBatch of 48 h of minutes is fast")
do
  local rows = {}
  local batchEnd = d1 + DAY
  for i = 0, 2879 do
    rows[#rows + 1] = { epoch = batchEnd - i * 60, mm = (i % 7 == 0) and 0.1 or 0 }
  end
  local x = Totals.new(nil, { dateOf = utcDate })
  local started = os.clock()
  x:addBatch(rows, batchEnd)
  local took = os.clock() - started
  T.check("2880 rows in well under 50 ms", took < 0.05, took)
end

T.finish()
