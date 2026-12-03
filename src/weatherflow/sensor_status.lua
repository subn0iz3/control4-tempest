--- Human-readable text for the Tempest sensor_status bitfield.
local bit = require("bit")

local SensorStatus = {}

-- Bit order matters: labels are emitted in ascending bit order.
-- Bit 0x200 (power booster detected) and reserved bits are intentionally absent.
local LABELS = {
  { 0x1, "lightning failed" },
  { 0x2, "lightning noise" },
  { 0x4, "lightning disturber" },
  { 0x8, "pressure failed" },
  { 0x10, "temperature failed" },
  { 0x20, "humidity failed" },
  { 0x40, "wind failed" },
  { 0x80, "precipitation failed" },
  { 0x100, "light/UV failed" },
  { 0x8000, "power booster depleted" },
  { 0x10000, "power booster shore power" },
}

local FAULT_MASK = 0x1FF -- bits 0-8

---@param bits integer
---@return string
function SensorStatus.describe(bits)
  bits = tonumber(bits) or 0
  local parts = {}
  for _, entry in ipairs(LABELS) do
    if bit.band(bits, entry[1]) ~= 0 then
      parts[#parts + 1] = entry[2]
    end
  end
  if #parts == 0 then
    return "OK"
  end
  return table.concat(parts, ", ")
end

---@param bits integer
---@return boolean
function SensorStatus.isFault(bits)
  return bit.band(tonumber(bits) or 0, FAULT_MASK) ~= 0
end

return SensorStatus
