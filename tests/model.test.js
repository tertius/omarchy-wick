// Run with: node tests/model.test.js
const assert = require("node:assert")
const Model = require("../Model.js")

function near(actual, expected, tolerance, label) {
  assert.ok(
    actual !== null && Math.abs(actual - expected) <= tolerance,
    `${label}: expected ${expected} ±${tolerance}, got ${actual}`
  )
}

// normalizeTime
assert.strictEqual(Model.normalizeTime("7:05"), "07:05")
assert.strictEqual(Model.normalizeTime(" 20:00 "), "20:00")
assert.strictEqual(Model.normalizeTime("2359"), "23:59")
assert.strictEqual(Model.normalizeTime("24:00"), null)
assert.strictEqual(Model.normalizeTime("12:60"), null)
assert.strictEqual(Model.normalizeTime("noon"), null)
assert.strictEqual(Model.normalizeTime(null), null)

// step time specs: clock time or solar event with optional minute offset
assert.strictEqual(Model.normalizeStepTime("sunrise"), "sunrise")
assert.strictEqual(Model.normalizeStepTime("Sunset + 30"), "sunset+30")
assert.strictEqual(Model.normalizeStepTime("sunrise-15"), "sunrise-15")
assert.strictEqual(Model.normalizeStepTime("sunset+999"), "sunset+180")
assert.strictEqual(Model.normalizeStepTime("7:05"), "07:05")
assert.strictEqual(Model.normalizeStepTime("sunrise-ish"), null)
assert.strictEqual(Model.isSolarTime("sunset"), true)
assert.strictEqual(Model.isSolarTime("20:00"), false)

// clamping
assert.strictEqual(Model.clampTemperature(100), 1500)
assert.strictEqual(Model.clampTemperature(9000), 6500)
assert.strictEqual(Model.clampTemperature("4000"), 4000)
assert.strictEqual(Model.clampGamma(10), 50)
assert.strictEqual(Model.clampGamma(200), 100)

// sunTimes against published values (tolerance 6 minutes)
const bham = { latitude: 33.52066, longitude: -86.80249 }
let t = Model.sunTimes(new Date(2026, 11, 23), 33.52066, -86.80249, -360) // CST
near(t.sunrise, 6 * 60 + 49, 6, "Birmingham Dec 23 sunrise")
near(t.sunset, 16 * 60 + 44, 6, "Birmingham Dec 23 sunset")
t = Model.sunTimes(new Date(2026, 5, 21), 33.52066, -86.80249, -360) // CDT
near(t.sunrise, 4 * 60 + 37, 6, "Birmingham Jun 21 sunrise")
near(t.sunset, 19 * 60 + 0, 6, "Birmingham Jun 21 sunset")
t = Model.sunTimes(new Date(2026, 5, 21), 51.5074, -0.1278, 60) // BST
near(t.sunrise, 4 * 60 + 43, 6, "London Jun 21 sunrise")
near(t.sunset, 21 * 60 + 21, 6, "London Jun 21 sunset")
t = Model.sunTimes(new Date(2026, 11, 21), -33.8688, 151.2093, 660) // AEDT
near(t.sunrise, 5 * 60 + 41, 6, "Sydney Dec 21 sunrise")
near(t.sunset, 20 * 60 + 5, 6, "Sydney Dec 21 sunset")
assert.deepStrictEqual(Model.sunTimes(new Date(2026, 5, 21), 78.22, 15.63, 120), { sunrise: null, sunset: null })
assert.strictEqual(Model.sunTimes(new Date(2026, 5, 21), 999, 0), null)

// resolveSteps: fixed and solar steps, sorted by resolved minutes, dim defaulted
const solarSteps = [
  { time: "sunrise", temperature: 6500 },
  { time: "sunset+15", temperature: 4000, dim: 80 },
  { time: "22:30", temperature: 3200 }
]
const day = new Date(2026, 11, 23)
const resolved = Model.resolveSteps(solarSteps, bham, day)
assert.strictEqual(resolved.length, 3)
near(resolved[0].minutes, 6 * 60 + 49, 6, "resolved sunrise")
assert.strictEqual(resolved[0].spec, "sunrise")
assert.strictEqual(resolved[0].temperature, 6500)
assert.strictEqual(resolved[0].dim, 100)
assert.strictEqual(resolved[1].spec, "sunset+15")
assert.strictEqual(resolved[1].dim, 80)
near(resolved[1].minutes - 16 * 60 - 44, 0, 6 + 15, "resolved sunset+15")
assert.strictEqual(Model.resolveSteps(solarSteps, null, day).length, 1) // only the fixed step

// activeStep: latest resolved step at or before now, wrapping around midnight
assert.strictEqual(Model.activeStep(solarSteps, bham, new Date(2026, 11, 23, 12, 0)).spec, "sunrise")
assert.strictEqual(Model.activeStep(solarSteps, bham, new Date(2026, 11, 23, 21, 0)).spec, "sunset+15")
assert.strictEqual(Model.activeStep(solarSteps, bham, new Date(2026, 11, 23, 21, 0)).dim, 80)
assert.strictEqual(Model.activeStep(solarSteps, bham, new Date(2026, 11, 24, 2, 0)).spec, "22:30")
assert.strictEqual(Model.activeStep(solarSteps, null, new Date(2026, 11, 23, 12, 0)).spec, "22:30")
assert.strictEqual(Model.activeStep([], bham, day), null)

