-- Fake C4:JsonDecode matching the controller: JSON null becomes a NEW empty table.
-- Usage: require("c4_json")()  (after require("c4_shim"))
JSON = JSON or require("JSON")

local NULL = {}

local function normalize(v)
  if v == NULL then
    return {}
  end
  if type(v) == "table" then
    for k, x in pairs(v) do
      v[k] = normalize(x)
    end
  end
  return v
end

return function()
  function C4:JsonDecode(text)
    local value = JSON:decode(text, nil, { null = NULL })
    return normalize(value)
  end
  -- The controller's encoder: without encodeArrays a Lua array becomes an object with string keys "1".."n";
  -- with it, a JSON array. An empty table is {} either way.
  function C4:JsonEncode(value, formatted, encodeArrays)
    local function conv(v)
      if type(v) ~= "table" then
        return v
      end
      local n = 0
      for _ in pairs(v) do
        n = n + 1
      end
      local isArray = n > 0
      for i = 1, n do
        if v[i] == nil then
          isArray = false
          break
        end
      end
      if isArray and encodeArrays then
        local out = JSON:newArray({})
        for i = 1, n do
          out[i] = conv(v[i])
        end
        return out
      end
      local out = JSON:newObject({})
      if n == 0 then
        return JSON:newObject({})
      end
      for k, x in pairs(v) do
        out[isArray and tostring(k) or k] = conv(x)
      end
      return out
    end
    return JSON:encode(conv(value))
  end
end
