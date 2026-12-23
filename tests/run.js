// Tests for Model.js — the pure half of the widget, where every assumption
// about how wg-quick formats its output is written down.
//
//   node tests/run.js
//
// No dependencies and no test framework: the plugin ships no package.json and
// is not built, so a test suite that needed installing would not get run.
//
// Model.js is a QML `.pragma library`, which has no module system — just
// top-level declarations. Running it in this realm's global scope turns those
// into globals, which is as close to importing it as node gets without a QML
// engine; collecting the names it added gives back something shaped like a
// module. A fresh VM context would be tidier, but its arrays would carry that
// context's prototypes and every deepStrictEqual would fail on realm alone.

const fs = require("fs")
const os = require("os")
const path = require("path")
const vm = require("vm")
const assert = require("assert")
const { execFileSync } = require("child_process")

const source = fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8")
  .replace(/^\s*\.pragma\s+library\s*$/m, "")

const before = new Set(Object.getOwnPropertyNames(globalThis))
vm.runInThisContext(source, { filename: "Model.js" })

const Model = {}
for (const name of Object.getOwnPropertyNames(globalThis)) {
  if (!before.has(name)) Model[name] = globalThis[name]
}

let passed = 0
const failures = []

function test(name, fn) {
  try {
    fn()
    passed += 1
  } catch (error) {
    failures.push({ name: name, error: error })
  }
}

const eq = assert.deepStrictEqual
const english = (key, fallback) => fallback

// ------------------------------------------------------------------ shared

test("format fills one placeholder and leaves missing values empty", () => {
  eq(Model.format("Connected to %1", "wg0"), "Connected to wg0")
  eq(Model.format("%1 of 2", null), " of 2")
  eq(Model.format("no placeholder", "x"), "no placeholder")
  eq(Model.format(null, "x"), "")
})

test("trText uses the catalog and falls back to English", () => {
  eq(Model.trText((key, fallback) => "translated", "k", "English"), "translated")
  eq(Model.trText((key, fallback) => key, "k", "English"), "English")
  eq(Model.trText(null, "k", "English"), "English")
})

test("sanitizeField collapses whitespace, drops controls, and bounds length", () => {
  eq(Model.sanitizeField("  a \n b\tc  ", 20), "a b c")
  eq(Model.sanitizeField("a\u0000b\u001fc", 20), "a b c")
  eq(Model.sanitizeField("abcdef", 4), "abcd")
  eq(Model.sanitizeField(null, 4), "")
})

test("elide keeps short text and collapses whitespace", () => {
  eq(Model.elide("  a   b  ", 10), "a b")
  eq(Model.elide("abcdefghij", 10), "abcdefghij")
  eq(Model.elide("abcdefghijk", 10), "abcdefghi…")
  eq(Model.elide(null, 10), "")
  eq(Model.elide("anything", 0), "anything")
})

test("resolveProfilesDir resolves home and relative paths deterministically", () => {
  eq(Model.resolveProfilesDir("~/.config/omarchy/vpn/profiles", "/home/u"), "/home/u/.config/omarchy/vpn/profiles")
  eq(Model.resolveProfilesDir("~", "/home/u"), "/home/u")
  eq(Model.resolveProfilesDir("~/vpn", "/home/u"), "/home/u/vpn")
  eq(Model.resolveProfilesDir("/etc/wireguard", "/home/u"), "/etc/wireguard")
  eq(Model.resolveProfilesDir("vpn", "/home/u"), "/home/u/vpn")
  eq(Model.resolveProfilesDir("", "/home/u"), "/home/u/.config/omarchy/vpn/profiles")
  eq(Model.resolveProfilesDir(null, "/home/u"), "/home/u/.config/omarchy/vpn/profiles")
})

// --------------------------------------------------------------- public IP

test("parsePublicIp accepts IPv4 address literals", () => {
  eq(Model.parsePublicIp("1.2.3.4"), "1.2.3.4")
  eq(Model.parsePublicIp("  8.8.8.8\n"), "8.8.8.8")
  eq(Model.parsePublicIp("255.255.255.255"), "255.255.255.255")
  eq(Model.parsePublicIp("0.0.0.0"), "0.0.0.0")
})

