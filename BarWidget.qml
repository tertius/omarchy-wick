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
  property bool confIdle: true
  property bool migrating: false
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

  function close() { root.popupOpen = false }

  function clamp(value, min, max) {
    return Math.max(min, Math.min(max, value))
  }

  function temperatureLabel(value) {
    return value >= Model.OFF_FROM
      ? strings.t("temperature.off")
      : strings.t("temperature.value").arg(Math.round(value))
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
    root.applyDueStep()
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
    var next = Math.round(root.clamp(Number(value) || root.maxDim, root.minDim, root.maxDim))
    root.dimLevel = next
    root.apply("hyprctl hyprsunset gamma " + next)
  }

  function turnOff() {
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
    latField.text = root.location ? String(root.location.latitude) : ""
    lonField.text = root.location ? String(root.location.longitude) : ""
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
    root.confIdle = Model.isIdleConf(confText)
    root.todayStamp = new Date().toDateString()
    root.scheduleLoaded = true
    root.refreshLocationTexts()
    // A custom hyprsunset.conf with no Wick schedule yet is not consent to
    // replace it: start with the schedule off until the user turns it on.
    if (!root.confIdle && jsonText.trim() === "") root.scheduleEnabled = false
    // Enabling the schedule is the explicit opt-in to let Wick manage the
    // screen: only then is a custom hyprsunset.conf backed up and replaced by
    // an inert profile. Without a schedule the file is left untouched.
    if (!root.confIdle && root.scheduleEnabled && !root.migrating) {
      root.migrateSchedule()
      return
    }
    root.syncSchedule()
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
    if (!root.scheduleEnabled || !root.scheduleLoaded || !root.loaded) return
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
    if (root.scheduleEnabled && !root.confIdle && !root.migrating) {
      // First save with the schedule on: take over hyprsunset first, then
      // persist the JSON (migrateSchedule calls back once the conf is inert).
      root.migrateSchedule()
      return
    }
    var json = Model.serializeSchedule(root.scheduleEnabled, root.steps, root.location)
    var script = [
      "mkdir -p \"$HOME/.config/omarchy/wick\"",
      "cat > \"$HOME/.config/omarchy/wick/schedule.json\" <<'OMARCHY_WICK_JSON'",
      json.replace(/\n$/, ""),
      "OMARCHY_WICK_JSON"
    ].join("\n")
    root.apply(script)
    root.syncSchedule()
  }

  // hyprsunset's own profiles are replaced by an inert identity-only profile
  // (after backing up the original): the widget applies the schedule itself,
  // so daily solar shifts need no hyprsunset restarts. Restart hyprsunset once
  // so profiles it loaded at login stop firing, then persist and apply the
  // current step. Runs only after the user turns the schedule on.
  function migrateSchedule() {
    root.migrating = true
    var lines = [
      "mkdir -p \"$HOME/.config/omarchy/wick\" \"$HOME/.config/hypr\"",
      "if [ -f \"$HOME/.config/hypr/hyprsunset.conf\" ] && [ ! -f \"$HOME/.config/omarchy/wick/hyprsunset.conf.bak\" ]; then cp -p \"$HOME/.config/hypr/hyprsunset.conf\" \"$HOME/.config/omarchy/wick/hyprsunset.conf.bak\"; fi",
      "cat > \"$HOME/.config/hypr/hyprsunset.conf\" <<'OMARCHY_WICK_CONF'",
      Model.buildIdleConf().replace(/\n$/, ""),
      "OMARCHY_WICK_CONF",
      // Wait for the old hyprsunset to exit before starting the new one:
      // launching while it still holds its socket makes the new instance
      // exit at once (omarchy restart hyprsunset has this race too). Launch
      // once and wait for its IPC socket instead of relaunching early, or two
      // instances fight over the socket and leave it refusing connections.
      "pkill -x hyprsunset 2>/dev/null || true",
      "for _ in {1..50}; do pgrep -x hyprsunset >/dev/null 2>&1 || break; sleep 0.1; done",
      "setsid uwsm-app -- hyprsunset >/dev/null 2>&1 &",
      "for _ in {1..80}; do omarchy-runs-hyprsunset && hyprctl hyprsunset temperature >/dev/null 2>&1 && break; sleep 0.1; done",
      "if ! omarchy-runs-hyprsunset; then setsid uwsm-app -- hyprsunset >/dev/null 2>&1 & sleep 2; fi"
    ]
    root.apply(lines.join("\n"))
    root.migrating = false
    root.confIdle = true
    root.saveSchedule()
  }

  function setScheduleEnabled(enabled) {
    root.scheduleEnabled = !!enabled
    root.saveSchedule()
  }

  function commitStepTime(index, text) {
    var time = Model.normalizeStepTime(text)
    if (time === null || index < 0 || index >= root.steps.length) return false
    var next = []
    for (let i = 0; i < root.steps.length; i++)
      next.push({ time: root.steps[i].time, temperature: root.steps[i].temperature, dim: root.steps[i].dim === undefined ? 100 : root.steps[i].dim })
    next[index].time = time
    root.steps = Model.sortSteps(next, root.location, new Date())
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
  }

  function commitStepDim(index, value) {
    if (index < 0 || index >= root.steps.length) return
    var next = []
    for (let i = 0; i < root.steps.length; i++)
      next.push({ time: root.steps[i].time, temperature: root.steps[i].temperature, dim: root.steps[i].dim === undefined ? 100 : root.steps[i].dim })
    next[index].dim = Model.clampGamma(value)
    root.steps = next
    root.saveSchedule()
  }

  function addStep() {
    var next = []
    for (let i = 0; i < root.steps.length; i++)
      next.push({ time: root.steps[i].time, temperature: root.steps[i].temperature, dim: root.steps[i].dim === undefined ? 100 : root.steps[i].dim })
    next.push({ time: Model.nextStepTime(root.steps, root.location, new Date()), temperature: 3000, dim: 100 })
    root.steps = Model.sortSteps(next, root.location, new Date())
    root.saveSchedule()
  }

  function removeStep(index) {
    if (root.steps.length <= 2 || index < 0 || index >= root.steps.length) return
    var next = []
    for (let i = 0; i < root.steps.length; i++)
      if (i !== index) next.push({ time: root.steps[i].time, temperature: root.steps[i].temperature, dim: root.steps[i].dim === undefined ? 100 : root.steps[i].dim })
    root.steps = next
    root.saveSchedule()
  }

  function setLocation(location) {
    root.location = location
    root.steps = Model.sortSteps(root.steps, root.location, new Date())
    root.saveSchedule()
  }

  // Both coordinate fields are committed together: empty clears the location,
  // a single filled field waits for the other, and a full invalid pair is
  // rejected so the fields can be reset to the last good coordinates.
  function commitLocation(latText, lonText) {
    var latRaw = String(latText === undefined || latText === null ? "" : latText).trim()
    var lonRaw = String(lonText === undefined || lonText === null ? "" : lonText).trim()
    if (latRaw === "" && lonRaw === "") {
      if (root.location !== null) root.setLocation(null)
      return true
    }
    var latitude = Number(latRaw)
    var longitude = Number(lonRaw)
    if (latRaw === "" || lonRaw === "" || !isFinite(latitude) || !isFinite(longitude)
        || Math.abs(latitude) > 90 || Math.abs(longitude) > 180) return false
    if (root.location && Number(root.location.latitude) === latitude && Number(root.location.longitude) === longitude) return true
    root.setLocation({ latitude: latitude, longitude: longitude })
    return true
  }

  function handleLocationEdited() {
    var latRaw = String(latField.text || "").trim()
    var lonRaw = String(lonField.text || "").trim()
    if (latRaw === "" && lonRaw === "") {
      if (root.location !== null) root.setLocation(null)
      return
    }
    if (latRaw === "" || lonRaw === "") return
    if (!root.commitLocation(latRaw, lonRaw)) root.refreshLocationTexts()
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
    }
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
      root.applyDueStep()
      root.scheduleNextTransition()
    }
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
    id: monitorProbe
    command: ["bash", "-lc",
      "hyprctl monitors -j 2>/dev/null | jq -r '.[] | select(.disabled != true) | .name' 2>/dev/null | grep -Ev '^(eDP|LVDS|DSI)-' | while read -r name; do percent=$(omarchy-brightness-display-ddc $name 2>/dev/null) || continue; case $percent in ''|*[!0-9]*) continue ;; esac; printf '%s %s\\n' $name $percent; done"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.readBrightness(text)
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
          onClicked: root.schedulePage = false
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

      // Coordinates for sunrise/sunset steps. Both fields commit together.
      Column {
        width: parent.width
        spacing: Style.space(4)

        Row {
          width: parent.width
          spacing: Style.space(8)

          Column {
            width: (scheduleColumn.width - Style.space(8)) / 2
            spacing: Style.space(2)

            Text {
              textFormat: Text.PlainText
              text: strings.t("location.lat")
              color: Qt.darker(Commons.Color.popups.text, 1.5)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            TextField {
              id: latField
              width: parent.width
              maximumLength: 10
              selectByMouse: true
              placeholderText: strings.t("location.lat_placeholder")
              foreground: Commons.Color.popups.text
              onEditingFinished: root.handleLocationEdited()
            }
          }

          Column {
            width: (scheduleColumn.width - Style.space(8)) / 2
            spacing: Style.space(2)

            Text {
              textFormat: Text.PlainText
              text: strings.t("location.lon")
              color: Qt.darker(Commons.Color.popups.text, 1.5)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            TextField {
              id: lonField
              width: parent.width
              maximumLength: 10
              selectByMouse: true
              placeholderText: strings.t("location.lon_placeholder")
              foreground: Commons.Color.popups.text
              onEditingFinished: root.handleLocationEdited()
            }
          }
        }

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: root.solarInfo
          color: Qt.darker(Commons.Color.popups.text, 1.5)
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }

      Repeater {
        model: root.steps

        delegate: Column {
          id: stepColumn
          required property var modelData
          required property int index
          width: scheduleColumn.width
          spacing: Style.space(2)

          property real draftTemperature: modelData.temperature
          property real draftDim: Model.clampGamma(modelData.dim === undefined || modelData.dim === null ? 100 : modelData.dim)

          readonly property string resolvedLabel: {
            if (root.todayStamp === "") return ""
            var minutes = Model.resolveStepMinutes(stepColumn.modelData, root.location, new Date())
            return minutes === null ? "" : Model.formatMinutes(minutes)
          }

          Item {
            width: parent.width
            height: timeField.implicitHeight

            Text {
              id: stepLabel
              anchors.left: parent.left
              anchors.right: timeField.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: Model.isSolarTime(stepColumn.modelData.time) && stepColumn.resolvedLabel !== ""
                ? strings.t("schedule.step_temp_resolved").arg(stepColumn.index + 1).arg(root.temperatureLabel(stepColumn.draftTemperature)).arg(stepColumn.resolvedLabel)
                : strings.t("schedule.step_temp").arg(stepColumn.index + 1).arg(root.temperatureLabel(stepColumn.draftTemperature))
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.body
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

            TextField {
              id: timeField
              anchors.right: removeButton.visible ? removeButton.left : parent.right
              anchors.rightMargin: removeButton.visible ? Style.space(6) : 0
              anchors.verticalCenter: parent.verticalCenter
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

          Item {
            width: parent.width
            height: dimCaption.implicitHeight + Style.space(2)

            Text {
              id: dimCaption
              anchors.left: parent.left
              anchors.bottom: parent.bottom
              textFormat: Text.PlainText
              text: strings.t("dim.label")
              color: Qt.darker(Commons.Color.popups.text, 1.5)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Text {
              anchors.right: parent.right
              anchors.baseline: dimCaption.baseline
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

      Button {
        width: parent.width
        text: strings.t("schedule.add")
        bordered: true
        foreground: Commons.Color.popups.text
        onClicked: root.addStep()
      }

      Text {
        width: parent.width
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
