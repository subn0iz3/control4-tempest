#!/usr/bin/env python3
"""Tests for tools/mock_tempest.py: packet shapes and the committed fixture drift guard."""

import io
import json
import random
import sys
import tempfile
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import mock_tempest  # noqa: E402

FIXTURES = Path(__file__).resolve().parent.parent / "test" / "fixtures"


class MockTempestTest(unittest.TestCase):
    def test_obs_st_has_18_slots_in_spec_order(self):
        p = mock_tempest.obs_st("ST-00000512", "HB-00013030", 1588948614)
        self.assertEqual(len(p["obs"][0]), 18)
        self.assertEqual(p["obs"][0][7], 22.37)
        self.assertEqual(p["type"], "obs_st")

    def test_fixtures_match_builders(self):
        with tempfile.TemporaryDirectory() as tmp:
            names = mock_tempest.write_fixtures(tmp)
            self.assertEqual(
                {f.name for f in FIXTURES.glob("*") if f.is_file()},
                set(names),
                "stale or missing top-level fixture files in test/fixtures",
            )
            for name in names:
                self.assertEqual(
                    (Path(tmp) / name).read_bytes(),
                    (FIXTURES / name).read_bytes(),
                    f"{name} drifted; regenerate with write_fixtures",
                )

    def test_evt_strike_shape(self):
        p = mock_tempest.evt_strike("ST-00000512", "HB-00013030", 1588948614, 27, 3848)
        self.assertEqual(p["evt"], [1588948614, 27, 3848])

    def test_obs_st_rejects_short_row(self):
        with self.assertRaises(AssertionError):
            mock_tempest.obs_st("ST-1", "HB-1", 1, row=[1, 2, 3])


def station(name, seed=1, serial="ST-90000001"):
    state = mock_tempest.StationState(serial, "HB-90000001", random.Random(seed))
    return state, mock_tempest.SCENARIOS[name]()


def types(packets):
    return [p["type"] for p in packets]


def obs_rows(packets):
    return [p["obs"][0] for p in packets if p["type"] == "obs_st"]


class ScenarioTest(unittest.TestCase):
    def test_calm_ranges_and_report_interval(self):
        state, sc = station("calm")
        for i in range(120):
            row = obs_rows(sc.tick(state, 1000 + 60 * i))[0]
            self.assertTrue(18 <= row[7] <= 24)
            self.assertTrue(40 <= row[8] <= 60)
            self.assertTrue(0 <= row[1] <= row[2] <= row[3] <= 3)
            self.assertEqual(row[12], 0)
            self.assertEqual(row[17], 1)

    def test_rain_scenario_starts_with_evt_precip(self):
        state, sc = station("rain")
        first = sc.tick(state, 1000)
        self.assertEqual(types(first), ["obs_st", "evt_precip", "device_status"])
        second = sc.tick(state, 1060)
        self.assertNotIn("evt_precip", types(second))
        for row in obs_rows(first + second):
            self.assertEqual((row[12], row[13]), (0.2, 1))

    def test_hail_alternates_precip_type(self):
        state, sc = station("hail")
        kinds = [obs_rows(sc.tick(state, 1000 + 60 * i))[0][13] for i in range(4)]
        self.assertEqual(kinds, [2, 3, 2, 3])

    def test_offline_scenario_goes_silent(self):
        state, sc = station("offline")
        for n in range(1, 10):
            t = 1000 + 60 * n
            ticked = sc.tick(state, t)
            fast = sc.fast(state, t)
            if 3 <= n <= 7:
                self.assertEqual((ticked, fast), ([], []), f"tick {n}")
            else:
                self.assertIn("obs_st", types(ticked), f"tick {n}")
                self.assertIn("device_status", types(ticked))
                self.assertIn("rapid_wind", types(fast))

    def test_flaky_is_deterministic_with_seed(self):
        def run(seed):
            state, sc = station("flaky", seed)
            out = []
            for i in range(300):
                out += sc.tick(state, 1000 + 60 * i)
                for k in range(20):
                    out += sc.fast(state, 1000 + 60 * i + 3 * k)
            return out

        a, b, c = run(7), run(7), run(8)
        self.assertEqual(a, b)
        self.assertNotEqual(a, c)
        # 20 % loss, 10 % repeats, and some events carry an older epoch
        state, sc = station("storm", 7)
        clean = 0
        for i in range(300):
            clean += len(sc.tick(state, 1000 + 60 * i))
            for k in range(20):
                clean += len(sc.fast(state, 1000 + 60 * i + 3 * k))
        self.assertLess(len(a), clean)
        self.assertTrue(any(a.count(p) > 1 for p in a[:200]))
        events = [p for p in a if p["type"] == "evt_strike"]
        self.assertTrue(events)

    def test_flaky_sends_older_epoch_events(self):
        state, sc = station("flaky", 3)
        sc.tick(state, 100000)
        epochs = []
        for k in range(2000):
            t = 100000 + 3 * k
            epochs += [
                (t, p["evt"][0]) for p in sc.fast(state, t) if p["type"] == "evt_strike"
            ]
        self.assertTrue(epochs)
        self.assertTrue(any(t - e > 25 + 40 for t, e in epochs))

    def test_faults_cycle_sensor_status(self):
        state, sc = station("faults")
        got = []
        for i in range(6):
            got += [
                p["sensor_status"]
                for p in sc.tick(state, 1000 + 60 * i)
                if p["type"] == "device_status"
            ]
        self.assertEqual(got, [36, 64, 0x8000, 36, 64, 0x8000])

    def test_high_uv(self):
        state, sc = station("high-uv")
        for i in range(60):
            row = obs_rows(sc.tick(state, 1000 + 60 * i))[0]
            self.assertTrue(9 <= row[10] <= 11)
            self.assertGreaterEqual(row[11], 900)

    def test_midnight_crosses_local_date(self):
        state, sc = station("midnight")
        t0 = int(time.mktime((2026, 3, 10, 23, 50, 0, 0, 0, -1)))
        epochs = []
        for i in range(6):
            packets = sc.tick(state, t0 + 60 * i)
            epochs.append(obs_rows(packets)[0][0])
            self.assertEqual(obs_rows(packets)[0][12], 0.2)
        midnight = int(time.mktime((2026, 3, 11, 0, 0, 0, 0, 0, -1)))
        self.assertEqual(epochs[0], midnight - 180)
        self.assertEqual(epochs[3], midnight)
        self.assertEqual([b - a for a, b in zip(epochs, epochs[1:])], [60] * 5)
        self.assertEqual(time.localtime(epochs[0]).tm_mday, 10)
        self.assertEqual(time.localtime(epochs[-1]).tm_mday, 11)
        # rapid_wind follows the synthetic clock too
        self.assertEqual(sc.fast(state, t0)[0]["ob"][0], epochs[-1])

    def test_storm_distances_in_spec_steps(self):
        state, sc = station("storm", 5)
        steps = {1, 5, 6, 8, 10, 12, 14, 17, 20, 24, 27, 31, 34, 37, 40}
        strikes, last = [], None
        for i in range(40):
            t = 1000 + 60 * i
            row = obs_rows(sc.tick(state, t))[0]
            self.assertGreaterEqual(row[15], 1)
            self.assertIn(row[14], steps)
            self.assertTrue(15 <= row[3] <= 25)
            self.assertEqual(row[12], 0.5)
            for k in range(20):
                strikes += [
                    p for p in sc.fast(state, t + 3 * k) if p["type"] == "evt_strike"
                ]
        self.assertGreater(len(strikes), 50)
        self.assertTrue(all(s["evt"][1] in steps for s in strikes))
        times = [s["evt"][0] for s in strikes]
        gaps = [b - a for a, b in zip(times, times[1:])]
        self.assertTrue(all(20 <= g <= 40 for g in gaps))
        self.assertEqual(set(mock_tempest.STRIKE_DISTANCES), steps)


