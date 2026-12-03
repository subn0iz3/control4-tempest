#!/usr/bin/env python3
"""Builders for WeatherFlow Tempest UDP v171 broadcast packets, the test fixtures made from them, and a mock hub CLI."""

import argparse
import json
import math
import random
import socket
import sys
import time
from pathlib import Path

SERIAL = "ST-00000512"
HUB = "HB-00013030"
EPOCH = 1588948614

# The v171 obs_st example row; slot 7 is air temperature, slot 8 relative humidity.
OBS_ST_ROW = [
    EPOCH,
    0.18,
    0.22,
    0.27,
    144,
    6,
    1017.57,
    22.37,
    50.26,
    328,
    0.03,
    3,
    0.0,
    0,
    0,
    0,
    2.410,
    1,
]

# Lightning disturber (bit 2) + RH failed (bit 5), 0b000100100.
SENSOR_STATUS = 0b000100100


def obs_st(serial, hub, t, row=None, firmware_revision=129, **fields):
    """An obs_st packet. `row` replaces the default 18-slot observation; `fields` override top-level keys."""
    obs = list(OBS_ST_ROW if row is None else row)
    assert len(obs) == 18, f"obs_st row needs 18 slots, got {len(obs)}"
    obs[0] = t
    packet = {
        "serial_number": serial,
        "type": "obs_st",
        "hub_sn": hub,
        "obs": [obs],
        "firmware_revision": firmware_revision,
    }
    packet.update(fields)
    return packet


def rapid_wind(serial, hub, t, speed, direction):
    return {
        "serial_number": serial,
        "type": "rapid_wind",
        "hub_sn": hub,
        "ob": [t, speed, direction],
    }


def evt_precip(serial, hub, t):
    return {"serial_number": serial, "type": "evt_precip", "hub_sn": hub, "evt": [t]}


def evt_strike(serial, hub, t, distance_km, energy):
    return {
        "serial_number": serial,
        "type": "evt_strike",
        "hub_sn": hub,
        "evt": [t, distance_km, energy],
    }


def device_status(serial, hub, t, uptime, voltage, rssi, hub_rssi, sensor_status):
    return {
        "serial_number": serial,
        "type": "device_status",
        "hub_sn": hub,
        "timestamp": t,
        "uptime": uptime,
        "voltage": voltage,
        "firmware_revision": 129,
        "rssi": rssi,
        "hub_rssi": hub_rssi,
        "sensor_status": sensor_status,
        "debug": 0,
    }


def hub_status(hub, t, uptime, rssi, reset_flags, seq):
    return {
        "serial_number": hub,
        "type": "hub_status",
        "firmware_revision": "35",
        "uptime": uptime,
        "rssi": rssi,
        "timestamp": t,
        "reset_flags": reset_flags,
        "seq": seq,
        "fs": [1, 0, 15675411, 524288],
        "radio_stats": [2, 1, 0, 3, 2839],
        "mqtt_stats": [1, 0],
    }


def obs_air(serial, hub, t):
    """A minimal Air observation, only for exercising the unsupported-device path."""
    return {
        "serial_number": serial,
        "type": "obs_air",
        "hub_sn": hub,
        "obs": [[t, 1017.57, 22.37, 50, 0, 0, 3.46, 1]],
        "firmware_revision": 17,
    }


def fixtures():
    """The fixture name -> packet map; every packet is deterministic."""
    nulls_row = list(OBS_ST_ROW)
    nulls_row[7] = None
    nulls_row[8] = None
    return {
        "obs_st": obs_st(SERIAL, HUB, EPOCH),
        "obs_st_nulls": obs_st(SERIAL, HUB, EPOCH, row=nulls_row),
        "rapid_wind": rapid_wind(SERIAL, HUB, EPOCH, 2.3, 128),
        "evt_precip": evt_precip(SERIAL, HUB, EPOCH),
        "evt_strike": evt_strike(SERIAL, HUB, EPOCH, 27, 3848),
        "device_status": device_status(
            SERIAL, HUB, EPOCH, 2189, 3.50, -17, -87, SENSOR_STATUS
        ),
        "hub_status": hub_status(HUB, EPOCH, 1670133, -62, "BOR,PIN,POR", 2),
        "obs_air": obs_air("AR-00004049", HUB, EPOCH),
    }


def encode(packet):
    """The packet's wire bytes: compact JSON plus a newline, so output is stable."""
    return (json.dumps(packet, separators=(",", ":")) + "\n").encode()


