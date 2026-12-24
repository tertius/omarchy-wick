# Wick

![Wick popup on the Omarchy bar](preview.png)

Night light controls for the Omarchy bar. A bar icon with a popup for color
temperature, gamma dimming, presets, an adjustable schedule (clock times or
sunrise/sunset from coordinates), and hardware brightness for external
monitors over DDC/CI — driven by Hyprland's `hyprsunset`.

## Features

- **Temperature slider** — 1500 K to 6500 K (any value, not just 4000/6500)
- **Dim slider** — software gamma dimming (50–100 %), independent of the panel backlight
- **Presets** — Off, 4000 K, 3000 K, 2200 K
- **Schedule** — adjustable steps (clock time or `sunrise`/`sunset` ± minutes from coordinates), each with its own temperature **and dim (gamma) level**, automatic enable, add/remove steps, applied by the widget's own timer
- **External monitor brightness** — hardware DDC/CI brightness rows for every external monitor that answers DDC/CI (no gamma crush)
- **Bar icon** — highlighted while the screen is warm; tooltip shows temperature and dim level; state re-read on hover so scheduled profile changes appear
- **Mouse shortcuts** — left click opens the popup, right click toggles night light, scroll wheel steps the temperature by 250 K
- Works on horizontal and vertical bars and in all themes

## Requirements

- Omarchy 4.5 / 4.6 or newer (Hyprland + the Omarchy shell)
- `hyprsunset` and `hyprctl` (Hyprland)
- Omarchy helpers `omarchy-runs-hyprsunset` and `omarchy-brightness-display-ddc`
- `jq`, `uwsm-app` — both ship with Omarchy
- External-monitor brightness also needs `ddcutil` (used through the Omarchy helper)
- For scheduled night light: `hyprsunset` must be started at login
  (`o.launch_on_start("hyprsunset")` in `~/.config/hypr/autostart.lua`, or toggle it once with `omarchy toggle nightlight`)
- No extra dependencies; the plugin does not start its own Quickshell process

## Install

From the marketplace (once listed), or directly from this repository:

```bash
omarchy plugin add https://github.com/tertius/omarchy-wick.git --enable
omarchy bar put io.github.tertius.wick --section right
```

Or copy/clone the folder into the plugins directory under its namespaced ID:

```bash
git clone https://github.com/tertius/omarchy-wick.git ~/.config/omarchy/plugins/io.github.tertius.wick
omarchy plugin validate ~/.config/omarchy/plugins/io.github.tertius.wick
omarchy bar put io.github.tertius.wick --section right
```

The shell picks the plugin up on save; if it does not appear, run
`omarchy-shell shell rescanPlugins`.

## Usage

- **Left click** on the bar icon opens the popup: preset buttons, temperature
  slider, dim slider, external-monitor brightness sliders (only for monitors
  that answered DDC/CI), and the **Schedule** button.
- **Right click** toggles night light (4000 K on, 6500 K + identity off).
- **Scroll** on the icon steps the temperature by 250 K.
- Manual changes hold until the next scheduled step.

### Schedule

![Wick Schedule page](docs/schedule.png)

The Schedule page edits the automatic day/night schedule:

- **Automatic schedule** — on/off toggle; times are kept while it is off.
- **Steps** — each has a time, a temperature slider (6500 K or above means
  *Off*), a **Dim** slider (gamma 50–100 %), and a remove button (hidden while
  only two steps remain). A time is either a clock time (`HH:MM`), or a solar
  event: `sunrise`, `sunset`, or an offset in minutes such as `sunset+30` or
  `sunrise-15` (offset clamped to ±180 minutes). Applying a step sets its
  temperature and dim together; dimming stays active on the identity (Off)
  profile, so a bright-but-dimmed daytime step works too.
- **Coordinates** — Latitude/Longitude fields (decimal degrees, WGS84) enable
  the solar steps; today's resolved sunrise/sunset times are shown below them,
  and each solar step shows its resolved clock time in its label.
