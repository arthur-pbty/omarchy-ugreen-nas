.pragma library

// Parsing and formatting for the collector's output (bin/collect.sh).
// Pure functions, no QML: test/run.js exercises them under node.

var MAX_LINES = 400
var MAX_FIELD = 160

function clip(s) {
  s = String(s === undefined || s === null ? "" : s)
  return s.length > MAX_FIELD ? s.slice(0, MAX_FIELD) : s
}

function num(s) {
  var n = Number(s)
  return isFinite(n) ? n : 0
}

function optNum(s) {
  if (s === undefined || s === null || String(s).trim() === "") return -1
  var n = Number(s)
  return isFinite(n) ? n : -1
}

function emptySnapshot() {
  return {
    complete: false,
    host: { name: "", model: "", os: "", kernel: "", uptime: 0, cpuModel: "", cores: 0 },
    cpu: { usage: 0, load1: 0, load5: 0, load15: 0 },
    net: { iface: "", ip: "", mac: "", speed: -1, rxRate: 0, txRate: 0, rxTotal: 0, txTotal: 0 },
    mem: { total: 0, available: 0, swapTotal: 0, swapFree: 0 },
    temps: [], fans: [], volumes: [], raids: [], disks: [], containers: [], shares: [],
    caps: { smart: false, power: false, docker: false, dockerHelper: false }
  }
}

// Text → snapshot. Unknown records are skipped, sizes are bounded.
function parse(text) {
  var snap = emptySnapshot()
  var lines = String(text || "").split("\n")
  if (lines.length > MAX_LINES) lines = lines.slice(0, MAX_LINES)
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line === "") continue
    var p = line.split("\t").map(clip)
    switch (p[0]) {
    case "host":
      snap.host = { name: p[1] || "", model: p[2] || "", os: p[3] || "", kernel: p[4] || "",
                    uptime: num(p[5]), cpuModel: p[6] || "", cores: num(p[7]) }
      break
    case "cpu":
      snap.cpu = { usage: Math.max(0, Math.min(100, num(p[1]))), load1: num(p[2]), load5: num(p[3]), load15: num(p[4]) }
      break
    case "net":
      snap.net = { iface: p[1] || "", ip: (p[2] || "").split("/")[0], mac: normalizeMac(p[3]),
                   speed: optNum(p[4]), rxRate: num(p[5]), txRate: num(p[6]), rxTotal: num(p[7]), txTotal: num(p[8]) }
      break
    case "mem":
      snap.mem = { total: num(p[1]) * 1024, available: num(p[2]) * 1024, swapTotal: num(p[3]) * 1024, swapFree: num(p[4]) * 1024 }
      break
    case "temp":
      if (snap.temps.length < 16) snap.temps.push({ name: p[1] || "", celsius: num(p[2]) })
      break
    case "fan":
      if (snap.fans.length < 16) snap.fans.push({ name: p[1] || "", label: p[2] || "", rpm: num(p[3]) })
      break
    case "vol":
      if (snap.volumes.length < 16) {
        var size = num(p[2]), used = num(p[3])
        snap.volumes.push({ mount: p[1] || "", size: size, used: used, avail: num(p[4]),
                            percent: size > 0 ? Math.round(100 * used / size) : 0 })
      }
      break
    case "raid":
      if (snap.raids.length < 16) snap.raids.push(parseRaid(p))
      break
    case "disk":
      if (snap.disks.length < 32)
        snap.disks.push({ name: p[1] || "", model: p[2] || "", size: num(p[3]), rotational: p[4] === "1",
                          temp: optNum(p[5]), health: p[6] || "", hours: optNum(p[7]), realloc: optNum(p[8]) })
      break
    case "caps":
      snap.caps = { smart: p[1] === "1", power: p[2] === "1", docker: p[3] === "direct" || p[3] === "helper", dockerHelper: p[3] === "helper" }
      break
    case "ctr":
      if (snap.containers.length < 60 && validName(p[1]))
        snap.containers.push({ name: p[1], state: p[2] || "", status: p[3] || "", image: p[4] || "" })
      break
    case "share":
      if (snap.shares.length < 40) snap.shares.push({ name: p[1] || "", path: p[2] || "" })
      break
    case "end":
      snap.complete = true
      break
    }
  }
  return snap
}

