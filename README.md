<div align="center">

<img src="Resources/AppIcon-1024.png" width="128" alt="Lighthouse icon">

# Lighthouse

### Keeps watch over your Mac, and warns you before trouble.

Network, performance, storage, devices and security, all in **one window**, in plain words.<br>
It shows what is going on and why, and lets you act on it in one click.

[![Latest release](https://img.shields.io/github/v/release/8ur4k/Lighthouse?label=release&color=2ec4b6&style=for-the-badge)](https://github.com/8ur4k/Lighthouse/releases/latest)
[![Download](https://img.shields.io/badge/%E2%AC%87%EF%B8%8E%20Download-macOS%2026%2B-111?style=for-the-badge&logo=apple)](https://github.com/8ur4k/Lighthouse/releases/latest)
[![License](https://img.shields.io/badge/license-MIT-555?style=for-the-badge)](LICENSE)

<br>

<img src="docs/media/hero.gif?v=2" width="880" alt="Lighthouse's launch animation, then one short scene per feature">

<sub>Every picture on this page shows made-up demo data (<code>Lighthouse --demo</code>), never a real Mac. <a href="docs/media/tour.mp4?v=2">Watch the tour in full quality</a>.</sub>

</div>

---

## At a glance

| | | |
|:---:|:---:|:---:|
| 🌐 **Network**<br><sub>Which app, where, how much. Even behind a VPN.</sub> | ⚡ **Performance**<br><sub>CPU, memory, GPU, energy per app.</sub> | 💽 **Storage**<br><sub>Ring map, safe cleanup, duplicates.</sub> |
| 📡 **Devices**<br><sub>Batteries, Bluetooth radar, AirTag alert.</sub> | 🎚️ **Sound Mixer**<br><sub>A volume for every app, up to 300%.</sub> | 🛡️ **Security**<br><sub>Startup items, extensions, permissions.</sub> |
| 🕵️ **Install Detective**<br><sub>What did an installer really do? Undo it.</sub> | 🧪 **Analysis Lab**<br><sub>Try a suspicious file in a throwaway Mac.</sub> | 🌍 **DPI Bypass**<br><sub>Open blocked sites without a VPN.</sub> |
| 🔴 **Replay Buffer**<br><sub>The last minutes of your screen, private apps pixelated.</sub> | 🩺 **Self Control**<br><sub>What Lighthouse itself costs, feature by feature.</sub> | 🤖 **Assistant & Claude**<br><sub>Ask in plain words; nothing happens without your OK.</sub> |
| 🖱️ **Mouse Wheel**<br><sub>One notch, one step: no lost items in games.</sub> | 🌡️ **Temperatures & Fans**<br><sub>A heat map of your Mac, and its fans in your hand.</sub> | |

> **Your data stays on your Mac.** Lighthouse has no account and no server. If you turn on the optional AI, only
> **names and numbers** are shared, never file contents. The AI can't do anything on its own: every action asks for
> **your approval** inside Lighthouse.

The interface is in **English** and **Turkish** (Settings › General › Language).

> **2.0: Lighthouse is modular.** Out of the box it is Overview, Self Control and the Assistant; every feature below is a
> **module** you add from the Modules screen (and remove again without leftovers). See [Modules](#-modules-only-what-you-need).

> Since 1.6.9 Lighthouse uses its own identifiers everywhere (before, it kept those of its old name, Watchtower). A copy
> older than 1.6.9 can't update itself to it: remove it (**Settings › General › Uninstall**) and install the new version.
> The new copy also removes what an old one left behind.

---

## Overview: your Mac's health on one screen

<img src="docs/media/overview.png?v=2" alt="Overview screen with a health score, live gauges and smart findings">

A health score, live gauges and **what needs your attention right now**. When Lighthouse notices something (an app
wearing out the CPU, the disk filling up, the microphone left on), it tells you itself.

---

## 🌐 Network: who is eating the internet?

<table>
<tr>
<td width="50%"><img src="docs/media/network-live.gif?v=2" alt="Live per-app network usage"></td>
<td width="50%"><img src="docs/media/network-connections.png?v=2" alt="Every connection with its destination and purpose"></td>
</tr>
<tr>
<td><b>Which app downloads how much</b>, live, second by second. With a VPN on, the real destinations still show.</td>
<td><b>Why the traffic happens:</b> every connection is labelled (updates, sync, video, ads…). <b>Cut an app's internet</b> or <b>limit its speed</b> in one click, for the whole app or for one destination.</td>
</tr>
</table>

**Live packet inspector.** Watch an app's packets: DNS, TLS server names, QUIC and plain HTTP are made readable. Save a
30-second `.pcap` for Wireshark. Encrypted content stays encrypted; Lighthouse never claims otherwise.

<img src="docs/media/network-history.png?v=2" alt="Daily network usage history per app">

---

## ⚡ Performance

<img src="docs/media/performance.png?v=2" alt="Per-app CPU, memory, GPU, energy, disk and network">

CPU, memory, **GPU**, disk and energy, app by app. Quit, pause, change priority or move an app to the efficiency cores
from here. Critical system processes are never stopped.

---

## 💽 Storage: map your disk

<table>
<tr>
<td width="50%"><img src="docs/media/storage-map.png?v=2" alt="Ring map of the disk"></td>
<td width="50%"><img src="docs/media/storage-cleanup.png?v=2" alt="Smart cleanup groups with risk levels"></td>
</tr>
<tr>
<td><b>Ring map.</b> The whole disk is scanned in seconds. Click a ring to step into a folder. Every file shows a preview, its dates, where it was downloaded from and which app made it.</td>
<td><b>Smart Cleanup.</b> Caches, leftovers of removed apps, old logs: colours show what is <b>safe</b> to delete. Deleted items go to the <b>Trash</b> first.</td>
</tr>
</table>

Also: large files, duplicates, removing apps together with their leftovers, and live disk activity (which app is
writing what right now).

---

## 📡 Devices: what's around you?

<table>
<tr>
<td width="50%"><img src="docs/media/devices-radar.png?v=2" alt="Bluetooth radar with nearby devices and a tracker warning"></td>
<td width="50%"><img src="docs/media/devices-bluetooth.png?v=2" alt="Bluetooth devices with battery levels"></td>
</tr>
</table>

The **Bluetooth radar** shows nearby phones, headphones, watches and **trackers (AirTag and others)** with their distance,
and warns you when one has stayed near you for a long time. Also: battery levels (each earbud and the case), USB and
disks, audio devices, who is using the camera and microphone right now, and displays.

---

## 🎚️ Sound Mixer: a volume for every app

<table>
<tr>
<td width="50%"><img src="docs/media/sound-live.gif?v=2" alt="Per-app volume sliders with live levels"></td>
<td width="50%"><img src="docs/media/sound-mixer.png?v=2" alt="Sound Mixer with outputs and microphone priority"></td>
</tr>
</table>

**Lower, mute or boost up to 300%** each app's sound, or send it to another output. A menu bar panel styled like Control
Center is included. **Microphone priority:** put your microphones in order; when one is plugged in or removed, the Mac
switches to the right one by itself.

---

## 🛡️ Security

<table>
<tr>
<td width="50%"><img src="docs/media/security.png?v=2" alt="Security score and macOS protections"></td>
<td width="50%"><img src="docs/media/security-startup.png?v=2" alt="Startup items with risk notes"></td>
</tr>
<tr>
<td>A <b>security score</b> and the state of macOS protections: SIP, Gatekeeper, FileVault, firewall, XProtect…</td>
<td><b>Everything that runs at startup</b>, with a risk note. Unsigned, hidden or orphaned items are flagged and can be turned off in one click, <b>reversibly</b>.</td>
</tr>
</table>

Browser and system extensions, privacy permissions (camera, microphone, screen recording…), open ports, VPN leaks and
suspicious processes.

---

## 🕵️ Install Detective: what did an installation really do?

<img src="docs/media/install-detective.png?v=2" alt="An Install Detective report with an AI review">

When you open a `.dmg` or install a `.pkg`, Lighthouse starts recording by itself. Afterwards you get a report: **what was
added, changed and deleted**, which program did each change (Endpoint Security), which servers it talked to, and what
needs attention (privileged helpers, background items). An optional **AI review** explains it. **Remove Without
Leftovers** undoes it all and puts back what the installer deleted or replaced; nothing that existed before is touched.
For a week after, Lighthouse keeps following the app and adds what it changes later.

---

## 🧪 Analysis Lab: try it somewhere else first

<img src="docs/media/analysis-lab.png?v=2" alt="An Analysis Lab report: the file added a hidden login item and uploaded a document">

Not sure about a download? Open it in a **throwaway virtual Mac** that lives on a network of its own. Lighthouse watches
what it installs, which servers it contacts (HTTPS included) and what it does when the clock is moved forward, then
throws the virtual Mac away. Your own Mac never runs the file.

---

## 🌍 DPI Bypass: open internet without a VPN

<img src="docs/media/dpi-bypass.png?v=2" alt="DPI Bypass status with relayed connections and secure DNS">

Some internet providers block sites by reading the first packet of a connection (the TLS ClientHello). DPI Bypass splits
that packet so the provider can't read it, and sends a measured decoy first. Your traffic **goes to no server**: it is not
a VPN and doesn't slow you down. Secure DNS (DoH) is included. It runs as a service of its own, starts with the Mac, and
switches itself to safe mode if anything goes wrong.

---

## 🔴 Replay Buffer: never miss the moment

<table>
<tr>
<td width="50%"><img src="docs/media/replay-buffer.png?v=2" alt="Replay Buffer clips and recording status"></td>
<td width="50%"><img src="docs/media/replay-censor.png?v=2" alt="A saved clip played inside Lighthouse: the censored WhatsApp window is pixelated"></td>
</tr>
</table>

<img src="docs/media/replay-censor.gif?v=2" alt="A made-up clip: WhatsApp opens over a chat app and is dragged around; it is pixelated from its first frame and wherever it moves">

<sub>Made-up windows drawn for this page, not real apps or messages.</sub>

The **last minutes** of your screen (and sound) are always kept ready. Press **⌘0** (you can change it) and that moment
is saved, like "save the last 15 minutes" on a game console.<br>
**Privacy:** the apps you choose show up **blurred, pixelated or black** in every clip (windows in front of them stay
sharp), or are left out entirely, and their sound stays out too. Cut, split sounds and add effects in the built-in editor.

---

## 🩺 Self Control: what does Lighthouse itself cost?

<img src="docs/media/self-control.png?v=2" alt="Self Control: Lighthouse's own CPU, memory, GPU, disk and energy, split by feature">

A monitoring app shouldn't be what slows your Mac down. Self Control measures Lighthouse's own processes and splits the
cost by feature. Switch everything (or one feature) to **LITE**, **ECO**, **NORMAL**, **ULTRA** or **MONSTER**.

---

## 🧩 Modules: only what you need

Every feature is a module. Add the ones you want from the **Modules** screen (the puzzle button, or ⇧⌘M): it lists them
by category (Security, Network, Tools, Other), says what each one may use, and asks for a permission only when you add
the module that needs it. In the sidebar, arrange them like channel categories: drag modules and categories, rename,
fold or delete a category with a right click.

**Removing leaves nothing behind.** A module's services, settings, caches and logs go with it. If it recorded or saved
something (clips, reports, traffic history…), Lighthouse lists it and lets you keep what you want; a module that saved
nothing is simply removed. **Installed › Remove All Modules** does the same for every module at once.

**Make your own.** A module is a small folder (`module.json` + JavaScript), drawn with Lighthouse's own controls and
allowed only what it declares; it can have a Swift part built on your Mac. Start from a template, or let Claude build
it in the **Studio** over the MCP connection while you watch. Each module has a **trust card** with what Lighthouse
itself counted (data sent and where, blocked addresses, CPU, memory) and can get an AI review of its own code.

**Community library.** Modules shared in [lighthouse-modules](https://github.com/8ur4k/lighthouse-modules) appear in
Discover. Packages are checksummed, the publisher is the GitHub account that sent the module (only that account can
change it), and every module is reviewed before it is merged.

---

## 🤖 Assistant and Claude connection

<img src="docs/media/assistant.png?v=2" alt="Assistant answering why the internet is slow">

Ask **"What is slowing down my internet?"** or **"What are the biggest things I can safely delete?"**. The assistant
looks at Lighthouse's data and answers; if it needs to act (quit an app, block, delete) it first shows an **approval card**.

Lighthouse also includes an **MCP server**: Claude (desktop or Claude Code) can use Lighthouse as a tool. Every action
Claude takes still waits for your approval inside Lighthouse.

---

## ⬇️ Install

1. **[Download the latest release](https://github.com/8ur4k/Lighthouse/releases/latest)** (`Lighthouse-….zip`).
2. Unzip it and drag **Lighthouse.app** into your **Applications** folder.
3. On first launch macOS may say *"the developer cannot be verified"*: Lighthouse is not notarized by Apple (that is a
   paid service). Press **Open Anyway** at the bottom of **System Settings › Privacy & Security**. Or in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Lighthouse.app
   ```

4. The welcome screen walks you through the permissions it needs, one by one, with what each is for.

Lighthouse keeps itself up to date: new versions show up as a banner inside the app (**Update and Restart**).

**Requires:** macOS 26 (Tahoe) or later. The Analysis Lab needs Apple Silicon.

<details>
<summary><b>What is each permission for?</b></summary>

Asked during setup:

| Permission | What it's for |
|---|---|
| **Full Disk Access** | Mapping the whole disk, reading privacy permissions and security settings, other apps' leftovers |
| **Helper service (administrator)** | Internet blocking and speed limits, traffic behind a VPN, live disk activity, Install Detective. Asks for your Mac password once while installing. |
| **Notifications** | Telling you when the disk fills up, a new app goes online or something suspicious happens |
| **Bluetooth** | Device batteries, the nearby-device radar and the tracker alert |

Asked only when you turn the feature on:

| Permission | What it's for |
|---|---|
| **System audio recording** | Sound Mixer (to set each app's volume separately) |
| **Accessibility** | Mouse Wheel (to change scrolling; it receives wheel movements only) |
| **Screen recording, microphone** | Replay Buffer |

Lighthouse doesn't ask for your location.
You can come back to the setup screen from **Help › Permissions & Setup…**.
</details>

---

## 🔒 Principles

- **Local.** No account, no server, no tracking.
- **Trash first.** Deleting moves things to the Trash by default; permanent deletion asks again.
  Critical places such as `/System`, `/usr` or your home folder itself can't be deleted in any way.
- **The AI only looks.** It only ever gets names, sizes and dates; never file contents or packet contents.
  Every action happens with your approval. Without a key, no AI button shows anywhere.
- **Reversible.** Disabled startup items, rules, blocks, installations: each can be undone.

---

## 🛠️ Technical details

Lighthouse is a native **SwiftUI** app built with the Command Line Tools (no Xcode, no external dependencies). Work that
needs privileges is split into separate, narrowly scoped services:

```mermaid
flowchart LR
    subgraph User["User session"]
        APP["Lighthouse.app<br/>SwiftUI · @Observable"]
        REPLAY["Lighthouse Replay<br/>launchd agent · ScreenCaptureKit"]
        LAB["Lighthouse Lab<br/>Virtualization.framework"]
        MCP["lighthouse-mcp<br/>stdio ⇄ unix socket bridge"]
        CLAUDE["Claude / MCP client"]
    end
    subgraph Root["root (launchd daemons)"]
        HELPER["Lighthouse Helper<br/>pf · dummynet · pktap · Endpoint Security"]
        DPI["Lighthouse DPI<br/>relay · desync · DoH"]
    end
    CLAUDE --> MCP -- "agent.sock (approval card)" --> APP
    APP -- "helper.sock<br/>signature-checked" --> HELPER
    APP -- "control.sock" --> DPI
    APP -- "control.sock" --> REPLAY
    APP -- "runs / reads reports" --> LAB
    HELPER -. "pf anchor 250" .-> NET(("Network"))
    DPI -. "pf anchor 251 · route-to lo0" .-> NET
```

<details>
<summary><b>Components</b></summary>

| Component | What it does |
|---|---|
| `Sources/Lighthouse` | The app. Per-app traffic from `nettop`; process, GPU and energy measurements from `libproc`/IOKit; a disk scanner on `getattrlistbulk` (struct-of-arrays file tree); a CoreBluetooth radar; the sound mixer on Core Audio process taps; SQLite usage history; the DeepSeek assistant. |
| `Sources/LighthouseHelper` | The root helper. Per-app blocks and limits: **pf** rules on each socket's local port and **dummynet** pipes; a marked section in `/etc/hosts`; packet capture through **pktap** with a hand-assembled kernel BPF filter; `eslogger` (Endpoint Security) and focused `fs_usage` for Install Detective. |
| `Sources/LighthouseDPI` | An independent root DPI bypass service: users' 80/443 traffic goes to a local relay through pf `rdr`; TCP/TLS record splitting, out-of-order sending, a decoy ClientHello with a TTL measured per network (raw socket), automatic fallback methods, DoH. Each activation checks the path as user `nobody`; on trouble it goes to safe mode. |
| `Sources/LighthouseReplay` | A user agent. Three ScreenCaptureKit streams (picture, censor overlay, sound), a buffer of 4-second mp4 pieces, joining without re-encoding, real-time noise reduction (vDSP), a video editor in its own process. |
| `Sources/LighthouseLab` | The Analysis Lab: a macOS virtual machine with its own userspace network (a fake home router, DHCP/DNS/NTP, HTTPS read with the lab's certificate). |
| `Sources/LighthouseMCP` | A stdio ⇄ unix socket bridge for MCP clients such as Claude. |
| `Sources/LighthouseKit` | Shared code: JSON values, a line-based socket protocol, the nettop parser, the helper protocol, signature checks. |
| `Sources/Lighthouse/Demo` | Made-up data for every screen (`Lighthouse --demo`); `scripts/make-media.sh` renders this page's pictures and the tour from it. |

</details>

<details>
<summary><b>Security model</b></summary>

- The helper only accepts commands from Lighthouse itself (its bundle identifier) **signed with the same certificate**.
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
git clone https://github.com/8ur4k/Lighthouse.git && cd Lighthouse
scripts/setup-signing.sh      # once: creates a local signing certificate
scripts/install.sh            # builds, signs, installs to /Applications and opens it
```

- Build: `swift build --build-system native` (the default build system doesn't work on this setup).
- `scripts/build.sh [release|debug]` → `dist/Lighthouse.app` (app, helper, DPI service, Replay, Lab, MCP bridge).
- `scripts/test-update.sh "note" "Turkish note"` → builds a **test build** and offers it only to the Lighthouse installed
  on your Mac: the sidebar shows *Test build ready* within a second or two, one click installs it. Nothing is published.
- `scripts/release.sh "notes" "Turkish notes"` → builds the version and publishes it as a **GitHub Release**; every copy
  offers it within about ten minutes. (Publishing needs push rights to the repo and `gh auth login`.)
- Self-tests (no root needed): `LighthouseHelper --selftest`, `LighthouseDPI --selftest`, `LighthouseReplay --selftest`,
  `Lighthouse --packet-selftest`, `--install-selftest`, `--lab-selftest`, `--self-selftest`.
- README media: `scripts/make-media.sh` (demo mode only; needs ffmpeg, Pillow and the screen recording permission).
- Translations: English is in the code; Turkish lives in `Resources/Localization/tr.lproj`. `scripts/l10n-check.sh`
  lists texts that have no Turkish line yet.
- Detailed architecture notes: [`CLAUDE.md`](CLAUDE.md).

</details>

<details>
<summary><b>Connecting Claude (MCP)</b></summary>

**Allow MCP connections** under **Settings › AI and MCP** is on by default. For Claude Code:

```bash
claude mcp add --scope user lighthouse -- "/Applications/Lighthouse.app/Contents/Helpers/lighthouse-mcp"
```

For the Claude desktop app, use the **Add to Claude Desktop…** button in Settings.
Read tools (system overview, connections, storage, security…) need no approval; action tools (quit, block, move to
Trash…) ask for approval inside Lighthouse every time.

**DeepSeek assistant:** paste your API key into `~/Library/Application Support/Lighthouse/deepseek-api-key.txt`
(Settings › AI and MCP › **Open File**). Without a key, no AI button is shown.

</details>

<details>
<summary><b>Where are the files?</b></summary>

| Place | Contents |
|---|---|
| `~/Library/Application Support/Lighthouse/` | Settings, rules, usage history, reports, AI key, MCP socket, Analysis Lab |
| `~/Downloads/Lighthouse Captures/` | Packet captures (.pcap, open with Wireshark) |
| `~/Movies/Lighthouse Replay/` | Replay Buffer clips |
| `/Library/PrivilegedHelperTools/` | The helper and the DPI service |
| `/Library/Logs/Lighthouse/` | Service logs |
| `/etc/hosts` (marked section) | Blocked domains |

Removing the helper in **Settings › Services** (or removing the last module that needs it) also clears every firewall rule and domain block.

</details>

---

<div align="center">
<br>
<sub>Lighthouse · Keeps watch over your Mac · <a href="LICENSE">MIT</a></sub>
</div>
