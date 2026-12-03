--#ifndef DRIVERCENTRAL
DRIVER_GITHUB_REPO = "subn0iz3/control4-tempest"
--#endif

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local Json = require("weatherflow.json")
local persist = require("lib.persist")
local bindings = require("lib.bindings")
local values = require("lib.values")
local companions = require("lib.companions")
--#ifndef DRIVERCENTRAL
local driverFilenames = require("lib.driver-filenames")
local githubUpdater = require("lib.github-updater")
--#endif
local updateSettings = require("lib.update-settings")
local Listener = require("weatherflow.listener")
local Packet = require("weatherflow.packet")
local Router = require("weatherflow.router")
local Link = require("weatherflow.link")
local View = require("weatherflow.bridge_view")
local Fetch = require("weatherflow.fetch")
local Cloud = require("weatherflow.cloud")
local Forecast = require("weatherflow.forecast")
local NearCast = require("weatherflow.nearcast")
local Schedule = require("weatherflow.schedule")

--- The fixed pool of station bindings declared in driver.xml.
local POOL_FIRST, POOL_LAST = 1001, 1016
local STATION_FILE = "weatherflow_station.c4z"
local STATION_CONSUMER = 1
local REFRESH_TIMER = "WeatherFlowRefresh"
local REFRESH_MS = 30000
local YES_NO = { [true] = "Yes", [false] = "No" }

local CLOUD_TIMER = "WeatherFlowCloud"
local CLOUD_TICK_MS = 60000
--- The encrypted persist key that holds the WeatherFlow token. Nothing else ever holds it.
local TOKEN_KEY = "CloudToken"
--- What the Token property shows once the token is stored.
local TOKEN_MASK = string.rep("\226\128\162", 8)
--- Account Status from a token change until discovery answers.
local CONNECTING = "Connecting\226\128\166"
local NEARCAST_KEY = "NearCast"
local NEARCAST_WRITE_BEHIND_MS = 60000
--- NearCast totals older than this are sent as unavailable.
local NEARCAST_FRESH_S = 3600
local NEARCAST_KEYS = { "LAST_HOUR", "TODAY", "LAST_24H", "YESTERDAY", "UPDATED", "AVAILABLE" }

--- How long after local midnight the daily 48 h NearCast refresh runs.
local REFRESH_AFTER_MIDNIGHT_S = 5 * 60

--- Just after the first local midnight after `t`: os.time normalizes day + 1 across month and year ends.
local function afterMidnight(t)
  local d = os.date("*t", t)
  return os.time({ year = d.year, month = d.month, day = d.day + 1, hour = 0, min = 0, sec = 0 })
    + REFRESH_AFTER_MIDNIGHT_S
end

--- Every cloud job, staggered so none fire together. retry_s is the backoff base where the interval is too long.
--- The 48 h refresh runs at startup and then once a day just after local midnight, so yesterday is complete; the
--- 15 min poll looks back 6 h, which covers NearCast's later revisions of recent minutes.
local JOBS = {
  { name = "discovery", interval_s = 6 * 3600, offset_s = 0, retry_s = 150 },
  { name = "forecast", interval_s = 30 * 60, offset_s = 60 },
  { name = "nearcast48", next_at = afterMidnight, offset_s = 120, retry_s = 450 },
  { name = "nearcast6", interval_s = 15 * 60, offset_s = 1080 },
}
local NEARCAST_WINDOW = { nearcast48 = 48 * 3600, nearcast6 = 6 * 3600 }

--- Worse outcomes rank higher; the worst of a job's fetches is the job's outcome.
local RANK = { ok = 0, retry = 1, rate = 2, auth = 3 }

--- Packet kinds a station driver consumes.
local ROUTED = { obs = true, wind = true, rain_start = true, strike = true, device_status = true }

local router = Router.new()
local knownTempests = ""
--- The hubs heard so far, as one string, to notice a new one.
local knownHubs = ""
--- The unsupported devices already warned about.
local warned = {}
--- Why the listener could not start, or nil while it runs.
local listenerError = nil

local function now()
  return math.floor(C4:GetTime() / 1000)
end

--- @param binding integer
--- @return boolean
local function isBound(binding)
  return next(C4:GetBoundConsumerDevices(C4:GetDeviceID(), binding) or {}) ~= nil
end

