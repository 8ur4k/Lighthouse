<div align="center">

<img src="Resources/AppIcon-1024.png" width="128" alt="Watchtower icon">

# Watchtower

### A control tower for your Mac.

Network, performance, storage, devices and security, all in **one window**, in plain words.<br>
It shows what is going on and why, and lets you act on it in one click.

[![Latest release](https://img.shields.io/github/v/release/8ur4k/watchtower?label=release&color=2ec4b6&style=for-the-badge)](https://github.com/8ur4k/watchtower/releases/latest)
[![Download](https://img.shields.io/badge/%E2%AC%87%EF%B8%8E%20Download-macOS%2026%2B-111?style=for-the-badge&logo=apple)](https://github.com/8ur4k/watchtower/releases/latest)
[![License](https://img.shields.io/badge/license-MIT-555?style=for-the-badge)](LICENSE)

<br>

<img src="docs/media/hero.gif" width="760" alt="Watchtower's launch animation, then a tour of its screens">

<sub>All pictures on this page show made-up demo data (<code>Watchtower --demo</code>). <a href="docs/media/tour.mp4">Watch the tour in full quality</a>.</sub>

</div>

---

## At a glance

| | | |
|:---:|:---:|:---:|
| 🌐 **Network**<br><sub>Which app, where, how much. Even behind a VPN.</sub> | ⚡ **Performance**<br><sub>CPU, memory, GPU, energy.</sub> | 💽 **Storage**<br><sub>Ring map, smart cleanup, duplicates.</sub> |
| 📡 **Devices**<br><sub>Bluetooth radar, AirTag alert, USB, camera.</sub> | 🎚️ **Sound Mixer**<br><sub>A volume for every app, up to 300%.</sub> | 🛡️ **Security**<br><sub>Score, startup items, extensions, permissions.</sub> |
| 🕵️ **Install Detective**<br><sub>What did an installer leave on your Mac?</sub> | 🌍 **DPI Bypass**<br><sub>Get past DPI blocks without a VPN.</sub> | 🔴 **Replay Buffer**<br><sub>The last minutes of your screen, always ready.</sub> |
| 🚦 **Rules**<br><sub>Cut or slow down an app's internet.</sub> | 🤖 **Assistant**<br><sub>Ask about your Mac in plain words.</sub> | 🔌 **Claude (MCP)**<br><sub>Claude uses Watchtower as a tool.</sub> |

> **Your data stays on your Mac.** Watchtower sends nothing to any server. If you turn on the optional AI, only
> **names and numbers** are shared, never file contents. The AI can't do anything on its own: every action asks for
> **your approval** inside Watchtower.

The interface is in **English** and **Turkish** (Settings › General › Language).

---

## Overview: your Mac's health on one screen

<img src="docs/media/overview.png" alt="Overview screen with a health score, live gauges and smart findings">

A health score, live gauges and **"what needs your attention right now"**. When Watchtower notices something (an app
wearing out the CPU, the disk filling up, the microphone left on), it tells you itself.

---

## 🌐 Network: who is eating the internet?

<table>
<tr>
<td width="50%"><img src="docs/media/network-live.gif" alt="Live per-app network usage"></td>
<td width="50%"><img src="docs/media/network-connections.png" alt="Every connection with its destination and purpose"></td>
</tr>
<tr>
<td><b>Which app downloads how much and which sites it talks to</b>, live, second by second. With a VPN on, the real destinations still show.</td>
<td><b>Why the traffic happens:</b> an app's traffic is split into calls, updates, streaming, sync, ads… <b>Cut an app's internet</b> or <b>limit its speed</b> in one click.</td>
</tr>
</table>

**Live packet inspector.** Watch an app's packets live: DNS, TLS (SNI), QUIC and plain HTTP are made readable.
Save a 30-second `.pcap` and open it in Wireshark. Encrypted content stays encrypted; Watchtower never claims otherwise.

<img src="docs/media/network-history.png" alt="Daily network usage history per app">

---

## ⚡ Performance

<img src="docs/media/performance.png" alt="Per-app CPU, memory, GPU, energy, disk and network">

CPU, memory, **GPU** and energy use, app by app. Quit, pause, change priority or move an app to the efficiency cores
from here. Critical system processes are never stopped.

---

## 💽 Storage: map your disk

<table>
<tr>
<td width="50%"><img src="docs/media/storage-map.png" alt="Sunburst map of the disk"></td>
<td width="50%"><img src="docs/media/storage-cleanup.png" alt="Smart cleanup groups with risk levels"></td>
</tr>
<tr>
<td><b>Ring map.</b> The whole disk is scanned in seconds. Click a ring to step into a folder. Every file shows a preview, its dates, where it was downloaded from and which app made it.</td>
<td><b>Smart Cleanup.</b> Caches, leftovers of removed apps, old logs: colours show what is <b>safe</b> to delete. Deleted items go to the <b>Trash</b> first.</td>
</tr>
</table>

Also: large files, duplicate files, removing apps together with their leftovers, and live disk activity
(which app is writing what to the disk right now).

---

## 📡 Devices: what's around you?

<table>
<tr>
<td width="50%"><img src="docs/media/devices-radar.png" alt="Bluetooth radar with nearby devices"></td>
<td width="50%"><img src="docs/media/devices-bluetooth.png" alt="Bluetooth devices with battery levels"></td>
</tr>
</table>

The **Bluetooth radar** shows nearby phones, headphones, watches and **trackers (AirTag and others)** with their distance,
and warns you when one has followed you for a while. Also: Bluetooth battery levels, USB and disks, audio devices, who is
using the camera and microphone right now, and displays.

---

## 🎚️ Sound Mixer: a volume for every app

<table>
<tr>
<td width="50%"><img src="docs/media/sound-live.gif" alt="Per-app volume sliders with live levels"></td>
<td width="50%"><img src="docs/media/sound-mixer.png" alt="Sound Mixer with outputs and microphone priority"></td>
</tr>
</table>

**Lower, mute or boost up to 300%** each app's sound, or send it to another output (headphones / speakers). There is also
a menu bar panel styled like Control Center. **Microphone priority:** put your microphones in order; when one is plugged
in or removed, the Mac switches to the right one by itself.

---

## 🛡️ Security

<table>
<tr>
<td width="50%"><img src="docs/media/security.png" alt="Security score and macOS protections"></td>
<td width="50%"><img src="docs/media/security-startup.png" alt="Startup items with risk notes"></td>
</tr>
<tr>
<td>A <b>security score</b> and the state of macOS protections: SIP, Gatekeeper, FileVault, firewall, XProtect…</td>
<td><b>Everything that runs at startup</b>, with a risk note. Unsigned, unnotarized or orphaned items are flagged and can be turned off in one click, <b>reversibly</b>.</td>
</tr>
</table>

Browser and system extensions, privacy permissions (camera, microphone, screen recording…), open ports, VPN leaks and
suspicious processes.

---

## 🕵️ Install Detective: what did an installation leave on your Mac?

<img src="docs/media/install-detective.png" alt="Install Detective with recorded installation reports">

When you open a `.dmg` or install a `.pkg`, Watchtower starts recording by itself. When the installation is done you get a
report: **what was added, changed and deleted**, and what needs attention (privileged helpers, background services,
system extensions). **Remove Without Leftovers** undoes it all; nothing that existed before the installation is touched.

---

## 🌍 DPI Bypass: open internet without a VPN

<img src="docs/media/dpi-bypass.png" alt="DPI Bypass status with relayed connections and secure DNS">

Some internet providers block sites by reading the first packet of a connection (the TLS ClientHello). DPI Bypass splits
that packet so the provider can't read it and confuses it with decoy packets. Your traffic **goes to no server**: it is not
a VPN and doesn't slow you down. Secure DNS (DoH) is included. It runs as a service of its own, independent of the app, and
is active as soon as the Mac starts. If something goes wrong it switches itself to safe mode.

---

## 🔴 Replay Buffer: never miss the moment

<img src="docs/media/replay-buffer.png" alt="Replay Buffer clips and recording status">

The **last minutes** of your screen (and sound) are always kept ready. When something happens, press **⌥F10** (you can change it) and that
moment is saved, like "save the last 15 minutes" on a game console, on your Mac.<br>
**Privacy:** the apps you choose show up **blurred, pixelated or black** in the recording, or not at all, and their sound
stays out of it. Cut, split sounds and add effects in the built-in editor.

---

## 🤖 Assistant and Claude connection

<img src="docs/media/assistant.png" alt="Assistant answering why the internet is slow">

Ask **"What is slowing down my internet?"** or **"What are the biggest things I can safely delete?"**. The assistant looks
at Watchtower's data and answers; if it needs to act (quit an app, block, delete) it first shows an **approval card**.

Watchtower also includes an **MCP server**: Claude (desktop or Claude Code) can use Watchtower as a tool. Every action
Claude takes still waits for your approval inside Watchtower.

---

## ⬇️ Install

1. **[Download the latest release](https://github.com/8ur4k/watchtower/releases/latest)** (`Watchtower-….zip`).
2. Unzip it and drag **Watchtower.app** into your **Applications** folder.
3. On first launch macOS may say *"the developer cannot be verified"*: Watchtower is not notarized by Apple (that is a
   paid service). Press **Open Anyway** at the bottom of **System Settings › Privacy & Security**. Or in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Watchtower.app
   ```

4. The welcome screen walks you through the permissions, one by one, with what each is for. All of them are optional.

Watchtower keeps itself up to date: new versions show up as a banner inside the app (**Update and Restart**).

**Requires:** macOS 26 (Tahoe) or later, Apple Silicon.

<details>
<summary><b>What is each permission for?</b></summary>

| Permission | What it's for |
|---|---|
| **Full Disk Access** | Mapping the whole disk, reading privacy permissions and security settings |
| **Helper service (administrator)** | Internet blocking and speed limits, seeing traffic behind a VPN, live disk activity, managing system processes. Asks for your Mac password once while installing. |
| **Notifications** | Telling you when the disk fills up, a new app goes online or something suspicious happens |
| **Location** | Only to read the name of the Wi‑Fi network you're on (macOS gives it no other way). Your location is not used. |
| **Bluetooth** | The nearby-device radar and tracker alert |
| **System audio recording** | Sound Mixer (to set each app's volume separately) |
| **Screen recording** | Only if Replay Buffer is on |

You can come back to this screen from **Help › Permissions & Setup…**.
</details>

---

## 🔒 Principles

- **Local.** No account, no server, no tracking.
- **Trash first.** Deleting moves things to the Trash by default; permanent deletion asks again.
  Critical places such as `/System`, `/usr` or your home folder itself can't be deleted in any way.
- **The AI only looks.** It only ever gets names, sizes and dates; never file contents or packet contents.
  Every action happens with your approval. Without a key, no AI button shows anywhere.
- **Reversible.** Disabled startup items, rules, blocks: each can be undone in one click.

---

## 🛠️ Technical details

Watchtower is a native **SwiftUI** app built with the Command Line Tools (~45,000 lines of Swift, no external
dependencies). Work that needs privileges is split into separate, narrowly scoped services:

```mermaid
flowchart LR
    subgraph User["User session"]
        APP["Watchtower.app<br/>SwiftUI · @Observable"]
        REPLAY["Watchtower Replay<br/>launchd agent · ScreenCaptureKit"]
        MCP["watchtower-mcp<br/>stdio ⇄ unix socket bridge"]
        CLAUDE["Claude / MCP client"]
    end
    subgraph Root["root (launchd daemons)"]
        HELPER["io.watchtower.helper<br/>pf · dummynet · pktap · fs_usage"]
        DPI["io.watchtower.dpi<br/>relay · desync · DoH"]
    end
    CLAUDE --> MCP -- "agent.sock (approval card)" --> APP
    APP -- "helper.sock<br/>signature-checked" --> HELPER
    APP -- "control.sock" --> DPI
    APP -- "control.sock" --> REPLAY
    HELPER -. "pf anchor 250" .-> NET(("Network"))
    DPI -. "pf anchor 251 · route-to lo0" .-> NET
```

<details>
<summary><b>Components</b></summary>

| Component | What it does |
|---|---|
| `Sources/Watchtower` | The app. Per-app traffic from `nettop`; process, GPU and energy measurements from `libproc`/IOKit; a disk scanner on `getattrlistbulk` (struct-of-arrays file tree); a CoreBluetooth radar; the sound mixer on Core Audio process taps; SQLite usage history; the DeepSeek assistant. |
| `Sources/WatchtowerHelper` | The root helper. Per-app blocks and limits: **pf** rules on each socket's local port (anchor `com.apple/250.Watchtower`) and **dummynet** pipes; a marked section in `/etc/hosts`; packet capture through **pktap** with a hand-assembled kernel BPF filter (matched to apps via DNS/SNI/HTTP); focused `fs_usage`. |
| `Sources/WatchtowerDPI` | An independent root DPI bypass service: users' 80/443 traffic goes to a local relay through pf `rdr`; TCP/TLS record splitting, out-of-order sending, a decoy ClientHello with a TTL measured per network (raw socket), automatic fallback methods, DoH. Each activation checks the path as user `nobody`; on trouble it goes to safe mode. |
| `Sources/WatchtowerReplay` | A user agent. Three ScreenCaptureKit streams (picture, censor overlay, sound), a buffer of 4-second mp4 pieces, joining without re-encoding, real-time noise reduction (vDSP), a video editor in its own process. |
| `Sources/WatchtowerMCP` | A stdio ⇄ unix socket bridge for MCP clients such as Claude. |
| `Sources/WatchtowerKit` | Shared code: JSON values, a line-based socket protocol, the nettop parser, the helper protocol, signature checks. |
| `Sources/Watchtower/Demo` | Made-up data for every screen (`Watchtower --demo`); `scripts/make-media.sh` renders this page's pictures from it. |

</details>

<details>
<summary><b>Security model</b></summary>

- The helper only accepts commands from a Watchtower (`io.watchtower.app`) **signed with the same certificate**.
- The helper **never** runs arbitrary code as root or writes/deletes arbitrary places: deleting is limited to known
  leftover locations with a symlink-safe check, and critical system processes are never signalled.
- Updating the helper always asks for the Mac password (password-free self-update was removed on purpose). The install
  script re-verifies the copied binary as root with `codesign -R`.
- AI actions (DeepSeek or MCP) always go through an in-app approval card.

</details>

<details>
<summary><b>Building from source</b></summary>

No Xcode needed; the Command Line Tools are enough.

```bash
git clone https://github.com/8ur4k/watchtower.git && cd watchtower
scripts/setup-signing.sh      # once: creates a local signing certificate
scripts/install.sh            # builds, signs, installs to /Applications and opens it
```

- Build: `swift build --build-system native` (the default build system doesn't work on this setup).
- `scripts/build.sh [release|debug]` → `dist/Watchtower.app` (app, helper, DPI service, Replay, MCP bridge).
- `scripts/test-update.sh "note"` → builds a **test build** and offers it only to the Watchtower installed on your Mac:
  the sidebar shows *Test build ready* within a second or two, one click installs it. Nothing is published; the
  builds sit in `~/Library/Application Support/Watchtower/Local Updates`. Try a change this way as often as you like.
- `scripts/release.sh "note"` → when you are happy with it: builds the version and publishes it as a **GitHub Release**;
  every copy offers it within about ten minutes. (Publishing needs push rights to the repo and `gh auth login`.)
- Self-tests (no root needed): `WatchtowerHelper --selftest`, `WatchtowerDPI --selftest`,
  `WatchtowerReplay --selftest`, `Watchtower --packet-selftest`.
- Translations: English is in the code; Turkish lives in `Resources/Localization/tr.lproj`. `scripts/l10n-check.sh`
  lists texts that have no Turkish line yet.
- Detailed architecture notes: [`CLAUDE.md`](CLAUDE.md).

</details>

<details>
<summary><b>Connecting Claude (MCP)</b></summary>

**Allow MCP connections** under **Settings › AI and MCP** is on by default. For Claude Code:

```bash
claude mcp add --scope user watchtower -- "/Applications/Watchtower.app/Contents/Helpers/watchtower-mcp"
```

For the Claude desktop app, use the **Add to Claude Desktop…** button in Settings.
Read tools (system overview, connections, storage, security…) need no approval; action tools (quit, block, move to
Trash…) ask for approval inside Watchtower every time.

**DeepSeek assistant:** paste your API key into `~/Library/Application Support/Watchtower/deepseek-api-key.txt`
(Settings › AI and MCP › **Open File**). Without a key, no AI button is shown.

</details>

<details>
<summary><b>Where are the files?</b></summary>

| Place | Contents |
|---|---|
| `~/Library/Application Support/Watchtower/` | Settings, rules, usage history, AI key, MCP socket |
| `~/Downloads/Watchtower Captures/` | Packet captures (.pcap, open with Wireshark) |
| `~/Movies/Watchtower Replay/` | Replay Buffer clips |
| `/Library/PrivilegedHelperTools/` | The helper and the DPI service |
| `/Library/Logs/Watchtower/` | Service logs |
| `/etc/hosts` (marked section) | Blocked domains |

Removing the helper with **Settings › Helper Service › Remove…** also clears every firewall rule and domain block.

</details>

---

<div align="center">
<br>
<sub>Watchtower · A control tower for your Mac · <a href="LICENSE">MIT</a></sub>
</div>
