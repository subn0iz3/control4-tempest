-- Tests for src/weatherflow/schedule.lua (the bridge's cloud job schedule).
--   ./test/run_test.sh test_wf_schedule.lua

local T = require("testlib")
local Schedule = require("weatherflow.schedule")

local function noJitter()
  return 0
end

local function sorted(list)
  table.sort(list)
  return list
end

T.section("jobs staggered by offset")
do
  local s = Schedule.new({
    { name = "a", interval_s = 900, offset_s = 0 },
    { name = "b", interval_s = 900, offset_s = 60 },
    { name = "c", interval_s = 1800, offset_s = 120 },
  }, 1000, { random = noJitter })
  T.eq("only a at start", s:due(1000), { "a" })
  T.eq("a is not due again while it runs", s:due(1000), {})
  s:done("a", 1000, "ok")
  T.eq("b at +60", s:due(1060), { "b" })
  s:done("b", 1060, "ok")
  T.eq("c at +120", s:due(1120), { "c" })
  s:done("c", 1120, "ok")
  T.eq("nothing before the next interval", s:due(1899), {})
  T.eq("a again after its interval", s:due(1900), { "a" })
  s:done("a", 1900, "ok")
  T.eq("b after its interval", s:due(1960), { "b" })
  T.eq("several due together", sorted(s:due(5000)), { "a", "b", "c" })
end

T.section("ok runs the next interval from the dispatch, not the answer")
do
  local s = Schedule.new({
    { name = "a", interval_s = 900, offset_s = 0 },
    { name = "b", interval_s = 900, offset_s = 60 },
  }, 0, { random = noJitter })
  for i = 0, 3 do
    local at = i * 900
    T.eq("a due at " .. at, s:due(at), { "a" })
    s:done("a", at + 45, "ok") -- a slow answer
    T.eq("b due at " .. (at + 60), s:due(at + 60), { "b" })
    s:done("b", at + 100, "ok")
  end
  T.eq("a keeps its cadence", s:nextAt("a"), 3600)
  T.eq("b keeps its stagger", s:nextAt("b"), 3660)
end

T.section("a job whose done never comes runs again after its interval")
do
  local s = Schedule.new({ { name = "a", interval_s = 900, offset_s = 0 } }, 0, { random = noJitter })
  T.eq("due", s:due(0), { "a" })
  T.eq("not due while running", s:due(899), {})
  T.eq("due again after the interval", s:due(900), { "a" })
end

T.section("retry doubles up to 2h")
do
  local s = Schedule.new({ { name = "a", interval_s = 900, offset_s = 0 } }, 0, { random = noJitter })
  local t = 0
  local waits = {}
  for _ = 1, 5 do
    T.eq("due at " .. t, s:due(t), { "a" })
    s:done("a", t, "retry")
    local nextAt = s:nextAt("a")
    waits[#waits + 1] = nextAt - t
    t = nextAt
  end
  T.eq("1800, 3600, 7200, then capped", waits, { 1800, 3600, 7200, 7200, 7200 })
  T.eq("not due a second early", s:due(t - 1), {})
  s:due(t)
  s:done("a", t, "ok")
  T.eq("ok returns to the interval", s:nextAt("a") - t, 900)
  s:done("a", t, "retry")
  T.eq("and restarts the doubling", s:nextAt("a") - t, 1800)
end

T.section("retry uses retry_s as the base when given")
do
  local s = Schedule.new({ { name = "d", interval_s = 21600, offset_s = 0, retry_s = 150 } }, 0, { random = noJitter })
  s:done("d", 0, "retry")
  T.eq("first wait 300", s:nextAt("d"), 300)
  s:done("d", 300, "retry")
  T.eq("second wait 600", s:nextAt("d"), 900)
  s:done("d", 900, "ok")
  T.eq("ok waits the interval", s:nextAt("d"), 900 + 21600)
end

T.section("retry adds jitter")
do
  local asked
  local s = Schedule.new({ { name = "a", interval_s = 900, offset_s = 0 } }, 0, {
    random = function(lo, hi)
      asked = { lo, hi }
      return 42
    end,
  })
  s:done("a", 0, "retry")
  T.eq("random(0, 60)", asked, { 0, 60 })
  T.eq("added to the wait", s:nextAt("a"), 1842)
end

T.section("default jitter stays within 0..60")
do
  local s = Schedule.new({ { name = "a", interval_s = 900, offset_s = 0 } }, 0)
  s:done("a", 0, "retry")
  local wait = s:nextAt("a")
  T.truthy("within range", wait >= 1800 and wait <= 1860, wait)
end

T.section("auth stops all")
do
  local s = Schedule.new({
    { name = "a", interval_s = 900, offset_s = 0 },
    { name = "b", interval_s = 900, offset_s = 0 },
  }, 0, { random = noJitter })
  s:due(0)
  s:done("a", 0, "auth")
  T.eq("nothing due ever", s:due(10 ^ 9), {})
  s:done("b", 5, "ok")
  T.eq("a later ok does not restart a stopped job", s:due(10 ^ 9), {})
  s:trigger("a", 10)
  T.eq("trigger does not restart it either", s:due(10 ^ 9), {})
  s:resetAll(100)
  T.eq("resetAll restarts every job at its offset", sorted(s:due(100)), { "a", "b" })
end

T.section("stopAll and resetAll")
do
  local s = Schedule.new({
    { name = "a", interval_s = 900, offset_s = 0 },
    { name = "b", interval_s = 900, offset_s = 60 },
  }, 0, { random = noJitter })
  s:stopAll()
  T.eq("stopped", s:due(10 ^ 9), {})
  s:resetAll(500)
  T.eq("a at the reset time", s:due(500), { "a" })
  T.eq("b at its offset from the reset", s:due(559), {})
  T.eq("b", s:due(560), { "b" })
  s:done("a", 500, "retry")
  s:done("a", 2300, "retry")
  s:resetAll(3000)
  s:done("a", 3000, "retry")
  T.eq("reset clears the doubling", s:nextAt("a") - 3000, 1800)
end

T.section("rate uses retry-after")
do
  local s = Schedule.new({ { name = "a", interval_s = 900, offset_s = 0 } }, 0, { random = noJitter })
  s:done("a", 0, "rate", 600)
  T.eq("waits Retry-After", s:nextAt("a"), 600)
  s:done("a", 600, "rate")
  T.eq("else 30 min", s:nextAt("a"), 600 + 1800)
  s:done("a", 2400, "rate", "junk")
  T.eq("a junk Retry-After is 30 min", s:nextAt("a"), 2400 + 1800)
  s:done("a", 4200, "rate", 0)
  T.eq("a zero Retry-After waits at least a minute", s:nextAt("a"), 4260)
end

T.section("trigger brings a healthy job forward but not one backing off")
do
  local s = Schedule.new({
    { name = "a", interval_s = 1800, offset_s = 0 },
    { name = "b", interval_s = 1800, offset_s = 0 },
  }, 0, { random = noJitter })
  s:due(0)
  s:done("a", 0, "ok")
  s:done("b", 0, "retry")
  s:trigger("a", 100)
  s:trigger("b", 100)
  T.eq("a runs now; b keeps its backoff", s:due(100), { "a" })
  T.eq("b at its backoff time", s:nextAt("b"), 3600)
end

T.section("unknown names are ignored")
do
  local s = Schedule.new({ { name = "a", interval_s = 900, offset_s = 0 } }, 0, { random = noJitter })
  s:done("nope", 0, "auth")
  s:trigger("nope", 0)
  T.eq("a still due", s:due(0), { "a" })
  T.eq("nextAt of an unknown job", s:nextAt("nope"), nil)
end

T.section("a job with next_at runs at its offset, then at the times next_at gives")
do
  -- Daily at 1000 past each 10000 s "day", for the test.
  local function nextDay(t)
    return (math.floor(t / 10000) + 1) * 10000 + 1000
  end
  local s = Schedule.new(
    { { name = "d", next_at = nextDay, offset_s = 120, retry_s = 450 } },
    2500,
    { random = noJitter }
  )
  T.eq("not before its offset", s:due(2619), {})
  T.eq("at its offset (startup)", s:due(2620), { "d" })
  T.eq("not handed out again while it runs", s:due(2621), {})
  T.eq("pushed to the next time while it runs", s:nextAt("d"), 11000)
  s:done("d", 2700, "ok")
  T.eq("ok: the next time after the dispatch", s:nextAt("d"), 11000)
  T.eq("due then", s:due(11000), { "d" })
  s:done("d", 11030, "retry")
  T.eq("retry backs off from retry_s", s:nextAt("d"), 11030 + 900)
  T.eq("due at the retry", s:due(11930), { "d" })
  s:done("d", 11940, "ok")
  T.eq("ok after a retry: the next time after it", s:nextAt("d"), 21000)
  s:trigger("d", 15000)
  T.eq("trigger brings it forward", s:due(15000), { "d" })
  s:done("d", 15010, "ok")
  T.eq("and it goes back to the next time", s:nextAt("d"), 21000)
  s:resetAll(30500)
  T.eq("resetAll runs it at its offset", s:nextAt("d"), 30620)
end

T.finish()
