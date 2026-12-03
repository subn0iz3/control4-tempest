-- weatherflow.listener: Director's native UDP server (C4:CreateServer) on 50222.
local T = require("testlib")
require("c4_shim")
require("c4_json")()
local F = require("c4_fixtures")

local function withListener(opts, body)
  opts = opts or {}
  local ok, err = F.withShim({}, function()
    local fake = { calls = {} }
    function C4.DestroyServer(_)
      fake.calls[#fake.calls + 1] = { "destroy" }
    end
    function C4.CreateServer(_, port, delim, udp)
      fake.calls[#fake.calls + 1] = { "create", port, delim, udp }
      if opts.raises then
        error(opts.raises)
      end
      return opts.createResult ~= false
    end
    package.loaded["weatherflow.listener"] = nil
    local Listener = require("weatherflow.listener")
    body(Listener, fake)
    Listener.stop()
  end)
  package.loaded["weatherflow.listener"] = nil
  T.check("body ran without error: " .. tostring(err), ok)
end

T.section("start creates a UDP server on 50222")
withListener(nil, function(Listener, fake)
  T.eq("port constant", Listener.PORT, 50222)
  local ok, err = Listener.start(function() end)
  T.eq("ok", ok, true)
  T.eq("no err", err, nil)
  T.eq("destroy first", fake.calls[1], { "destroy" })
  T.eq("create args", fake.calls[#fake.calls], { "create", 50222, "", true })
end)

T.section("datagram reaches the handler")
withListener(nil, function(Listener)
  local got
  Listener.start(function(...)
    got = { ... }
  end)
  OnServerDataIn(1, '{"a":1}', "192.168.1.50", "58719")
  T.eq("args", got, { '{"a":1}', "192.168.1.50", "58719" })
  got = nil
  OnServerDataIn(1, "", "192.168.1.50", "58719")
  OnServerDataIn(1, nil, "192.168.1.50", "58719")
  T.eq("empty or non-string ignored", got, nil)
end)

T.section("handler error is contained")
withListener(nil, function(Listener)
  local got = {}
  Listener.start(function(t)
    if t == "bad" then
      error("boom")
    end
    got[#got + 1] = t
  end)
  local ok = pcall(OnServerDataIn, 1, "bad", "h", "1")
  T.eq("no raise", ok, true)
  OnServerDataIn(1, "good", "h", "1")
  T.eq("next still delivered", got, { "good" })
end)

T.section("busy port")
withListener({ createResult = false }, function(Listener)
  local ok, err = Listener.start(function() end)
  T.eq("not ok", ok, false)
  T.eq("message", err, "UDP port 50222 is in use")
end)

T.section("create raises")
withListener({ raises = "kaboom" }, function(Listener)
  local ok, err = Listener.start(function() end)
  T.eq("not ok", ok, false)
  T.truthy("message", err and err:find("kaboom", 1, true))
end)

T.section("stop destroys the server and drops later data")
withListener(nil, function(Listener, fake)
  local n = 0
  Listener.start(function()
    n = n + 1
  end)
  local before = #fake.calls
  Listener.stop()
  Listener.stop() -- idempotent
  T.eq("destroyed", fake.calls[before + 1], { "destroy" })
  OnServerDataIn(1, "x", "h", "1")
  T.eq("nothing delivered", n, 0)
end)

T.section("status callbacks are harmless and chain to an existing global")
do
  local chained = 0
  local saved = OnServerStatusChanged
  OnServerStatusChanged = function()
    chained = chained + 1
  end
  withListener(nil, function()
    OnServerStatusChanged(1, 50222, "ONLINE")
    OnServerConnectionStatusChanged(1, 50222, "ONLINE")
  end)
  T.eq("previous global still called", chained, 1)
  OnServerStatusChanged = saved
end

T.section("nothing requires socket")
do
  local savedPreload = package.preload.socket
  package.loaded.socket = nil
  package.preload.socket = function()
    error("socket must not be required")
  end
  withListener(nil, function(Listener)
    Listener.start(function() end)
  end)
  T.eq("socket not loaded", package.loaded.socket, nil)
  package.preload.socket = savedPreload
end

T.finish()
