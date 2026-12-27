pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

BarWidget {
  id: root
  moduleName: "io.github.tertius.wick"

  // Mirror of hyprsunset's state. 6000 K and above counts as off, matching
  // omarchy-toggle-nightlight and the shell's nightlight service.
  property int temperature: 6000
  property real dimLevel: 100
  property bool loaded: false
  readonly property bool warm: root.loaded && root.temperature < Model.OFF_FROM

  // Schedule: source of truth is ~/.config/omarchy/wick/schedule.json.
  // Steps are clock times or solar events ("sunrise", "sunset+30") resolved
  // from location for the current day. The widget applies the active step
  // with a timer (hyprsunset runs with an inert identity-only profile), so
  // daily shifts in sunrise/sunset need no hyprsunset restart or file churn.
  property bool scheduleEnabled: true
  property var steps: []
  property var location: null
  property bool scheduleLoaded: false
  property bool schedulePage: false
  property string schedulePreset: "custom"
  property int fadeMinutes: 20
  property int selectedStep: 0
  property real duskPeakDraft: 2600
  property real duskDimDraft: 80
  property real duskDayDraft: 6500
  property var geocodeResults: []
  property bool geocoding: false
  property string geocodeError: ""
  property bool previewing: false
  property string previewKind: "warmth"
  property real previewTouchedAt: 0
  property bool previewPrevWarm: false
  property int previewPrevTemperature: 6500
  property int previewPrevDim: 100
  property bool fading: false
  property real fadeStartMs: 0
  property int fadeDurationMs: 1
  property real fadeFromTemperature: 6500
  property real fadeFromDim: 100
  property real fadeToTemperature: 6500
  property real fadeToDim: 100
  property bool confIdle: true
  property bool migrating: false
  property bool scheduleStartupPending: true
  property string todayStamp: ""

  property bool popupOpen: false
  // Commands run one after another, in order: dropping an intermediate
  // saveSchedule write when two edits land in the same tick corrupts the
  // schedule file.
  property var commandQueue: []

  // External monitors that answered DDC/CI, by monitor name: percent.
  property var externalBrightness: ({})
  readonly property var externalNames: {
    var names = []
    for (const name in root.externalBrightness) names.push(name)
    names.sort()
    return names
  }

  readonly property int minTemperature: Model.MIN_TEMPERATURE
  readonly property int maxTemperature: Model.MAX_TEMPERATURE
  readonly property int nightTemperature: 4000
  readonly property int minDim: Model.MIN_GAMMA
  readonly property int maxDim: Model.MAX_GAMMA

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string tooltipText: !root.loaded
    ? strings.t("tooltip.unknown")
    : root.warm
      ? strings.t("tooltip.warm").arg(root.temperature).arg(Math.round(root.dimLevel))
      : strings.t("tooltip.off")

  readonly property string scheduleSummary: {
    if (!root.scheduleEnabled) return strings.t("schedule.summary.off")
    return strings.tn("schedule.summary.on", root.steps.length).arg(root.steps.length)
  }

  readonly property string solarInfo: {
    if (root.todayStamp === "") return ""
    if (!root.location) return strings.t("location.empty")
    var times = Model.sunTimes(new Date(), root.location.latitude, root.location.longitude)
    if (!times || times.sunrise === null || times.sunset === null) return strings.t("location.polar")
    return strings.t("location.sun").arg(Model.formatMinutes(times.sunrise)).arg(Model.formatMinutes(times.sunset))
  }

  readonly property string locationCaption: {
    if (!root.location) return strings.t("location.empty")
    var coords = Number(root.location.latitude).toFixed(2) + ", " + Number(root.location.longitude).toFixed(2)
    return root.location.label ? root.location.label + " · " + coords : coords
  }

  readonly property var duskTimes: {
    if (!root.location) return null
    var resolved = Model.resolveSteps(Model.duskSteps(), root.location, new Date())
    if (resolved.length !== 4) return null
    var bySpec = {}
    for (let i = 0; i < resolved.length; i++) bySpec[resolved[i].spec] = resolved[i].minutes
    return {
      sunrise: Model.formatMinutes(bySpec["sunrise"]),
      warm: Model.formatMinutes(bySpec["sunset-60"]),
      sunset: Model.formatMinutes(bySpec["sunset"]),
      settled: Model.formatMinutes(bySpec["sunset+60"])
    }
  }

  function close() {
    root.stopPreview()
    root.popupOpen = false
  }

  function clamp(value, min, max) {
    return Math.max(min, Math.min(max, value))
  }

  function temperatureLabel(value) {
    return value >= Model.OFF_FROM
      ? strings.t("temperature.off")
      : strings.t("temperature.value").arg(Math.round(value))
  }

  function stepName(time) {
    return String(time)
  }

  function duskValue(time, field, fallback) {
    for (let i = 0; i < root.steps.length; i++) {
      if (root.steps[i].time === time) {
        const value = root.steps[i][field]
        return value === undefined || value === null ? fallback : value
      }
    }
    return fallback
  }

  function syncDuskDrafts() {
    root.duskDayDraft = root.duskValue("sunrise", "temperature", Model.MAX_TEMPERATURE)
    root.duskPeakDraft = root.duskValue("sunset", "temperature", Model.DUSK_DEFAULT_PEAK)
    root.duskDimDraft = root.duskValue("sunset+60", "dim", Model.DUSK_DEFAULT_DIM)
  }

  // ---- hyprsunset state --------------------------------------------------

  function refresh() {
    if (!probe.running) probe.running = true
  }

  function readState(text) {
    var parts = String(text || "").trim().split(/\s+/)
    var nextTemperature = parseInt(parts[0], 10)
    var nextDim = parseFloat(parts[1])
    if (!isNaN(nextTemperature)) root.temperature = root.clamp(nextTemperature, root.minTemperature, root.maxTemperature)
    if (!isNaN(nextDim)) root.dimLevel = root.clamp(nextDim, root.minDim, root.maxDim)
    root.loaded = true
    // Only the first state read after startup may apply the schedule. Later
    // reads come from hover/popup refresh or after a manual adjustment and
    // must not override the user until the next scheduled transition.
    root.applyStartupStep()
  }

  function apply(command) {
    root.loaded = true
    var queue = root.commandQueue.slice()
    queue.push(command)
    root.commandQueue = queue
    if (!applyProcess.running) root.runNextCommand()
  }

  function runNextCommand() {
    if (root.commandQueue.length === 0) {
      root.refresh()
      return
    }
    var queue = root.commandQueue.slice()
    var next = queue.shift()
    root.commandQueue = queue
    applyProcess.command = ["bash", "-lc",
      "omarchy-runs-hyprsunset || { setsid uwsm-app -- hyprsunset >/dev/null 2>&1 & sleep 1; }; " + next]
    applyProcess.running = true
  }

  // ---- manual controls ---------------------------------------------------

  function setTemperature(value) {
    root.cancelFade()
    var next = Math.round(root.clamp(Number(value) || root.nightTemperature, root.minTemperature, root.maxTemperature))
    if (next >= Model.OFF_FROM) {
      root.temperature = root.maxTemperature
      root.apply("hyprctl hyprsunset temperature " + root.maxTemperature + "; hyprctl hyprsunset identity")
      return
    }
    root.temperature = next
    root.apply("hyprctl hyprsunset temperature " + next)
  }

  function setDim(value) {
    root.cancelFade()
    var next = Math.round(root.clamp(Number(value) || root.maxDim, root.minDim, root.maxDim))
    root.dimLevel = next
    root.apply("hyprctl hyprsunset gamma " + next)
  }

  function turnOff() {
    root.cancelFade()
    root.temperature = root.maxTemperature
    root.dimLevel = root.maxDim
    root.apply("hyprctl hyprsunset gamma " + root.maxDim
      + "; hyprctl hyprsunset temperature " + root.maxTemperature
      + "; hyprctl hyprsunset identity")
  }

  function toggle() {
    if (root.warm) root.turnOff()
    else root.setTemperature(root.nightTemperature)
  }

  function stepTemperature(direction) {
    if (!root.warm) {
      if (direction > 0) root.setTemperature(root.nightTemperature)
      return
    }
    root.setTemperature(root.temperature + (direction > 0 ? -250 : 250))
  }

  // ---- schedule ----------------------------------------------------------

  function loadSchedule() {
    if (!scheduleLoadProcess.running) scheduleLoadProcess.running = true
  }

  function refreshLocationTexts() {
    cityField.text = root.location && root.location.label ? root.location.label : ""
    cityField.cursorPosition = 0
    root.geocodeResults = []
    root.geocodeError = ""
  }

  function readSchedule(text) {
    var raw = String(text || "")
    var marker = "@@CONF@@"
    var index = raw.indexOf(marker)
    var jsonText = index >= 0 ? raw.slice(0, index).trim() : ""
    var confText = index >= 0 ? raw.slice(index + marker.length) : ""
    var parsed = Model.parseSchedule(jsonText, confText)
    root.scheduleEnabled = parsed.enabled
    root.steps = parsed.steps
    root.location = parsed.location
    root.schedulePreset = parsed.preset === "dusk" ? "dusk" : "custom"
    root.fadeMinutes = parsed.fadeMinutes
    root.selectedStep = 0
    root.syncDuskDrafts()
    root.confIdle = Model.isIdleConf(confText)
    root.todayStamp = new Date().toDateString()
    root.scheduleLoaded = true
    root.refreshLocationTexts()
    // A custom hyprsunset.conf is never replaced on load. If the schedule was
    // saved enabled but the conf is not the inert profile Wick wrote (the user
    // edited it or restored a backup), require fresh consent: start with the
    // schedule off until the user turns it on in the Schedule page.
    if (!root.confIdle) root.scheduleEnabled = false
    root.scheduleNextTransition()
    root.applyStartupStep()
  }

  // Apply the active scheduled step once at startup, as soon as both the
  // schedule and the current hyprsunset state are known.
  function applyStartupStep() {
    if (!root.scheduleStartupPending) return
    if (!root.scheduleLoaded || !root.loaded) return
    root.scheduleStartupPending = false
    root.applyDueStep()
  }

  // Shell command that applies a step's temperature and dim together. Dim is
  // gamma, so it stays effective even on the identity (Off) matrix.
  function stateCommand(temperature, dim) {
    var target = Math.round(root.clamp(temperature, root.minTemperature, root.maxTemperature))
    var gamma = Math.round(root.clamp(dim, root.minDim, root.maxDim))
    var gammaCommand = "hyprctl hyprsunset gamma " + gamma
    if (target >= Model.OFF_FROM)
      return gammaCommand + "; hyprctl hyprsunset temperature " + root.maxTemperature + "; hyprctl hyprsunset identity"
    return "hyprctl hyprsunset temperature " + target + "; " + gammaCommand
  }

  // Shell command that applies the step active right now, "" when nothing is
  // due (schedule off / no resolvable steps).
  function dueCommand() {
    if (!root.scheduleEnabled) return ""
    var step = Model.activeStep(root.steps, root.location, new Date())
    if (!step) return ""
    return root.stateCommand(step.temperature, Model.clampGamma(step.dim === undefined ? 100 : step.dim))
  }

  function applyDueStep() {
    if (!root.scheduleEnabled || !root.scheduleLoaded || !root.loaded || root.migrating) return
    root.cancelFade()
    var step = Model.activeStep(root.steps, root.location, new Date())
    if (!step) return
    var target = Math.round(step.temperature)
    var dim = Math.round(Model.clampGamma(step.dim === undefined ? 100 : step.dim))
    var tempMatches = target >= Model.OFF_FROM
      ? !root.warm
      : root.warm && Math.round(root.temperature) === target
    if (tempMatches && Math.round(root.dimLevel) === dim) return
    root.temperature = target >= Model.OFF_FROM ? root.maxTemperature : target
    root.dimLevel = dim
    root.apply(root.stateCommand(target, dim))
  }

  // ---- fading scheduled transitions ---------------------------------------

  function cancelFade() {
    if (fadeTimer.running) fadeTimer.stop()
    root.fading = false
  }

  // Intermediate fade samples are sent as plain temperature/gamma even above
  // OFF_FROM so the ramp stays smooth; identity is used only for the final
  // sample of an Off target.
  function fadeStateCommand(temperature, dim, finalSample) {
    var t = Math.round(temperature)
    var g = Math.round(dim)
    if (finalSample && t >= Model.OFF_FROM)
      return "hyprctl hyprsunset gamma " + g + "; hyprctl hyprsunset temperature " + root.maxTemperature + "; hyprctl hyprsunset identity"
    return "hyprctl hyprsunset temperature " + t + "; hyprctl hyprsunset gamma " + g
  }

  // Transition to a step at its scheduled time: instant when the fade is 0 or
  // state is not loaded yet, otherwise interpolated over fadeMinutes.
  function transitionToStep(step) {
    if (!step) return
    var target = Math.round(step.temperature)
    var dim = Math.round(Model.clampGamma(step.dim === undefined ? 100 : step.dim))
    var tempMatches = target >= Model.OFF_FROM
      ? !root.warm
      : root.warm && Math.round(root.temperature) === target
    if (tempMatches && Math.round(root.dimLevel) === dim) return
    if (root.fadeMinutes <= 0 || !root.loaded) {
      root.applyDueStep()
      return
    }
    root.cancelFade()
    root.fadeFromTemperature = root.warm ? Math.round(root.temperature) : root.maxTemperature
    root.fadeFromDim = Math.round(root.dimLevel)
    root.fadeToTemperature = target >= Model.OFF_FROM ? root.maxTemperature : target
    root.fadeToDim = dim
    root.fadeStartMs = Date.now()
    root.fadeDurationMs = Math.max(1, root.fadeMinutes * 60000)
    root.fading = true
    fadeTimer.start()
  }

  function fadeTick() {
    if (!root.fading) {
      fadeTimer.stop()
      return
    }
    var elapsed = Date.now() - root.fadeStartMs
    if (elapsed >= root.fadeDurationMs) {
      const finalTemp = root.fadeToTemperature
      const finalDim = root.fadeToDim
      root.cancelFade()
      root.temperature = finalTemp >= Model.OFF_FROM ? root.maxTemperature : Math.round(finalTemp)
      root.dimLevel = Math.round(finalDim)
      root.apply(root.fadeStateCommand(finalTemp, finalDim, true))
      return
    }
    var sample = Model.fadeSample(root.fadeFromTemperature, root.fadeFromDim, root.fadeToTemperature, root.fadeToDim, elapsed / root.fadeDurationMs)
    root.temperature = sample.temperature
    root.dimLevel = sample.dim
    root.apply(root.fadeStateCommand(sample.temperature, sample.dim, false))
  }

  // One-shot timer for the next transition, today or tomorrow. Solar steps are
  // re-resolved against tomorrow's date, so each day gets its own sunrise and
  // sunset without anyone editing the schedule.
  function scheduleNextTransition() {
    scheduleTimer.stop()
    if (!root.scheduleEnabled || !root.scheduleLoaded) return
    var next = Model.nextTransition(root.steps, root.location, new Date())
    if (!next) return
    var wait = next.when.getTime() - Date.now()
    scheduleTimer.interval = Math.max(1000, Math.min(wait + 250, 2000000000))
    scheduleTimer.restart()
  }

  function syncSchedule() {
    root.scheduleNextTransition()
    root.applyDueStep()
  }

  function saveSchedule() {
    if (root.migrating) return
    if (root.scheduleEnabled && !root.confIdle) {
      // Turning the schedule on is the explicit consent to take over
      // hyprsunset; the enabled JSON is written only after that succeeds.
      root.migrateSchedule()
      return
    }
    var json = Model.serializeSchedule(root.scheduleEnabled, root.steps, root.location, root.schedulePreset, root.fadeMinutes)
    root.apply(Model.scheduleWriteScript(json))
    // Edits only re-arm the timer; the schedule is not forced onto the screen
    // here, so a manual adjustment is not reverted when the schedule is saved.
    root.scheduleNextTransition()
  }

  // Take over hyprsunset's own profile scheduler: the widget applies the
  // schedule itself, so daily solar shifts need no hyprsunset restarts.
  // Safety: the current custom hyprsunset.conf is copied to a verified backup
  // (compared byte-for-byte) and only then replaced atomically. The enabled
  // schedule JSON is written only after hyprsunset is running with the inert
  // profile; on failure the schedule is persisted off and the original conf
  // is restored from the backup when possible.
  function migrateSchedule() {
    if (root.migrating) return
    root.migrating = true
    var json = Model.serializeSchedule(true, root.steps, root.location, root.schedulePreset, root.fadeMinutes)
    migrateProcess.command = ["bash", "-lc", Model.migrationScript(Model.buildIdleConf(), json)]
    migrateProcess.running = true
  }

  function setScheduleEnabled(enabled) {
    root.cancelFade()
    root.scheduleEnabled = !!enabled
    root.saveSchedule()
    if (root.scheduleEnabled && !root.migrating) {
      // Turning the schedule on applies the current step right away.
      root.scheduleStartupPending = false
      root.applyDueStep()
    }
  }

  function setSchedulePreset(preset) {
    var next = preset === "dusk" ? "dusk" : "custom"
    if (next === root.schedulePreset) return
    root.stopPreview()
    root.cancelFade()
    root.schedulePreset = next
    root.selectedStep = 0
    if (next === "dusk") root.steps = Model.duskSteps()
    root.syncDuskDrafts()
    root.saveSchedule()
    if (next === "dusk" && root.scheduleEnabled && !root.migrating) {
      root.scheduleStartupPending = false
      root.applyDueStep()
    }
  }

  function commitFadeMinutes(value) {
    root.fadeMinutes = Model.clampFade(value)
    root.saveSchedule()
  }

  function applyIfActiveIn(times) {
    if (!root.scheduleEnabled || !root.scheduleLoaded || !root.loaded || root.migrating) return
    var active = Model.activeStep(root.steps, root.location, new Date())
    if (active && times.indexOf(active.spec) >= 0) {
      root.scheduleStartupPending = false
      root.applyDueStep()
    }
  }

  // Dusk ramp choices: daytime temperature at sunrise, peak warmth at sunset,
  // and the evening dim; the start temperature is halfway between daytime and
  // the peak.
  function commitDuskDay(value) {
    var day = Math.round(root.clamp(Number(value) || Model.MAX_TEMPERATURE, 1500, 6500))
    if (day >= Model.OFF_FROM) day = Model.MAX_TEMPERATURE
    root.duskDayDraft = day
    root.steps = Model.duskSteps(root.duskPeakDraft, root.duskDimDraft, day)
    root.saveSchedule()
    root.applyIfActiveIn(["sunrise"])
  }

  function commitDuskPeak(value) {
    var peak = Math.round(root.clamp(Number(value) || Model.DUSK_DEFAULT_PEAK, 1500, 5000))
    root.duskPeakDraft = peak
    root.steps = Model.duskSteps(peak, root.duskDimDraft, root.duskDayDraft)
    root.saveSchedule()
    root.applyIfActiveIn(["sunset-60", "sunset", "sunset+60"])
  }

  function commitDuskDim(value) {
    var dim = Math.round(Model.clampGamma(value))
    root.duskDimDraft = dim
    root.steps = Model.duskSteps(root.duskPeakDraft, dim, root.duskDayDraft)
    root.saveSchedule()
    root.applyIfActiveIn(["sunset+60"])
  }

  // ---- temporary on-screen preview while editing the dusk controls -------

  function previewState() {
    if (!root.previewing || !root.loaded) return
    var temp = Math.round(root.duskPeakDraft)
    var dim = Model.MAX_GAMMA
    if (root.previewKind === "day") {
      temp = Math.round(root.duskDayDraft)
      dim = Model.MAX_GAMMA
    } else if (root.previewKind === "dim") {
      temp = Math.round(root.duskPeakDraft)
      dim = Math.round(root.duskDimDraft)
    }
    root.cancelFade()
    root.temperature = temp >= Model.OFF_FROM ? root.maxTemperature : temp
    root.dimLevel = dim
    root.apply(root.stateCommand(temp, dim))
  }

  // Transient preview: editing a dusk control shows it on screen while
  // dragging, then returns to the schedule three seconds after the last
  // change (or immediately when leaving the Schedule page / popup). A
  // repeating watchdog checks the deadline, and restore always re-applies the
  // active scheduled step unconditionally so stale/optimistic state cannot
  // leave the preview stuck on screen.
  function startPreview(kind) {
    if (!root.loaded || root.previewing) return
    root.previewPrevWarm = root.warm
    root.previewPrevTemperature = Math.round(root.temperature)
    root.previewPrevDim = Math.round(root.dimLevel)
    root.previewing = true
    root.previewKind = kind || "warmth"
    root.previewTouchedAt = Date.now()
    root.previewState()
  }

  function markPreviewLive(kind) {
    if (!root.loaded) return
    if (!root.previewing) {
      root.startPreview(kind)
      return
    }
    root.previewKind = kind
    root.previewTouchedAt = Date.now()
    previewDebounce.restart()
  }

  function markPreview(kind) {
    if (!root.loaded) return
    if (!root.previewing) {
      root.startPreview(kind)
      return
    }
    root.previewKind = kind
    root.previewTouchedAt = Date.now()
    root.previewState()
  }

  function stopPreview() {
    previewDebounce.stop()
    if (!root.previewing) return
    root.previewing = false
    if (root.scheduleEnabled && root.scheduleLoaded && root.loaded && !root.migrating) {
      root.cancelFade()
      const step = Model.activeStep(root.steps, root.location, new Date())
      if (step) {
        const target = Math.round(step.temperature)
        const dim = Math.round(Model.clampGamma(step.dim === undefined ? 100 : step.dim))
        root.scheduleStartupPending = false
        root.temperature = target >= Model.OFF_FROM ? root.maxTemperature : target
        root.dimLevel = dim
        root.apply(root.stateCommand(target, dim))
        return
      }
    }
    if (root.loaded) {
      const temp = root.previewPrevWarm ? root.previewPrevTemperature : root.maxTemperature
      const dim = root.previewPrevDim
      root.temperature = root.previewPrevWarm ? Math.round(temp) : root.maxTemperature
      root.dimLevel = dim
      root.apply(root.stateCommand(temp, dim))
    }
  }

  // Editing the step that is active right now updates the screen immediately;
  // edits to other steps leave a manual adjustment alone.
  function applyEditedStep(index) {
    if (!root.scheduleEnabled || !root.scheduleLoaded || !root.loaded || root.migrating) return
    var active = Model.activeStep(root.steps, root.location, new Date())
    if (active && root.steps[index] && active.spec === root.steps[index].time) {
      root.scheduleStartupPending = false
      root.applyDueStep()
    }
  }

  function commitStepTime(index, text) {
    if (root.schedulePreset !== "custom") return false
    var time = Model.normalizeStepTime(text)
    if (time === null || index < 0 || index >= root.steps.length) return false
    var next = []
    for (let i = 0; i < root.steps.length; i++)
      next.push({ time: root.steps[i].time, temperature: root.steps[i].temperature, dim: root.steps[i].dim === undefined ? 100 : root.steps[i].dim })
    next[index].time = time
    root.steps = Model.sortSteps(next, root.location, new Date())
    root.selectedStep = 0
    for (let i = 0; i < root.steps.length; i++)
      if (root.steps[i].time === time) { root.selectedStep = i; break }
    root.saveSchedule()
    return true
  }

  function commitStepTemperature(index, value) {
    if (index < 0 || index >= root.steps.length) return
    var next = []
    for (let i = 0; i < root.steps.length; i++)
      next.push({ time: root.steps[i].time, temperature: root.steps[i].temperature, dim: root.steps[i].dim === undefined ? 100 : root.steps[i].dim })
    next[index].temperature = Model.clampTemperature(value)
    root.steps = next
    root.saveSchedule()
    root.applyEditedStep(index)
  }

  function commitStepDim(index, value) {
    if (index < 0 || index >= root.steps.length) return
    var next = []
    for (let i = 0; i < root.steps.length; i++)
      next.push({ time: root.steps[i].time, temperature: root.steps[i].temperature, dim: root.steps[i].dim === undefined ? 100 : root.steps[i].dim })
    next[index].dim = Model.clampGamma(value)
    root.steps = next
    root.saveSchedule()
    root.applyEditedStep(index)
  }

  function addStep() {
    if (root.schedulePreset !== "custom") return
    var next = []
    for (let i = 0; i < root.steps.length; i++)
      next.push({ time: root.steps[i].time, temperature: root.steps[i].temperature, dim: root.steps[i].dim === undefined ? 100 : root.steps[i].dim })
    var addedTime = Model.nextStepTime(root.steps, root.location, new Date())
    next.push({ time: addedTime, temperature: 3000, dim: 100 })
    root.steps = Model.sortSteps(next, root.location, new Date())
    for (let i = 0; i < root.steps.length; i++)
      if (root.steps[i].time === addedTime) { root.selectedStep = i; break }
    root.saveSchedule()
  }

  function removeStep(index) {
    if (root.schedulePreset !== "custom") return
    if (root.steps.length <= 2 || index < 0 || index >= root.steps.length) return
    var next = []
    for (let i = 0; i < root.steps.length; i++)
      if (i !== index) next.push({ time: root.steps[i].time, temperature: root.steps[i].temperature, dim: root.steps[i].dim === undefined ? 100 : root.steps[i].dim })
    root.steps = next
    if (root.selectedStep >= next.length) root.selectedStep = Math.max(0, next.length - 1)
    root.saveSchedule()
  }

  function setLocation(location) {
    root.location = location
    root.steps = Model.sortSteps(root.steps, root.location, new Date())
    root.saveSchedule()
  }

  // City / postcode lookup via OpenStreetMap Nominatim (only on explicit
  // request). Typing "lat, lon" sets coordinates directly without a network
  // call.
  function lookupCity() {
    if (root.geocoding) return
    var query = String(cityField.text || "").trim()
    root.geocodeResults = []
    root.geocodeError = ""
    if (query === "") {
      root.geocodeError = strings.t("location.query_empty")
      return
    }
    var pair = query.match(/^\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)\s*$/)
    if (pair) {
      const lat = Number(pair[1])
      const lon = Number(pair[2])
      if (isFinite(lat) && isFinite(lon) && Math.abs(lat) <= 90 && Math.abs(lon) <= 180) {
        cityField.text = lat.toFixed(2) + ", " + lon.toFixed(2)
        root.setLocation({ latitude: lat, longitude: lon })
        return
      }
      root.geocodeError = strings.t("location.lookup_none")
      return
    }
    root.geocoding = true
    // The query is passed as a positional argument, never interpolated into
    // the shell script. curl enforces a 64 KiB transfer cap and head bounds
    // what the collector can buffer, so an oversized response cannot stall
    // the shared shell process.
    geocodeProcess.command = [
      "bash", "-lc",
      "set -o pipefail; curl -fsSL --max-time 10 --max-filesize 65536"
        + " -A \"Wick-Omarchy-Plugin/1.0 (https://github.com/tertius/omarchy-wick)\""
        + " --get https://nominatim.openstreetmap.org/search"
        + " --data-urlencode \"q=$1\" --data-urlencode format=jsonv2 --data-urlencode limit=4"
        + " | head -c 65536",
      "wick-geocode", query
    ]
    geocodeProcess.running = true
  }

  function handleGeocode(exitCode, text) {
    root.geocoding = false
    if (exitCode !== 0) {
      root.geocodeResults = []
      root.geocodeError = strings.t("location.lookup_failed")
      return
    }
    var results = Model.parseGeocodeResults(text)
    root.geocodeResults = results
    root.geocodeError = results.length === 0 ? strings.t("location.lookup_none") : ""
  }

  function applyGeocodeResult(result) {
    if (!result) return
    root.geocodeResults = []
    root.geocodeError = ""
    cityField.text = result.label
    cityField.cursorPosition = 0
    root.setLocation({ latitude: result.latitude, longitude: result.longitude, label: result.label })
  }

  // ---- external monitors (DDC/CI) ---------------------------------------

  function probeBrightness() {
    if (!monitorProbe.running) monitorProbe.running = true
  }

  function readBrightness(text) {
    root.externalBrightness = Model.parseBrightness(text)
  }

  function setExternalBrightness(name, value) {
    if (!Model.isSafeMonitorName(name) || Model.isInternalMonitor(name)) return
    var percent = Math.round(root.clamp(Number(value) || 50, 1, 100))
    var next = {}
    for (const key in root.externalBrightness) next[key] = root.externalBrightness[key]
    next[name] = percent
    root.externalBrightness = next
    root.apply("omarchy-brightness-display-ddc " + name + " " + percent + "% >/dev/null 2>&1")
  }

  onPopupOpenChanged: {
    if (popupOpen) {
      root.todayStamp = new Date().toDateString()
      root.refresh()
      root.probeBrightness()
    } else root.stopPreview()
  }
  Component.onCompleted: {
    root.refresh()
    root.loadSchedule()
  }

  // Fires at the next scheduled transition (today or tomorrow) and re-arms.
  Timer {
    id: scheduleTimer
    repeat: false
    onTriggered: {
      root.todayStamp = new Date().toDateString()
      var step = Model.activeStep(root.steps, root.location, new Date())
      root.transitionToStep(step)
      root.scheduleNextTransition()
    }
  }

  // Drives an in-progress fade: a sample every 10 s until the fade completes.
  Timer {
    id: fadeTimer
    interval: 10000
    repeat: true
    onTriggered: root.fadeTick()
  }

  Process {
    id: probe
    command: ["bash", "-lc",
      "if omarchy-runs-hyprsunset; then printf '%s %s\\n' \"$(hyprctl hyprsunset temperature 2>/dev/null | head -n 1)\" \"$(hyprctl hyprsunset gamma 2>/dev/null | head -n 1)\"; else printf '6000 100\\n'; fi"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.readState(text)
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) root.loaded = true
    }
  }

  Process {
    id: applyProcess
    stdout: StdioCollector { waitForEnd: true }
    onExited: function() {
      if (root.commandQueue.length > 0) {
        root.runNextCommand()
        return
      }
      root.refresh()
    }
  }

  Process {
    id: scheduleLoadProcess
    command: ["bash", "-lc",
      "printf '%s\\n@@CONF@@\\n%s' \"$(cat ~/.config/omarchy/wick/schedule.json 2>/dev/null || true)\" \"$(cat ~/.config/hypr/hyprsunset.conf 2>/dev/null || true)\""]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.readSchedule(text)
    }
  }

  Process {
    id: geocodeProcess
    running: false
    stdout: StdioCollector { id: geocodeOut; waitForEnd: true }
    onExited: function(exitCode) { root.handleGeocode(exitCode, geocodeOut.text) }
  }

  Process {
    id: migrateProcess
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (text.trim() !== "") console.warn("wick: schedule take-over: " + text.trim())
    }
    onExited: function(exitCode) {
      root.migrating = false
      if (exitCode === 0) {
        root.confIdle = true
        root.syncSchedule()
        return
      }
      // Leave the schedule off and record that, so a restart does not retry
      // the take-over without fresh consent.
      root.scheduleEnabled = false
      var offJson = Model.serializeSchedule(false, root.steps, root.location, root.schedulePreset, root.fadeMinutes)
      root.apply(Model.scheduleWriteScript(offJson))
    }
  }

  Process {
    id: monitorProbe
    command: ["bash", "-lc",
      "hyprctl monitors -j 2>/dev/null | jq -r '.[] | select(.disabled != true) | .name' 2>/dev/null | grep -Ev '^(eDP|LVDS|DSI)-' | while read -r name; do percent=$(omarchy-brightness-display-ddc $name 2>/dev/null) || continue; case $percent in ''|*[!0-9]*) continue ;; esac; printf '%s %s\\n' $name $percent; done"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.readBrightness(text)
    }
  }

  Timer {
    id: previewDebounce
    interval: 140
    repeat: false
    onTriggered: root.previewState()
  }

  Timer {
    id: previewWatch
    interval: 400
    repeat: true
    running: root.previewing
    onTriggered: {
      if (root.previewing && Date.now() - root.previewTouchedAt >= 3000) root.stopPreview()
    }
  }

  // hyprsunset's scheduled profile changes are not observable from QML, so the
  // state is re-read when the pointer rests on the icon, besides at startup,
  // when the popup opens, and after every change this widget makes itself.
  HoverHandler {
    id: hover
    onHoveredChanged: if (hovered) root.refresh()
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰔎"
    active: root.warm
    tooltipText: root.tooltipText
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.toggle()
      else root.popupOpen = !root.popupOpen
    }
    onWheelMoved: function(delta) { root.stepTemperature(delta) }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(340))
    contentHeight: popup.fittedContentHeight(root.schedulePage ? scheduleColumn.implicitHeight : column.implicitHeight)

    // ---- main page --------------------------------------------------------

    Column {
      id: column
      visible: !root.schedulePage
      width: parent.width
      spacing: Style.space(10)

      Item {
        width: parent.width
        height: headerTitle.implicitHeight

        Text {
          id: headerTitle
          textFormat: Text.PlainText
          text: strings.t("popup.title")
          color: Commons.Color.popups.text
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
          font.bold: true
        }

        Text {
          anchors.right: parent.right
          anchors.baseline: headerTitle.baseline
          textFormat: Text.PlainText
          text: root.warm ? strings.t("state.on").arg(root.temperature) : strings.t("state.off")
          color: root.warm ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.5)
          font.family: Style.font.family
          font.pixelSize: Style.font.body
        }
      }

      Row {
        spacing: Style.space(6)

        Button {
          text: strings.t("preset.off")
          selected: !root.warm
          bordered: true
          foreground: Commons.Color.popups.text
          onClicked: root.turnOff()
        }

        Button {
          text: strings.t("preset.night")
          selected: root.warm && Math.round(root.temperature) === 4000
          bordered: true
          foreground: Commons.Color.popups.text
          onClicked: root.setTemperature(4000)
        }

        Button {
          text: strings.t("preset.sleep")
          selected: root.warm && Math.round(root.temperature) === 3000
          bordered: true
          foreground: Commons.Color.popups.text
          onClicked: root.setTemperature(3000)
        }

        Button {
          text: strings.t("preset.deep")
          selected: root.warm && Math.round(root.temperature) === 2200
          bordered: true
          foreground: Commons.Color.popups.text
          onClicked: root.setTemperature(2200)
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(2)

        Item {
          width: parent.width
          height: tempLabel.implicitHeight

          Text {
            id: tempLabel
            textFormat: Text.PlainText
            text: strings.t("temp.label")
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          Text {
            anchors.right: parent.right
            anchors.baseline: tempLabel.baseline
            textFormat: Text.PlainText
            text: strings.t("temp.value").arg(root.temperature)
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }
        }

        PanelSlider {
          bar: root.bar
          width: parent.width
          minimum: root.minTemperature
          maximum: root.maxTemperature
          step: 100
          integer: true
          value: root.temperature
          onMoved: function(value) { root.temperature = Math.round(value) }
          onReleased: function(value) { root.setTemperature(Math.round(value)) }
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(2)

        Item {
          width: parent.width
          height: dimLabel.implicitHeight

          Text {
            id: dimLabel
            textFormat: Text.PlainText
            text: strings.t("dim.label")
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          Text {
            anchors.right: parent.right
            anchors.baseline: dimLabel.baseline
            textFormat: Text.PlainText
            text: strings.t("dim.value").arg(Math.round(root.dimLevel))
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }
        }

        PanelSlider {
          bar: root.bar
          width: parent.width
          minimum: root.minDim
          maximum: root.maxDim
          step: 1
          integer: true
          value: root.dimLevel
          onMoved: function(value) { root.dimLevel = Math.round(value) }
          onReleased: function(value) { root.setDim(Math.round(value)) }
        }
      }

      // Hardware brightness of external monitors over DDC/CI. Only monitors
      // that answered are listed; the laptop panel has its own backlight keys.
      Repeater {
        model: root.externalNames

        delegate: Column {
          id: brightnessColumn
          required property var modelData
          required property int index
          width: column.width
          spacing: Style.space(2)

          property int draftBrightness: root.externalBrightness[modelData] || 50

          Item {
            width: parent.width
            height: brightnessLabel.implicitHeight

            Text {
              id: brightnessLabel
              anchors.left: parent.left
              anchors.right: brightnessValue.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: strings.t("brightness.label").arg(brightnessColumn.modelData)
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.body
            }

            Text {
              id: brightnessValue
              anchors.right: parent.right
              anchors.baseline: brightnessLabel.baseline
              textFormat: Text.PlainText
              text: strings.t("brightness.value").arg(brightnessColumn.draftBrightness)
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.body
            }
          }

          PanelSlider {
            bar: root.bar
            width: parent.width
            minimum: 1
            maximum: 100
            step: 1
            integer: true
            value: brightnessColumn.draftBrightness
            onMoved: function(value) { brightnessColumn.draftBrightness = Math.round(value) }
            onReleased: function(value) { root.setExternalBrightness(brightnessColumn.modelData, Math.round(value)) }
          }
        }
      }

      Button {
        width: parent.width
        text: strings.t("schedule.open").arg(root.scheduleSummary)
        bordered: true
        foreground: Commons.Color.popups.text
        onClicked: {
          root.loadSchedule()
          root.schedulePage = true
        }
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: strings.t("popup.hint")
        color: Qt.darker(Commons.Color.popups.text, 1.5)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }
    }

    // ---- schedule page ----------------------------------------------------

    Column {
      id: scheduleColumn
      visible: root.schedulePage
      width: parent.width
      spacing: Style.space(10)

      Item {
        width: parent.width
        height: Math.max(backButton.implicitHeight, scheduleTitle.implicitHeight)

        Button {
          id: backButton
          text: strings.t("schedule.back")
          bordered: true
          foreground: Commons.Color.popups.text
          onClicked: {
            root.stopPreview()
            root.schedulePage = false
          }
        }

        Text {
          id: scheduleTitle
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: strings.t("schedule.title")
          color: Commons.Color.popups.text
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
          font.bold: true
        }
      }

      Item {
        width: parent.width
        height: Math.max(scheduleEnabledLabel.implicitHeight, scheduleSwitch.implicitHeight)

        Text {
          id: scheduleEnabledLabel
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: strings.t("schedule.enabled")
          color: Commons.Color.popups.text
          font.family: Style.font.family
          font.pixelSize: Style.font.body
        }

        ToggleSwitch {
          id: scheduleSwitch
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          checked: root.scheduleEnabled
          foreground: Commons.Color.popups.text
          onToggled: root.setScheduleEnabled(!root.scheduleEnabled)
        }
      }

      // Schedule preset: dusk ramp around sunset, or fully custom steps.
      Column {
        width: parent.width
        spacing: Style.space(4)

        Text {
          textFormat: Text.PlainText
          text: strings.t("schedule.preset.label")
          color: Qt.darker(Commons.Color.popups.text, 1.5)
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        Row {
          width: parent.width
          spacing: Style.space(6)

          Button {
            width: (scheduleColumn.width - Style.space(6)) / 2
            text: strings.t("schedule.preset.dusk")
            selected: root.schedulePreset === "dusk"
            bordered: true
            foreground: Commons.Color.popups.text
            onClicked: root.setSchedulePreset("dusk")
          }

          Button {
            width: (scheduleColumn.width - Style.space(6)) / 2
            text: strings.t("schedule.preset.custom")
            selected: root.schedulePreset !== "dusk"
            bordered: true
            foreground: Commons.Color.popups.text
            onClicked: root.setSchedulePreset("custom")
          }
        }
      }

      // Fade duration for scheduled transitions.
      Column {
        width: parent.width
        spacing: Style.space(2)

        Item {
          width: parent.width
          height: Math.max(fadeCaption.implicitHeight, fadeValue.implicitHeight)

          Text {
            id: fadeCaption
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            textFormat: Text.PlainText
            text: strings.t("schedule.fade.label")
            color: Qt.darker(Commons.Color.popups.text, 1.5)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }

          Text {
            id: fadeValue
            anchors.right: parent.right
            anchors.baseline: fadeCaption.baseline
            textFormat: Text.PlainText
            text: root.fadeMinutes <= 0
              ? strings.t("schedule.fade.instant")
              : strings.t("schedule.fade.value").arg(root.fadeMinutes)
            color: Qt.darker(Commons.Color.popups.text, 1.5)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
        }

        PanelSlider {
          bar: root.bar
          width: parent.width
          minimum: Model.FADE_MIN
          maximum: Model.FADE_MAX
          step: Model.FADE_STEP
          integer: true
          value: root.fadeMinutes
          onMoved: function(value) { root.fadeMinutes = Math.round(value) }
          onReleased: function(value) { root.commitFadeMinutes(Math.round(value)) }
        }
      }

      // Dusk ramp: only peak warmth at sunset + evening dim are choices.
      Column {
        visible: root.schedulePreset === "dusk"
        width: parent.width
        spacing: Style.space(8)

        Column {
          width: parent.width
          spacing: Style.space(2)

          Item {
            width: parent.width
            height: Math.max(dayCaption.implicitHeight, dayFieldRow.implicitHeight)

            Text {
              id: dayCaption
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: strings.t("schedule.dusk.day")
              color: Qt.darker(Commons.Color.popups.text, 1.5)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Row {
              id: dayFieldRow
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(3)

              TextField {
                id: dayInput
                width: Style.space(56)
                horizontalAlignment: TextInput.AlignRight
                selectByMouse: true
                foreground: Commons.Color.popups.text
                validator: IntValidator { bottom: 1500; top: 6500 }
                text: String(Math.round(root.duskDayDraft))
                onEditingFinished: {
                  var value = parseInt(text, 10)
                  if (!isNaN(value)) root.commitDuskDay(value)
                  text = Qt.binding(function() { return String(Math.round(root.duskDayDraft)) })
                  root.markPreview("day")
                }
              }

              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: "K"
                color: Qt.darker(Commons.Color.popups.text, 1.5)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }
          }

          PanelSlider {
            bar: root.bar
            width: parent.width
            minimum: 1500
            maximum: 6500
            step: 100
            integer: true
            value: root.duskDayDraft
            onMoved: function(value) {
              root.duskDayDraft = Math.round(value)
              root.markPreviewLive("day")
            }
            onReleased: function(value) { root.commitDuskDay(Math.round(value)); root.markPreview("day") }
          }

          Row {
            id: dayPresets
            width: parent.width
            spacing: Style.space(4)

            Repeater {
              model: Model.DUSK_DAY_PRESETS

              delegate: Rectangle {
                id: dayPresetChip
                required property var modelData
                readonly property bool active: Math.round(root.duskDayDraft) === dayPresetChip.modelData
                width: (dayPresets.width - Style.space(4) * (Model.DUSK_DAY_PRESETS.length - 1)) / Model.DUSK_DAY_PRESETS.length
                height: Style.space(24)
                radius: height / 2
                color: dayPresetChip.active ? Style.selectedAccentFill : "transparent"
                border.width: 1
                border.color: dayPresetChip.active ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.8)

                Text {
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: dayPresetChip.modelData >= Model.OFF_FROM ? strings.t("schedule.dusk.off") : dayPresetChip.modelData + " K"
                  color: dayPresetChip.active ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.3)
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: {
                    root.duskDayDraft = dayPresetChip.modelData
                    root.commitDuskDay(dayPresetChip.modelData)
                    root.markPreview("day")
                  }
                }
              }
            }
          }
        }

        Column {
          width: parent.width
          spacing: Style.space(2)

          Item {
            width: parent.width
            height: Math.max(warmthCaption.implicitHeight, warmthFieldRow.implicitHeight)

            Text {
              id: warmthCaption
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: strings.t("schedule.dusk.warmth")
              color: Qt.darker(Commons.Color.popups.text, 1.5)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Row {
              id: warmthFieldRow
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(3)

              TextField {
                id: warmthInput
                width: Style.space(56)
                horizontalAlignment: TextInput.AlignRight
                selectByMouse: true
                foreground: Commons.Color.popups.text
                validator: IntValidator { bottom: 1500; top: 5000 }
                text: String(Math.round(root.duskPeakDraft))
                onEditingFinished: {
                  var value = parseInt(text, 10)
                  if (!isNaN(value)) root.commitDuskPeak(value)
                  text = Qt.binding(function() { return String(Math.round(root.duskPeakDraft)) })
                  root.markPreview("warmth")
                }
              }

              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: "K"
                color: Qt.darker(Commons.Color.popups.text, 1.5)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }
          }

          PanelSlider {
            bar: root.bar
            width: parent.width
            minimum: 1500
            maximum: 5000
            step: 100
            integer: true
            value: root.duskPeakDraft
            onMoved: function(value) {
              root.duskPeakDraft = Math.round(value)
              root.markPreviewLive("warmth")
            }
            onReleased: function(value) { root.commitDuskPeak(Math.round(value)); root.markPreview("warmth") }
          }

          Row {
            id: warmthPresets
            width: parent.width
            spacing: Style.space(4)

            Repeater {
              model: Model.DUSK_WARMTH_PRESETS

              delegate: Rectangle {
                id: presetChip
                required property var modelData
                readonly property bool active: Math.round(root.duskPeakDraft) === presetChip.modelData
                width: (warmthPresets.width - Style.space(4) * (Model.DUSK_WARMTH_PRESETS.length - 1)) / Model.DUSK_WARMTH_PRESETS.length
                height: Style.space(24)
                radius: height / 2
                color: presetChip.active ? Style.selectedAccentFill : "transparent"
                border.width: 1
                border.color: presetChip.active ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.8)

                Text {
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: presetChip.modelData + " K"
                  color: presetChip.active ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.3)
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: {
                    root.commitDuskPeak(presetChip.modelData)
                    root.markPreview("warmth")
                  }
                }
              }
            }
          }
        }

        Column {
          width: parent.width
          spacing: Style.space(2)

          Item {
            width: parent.width
            height: Math.max(dimCaption.implicitHeight, eveningDimRow.implicitHeight)

            Text {
              id: dimCaption
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: strings.t("schedule.dusk.dim")
              color: Qt.darker(Commons.Color.popups.text, 1.5)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Row {
              id: eveningDimRow
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(3)

              TextField {
                id: eveningDimInput
                width: Style.space(56)
                horizontalAlignment: TextInput.AlignRight
                selectByMouse: true
                foreground: Commons.Color.popups.text
                validator: IntValidator { bottom: root.minDim; top: root.maxDim }
                text: String(Math.round(root.duskDimDraft))
                onEditingFinished: {
                  var value = parseInt(text, 10)
                  if (!isNaN(value)) root.commitDuskDim(value)
                  text = Qt.binding(function() { return String(Math.round(root.duskDimDraft)) })
                  root.markPreview("dim")
                }
              }

              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: "%"
                color: Qt.darker(Commons.Color.popups.text, 1.5)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }
          }

          PanelSlider {
            bar: root.bar
            width: parent.width
            minimum: root.minDim
            maximum: root.maxDim
            step: 1
            integer: true
            value: root.duskDimDraft
            onMoved: function(value) {
              root.duskDimDraft = Math.round(value)
              root.markPreviewLive("dim")
            }
            onReleased: function(value) { root.commitDuskDim(Math.round(value)); root.markPreview("dim") }
          }
        }

        // Dusk timeline: daylight → warm start → sunset → settled night.
        Column {
          width: parent.width
          spacing: Style.space(4)

          Rectangle {
            visible: root.duskTimes !== null
            width: parent.width
            height: Style.space(8)
            radius: height / 2
            gradient: Gradient {
              orientation: Gradient.Horizontal
              GradientStop { position: 0.0; color: Qt.darker(Commons.Color.popups.text, 2.0) }
              GradientStop { position: 0.80; color: "#ffc37d" }
              GradientStop { position: 0.90; color: "#ff9a4d" }
              GradientStop { position: 1.0; color: "#a85622" }
            }
          }

          Text {
            width: parent.width
            textFormat: Text.PlainText
            visible: root.duskTimes !== null
            text: root.duskTimes !== null
              ? strings.t("schedule.dusk.times").arg(root.duskTimes.sunrise).arg(root.duskTimes.warm).arg(root.duskTimes.sunset).arg(root.duskTimes.settled)
              : ""
            color: Qt.darker(Commons.Color.popups.text, 1.5)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          Text {
            width: parent.width
            textFormat: Text.PlainText
            visible: root.duskTimes === null && root.location !== null
            text: strings.t("location.polar")
            color: Qt.darker(Commons.Color.popups.text, 1.5)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }
        }
      }

      // Custom steps: compact rows; the selected row expands its editor.
      Repeater {
        model: root.schedulePreset === "custom" ? root.steps : []

        delegate: Column {
          id: stepColumn
          required property var modelData
          required property int index
          width: scheduleColumn.width
          spacing: Style.space(2)

          property bool expanded: root.schedulePreset === "custom" && root.selectedStep === stepColumn.index
          property real draftTemperature: modelData.temperature
          property real draftDim: Model.clampGamma(modelData.dim === undefined || modelData.dim === null ? 100 : modelData.dim)

          readonly property string resolvedLabel: {
            if (root.todayStamp === "") return ""
            var minutes = Model.resolveStepMinutes(stepColumn.modelData, root.location, new Date())
            return minutes === null ? "" : Model.formatMinutes(minutes)
          }

          Item {
            width: parent.width
            height: Math.max(stepTime.implicitHeight, removeButton.implicitHeight)

            MouseArea {
              anchors.left: parent.left
              anchors.right: removeButton.visible ? removeButton.left : parent.right
              anchors.top: parent.top
              anchors.bottom: parent.bottom
              cursorShape: Qt.PointingHandCursor
              onClicked: root.selectedStep = stepColumn.index
            }

            Row {
              anchors.left: parent.left
              anchors.right: removeButton.visible ? removeButton.left : parent.right
              anchors.rightMargin: removeButton.visible ? Style.space(6) : 0
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(8)

              Text {
                id: stepTime
                textFormat: Text.PlainText
                text: {
                  var when = stepColumn.modelData.time
                  if (Model.isSolarTime(when) && stepColumn.resolvedLabel !== "")
                    when = when + " (" + stepColumn.resolvedLabel + ")"
                  return when
                }
                color: stepColumn.expanded ? Commons.Color.accent : Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                font.bold: true
              }

              Text {
                width: Math.max(0, parent.width - stepTime.implicitWidth - Style.space(8))
                elide: Text.ElideRight
                textFormat: Text.PlainText
                text: strings.t("schedule.step_values").arg(root.temperatureLabel(stepColumn.draftTemperature)).arg(Math.round(stepColumn.draftDim))
                color: Qt.darker(Commons.Color.popups.text, 1.5)
                font.family: Style.font.family
                font.pixelSize: Style.font.body
              }
            }

            Button {
              id: removeButton
              visible: root.steps.length > 2
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              text: "✕"
              tooltipText: strings.t("schedule.remove")
              bordered: true
              foreground: Commons.Color.popups.text
              onClicked: root.removeStep(stepColumn.index)
            }
          }

          Column {
            visible: stepColumn.expanded
            width: parent.width
            spacing: Style.space(4)

            Row {
              spacing: Style.space(6)

              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: strings.t("schedule.time_label")
                color: Qt.darker(Commons.Color.popups.text, 1.5)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }

              TextField {
                id: timeField
                width: Style.space(88)
                text: stepColumn.modelData.time
                maximumLength: 10
                selectByMouse: true
                placeholderText: strings.t("schedule.time_placeholder")
                horizontalAlignment: TextInput.AlignHCenter
                foreground: Commons.Color.popups.text
                onEditingFinished: {
                  if (!root.commitStepTime(stepColumn.index, text)) text = stepColumn.modelData.time
                }
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(2)

              Item {
                width: parent.width
                height: Math.max(stepTempCaption.implicitHeight, stepTempValue.implicitHeight)

                Text {
                  id: stepTempCaption
                  anchors.left: parent.left
                  anchors.bottom: parent.bottom
                  textFormat: Text.PlainText
                  text: strings.t("temp.label")
                  color: Qt.darker(Commons.Color.popups.text, 1.5)
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }

                Text {
                  id: stepTempValue
                  anchors.right: parent.right
                  anchors.baseline: stepTempCaption.baseline
                  textFormat: Text.PlainText
                  text: root.temperatureLabel(stepColumn.draftTemperature)
                  color: Qt.darker(Commons.Color.popups.text, 1.5)
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }
              }

              PanelSlider {
                bar: root.bar
                width: parent.width
                minimum: root.minTemperature
                maximum: root.maxTemperature
                step: 100
                integer: true
                value: stepColumn.draftTemperature
                onMoved: function(value) { stepColumn.draftTemperature = Math.round(value) }
                onReleased: function(value) { root.commitStepTemperature(stepColumn.index, Math.round(value)) }
              }

              Row {
                id: stepTempPresets
                width: parent.width
                spacing: Style.space(4)

                Repeater {
                  model: Model.DUSK_WARMTH_PRESETS

                  delegate: Rectangle {
                    id: stepPresetChip
                    required property var modelData
                    readonly property bool active: Math.round(stepColumn.draftTemperature) === stepPresetChip.modelData
                    width: (stepTempPresets.width - Style.space(4) * (Model.DUSK_WARMTH_PRESETS.length - 1)) / Model.DUSK_WARMTH_PRESETS.length
                    height: Style.space(24)
                    radius: height / 2
                    color: stepPresetChip.active ? Style.selectedAccentFill : "transparent"
                    border.width: 1
                    border.color: stepPresetChip.active ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.8)

                    Text {
                      anchors.centerIn: parent
                      textFormat: Text.PlainText
                      text: stepPresetChip.modelData + " K"
                      color: stepPresetChip.active ? Commons.Color.accent : Qt.darker(Commons.Color.popups.text, 1.3)
                      font.family: Style.font.family
                      font.pixelSize: Style.font.caption
                    }

                    MouseArea {
                      anchors.fill: parent
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.commitStepTemperature(stepColumn.index, stepPresetChip.modelData)
                    }
                  }
                }
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(2)

              Item {
                width: parent.width
                height: Math.max(stepDimCaption.implicitHeight, stepDimValue.implicitHeight)

                Text {
                  id: stepDimCaption
                  anchors.left: parent.left
                  anchors.bottom: parent.bottom
                  textFormat: Text.PlainText
                  text: strings.t("dim.label")
                  color: Qt.darker(Commons.Color.popups.text, 1.5)
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }

                Text {
                  id: stepDimValue
                  anchors.right: parent.right
                  anchors.baseline: stepDimCaption.baseline
                  textFormat: Text.PlainText
                  text: strings.t("dim.value").arg(Math.round(stepColumn.draftDim))
                  color: Qt.darker(Commons.Color.popups.text, 1.5)
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }
              }

              PanelSlider {
                bar: root.bar
                width: parent.width
                minimum: root.minDim
                maximum: root.maxDim
                step: 1
                integer: true
                value: stepColumn.draftDim
                onMoved: function(value) { stepColumn.draftDim = Math.round(value) }
                onReleased: function(value) { root.commitStepDim(stepColumn.index, Math.round(value)) }
              }
            }
          }
        }
      }

      Button {
        width: parent.width
        visible: root.schedulePreset === "custom"
        text: strings.t("schedule.add")
        bordered: true
        foreground: Commons.Color.popups.text
        onClicked: root.addStep()
      }

      // Location: look up a city/postcode via OpenStreetMap Nominatim.
      Column {
        width: parent.width
        spacing: Style.space(4)

        Row {
          width: parent.width
          spacing: Style.space(6)

          TextField {
            id: cityField
            width: scheduleColumn.width - lookupButton.width - Style.space(6)
            maximumLength: 80
            selectByMouse: true
            placeholderText: strings.t("location.search_placeholder")
            foreground: Commons.Color.popups.text
            onAccepted: root.lookupCity()
          }

          Button {
            id: lookupButton
            text: root.geocoding ? strings.t("location.lookup_busy") : strings.t("location.lookup")
            bordered: true
            enabled: !root.geocoding && String(cityField.text).trim() !== ""
            foreground: Commons.Color.popups.text
            onClicked: root.lookupCity()
          }
        }

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: root.locationCaption
          color: Qt.darker(Commons.Color.popups.text, 1.5)
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        Column {
          width: parent.width
          spacing: Style.space(2)
          visible: root.geocodeResults.length > 0

          Repeater {
            model: root.geocodeResults

            delegate: Rectangle {
              id: geocodeRow
              required property var modelData
              width: parent.width
              height: Math.max(geocodeLabel.implicitHeight + Style.space(4), Style.space(26))
              radius: Style.space(4)
              color: "transparent"
              border.width: 1
              border.color: Qt.darker(Commons.Color.popups.text, 1.8)

              Text {
                id: geocodeLabel
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: Style.space(6)
                anchors.rightMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter
                elide: Text.ElideRight
                textFormat: Text.PlainText
                text: geocodeRow.modelData.label
                color: Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.applyGeocodeResult(geocodeRow.modelData)
              }
            }
          }
        }

        Text {
          width: parent.width
          visible: root.geocodeError !== ""
          textFormat: Text.PlainText
          text: root.geocodeError
          color: Qt.darker(Commons.Color.popups.text, 1.5)
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        Text {
          width: parent.width
          visible: root.schedulePreset === "custom"
          textFormat: Text.PlainText
          text: root.solarInfo
          color: Qt.darker(Commons.Color.popups.text, 1.5)
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }

      Text {
        width: parent.width
        visible: root.schedulePreset === "custom" || !root.scheduleEnabled
        textFormat: Text.PlainText
        text: root.scheduleEnabled ? strings.t("schedule.hint") : strings.t("schedule.disabled_hint")
        color: Qt.darker(Commons.Color.popups.text, 1.5)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }
    }
  }
}