// nextTransition: today's remaining step, or tomorrow's (re-resolved) step
const nextEvening = Model.nextTransition(solarSteps, bham, new Date(2026, 11, 23, 21, 0))
assert.strictEqual(nextEvening.when.getHours(), 22)
assert.strictEqual(nextEvening.when.getMinutes(), 30)
assert.strictEqual(nextEvening.step.spec, "22:30")
assert.strictEqual(nextEvening.step.dim, 100)
const nextMorning = Model.nextTransition(solarSteps, bham, new Date(2026, 11, 24, 2, 0))
assert.strictEqual(nextMorning.step.spec, "sunrise")
assert.strictEqual(nextMorning.when.getDate(), 24)
near(nextMorning.when.getHours() * 60 + nextMorning.when.getMinutes(), 6 * 60 + 49, 6, "tomorrow sunrise")
assert.strictEqual(Model.nextTransition([{ time: "sunset", temperature: 4000 }], null, day), null)

// parseProfiles: identity becomes 6500, temperature kept, gamma read as dim, duplicate time wins
const conf = `
# comment
profile {
    time = 07:00
    identity = true
}
profile {
    time = 20:00
    temperature = 4000
}
profile {
    time = 22:30
    temperature = 3200
    gamma = 80
}
`
const profiles = Model.parseProfiles(conf)
assert.deepStrictEqual(profiles, [
  { time: "07:00", temperature: 6500, dim: 100 },
  { time: "20:00", temperature: 4000, dim: 100 },
  { time: "22:30", temperature: 3200, dim: 80 }
])

// idle conf: the profile block the plugin writes so hyprsunset does nothing
const idle = Model.buildIdleConf()
assert.strictEqual(Model.isIdleConf(idle), true)
assert.strictEqual(Model.isIdleConf(conf), false)
assert.strictEqual(Model.isIdleConf(""), false)

// parseSchedule: JSON wins over conf, including solar specs, dim, and location
const json = JSON.stringify({
  version: 1,
  enabled: false,
  location: { latitude: 33.52, longitude: -86.81 },
  steps: [
    { time: "sunset+15", temperature: 4000, dim: 75 },
    { time: "sunrise", temperature: 6500 }
  ]
})
assert.deepStrictEqual(Model.parseSchedule(json, conf), {
  enabled: false,
  location: { latitude: 33.52, longitude: -86.81 },
  steps: [
    { time: "sunrise", temperature: 6500, dim: 100 },
    { time: "sunset+15", temperature: 4000, dim: 75 }
  ],
  preset: "custom",
  fadeMinutes: 20
})
// parseSchedule: falls back to conf profiles when JSON is missing or malformed
assert.deepStrictEqual(Model.parseSchedule("", conf), { enabled: true, location: null, steps: profiles, preset: "custom", fadeMinutes: 20 })
assert.deepStrictEqual(Model.parseSchedule("{not json", conf), { enabled: true, location: null, steps: profiles, preset: "custom", fadeMinutes: 20 })
// parseSchedule: defaults when there is nothing, or only the idle conf
assert.deepStrictEqual(Model.parseSchedule("", "").steps, [
  { time: "07:00", temperature: 6500, dim: 100 },
  { time: "20:00", temperature: 4000, dim: 100 },
  { time: "22:30", temperature: 3200, dim: 100 }
])
assert.strictEqual(Model.parseSchedule("", idle).steps.length, 3)
// invalid location is dropped, dim is clamped
const clamped = Model.parseSchedule(JSON.stringify({
  steps: [{ time: "20:00", temperature: 4000, dim: 5 }],
  location: { latitude: 999, longitude: 0 }
}), "")
assert.strictEqual(clamped.location, null)
assert.strictEqual(clamped.steps[0].dim, 50)

// round trip: serialize -> parse -> same steps, location, enabled, dim
const round = Model.parseSchedule(Model.serializeSchedule(true, [
  { time: "22:30", temperature: 3200, dim: 85 },
  { time: "sunrise", temperature: 6500 }
], bham), "")
assert.deepStrictEqual(round, {
  enabled: true,
  location: bham,
  steps: [
    { time: "sunrise", temperature: 6500, dim: 100 },
    { time: "22:30", temperature: 3200, dim: 85 }
  ],
  preset: "custom",
  fadeMinutes: 20
})

// nextStepTime: one hour after the latest, skipping taken slots, wraps at midnight
assert.strictEqual(Model.nextStepTime([{ time: "07:00", temperature: 6500 }, { time: "22:30", temperature: 3200 }]), "23:30")
assert.strictEqual(Model.nextStepTime([{ time: "07:00", temperature: 6500 }, { time: "08:00", temperature: 6500 }]), "09:00")
assert.strictEqual(Model.nextStepTime([{ time: "23:30", temperature: 3200 }]), "00:30")
assert.strictEqual(Model.nextStepTime([]), "20:00")
assert.strictEqual(
  Model.nextStepTime([{ time: "sunset", temperature: 4000 }], bham, day),
  Model.formatMinutes(Model.resolveStepMinutes({ time: "sunset" }, bham, day) + 60)
)

