--- NearCast rain totals for one Tempest, kept as rolling minute buckets (SI, mm).
-- Pure Lua. Wraps Totals; state() is plain data so it survives persist.
-- replaceRows is for the 48 h refresh (authoritative, replaces all state); addRows is for the
-- 6 h incremental polls (merges into the current state).
local Totals = require("weatherflow.totals")

local NearCast = {}
NearCast.__index = NearCast

--- Create, optionally restored from a previous state().
function NearCast.new(state, opts)
  local self = setmetatable({}, NearCast)
  self._opts = opts
  self._totals = Totals.new(state, opts)
  return self
end

--- Add one fetched batch of {epoch, mm} rows, then move "now" to `batchEnd` so an all-zero batch still decays
--- the windows. Totals takes the whole batch at once (any order, one prune), keeping rows up to 48 h before its
--- end so yesterday fills. Re-adding a minute overwrites, so overlap is safe.
function NearCast:addRows(rows, batchEnd)
  self._totals:addBatch(rows, batchEnd)
end

--- Replace all state with one authoritative (48 h) batch, so minutes revised upstream don't linger.
--- Built aside and swapped in, so a batch that raises part way leaves the previous state intact.
function NearCast:replaceRows(rows, batchEnd)
  local fresh = Totals.new(nil, self._opts)
  fresh:addBatch(rows, batchEnd)
  self._totals = fresh
end

--- Rain in mm: LAST_HOUR, TODAY, LAST_24H, YESTERDAY.
function NearCast:values()
  local t = self._totals
  return {
    LAST_HOUR = t:rainLastHour(),
    TODAY = t:rainToday(),
    LAST_24H = t:rainWindow(24 * 3600),
    YESTERDAY = t:rainYesterday(),
  }
end

function NearCast:state()
  return self._totals:state()
end

return NearCast
