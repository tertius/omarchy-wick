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
  ]
})
// parseSchedule: falls back to conf profiles when JSON is missing or malformed
assert.deepStrictEqual(Model.parseSchedule("", conf), { enabled: true, location: null, steps: profiles })
assert.deepStrictEqual(Model.parseSchedule("{not json", conf), { enabled: true, location: null, steps: profiles })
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
  ]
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

console.log("model tests: all passed")
