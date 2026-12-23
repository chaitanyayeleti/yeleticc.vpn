.pragma library

// Nerd Font glyphs are built from codepoints instead of raw characters so the
// file survives editing tools that mangle multi-byte sequences.
var GLYPH_VPN = String.fromCodePoint(0xF0582)
var GLYPH_CHECK = String.fromCodePoint(0xF012C)
var GLYPH_SHIELD = String.fromCodePoint(0xF0498)
var GLYPH_REFRESH = String.fromCodePoint(0xF0450)
var GLYPH_FOLDER = String.fromCodePoint(0xF024B)
var GLYPH_GLOBE = String.fromCodePoint(0xF0AC)
var GLYPH_DOWNLOAD = String.fromCodePoint(0xF01DA)
var GLYPH_UPLOAD = String.fromCodePoint(0xF01DC)
var GLYPH_SPEED = String.fromCodePoint(0xF04D4)
var GLYPH_LOCK = String.fromCodePoint(0xF033E)
var GLYPH_SHIELD_OFF = String.fromCodePoint(0xF099E)
var GLYPH_TRASH = String.fromCodePoint(0xF0547)
var GLYPH_COPY = String.fromCodePoint(0xF018F)

// ----------------------------------------------------------------- shared

// A catalog string is a whole sentence with a single %1 placeholder, so a
// language can move the value wherever its grammar wants it. Never glue
// translated fragments together in the UI.
function format(template, value) {
  var text = template === undefined || template === null ? "" : String(template)
  var arg = value === undefined || value === null ? "" : String(value)
  return text.replace("%1", arg)
}

// The QML side passes the plugin's Commons.Translations.t as `tr`. Tests pass
// their own, and every call falls back to English when the catalog is missing.
function trText(tr, key, fallback) {
  if (typeof tr === "function") {
    var value = tr(key, fallback)
    if (typeof value === "string" && value !== "" && value !== key) return value
  }
  return fallback
}

