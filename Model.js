// Pure helpers for the Wick bar widget. Kept free of QML imports so
// the schedule, solar, and DDC helpers can be unit-tested with node
// (tests/model.test.js).

var MIN_TEMPERATURE = 1500
var MAX_TEMPERATURE = 6500
var OFF_FROM = 6000
var MIN_GAMMA = 50
var MAX_GAMMA = 100
var MINUTES_PER_DAY = 24 * 60
var MAX_SOLAR_OFFSET = 180
var FADE_MIN = 0
var FADE_MAX = 60
var FADE_STEP = 5
var FADE_DEFAULT = 20
var PRESET_DUSK = "dusk"
var PRESET_CUSTOM = "custom"
var DUSK_DEFAULT_PEAK = 2600
var DUSK_DEFAULT_DIM = 80
var DUSK_WARMTH_PRESETS = [2600, 3000, 3600, 4300]
var DUSK_DAY_PRESETS = [4500, 5000, 5500, 6500]
var MAX_GEOCODE_BYTES = 64 * 1024
var DUSK_TIMES = ["sunrise", "sunset-60", "sunset", "sunset+60"]

var DEFAULT_STEPS = [
  { time: "07:00", temperature: 6500, dim: 100 },
  { time: "20:00", temperature: 4000, dim: 100 },
  { time: "22:30", temperature: 3200, dim: 100 }
]

function clampTemperature(value) {
  var number = Number(value)
  if (!isFinite(number)) return MAX_TEMPERATURE
  return Math.max(MIN_TEMPERATURE, Math.min(MAX_TEMPERATURE, Math.round(number)))
}

function clampGamma(value) {
  var number = Number(value)
  if (!isFinite(number)) return MAX_GAMMA
  return Math.max(MIN_GAMMA, Math.min(MAX_GAMMA, Math.round(number)))
}

function pad2(value) {
  var number = Number(value)
  return (number < 10 ? "0" : "") + number
}

function wrapMinutes(minutes) {
  return ((Math.round(minutes) % MINUTES_PER_DAY) + MINUTES_PER_DAY) % MINUTES_PER_DAY
}

function formatMinutes(minutes) {
  var wrapped = wrapMinutes(minutes)
  return pad2(Math.floor(wrapped / 60)) + ":" + pad2(wrapped % 60)
}

function timeValue(time) {
  return parseInt(String(time).slice(0, 2), 10) * 60 + parseInt(String(time).slice(3, 5), 10)
}

// "7:00", "07:00", "0700" -> "07:00"; anything else -> null.
function normalizeTime(text) {
  var match = String(text === undefined || text === null ? "" : text).trim().match(/^(\d{1,2}):?(\d{2})$/)
  if (!match) return null
  var hour = parseInt(match[1], 10)
  var minute = parseInt(match[2], 10)
  if (hour > 23 || minute > 59) return null
  return pad2(hour) + ":" + pad2(minute)
}

// A step time is either a clock time ("20:00") or a solar event with an
// optional offset in minutes ("sunrise", "sunset+30", "sunrise-15").
function parseTimeSpec(text) {
  var raw = String(text === undefined || text === null ? "" : text).trim()
  var fixed = normalizeTime(raw)
  if (fixed !== null) return { kind: "fixed", minutes: timeValue(fixed) }
  var solar = raw.match(/^(sunrise|sunset)(?:\s*([+-])\s*(\d{1,3}))?$/i)
  if (!solar) return null
  var offset = (solar[2] === "-" ? -1 : 1) * (solar[3] ? parseInt(solar[3], 10) : 0)
  offset = Math.max(-MAX_SOLAR_OFFSET, Math.min(MAX_SOLAR_OFFSET, offset))
  return { kind: "solar", event: solar[1].toLowerCase(), offset: offset }
}

function formatTimeSpec(spec) {
  if (spec.kind === "fixed") return formatMinutes(spec.minutes)
  if (!spec.offset) return spec.event
  return spec.event + (spec.offset > 0 ? "+" : "") + spec.offset
}

function normalizeStepTime(text) {
  var spec = parseTimeSpec(text)
  return spec ? formatTimeSpec(spec) : null
}