test("parsePublicIp accepts IPv6 address literals", () => {
  eq(Model.parsePublicIp("2001:DB8::1"), "2001:db8::1")
  eq(Model.parsePublicIp("::1"), "::1")
  eq(Model.parsePublicIp("::"), "::")
  eq(Model.parsePublicIp("fe80::1"), "fe80::1")
  eq(Model.parsePublicIp("::ffff:192.0.2.1"), "::ffff:192.0.2.1")
  eq(Model.parsePublicIp("2001:0db8:85a3:0000:0000:8a2e:0370:7334"), "2001:0db8:85a3:0000:0000:8a2e:0370:7334")
})

test("parsePublicIp rejects anything that is not one", () => {
  // A captive portal's login page, an error body, a spoofed answer with a
  // trailer: none of these are an exit address, and rendering one would be the
  // widget confirming a route it never saw.
  eq(Model.parsePublicIp("<html>Sign in</html>"), "")
  eq(Model.parsePublicIp("1.2.3.4 extra"), "")
  eq(Model.parsePublicIp("999.1.1.1"), "")
  eq(Model.parsePublicIp("01.2.3.4"), "")
  eq(Model.parsePublicIp("1.2.3"), "")
  eq(Model.parsePublicIp("1.2.3.4.5"), "")
  eq(Model.parsePublicIp("deadbeef"), "")
  eq(Model.parsePublicIp("abc:def"), "")
  eq(Model.parsePublicIp("1:2:3:4:5:6:7:8:9"), "")
  eq(Model.parsePublicIp("1:2:3:4:5:6:7"), "")
  eq(Model.parsePublicIp("1:2:::3"), "")
  eq(Model.parsePublicIp("::1::2"), "")
  eq(Model.parsePublicIp("2001:db8::1::2"), "")
  eq(Model.parsePublicIp("12345::1"), "")
  eq(Model.parsePublicIp("gggg::1"), "")
  eq(Model.parsePublicIp(""), "")
  eq(Model.parsePublicIp(null), "")
  eq(Model.parsePublicIp("1.2.3.4".padEnd(50, "0")), "")
})

test("countryCodeToFlag converts ISO country codes to Unicode emoji flags", () => {
  eq(Model.countryCodeToFlag("CA"), "🇨🇦")
  eq(Model.countryCodeToFlag("us"), "🇺🇸")
  eq(Model.countryCodeToFlag("IN"), "🇮🇳")
  eq(Model.countryCodeToFlag("DE"), "🇩🇪")
  eq(Model.countryCodeToFlag(""), "")
  eq(Model.countryCodeToFlag("USA"), "")
  eq(Model.countryCodeToFlag(null), "")
})

test("parseGeoIp parses the JSON answer and builds location strings", () => {
  const jsonSample = '{"ip":"195.242.214.131","city":"Montreal","region":"Quebec","country":"CA","org":"AS60068 Datacamp Limited"}'
  const geo = Model.parseGeoIp(jsonSample)
  eq(geo.ip, "195.242.214.131")
  eq(geo.city, "Montreal")
  eq(geo.region, "Quebec")
  eq(geo.country, "CA")
  eq(geo.flag, "🇨🇦")
  eq(geo.org, "Datacamp Limited")
  eq(geo.locationText, "Montreal, CA")
})

test("parseGeoIp bounds untrusted fields and strips control characters", () => {
  const long = "x".repeat(200)
  const geo = Model.parseGeoIp(JSON.stringify({
    ip: "1.2.3.4",
    city: "Mont\nreal\u0000",
    region: long,
    country: "CA",
    org: "AS1234 " + long
  }))
  eq(geo.city, "Mont real")
  eq(geo.region.length, 80)
  eq(geo.org.length, 73)
  eq(geo.org.startsWith("AS1234"), false)
})

test("parseGeoIp falls back gracefully on plain text IP or error JSON", () => {
  const plainIp = Model.parseGeoIp("1.2.3.4\n")
  eq(plainIp.ip, "1.2.3.4")
  eq(plainIp.flag, "")
  eq(plainIp.locationText, "")

  const invalid = Model.parseGeoIp("<html>Error</html>")
  eq(invalid.ip, "")
  eq(invalid.flag, "")

  const array = Model.parseGeoIp('["1.2.3.4"]')
  eq(array.ip, "")
})

