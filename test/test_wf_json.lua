-- Tests for the native JSON decode wrapper and its null handling.
--
--   ./test/run_test.sh test_wf_json.lua

local T = require("testlib")

require("c4_shim")
require("drivers-common-public.global.lib") -- the vendored JSON needs its tostring_return_period
require("c4_json")()
local Json = require("weatherflow.json")

T.section("decode returns tables")
do
  local obj = Json.decode('{"a":1,"b":"x"}')
  T.eq("object a", obj.a, 1)
  T.eq("object b", obj.b, "x")
  local arr = Json.decode("[1,2,3]")
  T.eq("array length", #arr, 3)
end

T.section("null becomes empty table, scalar maps it to nil")
do
  local v = Json.decode('{"a":null,"b":[1,null,3]}')
  T.eq("null is an empty table", type(v.a), "table")
  T.falsy("empty table is not shared", v.a == v.b[2])
  T.eq("scalar of null", Json.scalar(v.a), nil)
  T.eq("scalar of number", Json.scalar(v.b[3]), 3)
  T.eq("scalar of string", Json.scalar("s"), "s")
  T.eq("scalar of false", Json.scalar(false), false)
  T.eq("scalar of table", Json.scalar({ 1 }), nil)
end

T.section("garbage gives nil and error")
do
  for _, bad in ipairs({ "", "{nope", 42 }) do
    local v, err = Json.decode(bad)
    T.eq("nil for " .. tostring(bad), v, nil)
    T.truthy("error for " .. tostring(bad), err)
  end
end

T.section("list of non-table is empty")
do
  T.eq("string", next(Json.list("x")), nil)
  T.eq("nil", next(Json.list(nil)), nil)
  local t = { 1 }
  T.eq("table passes through", Json.list(t), t)
end

T.section("encode keeps arrays as arrays (the controller's encodeArrays flag)")
do
  local value = { hours = { { t = 1 }, { t = 2 } }, days = {}, updated = 5 }
  local raw = JSON:decode(C4:JsonEncode(value))
  T.eq("native default makes an object", raw.hours["1"].t, 1)
  T.eq("native default has no array", raw.hours[1], nil)
  local text = Json.encode(value)
  T.contains("an array", text, '"hours":[{"t":1},{"t":2}]')
  T.contains("an empty table is an object", text, '"days":{}')
  local back = Json.decode(text)
  T.eq("decodes with its items", #back.hours, 2)
  T.eq("empty list decodes empty", next(back.days), nil)
end

T.finish()