function isSolarTime(text) {
  var spec = parseTimeSpec(text)
  return !!spec && spec.kind === "solar"
}

function copyStep(step) {
  return {
    time: step.time,
    temperature: step.temperature,
    dim: step.dim === undefined || step.dim === null ? 100 : step.dim
  }
}

function clampFade(value) {
  var number = Number(value)
  if (!isFinite(number)) return FADE_DEFAULT
  return Math.max(FADE_MIN, Math.min(FADE_MAX, Math.round(number)))
}

// Smoothstep interpolation between two states for a fade in progress (0..1).
function fadeSample(fromTemperature, fromDim, toTemperature, toDim, progress) {
  var p = Number(progress)
  if (!isFinite(p)) p = 0
  p = Math.max(0, Math.min(1, p))
  var eased = p * p * (3 - 2 * p)
  return {
    temperature: Math.round(Number(fromTemperature) + (Number(toTemperature) - Number(fromTemperature)) * eased),
    dim: Math.round(Number(fromDim) + (Number(toDim) - Number(fromDim)) * eased)
  }
}

// Three-point dusk ramp around sunset, plus a sunrise reset back to the
// daytime temperature: warm start an hour before sunset, peak warmth at
// sunset, settled (dimmer) night an hour after. Choices are the daytime
// temperature (MAX_TEMPERATURE / Off by default), the peak temperature at
// sunset, and the evening dim; the start temperature is halfway between the
// daytime temperature and the peak.
function duskSteps(peakTemperature, endDim, dayTemperature) {
  var peak = Number(peakTemperature)
  if (!isFinite(peak)) peak = DUSK_DEFAULT_PEAK
  peak = clampTemperature(peak)
  if (peak >= OFF_FROM) peak = OFF_FROM - 100
  peak = Math.round(peak / 100) * 100
  var dim = endDim === undefined || endDim === null ? DUSK_DEFAULT_DIM : clampGamma(endDim)
  var day = dayTemperature === undefined || dayTemperature === null
    ? MAX_TEMPERATURE
    : clampTemperature(dayTemperature)
  if (day >= OFF_FROM) day = MAX_TEMPERATURE
  day = Math.round(day / 100) * 100
  var start = Math.round(((day + peak) / 2) / 100) * 100
  return [
    { time: "sunrise", temperature: day, dim: MAX_GAMMA },
    { time: "sunset-60", temperature: start, dim: MAX_GAMMA },
    { time: "sunset", temperature: peak, dim: MAX_GAMMA },
    { time: "sunset+60", temperature: peak, dim: dim }
  ]
}

// The dusk preset fixes the four solar times; stored temperatures and dims for
// those times are kept, missing steps come from the defaults.
function normalizeDuskSteps(steps) {
  var template = duskSteps()
  var result = []
  for (var i = 0; i < template.length; i++) {
    var step = template[i]
    for (var j = 0; j < steps.length; j++) {
      if (steps[j].time === step.time) {
        step.temperature = steps[j].temperature
        step.dim = steps[j].dim
        break
      }
    }
    result.push(step)
  }
  return result
}

// ---- solar times (NOAA sunrise equation) --------------------------------

function rad(degrees) {
  return degrees * Math.PI / 180
}

function deg(radians) {
  return radians * 180 / Math.PI
}

function dayOfYear(date) {
  var start = new Date(date.getFullYear(), 0, 1)
  return Math.floor((new Date(date.getFullYear(), date.getMonth(), date.getDate()) - start) / 86400000) + 1
}

