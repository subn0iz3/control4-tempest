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

# <span style="color:#17BCF2">WeatherFlow Display</span>

<img alt="WeatherFlow Display" src="./images/header.png" width="240"/>

______________________________________________________________________

# <span style="color:#17BCF2">Overview</span>

The WeatherFlow Display driver adds a weather page to Control4 Navigators: an
Experience button that opens the current readings of one WeatherFlow Tempest
station, the next 48 hours and the next 10 days. Anyone in the house can open it
on a touchscreen or in the Control4 app. The button's icon follows the weather.

The Display shows what its station driver already has. It has no variables,
events or conditionals of its own, and the page has no settings.

# <span style="color:#17BCF2">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Installer Setup](#installer-setup)
  - [Making the Button Visible](#making-the-button-visible)
  - [Driver Properties](#driver-properties)
- [The Page](#the-page)
  - [Banners](#banners)
  - [The Experience Icon](#the-experience-icon)
  - [Times and Units](#times-and-units)
- [Troubleshooting](#troubleshooting)
- [Attribution](#attribution)
- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#17BCF2">System Requirements</span>

- Control4 OS 3.3+. The page works on T3 and T4 touchscreens and in the Control4
  iOS and Android apps, at home and away.
- The WeatherFlow Bridge and WeatherFlow Station drivers in the same project.
- For the forecast (optional but recommended): a WeatherFlow personal access
  token entered on the bridge. Without it the page shows the current readings
  only. See [Banners](#banners).

# <span style="color:#17BCF2">Installer Setup</span>

1. Add the WeatherFlow Bridge, then a WeatherFlow Station driver for each
   Tempest (the bridge's **Add Station Drivers** action does this).
1. Add the WeatherFlow Display driver to the project.
1. In Connections, bind the Display's `WeatherFlow Station` connection to the
   station's `WeatherFlow Display` connection. One Display shows one station, so
   add one Display per station.
1. Make the button visible, as below.

After updating the Display driver, or installing a new version of it, refresh
the Navigators (Composer: **Tools / Refresh Navigators**). The app may need to
be closed and reopened to pick up the new page. The driver also re-sends its
page URL to the Navigators when it starts.

## Making the Button Visible

A newly added Display is hidden in every Navigator.

1. In Composer, select the room, then open **Navigator**.
1. Choose an Experience menu, for example Comfort or Services, and set the
   WeatherFlow Display to visible.
1. Repeat for each other room that should show the button, using that room's
   Navigator visibility.

If you delete the driver and add it again, the button is hidden again until you
make it visible.

## Driver Properties

### Driver Settings

#### Driver Status (read-only)

| Status                        | Meaning                                            |
| ----------------------------- | -------------------------------------------------- |
| `Not connected to a station`  | The `WeatherFlow Station` connection is not bound. |
| `Waiting for the station`     | Bound, but the station has not sent anything yet.  |
| `Connected to <station name>` | The station is sending readings.                   |

#### Driver Version (read-only)

Displays the current version of the driver.

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug | 5 - Trace | 6 - Ultra \]

Sets the logging level. Default is `3 - Info`.

#### Log Mode \[ **_Off_** | Print | Log | Print and Log \]

Sets the logging mode. Default is `Off`.

> [!WARNING]
> `Log` and `Print and Log` write to the controller's log files. Set it back to
> `Off` when you are done.

# <span style="color:#17BCF2">The Page</span>

The page shows the station's current conditions, then the next 48 hours, then
the next 10 days. On a wide screen it is two columns: the current conditions and
hours on the left and the 10 days on the right. On a phone it is one column. It
updates by itself as readings and forecasts arrive.

## Banners

The page names what is wrong. The first two messages fill the page, the
station-offline messages are a slim banner, and the forecast messages take the
place of the forecast. Values that are out of date are greyed out and are never
shown as current.

| Banner                           | Meaning                                                                                                                                         |
| -------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| `Not connected to a station`     | The Display's `WeatherFlow Station` connection is not bound.                                                                                    |
| `Waiting for the station`        | Shown until the first data arrives, usually within a minute.                                                                                    |
| `Station offline since <time>`   | The station has sent no observation for about 3 minutes. The last readings stay on the page, greyed out.                                        |
| `Station offline`                | As above, when the time of the station's last update is not known.                                                                              |
| `Forecast unavailable`           | There is no current forecast. The page shows the current readings only, and the condition, today's high and low, hours and 10 days are blank.   |
| `Forecast unavailable: <reason>` | As above, with the reason from the station's `Cloud Data` property, for example no token on the bridge, or the WeatherFlow cloud not reachable. |

A forecast older than 3 hours is treated as unavailable.

## The Experience Icon

The button's icon follows the forecast for the current hour. While the station
reports rain right now, it shows rain instead. When there is no forecast, the
button shows its default icon.

## Times and Units

Times follow the project's 24-hour clock setting. Units follow the station's
**Units** property, which by default (`Project`) follows the project's
temperature scale: Metric for Celsius, Imperial otherwise. Change it on the
station driver.

# <span style="color:#17BCF2">Troubleshooting</span>

- **The button is not on the Navigator**: make it visible for that room. See
  [Making the Button Visible](#making-the-button-visible).
- **The page doesn't open, shows an old page or the button has a tiny icon**:
  refresh the Navigators (Composer: **Tools / Refresh Navigators**) after
  installing or updating the Display driver, then close and reopen the app. The
  driver re-sends its page URL when it starts.
- **Forecast unavailable**: check the station's `Forecast Status` and
  `Cloud Data`. See [Banners](#banners).
- **Station offline since...**: check the hub's power and network. See the
  station and bridge troubleshooting.

# <span style="color:#17BCF2">Attribution</span>

Weather data is from WeatherFlow Tempest. The page credits "Data: WeatherFlow
Tempest" in a corner. WeatherFlow and Tempest are trademarks of their owner;
this project is not affiliated with or endorsed by WeatherFlow.

# <span style="color:#17BCF2">Support</span>

If you have any questions or issues, you can file an issue on GitHub:

https://github.com/subn0iz3/control4-tempest/issues

> Include the driver version and the controller's OS version in the issue.

<!-- #embed-changelog -->