// Text that arrives from a network response or a filename is untrusted. Keep
// it on one line, strip control characters, and bound it before it reaches the
// UI (every Text element that shows it is PlainText as well).
function sanitizeField(value, maxLength) {
  var text = String(value === undefined || value === null ? "" : value)
    .replace(/[\u0000-\u001f\u007f-\u009f]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
  var limit = Math.max(0, Number(maxLength) || 0)
  if (limit > 0 && text.length > limit) text = text.substring(0, limit).trim()
  return text
}

function elide(text, limit) {
  var value = String(text || "").replace(/\s+/g, " ").trim()
  if (!(limit > 0) || value.length <= limit) return value
  return value.substring(0, limit - 1) + "…"
}

function detail(label, value) {
  return { label: label, value: String(value === undefined || value === null ? "" : value) }
}

// Settings hold a directory path; resolve ~ and relative paths against the
// home directory so a bare name can never depend on the shell process's cwd.
function resolveProfilesDir(raw, home) {
  var dir = String(raw === undefined || raw === null ? "" : raw).trim()
  if (dir === "") dir = "~/.config/omarchy/vpn/profiles"
  var base = String(home || "")
  if (dir === "~") return base
  if (dir.indexOf("~/") === 0) return base + dir.substring(1)
  if (dir.charAt(0) !== "/") return base + "/" + dir
  return dir
}

// -------------------------------------------------------------- public IP

function isIPv4(text) {
  var parts = String(text || "").split(".")
  if (parts.length !== 4) return false
  for (var i = 0; i < parts.length; i++) {
    if (!/^\d{1,3}$/.test(parts[i])) return false
    if (parts[i].length > 1 && parts[i][0] === "0") return false
    if (parseInt(parts[i], 10) > 255) return false
  }
  return true
}

// Validates the shape of an IPv6 address rather than every legal spelling:
// 8 groups of 1-4 hex digits, one "::" allowed to stand in for one or more
// groups, and an IPv4 tail counted as the two groups it is.
function isIPv6(text) {
  var value = String(text || "")
  if (value === "" || value.length > 45) return false
  if (!/^[0-9a-fA-F:.]+$/.test(value)) return false

  if (value.indexOf(".") !== -1) {
    var lastColon = value.lastIndexOf(":")
    if (lastColon < 0) return false
    var v4 = value.substring(lastColon + 1)
    if (!isIPv4(v4)) return false
    value = value.substring(0, lastColon + 1) + "0:0"
  }

  var compressed = value.indexOf("::") !== -1
  if (compressed && value.indexOf("::") !== value.lastIndexOf("::")) return false

  var sides = value.split("::")
  var groups = []
  for (var s = 0; s < sides.length; s++) {
    if (sides[s] === "") continue
    var part = sides[s].split(":")
    for (var i = 0; i < part.length; i++) groups.push(part[i])
  }
  for (var g = 0; g < groups.length; g++) {
    if (!/^[0-9a-fA-F]{1,4}$/.test(groups[g])) return false
  }

  if (compressed) return groups.length <= 7
  return groups.length === 8
}

// The exit address lookup answers with a bare address and nothing else. A
// captive portal's login page, a proxy's error body, or anything else that
// came back with it is not an answer — and this is the one number a user reads
// to decide whether the tunnel is carrying their traffic, so rendering
// whatever arrived would be the widget confirming a route it never saw.
// Returns "" for anything that is not an address literal.
function parsePublicIp(raw) {
  var text = String(raw === undefined || raw === null ? "" : raw).trim()
  // Longest possible IPv6 text form; anything longer is not an address.
  if (text === "" || text.length > 45) return ""
  if (isIPv4(text)) return text
  if (isIPv6(text)) return text.toLowerCase()
  return ""
}

function countryCodeToFlag(countryCode) {
  var code = String(countryCode || "").trim().toUpperCase()
  if (code.length !== 2 || !/^[A-Z]{2}$/.test(code)) return ""
  var base = 127397 // (0x1F1E6 - 'A'.charCodeAt(0))
  return String.fromCodePoint(base + code.charCodeAt(0)) + String.fromCodePoint(base + code.charCodeAt(1))
}

function parseGeoIp(raw) {
  var text = String(raw === undefined || raw === null ? "" : raw).trim()
  var result = {
    ip: "",
    city: "",
    region: "",
    country: "",
    flag: "",
    org: "",
    locationText: ""
  }
  if (text === "") return result
  // The caller caps curl's response; this is the second line of defence for a
  // body that still arrives through a proxy or a replaced endpoint.
  if (text.length > 65536) text = text.substring(0, 65536)

  try {
    var data = JSON.parse(text)
    if (data && typeof data === "object" && !Array.isArray(data)) {
      result.ip = parsePublicIp(data.ip || data.query || "")
      result.city = sanitizeField(data.city, 80)
      result.region = sanitizeField(data.region || data.regionName, 80)
      result.country = sanitizeField(data.country || data.countryCode, 80)
      result.flag = countryCodeToFlag(result.country)
      result.org = sanitizeField(data.org, 80).replace(/^AS\d+\s+/, "")

      var locParts = []
      if (result.city !== "") locParts.push(result.city)
      if (result.country !== "") locParts.push(result.country)
      result.locationText = locParts.join(", ")
    }
  } catch (e) {
    result.ip = parsePublicIp(text)
  }
  return result
}

// ---------------------------------------------------------------- WireGuard
//
// WireGuard on this machine is wg-quick over plain *.conf files in a profiles
// directory, not NetworkManager profiles. The interface name is the config
// basename: wg_client.conf brings up `wg_client`. `wg show interfaces` lists
// the up interfaces without needing root, which is what makes status cheap and
// safe to poll.

// `wg show interfaces` separates interface names with whitespace. An empty
// read, or a read that failed, means nothing is up.
function parseWgInterfaces(raw) {
  var names = []
  var parts = String(raw || "").trim().split(/\s+/)
  for (var i = 0; i < parts.length; i++) {
    var name = parts[i].trim()
    if (name === "" || !/^[A-Za-z0-9_.-]+$/.test(name)) continue
    if (names.indexOf(name) < 0) names.push(name)
  }
  return names
}

function parseSysfsStats(raw) {
  var health = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (line === "") continue
    var fields = line.split("\t")
    var iface = String(fields[0] || "").trim()
    if (iface === "") continue
    var rx = parseInt(fields[1], 10) || 0
    var tx = parseInt(fields[2], 10) || 0
    // Comma-separated across all peers in the profile. Endpoint hosts cannot
    // contain a comma, and AllowedIPs is itself a comma-separated list.
    var rawEndpoints = String(fields[3] || "").split(",")
    var endpoints = []
    for (var e = 0; e < rawEndpoints.length; e++) {
      var endpoint = sanitizeField(rawEndpoints[e], 80)
      if (endpoint !== "" && endpoints.indexOf(endpoint) === -1) endpoints.push(endpoint)
    }
    var allowed = String(fields[4] || "").split(",")
    var defaultRoute = false
    for (var j = 0; j < allowed.length; j++) {
      var cidr = allowed[j].trim()
      if (cidr === "0.0.0.0/0" || cidr === "::/0") defaultRoute = true
    }
    health[iface] = {
      endpoints: endpoints,
      lastHandshake: parseInt(fields[5], 10) || 0,
      rxBytes: rx,
      txBytes: tx,
      defaultRoute: defaultRoute
    }
  }
  return health
}