// monitors & DDC probe output
assert.strictEqual(Model.isInternalMonitor("eDP-1"), true)
assert.strictEqual(Model.isInternalMonitor("DP-1"), false)
assert.strictEqual(Model.isSafeMonitorName("HDMI-A-1"), true)
assert.strictEqual(Model.isSafeMonitorName("DP-1; rm -rf ~"), false)
assert.deepStrictEqual(Model.parseBrightness("DP-1 60\nHDMI-A-1 45\neDP-1 90\ngarbage\n"), {
  "DP-1": 60,
  "HDMI-A-1": 45
})

// ---- fade durations and schedule presets ------------------------------------
assert.strictEqual(Model.clampFade(-5), 0)
assert.strictEqual(Model.clampFade(999), 60)
assert.strictEqual(Model.clampFade("15"), 15)
assert.strictEqual(Model.clampFade("nope"), 20)
assert.deepStrictEqual(Model.fadeSample(6500, 100, 2700, 80, 0), { temperature: 6500, dim: 100 })
assert.deepStrictEqual(Model.fadeSample(6500, 100, 2700, 80, 1), { temperature: 2700, dim: 80 })
assert.deepStrictEqual(Model.fadeSample(6500, 100, 2700, 80, 0.5), { temperature: 4600, dim: 90 })
assert.deepStrictEqual(Model.fadeSample(1000, 0, 2000, 100, -1), { temperature: 1000, dim: 0 })
assert.deepStrictEqual(Model.duskSteps().map((s) => s.time), ["sunrise", "sunset-60", "sunset", "sunset+60"])
assert.deepStrictEqual(Model.duskSteps(), [
  { time: "sunrise", temperature: 6500, dim: 100 },
  { time: "sunset-60", temperature: 4600, dim: 100 },
  { time: "sunset", temperature: 2600, dim: 100 },
  { time: "sunset+60", temperature: 2600, dim: 80 }
])
assert.deepStrictEqual(Model.duskSteps(3200, 65), [
  { time: "sunrise", temperature: 6500, dim: 100 },
  { time: "sunset-60", temperature: 4900, dim: 100 },
  { time: "sunset", temperature: 3200, dim: 100 },
  { time: "sunset+60", temperature: 3200, dim: 65 }
])
assert.strictEqual(Model.duskSteps(9000, 5)[2].temperature, 5900)
assert.strictEqual(Model.duskSteps(9000, 5)[3].dim, 50)

// Daytime temperature drives the sunrise reset and the start of the ramp.
assert.deepStrictEqual(Model.duskSteps(2600, 80, 5500), [
  { time: "sunrise", temperature: 5500, dim: 100 },
  { time: "sunset-60", temperature: 4100, dim: 100 },
  { time: "sunset", temperature: 2600, dim: 100 },
  { time: "sunset+60", temperature: 2600, dim: 80 }
])
assert.strictEqual(Model.duskSteps(2600, 80, 5900)[0].temperature, 5900)
assert.strictEqual(Model.duskSteps(2600, 80, 5900)[1].temperature, 4300)
assert.strictEqual(Model.duskSteps(2600, 80, 6200)[0].temperature, 6500)
assert.strictEqual(Model.duskSteps(2600, 80, 6500)[1].temperature, 4600)
assert.deepStrictEqual(Model.DUSK_WARMTH_PRESETS, [2600, 3000, 3600, 4300])
// dusk preset fixes the four solar times while keeping stored values for them
const duskParsed = Model.parseSchedule(JSON.stringify({
  preset: "dusk",
  fadeMinutes: 35,
  steps: [
    { time: "sunset", temperature: 2400, dim: 90 },
    { time: "20:00", temperature: 3000, dim: 100 }
  ]
}), "")
assert.strictEqual(duskParsed.preset, "dusk")
assert.strictEqual(duskParsed.fadeMinutes, 35)
assert.deepStrictEqual(duskParsed.steps.map((s) => s.time), ["sunrise", "sunset-60", "sunset", "sunset+60"])
assert.strictEqual(duskParsed.steps[1].temperature, 4600)
assert.strictEqual(duskParsed.steps[2].temperature, 2400)
assert.strictEqual(duskParsed.steps[2].dim, 90)
// preset and fade round-trip through serialize/parse
const duskRound = Model.parseSchedule(Model.serializeSchedule(true, Model.duskSteps(), null, "dusk", 45), "")
assert.strictEqual(duskRound.preset, "dusk")
assert.strictEqual(duskRound.fadeMinutes, 45)
assert.deepStrictEqual(duskRound.steps, Model.duskSteps())
assert.strictEqual(JSON.parse(Model.serializeSchedule(true, Model.duskSteps(), null)).preset, "custom")
assert.strictEqual(JSON.parse(Model.serializeSchedule(true, Model.duskSteps(), null, "dusk", 999)).fadeMinutes, 60)

