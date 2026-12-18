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
console.log("ok —", keys.length, "alerts")