// The theme is written in the user's language, so the numbers inside these
// strings go through Commons.I18n.formatNumber when QML supplies it. The
// defaults keep the pure tests independent of a QML engine.
function formatNumberDefault(value, decimals) {
  var n = Number(value)
  if (!isFinite(n)) n = 0
  if (decimals > 0) return n.toFixed(decimals)
  return String(Math.round(n))
}

function formatBytes(bytes, formatNumber) {
  var value = Math.max(0, Number(bytes) || 0)
  var units = ["B", "KiB", "MiB", "GiB", "TiB"]
  var index = 0
  while (value >= 1024 && index < units.length - 1) {
    value /= 1024
    index++
  }
  var decimals = index === 0 ? 0 : (value >= 10 ? 0 : 1)
  var number = typeof formatNumber === "function"
    ? formatNumber(value, decimals)
    : formatNumberDefault(value, decimals)
  return number + " " + units[index]
}

function formatRate(bytesPerSecond, formatNumber) {
  return formatBytes(bytesPerSecond, formatNumber) + "/s"
}

function formatHandshakeAge(timestamp, nowSeconds, tr) {
  var stamp = Number(timestamp) || 0
  if (!stamp) return trText(tr, "vpn.age.never", "Never")
  var seconds = Math.max(0, Math.floor((Number(nowSeconds) || Date.now() / 1000) - stamp))
  if (seconds < 60) return format(trText(tr, "vpn.age.seconds", "%1s ago"), seconds)
  if (seconds < 3600) return format(trText(tr, "vpn.age.minutes", "%1m ago"), Math.floor(seconds / 60))
  if (seconds < 86400) return format(trText(tr, "vpn.age.hours", "%1h ago"), Math.floor(seconds / 3600))
  return format(trText(tr, "vpn.age.days", "%1d ago"), Math.floor(seconds / 86400))
}

// The config basename is the interface name wg-quick would bring up.
function wgInterfaceFor(confFile) {
  var base = String(confFile || "").replace(/\\/g, "/").split("/").pop()
  return base.replace(/\.conf$/i, "")
}

// A file chosen in the desktop portal gets a destination name of our own:
// only the characters wg-quick accepts, never a path or a leading dot, and
// short enough for the kernel's interface-name limit. Returns "" for
// anything that is not a .conf file.
function safeProfileFileName(path) {
  var base = String(path || "").replace(/\\/g, "/").split("/").pop()
  if (!/\.conf$/i.test(base)) return ""
  var clean = base.slice(0, -5)
    .replace(/[^A-Za-z0-9_.-]/g, "")
    .replace(/^[.-]+/, "")
    .replace(/\.{2,}/g, ".")
  // The kernel interface name (and so the wg-quick config basename) is
  // limited to 15 characters; a longer import would never come up.
  if (clean.length > 15) clean = clean.substring(0, 15).replace(/[.-]+$/, "")
  if (clean === "") clean = "wg_imported"
  return clean + ".conf"
}

