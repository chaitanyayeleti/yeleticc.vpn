# WireGuard VPN for Omarchy (`yeleticc.vpn`)

A native WireGuard VPN widget and management panel for the **Omarchy 4.6+ shell**.

![Omarchy Plugin](https://img.shields.io/badge/Omarchy-4.6%2B-blue?style=flat-square)
![Version](https://img.shields.io/badge/Version-1.4.0-indigo?style=flat-square)
![Tests](https://img.shields.io/badge/Tests-36%20passed-brightgreen?style=flat-square)
![License: MIT](https://img.shields.io/badge/License-MIT-green.svg?style=flat-square)
![Category: Network](https://img.shields.io/badge/Category-Network-orange?style=flat-square)

<p align="center">
  <img src="preview.png" width="380" alt="WireGuard VPN panel" />
</p>

---

## Features

- **One-click tunnel switching** between the WireGuard profiles in `~/.config/omarchy/vpn/profiles/`, through `wg-quick`.
- **Exit address and location** — the public IP, country flag, city and network provider, with click-to-copy.
- **Live tunnel metrics** — receiving and sending rates, session totals, latency, packet loss, endpoint, handshake age (where the system allows reading it) and route health. Multi-peer profiles aggregate all peers.
- **Connection notifications** from `omarchy-notification-send`; clicking one opens the panel.
- **Native Omarchy look** — the panel follows the active theme, typography, corner shape, motion and light/dark contrast.
- **Translation-ready UI** with an English catalog under `i18n/`; missing strings fall back to English, and adding a locale catalog follows Setup > Region > Language live.
- **Keyboard and mouse parity** — every row and action is reachable both ways.
- **Native profile import** through Omarchy's desktop-portal file chooser, then stored with `0600` permissions.
- **Confirmation before deletion**, and an active tunnel is brought down before its profile file is removed.
- **Root-hook protection** — profiles containing `PreUp`, `PostUp`, `PreDown` or `PostDown` are listed but refused, because `wg-quick` would run them as root.
- **Private by default** — the optional IP lookup also gates the latency ping; with it off the widget makes no outbound requests of its own.
- **IPC control** through `omarchy-shell`, including connect, disconnect, status and refresh.

---

## Requirements

- **Omarchy 4.6 or newer** (the Quattro shell).
- **`wireguard-tools`** — provides `wg` and `wg-quick`.
- **`curl`** — only used when the public-IP lookup is enabled.
- **`iputils`** (`ping`) — only used for the latency card when the public-IP/latency check is enabled.
- **A `resolvconf` provider** for profiles with a `DNS` line — `systemd-resolvconf` (recommended alongside the active `systemd-resolved`) or `openresolv`. Without one, `wg-quick` creates the interface, fails to apply DNS, and removes the interface again. The plugin reports that case as a missing dependency rather than a failed tunnel.

Install those two packages from the Arch repositories with Omarchy's package manager if they are not already present. The plugin does not install or upgrade system packages itself.

Connecting and disconnecting need root. The plugin uses `pkexec`, which shows Omarchy's polkit dialog. If the machine already has a passwordless `sudo` rule for `wg-quick`, the startup probe finds it and later actions run without a prompt.

---

## Installation

### Omarchy Marketplace

Open the Omarchy Menu → **Setup** → **Plugins**, search for **VPN**, and enable it.

### From the repository

```bash
omarchy plugin add https://github.com/chaitanyayeleti/yeleticc.vpn.git --enable
```

If the widget was installed but is not on the bar yet:

```bash
omarchy bar put yeleticc.vpn --section right
```

The current Omarchy install command follows the repository's `main` branch; the marketplace keeps a verified snapshot for the exact listed commit.

---

## Removal

```bash
omarchy plugin remove yeleticc.vpn
```

Your profiles in `~/.config/omarchy/vpn/profiles/` are left untouched; remove them yourself if you also want to delete the configuration. Removing the package with `wireguard-tools` is a separate system decision and is never done by the plugin.

---

## Profiles

Place WireGuard configuration files directly in:

```text
~/.config/omarchy/vpn/profiles/
```

The interface name is the file's basename, so `minipc_canada.conf` brings up `minipc_canada`. A minimal profile looks like this:

```ini
[Interface]
PrivateKey = <your private key>
Address = 10.0.0.2/24
DNS = 1.1.1.1

[Peer]
PublicKey = <server public key>
Endpoint = 198.51.100.10:51820
AllowedIPs = 0.0.0.0/0
```

Use **Select & Import Profile** in the panel to copy a `.conf` in through the desktop portal. The plugin:

- rejects files that are not `.conf`, empty, or larger than 64 KiB;
- refuses to overwrite an existing profile with the same name;
- creates a missing profiles directory as `0700`;
- never changes the permissions of an existing profiles directory;
- stores the imported file as `0600`.

Profiles may also be managed by hand. The panel polls `wg show interfaces`, which needs no root, so its status stays in sync with changes made in a terminal.

---

## Settings

Settings live in the widget's `shell.json` entry and are editable under **Setup → Plugins → VPN**:

| Key | Default | Meaning |
| --- | --- | --- |
| `refreshIntervalSec` | `15` | Local status poll interval, 5–600 seconds. |
| `profilesDir` | `~/.config/omarchy/vpn/profiles` | Directory holding `*.conf` profiles. `~` expands to your home directory; a relative path resolves against home. |
| `lookupPublicIp` | `true` | Ask `ipinfo.io` for the exit address, city and network when the tunnel changes, and allow the latency ping. Turn it off to keep the widget entirely local. |
| `notifications` | `true` | Desktop notification when a tunnel connects or disconnects. |

The lookup is never periodic. It runs when the tunnel changes, when you press **Reconnect**, and when the panel is opened with no cached address. The latency ping follows the same switch and only starts after the kernel reports the tunnel active. Local status polling only reads `wg`, `/sys` and the profile files; when `lookupPublicIp` is off, the plugin makes no outbound requests of its own.

---

## Keyboard and Mouse

| Key | Action |
| --- | --- |
| `j` / `↓` | Move down through profiles and actions |
| `k` / `↑` | Move up |
| `h` / `l` | Move between Reconnect and the master switch |
| `Enter` / `Space` | Activate the selected profile or action |
| `d` | Disconnect the active tunnel |
| `r` | Refresh status and the public address |
| `i` | Import a profile |
| `o` | Open the profiles directory |
| `x` / `Delete` | Remove the selected profile, after confirmation |
| `Esc` | Close the panel |

On the bar icon: left click opens the panel, right click toggles the tunnel (opening the panel with a “pick a profile” notice when there is more than one), and middle click refreshes. Click the address badge to copy the public IP.

---

## IPC

```bash
omarchy-shell yeleticc.vpn status
omarchy-shell yeleticc.vpn ip
omarchy-shell yeleticc.vpn toggle
omarchy-shell yeleticc.vpn quickconnect
omarchy-shell yeleticc.vpn connect <profile>
omarchy-shell yeleticc.vpn disconnect
omarchy-shell yeleticc.vpn open
omarchy-shell yeleticc.vpn close
omarchy-shell yeleticc.vpn refresh
```

`status` and `ip` print plain text for scripts. `toggle` and `quickconnect` return the outcome (`ok`, `no backend`, `no profiles`, `pick a profile`, `already connected`, `busy`, `blocked`). Use `open` or `close` for the panel. `connect` accepts an exact profile name, its `.conf` spelling, or its `profile:<name>` key; display text such as “WireGuard profile” never matches. Blocked profiles are refused.

---

## Security Notes

- The widget runs inside Omarchy's long-lived shell process. It treats profile names, endpoint strings, IP-geolocation fields and command output as untrusted: every dynamic `Text` is `PlainText`, and strings are bounded before display.
- A profile with root hooks is blocked before any elevated command runs. Every connect, handover, disconnect, reconnect and active-profile removal re-reads the exact file immediately before its `wg-quick` command; the listing scan is only for display. The scanner fails closed: a file it cannot read, or a scan that errors, is treated as unsafe.
- A failed handover teardown stops the switch. The new tunnel is not brought up while the old one may still be active, so two tunnels never compete for routes or DNS.
- `wg-quick` commands run as root through `pkexec` (or passwordless `sudo` when already configured for `wg-quick`). No command is built by interpolating untrusted text without shell quoting.
- The IP lookup is a fixed HTTPS request to `ipinfo.io`, with a timeout, a response-size cap, a no-downgrade protocol policy, and strict address validation. It is optional, and turning it off also disables the latency ping. A response that arrives after the connection changed is discarded.
- Only one bar instance (the first live copy across monitors) owns polling, pings and IP lookups; the others display its state. Shell restarts adopt an already-active tunnel without a false notification or startup-only lookup.
- `pkexec` prompts carry a polkit reason naming the WireGuard action and profile. Dismissed or refused authentication aborts the action without starting a second prompt or touching the active tunnel.
- The desktop portal owns the import dialog; the plugin never reads a path the user did not choose.
- Removing a profile asks first. An active tunnel is disconnected before its configuration file is deleted, so `wg-quick` still has the file it needs for teardown.

---

## Development

```bash
node tests/run.js        # pure model tests
tests/lint.sh            # Qt 6.12 qmllint with Omarchy's checks
omarchy plugin validate . # manifest, entry point and layout checks
omarchy agent look plugin . --out /tmp/vpn.png
```

The panel content is built on first open (`KeyboardPanel.content`), so the closed widget only owns the bar icon and the status poll.

---

## Changelog

### 1.4.0

- **Per-command security preflight** — connect, handover, disconnect, reconnect and removing an active profile re-scan the exact profile file immediately before every elevated `wg-quick` command; the target is scanned again before bring-up. Hooks, unreadable files and scanner errors fail closed, and the production scanner is exercised by the test suite.
- **Unreadable profiles are visibly blocked** rather than skipped, in both the listing and the preflight.
- **Failed handover teardown stops the switch** — reconnect and profile switching never start the new tunnel after a failed `wg-quick down`.
- **Authentication handling** — pkexec dismissal/refusal exits are reported as localized cancelled/refused messages; no second prompt or up command follows a dismissed teardown. pkexec prompts carry an Omarchy polkit reason.
- **Privacy** — the latency ping follows `lookupPublicIp`, starts only once the tunnel is actually active, and `iputils` is documented. With the setting off, the plugin makes no outbound requests.
- **One controller per shell** — the first live bar copy across monitors owns polling, pings and IP lookups; other copies display its state.
- **Startup baseline** — a shell restart or hot reload with a tunnel already up no longer fires a false “VPN Connected” notification or a startup-only IP request.
- **Safer profile directory** — existing directories are never chmodded; relative paths resolve against home.
- **Stale IP responses discarded** — lookups are generation-tagged; connection changes cancel retries and in-flight responses. Reconnect/disconnect prime the next lookup.
- **Health stats** — all peers' endpoints and AllowedIPs are aggregated for route detection, and handshake timestamps are read when the system allows `wg show all latest-handshakes`.
- **IPC** — `connect` matches only real profile names, `.conf` spellings and keys; `toggle`, `quickconnect` and `disconnect` return honest statuses.
- **UI feedback** — right-click with multiple profiles opens the panel on the “pick a profile” notice; the tunnel card shows “—” until health exists; “Working…” wins over “Connected” during actions.
- **Retranslatable errors** — errors are stored as keys plus arguments (or raw diagnostics), so switching language re-renders them.
- **Cleanup** — removed the unused multi-backend controller scaffolding, `country:` matching, and the dead `backends`/`use` IPC methods.
- **Docs** — translation coverage and no-network claims now match the implementation.

### 1.3.1

- **Clear DNS-provider error** — when a profile contains `DNS` and `resolvconf` is missing, the panel now explains that `systemd-resolvconf` or `openresolv` is needed instead of showing the raw `wg-quick` teardown line. This was the cause of connections that authenticated with `pkexec` and then disappeared.
- **Documented the resolver dependency** in Requirements.

### 1.3.0

- Rebuilt for the current Omarchy 4.6 shell: qualified `Commons.Color` palette access, `ShellIpc`, lazy panel content, vertical-bar awareness, current panel spacing and `Text.PlainText` on every text sink.
- Added a local translation catalog and made all display strings follow Omarchy's language live.
- Replaced the bundled ELF file picker with Omarchy's desktop-portal file chooser (`omarchy-file-select`), with `zenity`/`kdialog` fallbacks for older releases. The repository no longer ships a binary.
- Added confirmation before deleting a profile, and fixed deleting an active profile racing its own `wg-quick down`.
- Fixed notification click commands, which previously passed the whole command as one argv word.
- Added privacy and notification settings; the public-IP lookup can be disabled.
- Replaced hardcoded status colors with the active theme's accent, warning and urgent roles.
- Bounded and validated IP-geolocation responses; stricter IPv4/IPv6 parsing.
- Fixed clicking the already-connected profile asking `wg-quick` to bring up an existing interface again.
- Refreshed the exit address after a reconnect.

### 1.2.4

- Silent connect with passwordless sudo for `wg-quick`, falling back to `pkexec`.

### 1.2.3

- Graphical profile import, one-click profile removal, import permissions, and notification debouncing.

### 1.2.2

- Pre-flight scanning for root execution hooks and strict profiles-directory permissions.

### 1.2.0

- Kernel-state synchronization for accurate public-IP updates after disconnect.

---

## License

MIT License © 2026 [yeleticc](https://github.com/chaitanyayeleti)
