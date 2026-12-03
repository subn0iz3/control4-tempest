-- Tests for the native fetch wrapper.
--
-- Run from the driver root:
--   ./test/run_test.sh test_wf_fetch.lua

local T = require("testlib")

require("c4_shim")
require("c4_json")()
local Fetch = require("weatherflow.fetch")
local log = require("lib.logging")
log:setLogMode("Print")
log:setLogLevel("6 - Ultra")

local reply
local calls = {}
local function fakeUrl()
  local t = {}
  function t:SetOptions(o)
    self.options = o
    return self
  end
  function t:OnDone(fn)
    self.cb = fn
    return self
  end
  function t:Get(url, headers)
    if reply.raise then
      error("boom " .. url)
    end
    calls[#calls + 1] = { url = url, headers = headers, options = self.options }
    if reply.timeout then
      self.cb(self, {}, 28, reply.errMsg or "Error 28: Timeout was reached")
      if reply.twice then
        self.cb(self, {}, 28, "again")
      end
    else
      self.cb(
        self,
        { { code = reply.code, headers = reply.headers, body = reply.body } },
        reply.errCode or 0,
        reply.errMsg
      )
    end
    return self
  end
  return t
end
function C4:url()
  return fakeUrl()
end

local function run(label)
  local seen = {}
  Fetch.get("https://example.test/x?token=TESTTOKEN", function(code, body, headers, err)
    seen[#seen + 1] = { code, body, headers, err }
  end, label)
  return seen
end

T.section("success")
do
  reply = { code = 200, body = "hello", headers = { a = "b" } }
  local seen = run("stations")
  T.eq("done called once", #seen, 1)
  T.eq("code", seen[1][1], 200)
  T.eq("body", seen[1][2], "hello")
  T.eq("headers", seen[1][3], { a = "b" })
  T.eq("no err", seen[1][4], nil)
  T.eq("url passed on", calls[1].url, "https://example.test/x?token=TESTTOKEN")
  T.eq("30 s timeout", calls[1].options, { timeout = 30 })
end

T.section("headers are passed to Get and never logged")
do
  reply = { code = 200, body = "ok" }
  calls = {}
  local seen = {}
  local _, err, output = T.capture(function()
    Fetch.get("https://example.test/x", function(code)
      seen[#seen + 1] = code
    end, "stations", { Authorization = "Bearer TESTTOKEN" })
  end)
  T.truthy("ran", err == nil, err)
  T.eq("done called", seen, { 200 })
  T.eq("headers passed on", calls[1] and calls[1].headers, { Authorization = "Bearer TESTTOKEN" })
  T.truthy("something was logged", output ~= "")
  T.falsy("the header is not logged", output:find("TESTTOKEN", 1, true))
  calls = {}
  Fetch.get("https://example.test/x", function() end, "stations")
  T.eq("no headers is an empty table", calls[1] and calls[1].headers, {})
end

T.section("transport error")
do
  reply = { timeout = true }
  local seen = run("forecast")
  T.eq("done called once", #seen, 1)
  T.eq("code 0", seen[1][1], 0)
  T.eq("no body", seen[1][2], nil)
  T.eq("headers is a table", type(seen[1][3]), "table")
  T.eq("sanitized err passed", seen[1][4], "error 28")
end

T.section("HTTP 401")
do
  reply = { code = 401, body = "{}", headers = {} }
  local seen = run("stations")
  T.eq("done called once", #seen, 1)
  T.eq("code 401", seen[1][1], 401)
  T.eq("no err", seen[1][4], nil)
end

T.section("HTTP errors with errCode 22")
do
  local Cloud = require("weatherflow.cloud")
  reply = { code = 401, body = "", errCode = 22, errMsg = "Error 22: HTTP response code said error" }
  local seen = run("stations")
  T.eq("done called once", #seen, 1)
  T.eq("401 with errCode 22 reports code 401", seen[1][1], 401)
  T.eq("no err", seen[1][4], nil)
  T.eq("classified auth", Cloud.classify(seen[1][1]), "auth")
  reply = { code = 429, body = "", errCode = 22, errMsg = "Error 22" }
  seen = run("forecast")
  T.eq("429 with errCode 22 reports 429", seen[1][1], 429)
  T.eq("classified rate", Cloud.classify(seen[1][1]), "rate")
  reply = { timeout = true }
  seen = run("forecast")
  T.eq("timeout 28 with no response reports 0", seen[1][1], 0)
end

T.section("errMsg that echoes the URL")
do
  reply = { timeout = true, errMsg = "Error 6: could not resolve https://x/?token=TESTTOKEN", twice = true }
  local seen
  local _, _, output = T.capture(function()
    seen = run("stations")
  end)
  T.eq("done called once even if OnDone fires twice", #seen, 1)
  T.eq("err is the fixed string", seen[1][4], "error 28")
  T.falsy("done's err has no token", tostring(seen[1][4]):find("TESTTOKEN", 1, true))
  T.falsy("logs have no token", output:find("TESTTOKEN", 1, true))
end

T.section("Get raises")
do
  reply = { raise = true }
  local seen
  local _, _, output = T.capture(function()
    seen = run("stations")
  end)
  T.eq("done called once", #seen, 1)
  T.eq("code 0", seen[1][1], 0)
  T.eq("fixed string", seen[1][4], "request failed to start")
  T.falsy("no token in logs", output:find("TESTTOKEN", 1, true))
end

T.section("done raises")
do
  reply = { code = 200, body = "x" }
  local _, err, output = T.capture(function()
    Fetch.get("https://example.test/x?token=TESTTOKEN", function()
      error("handler failed https://x/?token=TESTTOKEN")
    end, "stations")
  end)
  T.truthy("does not propagate", err == nil, err)
  T.truthy("logged at error level", output:find("handler raised", 1, true))
  T.falsy("without the token", output:find("TESTTOKEN", 1, true))
end

T.section("logging")
do
  local _, err, output = T.capture(function()
    log:setLogLevel("6 - Ultra")
    reply = { code = 200, body = "ok" }
    Fetch.get("https://example.test/x?token=TESTTOKEN", function() end, "stations")
    reply = { timeout = true }
    Fetch.get("https://example.test/x?token=TESTTOKEN", function() end, "stations")
  end)
  T.truthy("ran", err == nil, err)
  T.truthy("something was logged", output ~= "")
  T.falsy("logs never contain the url", output:find("TESTTOKEN", 1, true))
  T.falsy("nor the host", output:find("example.test", 1, true))
end

T.finish()
