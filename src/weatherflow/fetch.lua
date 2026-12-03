--- Native HTTP GET for the WeatherFlow cloud.
-- Uses the C4:url() transfer builder: on OS 4.x the plain C4:urlGet callback never
-- fires. Neither the URL nor the headers (which carry the token) are ever logged: a log
-- line names only the label the caller passes.
local log = require("lib.logging")

local Fetch = {}

local TIMEOUT_SECONDS = 30

--- Strips any token query value from text before it can reach a log.
local function redact(text)
  return (tostring(text):gsub("token=[^&%s]*", "token=***"))
end

---@param url string
---@param done fun(code: integer, body: string|nil, headers: table, err: string|nil)
---@param label? string Endpoint name for log lines.
---@param headers? table<string, string> Request headers; never logged.
function Fetch.get(url, done, label, headers)
  label = redact(label or "request")
  local finished = false
  -- err is only ever a fixed "error N" string: Director's own message can echo the URL.
  local function finish(code, body, headers, err)
    if finished then
      return
    end
    finished = true
    if err then
      log:debug("Fetch %s failed: %s", label, redact(err))
    else
      log:debug("Fetch %s answered %s", label, tostring(code))
    end
    local ok = pcall(done, code, body, headers, err)
    if not ok then
      log:error("Fetch %s: the result handler raised an error", label)
    end
  end

  local function onDone(_, responses, errCode)
    errCode = tonumber(errCode) or 0
    local r = type(responses) == "table" and responses[#responses] or nil
    local code = type(r) == "table" and tonumber(r.code) or 0
    -- The controller reports errCode 22 for every HTTP status >= 400 even though the
    -- response exists, so a response code wins over errCode.
    if code > 0 then
      return finish(code, r.body, type(r.headers) == "table" and r.headers or {})
    end
    finish(0, nil, {}, "error " .. errCode)
  end

  local ok = pcall(function()
    C4:url():SetOptions({ timeout = TIMEOUT_SECONDS }):OnDone(onDone):Get(url, headers or {})
  end)
  if not ok then
    finish(0, nil, {}, "request failed to start")
  end
end

return Fetch
