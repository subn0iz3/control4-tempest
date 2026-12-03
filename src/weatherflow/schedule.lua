--- The bridge's cloud job schedule: when each job is next due, with backoff. Pure Lua; times in epoch seconds.
-- A job handed out by due() is pushed one interval ahead at once, so it is not handed out again while it runs,
-- and a job whose done() never comes still runs again. done() then sets the real next time from the outcome:
--   ok    the interval, from when due() handed the job out, so a slow answer doesn't shift the cadence; a job with
--         next_at instead runs at next_at(that time), e.g. once a day just after local midnight;
--   retry double the retry base (retry_s, else the interval) per failure in a row, up to 2 h, plus jitter;
--   rate  Retry-After when given (at least a minute), else 30 min;
--   auth  every job stops until resetAll().
local Schedule = {}
Schedule.__index = Schedule

local MAX_BACKOFF_S = 7200
local RATE_DEFAULT_S = 1800
local RATE_MIN_S = 60
local JITTER_MAX_S = 60

--- When a job runs next after a good run (or a dispatch) at `t`.
local function following(job, t)
  if job.nextAfter then
    return job.nextAfter(t)
  end
  return t + job.interval
end

---@param jobs { name: string, interval_s?: number, next_at?: fun(t: number): number, offset_s: number, retry_s?: number }[]
---@param now number
---@param opts? { random?: fun(lo: integer, hi: integer): number }
function Schedule.new(jobs, now, opts)
  local self = setmetatable({}, Schedule)
  self._random = (opts and opts.random) or math.random
  self._order = {}
  self._jobs = {}
  for _, j in ipairs(jobs) do
    local job = {
      name = j.name,
      interval = j.interval_s,
      nextAfter = j.next_at,
      offset = j.offset_s or 0,
      retry = j.retry_s or j.interval_s,
    }
    self._order[#self._order + 1] = job
    self._jobs[j.name] = job
  end
  self:resetAll(now)
  return self
end

--- The names of the jobs due at `now`, in table order. Each is pushed one interval (or to next_at) ahead until its
--- done().
---@return string[]
function Schedule:due(now)
  local out = {}
  for _, job in ipairs(self._order) do
    if not job.stopped and job.nextAt <= now then
      job.dispatchedAt = now
      job.nextAt = following(job, now)
      out[#out + 1] = job.name
    end
  end
  return out
end

--- Records how a job's run ended and sets when it runs next. A stopped job stays stopped.
---@param outcome "ok"|"retry"|"rate"|"auth"
---@param retryAfter_s? number|string Retry-After, for "rate".
function Schedule:done(name, now, outcome, retryAfter_s)
  local job = self._jobs[name]
  if not job or job.stopped then
    return
  end
  if outcome == "auth" then
    self:stopAll()
  elseif outcome == "rate" then
    local wait = tonumber(retryAfter_s) or RATE_DEFAULT_S
    job.backingOff = true
    job.nextAt = now + math.max(RATE_MIN_S, wait)
  elseif outcome == "retry" then
    job.failures = job.failures + 1
    job.backingOff = true
    local wait = math.min(job.retry * 2 ^ job.failures, MAX_BACKOFF_S)
    job.nextAt = now + wait + self._random(0, JITTER_MAX_S)
  else
    job.failures = 0
    job.backingOff = false
    job.nextAt = following(job, job.dispatchedAt or now)
  end
end

--- Brings a job forward to `now`, unless it is stopped or backing off.
function Schedule:trigger(name, now)
  local job = self._jobs[name]
  if job and not job.stopped and not job.backingOff and job.nextAt > now then
    job.nextAt = now
  end
end

--- When a job is next due, or nil for an unknown or stopped job.
function Schedule:nextAt(name)
  local job = self._jobs[name]
  if job and not job.stopped then
    return job.nextAt
  end
end

function Schedule:stopAll()
  for _, job in ipairs(self._order) do
    job.stopped = true
  end
end

--- Restarts every job at its offset from `now`, with no backoff.
function Schedule:resetAll(now)
  for _, job in ipairs(self._order) do
    job.stopped = false
    job.failures = 0
    job.backingOff = false
    job.dispatchedAt = nil
    job.nextAt = now + job.offset
  end
end

return Schedule
