-- UDP listener for WeatherFlow broadcasts on port 50222.
-- Uses Director's native UDP server (C4:CreateServer); each datagram is one JSON packet and
-- arrives through the OnServerDataIn global. No sockets, no polling, no timers.
local log = require("lib.logging")

local Listener = {}
Listener.PORT = 50222

local handler = nil

--- Defines global `name`, chaining to any handler that already exists under that name.
local function installGlobal(name, fn)
  local previous = _G[name]
  _G[name] = function(...)
    fn(...)
    if type(previous) == "function" then
      return previous(...)
    end
  end
end

--- Closes the driver's native server (frees the port) and drops the handler. Safe to repeat.
function Listener.stop()
  handler = nil
  pcall(C4.DestroyServer, C4)
end

--- Creates the native UDP server on 50222 and delivers each datagram to onDatagram.
--- @param onDatagram fun(text: string, fromAddress: string|nil, fromPort: string|nil)
--- @return boolean ok
--- @return string|nil err
function Listener.start(onDatagram)
  Listener.stop() -- clean re-create

  local called, created = pcall(C4.CreateServer, C4, Listener.PORT, "", true)
  if not called then
    return false, "CreateServer failed: " .. tostring(created)
  end
  if created ~= true then
    return false, "UDP port " .. Listener.PORT .. " is in use"
  end
  handler = onDatagram
  return true
end

installGlobal("OnServerDataIn", function(_, data, fromAddress, fromPort)
  local fn = handler
  if not fn or type(data) ~= "string" or data == "" then
    return
  end
  log:trace("Listener datagram from %s:%s (%d bytes)", tostring(fromAddress), tostring(fromPort), #data)
  local ok, err = pcall(fn, data, fromAddress, fromPort)
  if not ok then
    log:error("Listener datagram handler failed: %s", tostring(err))
  end
end)

installGlobal("OnServerStatusChanged", function(handle, port, status)
  log:debug("Listener server status: handle=%s port=%s status=%s", tostring(handle), tostring(port), tostring(status))
end)

installGlobal("OnServerConnectionStatusChanged", function(handle, port, status)
  log:debug(
    "Listener connection status: handle=%s port=%s status=%s",
    tostring(handle),
    tostring(port),
    tostring(status)
  )
end)

return Listener
