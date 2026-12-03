--- Native JSON decoding and encoding for packets, cloud data, link messages and the Display page.
-- On the controller C4:JsonDecode turns every JSON null into a new empty table, so a
-- table is never a scalar: read values through Json.scalar.
local Json = {}

---@param text string
---@return any|nil value
---@return string? err
function Json.decode(text)
  if type(text) ~= "string" or text == "" then
    return nil, "not a JSON string"
  end
  local ok, value = pcall(C4.JsonDecode, C4, text)
  if not ok then
    return nil, tostring(value)
  end
  if value == nil then
    return nil, "not valid JSON"
  end
  return value
end

--- Encodes with the controller's native C4:JsonEncode. Its default turns a Lua array into an object with string
--- keys ("1", "2", ...); the third argument (encodeArrays) keeps arrays as JSON arrays. An empty table is still {}.
---@param value any
---@return string
function Json.encode(value)
  return C4:JsonEncode(value, false, true)
end

--- A number, string or boolean, or nil for anything else (JSON null decodes to {}).
function Json.scalar(v)
  if type(v) == "table" then
    return nil
  end
  return v
end

--- v when it is a table, else an empty table.
function Json.list(v)
  if type(v) == "table" then
    return v
  end
  return {}
end

return Json