// ---------------------------------------------------------------- WireGuard

test("parseWgInterfaces reads whitespace-separated interface names", () => {
  eq(Model.parseWgInterfaces("wg_client wg0\n"), ["wg_client", "wg0"])
  eq(Model.parseWgInterfaces("wg0 wg0\n"), ["wg0"])
  eq(Model.parseWgInterfaces("wg0 bad/name ../evil"), ["wg0"])
  eq(Model.parseWgInterfaces(""), [])
  eq(Model.parseWgInterfaces("  \n"), [])
})

test("parseSysfsStats extracts interface statistics and profile metadata without root", () => {
  const sample = "minipc_canada\t428036\t5028832\t195.242.214.130:51820\t0.0.0.0/0, ::/0\n"
  const health = Model.parseSysfsStats(sample)
  eq(health.minipc_canada.endpoints, ["195.242.214.130:51820"])
  eq(health.minipc_canada.rxBytes, 428036)
  eq(health.minipc_canada.txBytes, 5028832)
  eq(health.minipc_canada.defaultRoute, true)
})

test("parseSysfsStats aggregates every peer and reads the handshake timestamp", () => {
  const sample = "wg0\t10\t20\t198.51.100.1:51820,198.51.100.2:51820\t10.0.0.0/24,0.0.0.0/0\t1700000000\n"
  const health = Model.parseSysfsStats(sample)
  eq(health.wg0.endpoints, ["198.51.100.1:51820", "198.51.100.2:51820"])
  eq(health.wg0.defaultRoute, true)
  eq(health.wg0.lastHandshake, 1700000000)
  const noHandshake = Model.parseSysfsStats("wg0\t10\t20\t198.51.100.1:51820\t10.0.0.0/24\n")
  eq(noHandshake.wg0.lastHandshake, 0)
  eq(noHandshake.wg0.defaultRoute, false)
})

test("wgInterfaceFor derives the interface name from the config basename", () => {
  eq(Model.wgInterfaceFor("/home/u/.config/omarchy/vpn/profiles/wg_client.conf"), "wg_client")
  eq(Model.wgInterfaceFor("wg_client.conf"), "wg_client")
  eq(Model.wgInterfaceFor("/tmp/foo.WG0.conf"), "foo.WG0")
})

test("safeProfileFileName keeps only printable WireGuard-safe characters", () => {
  eq(Model.safeProfileFileName("/home/u/Downloads/work.conf"), "work.conf")
  eq(Model.safeProfileFileName("../../evil name.conf"), "evilname.conf")
  eq(Model.safeProfileFileName("/tmp/.hidden.conf"), "hidden.conf")
  eq(Model.safeProfileFileName("/tmp/..conf"), "wg_imported.conf")
  eq(Model.safeProfileFileName("/tmp/notes.txt"), "")
  eq(Model.safeProfileFileName(""), "")
  const long = Model.safeProfileFileName("/tmp/" + "a".repeat(200) + ".conf")
  eq(long.length, 20)
  eq(long.endsWith(".conf"), true)
})

test("formatBytes and formatRate use the supplied locale formatter", () => {
  eq(Model.formatBytes(512), "512 B")
  eq(Model.formatBytes(1536), "1.5 KiB")
  eq(Model.formatBytes(1536, (value, decimals) => value.toFixed(decimals).replace(".", ",")), "1,5 KiB")
  eq(Model.formatBytes(50 * 1024 * 1024), "50 MiB")
  eq(Model.formatBytes(-1), "0 B")
  eq(Model.formatRate(204800, (value, decimals) => value.toFixed(decimals).replace(".", ",")), "200 KiB/s")
})