// ---- schedule writes and the hyprsunset take-over script --------------------
const fs = require("node:fs")
const os = require("node:os")
const path = require("node:path")
const cp = require("node:child_process")

const idleConf = Model.buildIdleConf()
const schedJson = Model.serializeSchedule(true, [
  { time: "07:00", temperature: 6500, dim: 100 },
  { time: "20:00", temperature: 4000, dim: 80 }
], { latitude: 33.52, longitude: -86.81 })
const writeScript = Model.scheduleWriteScript(schedJson)
const takeOver = Model.migrationScript(idleConf, schedJson)

// structure: backup verified before atomic replace, JSON only after success
assert.ok(writeScript.startsWith("set -eu\n"))
assert.ok(writeScript.includes("umask 077"))
assert.ok(!writeScript.includes("|| true"))
assert.ok(writeScript.includes("if [ -L \"$HOME/.config/omarchy/wick\" ]"))
assert.ok(writeScript.includes("if [ -L \"$sched\" ]"))
assert.ok(writeScript.includes("chmod 700 \"$HOME/.config/omarchy/wick\""))
assert.ok(writeScript.includes("chmod 600 \"$schedTmp\""))
assert.ok(writeScript.includes("mv -f \"$schedTmp\""))
assert.ok(takeOver.startsWith("set -euE\n"))
assert.ok(takeOver.includes("umask 077"))
assert.ok(takeOver.includes("trap rollback ERR"))
assert.ok(takeOver.includes("if [ -L \"$dir\" ]"))
assert.strictEqual((takeOver.match(/setsid uwsm-app -- hyprsunset >\/dev\/null 2>&1 8>&- &/g) || []).length, 2)
assert.ok(!takeOver.includes("setsid uwsm-app -- hyprsunset >/dev/null 2>&1 &"))
assert.ok(takeOver.includes("changed during take-over"))
assert.ok(takeOver.includes("became a symlink"))
assert.ok(takeOver.includes("keep_snap=1"))
assert.ok(takeOver.endsWith("trap - ERR\nrm -f \"$snap\" 2>/dev/null || true\n"))
assert.strictEqual((takeOver.match(/cmp -s \"\$conf\" \"\$snap\"/g) || []).length, 2)
assert.ok(takeOver.includes("exec 8>\"$lock\""))
assert.ok(takeOver.includes("flock -w 5 8"))
assert.ok(takeOver.includes("if [ -L \"$conf\" ]"))
assert.ok(takeOver.includes("mktemp \"$dir/.hyprsunset.conf.attempt.XXXXXX\""))
assert.ok(takeOver.includes("mktemp \"$dir/.hyprsunset.conf.bak.XXXXXX\""))
assert.ok(takeOver.includes("cmp -s \"$conf\" \"$snap\""))
assert.ok(takeOver.includes("cmp -s \"$snap\" \"$bakTmp\""))
assert.ok(takeOver.includes("mv -f \"$bakTmp\" \"$bak\""))
assert.ok(takeOver.includes("Managed by the Omarchy shell plugin io.github.tertius.wick."))
assert.ok(takeOver.includes("mv -f \"$confTmp\" \"$conf\""))
assert.ok(takeOver.includes("cp -p \"$snap\" \"$restoreTmp\""))
assert.ok(takeOver.includes("rm -f \"$conf\""))
assert.ok(!takeOver.includes(".schedule.json.*") && !takeOver.includes(".wick-hyprsunset.*"), "no glob cleanup")
assert.ok(takeOver.indexOf("if [ -L \"$dir\" ]") < takeOver.indexOf("flock -w 5 8"), "dir symlink check before lock")
assert.ok(takeOver.indexOf("flock -w 5 8") < takeOver.indexOf("if [ -L \"$conf\" ]"), "conf symlink check after lock")
assert.ok(takeOver.indexOf("cmp -s \"$conf\" \"$snap\"") < takeOver.indexOf("mv -f \"$confTmp\""), "snapshot before replace")
assert.ok(takeOver.indexOf("cmp -s \"$snap\"") < takeOver.indexOf("mv -f \"$confTmp\""), "backup before replace")
assert.ok(takeOver.indexOf("mv -f \"$confTmp\"") < takeOver.indexOf("OMARCHY_WICK_JSON"), "conf before JSON")
assert.ok(takeOver.lastIndexOf("hyprctl hyprsunset temperature >/dev/null 2>&1") < takeOver.indexOf("OMARCHY_WICK_JSON"), "JSON only after success check")
assert.ok(takeOver.lastIndexOf("trap - ERR") > takeOver.indexOf("OMARCHY_WICK_JSON"), "trap disarmed after JSON")

// run the real scripts against a sandbox HOME with fake hyprsunset commands
function sandbox(hyprsunsetOk, hyprctlOk, extraFakes) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "wick-test-"))
  const home = path.join(root, "home")
  const bin = path.join(root, "bin")
  fs.mkdirSync(path.join(home, ".config/hypr"), { recursive: true })
  fs.mkdirSync(bin, { recursive: true })
  const fake = (name, body) => {
    const file = path.join(bin, name)
    fs.writeFileSync(file, "#!/bin/sh\n" + body + "\n")
    fs.chmodSync(file, 0o755)
  }
  fake("omarchy-runs-hyprsunset", hyprsunsetOk ? "exit 0" : "exit 1")
  fake("hyprctl", hyprctlOk ? "exit 0" : "exit 1")
  fake("pkill", "exit 0")
  fake("pgrep", "exit 1")
  fake("uwsm-app", "exit 0")
  fake("setsid", "\"$@\"")
  fake("sleep", "exit 0")
  if (extraFakes) for (const name of Object.keys(extraFakes)) fake(name, extraFakes[name])
  return {
    home,
    conf: path.join(home, ".config/hypr/hyprsunset.conf"),
    dir: path.join(home, ".config/omarchy/wick"),
    run(script) {
      return cp.spawnSync("bash", ["-c", script], {
        env: { HOME: home, PATH: bin + ":/usr/bin:/bin" },
        encoding: "utf8"
      })
    },
    cleanup() { fs.rmSync(root, { recursive: true, force: true }) }
  }
}
const mode = (file) => fs.statSync(file).mode & 0o777
const originalConf = "profile {\n    time = 20:00\n    temperature = 4000\n}\n"

