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
- **Schedule** — a **Dusk ramp** preset (your daytime temperature at sunrise, warm from 1 h before sunset, peak warmth at sunset, dimmer night 1 h after), or **Custom** steps; plus a **fade duration** (0–60 min, 5-min steps, default 20 min) so scheduled transitions blend smoothly instead of jumping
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

The shell picks the plugin up on save; if it does not appear, run
`omarchy-shell shell rescanPlugins`. `omarchy plugin validate <folder>` can be
run on an installed copy to check the manifest.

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
- **Schedule type** — **Dusk ramp (±1 h)** or **Custom**:
  - *Dusk ramp* fixes four solar times: **Sunrise** (daytime temperature),
    **1 h before sunset** (warm start), **Sunset** (peak warmth), and
    **1 h after sunset** (night dim). It exposes three controls, each with a
    slider and an editable numeric box:
    - **Daytime** (1500–6500 K, default 6500 K = Off) — what sunrise resets to
      instead of always returning to the OS default; values below 6000 K give
      a warm daytime tint.
    - **Sunset warmth** (1500–5000 K, default 2600 K) — peak temperature at
      sunset, with one-click preset chips **2600 / 3000 / 3600 / 4300 K** (increasing left to right, matching the slider); the
      start temperature is halfway between the daytime temperature and the
      peak (e.g. 4600 K for a 6500 K day and a 2600 K peak).
    - **Evening dim** (50–100 %, default 80 %) — dim level from 1 h after
      sunset.
    The times follow your coordinates; set coordinates for the solar steps to
    resolve.
    **Live preview**: dragging or typing Daytime, Sunset warmth, or Evening
    dim shows that look on the display immediately; five seconds after the
    last change it returns to the scheduled state. **Preview on screen** pins
    the look (Sunset warmth by default) until **Stop preview**, leaving the
    Schedule page, or closing the popup.
  - *Custom* gives compact step rows (time, temperature, dim); tap a row to
    expand its editor. A time is a clock time (`HH:MM`) or a solar event:
    `sunrise`, `sunset`, or an offset in minutes such as `sunset+30` or
    `sunrise-15` (offset clamped to ±180 minutes). **Add step** appends a new
    step one hour after the latest one.
- **Fade duration** — 0–60 min in 5-min steps (default **20 min**); 0 is
  instant. At a scheduled transition the widget interpolates temperature and
  dim from the current state to the new step over this duration (smoothstep
  curve, sampled every 10 s). 15–30 min is a comfortable dusk fade; 5 min is
  quick; 60 min is very gradual. A manual adjustment cancels an in-progress
  fade and holds until the next scheduled step; startup applies the active
  step immediately.
- **Coordinates** — Latitude/Longitude fields (decimal degrees, WGS84) enable
  the solar steps; today's resolved sunrise/sunset times are shown below them,
  and each solar step shows its resolved clock time in its label.
- The widget applies the step at or before the current time. A one-shot timer
  is armed for the next transition, resolving tomorrow's sunrise/sunset
  against tomorrow's date, so the schedule shifts by a minute or two each day
  on its own — nothing needs editing, and `hyprsunset` is never restarted for
  it.
- Solar steps that cannot be resolved (no coordinates set, or polar day /
  night) are skipped.

Storage:

- Source of truth: `~/.config/omarchy/wick/schedule.json` (`enabled`,
  `location: {latitude, longitude}`, `preset: "dusk"|"custom"`,
  `fadeMinutes`, `steps: [{time, temperature, dim}]`; version 1 files without
  `preset`/`fadeMinutes` load as `custom` with a 20-minute fade).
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