test("formatHandshakeAge writes short units and translates its words", () => {
  const now = 100000
  eq(Model.formatHandshakeAge(0, now, english), "Never")
  eq(Model.formatHandshakeAge(now - 5, now, english), "5s ago")
  eq(Model.formatHandshakeAge(now - 120, now, english), "2m ago")
  eq(Model.formatHandshakeAge(now - 7200, now, english), "2h ago")
  eq(Model.formatHandshakeAge(now - 172800, now, english), "2d ago")
  eq(Model.formatHandshakeAge(now - 5, now, (key, fallback) => "T:" + key), "T:vpn.age.seconds")
})

test("wgSummary prefers the active profile and translates the empty states", () => {
  eq(Model.wgSummary([{ name: "a", active: false }, { name: "b", active: true }], english), "b")
  eq(Model.wgSummary([{ name: "a", active: false }], english), "Not connected")
  eq(Model.wgSummary([], english), "No profiles")
  eq(Model.wgSummary([], (key, fallback) => "Aucun profil"), "Aucun profil")
})

test("wgTargets carries the conf path and the active flag", () => {
  const targets = Model.wgTargets([
    { name: "wg_client", confFile: "/p/wg_client.conf", active: true },
    { name: "wg_home", confFile: "/p/wg_home.conf", active: false }
  ], english)
  eq(targets.length, 2)
  eq(targets[0].key, "profile:wg_client")
  eq(targets[0].glyph, Model.GLYPH_SHIELD)
  eq(targets[0].detail, "Connected")
  eq(targets[1].detail, "WireGuard profile")
})

test("wgDetails reports only the active profile and translates its labels", () => {
  const rows = Model.wgDetails([
    { name: "wg_client", confFile: "/p/wg_client.conf", active: true },
    { name: "wg_home", confFile: "/p/wg_home.conf", active: false }
  ], undefined, undefined, undefined, english)
  eq(rows.map(r => r.label + "=" + r.value), [
    "Profile=wg_client",
    "Interface=wg_client",
    "Managed by=wg-quick"
  ])
  eq(Model.wgDetails([{ name: "a", active: false }], undefined, undefined, undefined, english), [])

  const translated = Model.wgDetails(
    [{ name: "wg_client", confFile: "/p/wg_client.conf", active: true }],
    undefined, undefined, undefined,
    (key, fallback) => key === "vpn.detail.profile" ? "Profil" : fallback
  )
  eq(translated[0].label, "Profil")
})

test("wgDetails includes latency, packet loss, bandwidth, and handshake metrics", () => {
  const profiles = [{ name: "wg_client", confFile: "/p/wg_client.conf", active: true }]
  const health = {
    wg_client: {
      endpoints: ["198.51.100.1:51820"],
      lastHandshake: Date.now() / 1000 - 5,
      rxBytes: 52428800, // 50 MiB
      txBytes: 10485760, // 10 MiB
      rxRate: 204800,    // 200 KiB/s
      txRate: 10240,     // 10 KiB/s
      defaultRoute: true
    }
  }
  const pingInfo = { latencyMs: 25, packetLoss: 0 }
  const rows = Model.wgDetails(profiles, health, pingInfo, undefined, english)
  const map = {}
  for (const r of rows) map[r.label] = r.value

  eq(map["Profile"], "wg_client")
  eq(map["Interface"], "wg_client")
  eq(map["Latency"], "25 ms")
  eq(map["Packet loss"], "0%")
  eq(map["Receiving"], "200 KiB/s")
  eq(map["Sending"], "10 KiB/s")
  eq(map["Downloaded"], "50 MiB")
  eq(map["Uploaded"], "10 MiB")
  eq(map["Endpoint"], "198.51.100.1:51820")
  eq(map["Default route"], "Yes")
  eq(map["Managed by"], "wg-quick")
  eq(rows.some(r => r.label === "Last handshake"), true)
})

test("activeWgProfile returns the connected one or nothing", () => {
  eq(Model.activeWgProfile([{ name: "a", active: false }]), null)
  eq(Model.activeWgProfile([{ name: "b", active: true }]).name, "b")
})

test("isResolvconfError recognizes the missing DNS provider failure", () => {
  eq(Model.isResolvconfError("/usr/bin/wg-quick: line 32: resolvconf: command not found"), true)
  eq(Model.isResolvconfError("resolvconf: not found"), true)
  eq(Model.isResolvconfError("RTNETLINK answers: Operation not permitted"), false)
  eq(Model.isResolvconfError(""), false)
  eq(Model.isResolvconfError(null), false)
})