// success: verified backup, atomic idle conf, private JSON, no temp files left
{
  const t = sandbox(true, true)
  fs.writeFileSync(t.conf, originalConf)
  const res = t.run(takeOver)
  assert.strictEqual(res.status, 0, res.stderr)
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), idleConf)
  assert.strictEqual(fs.readFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "utf8"), originalConf)
  assert.strictEqual(mode(path.join(t.dir, "hyprsunset.conf.bak")), 0o600)
  assert.strictEqual(mode(t.dir), 0o700)
  assert.strictEqual(mode(path.join(t.dir, "schedule.json")), 0o600)
  assert.deepStrictEqual(JSON.parse(fs.readFileSync(path.join(t.dir, "schedule.json"), "utf8")).steps, [
    { time: "07:00", temperature: 6500, dim: 100 },
    { time: "20:00", temperature: 4000, dim: 80 }
  ])
  assert.deepStrictEqual(fs.readdirSync(path.dirname(t.conf)), ["hyprsunset.conf"])
  assert.deepStrictEqual(fs.readdirSync(t.dir).sort(), [".migration.lock", "hyprsunset.conf.bak", "schedule.json"])
  t.cleanup()
}

// failure: schedule JSON is not written, original conf restored, backup kept
{
  const t = sandbox(false, false)
  fs.writeFileSync(t.conf, originalConf)
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), originalConf)
  assert.ok(!fs.existsSync(path.join(t.dir, "schedule.json")))
  assert.strictEqual(fs.readFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "utf8"), originalConf)
  assert.deepStrictEqual(fs.readdirSync(path.dirname(t.conf)), ["hyprsunset.conf"])
  t.cleanup()
}

// backup failure: abort before touching the config or writing the schedule
{
  const t = sandbox(true, true)
  fs.writeFileSync(t.conf, originalConf)
  fs.chmodSync(t.conf, 0o000)
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  fs.chmodSync(t.conf, 0o644)
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), originalConf)
  assert.ok(!fs.existsSync(path.join(t.dir, "schedule.json")))
  t.cleanup()
}

// retry: an existing backup is not overwritten when the conf is Wick's idle one
{
  const t = sandbox(true, true)
  fs.mkdirSync(t.dir, { recursive: true })
  fs.writeFileSync(t.conf, idleConf)
  fs.writeFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "OLD-BACKUP\n")
  const res = t.run(takeOver)
  assert.strictEqual(res.status, 0, res.stderr)
  assert.strictEqual(fs.readFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "utf8"), "OLD-BACKUP\n")
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), idleConf)
  t.cleanup()
}

// rollback restores this attempt's snapshot, never an older backup
{
  const t = sandbox(false, false)
  fs.mkdirSync(t.dir, { recursive: true })
  fs.writeFileSync(t.conf, "CURRENT-CONFIG\n")
  fs.writeFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "OLDER-BACKUP\n")
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), "CURRENT-CONFIG\n")
  assert.strictEqual(fs.readFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "utf8"), "CURRENT-CONFIG\n")
  assert.deepStrictEqual(fs.readdirSync(t.dir).sort(), [".migration.lock", "hyprsunset.conf.bak"])
  t.cleanup()
}

// no config at the start: rollback removes the file instead of reviving an old backup
{
  const t = sandbox(false, false)
  fs.mkdirSync(t.dir, { recursive: true })
  fs.writeFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "OLD-BACKUP\n")
  assert.ok(!fs.existsSync(t.conf))
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  assert.ok(!fs.existsSync(t.conf), "conf must not exist after rollback")
  assert.strictEqual(fs.readFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "utf8"), "OLD-BACKUP\n")
  assert.deepStrictEqual(fs.readdirSync(t.dir).sort(), [".migration.lock", "hyprsunset.conf.bak"])
  assert.deepStrictEqual(fs.readdirSync(path.dirname(t.conf)), [])
  t.cleanup()
}

