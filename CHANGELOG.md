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