function wgSummary(profiles, tr) {
  for (var i = 0; i < profiles.length; i++) {
    if (profiles[i].active) return profiles[i].name
  }
  return profiles.length === 0
    ? trText(tr, "vpn.summary.noProfiles", "No profiles")
    : trText(tr, "vpn.summary.notConnected", "Not connected")
}

// wg-quick calls resolvconf to apply a profile's DNS line. On a minimal
// Arch install that provider may be missing; wg-quick then deletes the
// interface it just created, which looks like a failed connection rather than
// a missing system package.
function isResolvconfError(text) {
  return /resolvconf:\s*(?:command\s+not\s+found|not\s+found)/i.test(String(text || ""))
}

function parsePingOutput(raw) {
  var text = String(raw || "").trim()
  var result = { latencyMs: -1, packetLoss: -1 }
  if (text === "") return result

  var lossMatch = text.match(/(\d+(?:\.\d+)?)%\s+packet\s+loss/i)
  if (lossMatch) {
    result.packetLoss = parseFloat(lossMatch[1])
  }

  var rttMatch = text.match(/(?:rtt|round-trip)\s+min\/avg\/max\/(?:mdev|stddev)\s*=\s*([0-9.]+)\/([0-9.]+)\/([0-9.]+)/i)
  if (rttMatch) {
    result.latencyMs = parseFloat(rttMatch[2])
  }
  return result
}

// A dash rather than a word: the stat card's own label already says what the
// number means, so the placeholder needs no translation.
function formatLatency(pingInfo) {
  if (!pingInfo || pingInfo.latencyMs < 0) return "—"
  return Math.round(pingInfo.latencyMs) + " ms"
}

function formatPacketLoss(pingInfo) {
  if (!pingInfo || pingInfo.packetLoss < 0) return "—"
  return Math.round(pingInfo.packetLoss) + "%"
}

function wgDetails(profiles, healthByInterface, pingInfo, geoInfo, tr, formatNumber) {
  var rows = []
  for (var i = 0; i < profiles.length; i++) {
    if (!profiles[i].active) continue
    var health = healthByInterface ? healthByInterface[wgInterfaceFor(profiles[i].confFile)] : null
    rows.push(detail(trText(tr, "vpn.detail.profile", "Profile"), profiles[i].name))
    rows.push(detail(trText(tr, "vpn.detail.interface", "Interface"), wgInterfaceFor(profiles[i].confFile)))
    if (geoInfo && (geoInfo.locationText || geoInfo.flag)) {
      var loc = (geoInfo.flag ? geoInfo.flag + " " : "") + (geoInfo.locationText || geoInfo.country || "")
      if (loc.trim() !== "") rows.push(detail(trText(tr, "vpn.detail.location", "Location"), loc.trim()))
    }
    if (geoInfo && geoInfo.org) {
      rows.push(detail(trText(tr, "vpn.detail.network", "ISP / Network"), geoInfo.org))
    }
    if (pingInfo !== undefined && pingInfo !== null) {
      rows.push(detail(trText(tr, "vpn.detail.latency", "Latency"), formatLatency(pingInfo)))
      rows.push(detail(trText(tr, "vpn.detail.loss", "Packet loss"), formatPacketLoss(pingInfo)))
    }
    if (health) {
      if (health.endpoints.length > 0) rows.push(detail(trText(tr, "vpn.detail.endpoint", "Endpoint"), health.endpoints.join(", ")))
      rows.push(detail(trText(tr, "vpn.detail.receiving", "Receiving"), formatRate(health.rxRate || 0, formatNumber)))
      rows.push(detail(trText(tr, "vpn.detail.sending", "Sending"), formatRate(health.txRate || 0, formatNumber)))
      rows.push(detail(trText(tr, "vpn.detail.downloaded", "Downloaded"), formatBytes(health.rxBytes, formatNumber)))
      rows.push(detail(trText(tr, "vpn.detail.uploaded", "Uploaded"), formatBytes(health.txBytes, formatNumber)))
      if (health.lastHandshake > 0) {
        rows.push(detail(trText(tr, "vpn.detail.handshake", "Last handshake"),
          formatHandshakeAge(health.lastHandshake, Date.now() / 1000, tr)))
      }
      rows.push(detail(trText(tr, "vpn.detail.defaultRoute", "Default route"),
        health.defaultRoute
          ? trText(tr, "vpn.detail.routeYes", "Yes")
          : trText(tr, "vpn.detail.routeNo", "No — traffic may bypass the VPN")))
    }
  }
  if (rows.length > 0) rows.push(detail(trText(tr, "vpn.detail.managedBy", "Managed by"), "wg-quick"))
  return rows
}