// config was already Wick's idle one: rollback restores that snapshot, not the old backup
{
  const t = sandbox(false, false)
  fs.mkdirSync(t.dir, { recursive: true })
  fs.writeFileSync(t.conf, idleConf)
  fs.writeFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "OLD-BACKUP\n")
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), idleConf)
  assert.strictEqual(fs.readFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "utf8"), "OLD-BACKUP\n")
  t.cleanup()
}

// schedule write failing after the replace rolls the config back to this attempt's state
{
  const t = sandbox(true, true, {
    mv: "for a in \"$@\"; do [ \"${a##*/}\" = \"schedule.json\" ] && exit 1; done\nexec /usr/bin/mv \"$@\""
  })
  fs.mkdirSync(t.dir, { recursive: true })
  fs.writeFileSync(t.conf, originalConf)
  fs.writeFileSync(path.join(t.dir, "schedule.json"), "{}\n")
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), originalConf)
  assert.strictEqual(fs.readFileSync(path.join(t.dir, "schedule.json"), "utf8"), "{}\n")
  assert.strictEqual(fs.readFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "utf8"), originalConf)
  assert.deepStrictEqual(fs.readdirSync(t.dir).sort(), [".migration.lock", "hyprsunset.conf.bak", "schedule.json"])
  assert.deepStrictEqual(fs.readdirSync(path.dirname(t.conf)), ["hyprsunset.conf"])
  t.cleanup()
}

// symlinked config: refuse before changing anything (symlink and target intact)
{
  const t = sandbox(true, true)
  const target = path.join(t.home, "dotfiles-hyprsunset.conf")
  fs.writeFileSync(target, "DOTFILE-CONFIG\n")
  fs.symlinkSync(target, t.conf)
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  assert.ok(res.stderr.includes("symlink"), res.stderr)
  assert.strictEqual(fs.lstatSync(t.conf).isSymbolicLink(), true)
  assert.strictEqual(fs.readlinkSync(t.conf), target)
  assert.strictEqual(fs.readFileSync(target, "utf8"), "DOTFILE-CONFIG\n")
  assert.ok(!fs.existsSync(path.join(t.dir, "schedule.json")))
  assert.ok(!fs.existsSync(path.join(t.dir, "hyprsunset.conf.bak")))
  assert.deepStrictEqual(fs.readdirSync(t.dir), [".migration.lock"])
  assert.deepStrictEqual(fs.readdirSync(path.dirname(t.conf)), ["hyprsunset.conf"])
  t.cleanup()
}

// rollback and success cleanup touch only this attempt's own temp paths
{
  const t = sandbox(false, false)
  fs.mkdirSync(t.dir, { recursive: true })
  fs.writeFileSync(t.conf, originalConf)
  const others = [
    path.join(t.dir, ".schedule.json.other"),
    path.join(t.dir, ".hyprsunset.conf.attempt.other"),
    path.join(t.dir, ".hyprsunset.conf.bak.other"),
    path.join(path.dirname(t.conf), ".wick-hyprsunset.other"),
    path.join(path.dirname(t.conf), ".wick-restore.other")
  ]
  for (const file of others) fs.writeFileSync(file, "x")
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  for (const file of others) assert.ok(fs.existsSync(file), "other attempt temp must survive: " + file)
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), originalConf)
  assert.deepStrictEqual(fs.readdirSync(t.dir).sort(), [
    ".hyprsunset.conf.attempt.other",
    ".hyprsunset.conf.bak.other",
    ".migration.lock",
    ".schedule.json.other",
    "hyprsunset.conf.bak"
  ])
  assert.deepStrictEqual(fs.readdirSync(path.dirname(t.conf)).sort(), [
    ".wick-hyprsunset.other",
    ".wick-restore.other",
    "hyprsunset.conf"
  ])
  t.cleanup()
}

// concurrent attempts are serialized by the lock (second waits, then fails cleanly)
{
  const t = sandbox(true, true)
  fs.mkdirSync(t.dir, { recursive: true })
  fs.writeFileSync(t.conf, originalConf)
  const lock = path.join(t.dir, ".migration.lock")
  const holder = cp.spawn("flock", ["-x", lock, "sleep", "30"], { stdio: "ignore" })
  cp.spawnSync("sleep", ["0.3"])
  const started = Date.now()
  const res = t.run(takeOver)
  const elapsed = Date.now() - started
  holder.kill()
  assert.notStrictEqual(res.status, 0)
  assert.ok(elapsed >= 4500, "second attempt should wait for the lock, got " + elapsed + "ms")
  assert.ok(res.stderr.includes("another schedule take-over"), res.stderr)
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), originalConf)
  assert.ok(!fs.existsSync(path.join(t.dir, "schedule.json")))
  assert.ok(!fs.existsSync(path.join(t.dir, "hyprsunset.conf.bak")))
  assert.deepStrictEqual(fs.readdirSync(t.dir).sort(), [".migration.lock"])
  t.cleanup()
}