test("parsePingOutput parses round-trip time and packet loss", () => {
  const sample = "2 packets transmitted, 2 received, 0% packet loss, time 1001ms\nrtt min/avg/max/mdev = 20.974/22.450/24.120/0.010 ms\n"
  const parsed = Model.parsePingOutput(sample)
  eq(parsed.latencyMs, 22.45)
  eq(parsed.packetLoss, 0)
  eq(Model.formatLatency(parsed), "22 ms")
  eq(Model.formatPacketLoss(parsed), "0%")
})

test("parsePingOutput handles packet loss and failures", () => {
  const lossSample = "2 packets transmitted, 1 received, 50% packet loss\nrtt min/avg/max/mdev = 15.0/15.0/15.0/0.0 ms"
  const parsedLoss = Model.parsePingOutput(lossSample)
  eq(parsedLoss.packetLoss, 50)
  eq(Model.formatLatency(parsedLoss), "15 ms")
  eq(Model.formatPacketLoss(parsedLoss), "50%")

  const failSample = "2 packets transmitted, 0 received, 100% packet loss"
  const parsedFail = Model.parsePingOutput(failSample)
  eq(parsedFail.packetLoss, 100)
  eq(Model.formatLatency(parsedFail), "—")
  eq(Model.formatPacketLoss(parsedFail), "100%")
  eq(Model.formatLatency(null), "—")
  eq(Model.formatPacketLoss(null), "—")
})

test("profileForTarget matches keys, names and .conf spellings but not display text", () => {
  const targets = [
    { key: "profile:wg_client", name: "wg_client", label: "wg_client", detail: "WireGuard profile" },
    { key: "profile:wg_home", name: "wg_home", label: "wg_home", detail: "Connected" }
  ]
  eq(Model.profileForTarget(targets, "wg_client").name, "wg_client")
  eq(Model.profileForTarget(targets, "wg_client.conf").name, "wg_client")
  eq(Model.profileForTarget(targets, "profile:wg_home").name, "wg_home")
  eq(Model.profileForTarget(targets, "WireGuard profile"), null)
  eq(Model.profileForTarget(targets, "Connected"), null)
  eq(Model.profileForTarget(targets, "country:CA"), null)
  eq(Model.profileForTarget(targets, ""), null)
})

test("wgTargets handles empty profiles array", () => {
  eq(Model.wgTargets([], english), [])
})

// ---------------------------------------------------------------- security

test("hasDangerousHooks detects PreUp/PostUp/PreDown/PostDown root execution directives", () => {
  eq(Model.hasDangerousHooks("PostUp = rm -rf /"), true)
  eq(Model.hasDangerousHooks("preup=/usr/bin/touch /tmp/pwn"), true)
  eq(Model.hasDangerousHooks("  PostDown  = /usr/bin/touch /tmp/pwn"), true)
  eq(Model.hasDangerousHooks("PreDown = iptables -F"), true)
  eq(Model.hasDangerousHooks("# PostUp = commented out"), false)
  eq(Model.hasDangerousHooks("; PreUp = commented out"), false)
  eq(Model.hasDangerousHooks("[Interface]\nPrivateKey = abc\nAddress = 10.0.0.1/24\n[Peer]\nPublicKey = def\nEndpoint = 1.2.3.4:51820\nAllowedIPs = 0.0.0.0/0"), false)
})

test("parseProfileListing parses files, hooks, unreadable files and unknown statuses", () => {
  const sample = "/p/safe.conf\tsafe\n/p/evil.conf\thas_hooks\n/p/locked.conf\tunreadable\n/p/odd.conf\tweird\n"
  const entries = Model.parseProfileListing(sample)
  eq(entries.length, 4)
  eq(entries[0].path, "/p/safe.conf")
  eq(entries[0].hasHooks, false)
  eq(entries[0].safe, true)
  eq(entries[1].path, "/p/evil.conf")
  eq(entries[1].hasHooks, true)
  eq(entries[2].unreadable, true)
  eq(entries[2].safe, false)
  eq(entries[3].safe, false)
})