function parseRaid(p) {
  var count = String(p[5] || "").split("/")
  var map = p[6] || ""
  var want = num(count[0]), have = num(count[1])
  var progress = p[7] || ""
  return {
    name: p[1] || "", level: p[2] || "", state: p[3] || "",
    devices: (p[4] || "").split(",").filter(function(d) { return d !== "" }),
    wanted: want, present: have, map: map,
    degraded: (want > 0 && have < want) || map.indexOf("_") >= 0 || (p[3] && p[3] !== "active"),
    syncing: progress !== "",
    progress: progress
  }
}

// Container names go into an SSH command line on the NAS: only the
// characters Docker itself allows in a name get through.
function validName(s) {
  return typeof s === "string" && /^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$/.test(s)
}

function normalizeMac(s) {
  s = String(s || "").trim().toLowerCase()
  return /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/.test(s) ? s : ""
}

// ---------------------------------------------------------------- alerts

// Returns a list of { key, level: "warn"|"crit" } describing what is wrong.
// Keys are translation keys; arg is the value to fill in.
function alerts(snap, opts) {
  var out = []
  if (!snap || !snap.complete) return out
  var volWarn = opts && opts.volumeWarn ? opts.volumeWarn : 90
  var tempWarn = opts && opts.tempWarn ? opts.tempWarn : 75
  var diskTempWarn = opts && opts.diskTempWarn ? opts.diskTempWarn : 50
  snap.raids.forEach(function(r) {
    if (r.degraded) out.push({ key: "alert.raidDegraded", arg: r.name, level: "crit" })
    else if (r.syncing) out.push({ key: "alert.raidSync", arg: r.name + " " + r.progress, level: "warn" })
  })
  snap.volumes.forEach(function(v) {
    if (v.percent >= volWarn) out.push({ key: "alert.volumeFull", arg: v.mount + " " + v.percent + "%", level: v.percent >= 97 ? "crit" : "warn" })
  })
  snap.disks.forEach(function(d) {
    if (d.health && !/^(PASSED|OK)$/i.test(d.health)) out.push({ key: "alert.diskHealth", arg: d.name, level: "crit" })
    if (d.realloc > 0) out.push({ key: "alert.diskRealloc", arg: d.name + " (" + d.realloc + ")", level: "warn" })
    if (d.temp >= diskTempWarn) out.push({ key: "alert.diskHot", arg: d.name + " " + d.temp + "°C", level: "warn" })
  })
  var cpuTemp = maxTemp(snap)
  if (cpuTemp >= tempWarn) out.push({ key: "alert.cpuHot", arg: cpuTemp + "°C", level: cpuTemp >= tempWarn + 10 ? "crit" : "warn" })
  return out
}

function maxTemp(snap) {
  var m = -1
  for (var i = 0; i < snap.temps.length; i++) {
    var t = snap.temps[i]
    if (t.name === "coretemp" || t.name === "k10temp" || t.name === "cpu_thermal") m = Math.max(m, t.celsius)
  }
  if (m < 0) for (var j = 0; j < snap.temps.length; j++) m = Math.max(m, snap.temps[j].celsius)
  return m
}

function mainVolume(snap) {
  if (!snap || snap.volumes.length === 0) return null
  var best = snap.volumes[0]
  for (var i = 1; i < snap.volumes.length; i++) if (snap.volumes[i].size > best.size) best = snap.volumes[i]
  return best
}

// ---------------------------------------------------------------- format

function bytes(n, decimals) {
  n = Number(n) || 0
  var units = ["B", "KB", "MB", "GB", "TB", "PB"]
  var i = 0
  while (Math.abs(n) >= 1000 && i < units.length - 1) { n /= 1000; i++ }
  var d = decimals === undefined ? (n < 10 && i > 0 ? 1 : 0) : decimals
  return { value: n, decimals: d, unit: units[i] }
}

