--- Bridge routing: tracks heard devices and which station binding serves each serial.
-- Pure Lua, no C4 calls.
local Router = {}
Router.__index = Router

local HUB_ONLINE_SECONDS = 60

function Router.new()
  local self = setmetatable({}, Router)
  self._devices = {} -- serial -> {serial, kind, hub, lastSeen, firmware, ...}
  self._bindings = {} -- binding -> {deviceId, serial}
  return self
end

local function classify(msg)
  if msg.kind == "unsupported" then
    return "Unsupported"
  end
  if msg.kind == "hub_status" or (msg.serial or ""):sub(1, 3) == "HB-" then
    return "Hub"
  end
  if (msg.serial or ""):sub(1, 3) == "ST-" then
    return "Tempest"
  end
  return "Unsupported"
end

--- Records a decoded message. `addr` is the IPv4 address the datagram came from: the hub's.
---@param msg table
---@param now integer
---@param addr string|nil
function Router:heard(msg, now, addr)
  if type(msg) ~= "table" then
    return
  end
  if msg.serial then
    local dev = self._devices[msg.serial] or { serial = msg.serial }
    self._devices[msg.serial] = dev
    dev.kind = classify(msg)
    if msg.hub then
      dev.hub = msg.hub
    end
    if msg.firmware then
      dev.firmware = msg.firmware
    end
    if msg.kind == "hub_status" then
      dev.lastSeen = now
      dev.uptime = msg.uptime
      dev.rssi = msg.rssi
      dev.resetFlags = msg.resetFlags
    elseif dev.kind ~= "Hub" then
      dev.lastSeen = now
    end
  end
  if msg.hub and msg.kind ~= "hub_status" and not self._devices[msg.hub] then
    self._devices[msg.hub] = { serial = msg.hub, kind = "Hub" }
  end
  local hub = msg.kind == "hub_status" and msg.serial or msg.hub
  if addr and hub and self._devices[hub] then
    self._devices[hub].ip = addr
  end
end

---@param units? string the station's Units property, "Imperial" or "Metric"
---@param wantsFull? boolean the station shows the full forecast
function Router:register(binding, deviceId, serial, units, wantsFull)
  if serial == "" then
    serial = nil
  end
  if units == "" then
    units = nil
  end
  self._bindings[binding] = { deviceId = deviceId, serial = serial, units = units, wantsFull = wantsFull == true }
end

function Router:unregister(binding)
  self._bindings[binding] = nil
end

-- Primary binding for a serial: lowest (deviceId, binding); a nil deviceId sorts last.
local function primaryBinding(self, serial)
  if serial == nil then
    return nil
  end
  local best, bestId
  for binding, reg in pairs(self._bindings) do
    if reg.serial == serial then
      local id = reg.deviceId or math.huge
      if not best or id < bestId or (id == bestId and binding < best) then
        best, bestId = binding, id
      end
    end
  end
  return best
end

--- Every serial a station binding registered, once each, sorted.
---@return string[]
function Router:serials()
  local seen, out = {}, {}
  for _, reg in pairs(self._bindings) do
    if reg.serial and not seen[reg.serial] then
      seen[reg.serial] = true
      out[#out + 1] = reg.serial
    end
  end
  table.sort(out)
  return out
end

function Router:targetFor(serial)
  return primaryBinding(self, serial)
end

--- The Units its primary station registered with, or nil (none registered, or a station that sends none).
---@return string|nil
function Router:unitsFor(serial)
  local binding = primaryBinding(self, serial)
  return binding and self._bindings[binding].units
end

--- Whether its primary station asked for the full forecast.
---@return boolean
function Router:wantsFull(serial)
  local binding = primaryBinding(self, serial)
  return binding ~= nil and self._bindings[binding].wantsFull == true
end

function Router:isDuplicate(binding)
  local mine = self._bindings[binding]
  if not mine or not mine.serial then
    return false
  end
  return primaryBinding(self, mine.serial) ~= binding
end

local function sortedSerials(self, pred)
  local out = {}
  for serial, dev in pairs(self._devices) do
    if pred(dev) then
      out[#out + 1] = serial
    end
  end
  table.sort(out)
  return out
end

function Router:tempests()
  return sortedSerials(self, function(dev)
    return dev.kind == "Tempest"
  end)
end

function Router:unassigned()
  return sortedSerials(self, function(dev)
    return dev.kind == "Tempest" and self:targetFor(dev.serial) == nil
  end)
end

--- Every hub heard, sorted by serial. A hub is online when its status was heard in the last minute.
--- @param now integer
function Router:hubList(now)
  local out = {}
  for _, serial in
    ipairs(sortedSerials(self, function(dev)
      return dev.kind == "Hub"
    end))
  do
    local dev = self._devices[serial]
    out[#out + 1] = {
      serial = serial,
      online = dev.lastSeen ~= nil and (now - dev.lastSeen) <= HUB_ONLINE_SECONDS,
      uptime = dev.uptime,
      rssi = dev.rssi,
      firmware = dev.firmware,
      resetFlags = dev.resetFlags,
      ip = dev.ip,
    }
  end
  return out
end

return Router
