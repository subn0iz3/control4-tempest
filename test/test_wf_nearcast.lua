-- Tests for src/weatherflow/nearcast.lua (NearCast rain totals per Tempest).
--   ./test/run_test.sh test_wf_nearcast.lua

local T = require("testlib")
require("c4_shim")
require("c4_json")()
local fixture = require("wf_fixture")
local Cloud = require("weatherflow.cloud")
local NearCast = require("weatherflow.nearcast")

local function utcDate(epoch)
  return os.date("!%Y-%m-%d", epoch)
end
local function near(a, b)
  return math.abs(a - b) < 1e-6
end

local text = fixture("cloud/obs_device")
local rows = assert(Cloud.parseNearcastRows(text))
local batchEnd = rows[#rows].epoch

T.section("fixture rows sum into today and last 24h")
do
  local nc = NearCast.new(nil, { dateOf = utcDate })
  nc:addRows(rows, batchEnd)
  local v = nc:values()
  T.eq("20 rows", #rows, 20)
  T.check("today", near(v.TODAY, 3.602706), v.TODAY)
  T.check("last 24h", near(v.LAST_24H, 3.602706), v.LAST_24H)
  T.check("yesterday empty", near(v.YESTERDAY, 0), v.YESTERDAY)
end

T.section("overlapping batches do not double count")
do
  local nc = NearCast.new(nil, { dateOf = utcDate })
  nc:addRows(rows, batchEnd)
  nc:addRows(rows, batchEnd + 300)
  T.check("still 3.602706", near(nc:values().LAST_24H, 3.602706), nc:values().LAST_24H)
end

T.section("empty batch keeps totals but advances")
do
  local nc = NearCast.new(nil, { dateOf = utcDate })
  nc:addRows(rows, batchEnd)
  nc:addRows({}, batchEnd + 2 * 3600)
  local v = nc:values()
  T.check("last hour decayed", near(v.LAST_HOUR, 0), v.LAST_HOUR)
  T.check("24h kept", near(v.LAST_24H, 3.602706), v.LAST_24H)
  nc:addRows({}, batchEnd + 25 * 3600)
  T.check("24h decayed", near(nc:values().LAST_24H, 0), nc:values().LAST_24H)
end

T.section("48h batch fills yesterday")
do
  local midnight = 1700006400 -- 2023-11-15 00:00 UTC
  local end48 = midnight + 12 * 3600
  local batch = {
    { epoch = midnight - 18 * 3600, mm = 1.0 }, -- yesterday, 30 h before end
    { epoch = midnight - 13 * 3600, mm = 2.0 }, -- yesterday, 25 h before end
    { epoch = midnight + 3600, mm = 0.5 }, -- today
  }
  T.check("oldest row more than 24h before end", batch[1].epoch < end48 - 24 * 3600)
  local nc = NearCast.new(nil, { dateOf = utcDate })
  nc:addRows(batch, end48)
  local v = nc:values()
  T.check("yesterday", near(v.YESTERDAY, 3.0), v.YESTERDAY)
  T.check("today", near(v.TODAY, 0.5), v.TODAY)
  T.check("last 24h", near(v.LAST_24H, 0.5), v.LAST_24H)
  -- same rows newest-first still fill yesterday
  local rev = NearCast.new(nil, { dateOf = utcDate })
  rev:addRows({ batch[3], batch[2], batch[1] }, end48)
  T.check("newest-first order", near(rev:values().YESTERDAY, 3.0), rev:values().YESTERDAY)
end

T.section("48h replace fills yesterday even when state already has recent data")
do
  local midnight = 1700006400
  local end48 = midnight + 12 * 3600
  local nc = NearCast.new(nil, { dateOf = utcDate })
  nc:addRows({ { epoch = end48 - 600, mm = 0.25 } }, end48)
  local batch = {
    { epoch = midnight - 18 * 3600, mm = 1.0 },
    { epoch = midnight - 13 * 3600, mm = 2.0 },
    { epoch = end48 - 600, mm = 0.25 },
  }
  nc:replaceRows(batch, end48)
  local v = nc:values()
  T.check("yesterday", near(v.YESTERDAY, 3.0), v.YESTERDAY)
  T.check("today", near(v.TODAY, 0.25), v.TODAY)
  T.check("no double count", near(v.LAST_24H, 0.25), v.LAST_24H)
end

T.section("replace drops values no longer in the batch")
do
  local t = batchEnd - 1200
  local nc = NearCast.new(nil, { dateOf = utcDate })
  nc:addRows({ { epoch = t, mm = 1.0 }, { epoch = t + 300, mm = 0.5 } }, batchEnd)
  nc:replaceRows({ { epoch = t, mm = 0 }, { epoch = t + 300, mm = 0.5 } }, batchEnd)
  T.check("revision to 0 gone", near(nc:values().LAST_24H, 0.5), nc:values().LAST_24H)
  nc:replaceRows({}, batchEnd)
  T.check("empty replace clears", near(nc:values().LAST_24H, 0), nc:values().LAST_24H)
end

T.section("addRows after replaceRows keeps yesterday")
do
  local midnight = 1700006400
  local end48 = midnight + 12 * 3600
  local nc = NearCast.new(nil, { dateOf = utcDate })
  nc:replaceRows({ { epoch = midnight - 18 * 3600, mm = 1.0 }, { epoch = midnight + 3600, mm = 0.5 } }, end48)
  nc:addRows({ { epoch = end48 + 300, mm = 0.1 } }, end48 + 7200)
  local v = nc:values()
  T.check("yesterday kept", near(v.YESTERDAY, 1.0), v.YESTERDAY)
  T.check("today", near(v.TODAY, 0.6), v.TODAY)
end

T.section("a replace that fails keeps the previous state")
do
  local nc = NearCast.new(nil, { dateOf = utcDate })
  nc:addRows(rows, batchEnd)
  local before = nc:values()
  -- A row with no epoch can't be sorted, so the replace raises part way through.
  local ok = pcall(nc.replaceRows, nc, { { epoch = batchEnd, mm = 9 }, { mm = 9 } }, batchEnd)
  T.falsy("the replace raised", ok)
  local after = nc:values()
  for _, k in ipairs({ "LAST_HOUR", "TODAY", "LAST_24H", "YESTERDAY" }) do
    T.check(k .. " unchanged", near(after[k], before[k]), tostring(after[k]) .. " vs " .. tostring(before[k]))
  end
end

T.section("state round-trips")
do
  local nc = NearCast.new(nil, { dateOf = utcDate })
  nc:addRows(rows, batchEnd)
  local copy = NearCast.new(nc:state(), { dateOf = utcDate })
  local a, b = nc:values(), copy:values()
  for _, k in ipairs({ "LAST_HOUR", "TODAY", "LAST_24H", "YESTERDAY" }) do
    T.check(k, near(a[k], b[k]), tostring(a[k]) .. " vs " .. tostring(b[k]))
  end
  T.eq("state keys", type(nc:state().rain), "table")
end

T.section("a 48 h replace and a merge of 2880 minutes are fast")
do
  local batch = {}
  local end48 = 1700006400 + 12 * 3600
  for i = 0, 2879 do
    batch[#batch + 1] = { epoch = end48 - i * 60, mm = (i % 5 == 0) and 0.05 or 0 }
  end
  local nc = NearCast.new(nil, { dateOf = utcDate })
  local started = os.clock()
  nc:replaceRows(batch, end48)
  local took = os.clock() - started
  T.check("replace in well under 50 ms", took < 0.05, took)
  started = os.clock()
  nc:addRows(batch, end48 + 60)
  took = os.clock() - started
  T.check("merge in well under 50 ms", took < 0.05, took)
  T.check("yesterday filled", nc:values().YESTERDAY > 0, nc:values().YESTERDAY)
end

T.finish()