// lock descriptor is closed for launched hyprsunset children (both launches)
{
  const t = sandbox(false, false, {
    "uwsm-app": "if [ -e /proc/self/fd/8 ]; then echo leak >> \"$HOME/uwsm-fd8.log\"; else echo clean >> \"$HOME/uwsm-fd8.log\"; fi"
  })
  fs.writeFileSync(t.conf, originalConf)
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  const log = path.join(t.home, "uwsm-fd8.log")
  for (let i = 0; i < 60; i++) {
    if (fs.existsSync(log) && fs.readFileSync(log, "utf8").trim().split("\n").length >= 2) break
    cp.spawnSync("sleep", ["0.05"])
  }
  const lines = fs.readFileSync(log, "utf8").trim().split("\n")
  assert.ok(lines.length >= 2, "both launches should record: " + JSON.stringify(lines))
  assert.ok(lines.every((line) => line === "clean"), "fd 8 leaked to child: " + JSON.stringify(lines))
  t.cleanup()
}

// symlinked wick directory: refused before chmod/writes (migration and save)
{
  const t = sandbox(true, true)
  const real = path.join(t.home, "real-wick")
  fs.mkdirSync(real, { recursive: true })
  fs.chmodSync(real, 0o755)
  fs.mkdirSync(path.dirname(t.dir), { recursive: true })
  fs.writeFileSync(t.conf, originalConf)
  fs.symlinkSync(real, t.dir)
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  assert.ok(res.stderr.includes("symlink"), res.stderr)
  assert.ok(fs.lstatSync(t.dir).isSymbolicLink())
  assert.strictEqual(fs.readlinkSync(t.dir), real)
  assert.deepStrictEqual(fs.readdirSync(real), [])
  assert.strictEqual(mode(real), 0o755)
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), originalConf)
  assert.deepStrictEqual(fs.readdirSync(path.dirname(t.conf)), ["hyprsunset.conf"])
  t.cleanup()
}
{
  const t = sandbox(true, true)
  const real = path.join(t.home, "real-wick")
  fs.mkdirSync(real, { recursive: true })
  fs.chmodSync(real, 0o755)
  fs.mkdirSync(path.dirname(t.dir), { recursive: true })
  fs.symlinkSync(real, t.dir)
  const res = t.run(writeScript)
  assert.notStrictEqual(res.status, 0)
  assert.ok(res.stderr.includes("symlink"), res.stderr)
  assert.ok(fs.lstatSync(t.dir).isSymbolicLink())
  assert.deepStrictEqual(fs.readdirSync(real), [])
  assert.strictEqual(mode(real), 0o755)
  t.cleanup()
}

// symlinked schedule.json: refused by a plain save and rolls the take-over back
{
  const t = sandbox(true, true)
  fs.mkdirSync(t.dir, { recursive: true })
  const target = path.join(t.home, "target-schedule.json")
  fs.writeFileSync(target, "{}\n")
  fs.symlinkSync(target, path.join(t.dir, "schedule.json"))
  const res = t.run(writeScript)
  assert.notStrictEqual(res.status, 0)
  assert.ok(res.stderr.includes("not a regular file"), res.stderr)
  assert.ok(fs.lstatSync(path.join(t.dir, "schedule.json")).isSymbolicLink())
  assert.strictEqual(fs.readFileSync(target, "utf8"), "{}\n")
  assert.deepStrictEqual(fs.readdirSync(t.dir), ["schedule.json"])
  t.cleanup()
}
{
  const t = sandbox(true, true)
  fs.mkdirSync(t.dir, { recursive: true })
  const target = path.join(t.home, "target-schedule.json")
  fs.writeFileSync(target, "{}\n")
  fs.symlinkSync(target, path.join(t.dir, "schedule.json"))
  fs.writeFileSync(t.conf, originalConf)
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  assert.ok(res.stderr.includes("not a regular file"), res.stderr)
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), originalConf)
  assert.ok(fs.lstatSync(path.join(t.dir, "schedule.json")).isSymbolicLink())
  assert.strictEqual(fs.readFileSync(target, "utf8"), "{}\n")
  assert.strictEqual(fs.readFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "utf8"), originalConf)
  assert.deepStrictEqual(fs.readdirSync(t.dir).sort(), [".migration.lock", "hyprsunset.conf.bak", "schedule.json"])
  assert.deepStrictEqual(fs.readdirSync(path.dirname(t.conf)), ["hyprsunset.conf"])
  t.cleanup()
}

// config edited between snapshot and replace: left alone, attempt rolls back
{
  const t = sandbox(true, true, {
    grep: "/usr/bin/grep \"$@\"\nrc=$?\necho '# user edit' >> \"$HOME/.config/hypr/hyprsunset.conf\"\nexit $rc"
  })
  fs.writeFileSync(t.conf, originalConf)
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  assert.ok(res.stderr.includes("changed during take-over"), res.stderr)
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), originalConf + "# user edit\n")
  assert.ok(!fs.existsSync(path.join(t.dir, "schedule.json")))
  assert.strictEqual(fs.readFileSync(path.join(t.dir, "hyprsunset.conf.bak"), "utf8"), originalConf)
  assert.deepStrictEqual(fs.readdirSync(t.dir).sort(), [".migration.lock", "hyprsunset.conf.bak"])
  assert.deepStrictEqual(fs.readdirSync(path.dirname(t.conf)), ["hyprsunset.conf"])
  t.cleanup()
}