def write_fixtures(directory):
    """Write each fixture as <name>.json under directory; return the file names written."""
    out = Path(directory)
    out.mkdir(parents=True, exist_ok=True)
    names = []
    for name, packet in fixtures().items():
        (out / f"{name}.json").write_bytes(encode(packet))
        names.append(f"{name}.json")
    return names


# ---------------------------------------------------------------------------
# Scenarios
# ---------------------------------------------------------------------------

UDP_PORT = 50222
RAPID_PERIOD = 3
HUB_PERIOD = 10
STRIKE_DISTANCES = (1, 5, 6, 8, 10, 12, 14, 17, 20, 24, 27, 31, 34, 37, 40)
FAULT_CYCLE = (36, 64, 0x8000)


class StationState:
    """Everything a scenario remembers about one station; the rng is the only source of randomness."""

    def __init__(self, serial, hub, rng):
        self.serial = serial
        self.hub = hub
        self.rng = rng
        self.n = 0  # obs ticks so far, 1-based once tick has run
        self.epoch = None  # epoch of the latest obs tick
        self.direction = rng.randint(0, 359)
        self.next_strike = None
        self.strikes = 0
        self.last_distance = 0


class Scenario:
    """Base behavior is `calm`. tick() runs once per obs interval, fast() every RAPID_PERIOD seconds."""

    name = "calm"
    rain = 0.0  # mm in the last minute
    precip_type = 0

    def epoch(self, state, t):
        return t

    def silent(self, state):
        return False

    def weather(self, state):
        """temp, rh, lull, avg, gust, uv, solar; calm sine curves."""
        phase = 2 * math.pi * state.n / 60
        avg = 1.5 + 1.4 * math.sin(phase)
        return {
            "temp": 21 + 3 * math.sin(phase),
            "rh": 50 + 10 * math.sin(phase + 1),
            "lull": max(0.0, avg - 0.5),
            "avg": avg,
            "gust": min(3.0, avg + 0.5),
            "uv": 3.0,
            "solar": 300,
        }

    def rapid_speed(self, state):
        return state.rng.uniform(0, 3)

    def sensor_status(self, state):
        return 0

    def precip_for(self, state):
        return self.precip_type

    def strike_fields(self, state):
        return (state.last_distance, state.strikes) if state.strikes else (0, 0)

    def fast_epoch(self, state, t):
        return t

    def obs_events(self, state, ep):
        return []

    def fast_events(self, state, ep):
        return []

    def tick(self, state, t):
        state.n += 1
        state.epoch = ep = self.epoch(state, t)
        if self.silent(state):
            return []
        w = self.weather(state)
        row = list(OBS_ST_ROW)
        row[1], row[2], row[3] = (
            round(w["lull"], 2),
            round(w["avg"], 2),
            round(w["gust"], 2),
        )
        row[4] = state.direction
        row[7], row[8] = round(w["temp"], 2), round(w["rh"], 1)
        row[9] = int(w["solar"] * 120)
        row[10], row[11] = round(w["uv"], 2), w["solar"]
        row[12] = self.rain
        row[13] = self.precip_for(state)
        row[14], row[15] = self.strike_fields(state)
        state.strikes = 0
        packets = [obs_st(state.serial, state.hub, ep, row=row)]
        packets += self.obs_events(state, ep)
        uptime = 1000 + 60 * state.n
        packets.append(
            device_status(
                state.serial,
                state.hub,
                ep,
                uptime,
                3.5,
                -17,
                -87,
                self.sensor_status(state),
            )
        )
        return packets

    def fast(self, state, t):
        if state.n == 0 or self.silent(state):
            return []
        ep = self.fast_epoch(state, t)
        state.direction = (state.direction + state.rng.randint(-5, 5)) % 360
        packets = [
            rapid_wind(
                state.serial,
                state.hub,
                ep,
                round(self.rapid_speed(state), 2),
                state.direction,
            )
        ]
        return packets + self.fast_events(state, ep)


class Rain(Scenario):
    name = "rain"
    rain = 0.2
    precip_type = 1

    def obs_events(self, state, ep):
        return [evt_precip(state.serial, state.hub, ep)] if state.n == 1 else []


class Hail(Scenario):
    name = "hail"
    rain = 0.2

    def precip_for(self, state):
        return 2 if state.n % 2 else 3


