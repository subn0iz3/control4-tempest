--- The bridge's hub and device detail text. Pure Lua, no C4 calls.
local View = {}

local RESET_FLAGS = {
  BOR = "brownout",
  PIN = "pin reset",
  POR = "power on",
  SFT = "software",
  WDG = "watchdog",
  WWD = "window watchdog",
  LPW = "low-power",
  HRDFLT = "hard fault",
}

--- @param value any
--- @return string
function View.orDash(value)
  if value == nil then
    return "-"
  end
  return tostring(value)
end

--- Decodes the hub's comma separated reset flags, e.g. "POR" to "POR (power on)".
--- @param flags string|nil
--- @return string
function View.resetFlags(flags)
  local out = {}
  for flag in tostring(flags or ""):gmatch("[^,%s]+") do
    out[#out + 1] = RESET_FLAGS[flag] and string.format("%s (%s)", flag, RESET_FLAGS[flag]) or flag
  end
  if #out == 0 then
    return "-"
  end
  return table.concat(out, ", ")
end

--- @param seconds number|nil
--- @return string
function View.uptime(seconds)
  seconds = tonumber(seconds)
  if not seconds then
    return "-"
  end
  return string.format(
    "%dd %dh %dm",
    math.floor(seconds / 86400),
    math.floor((seconds % 86400) / 3600),
    math.floor((seconds % 3600) / 60)
  )
end

--- @param rssi number|nil
--- @return string
function View.rssi(rssi)
  if rssi == nil then
    return "-"
  end
  return tostring(rssi) .. " dBm"
end

--- The hub the details show: the first online hub in sorted order, else the first hub.
--- @param hubs { online: boolean }[] Sorted.
--- @return table|nil
function View.shownHub(hubs)
  for _, hub in ipairs(hubs) do
    if hub.online then
      return hub
    end
  end
  return hubs[1]
end

--- What an unsupported device is called in a log line, from the packet type that revealed it.
--- @param packetType string|nil
--- @return string
function View.unsupportedName(packetType)
  if packetType == "obs_air" then
    return "an Air"
  elseif packetType == "obs_sky" then
    return "a Sky"
  end
  return "an unsupported device (" .. tostring(packetType or "unknown type") .. ")"
end

return View
