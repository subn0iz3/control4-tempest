-- Reads test/fixtures/<name>.json relative to the repo root.
local F = require("c4_fixtures")

return function(name)
  local path = F.repoRoot() .. "/test/fixtures/" .. name .. ".json"
  local fh = assert(io.open(path, "rb"))
  local text = fh:read("*a")
  fh:close()
  return text
end
