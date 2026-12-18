// node test/run.js — parser and alert checks (Nas.js without its QML pragma)
const fs = require("fs"), path = require("path"), assert = require("assert")
const src = fs.readFileSync(path.join(__dirname, "..", "Nas.js"), "utf8").replace(/^\.pragma library/m, "")
const m = { exports: {} }; new Function("module", src)(m); const Nas = m.exports
const T = (...a) => a.join("\t")
const out = [
  T("host", "UGREEN-NAS", "DXP2800", "Debian GNU/Linux 12 (bookworm)", "6.18.15", "714000", "Intel N100", "4"),
  T("cpu", "12", "0.23", "0.29", "0.22"),
  T("net", "eth0", "192.168.1.20/24", "AA:BB:CC:00:11:22", "1000", "2048", "1024", "1", "2"),
  T("mem", "7864320", "5662310", "5976883", "5452595"),
  T("temp", "coretemp", "59"), T("temp", "acpitz", "27"),
  T("vol", "/volume1", "10000000000000", "7600000000000", "2400000000000"),
  T("raid", "md1", "raid1", "active", "sda2,sdb2", "2/1", "U_", ""),
  T("caps", "1", "0", "helper"),
  T("disk", "sda", "ST10000NM0568-2H", "10000831348736", "1", "38", "PASSED", "12000", "0"),
  T("disk", "sdb", "<img src=x>", "10000831348736", "1", "", "FAILED!", "", ""),
  T("ctr", "immich_server", "running", "Up 3 days (healthy)", "ghcr.io/immich"),
  T("ctr", "bad;rm -rf /", "running", "Up", "x"),
  T("share", "Media", "/volume1/Media"),
  "garbage line", T("end")
].join("\n")
const s = Nas.parse(out)
assert.ok(s.complete)
assert.strictEqual(s.net.ip, "192.168.1.20")
assert.strictEqual(s.net.mac, "aa:bb:cc:00:11:22")
assert.strictEqual(s.volumes[0].percent, 76)
assert.ok(s.raids[0].degraded)
assert.strictEqual(s.containers.length, 1, "unsafe container name must be dropped")
assert.ok(s.caps.docker && s.caps.dockerHelper && !s.caps.power)
assert.strictEqual(s.disks[1].temp, -1)
const keys = Nas.alerts(s, {}).map(a => a.key)
assert.deepStrictEqual(keys.sort(), ["alert.diskHealth", "alert.raidDegraded"])
assert.ok(!Nas.parse(T("host","x")).complete, "truncated output is not complete")
assert.strictEqual(Nas.sshTarget("alice", "192.168.1.20"), "alice@192.168.1.20")
assert.strictEqual(Nas.sshTarget("alice", "-oProxyCommand=x"), "")
assert.strictEqual(Nas.sshTarget("a b", "nas"), "")
assert.strictEqual(Nas.webUrl("", "192.168.1.20"), "https://192.168.1.20:9443/")
assert.strictEqual(Nas.webUrl("javascript:alert(1)", "nas"), "https://nas:9443/")
assert.ok(!Nas.validName("-rm"))
assert.strictEqual(Nas.parse("x\t" + "a".repeat(5000)).complete, false)

// bounded(): run the real wrapper with bash, timeout and head
const { spawnSync } = require("child_process"), os = require("os")
const run = (argv, opts) => spawnSync(Nas.bounded(argv, opts)[0], Nas.bounded(argv, opts).slice(1), { encoding: "buffer", timeout: 20000 })
let r = run(["sh", "-c", "echo out; echo err >&2; exit 3"], { deadline: 5, maxOut: 100, maxErr: 100 })
assert.strictEqual(r.status, 3, "exit status is kept")
assert.strictEqual(r.stdout.toString(), "out\n")
assert.strictEqual(r.stderr.toString(), "err\n")
let t0 = Date.now()
r = run(["sleep", "30"], { deadline: 1, maxOut: 100, maxErr: 100 })
assert.ok(Nas.timedOut(r.status), "stalled command is stopped (status " + r.status + ")")
assert.ok(Date.now() - t0 < 6000, "deadline is enforced")
t0 = Date.now()
r = run(["sh", "-c", "trap '' TERM; sleep 30"], { deadline: 1, maxOut: 100, maxErr: 100 })
assert.ok(Nas.timedOut(r.status) && Date.now() - t0 < 8000, "SIGTERM-proof command is killed")
r = run(["sh", "-c", "head -c 5000000 /dev/zero; head -c 5000000 /dev/zero >&2; exit 0"], { deadline: 10, maxOut: 1000, maxErr: 300 })
assert.strictEqual(r.status, 0, "excess output is drained, not SIGPIPE'd")
assert.strictEqual(r.stdout.length, 1000, "stdout is capped")
assert.strictEqual(r.stderr.length, 300, "stderr is capped")
r = run(["sh", "-c", "echo noise; exit 0"], { deadline: 5, maxOut: 0, maxErr: 100 })
assert.strictEqual(r.status, 0); assert.strictEqual(r.stdout.length, 0, "maxOut 0 discards stdout")
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "nas-test-"))
fs.writeFileSync(path.join(tmp, "in.sh"), "echo from-stdin\n")
r = run(["bash", "-s"], { dir: path.join(tmp, "sub"), stdin: path.join(tmp, "in.sh"), deadline: 5, maxOut: 100, maxErr: 100 })
assert.strictEqual(r.stdout.toString(), "from-stdin\n", "stdin file is fed to the command")
assert.ok(fs.existsSync(path.join(tmp, "sub")), "dir is created")
fs.rmSync(tmp, { recursive: true })
console.log("ok —", keys.length, "alerts")