- **Add step** appends a new step one hour after the latest one.
- The widget applies the step at or before the current time. A one-shot timer
  is armed for the next transition, resolving tomorrow's sunrise/sunset
  against tomorrow's date, so the schedule shifts by a minute or two each day
  on its own — nothing needs editing, and `hyprsunset` is never restarted for
  it.
- Solar steps that cannot be resolved (no coordinates set, or polar day /
  night) are skipped.

Storage:

- Source of truth: `~/.config/omarchy/wick/schedule.json` (`enabled`,
  `location: {latitude, longitude}`, `steps: [{time, temperature, dim}]`).
  It may contain your coordinates, so it is written atomically and readable
  only by you (`0700` directory, `0600` file).
- `~/.config/hypr/hyprsunset.conf` is set to an inert identity-only profile so
  `hyprsunset` does not run its own schedule; the widget applies steps through
  `hyprctl hyprsunset`. This happens only when you turn the **Automatic
  schedule** on: the current `hyprsunset.conf` is copied to
  `~/.config/omarchy/wick/hyprsunset.conf.bak` (verified byte-for-byte) and
  then replaced atomically. If the file is edited or replaced later, Wick
  never swaps it at startup — the schedule starts off and waits for you to
  enable it again, which backs up the new file first. If any step fails
  (snapshot, backup, replace, restarting `hyprsunset`, or writing the schedule
  afterwards), the config this attempt started with is restored — or the file
  is removed when there was no config, never an older backup — the schedule
  stays off, and that is saved as off. Symlinked paths are never followed or
  replaced: a symlinked `hyprsunset.conf` leaves the schedule off, and a
  symlinked `schedule.json`, `wick` directory or lock file makes the write
  refuse. Take-over attempts are serialized with a lock file in
  `~/.config/omarchy/wick/`. Until you enable the schedule,
  `hyprsunset.conf` is untouched; its profiles seed the step list if
  `schedule.json` is absent.
- The built-in `omarchy toggle nightlight`, presets, sliders, and right-click
  keep working; manual changes hold until the next scheduled step.

### External monitors

The popup reads the current hardware brightness of every enabled external
monitor that answers DDC/CI and shows a **Brightness · <monitor>** slider for
each. Moving it sets the monitor's own brightness (VCP 10) through
`omarchy-brightness-display-ddc`. The laptop panel is not listed; its
backlight follows the usual brightness keys. Color temperature and dim are
global in `hyprsunset`, so they cover external monitors as well.

## Files

- `manifest.json` — plugin manifest
- `BarWidget.qml` — bar icon, popup, processes, state
- `Model.js` — pure schedule, solar (NOAA sunrise equation), DDC, and shell-script helpers (unit-tested, including sandbox runs of the hyprsunset take-over script)
- `i18n/` — translation catalogs
- `tests/model.test.js` — `node tests/model.test.js`
- `preview.png`, `docs/schedule.png` — screenshots
- `.qmllint.ini` — disables the `MissingProperty` lint category for QtObject-typed kit tokens

## Checks

```bash
omarchy plugin validate .
node tests/model.test.js
qmllint -I "$OMARCHY_PATH/shell" BarWidget.qml   # see note below
```

`qmllint` in Omarchy 4.6.x needs an import directory that maps `qs` to
`$OMARCHY_PATH/shell` (e.g. a scratch dir with `qs -> $OMARCHY_PATH/shell`); otherwise
it cannot resolve `qs.Commons` / `qs.Ui` for any plugin, including
Omarchy's own.

## Removal

```bash
omarchy plugin remove io.github.tertius.wick --yes
```

Then run `omarchy-shell shell rescanPlugins` if the bar icon lingers. Removing
the plugin stops scheduled steps (`omarchy toggle nightlight` keeps working).
Optionally remove the saved schedule at `~/.config/omarchy/wick/schedule.json`
and restore `~/.config/hypr/hyprsunset.conf` if you want hyprsunset profiles
back.

## License

MIT — see [LICENSE](LICENSE).