--- @return integer[]
local function boundPool()
  local out = {}
  for b = POOL_FIRST, POOL_LAST do
    if isBound(b) then
      out[#out + 1] = b
    end
  end
  return out
end

local function updateStatus()
  if listenerError then
    UpdateProperty("Driver Status", "Error: " .. listenerError)
    return
  end
  local count = #router:tempests()
  UpdateProperty("Driver Status", string.format("Listening (%d %s)", count, count == 1 and "station" or "stations"))
end

--- Sends the heard Tempest serials to a station. Nothing is sent before any is heard, so a station's
--- list is not emptied right after a restart.
local function sendDevices(binding)
  local tempests = router:tempests()
  if #tempests == 0 then
    return
  end
  SendToProxy(binding, Link.DEVICES, { SERIALS = table.concat(tempests, ",") })
end

--- Handles one UDP datagram (defined below).
local onDatagram

--- Starts the listener, recording why it failed in listenerError.
local function startListener()
  local ok, err = Listener.start(onDatagram)
  if ok then
    if listenerError then
      log:info("Listener started")
    end
    listenerError = nil
    return
  end
  local first = listenerError == nil
  listenerError = tostring(err)
  if first then
    log:error("Listener failed to start: %s; retrying every %d s", listenerError, REFRESH_MS / 1000)
  else
    log:debug("Listener still failing to start: %s", listenerError)
  end
end

--- Writes a read-only detail only when it changed.
local function setDetail(name, value)
  if Properties[name] ~= value then
    UpdateProperty(name, value)
  end
end

--- Refreshes the details of the one hub shown.
--- @param hubs table[] Sorted.
local function showHub(hubs)
  local hub = View.shownHub(hubs) or {}
  setDetail("Hub Serial", View.orDash(hub.serial))
  setDetail("Hub Status", hub.serial and (hub.online and "Online" or "Offline") or "-")
  setDetail("Hub IP", View.orDash(hub.ip))
  setDetail("Hub Firmware", View.orDash(hub.firmware))
  setDetail("Hub RSSI", View.rssi(hub.rssi))
  setDetail("Hub Uptime", View.uptime(hub.uptime))
  setDetail("Hub Last Reset", View.resetFlags(hub.resetFlags))
end

local function refresh()
  local hubs = router:hubList(now())
  local anyOnline = false
  for _, hub in ipairs(hubs) do
    anyOnline = anyOnline or hub.online
  end
  showHub(hubs)
  values:update("Hub Online", anyOnline, "BOOL", nil, YES_NO)
  values:update("Hub Count", #hubs, "NUMBER")
  values:update("Station Count", #router:tempests(), "NUMBER")
  updateStatus()
end

--- The refresh timer: retries a listener that failed to start, then refreshes.
local function refreshTick()
  if listenerError then
    startListener()
  end
  refresh()
end

--- Handles one UDP datagram: decodes it, records what was heard, and routes Tempest packets to their station,
--- each with the IPv4 address the hub sent from. The source port is ephemeral and not kept.
--- @param text string
--- @param addr string|nil
onDatagram = function(text, addr)
  local ok, msgs, err = pcall(Packet.decode, text)
  if not ok or msgs == nil then
    log:debug("Dropping malformed packet: %s", tostring(ok and err or msgs))
    return
  end
  local t = now()
  for _, msg in ipairs(msgs) do
    router:heard(msg, t, addr)
    if msg.kind == "unsupported" and msg.serial and not warned[msg.serial] then
      warned[msg.serial] = true
      log:warn("%s is %s, which this driver doesn't support", msg.serial, View.unsupportedName(msg.type))
    end
  end
  local hubs = router:hubList(t)
  local serials = {}
  for _, hub in ipairs(hubs) do
    serials[#serials + 1] = hub.serial
  end
  serials = table.concat(serials, ",")
  if serials ~= knownHubs then
    knownHubs = serials
    showHub(hubs)
  end
  local tempests = table.concat(router:tempests(), ",")
  if tempests ~= knownTempests then
    knownTempests = tempests
    for _, b in ipairs(boundPool()) do
      sendDevices(b)
    end
    updateStatus()
  end
  for _, msg in ipairs(msgs) do
    if ROUTED[msg.kind] then
      local b = router:targetFor(msg.serial)
      if b then
        msg.hubIp = addr
        SendToProxy(b, Link.PACKET, Link.encodePacket(msg), "COMMAND", true)
      end
    end
  end
end

--------------------------------------------------------------------------------------------------------------------
-- WeatherFlow cloud: discovery, forecast and NearCast jobs. The token lives only in `cloud.token` and the encrypted
-- persist key; it goes into the requests' Authorization header, which is never logged, and nowhere else.
--------------------------------------------------------------------------------------------------------------------

local cloud = {
  token = nil,
  --- Bumped on every token change, so an answer to a request made with the old token is dropped.
  gen = 0,
  sched = nil,
  --- serial -> { stationId, deviceId }, from the last good discovery.
  map = nil,
  stationCount = 0,
  --- Each job's last outcome; the worst one is the account's state.
  outcomes = {},
  --- stationId -> { fc (SI), updated, system: the units it was fetched in }
  forecasts = {},
  --- serial -> { nc, updated }
  nearcasts = {},
  --- binding -> the STATUS it was last sent.
  statusSent = {},
  --- Set by a restart: the first good discovery then sends the restored NearCast totals to registered stations.
  resendOnDiscovery = false,
  --- The controller's local date and hour at the last tick ("YYYY-MM-DD HH"), to notice a new local hour.
  hour = nil,
}

local function localDate(epoch)
  return os.date("%Y-%m-%d", epoch)
end

--- `text` with every plain occurrence of `secret` masked.
local function maskPlain(text, secret)
  if type(secret) ~= "string" or secret == "" then
    return text
  end
  local out, i = {}, 1
  while true do
    local first, last = text:find(secret, i, true)
    if not first then
      break
    end
    out[#out + 1] = text:sub(i, first - 1) .. "***"
    i = last + 1
  end
  out[#out + 1] = text:sub(i)
  return table.concat(out)
end

--- Error text as a log may show it: any token= value, the current token and `typed` (a Token property value) are
--- masked.
local function redactToken(text, typed)
  text = tostring(text):gsub("token=[^&%s]*", "token=***")
  text = maskPlain(text, cloud.token)
  if type(typed) == "string" then
    text = maskPlain(text, typed)
    text = maskPlain(text, typed:match("^%s*(.-)%s*$"))
  end
  return text
end

--- The worst outcome of the jobs' last runs, or nil before any ran.
local function cloudState()
  local worst
  for _, outcome in pairs(cloud.outcomes) do
    if worst == nil or RANK[outcome] > RANK[worst] then
      worst = outcome
    end
  end
  return worst
end

--- @return string|nil
local function accountStatus()
  if not cloud.token then
    return "Not configured"
  end
  local state = cloudState()
  if state == "auth" then
    return "Token rejected"
  elseif state == "rate" then
    return "Rate limited, retrying"
  elseif state == "retry" then
    return "Offline, retrying"
  elseif cloud.map then
    local n = cloud.stationCount
    return string.format("Connected (%d %s)", n, n == 1 and "station" or "stations")
  end
  return CONNECTING
end

local function showAccount()
  local status = accountStatus()
  if status and Properties["Account Status"] ~= status then
    log:info("WeatherFlow account: %s", status)
    UpdateProperty("Account Status", status)
  end
end

--- The STATUS a station is sent, or nil while the first discovery is running. While a job is failing, a Tempest in
--- the account hears the same text as Account Status rather than "ok".
local function stationStatus(serial)
  if not cloud.token then
    return "not configured"
  end
  local state = cloudState()
  if state == "auth" then
    return "Token rejected"
  end
  if cloud.map and not cloud.map[serial] then
    return "not in account"
  end
  if state == "retry" or state == "rate" then
    return accountStatus()
  end
  if cloud.map then
    return "ok"
  end
end

local function sendStatus(binding, serial, force)
  local status = stationStatus(serial)
  if status == nil or (not force and cloud.statusSent[binding] == status) then
    return
  end
  cloud.statusSent[binding] = status
  SendToProxy(binding, Link.CLOUD_STATUS, { STATUS = status, V = Link.VERSION }, "COMMAND", true)
end

local function sendStatuses(force)
  for _, serial in ipairs(router:serials()) do
    sendStatus(router:targetFor(serial), serial, force)
  end
end

--- Flat string params with every key in `keys` present ("" for a missing value), plus V.
local function flat(values, keys)
  local out = Link.encodeFlat(values)
  for _, k in ipairs(keys) do
    if out[k] == nil then
      out[k] = ""
    end
  end
  out.V = Link.VERSION
  return out
end

local SLOT_KEYS = {}
for _, slot in ipairs(Forecast.SLOTS) do
  SLOT_KEYS[#SLOT_KEYS + 1] = slot.key
end

local function sendForecastFull(serial, t)
  local info = cloud.map and cloud.map[serial]
  local entry = info and cloud.forecasts[info.stationId]
  local binding = router:targetFor(serial)
  if not entry or not binding or not router:wantsFull(serial) then
    return
  end
  local full = Cloud.fullForecast(entry.fc, t)
  full.updated = entry.updated
  SendToProxy(binding, Link.FORECAST_FULL, { JSON = Json.encode(full), V = Link.VERSION }, "COMMAND", true)
end

local function sendForecast(serial, t)
  local info = cloud.map and cloud.map[serial]
  local entry = info and cloud.forecasts[info.stationId]
  local binding = router:targetFor(serial)
  if not entry or not binding then
    return
  end
  local values = Forecast.compute(entry.fc, t, localDate)
  values.UPDATED = entry.updated
  SendToProxy(binding, Link.FORECAST, flat(values, SLOT_KEYS), "COMMAND", true)
  sendForecastFull(serial, t)
end

--- Only to a Tempest the account is known to have: a restored total may belong to another account.
local function sendNearcast(serial, t)
  if not (cloud.map and cloud.map[serial]) then
    return
  end
  local entry = cloud.nearcasts[serial]
  local binding = router:targetFor(serial)
  if not entry or not binding then
    return
  end
  local values = entry.nc:values()
  values.UPDATED = entry.updated
  values.AVAILABLE = (t - entry.updated <= NEARCAST_FRESH_S) and 1 or 0
  SendToProxy(binding, Link.NEARCAST, flat(values, NEARCAST_KEYS), "COMMAND", true)
end

local function saveNearcasts()
  local out = {}
  for serial, entry in pairs(cloud.nearcasts) do
    out[serial] = { state = entry.nc:state(), updated = entry.updated }
  end
  persist:set(NEARCAST_KEY, next(out) and out or nil)
end

local function restoreNearcasts()
  cloud.nearcasts = {}
  local saved = persist:get(NEARCAST_KEY)
  if type(saved) ~= "table" then
    return
  end
  for serial, entry in pairs(saved) do
    if type(entry) == "table" and type(entry.state) == "table" and tonumber(entry.updated) then
      cloud.nearcasts[serial] = { nc = NearCast.new(entry.state), updated = tonumber(entry.updated) }
    end
  end
end

--- The registered Tempests the account knows, as { serial, stationId, deviceId }.
local function wantedTempests()
  local out = {}
  for _, serial in ipairs(router:serials()) do
    local info = cloud.map and cloud.map[serial]
    if info then
      out[#out + 1] = { serial = serial, stationId = info.stationId, deviceId = info.deviceId }
    end
  end
  return out
end

--- The station ids with a registered Tempest, each once.
local function wantedStations()
  local seen, out = {}, {}
  for _, tempest in ipairs(wantedTempests()) do
    if tempest.stationId ~= nil and not seen[tempest.stationId] then
      seen[tempest.stationId] = true
      out[#out + 1] = tempest.stationId
    end
  end
  return out
end

--- The units to fetch a station's forecast in: those its first registered Tempest's station driver shows.
local function forecastSystem(stationId)
  for _, tempest in ipairs(wantedTempests()) do
    if tempest.stationId == stationId then
      return router:unitsFor(tempest.serial) == "Imperial" and "Imperial" or "Metric"
    end
  end
  return "Metric"
end

--- Brings the data jobs forward when a registered Tempest has no data yet, or its forecast is in other units.
local function triggerMissing(t)
  for _, tempest in ipairs(wantedTempests()) do
    local entry = tempest.stationId ~= nil and cloud.forecasts[tempest.stationId]
    if tempest.stationId ~= nil and (not entry or entry.system ~= forecastSystem(tempest.stationId)) then
      cloud.sched:trigger("forecast", t)
    end
    if tempest.deviceId ~= nil and not cloud.nearcasts[tempest.serial] then
      cloud.sched:trigger("nearcast48", t)
    end
  end
end

local function cloudUpdated(t)
  setDetail("Last Cloud Update", os.date("%Y-%m-%d %H:%M:%S", t))
end

local function header(headers, name)
  name = name:lower()
  for k, v in pairs(headers or {}) do
    if tostring(k):lower() == name then
      return v
    end
  end
end

--- One fetch per item, each with `headers`, which carry the token: never log them. `onBody(item, body)` takes a
--- 200's body and returns false when it doesn't parse. Calls `finished(outcome, retryAfter)` once every fetch has
--- answered, with the worst outcome.
local function fetchAll(items, urlOf, label, headers, onBody, finished)
  local pending, outcome, retryAfter = #items, "ok", nil
  if pending == 0 then
    return finished("ok")
  end
  for _, item in ipairs(items) do
    Fetch.get(urlOf(item), function(code, body, respHeaders)
      local result = Cloud.classify(code)
      if result == "ok" then
        local ok, parsed = pcall(onBody, item, body)
        if not ok then
          log:error("Handling the %s answer failed: %s", label, redactToken(parsed))
        end
        if not ok or not parsed then
          log:warn("The %s answer could not be read", label)
          result = "retry"
        end
      elseif result == "rate" then
        retryAfter = header(respHeaders, "Retry-After")
      end
      log:debug("Cloud %s: %s", label, result)
      if RANK[result] > RANK[outcome] then
        outcome = result
      end
      pending = pending - 1
      if pending == 0 then
        finished(outcome, retryAfter)
      end
    end, label, headers)
  end
end

--- Drops the forecasts and NearCast totals of stations and serials the account no longer has.
--- @param stationIds table<any, boolean> The account's station ids.
local function pruneOutsideAccount(stationIds)
  for stationId in pairs(cloud.forecasts) do
    if not stationIds[stationId] then
      cloud.forecasts[stationId] = nil
    end
  end
  local dropped = false
  for serial in pairs(cloud.nearcasts) do
    if not cloud.map[serial] then
      cloud.nearcasts[serial] = nil
      dropped = true
    end
  end
  if dropped then
    persist:defer(saveNearcasts)
  end
end

local RUN = {}

function RUN.discovery(_, gen, token, finished)
  fetchAll(
    { true },
    function()
      return Cloud.stationsUrl()
    end,
    "stations",
    Cloud.authHeaders(token),
    function(_, body)
      local map = Cloud.parseStations(body)
      if not map then
        return false
      end
      if gen == cloud.gen then
        local ids, count = {}, 0
        for _, info in pairs(map) do
          if info.stationId ~= nil and not ids[info.stationId] then
            ids[info.stationId] = true
            count = count + 1
          end
        end
        cloud.map, cloud.stationCount = map, count
        pruneOutsideAccount(ids)
        cloudUpdated(now())
      end
      return true
    end,
    finished
  )
end

function RUN.forecast(_, gen, token, finished)
  local items = {}
  for _, stationId in ipairs(wantedStations()) do
    items[#items + 1] = { stationId = stationId, system = forecastSystem(stationId) }
  end
  fetchAll(
    items,
    function(item)
      return Cloud.forecastUrl(item.stationId, item.system)
    end,
    "forecast",
    Cloud.authHeaders(token),
    function(item, body)
      local stationId = item.stationId
      local fc = Cloud.parseForecast(body, item.system)
      if not fc then
        return false
      end
      if gen == cloud.gen then
        local t = now()
        cloud.forecasts[stationId] = { fc = fc, updated = t, system = item.system }
        cloudUpdated(t)
        for _, tempest in ipairs(wantedTempests()) do
          if tempest.stationId == stationId then
            sendForecast(tempest.serial, t)
          end
        end
      end
      return true
    end,
    finished
  )
end

--- A NearCast job over the last `window` seconds. The 48 h refresh replaces a Tempest's totals, the 6 h poll merges
--- into them; either only once its fetch succeeded and parsed.
local function nearcastJob(window, replace)
  return function(t, gen, token, finished)
    local tempests = {}
    for _, tempest in ipairs(wantedTempests()) do
      if tempest.deviceId ~= nil then
        tempests[#tempests + 1] = tempest
      end
    end
    fetchAll(
      tempests,
      function(tempest)
        return Cloud.deviceObsUrl(tempest.deviceId, t - window, t)
      end,
      "device observations",
      Cloud.authHeaders(token),
      function(tempest, body)
        local rows = Cloud.parseNearcastRows(body)
        if not rows then
          return false
        end
        if #rows == 0 then
          -- No NearCast minutes (an offline Tempest, or none processed yet): nothing new, so the totals neither
          -- change nor decay, and UPDATED keeps its age so the station falls back to local rain after an hour.
          log:debug("No NearCast rows for %s", tempest.serial)
          return true
        end
        if gen == cloud.gen then
          local entry = cloud.nearcasts[tempest.serial] or { nc = NearCast.new(nil) }
          if replace then
            entry.nc:replaceRows(rows, t)
          else
            entry.nc:addRows(rows, t)
          end
          -- UPDATED is the newest minute NearCast has (never ahead of now, never moving back), not the fetch time:
          -- the poll's 6 h window still holds an offline Tempest's last rows, which must age.
          local newest = rows[1].epoch
          for _, row in ipairs(rows) do
            newest = math.max(newest, row.epoch)
          end
          local fetched = now()
          entry.updated = math.max(entry.updated or 0, math.min(fetched, newest))
          cloud.nearcasts[tempest.serial] = entry
          persist:defer(saveNearcasts)
          cloudUpdated(fetched)
          sendNearcast(tempest.serial, fetched)
        end
        return true
      end,
      finished
    )
  end
end

RUN.nearcast48 = nearcastJob(NEARCAST_WINDOW.nearcast48, true)
RUN.nearcast6 = nearcastJob(NEARCAST_WINDOW.nearcast6, false)

--- What runs when a job's fetches have all answered: schedules it, and shows what changed.
local function jobDone(name, gen)
  return function(outcome, retryAfter)
    if gen ~= cloud.gen then
      return
    end
    local t = now()
    cloud.sched:done(name, t, outcome, retryAfter)
    cloud.outcomes[name] = outcome
    if outcome == "auth" then
      log:warn("WeatherFlow rejected the token; cloud jobs stop until it changes")
    end
    showAccount()
    local discovered = name == "discovery" and outcome == "ok"
    sendStatuses(discovered)
    if discovered then
      -- The first discovery after a restart: stations that registered while it ran get the restored totals now.
      if cloud.resendOnDiscovery then
        cloud.resendOnDiscovery = false
        for _, serial in ipairs(router:serials()) do
          sendNearcast(serial, t)
        end
      end
      triggerMissing(t)
    end
  end
end

local function runDue(t)
  for _, name in ipairs(cloud.sched:due(t)) do
    local gen = cloud.gen
    local done = jobDone(name, gen)
    local ok, err = pcall(RUN[name], t, gen, cloud.token, done)
    if not ok then
      log:error("Cloud job %s failed: %s", name, redactToken(err))
      done("retry")
    end
  end
end

--- Starts over after a token change (or at init): forgets what the old token found, then runs discovery at once,
--- or stops every job when there is no token.
local function cloudRestart()
  cloud.gen = cloud.gen + 1
  cloud.map, cloud.stationCount, cloud.forecasts, cloud.outcomes = nil, 0, {}, {}
  if not cloud.token then
    cloud.sched:stopAll()
    showAccount()
    sendStatuses(true)
    return
  end
  local t = now()
  cloud.resendOnDiscovery = true
  cloud.sched:resetAll(t)
  showAccount()
  runDue(t)
end

local function resendForecasts(t)
  if not cloud.token then
    return
  end
  for _, serial in ipairs(router:serials()) do
    sendForecast(serial, t)
  end
end

--- The controller's local date and hour at `t`. Local, not UTC arithmetic, so a half-hour zone rolls at its own
--- midnight.
local function localHour(t)
  local d = os.date("*t", t)
  return string.format("%04d-%02d-%02d %02d", d.year, d.month, d.day, d.hour)
end

--- The cloud timer: at the top of each local hour the slots are recomputed from the stored forecasts, then due jobs
--- run.
local function cloudTick()
  local t = now()
  local hour = localHour(t)
  if cloud.hour ~= nil and hour ~= cloud.hour then
    resendForecasts(t)
  end
  cloud.hour = hour
  if cloud.token then
    runDue(t)
  end
end

--- A station registered on its serial's primary binding: it gets the cached status and data at once.
local function cloudRegistered(binding, serial)
  sendStatus(binding, serial, true)
  if not cloud.token then
    return
  end
  local t = now()
  sendForecast(serial, t)
  sendNearcast(serial, t)
  triggerMissing(t)
end

--- Takes a Token property value. Never logged: it is the token.
local function takeToken(value)
  value = tostring(value or ""):match("^%s*(.-)%s*$")
  if value == TOKEN_MASK then
    if gInitialized then
      return
    end
    local stored = persist:get(TOKEN_KEY, nil, true)
    cloud.token = type(stored) == "string" and stored ~= "" and stored or nil
    if not cloud.token then
      UpdateProperty("Token", "")
    end
    return
  end
  if value == "" then
    persist:set(TOKEN_KEY, nil, true)
    cloud.token = nil
  else
    persist:set(TOKEN_KEY, value, true)
    cloud.token = value
    UpdateProperty("Token", TOKEN_MASK)
  end
  if gInitialized then
    cloudRestart()
  end
end

--#ifndef DRIVERCENTRAL
--- This driver's items in the project, lowest device id first.
--- @return integer[]
local function bridgeIds()
  local ids = {}
  for id in pairs(C4:GetDevicesByC4iName(C4:GetDriverFileName()) or {}) do
    table.insert(ids, tointeger(id))
  end
  table.sort(ids)
  return ids
end

--- Update the repo's installed drivers from the latest GitHub release.
--- @param forceUpdate? boolean Update even if the drivers are up to date.
function UpdateDrivers(forceUpdate)
  log:trace("UpdateDrivers(%s)", forceUpdate)
  githubUpdater
    :updateAll(DRIVER_GITHUB_REPO, driverFilenames, Properties["Update Channel"] == "Prerelease", forceUpdate)
    :next(function(updatedDrivers)
      if not IsEmpty(updatedDrivers) then
        log:info("Updated driver(s): %s", table.concat(updatedDrivers, ","))
      else
        log:info("No driver updates available")
      end
    end, function(err)
      log:error("An error occurred updating drivers: %s", err)
    end)
end
--#endif

function OnDriverInit()
  C4:AllowExecute(true)
  gInitialized = false
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")
  bindings:restoreBindings()
  values:restoreValues()
end

function OnDriverDestroyed()
  log:trace("OnDriverDestroyed()")
  CancelTimer(REFRESH_TIMER)
  CancelTimer(CLOUD_TIMER)
  CancelTimer("UpdateCheck")
  cloud.gen = cloud.gen + 1
  Listener.stop()
  persist:flush()
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end

  persist:setWriteBehind(NEARCAST_KEY, NEARCAST_WRITE_BEHIND_MS)
  restoreNearcasts()
  cloud.sched = Schedule.new(JOBS, now())
  cloud.sched:stopAll()

  -- Fire OnPropertyChanged once per property to set initial globals; each handler runs in its own xpcall.
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true

  UpdateProperty("Listening Port", tostring(Listener.PORT))
  listenerError = nil
  startListener()
  -- Stations re-register on hello, so routing resumes after a bridge restart with no dealer action.
  for _, b in ipairs(boundPool()) do
    SendToProxy(b, Link.HELLO, {})
  end
  SetTimer(REFRESH_TIMER, REFRESH_MS, refreshTick, true)
  refresh()
  cloud.hour = localHour(now())
  SetTimer(CLOUD_TIMER, CLOUD_TICK_MS, cloudTick, true)
  cloudRestart()
  --#ifndef DRIVERCENTRAL
  SetTimer("UpdateCheck", 30 * ONE_MINUTE, function()
    -- Only the lowest-numbered bridge checks, worked out each time in case that item was removed.
    if Select(bridgeIds(), 1) == C4:GetDeviceID() and toboolean(Properties["Automatic Updates"]) then
      log:info("Checking for driver update (leader instance)")
      UpdateDrivers()
    end
  end, true)
  --#endif
end

RFP[Link.REGISTER] = function(idBinding, _, tParams)
  idBinding = tonumber(idBinding)
  -- RFP routes by command name, so the same command on the proxy binding (5001) lands here too.
  if not idBinding or idBinding < POOL_FIRST or idBinding > POOL_LAST then
    log:debug("Ignoring %s on binding %s", Link.REGISTER, tostring(idBinding))
    return
  end
  tParams = tParams or {}
  log:debug("Station on binding %s registered serial '%s'", idBinding, tostring(tParams.SERIAL))
  router:register(idBinding, tonumber(tParams.DEVICE_ID), tParams.SERIAL, tParams.UNITS, tParams.WANTS_FULL == "1")
  sendDevices(idBinding)
  for _, b in ipairs(boundPool()) do
    if router:isDuplicate(b) then
      SendToProxy(b, Link.DUPLICATE, {})
    end
  end
  local serial = tParams.SERIAL
  if serial and serial ~= "" and router:targetFor(serial) == idBinding then
    cloudRegistered(idBinding, serial)
  end
end

for b = POOL_FIRST, POOL_LAST do
  OBC[b] = function(idBinding, _, bIsBound)
    if not bIsBound then
      log:debug("Station binding %s unbound", idBinding)
      router:unregister(idBinding)
      cloud.statusSent[idBinding] = nil
    end
  end
end

-- The name the station driver's driver.xml gives a new device.
local STATION_DEFAULT_NAME = "WeatherFlow Station"

function EC.ADD_STATION_DRIVERS()
  local serials = router:unassigned()
  if #serials == 0 then
    log:info("Add Station Drivers: every discovered station already has a driver")
    return
  end
  local needs, serialOf, nextBinding = {}, {}, POOL_FIRST
  for _, serial in ipairs(serials) do
    while nextBinding <= POOL_LAST and isBound(nextBinding) do
      nextBinding = nextBinding + 1
    end
    if nextBinding > POOL_LAST then
      log:warn("Add Station Drivers: no free station binding for %s", serial)
    else
      needs[#needs + 1] = {
        binding = nextBinding,
        file = STATION_FILE,
        consumer = STATION_CONSUMER,
        class = Link.CLASS,
        name = "Tempest " .. serial,
      }
      serialOf[nextBinding] = serial
      nextBinding = nextBinding + 1
    end
  end
  if #needs == 0 then
    return
  end
  local wasFree = {}
  for _, need in ipairs(needs) do
    wasFree[need.binding] = not isBound(need.binding)
  end
  companions:setup(needs):next(function(result)
    for _, need in ipairs(needs) do
      if isBound(need.binding) then
        -- The controller can ignore the name given to C4:AddDevice, so a companion newly bound that still has the
        -- driver's default name is given the need's; one the user renamed keeps its name.
        local id = wasFree[need.binding] and next(C4:GetBoundConsumerDevices(C4:GetDeviceID(), need.binding))
        if id and C4:GetDeviceDisplayName(tonumber(id)) == STATION_DEFAULT_NAME then
          RenameDevice(tonumber(id), need.name)
        end
        SendToProxy(need.binding, Link.SET_SERIAL, { SERIAL = serialOf[need.binding] })
      end
    end
    log:info(
      "Add Station Drivers: %d kept, %d bound again, %d spares, %d added, %d failed",
      result.kept or 0,
      result.rebound or 0,
      result.spares or 0,
      result.added or 0,
      result.failed or 0
    )
  end, function(err)
    log:error("Add Station Drivers: %s", tostring(err))
  end)
end

function OPC.Automatic_Updates(propertyValue)
  log:trace("OPC.Automatic_Updates('%s')", propertyValue)
  if gInitialized then
    updateSettings:share("Automatic Updates", propertyValue)
  end
end

--#ifndef DRIVERCENTRAL
function OPC.Update_Channel(propertyValue)
  log:trace("OPC.Update_Channel('%s')", propertyValue)
  if gInitialized then
    updateSettings:share("Update Channel", propertyValue)
  end
end

function EC.Update_Drivers()
  log:trace("EC.Update_Drivers()")
  log:print("Updating drivers")
  UpdateDrivers(true)
end
--#endif

--- An update setting changed on another item.
function EC.SET_UPDATE_SETTING(params)
  log:trace("EC.SET_UPDATE_SETTING(%s)", params)
  updateSettings:take(params)
end

function OPC.Driver_Status(propertyValue)
  log:trace("OPC.Driver_Status('%s')", propertyValue)
  if not gInitialized then
    UpdateProperty("Driver Status", "Initializing", false)
    return
  end
end

function OPC.Driver_Version(propertyValue)
  log:trace("OPC.Driver_Version('%s')", propertyValue)
  C4:UpdateProperty("Driver Version", C4:GetDriverConfigInfo("version"))
end

function OPC.Log_Mode(propertyValue)
  log:trace("OPC.Log_Mode('%s')", propertyValue)
  log:setLogMode(propertyValue)
  CancelTimer("LogMode")
  if not log:isEnabled() then
    UpdateProperty("Log Level", "3 - Info", true)
    return
  end
  log:warn("Log mode '%s' will expire in 3 hours", propertyValue)
  SetTimer("LogMode", 3 * ONE_HOUR, function()
    log:warn("Setting log mode to 'Off' (timer expired)")
    UpdateProperty("Log Mode", "Off", true)
  end)
  OnPropertyChanged("Log Level")
end

-- The dispatcher prints a property's value at Trace, and this one's is the token.
OPC.suppressDebug["Token"] = true

--- Not logged: the value is the token. A raise would reach the dispatcher's error print, which shows the value.
function OPC.Token(propertyValue)
  local ok, err = pcall(takeToken, propertyValue)
  if not ok then
    log:error("Applying the Token failed: %s", redactToken(err, propertyValue))
  end
end

function OPC.Log_Level(propertyValue)
  log:trace("OPC.Log_Level('%s')", propertyValue)
  log:setLogLevel(propertyValue)
end
