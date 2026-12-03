-- Every test file that uses testlib must end with T.finish(): without it a failing assertion never sets the exit
-- code, and `make test` stays green. It must also be the last statement: only blank lines and comments may follow.
local T = require("testlib")
local F = require("c4_fixtures")

--- True when T.finish() is the last statement of `src`: only blank lines or comments follow its line.
local function endsWithFinish(src)
  local at
  local from = 1
  while true do
    local s, e = src:find("\nT%.finish%(%)[ \t]*", from)
    if not s then
      break
    end
    at, from = e + 1, e + 1
  end
  if not at then
    return false
  end
  for line in src:sub(at):gmatch("[^\n]*") do
    if line:match("%S") and not line:match("^%s*%-%-") then
      return false
    end
  end
  return true
end

T.section("endsWithFinish")
do
  T.truthy("last", endsWithFinish("x()\nT.finish()\n"))
  T.truthy("trailing blank and comment", endsWithFinish("x()\nT.finish()\n\n-- done\n"))
  T.falsy("code after", endsWithFinish("x()\nT.finish()\ny()\n"))
  T.falsy("absent", endsWithFinish("x()\n"))
end

T.section("every testlib test ends with T.finish()")
do
  local root = F.repoRoot()
  local pipe = assert(io.popen(string.format("ls %q/test/test_*.lua", root)))
  local list = pipe:read("*a")
  pipe:close()
  local checked = 0
  for path in list:gmatch("[^\n]+") do
    local fh = assert(io.open(path, "rb"))
    local src = fh:read("*a")
    fh:close()
    if src:find('require%("testlib"%)') then
      checked = checked + 1
      T.truthy(path:match("[^/]+$") .. " ends with T.finish()", endsWithFinish(src))
    end
  end
  T.truthy("some tests were checked", checked > 10)
end

T.finish()