// sunrise and sunset for the local calendar day of `date`, in minutes from
// local midnight. tzOffsetMinutes is minutes east of UTC (defaults to the
// date's own timezone offset). Either event is null in polar day/night.
function sunTimes(date, latitude, longitude, tzOffsetMinutes) {
  var lat = Number(latitude)
  var lon = Number(longitude)
  if (!isFinite(lat) || !isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) return null
  var tz = tzOffsetMinutes === undefined || tzOffsetMinutes === null || !isFinite(Number(tzOffsetMinutes))
    ? -new Date(date).getTimezoneOffset()
    : Number(tzOffsetMinutes)
  var N = dayOfYear(date)
  var lngHour = lon / 15
  var zenith = rad(90.833)

  function event(isSunrise) {
    var t = N + ((isSunrise ? 6 : 18) - lngHour) / 24
    var M = 0.9856 * t - 3.289
    var L = M + 1.916 * Math.sin(rad(M)) + 0.020 * Math.sin(rad(2 * M)) + 282.634
    L = ((L % 360) + 360) % 360
    var RA = deg(Math.atan(0.91764 * Math.tan(rad(L))))
    RA = ((RA % 360) + 360) % 360
    RA = RA + Math.floor(L / 90) * 90 - Math.floor(RA / 90) * 90
    RA = RA / 15
    var sinDec = 0.39782 * Math.sin(rad(L))
    var cosDec = Math.cos(Math.asin(sinDec))
    var cosH = (Math.cos(zenith) - sinDec * Math.sin(rad(lat))) / (cosDec * Math.cos(rad(lat)))
    if (cosH > 1 || cosH < -1) return null
    var H = (isSunrise ? 360 - deg(Math.acos(cosH)) : deg(Math.acos(cosH))) / 15
    var T = H + RA - 0.06571 * t - 6.622
    var UT = ((T - lngHour) % 24 + 24) % 24
    return wrapMinutes(UT * 60 + tz)
  }

  var sunrise = event(true)
  var sunset = event(false)
  if (sunrise === null && sunset === null) return { sunrise: null, sunset: null }
  return { sunrise: sunrise, sunset: sunset }
}

// A step's minutes for the given date: fixed clock times as-is, solar events
// resolved from location. Returns null when a solar step has no location or
// the sun does not cross the horizon that day.
function resolveStepMinutes(step, location, date) {
  var spec = parseTimeSpec(step.time)
  if (!spec) return null
  if (spec.kind === "fixed") return spec.minutes
  if (!location) return null
  if (location.latitude === undefined || location.latitude === null || location.longitude === undefined || location.longitude === null) return null
  var times = sunTimes(date, location.latitude, location.longitude)
  if (!times) return null
  var base = spec.event === "sunrise" ? times.sunrise : times.sunset
  if (base === null) return null
  return wrapMinutes(base + spec.offset)
}

// Steps with resolved clock minutes for that date, sorted by resolved time.
// Solar steps that cannot be resolved are left out.
function resolveSteps(steps, location, date) {
  var day = date instanceof Date ? date : new Date()
  var list = []
  for (var i = 0; i < steps.length; i++) {
    var minutes = resolveStepMinutes(steps[i], location, day)
    if (minutes === null) continue
    list.push({
      spec: steps[i].time,
      minutes: minutes,
      time: formatMinutes(minutes),
      temperature: clampTemperature(steps[i].temperature),
      dim: clampGamma(steps[i].dim === undefined || steps[i].dim === null ? MAX_GAMMA : steps[i].dim)
    })
  }
  list.sort(function(a, b) { return a.minutes - b.minutes })
  return list
}

// The step in effect now, wrapping around midnight like hyprsunset does.
function activeStep(steps, location, date) {
  var day = date instanceof Date ? date : new Date()
  var resolved = resolveSteps(steps, location, day)
  if (resolved.length === 0) return null
  var nowMinutes = day.getHours() * 60 + day.getMinutes() + day.getSeconds() / 60
  var active = resolved[resolved.length - 1]
  for (var i = 0; i < resolved.length; i++) {
    if (resolved[i].minutes <= nowMinutes) active = resolved[i]
  }
  return active
}

// The next transition after `now`: searches today's remaining steps and all of
// tomorrow's (resolved for tomorrow's date), returning the step and its Date.
function nextTransition(steps, location, now) {
  var current = now instanceof Date ? now : new Date()
  var candidates = []
  function collect(date, skipPast) {
    var resolved = resolveSteps(steps, location, date)
    for (var i = 0; i < resolved.length; i++) {
      var when = new Date(date.getFullYear(), date.getMonth(), date.getDate(), 0, resolved[i].minutes, 0, 0)
      if (skipPast && when.getTime() <= current.getTime()) continue
      candidates.push({ when: when, step: resolved[i] })
    }
  }
  collect(current, true)
  var tomorrow = new Date(current.getFullYear(), current.getMonth(), current.getDate() + 1)
  collect(tomorrow, false)
  if (candidates.length === 0) return null
  candidates.sort(function(a, b) { return a.when.getTime() - b.when.getTime() })
  return candidates[0]
}