class Storm(Scenario):
    name = "storm"
    rain = 0.5
    precip_type = 1

    def weather(self, state):
        rng = state.rng
        return {
            "temp": 16.0,
            "rh": 90.0,
            "lull": rng.uniform(8, 12),
            "avg": rng.uniform(12, 15),
            "gust": rng.uniform(15, 25),
            "uv": 0.5,
            "solar": 50,
        }

    def rapid_speed(self, state):
        return state.rng.uniform(10, 25)

    def strike_fields(self, state):
        return state.last_distance or state.rng.choice(STRIKE_DISTANCES), max(
            1, state.strikes
        )

    def fast_events(self, state, ep):
        rng = state.rng
        if state.next_strike is None:
            state.next_strike = ep + rng.randint(20, 40)
        events = []
        while state.next_strike <= ep:
            dist = rng.choice(STRIKE_DISTANCES)
            events.append(
                evt_strike(
                    state.serial,
                    state.hub,
                    state.next_strike,
                    dist,
                    rng.randint(500, 9000),
                )
            )
            state.strikes += 1
            state.last_distance = dist
            state.next_strike += rng.randint(20, 40)
        return events


class HighUv(Scenario):
    name = "high-uv"

    def weather(self, state):
        w = super().weather(state)
        w["uv"] = 10 + math.sin(2 * math.pi * state.n / 60)
        w["solar"] = 950 + int(40 * math.sin(2 * math.pi * state.n / 60))
        return w


class Offline(Scenario):
    name = "offline"

    def silent(self, state):
        return 3 <= state.n <= 7


class Faults(Scenario):
    name = "faults"

    def sensor_status(self, state):
        return FAULT_CYCLE[(state.n - 1) % len(FAULT_CYCLE)]


class Midnight(Scenario):
    name = "midnight"
    rain = 0.2
    precip_type = 1

    def epoch(self, state, t):
        if state.epoch is None:
            lt = time.localtime(t)
            midnight = time.mktime(
                (lt.tm_year, lt.tm_mon, lt.tm_mday + 1, 0, 0, 0, 0, 0, -1)
            )
            return int(midnight) - 3 * 60
        return state.epoch + 60

    def fast_epoch(self, state, t):
        return state.epoch


class Flaky(Scenario):
    """Storm-like traffic (it has events) through a lossy, duplicating, reordering link."""

    name = "flaky"

    def __init__(self):
        self.inner = Storm()

    def _mangle(self, state, packets):
        rng = state.rng
        out = []
        for packet in packets:
            if packet["type"].startswith("evt_") and rng.random() < 0.10:
                packet = dict(
                    packet,
                    evt=[packet["evt"][0] - rng.randint(30, 3600)] + packet["evt"][1:],
                )
            if rng.random() < 0.20:
                continue
            out.append(packet)
            if rng.random() < 0.10:
                out.append(packet)
        return out

    def tick(self, state, t):
        return self._mangle(state, self.inner.tick(state, t))

    def fast(self, state, t):
        return self._mangle(state, self.inner.fast(state, t))


SCENARIOS = {
    cls.name: cls
    for cls in (Scenario, Rain, Hail, Storm, HighUv, Offline, Flaky, Faults, Midnight)
}


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

PACKET_TYPES = (
    "obs_st",
    "rapid_wind",
    "evt_precip",
    "evt_strike",
    "device_status",
    "hub_status",
    "obs_air",
)


def station_serial(i):
    return f"ST-{90000000 + i:08d}"


def parse_scenarios(specs, serials):
    """Map each serial to a scenario name: bare NAME is the default for all, SERIAL=NAME is per station."""
    default, per = "calm", {}
    for spec in specs or []:
        serial, sep, name = spec.rpartition("=")
        if name not in SCENARIOS:
            raise ValueError(
                f"unknown scenario {name!r}; choose from {', '.join(SCENARIOS)}"
            )
        if sep:
            if serial not in serials:
                raise ValueError(
                    f"unknown station {serial!r}; stations are {', '.join(serials)}"
                )
            per[serial] = name
        else:
            default = name
    return {s: per.get(s, default) for s in serials}


def build_parser():
    p = argparse.ArgumentParser(
        prog="mock-tempest",
        description="Broadcast fake Tempest hub UDP packets (port 50222) for driver testing.",
    )
    p.add_argument(
        "--stations",
        type=int,
        default=1,
        help="number of stations ST-90000001... (default 1)",
    )
    p.add_argument(
        "--scenario",
        action="append",
        metavar="[SERIAL=]NAME",
        help=f"scenario for all stations, or SERIAL=NAME for one; repeatable. Names: {', '.join(SCENARIOS)}",
    )
    p.add_argument(
        "--interval",
        type=float,
        default=60,
        help="seconds between obs_st/device_status (default 60). Only the send period changes: the obs_st "
        "Report Interval field stays 1 minute, as on a real Tempest.",
    )
    p.add_argument(
        "--broadcast",
        default="255.255.255.255",
        help="destination address (default 255.255.255.255)",
    )
    p.add_argument(
        "--seed", type=int, default=None, help="random seed, for repeatable runs"
    )
    p.add_argument(
        "--once",
        choices=PACKET_TYPES,
        metavar="TYPE",
        help=f"send one packet per station and exit: {', '.join(PACKET_TYPES)}",
    )
    p.add_argument(
        "--duration", type=float, default=None, help="stop after this many seconds"
    )
    p.add_argument(
        "--dry-run",
        action="store_true",
        help="print each packet as JSON instead of sending",
    )
    return p