function duration(seconds) {
  seconds = Math.max(0, Math.floor(Number(seconds) || 0))
  return { days: Math.floor(seconds / 86400), hours: Math.floor((seconds % 86400) / 3600), minutes: Math.floor((seconds % 3600) / 60) }
}

// host setting → [user@]host for ssh; rejects anything that could be read
// as an ssh option or carry shell syntax.
function sshTarget(user, host) {
  host = String(host || "").trim()
  user = String(user || "").trim()
  if (!/^[A-Za-z0-9][A-Za-z0-9.:_-]*$/.test(host)) return ""
  if (user !== "" && !/^[a-z_][a-z0-9_.-]*$/i.test(user)) return ""
  return user !== "" ? user + "@" + host : host
}

function webUrl(setting, host) {
  setting = String(setting || "").trim()
  if (/^https?:\/\/[^\s]+$/.test(setting)) return setting
  host = String(host || "").trim()
  if (!/^[A-Za-z0-9][A-Za-z0-9.:_-]*$/.test(host)) return ""
  return "https://" + host + ":9443/"
}

// Every SSH call runs through this wrapper, so a stalled NAS or a runaway
// command can never wedge the widget or grow the shell's memory:
//  - `timeout -k 3 <deadline>` caps the whole command (connect, auth, remote
//    work), sending SIGTERM at the deadline and SIGKILL 3 s later;
//  - stdout and stderr each go through `head -c <cap>` before the shell ever
//    buffers them, and whatever is past the cap is read and thrown away, so
//    the command is not killed by SIGPIPE and its exit status is kept.
// A cap of 0 discards that stream entirely. `stdin` is a file path or "".
// `dir`, when set, is created first (the SSH ControlPath lives there).
var POLL_DEADLINE_SEC = 45
var ACTION_DEADLINE_SEC = 120
var MAX_STDOUT = 256 * 1024
var MAX_STDERR = 8 * 1024
var TIMEOUT_CODES = [124, 137]

var BOUNDED_SCRIPT =
  'set -o pipefail\n' +
  'dir=$1 deadline=$2 maxout=$3 maxerr=$4 in=$5; shift 5\n' +
  '[ -z "$dir" ] || mkdir -p -- "$dir" || exit 1\n' +
  '[ -n "$in" ] || in=/dev/null\n' +
  'cap() { if [ "$1" -gt 0 ]; then head -c "$1"; fi; cat >/dev/null; }\n' +
  '{ timeout -k 3 "$deadline" "$@" <"$in" 2>&1 >&3 3>&- | cap "$maxerr" >&2 3>&-; } 3>&1 | cap "$maxout"\n'

function bounded(argv, opts) {
  opts = opts || {}
  return ["bash", "-c", BOUNDED_SCRIPT, "bash",
          String(opts.dir || ""),
          String(Math.max(1, Math.floor(Number(opts.deadline) || ACTION_DEADLINE_SEC))),
          String(Math.max(0, Math.floor(Number(opts.maxOut) || 0))),
          String(Math.max(0, Math.floor(Number(opts.maxErr) || 0))),
          String(opts.stdin || "")].concat(argv)
}

function timedOut(code) { return TIMEOUT_CODES.indexOf(code) >= 0 }

if (typeof module !== "undefined") module.exports = {
  parse: parse, alerts: alerts, validName: validName, normalizeMac: normalizeMac, maxTemp: maxTemp,
  mainVolume: mainVolume, bytes: bytes, duration: duration, sshTarget: sshTarget, webUrl: webUrl,
  bounded: bounded, timedOut: timedOut, POLL_DEADLINE_SEC: POLL_DEADLINE_SEC,
  ACTION_DEADLINE_SEC: ACTION_DEADLINE_SEC, MAX_STDOUT: MAX_STDOUT, MAX_STDERR: MAX_STDERR
}
