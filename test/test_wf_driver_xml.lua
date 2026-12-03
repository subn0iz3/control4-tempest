-- Each driver's driver.xml declares one proxy with its icons, and the icons are packaged in www/. The bridge and
-- station proxy themselves; the Display is a uibutton, whose button needs a hidden 5001 connection too.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_wf_driver_xml.lua

local T = require("testlib")
local F = require("c4_fixtures")

local ROOT = F.repoRoot()
local PROXY_BINDING = "5001"

local DRIVERS = {
  { folder = "weatherflow_bridge", name = "WeatherFlow Bridge" },
  { folder = "weatherflow_station", name = "WeatherFlow Station" },
  { folder = "weatherflow_display", name = "WeatherFlow Display", proxy = "uibutton", proxyConnection = true },
}

--- The icons each driver ships, by path under www/, with their size in pixels.
local ICONS = {
  { path = "icons/device_sm.png", size = 16 },
  { path = "icons/device_lg.png", size = 32 },
}

local function read(path)
  local fh = io.open(path, "rb")
  if not fh then
    return nil
  end
  local data = fh:read("*a")
  fh:close()
  return data
end

local function u32(data, at)
  local a, b, c, d = data:byte(at, at + 3)
  return ((a * 256 + b) * 256 + c) * 256 + d
end

--- A PNG's width and height from its IHDR chunk, or nil when `data` is not a PNG.
local function pngSize(data)
  if not data or data:sub(1, 8) ~= "\137PNG\r\n\026\n" or data:sub(13, 16) ~= "IHDR" then
    return nil
  end
  return u32(data, 17), u32(data, 21)
end

for _, d in ipairs(DRIVERS) do
  local dir = ROOT .. "/drivers/" .. d.folder

  T.section(d.folder .. " declares one proxy")
  do
    local xml = assert(read(dir .. "/driver.xml"))
    local proxies = xml:match("<proxies[^>]*>(.-)</proxies>")
    T.truthy("a proxies section", proxies)
    proxies = proxies or ""
    local list = {}
    for attrs, text in proxies:gmatch("<proxy(%s[^>]*)>(.-)</proxy>") do
      list[#list + 1] = { attrs = attrs, text = text }
    end
    T.eq("exactly one proxy", #list, 1)
    T.truthy('qty="1"', xml:find('<proxies qty="1">', 1, true))
    local p = list[1] or { attrs = "", text = "" }
    T.eq("proxybindingid", p.attrs:match('proxybindingid="(%d+)"'), PROXY_BINDING)
    T.eq("proxy name", p.attrs:match('name="(.-)"'), d.name)
    T.eq("proxies " .. (d.proxy or "itself"), p.text, d.proxy or d.folder)
    T.eq("small image", p.attrs:match('small_image="(.-)"'), "icons/device_sm.png")
    T.eq("large image", p.attrs:match('large_image="(.-)"'), "icons/device_lg.png")
    T.eq("images from the c4z", p.attrs:match('image_source="(.-)"'), "c4z")
    local ids = {}
    for id in xml:gmatch("<connection>%s*<id>(%d+)</id>") do
      ids[#ids + 1] = id
    end
    T.check("some connections", #ids > 0)
    for _, id in ipairs(ids) do
      if not d.proxyConnection then
        T.check("connection " .. id .. " is not the proxy binding", id ~= PROXY_BINDING)
      end
    end
  end

  T.section(d.folder .. " ships its icons at the declared sizes")
  do
    for _, icon in ipairs(ICONS) do
      local w, h = pngSize(read(dir .. "/www/" .. icon.path))
      T.eq(icon.path .. " width", w, icon.size)
      T.eq(icon.path .. " height", h, icon.size)
    end
  end
end

T.section("the drivers' icons differ")
do
  for _, icon in ipairs(ICONS) do
    for i = 1, #DRIVERS do
      for j = i + 1, #DRIVERS do
        local a = read(ROOT .. "/drivers/" .. DRIVERS[i].folder .. "/www/" .. icon.path)
        local b = read(ROOT .. "/drivers/" .. DRIVERS[j].folder .. "/www/" .. icon.path)
        T.check(
          icon.path .. " differs: " .. DRIVERS[i].folder .. ", " .. DRIVERS[j].folder,
          a ~= nil and b ~= nil and a ~= b
        )
      end
    end
  end
end

T.finish()