// ---- hyprsunset.conf ------------------------------------------------------

// hyprsunset's profiles are not used for the schedule any more: the widget
// applies steps itself (with a timer, so solar times can shift daily without
// restarting hyprsunset). This identity-only profile keeps hyprsunset inert.
function buildIdleConf() {
  return [
    "# Managed by the Omarchy shell plugin io.github.tertius.wick.",
    "# The bar widget applies the schedule itself; hyprsunset runs without",
    "# its own profiles.",
    "",
    "profile {",
    "    time = 00:00",
    "    identity = true",
    "}",
    ""
  ].join("\n")
}

function parseProfiles(confText) {
  var steps = []
  var re = /profile\s*\{([\s\S]*?)\}/g
  var match
  while ((match = re.exec(String(confText || ""))) !== null) {
    var body = match[1]
    var timeMatch = body.match(/time\s*=\s*["']?(\d{1,2}:\d{2})/)
    if (!timeMatch) continue
    var time = normalizeTime(timeMatch[1])
    if (!time) continue
    var identityMatch = body.match(/identity\s*=\s*(true|false)/)
    var temperatureMatch = body.match(/temperature\s*=\s*(\d+)/)
    var gammaMatch = body.match(/gamma\s*=\s*(\d+)/)
    var temperature = MAX_TEMPERATURE
    if (temperatureMatch && !(identityMatch && identityMatch[1] === "true"))
      temperature = clampTemperature(temperatureMatch[1])
    var dim = gammaMatch ? clampGamma(gammaMatch[1]) : MAX_GAMMA
    var existing = null
    for (var i = 0; i < steps.length; i++) if (steps[i].time === time) existing = steps[i]
    if (existing) {
      existing.temperature = temperature
      existing.dim = dim
    } else steps.push({ time: time, temperature: temperature, dim: dim })
  }
  steps.sort(function(a, b) { return timeValue(a.time) - timeValue(b.time) })
  return steps
}

function isIdleConf(confText) {
  var profiles = parseProfiles(confText)
  return profiles.length === 1 && profiles[0].time === "00:00" && profiles[0].temperature >= OFF_FROM
}

function isEnabledBySteps(steps) {
  for (var i = 0; i < steps.length; i++)
    if (steps[i].temperature < OFF_FROM) return true
  return false
}

function defaultSteps() {
  var copy = []
  for (var i = 0; i < DEFAULT_STEPS.length; i++) copy.push(copyStep(DEFAULT_STEPS[i]))
  return copy
}

function parseLocation(value) {
  if (!value || typeof value !== "object") return null
  var lat = Number(value.latitude)
  var lon = Number(value.longitude)
  if (!isFinite(lat) || !isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) return null
  var label = typeof value.label === "string" ? value.label.trim() : ""
  var location = { latitude: lat, longitude: lon }
  if (label.length > 0) location.label = label
  return location
}

function exceedsByteLimit(value, limit) {
  var str = String(value || "")
  var bytes = 0
  for (var i = 0; i < str.length; i++) {
    var code = str.charCodeAt(i)
    if (code < 0x80) bytes += 1
    else if (code < 0x800) bytes += 2
    else if (code >= 0xd800 && code <= 0xdbff) {
      bytes += 4
      i++
    } else bytes += 3
    if (bytes > limit) return true
  }
  return false
}

// Nominatim search results -> up to four valid places with a display label.
// Bodies larger than MAX_GEOCODE_BYTES are rejected before JSON parsing.
function parseGeocodeResults(text) {
  var results = []
  var raw = String(text || "")
  if (raw.length === 0 || exceedsByteLimit(raw, MAX_GEOCODE_BYTES)) return results
  try {
    var data = JSON.parse(raw)
    if (!Array.isArray(data)) return results
    for (var i = 0; i < data.length && results.length < 4; i++) {
      var item = data[i] || {}
      var lat = Number(item.lat)
      var lon = Number(item.lon)
      if (!isFinite(lat) || !isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) continue
      var label = String(item.display_name || item.name || "").trim()
      if (label.length === 0) continue
      results.push({ label: label, latitude: lat, longitude: lon })
    }
  } catch (e) {}
  return results
}

// Schedule source of truth is schedule.json; when it is missing or broken the
// hyprsunset.conf profiles are adopted, so a hand-written conf seeds the UI.
function parseSchedule(jsonText, confText) {
  var raw = String(jsonText || "").trim()
  if (raw.length > 0) {
    try {
      var parsed = JSON.parse(raw)
      if (parsed && Array.isArray(parsed.steps)) {
        var steps = []
        for (var i = 0; i < parsed.steps.length; i++) {
          var step = parsed.steps[i] || {}
          var time = normalizeStepTime(step.time)
          if (!time) continue
          steps.push({
            time: time,
            temperature: clampTemperature(step.temperature),
            dim: clampGamma(step.dim === undefined || step.dim === null ? MAX_GAMMA : step.dim)
          })
        }
        if (steps.length > 0) {
          var location = parseLocation(parsed.location)
          var preset = parsed.preset === PRESET_DUSK ? PRESET_DUSK : PRESET_CUSTOM
          if (preset === PRESET_DUSK) steps = normalizeDuskSteps(steps)
          return {
            enabled: parsed.enabled !== false,
            location: location,
            steps: sortSteps(steps, location),
            preset: preset,
            fadeMinutes: clampFade(parsed.fadeMinutes === undefined || parsed.fadeMinutes === null ? FADE_DEFAULT : parsed.fadeMinutes)
          }
        }
      }
    } catch (e) {}
  }
  var fromConf = parseProfiles(confText)
  if (fromConf.length > 0 && !isIdleConf(confText))
    return { enabled: isEnabledBySteps(fromConf), location: null, steps: fromConf, preset: PRESET_CUSTOM, fadeMinutes: FADE_DEFAULT }
  return { enabled: true, location: null, steps: defaultSteps(), preset: PRESET_CUSTOM, fadeMinutes: FADE_DEFAULT }
}

function serializeSchedule(enabled, steps, location, preset, fadeMinutes) {
  var clean = []
  for (var i = 0; i < steps.length; i++) {
    var time = normalizeStepTime(steps[i].time)
    if (!time) continue
    clean.push({
      time: time,
      temperature: clampTemperature(steps[i].temperature),
      dim: clampGamma(steps[i].dim === undefined || steps[i].dim === null ? MAX_GAMMA : steps[i].dim)
    })
  }
  var loc = parseLocation(location)
  var locationPayload = null
  if (loc) {
    locationPayload = { latitude: loc.latitude, longitude: loc.longitude }
    if (loc.label) locationPayload.label = loc.label
  }
  var payload = {
    version: 2,
    enabled: !!enabled,
    location: locationPayload,
    preset: preset === PRESET_DUSK ? PRESET_DUSK : PRESET_CUSTOM,
    fadeMinutes: clampFade(fadeMinutes === undefined || fadeMinutes === null ? FADE_DEFAULT : fadeMinutes),
    steps: clean
  }
  return JSON.stringify(payload, null, 2) + "\n"
}

// Steps kept in schedule order: resolved clock times first, unresolved solar
// steps last in the order they were entered.
function sortSteps(steps, location, date) {
  var day = date instanceof Date ? date : new Date()
  var decorated = []
  for (var i = 0; i < steps.length; i++) {
    var minutes = resolveStepMinutes(steps[i], location, day)
    decorated.push({ step: copyStep(steps[i]), key: minutes === null ? MINUTES_PER_DAY + i : minutes })
  }
  decorated.sort(function(a, b) { return a.key - b.key })
  var sorted = []
  for (var j = 0; j < decorated.length; j++) sorted.push(decorated[j].step)
  return sorted
}

// A new step one hour after the latest one, nudged until its time is free.
function nextStepTime(steps, location, date) {
  var day = date instanceof Date ? date : new Date()
  var latest = -1
  for (var i = 0; i < steps.length; i++) {
    var minutes = resolveStepMinutes(steps[i], location, day)
    if (minutes !== null && minutes > latest) latest = minutes
  }
  if (latest < 0) return "20:00"
  var candidate = (latest + 60) % MINUTES_PER_DAY
  for (var tries = 0; tries < 48; tries++) {
    var taken = false
    for (var j = 0; j < steps.length; j++) {
      if (resolveStepMinutes(steps[j], location, day) === candidate) taken = true
    }
    if (!taken) break
    candidate = (candidate + 30) % MINUTES_PER_DAY
  }
  return formatMinutes(candidate)
}

// ---- external monitors (DDC/CI) ------------------------------------------

function isInternalMonitor(name) {
  return /^(eDP|LVDS|DSI)-/.test(String(name || ""))
}

function isSafeMonitorName(name) {
  return /^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(String(name || ""))
}

// Lines from the DDC probe: "<monitor> <percent>" per working external monitor.
function parseBrightness(text) {
  var result = {}
  var lines = String(text || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var parts = lines[i].trim().split(/\s+/)
    if (parts.length !== 2) continue
    if (!isSafeMonitorName(parts[0]) || isInternalMonitor(parts[0])) continue
    var percent = parseInt(parts[1], 10)
    if (isNaN(percent)) continue
    result[parts[0]] = Math.max(1, Math.min(100, percent))
  }
  return result
}

// Shell lines that write the schedule JSON: private (0600 in a 0700 directory
// — it can contain coordinates) and atomic (temp file + rename in the same
// directory, so a crash never leaves a half-written schedule). Refuses to
// write through a symlinked directory or over a non-regular schedule.json.
function scheduleWriteLines(json) {
  return [
    "umask 077",
    "mkdir -p \"$HOME/.config/omarchy/wick\"",
    "if [ -L \"$HOME/.config/omarchy/wick\" ]; then",
    "  echo \"wick: $HOME/.config/omarchy/wick is a symlink; refusing to write\" >&2",
    "  false",
    "fi",
    "sched=\"$HOME/.config/omarchy/wick/schedule.json\"",
    "if [ -L \"$sched\" ] || { [ -e \"$sched\" ] && [ ! -f \"$sched\" ]; }; then",
    "  echo \"wick: $sched is not a regular file; refusing to write\" >&2",
    "  false",
    "fi",
    "chmod 700 \"$HOME/.config/omarchy/wick\"",
    "schedTmp=$(mktemp \"$HOME/.config/omarchy/wick/.schedule.json.XXXXXX\")",
    "cat > \"$schedTmp\" <<'OMARCHY_WICK_JSON'",
    String(json).replace(/\n$/, ""),
    "OMARCHY_WICK_JSON",
    "chmod 600 \"$schedTmp\"",
    "mv -f \"$schedTmp\" \"$sched\""
  ]
}

function scheduleWriteScript(json) {
  return "set -eu\n" + scheduleWriteLines(json).join("\n")
}

// Shell script that takes over hyprsunset's profile scheduler and writes the
// enabled schedule JSON only after that succeeds. Migrations are serialized
// with flock; each attempt uses its own mktemp snapshot/backup/config paths,
// rolls back only what it created (restoring the exact config it started with
// — or removing the file when there was none — never an older backup), and
// refuses to replace a symlinked hyprsunset.conf. Pure so the safety
// properties can be unit-tested by executing it.
function migrationScript(idleConf, json) {
  var lines = [
    "set -euE",
    "umask 077",
    "conf=\"$HOME/.config/hypr/hyprsunset.conf\"",
    "dir=\"$HOME/.config/omarchy/wick\"",
    "bak=\"$dir/hyprsunset.conf.bak\"",
    "lock=\"$dir/.migration.lock\"",
    "snap=\"\"",
    "bakTmp=\"\"",
    "confTmp=\"\"",
    "schedTmp=\"\"",
    "had_conf=0",
    "replaced=0",
    "rollback() {",
    "  rc=$?",
    "  trap - ERR",
    "  set +eu",
    "  keep_snap=0",
    "  if [ \"$replaced\" = 1 ]; then",
    "    if [ \"$had_conf\" = 1 ]; then",
    "      restoreTmp=$(mktemp \"$HOME/.config/hypr/.wick-restore.XXXXXX\")",
    "      if [ -n \"$restoreTmp\" ] && cp -p \"$snap\" \"$restoreTmp\" && mv -f \"$restoreTmp\" \"$conf\"; then",
    "        :",
    "      else",
    "        rm -f \"$restoreTmp\"",
    // Last resort: copy without the atomic rename; keep the snapshot for
    // manual recovery if even that fails.
    "        cp -p \"$snap\" \"$conf\" || keep_snap=1",
    "      fi",
    "    else",
    "      rm -f \"$conf\"",
    "    fi",
    "  fi",
    // Only this attempt's own temporary paths; never glob other attempts.
    "  [ \"$keep_snap\" = 1 ] || { [ -z \"$snap\" ] || rm -f \"$snap\"; }",
    "  [ -z \"$bakTmp\" ] || rm -f \"$bakTmp\"",
    "  [ -z \"$confTmp\" ] || rm -f \"$confTmp\"",
    "  [ -z \"$schedTmp\" ] || rm -f \"$schedTmp\"",
    "  exit \"$rc\"",
    "}",
    "trap rollback ERR",
    "mkdir -p \"$dir\" \"$HOME/.config/hypr\"",
    // Refuse a symlinked wick directory (chmod/writes would follow it).
    "if [ -L \"$dir\" ]; then",
    "  echo \"wick: $dir is a symlink; refusing to take over\" >&2",
    "  false",
    "fi",
    "chmod 700 \"$dir\"",
    // Serialize take-over attempts across widget instances. The lock
    // descriptor is closed (8>&-) for every long-lived child below so a
    // started hyprsunset cannot keep the lock held after this script exits.
    "if [ -L \"$lock\" ]; then",
    "  echo \"wick: $lock is a symlink; refusing to take over\" >&2",
    "  false",
    "fi",
    "exec 8>\"$lock\"",
    "chmod 600 \"$lock\"",
    "if ! flock -w 5 8; then",
    "  echo \"wick: another schedule take-over is still running\" >&2",
    "  exit 1",
    "fi",
    // Refuse to replace a symlinked config: the atomic rename would turn the
    // user's symlink into a regular file, and rollback cannot restore a link.
    "if [ -L \"$conf\" ]; then",
    "  echo \"wick: $conf is a symlink; refusing to replace it\" >&2",
    "  false",
    "fi",
    // Record whether this attempt starts with a config and snapshot it into a
    // private per-attempt temp file (cp -p keeps the original mode).
    "if [ -f \"$conf\" ]; then",
    "  snap=$(mktemp \"$dir/.hyprsunset.conf.attempt.XXXXXX\")",
    "  cp -p \"$conf\" \"$snap\"",
    "  cmp -s \"$conf\" \"$snap\"",
    "  had_conf=1",
    "fi",
    // Recovery copy of a custom config (skip when it is already the inert
    // profile Wick wrote, so a retry never overwrites the user's backup).
    "if [ \"$had_conf\" = 1 ] && ! grep -q 'Managed by the Omarchy shell plugin io.github.tertius.wick.' \"$conf\"; then",
    "  bakTmp=$(mktemp \"$dir/.hyprsunset.conf.bak.XXXXXX\")",
    "  cp -p \"$snap\" \"$bakTmp\"",
    "  cmp -s \"$snap\" \"$bakTmp\"",
    "  chmod 600 \"$bakTmp\"",
    "  mv -f \"$bakTmp\" \"$bak\"",
    "  bakTmp=\"\"",
    "fi",
    // Final checks right before the rename: the config must still be the
    // regular file we snapshotted (not a symlink, not edited concurrently).
    "if [ -L \"$conf\" ]; then",
    "  echo \"wick: $conf became a symlink; refusing to replace it\" >&2",
    "  false",
    "fi",
    "if [ \"$had_conf\" = 1 ] && ! cmp -s \"$conf\" \"$snap\"; then",
    "  echo \"wick: $conf changed during take-over; leaving it alone\" >&2",
    "  false",
    "fi",
    "confTmp=$(mktemp \"$HOME/.config/hypr/.wick-hyprsunset.XXXXXX\")",
    "cat > \"$confTmp\" <<'OMARCHY_WICK_CONF'",
    String(idleConf).replace(/\n$/, ""),
    "OMARCHY_WICK_CONF",
    "mv -f \"$confTmp\" \"$conf\"",
    "confTmp=\"\"",
    "replaced=1",
    // Wait for the old hyprsunset to exit before starting the new one:
    // launching while it still holds its socket makes the new instance exit
    // at once (omarchy restart hyprsunset has this race too). Launch once and
    // wait for its IPC socket instead of relaunching early, or two instances
    // fight over the socket and leave it refusing connections.
    "pkill -x hyprsunset 2>/dev/null || true",
    "for _ in {1..50}; do pgrep -x hyprsunset >/dev/null 2>&1 || break; sleep 0.1; done",
    "setsid uwsm-app -- hyprsunset >/dev/null 2>&1 8>&- &",
    "for _ in {1..80}; do omarchy-runs-hyprsunset && hyprctl hyprsunset temperature >/dev/null 2>&1 && break; sleep 0.1; done",
    "if ! omarchy-runs-hyprsunset; then setsid uwsm-app -- hyprsunset >/dev/null 2>&1 8>&- & sleep 2; fi",
    "omarchy-runs-hyprsunset",
    "hyprctl hyprsunset temperature >/dev/null 2>&1"
  ]
  // The schedule write below is under the same ERR trap: if it fails after the
  // config was replaced, rollback restores this attempt's starting config.
  return lines.join("\n") + "\n" + scheduleWriteLines(json).join("\n") + "\ntrap - ERR\nrm -f \"$snap\" 2>/dev/null || true\n"
}

if (typeof module !== "undefined") {
  module.exports = {
    MIN_TEMPERATURE: MIN_TEMPERATURE,
    MAX_TEMPERATURE: MAX_TEMPERATURE,
    OFF_FROM: OFF_FROM,
    MIN_GAMMA: MIN_GAMMA,
    MAX_GAMMA: MAX_GAMMA,
    FADE_MIN: FADE_MIN,
    FADE_MAX: FADE_MAX,
    FADE_STEP: FADE_STEP,
    FADE_DEFAULT: FADE_DEFAULT,
    PRESET_DUSK: PRESET_DUSK,
    PRESET_CUSTOM: PRESET_CUSTOM,
    DUSK_DEFAULT_PEAK: DUSK_DEFAULT_PEAK,
    DUSK_DEFAULT_DIM: DUSK_DEFAULT_DIM,
    DUSK_WARMTH_PRESETS: DUSK_WARMTH_PRESETS,
    DUSK_DAY_PRESETS: DUSK_DAY_PRESETS,
    MAX_GEOCODE_BYTES: MAX_GEOCODE_BYTES,
    DUSK_TIMES: DUSK_TIMES,
    clampTemperature: clampTemperature,
    clampGamma: clampGamma,
    clampFade: clampFade,
    fadeSample: fadeSample,
    duskSteps: duskSteps,
    normalizeDuskSteps: normalizeDuskSteps,
    pad2: pad2,
    wrapMinutes: wrapMinutes,
    formatMinutes: formatMinutes,
    timeValue: timeValue,
    normalizeTime: normalizeTime,
    parseTimeSpec: parseTimeSpec,
    formatTimeSpec: formatTimeSpec,
    normalizeStepTime: normalizeStepTime,
    isSolarTime: isSolarTime,
    dayOfYear: dayOfYear,
    sunTimes: sunTimes,
    resolveStepMinutes: resolveStepMinutes,
    resolveSteps: resolveSteps,
    activeStep: activeStep,
    nextTransition: nextTransition,
    buildIdleConf: buildIdleConf,
    scheduleWriteLines: scheduleWriteLines,
    scheduleWriteScript: scheduleWriteScript,
    migrationScript: migrationScript,
    parseProfiles: parseProfiles,
    isIdleConf: isIdleConf,
    parseLocation: parseLocation,
    parseGeocodeResults: parseGeocodeResults,
    exceedsByteLimit: exceedsByteLimit,
    parseSchedule: parseSchedule,
    serializeSchedule: serializeSchedule,
    sortSteps: sortSteps,
    nextStepTime: nextStepTime,
    isInternalMonitor: isInternalMonitor,
    isSafeMonitorName: isSafeMonitorName,
    parseBrightness: parseBrightness
  }
}