// wg-quick runs PreUp/PostUp/PreDown/PostDown as root. A profile carrying one
// can execute arbitrary commands the user never reviewed, so it is listed but
// refuses to connect. The shell scanner fails closed too; this is the pure
// half used by the tests.
function hasDangerousHooks(confText) {
  var lines = String(confText || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (line.indexOf("#") === 0 || line.indexOf(";") === 0) continue
    if (/^(preup|postup|predown|postdown)\s*=/i.test(line)) {
      return true
    }
  }
  return false
}

// The exact shell predicate used before every elevated wg-quick command.
// Kept here so tests exercise the production scanner rather than a duplicate:
// exit 0 means readable and free of root-execution directives, and every other
// result (hook found, missing, unreadable, grep error) is a refusal.
function profileScanCommand(quotedConf) {
  return "LC_ALL=C; f=" + String(quotedConf || "") + "; " +
    "[[ -f \"$f\" && -r \"$f\" ]] || exit 1; " +
    "grep -Eiq '^[[:space:]]*(preup|postup|predown|postdown)[[:space:]]*=' \"$f\" 2>/dev/null; " +
    "status=$?; " +
    "if (( status == 1 )); then exit 0; fi; " +
    "exit 1"
}

function parseProfileListing(raw) {
  var list = []
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (line === "") continue
    var parts = line.split("\t")
    var path = parts[0].trim()
    if (path === "") continue
    var status = parts.length > 1 ? parts[1].trim() : "safe"
    var hasHooks = status === "has_hooks"
    var unreadable = status === "unreadable"
    list.push({
      path: path,
      status: status,
      hasHooks: hasHooks,
      unreadable: unreadable,
      safe: status === "safe"
    })
  }
  return list
}

function wgTargets(profiles, tr) {
  var targets = []
  for (var i = 0; i < profiles.length; i++) {
    var profile = profiles[i]
    var blocked = profile.hasHooks === true || profile.unreadable === true || profile.safe === false
    var detailText = profile.unreadable === true
      ? trText(tr, "vpn.target.unreadable", "Blocked: profile is unreadable")
      : (profile.hasHooks === true
        ? trText(tr, "vpn.target.blocked", "Blocked: contains root hooks")
        : (profile.active
          ? trText(tr, "vpn.target.connected", "Connected")
          : trText(tr, "vpn.target.profile", "WireGuard profile")))
    targets.push({
      key: "profile:" + profile.name,
      name: profile.name,
      label: profile.name,
      detail: detailText,
      glyph: blocked ? GLYPH_SHIELD_OFF : GLYPH_SHIELD,
      confFile: profile.confFile,
      active: profile.active,
      hasHooks: profile.hasHooks === true,
      unreadable: profile.unreadable === true,
      blocked: blocked
    })
  }
  return targets
}

// IPC resolves a user-supplied name against real profile targets only. A
// display-only value such as "WireGuard profile" or "Connected" is never an
// identifier, and a .conf suffix is accepted because users copy file names.
function profileForTarget(targets, wanted) {
  var text = String(wanted === undefined || wanted === null ? "" : wanted).trim()
  if (text === "") return null
  var bare = text.replace(/\.conf$/i, "")
  for (var i = 0; i < targets.length; i++) {
    var candidate = targets[i]
    if (candidate.key === text || candidate.key === "profile:" + bare
        || candidate.label === text || candidate.label === bare
        || candidate.name === bare) return candidate
  }
  return null
}

function activeWgProfile(profiles) {
  for (var i = 0; i < profiles.length; i++) {
    if (profiles[i].active) return profiles[i]
  }
  return null
}
