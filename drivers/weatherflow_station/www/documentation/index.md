<!-- Copyright 2026 subn0iz3 -->

<style>
@media print {
   .noprint {
      visibility: hidden;
      display: none;
   }
   * {
        -webkit-print-color-adjust: exact;
        print-color-adjust: exact;
    }
}
</style>

# <span style="color:#17BCF2">WeatherFlow Station</span>

<img alt="WeatherFlow Station" src="./images/header.png" width="240"/>

______________________________________________________________________

# <span style="color:#17BCF2">Overview</span>

The WeatherFlow Station driver shows the readings of one WeatherFlow Tempest
station as Control4 variables, events and conditionals. It gets its data from
the WeatherFlow Bridge driver, which listens to the hub on the local network. No
cloud account or internet connection is needed for live readings.

When the bridge has a WeatherFlow token, the station also shows the forecast
(the next hour, Today and Tomorrow) and WeatherFlow's NearCast rain totals. See
[Forecast](#forecast) and [Rain Source](#rain-source).

Add one WeatherFlow Station driver per Tempest and bind it to the bridge. Its
variables, events and conditionals have plain names, so programming reads, for
example, "when _Backyard_ Rain Start".

# <span style="color:#17BCF2">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Installer Setup](#installer-setup)
  - [Driver Properties](#driver-properties)
    - [Driver Settings](#driver-settings)
    - [Station](#station)
    - [Readings](#readings)
    - [Rain Source](#rain-source)
    - [Forecast](#forecast)
    - [Station Info](#station-info)
  - [Variables](#variables)
  - [Forecast Variables](#forecast-variables)
  - [Events](#events)
  - [Conditionals](#conditionals)
  - [Irrigation Example](#irrigation-example)
- [Troubleshooting](#troubleshooting)
- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#17BCF2">System Requirements</span>

- Control4 OS 3.3+
- The WeatherFlow Bridge driver in the same project.

# <span style="color:#17BCF2">Installer Setup</span>

1. Run the bridge's **Add Station Drivers** action, which adds, binds and sets
   up one station driver per Tempest it hears. Or:
1. Add a WeatherFlow Station driver by hand and bind its `WeatherFlow Bridge`
   connection to a free Station binding of the bridge.
1. Pick the station in **Station Serial**.
1. Optionally, bind the `WeatherFlow Display` connection to a WeatherFlow
   Display driver. While it is bound, the station sends it the readings and asks
   the bridge for the full forecast.

## Driver Properties

### Driver Settings

#### Driver Status (read-only)

| Status                        | Meaning                                                                                                     |
| ----------------------------- | ----------------------------------------------------------------------------------------------------------- |
| `Not connected to bridge`     | The `WeatherFlow Bridge` connection is not bound.                                                           |
| `Select a station`            | No **Station Serial** is selected.                                                                          |
| `Duplicate serial`            | Another station driver has selected the same serial; that one, with the lower device id, receives the data. |
| `Waiting for data`            | No observation has arrived since the driver started.                                                        |
| `Online`                      | Observations are arriving.                                                                                  |
| `Offline (no data for N min)` | No observation has arrived for three report intervals (about 3 minutes).                                    |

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

### Station

#### Station Serial

The Tempest this driver shows, chosen from the stations the bridge has heard.
Empty means no station is selected. The bridge's **Add Station Drivers** action
fills it in for the drivers it adds. Choosing a different station clears the
rain and lightning totals, the online state, NearCast rain and the forecast. The
other readings keep the previous station's values until the new station's first
observation.

#### Units \[ **_Project_** | Imperial | Metric \]

The units of the variables and readings. `Project` follows the Control4
project's temperature scale: Metric for Celsius, Imperial otherwise. Default is
`Project`. Changing it rewrites every variable and reading at once. The bridge
also fetches the forecast again in these units, so its temperatures and wind
speeds match the WeatherFlow app's whole numbers.

### Readings

The **Current Conditions**, **Wind**, **Rain** and **Lightning** sections show
each [variable](#variables) as a read-only property of the same name, with its
unit, for example `72.3 °F` or `1017.6 mb`. `Raining`, `Hailing` and `Online`
show `Yes` or `No`. A reading is empty until the station first reports it.

### Rain Source

#### Rain Source \[ **_NearCast_** | Local Station \]

Which rain totals feed the `Rain Last Hour`, `Rain Today`, `Rain Last 24 Hours`
and `Rain Yesterday` variables. Default is `NearCast`. Changing it rewrites the
four variables at once; their names never change, so programming keeps working.

- `NearCast`: WeatherFlow's estimate, combining the Tempest's own reading with
  radar, rain gauges and nearby Tempests. It is the figure the Tempest app
  shows.
- `Local Station`: the totals from the station's own rain sensor.

The two can differ a lot for the same storm. Both are shown side by side, so you
can compare them with a gauge of your own and choose.

NearCast needs a token on the bridge and a Tempest in that WeatherFlow account.
While NearCast data is missing or more than an hour old (no token, no internet,
or the station is not in the account), the four variables use the local totals
instead. A variable whose source has no total yet (for example, before the
station's first observation) is empty rather than showing the other source's.

`Raining`, `Rain Rate`, `Precipitation Type` and the `Rain Start` event always
come from the station itself, for an instant response.

All of the following are read-only:

| Property                                                                                                   | Description                                                                                 |
| ---------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------- |
| `Rain Source In Use`                                                                                       | `NearCast`, `Local Station`, or `Local Station (NearCast unavailable)` while it falls back. |
| `NearCast Rain Last Hour`, `NearCast Rain Today`, `NearCast Rain Last 24 Hours`, `NearCast Rain Yesterday` | The last NearCast totals from the bridge, kept across a restart.                            |
| `Local Rain Last Hour`, `Local Rain Today`, `Local Rain Last 24 Hours`, `Local Rain Yesterday`             | The station's own totals.                                                                   |

### Forecast

Each [forecast variable](#forecast-variables) also shows, with its unit, as the
read-only property of the same name. Also read-only:

| Property          | Description                                                                                                                                                                                                 |
| ----------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Forecast Status` | `OK`, or `Stale since <time>` once the forecast is more than 3 hours old. A stale forecast blanks every forecast variable (see below).                                                                      |
| `Cloud Data`      | `OK`, `Not configured` (no token on the bridge), `Not in WeatherFlow account` (the token's account does not have this Tempest), or the bridge's error, for example `Token rejected` or `Offline, retrying`. |

> [!NOTE]
> Forecast and NearCast data from WeatherFlow-Tempest
> ([tempest.earth](https://tempest.earth)), provided for the personal use of the
> station's owner.

### Station Info

All read-only.

| Property        | Description                                                      |
| --------------- | ---------------------------------------------------------------- |
| `Model`         | Always `Tempest`.                                                |
| `Firmware`      | The station's firmware revision.                                 |
| `Hub Serial`    | The hub the station reports through.                             |
| `Hub IP`        | The IPv4 address the hub broadcasts from.                        |
| `Station RSSI`  | The station's signal strength at the hub, in dBm.                |
| `Hub RSSI`      | The hub's signal strength at the station, in dBm.                |
| `Battery`       | The battery voltage, as the `Battery` variable.                  |
| `Uptime`        | Time since the station last restarted.                           |
| `Sensor Status` | Sensor faults, for example `lightning disturber, wind failed`.   |
| `Online`        | `Yes` while observations are arriving, as the `Online` variable. |
| `Last Update`   | The time of the last observation, as the `Last Update` variable. |

## Variables

| Variable               | Type   | Imperial | Metric | Description                                                  |
| ---------------------- | ------ | -------- | ------ | ------------------------------------------------------------ |
| `Temperature`          | NUMBER | °F       | °C     | Air temperature.                                             |
| `Feels Like`           | NUMBER | °F       | °C     | Heat index or wind chill where they apply, else temperature. |
| `Dew Point`            | NUMBER | °F       | °C     | Dew point.                                                   |
| `Humidity`             | NUMBER | %        | %      | Relative humidity.                                           |
| `Pressure`             | NUMBER | inHg     | mb     | Station pressure.                                            |
| `Brightness`           | NUMBER | lux      | lux    | Illuminance.                                                 |
| `UV Index`             | NUMBER |          |        | UV index.                                                    |
| `Solar Radiation`      | NUMBER | W/m²     | W/m²   | Solar radiation.                                             |
| `Wind Average`         | NUMBER | mph      | m/s    | Average wind over the report interval.                       |
| `Wind Gust`            | NUMBER | mph      | m/s    | Wind gust over the report interval.                          |
| `Wind Speed`           | NUMBER | mph      | m/s    | Live wind speed, about every 3 seconds when it changes.      |
| `Wind Direction`       | NUMBER | °        | °      | Wind direction.                                              |
| `Wind Cardinal`        | STRING |          |        | Wind direction as N, NNE, NE, ...                            |
| `Rain Rate`            | NUMBER | in/h     | mm/h   | Rain in the last minute, as an hourly rate.                  |
| `Rain Last Hour`       | NUMBER | in       | mm     | Rain in the last 60 minutes.                                 |
| `Rain Today`           | NUMBER | in       | mm     | Rain since local midnight.                                   |
| `Rain Last 24 Hours`   | NUMBER | in       | mm     | Rain in the last 24 hours.                                   |
| `Rain Yesterday`       | NUMBER | in       | mm     | Rain yesterday; 0 when there is no data for yesterday.       |
| `Precipitation Type`   | STRING |          |        | `None`, `Rain`, `Hail` or `Rain and Hail`.                   |
| `Raining`              | BOOL   |          |        | True while it rains.                                         |
| `Hailing`              | BOOL   |          |        | True while it hails.                                         |
| `Last Strike Distance` | NUMBER | mi       | km     | Distance of the last lightning strike.                       |
| `Last Strike Time`     | STRING |          |        | Time of the last lightning strike.                           |
| `Strikes Last Hour`    | NUMBER |          |        | Lightning strikes in the last hour.                          |
| `Strikes Last 3 Hours` | NUMBER |          |        | Lightning strikes in the last 3 hours.                       |
| `Battery`              | NUMBER | V        | V      | Battery voltage.                                             |
| `Online`               | BOOL   |          |        | True while observations are arriving.                        |
| `Last Update`          | STRING |          |        | Time of the last observation.                                |

Each variable also shows, with its unit, as the read-only property of the same
name.

The rain and lightning totals are saved, so a controller restart keeps them. The
four main rain variables follow [Rain Source](#rain-source).

## Forecast Variables

They are empty until the bridge sends the first forecast. A value the forecast
does not give is empty. They also go empty, rather than keep an old forecast,
when there is no current forecast:

- every forecast variable once the forecast is more than 3 hours old (for
  example, no internet), until a new one arrives;
- the Today and Tomorrow variables after local midnight, until the bridge sends
  the forecast again (it does at the top of every hour), so they never describe
  the wrong day;
- every forecast variable while `Cloud Data` is `Not configured` or
  `Not in WeatherFlow account`.

`Forecast Updated` always shows when the last forecast was fetched. An empty
`Today Rain Chance` means there is no current forecast.

| Variable                  | Type   | Imperial | Metric | Description                                                            |
| ------------------------- | ------ | -------- | ------ | ---------------------------------------------------------------------- |
| `Forecast Temperature`    | NUMBER | °F       | °C     | Next hour: air temperature.                                            |
| `Forecast Feels Like`     | NUMBER | °F       | °C     | Next hour: feels-like temperature.                                     |
| `Forecast Rain Chance`    | NUMBER | %        | %      | Next hour: chance of rain.                                             |
| `Forecast Humidity`       | NUMBER | %        | %      | Next hour: relative humidity.                                          |
| `Forecast Pressure`       | NUMBER | inHg     | mb     | Next hour: station pressure.                                           |
| `Forecast UV`             | NUMBER |          |        | Next hour: UV index.                                                   |
| `Forecast Wind Average`   | NUMBER | mph      | m/s    | Next hour: average wind.                                               |
| `Forecast Wind Direction` | NUMBER | °        | °      | Next hour: wind direction.                                             |
| `Forecast Conditions`     | STRING |          |        | Next hour: conditions, for example `Partly Cloudy`.                    |
| `Today High`              | NUMBER | °F       | °C     | Today's high.                                                          |
| `Today Low`               | NUMBER | °F       | °C     | Today's low.                                                           |
| `Today Rain Chance`       | NUMBER | %        | %      | Today's chance of rain.                                                |
| `Today Rain Type`         | STRING |          |        | `Rain`, `Snow`, `Sleet`, `Storm`, or `None`.                           |
| `Today Conditions`        | STRING |          |        | Today's conditions.                                                    |
| `Today Expected Rain`     | NUMBER | in       | mm     | An estimate: the forecast's hourly rain summed over the rest of today. |
| `Tomorrow High`           | NUMBER | °F       | °C     | Tomorrow's high.                                                       |
| `Tomorrow Low`            | NUMBER | °F       | °C     | Tomorrow's low.                                                        |
| `Tomorrow Rain Chance`    | NUMBER | %        | %      | Tomorrow's chance of rain.                                             |
| `Tomorrow Rain Type`      | STRING |          |        | `Rain`, `Snow`, `Sleet`, `Storm`, or `None`.                           |
| `Tomorrow Conditions`     | STRING |          |        | Tomorrow's conditions.                                                 |
| `Tomorrow Expected Rain`  | NUMBER | in       | mm     | An estimate: the forecast's hourly rain summed over all of tomorrow.   |
| `Forecast Updated`        | STRING |          |        | The controller's local time the forecast was fetched.                  |

"Today" and "Tomorrow" follow the controller's time zone, which is assumed to be
the station's. The next hour is recomputed every hour from the last forecast.

## Events

| Event              | Fires when                                                   |
| ------------------ | ------------------------------------------------------------ |
| `Rain Start`       | The station reports that rain has started.                   |
| `Lightning Strike` | The station detects a lightning strike.                      |
| `Station Offline`  | No observation has arrived for three report intervals.       |
| `Station Online`   | The first observation arrives after the station was offline. |

## Conditionals

| Conditional  | True when                  |
| ------------ | -------------------------- |
| `Is Raining` | It is raining.             |
| `Is Hailing` | It is hailing.             |
| `Is Online`  | Observations are arriving. |

## Irrigation Example

To skip watering after rain, program the sprinkler schedule in Composer like
this:

- When: the time is 5:00 AM.
- If any of these is true, do nothing (inches, with Units set to Imperial):
  - `Rain Last 24 Hours` of the station is greater than 0.25;
  - `Today Rain Chance` is not empty and is greater than 60;
  - `Today Rain Chance` is not empty and `Today Expected Rain` is greater than
    0.25;
  - the station's `Raining` variable is true.
- Otherwise: start the watering scene.

An empty forecast variable means there is no current forecast (no token, none
yet, or out of date), so the forecast checks only count when `Today Rain Chance`
is not empty. `Today Expected Rain` is an estimate. `Rain Yesterday` is there
for rules based on the previous day.

While the station is offline, `Raining` and `Hailing` are false, `Rain Rate` is
0 and the rain totals keep counting down, so a long outage reads as a dry spell.
To skip watering when the data can't be trusted, also require the station's
`Is Online` conditional before starting the scene.

# <span style="color:#17BCF2">Troubleshooting</span>

- **Not connected to bridge**: the station's `WeatherFlow Bridge` connection is
  not bound. Bind it to a free Station binding of the bridge.
- **Waiting for data**: normal for about 1 minute after startup or after
  choosing a station, until the next observation arrives.
- **No stations found**: the controller must be on the same subnet (broadcast
  domain) as the hub, and UDP port 50222 must not be blocked between them. The
  hub broadcasts there; it is not routed across subnets or VLANs.
- **Air or Sky devices**: not supported. The bridge logs a warning naming each
  one the first time it hears it, and ignores its data. Only Tempest stations
  work.

# <span style="color:#17BCF2">Support</span>

If you have any questions or issues, you can file an issue on GitHub:

https://github.com/subn0iz3/control4-tempest/issues

> Include the driver version and the controller's OS version in the issue.

<!-- #embed-changelog -->