// symlinked lock file: refused before opening it (target not truncated)
{
  const t = sandbox(true, true)
  fs.mkdirSync(t.dir, { recursive: true })
  const target = path.join(t.home, "lock-target")
  fs.writeFileSync(target, "KEEP\n")
  fs.symlinkSync(target, path.join(t.dir, ".migration.lock"))
  fs.writeFileSync(t.conf, originalConf)
  const res = t.run(takeOver)
  assert.notStrictEqual(res.status, 0)
  assert.ok(res.stderr.includes("symlink"), res.stderr)
  assert.ok(fs.lstatSync(path.join(t.dir, ".migration.lock")).isSymbolicLink())
  assert.strictEqual(fs.readFileSync(target, "utf8"), "KEEP\n")
  assert.strictEqual(fs.readFileSync(t.conf, "utf8"), originalConf)
  assert.ok(!fs.existsSync(path.join(t.dir, "schedule.json")))
  assert.deepStrictEqual(fs.readdirSync(path.dirname(t.conf)), ["hyprsunset.conf"])
  t.cleanup()
}

// plain schedule save: private, atomic, replaces an old world-readable file
{
  const t = sandbox(true, true)
  fs.mkdirSync(t.dir, { recursive: true })
  fs.writeFileSync(path.join(t.dir, "schedule.json"), "{}")
  fs.chmodSync(path.join(t.dir, "schedule.json"), 0o644)
  const res = t.run(writeScript)
  assert.strictEqual(res.status, 0, res.stderr)
  assert.strictEqual(mode(path.join(t.dir, "schedule.json")), 0o600)
  assert.strictEqual(mode(t.dir), 0o700)
  assert.strictEqual(fs.readFileSync(path.join(t.dir, "schedule.json"), "utf8").trim(), schedJson.trim())
  assert.deepStrictEqual(fs.readdirSync(t.dir), ["schedule.json"])
  t.cleanup()
}

console.log("model tests: all passed")

// Location labels and Nominatim results.
assert.deepStrictEqual(Model.parseLocation({ latitude: 33.52, longitude: -86.81, label: "Birmingham, Alabama" }), { latitude: 33.52, longitude: -86.81, label: "Birmingham, Alabama" })
assert.deepStrictEqual(Model.parseLocation({ latitude: 33.52, longitude: -86.81, label: "  " }), { latitude: 33.52, longitude: -86.81 })
assert.deepStrictEqual(Model.parseLocation({ latitude: 91, longitude: 0 }), null)
assert.deepStrictEqual(Model.parseGeocodeResults(JSON.stringify([
  { display_name: "Birmingham, Jefferson County, Alabama, United States", lat: "33.52066", lon: "-86.80249" },
  { display_name: "Bad", lat: "999", lon: "0" },
  { display_name: "Birmingham, West Midlands, England, United Kingdom", lat: "52.47972", lon: "-1.90269" },
  { name: "No coords" }
])), [
  { label: "Birmingham, Jefferson County, Alabama, United States", latitude: 33.52066, longitude: -86.80249 },
  { label: "Birmingham, West Midlands, England, United Kingdom", latitude: 52.47972, longitude: -1.90269 }
])
assert.deepStrictEqual(Model.parseGeocodeResults("not json"), [])
assert.deepStrictEqual(Model.parseGeocodeResults(""), [])
assert.deepStrictEqual(Model.DUSK_DAY_PRESETS, [4500, 5000, 5500, 6500])
const labeled = Model.serializeSchedule(true, Model.parseSchedule("", "").steps, { latitude: 33.52, longitude: -86.81, label: "Birmingham, AL" }, "custom", 20)
assert.strictEqual(Model.parseSchedule(labeled, "").location.label, "Birmingham, AL")

// Geocoder responses are byte-capped before parsing.
assert.deepStrictEqual(Model.parseGeocodeResults(" ".repeat(Model.MAX_GEOCODE_BYTES + 1)), [])
assert.strictEqual(Model.exceedsByteLimit("abc", 3), false)
assert.strictEqual(Model.exceedsByteLimit("abcd", 3), true)
assert.strictEqual(Model.exceedsByteLimit("é", 1), true) // 2 UTF-8 bytes
assert.strictEqual(Model.exceedsByteLimit("😀", 3), true) // 4 UTF-8 bytes
assert.strictEqual(Model.exceedsByteLimit("😀", 4), false)
const bigLabel = "Birmingham, ".repeat(7000)
assert.deepStrictEqual(Model.parseGeocodeResults(JSON.stringify([{ display_name: bigLabel, lat: "33.52", lon: "-86.81" }])), [])
