<!-- Copyright 2026 subn0iz3 -->

# <span style="color:#17BCF2">WeatherFlow Bridge</span>

<img alt="WeatherFlow Bridge" src="./images/header.png" width="240"/>

______________________________________________________________________

# <span style="color:#17BCF2">Overview</span>

The WeatherFlow Bridge listens for the UDP broadcasts a WeatherFlow Tempest hub
sends on the local network (port 50222) and passes each station's readings to
its WeatherFlow Station driver over a binding. No cloud account or internet
connection is needed for live readings.

With a WeatherFlow personal access token, the bridge also fetches the forecast
and NearCast rain totals from the WeatherFlow cloud and passes them to each
station. See [WeatherFlow Account](#weatherflow-account).

Add one WeatherFlow Bridge per project. It reports the hubs and devices it
hears, and can add and bind a WeatherFlow Station driver for each Tempest it
discovers.

> [!NOTE]
> Only Tempest stations are supported. Air and Sky devices are reported once in
> the bridge log as unsupported, and their data is ignored.

# <span style="color:#17BCF2">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Installer Setup](#installer-setup)
  - [Adding Station Drivers](#adding-station-drivers)
  - [Driver Properties](#driver-properties)
    - [Driver Settings](#driver-settings)
    - [WeatherFlow Account](#weatherflow-account)
    - [Status](#status)
  - [Driver Actions](#driver-actions)
  - [Variables](#variables)
  - [Station Bindings](#station-bindings)
- [Troubleshooting](#troubleshooting)
- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#17BCF2">System Requirements</span>

- Control4 OS 3.3+
- A WeatherFlow Tempest hub on the same network segment as the controller, so
  its UDP broadcasts on port 50222 reach the controller.
- For the forecast and NearCast rain (optional): internet access from the
  controller and a WeatherFlow personal access token for the account that owns
  the stations.

# <span style="color:#17BCF2">Installer Setup</span>

1. Add the WeatherFlow Bridge driver to the project.
1. Wait for the hub to broadcast. Within a minute, Hub Details shows the hub,
   and Station Count counts each Tempest it hears.
1. Run the **Add Station Drivers** action, or add WeatherFlow Station drivers by
   hand and bind each to a free Station binding of the bridge.
1. Optionally, enter a WeatherFlow personal access token in **Token** for the
   forecast and NearCast rain.
1. Optionally, add a WeatherFlow Display driver for each station and bind it to
   the station's `WeatherFlow Display` connection. It adds a weather page to
   Navigators, and needs the token for the forecast.

## Adding Station Drivers

The **Add Station Drivers** action adds one WeatherFlow Station driver for each
discovered Tempest that no bound station has claimed yet. It binds each new
station to the next free Station binding and sends it its serial. Running it
again adds nothing for stations that already have a driver.

## Driver Properties

### Driver Settings

#### Driver Status (read-only)

Shows `Listening (1 station)` or `Listening (N stations)`, where N is the number
of Tempest stations heard, or `Error: ...` when the bridge could not open UDP
port 50222.

#### Driver Version (read-only)

Displays the current version of the driver.

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug | 5 - Trace | 6 - Ultra \]

Sets the logging level. Default is `3 - Info`.

> [!TIP]
> To capture a log for a support request:
>
> 1. Set **Log Level** to `5 - Trace`.
> 1. Set **Log Mode** to `Print`.
> 1. Send the output from Composer's Lua tab as described under
>    [Support](#support).

#### Log Mode \[ **_Off_** | Print | Log | Print and Log \]

Sets the logging mode. Default is `Off`.

> [!WARNING]
> `Log` and `Print and Log` write to the controller's log files. Set it back to
> `Off` when you are done.

#### Automatic Updates \[ Off | **_On_** \]

Enables or disables automatic driver updates from GitHub releases. While it is
`On`, the bridge checks every 30 minutes and updates the WeatherFlow Bridge,
Station and Display drivers installed in the project. With several bridges in
the project, changing it on one changes it on all of them, and only one checks.

#### Update Channel \[ **_Production_** | Prerelease \]

Sets which releases automatic updates consider. `Prerelease` also takes
pre-release versions.

### WeatherFlow Account

To create a personal access token, sign in at
[tempestwx.com](https://tempestwx.com), open **Settings**, then **Data
Authorizations**, and choose **Create Token**. Use the account that owns the
stations.

#### Token

The WeatherFlow personal access token. The bridge stores it encrypted on the
controller and replaces what you typed with a mask, so the token is never shown
again. It is sent to WeatherFlow in an `Authorization` header, never in a URL,
and is never logged or sent to the station drivers. To change it, type the new
token over the mask. To remove it, clear the property: the cloud requests stop
and the stations show that the cloud is not configured.

Once a token is entered the bridge:

- looks up the account's stations at once, and then every 6 hours, and matches
  each local Tempest to the account by its serial;
- fetches each station's forecast every 30 minutes, and recomputes the next
  hour, Today and Tomorrow at the top of every hour;
- fetches each Tempest's NearCast rain for the last 6 hours every 15 minutes,
  and for the last 48 hours at start and once a day just after local midnight,
  so yesterday's total is complete.

A Tempest that is not in the token's account gets no cloud data; its station
shows that it is not in the WeatherFlow account.

#### Account Status (read-only)

- `Not configured`: no token is entered.
- `Connecting…`: a token was just entered, or the driver just started, and
  WeatherFlow hasn't answered yet.
- `Connected (N stations)`: the token works; N is the number of stations in the
  account.
- `Token rejected`: WeatherFlow refused the token. The bridge stops asking until
  the token changes.
- `Offline, retrying`: a request failed (no internet, or a WeatherFlow error).
  The bridge tries again later, waiting longer each time, up to 2 hours.
- `Rate limited, retrying`: WeatherFlow asked the bridge to slow down. It waits
  as long as WeatherFlow asks (at least a minute), or 30 minutes.

#### Last Cloud Update (read-only)

The controller's local time of the last successful cloud request.

> [!NOTE]
> Forecast and NearCast data from WeatherFlow-Tempest
> ([tempest.earth](https://tempest.earth)), provided for the personal use of the
> station's owner.

### Status

#### Listening Port (read-only)

The UDP port the bridge listens on for hub broadcasts: `50222`.

#### Hub Online, Hub Count, Station Count (read-only)

The [variables](#variables) of the same names. `Hub Online` shows `Yes` or `No`.

### Hub Details

The details of one hub: the first online hub in serial order, or the first hub
when none is online. Most installations have one hub. They are refreshed every
30 seconds and show `-` until known.

#### Hub Serial, Hub Status, Hub IP, Hub Firmware, Hub RSSI, Hub Uptime, Hub Last Reset (read-only)

- **Hub Serial**: the hub shown, such as `HB-00013030`.
- **Hub Status**: `Online` (it reported status in the last minute) or `Offline`.
- **Hub IP**: the IPv4 address it broadcasts from.
- **Hub Firmware**: its firmware revision.
- **Hub RSSI**: its Wi-Fi signal strength, such as `-62 dBm`.
- **Hub Uptime**: such as `6d 7h 25m`.
- **Hub Last Reset**: why it last restarted, such as `POR (power on)`. Several
  reasons are separated by commas. The reasons are `BOR` brownout, `PIN` pin
  reset, `POR` power on, `SFT` software, `WDG` watchdog, `WWD` window watchdog,
  `LPW` low-power and `HRDFLT` hard fault.

## Driver Actions

#### Update Drivers

Updates the WeatherFlow drivers installed in the project from the latest release
on GitHub, even if they are already up to date.

#### Add Station Drivers

Adds and binds a WeatherFlow Station driver for each discovered Tempest that has
none. See [Adding Station Drivers](#adding-station-drivers).

## Variables

| Variable        | Type   | Description                           |
| --------------- | ------ | ------------------------------------- |
| `Hub Online`    | BOOL   | True when any hub is online.          |
| `Hub Count`     | NUMBER | The number of hubs heard.             |
| `Station Count` | NUMBER | The number of Tempest stations heard. |

Each variable also shows as the read-only property of the same name.

## Station Bindings

The bridge has 16 Station bindings, `Station 1` to `Station 16`, so it serves at
most 16 stations. Any station driver can be bound to any of them: each station
tells the bridge which serial it wants.

If two bound stations select the same serial, the one with the lower device id
receives the data and the other shows `Duplicate serial`.

# <span style="color:#17BCF2">Troubleshooting</span>

- **No hub or stations listed**: the controller must be on the same subnet
  (broadcast domain) as the hub. The hub broadcasts on UDP port 50222, which is
  not routed across subnets or VLANs, and must not be blocked by a firewall.
- **Air or Sky devices**: not supported. The bridge logs a warning naming each
  one the first time it hears it, and ignores its data.
- **A station's status**: see the WeatherFlow Station driver's documentation.
- **Account Status shows `Token rejected`**: the token was deleted or mistyped.
  Create a new one and enter it in **Token**.
- **Account Status shows `Offline, retrying`**: the controller can't reach
  `swd.weatherflow.com` over HTTPS. Live readings keep working.
- **Driver Status shows `Error: UDP port 50222 is in use`**: another driver on
  the controller already holds UDP port 50222, for example a second WeatherFlow
  bridge or another WeatherFlow driver. Remove or disable it. The bridge tries
  again every 30 seconds and recovers on its own once the port is free.

# <span style="color:#17BCF2">Support</span>

If you have any questions or issues, you can file an issue on GitHub:

https://github.com/subn0iz3/control4-tempest/issues

> Include the driver version and the controller's OS version in the issue.

# <span style="color:#109EFF">Changelog</span>

<!--
Template for a new release entry (copy below the heading, fill in, uncomment):

## v[Version] - YYYY-MM-DD

### Added
- Added

### Fixed
- Fixed

### Changed
- Changed

### Removed
- Removed
-->

## Unreleased

### Added

- WeatherFlow Bridge driver: listens for Tempest hub UDP broadcasts (port 50222)
  and routes observations to station drivers

- WeatherFlow Station driver: variables, events and conditionals for one
  Tempest, including `Rain Last 24 Hours` and `Rain Yesterday`, with Imperial or
  Metric units. Each reading also shows, with its unit, as a read-only property,
  alongside station info such as Model, Hub IP and Station RSSI

- WeatherFlow Bridge: Listening Port, hub IP addresses, and `Hub Online`,
  `Hub Count` and `Station Count` as variables and properties

- WeatherFlow Bridge: a Hub Details section shows one hub's serial, status, IP,
  firmware, RSSI, uptime and last reset (decoded). It shows the first online
  hub, or the first hub when none is online

- WeatherFlow Bridge: `Automatic Updates` (default On) and `Update Channel` keep
  the WeatherFlow drivers up to date from GitHub releases, and the
  `Update Drivers` action updates them now

- WeatherFlow Bridge: Air, Sky and other unsupported devices are logged once
  each as a warning

- WeatherFlow Station: the `Units` property gains `Project`, which follows the
  project's temperature scale. It is the default

- WeatherFlow Station: a `WeatherFlow Display` connection feeds the WeatherFlow
  Display driver

- Documentation for the Bridge and Station drivers

- The Bridge and Station drivers declare a self proxy with their own device
  icons, so Composer names and shows them properly

- Forecast: with a WeatherFlow personal access token on the bridge, each station
  shows the next hour, Today and Tomorrow forecast (temperature, rain chance,
  conditions, and for Today and Tomorrow an estimated expected rain) as
  variables and read-only properties, with `Forecast Status` and `Cloud Data`.
  The forecast variables go empty when there is no current forecast

- NearCast rain: the `Rain Source` property (default `NearCast`) chooses whether
  `Rain Last Hour`, `Rain Today`, `Rain Last 24 Hours` and `Rain Yesterday` use
  WeatherFlow's NearCast totals or the station's own sensor, falling back to the
  local totals when NearCast is unavailable

- Bridge `Token` and `Account Status` properties; the token is stored encrypted,
  sent in a request header and never logged

- WeatherFlow Display driver: an Experience button that opens a weather page for
  one station (current readings, the next 48 hours and 10 days) on T3/T4 and in
  the Control4 apps. The icon follows the current hour's forecast, and the page
  says when the station is missing or offline or the forecast is unavailable

- Documentation for the Display driver

### Removed

- Template example driver