test("wgTargets blocks profiles with dangerous root hooks", () => {
  const targets = Model.wgTargets([
    { name: "safe_server", confFile: "/p/safe.conf", active: false, hasHooks: false },
    { name: "evil_server", confFile: "/p/evil.conf", active: false, hasHooks: true }
  ], english)
  eq(targets.length, 2)
  eq(targets[0].blocked, false)
  eq(targets[0].detail, "WireGuard profile")
  eq(targets[0].glyph, Model.GLYPH_SHIELD)
  eq(targets[1].blocked, true)
  eq(targets[1].hasHooks, true)
  eq(targets[1].detail, "Blocked: contains root hooks")
  eq(targets[1].glyph, Model.GLYPH_SHIELD_OFF)
})

test("wgTargets blocks unreadable and unknown-status profiles", () => {
  const targets = Model.wgTargets([
    { name: "locked", confFile: "/p/locked.conf", active: false, unreadable: true, safe: false },
    { name: "odd", confFile: "/p/odd.conf", active: false, safe: false }
  ], english)
  eq(targets[0].blocked, true)
  eq(targets[0].detail, "Blocked: profile is unreadable")
  eq(targets[0].glyph, Model.GLYPH_SHIELD_OFF)
  eq(targets[1].blocked, true)
  eq(targets[1].detail, "WireGuard profile")
})

test("parsePublicIp sanitizes against XSS, command injection, and SSRF payloads", () => {
  eq(Model.parsePublicIp("1.2.3.4; rm -rf /"), "")
  eq(Model.parsePublicIp("<script>alert(1)</script>"), "")
  eq(Model.parsePublicIp("http://127.0.0.1:8080"), "")
  eq(Model.parsePublicIp("192.168.1.1\r\nSet-Cookie: test"), "")
  eq(Model.parsePublicIp("../../etc/passwd"), "")
})

test("wgInterfaceFor handles path traversal and special characters safely", () => {
  eq(Model.wgInterfaceFor("../../../etc/shadow.conf"), "shadow")
  eq(Model.wgInterfaceFor("/home/user/.config/vpn/work.conf"), "work")
  eq(Model.wgInterfaceFor("simple.conf"), "simple")
})

test("production profile scanner passes safe files and refuses hooks, missing and unreadable files", () => {
  const quote = (value) => "'" + String(value).replace(/'/g, "'\\''") + "'"
  const scan = (file) => {
    try {
      execFileSync("bash", ["-c", Model.profileScanCommand(quote(file))], { stdio: "pipe" })
      return 0
    } catch (error) {
      return error.status === undefined ? 1 : error.status
    }
  }
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "vpn-scan-"))
  const safe = path.join(dir, "safe.conf")
  const hooks = path.join(dir, "hooks.conf")
  const locked = path.join(dir, "locked.conf")
  try {
    fs.writeFileSync(safe, "[Interface]\nPrivateKey = x\n[Peer]\nEndpoint = 198.51.100.1:51820\nAllowedIPs = 0.0.0.0/0\n")
    fs.writeFileSync(hooks, "[Interface]\nPostUp = /usr/bin/id\n")
    fs.writeFileSync(locked, "[Interface]\nPrivateKey = x\n")
    fs.chmodSync(locked, 0o000)
    eq(scan(safe), 0)
    assert.notStrictEqual(scan(hooks), 0)
    assert.notStrictEqual(scan(path.join(dir, "missing.conf")), 0)
    if (process.getuid && process.getuid() !== 0) assert.notStrictEqual(scan(locked), 0)
  } finally {
    try { fs.chmodSync(locked, 0o600) } catch (e) {}
    fs.rmSync(dir, { recursive: true, force: true })
  }
})

// ------------------------------------------------------------------ report

for (const failure of failures) {
  console.error("FAIL  " + failure.name)
  console.error("      " + String(failure.error.message).split("\n").join("\n      "))
}

console.log(`${passed} passed, ${failures.length} failed`)
process.exit(failures.length === 0 ? 0 : 1)