def make_senders(args, out):
    """(send(packet), close()); the dry-run sender prints, the real one broadcasts from an unbound socket."""
    if args.dry_run:
        return (lambda packet: out.write(encode(packet).decode())), (lambda: None)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    dest = (args.broadcast, UDP_PORT)
    return (lambda packet: sock.sendto(encode(packet).rstrip(b"\n"), dest)), sock.close


def once_packets(kind, stations, hub, now, rng):
    """One packet of `kind` per station (or the one hub for hub_status)."""
    t = int(now())
    if kind == "hub_status":
        return [hub_status(hub, t, 1000, -62, "POR", 1)]
    packets = []
    for serial, state, scenario in stations:
        if kind == "evt_precip":
            packets.append(evt_precip(serial, hub, t))
        elif kind == "evt_strike":
            packets.append(
                evt_strike(
                    serial, hub, t, rng.choice(STRIKE_DISTANCES), rng.randint(500, 9000)
                )
            )
        elif kind == "obs_air":
            packets.append(obs_air(serial, hub, t))
        else:
            made = scenario.tick(state, t)
            if kind == "rapid_wind":
                made = scenario.fast(state, t)
            packets += [p for p in made if p["type"] == kind]
    return packets


def main(
    argv=None, now=time.time, clock=time.monotonic, sleep=time.sleep, out=None, log=None
):
    out = out or sys.stdout
    log = log or sys.stderr
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.stations < 1:
        parser.error("--stations must be at least 1")
    if args.interval <= 0:
        parser.error("--interval must be positive")
    serials = [station_serial(i) for i in range(1, args.stations + 1)]
    hub = "HB-90000001"
    try:
        names = parse_scenarios(args.scenario, serials)
    except ValueError as exc:
        parser.error(str(exc))
    stations = []
    for i, serial in enumerate(serials, 1):
        rng = random.Random(None if args.seed is None else f"{args.seed}-{i}")
        stations.append(
            (serial, StationState(serial, hub, rng), SCENARIOS[names[serial]]())
        )
    send, close = make_senders(args, out)
    try:
        if args.once:
            rng = random.Random(args.seed)
            for packet in once_packets(args.once, stations, hub, now, rng):
                send(packet)
            return 0
        run(args, stations, hub, send, now, clock, sleep, log)
    except KeyboardInterrupt:
        print("stopped", file=log)
    finally:
        close()
    return 0


def run(args, stations, hub, send, now, clock, sleep, log):
    """Simple scheduler: obs every --interval, rapid_wind every 3 s, hub_status every 10 s."""
    start = clock()
    due = {"obs": 0.0, "rapid": 0.0, "hub": 0.0}
    period = {"obs": args.interval, "rapid": RAPID_PERIOD, "hub": HUB_PERIOD}
    counts = {}
    seq = 0
    while True:
        kind = min(due, key=lambda k: (due[k], k != "obs"))
        if args.duration is not None and due[kind] > args.duration:
            break
        wait = start + due[kind] - clock()
        if wait > 0:
            sleep(wait)
        t = int(now())
        if kind == "hub":
            seq += 1
            packets = [hub_status(hub, t, 1000 + int(due[kind]), -62, "POR", seq)]
        else:
            packets = []
            for _serial, state, scenario in stations:
                packets += (
                    scenario.tick(state, t)
                    if kind == "obs"
                    else scenario.fast(state, t)
                )
        for packet in packets:
            send(packet)
            counts[packet["type"]] = counts.get(packet["type"], 0) + 1
        if kind == "obs":
            summary = (
                " ".join(f"{k}x{v}" for k, v in sorted(counts.items()))
                or "nothing sent"
            )
            print(
                f"[{time.strftime('%H:%M:%S', time.localtime(t))}] {summary}", file=log
            )
            counts = {}
        due[kind] += period[kind]
    return 0


if __name__ == "__main__":
    sys.exit(main())
