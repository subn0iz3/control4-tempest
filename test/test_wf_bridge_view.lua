-- weatherflow.bridge_view: the bridge's hub and device detail text.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_wf_bridge_view.lua

local T = require("testlib")
local View = require("weatherflow.bridge_view")

T.section("reset flags are decoded")
do
  T.eq("power on", View.resetFlags("POR"), "POR (power on)")
  T.eq("brownout", View.resetFlags("BOR"), "BOR (brownout)")
  T.eq("pin", View.resetFlags("PIN"), "PIN (pin reset)")
  T.eq("software", View.resetFlags("SFT"), "SFT (software)")
  T.eq("watchdog", View.resetFlags("WDG"), "WDG (watchdog)")
  T.eq("window watchdog", View.resetFlags("WWD"), "WWD (window watchdog)")
  T.eq("low power", View.resetFlags("LPW"), "LPW (low-power)")
  T.eq("hard fault", View.resetFlags("HRDFLT"), "HRDFLT (hard fault)")
  T.eq("several", View.resetFlags("BOR,PIN,POR"), "BOR (brownout), PIN (pin reset), POR (power on)")
  T.eq("spaces tolerated", View.resetFlags("BOR, POR"), "BOR (brownout), POR (power on)")
  T.eq("unknown flag kept", View.resetFlags("POR,XYZ"), "POR (power on), XYZ")
  T.eq("none", View.resetFlags(nil), "-")
  T.eq("empty", View.resetFlags(""), "-")
end

T.section("uptime")
do
  T.eq("days hours minutes", View.uptime(6 * 86400 + 7 * 3600 + 25 * 60 + 59), "6d 7h 25m")
  T.eq("under a minute", View.uptime(30), "0d 0h 0m")
  T.eq("unknown", View.uptime(nil), "-")
  T.eq("not a number", View.uptime("x"), "-")
end

T.section("the hub shown")
do
  local a, b, c = { serial = "A", online = false }, { serial = "B", online = true }, { serial = "C", online = true }
  T.eq("none", View.shownHub({}), nil)
  T.eq("the first online", View.shownHub({ a, b, c }), b)
  T.eq("the first when none is online", View.shownHub({ a, { serial = "Z", online = false } }), a)
end

T.section("unsupported device names")
do
  T.eq("air", View.unsupportedName("obs_air"), "an Air")
  T.eq("sky", View.unsupportedName("obs_sky"), "a Sky")
  T.eq("other", View.unsupportedName("foo"), "an unsupported device (foo)")
  T.eq("unknown", View.unsupportedName(nil), "an unsupported device (unknown type)")
end

T.section("plain values")
do
  T.eq("dash for nil", View.orDash(nil), "-")
  T.eq("value", View.orDash(35), "35")
  T.eq("rssi", View.rssi(-62), "-62 dBm")
  T.eq("rssi unknown", View.rssi(nil), "-")
end

T.finish()