class CliTest(unittest.TestCase):
    def run_cli(self, *argv, now=lambda: 1588948614.0):
        out, log = io.StringIO(), io.StringIO()
        code = mock_tempest.main(list(argv), now=now, out=out, log=log)
        return code, out.getvalue(), log.getvalue()

    def test_cli_once_obs_st_prints_packet(self):
        code, out, _ = self.run_cli("--once", "obs_st", "--dry-run", "--seed", "1")
        self.assertEqual(code, 0)
        lines = out.splitlines()
        self.assertEqual(len(lines), 1)
        p = json.loads(lines[0])
        self.assertEqual(
            (p["type"], p["serial_number"], p["hub_sn"]),
            ("obs_st", "ST-90000001", "HB-90000001"),
        )
        self.assertEqual(len(p["obs"][0]), 18)
        self.assertEqual(p["obs"][0][0], 1588948614)

    def test_cli_once_per_station_and_hub(self):
        _, out, _ = self.run_cli("--once", "rapid_wind", "--stations", "2", "--dry-run")
        self.assertEqual(
            [json.loads(l)["serial_number"] for l in out.splitlines()],
            ["ST-90000001", "ST-90000002"],
        )
        _, out, _ = self.run_cli("--once", "hub_status", "--stations", "2", "--dry-run")
        self.assertEqual(len(out.splitlines()), 1)

    def test_scenario_selection(self):
        serials = ["ST-90000001", "ST-90000002"]
        got = mock_tempest.parse_scenarios(["rain", "ST-90000002=storm"], serials)
        self.assertEqual(got, {"ST-90000001": "rain", "ST-90000002": "storm"})
        with self.assertRaises(ValueError):
            mock_tempest.parse_scenarios(["nope"], serials)
        with self.assertRaises(ValueError):
            mock_tempest.parse_scenarios(["ST-9=rain"], serials)

    def test_report_interval_stays_one_with_fast_interval(self):
        _, out, _ = self.run_cli("--once", "obs_st", "--interval", "10", "--dry-run")
        self.assertEqual(json.loads(out)["obs"][0][17], 1)

    def test_loop_schedule_and_duration(self):
        slept, clock = [], [0.0]

        def sleep(s):
            slept.append(s)
            clock[0] += s

        out, log = io.StringIO(), io.StringIO()
        mock_tempest.main(
            ["--dry-run", "--interval", "5", "--duration", "10", "--seed", "1"],
            now=lambda: 1588948614.0 + clock[0],
            clock=lambda: clock[0],
            sleep=sleep,
            out=out,
            log=log,
        )
        counts = {}
        for line in out.getvalue().splitlines():
            k = json.loads(line)["type"]
            counts[k] = counts.get(k, 0) + 1
        # t = 0, 5, 10 for obs; 0, 3, 6, 9 for rapid_wind; 0, 10 for hub_status
        self.assertEqual(
            counts, {"obs_st": 3, "device_status": 3, "rapid_wind": 4, "hub_status": 2}
        )
        self.assertEqual(len(log.getvalue().splitlines()), 3)
        self.assertAlmostEqual(sum(slept), 10)

    def test_ctrl_c_exits_cleanly(self):
        def boom(*_):
            raise KeyboardInterrupt

        out, log = io.StringIO(), io.StringIO()
        code = mock_tempest.main(
            ["--dry-run"], now=boom, clock=lambda: 0.0, out=out, log=log
        )
        self.assertEqual(code, 0)


if __name__ == "__main__":
    unittest.main()
