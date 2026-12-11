# Watchtower — notes for Claude sessions

Watchtower is a native macOS (26+) SwiftUI app: system "control tower" for network, performance, storage,
devices and security, with an optional root helper, DeepSeek AI and an MCP bridge. All UI text is Turkish.
The owner is non‑technical and writes in Turkish; answer in Turkish.

## Build & release (no Xcode — Command Line Tools only)
- Always build with `swift build --build-system native` (the default build system fails on this machine).
- `scripts/build.sh [debug|release]` → assembles and signs `dist/Watchtower.app` (app, helper, MCP bridge).
- `scripts/release.sh "<notes>"` → bumps build number (VERSION file = marketing version), builds release,
  zips to `dist/updates/Watchtower-<ver>-<build>.zip`, writes `dist/updates/appcast.json`.
  The running app watches that feed file and shows the update banner instantly ("Güncelle ve Yeniden Başlat").
  **When the user asks for a change/update: edit code → run `scripts/release.sh "Türkçe değişiklik notu"`.**
  For the very first install use `scripts/install.sh` (copies to /Applications and launches).
- Signing identity: "Watchtower Local Code Signing" in `~/.watchtower-signing/watchtower-signing.keychain-db`
  (password in `~/.watchtower-signing/keychain.pass`; created by `scripts/setup-signing.sh`). The stable leaf
  certificate keeps TCC permissions across updates and lets the helper / agent socket authenticate clients.

## Privileged helper notes
- `WatchtowerHelper --version` prints the protocol version (`WT.helperVersion`); the app refuses to install a helper
  that reports less and shows an older installed one as "outdated" (Settings › Reinstall, admin prompt). Bump
  `WT.helperVersion` whenever the helper protocol changes.
- Security model: the signing key sits in the user's home, so anything running as the user could sign with it. The
  helper therefore must never offer arbitrary root code execution or arbitrary root writes/deletes: no password-free
  self-update (removed on purpose), root deletion only for leftover locations with a symlink-safe check
  (`DeletionCheck`), critical system processes are never signalled or slowed (`CriticalProcesses`), and clients must be
  the app itself (identifier `io.watchtower.app` + leaf cert). Root scripts go to osascript inline (base64), never via
  a file; the install script re-verifies the copied helper with `codesign -R` as root. Keep it that way.
- `WatchtowerHelper --selftest` (no root) checks the packet parsers, the kernel BPF program and pf rule syntax
  (`pfctl -n`); `--socket <path>` runs an unprivileged test server for protocol checks.
- libpcap cannot compile filter expressions for the pktap link type, so the kernel filter is hand-assembled in
  `BPF.swift`. `pcap_set_pktap_hdr_v` is not exported on arm64 — do not call it.
- Per-app block/limit = pf rules on each socket's local port, refreshed every second in anchor `com.apple/250.Watchtower`
  (loopback untouched); limits use dummynet pipes 61001+. Domain blocks live in a marked /etc/hosts section.
- Root daemons are subject to TCC: the helper never writes into user folders; e.g. captures go to its own folder and
  the app copies them.

## DPI Bypass service notes
- `Sources/WatchtowerDPI` is a second, independent root launchd daemon `io.watchtower.dpi` (binary
  `/Library/PrivilegedHelperTools/io.watchtower.dpi`, plist `/Library/LaunchDaemons/io.watchtower.dpi.plist`, settings
  `/Library/Application Support/Watchtower DPI`, log `/Library/Logs/Watchtower/dpi.log`, socket
  `/var/run/io.watchtower.dpi/control.sock`). It works without the app and starts at boot. The app (`Engine/DPIClient`,
  `UI/DPI/DPIView`) only shows its status, changes settings, installs/updates it (admin prompt, same osascript + `codesign -R`
  route as the helper), disables it (marker file + `launchctl disable`) or removes it. Shared types: `WatchtowerKit/DPIShared`.
- Raise `DPI.serviceBuild` whenever the service code changes (the app then offers "Güncelle"); raise `DPI.version` only for
  an incompatible control-protocol change (the app then calls the service outdated).
- pf anchor `com.apple/251.WatchtowerDPI` (after the helper's 250) sends users' (uid > 0) TCP 80/443, and DNS when secure DNS
  is on, through `route-to lo0` + `rdr` to the local relay (127.0.0.1:18443) / DNS forwarder (:18053). The service runs as
  root, so its own upstream sockets are never redirected (no loops). Original destination: DIOCNATLOOK, fallback the libproc
  socket table. pf cannot match apps: the per-app scope is decided in the relay (other apps are relayed untouched).
- Desync: TLS/HTTP split, TLS record split, disorder (first segment with TTL 1), fake ClientHello via a raw socket (sequence
  numbers from private TCP_INFO offsets, checked by `--selftest`). The fake must carry the right sequence number
  (`fakeBadSeq` off; Türk Telekom ignores a stale one) and a TTL that passes the censor but not the server: auto TTL
  (`HopWatch`) traceroutes on each network change to the operator's first public router (+1; TT: hop 4 → TTL 5) and
  caps it per connection by the server distance read from its SYN-ACK (libpcap, SYN-ACK-only filter). The SYN-ACK
  alone is not enough: Meta and others start from odd TTLs and look far away (fake reached them and broke 7/70 sites).
  Measured 2026-12: fake TTL 5 passed TT's filter on first try and broke 1/70 sites (turktelekom.com.tr, rescued by fallback).
  `fakeEverySite` (default on): every other site's first try is TCP split + this measured fake (`lightFake`), so a
  blocked site opens before the censor resets anything; sent only with a measured edge, over IPv4, outside tunnels.
  Next tries: the light split, then no tricks (www.turktelekom.com.tr resets everything but an untouched hello for a
  minute after seeing a fake), then the strong ones.   OOB (urgent byte) was measured too: as good as the record split against TT, but breaks the same bank/government sites.
- Türk Telekom (measured 2026-12): DNS for blocked names is cut on UDP/TCP 53 to public resolvers (DoH works); the SNI
  filter reassembles TCP segments, even out of order, but not a ClientHello split into two TLS records. After one reset
  for a site it inspects that site strictly (every address, every technique) for a minute or more: whatever is sent
  first must already work. Many bank, government and operator sites (Ziraat, İş Bankası, e-Devlet, Turkcell, PTT…)
  reset a ClientHello split into records, and Microsoft's sign-in (login.live.com) never answers one.
- So the strong techniques (TLS record split, disorder, configured fake) go only to sites the user lists by hand
  (`strongHosts`); every other site gets the TCP split plus the measured fake (`fakeEverySite`, see below). There is no
  built-in list (no ISP- or country-specific data) and nothing is learned into a list: builds 2–4 marked a site blocked
  after a reset of the light try, which also caught ordinary servers (bilge.gov.tr, turktelekom.com.tr); build 5 deletes
  that `learned.json`. `strongForAll` exists but is not recommended. "Standart" includes `tlsRecordSplit` (settings
  revision 2). An older service (build < 2) has no site lists: the app locks the technique settings until it is updated.
- Auto fallback (`autoFallback`): when the server side dies before its first byte (RST, EOF, write error, TLS alert, 4 s
  of TLS silence) the relay connects again with the next technique (`RelayPolicy.strategies`) while the app's connection
  waits; a technique that needed this is remembered per host for 1 h, a host where all failed gets no retries for 10 min
  (both cleared when settings change). It cannot beat Türk Telekom's strict phase, but rescues servers that refuse a
  technique and helps on networks without such a phase.
- Safety: the rules only catch SYNs, so switching never breaks running connections; a clean exit flushes them. After each
  activation or method change a child (`--probe`, uid nobody) checks the path and is compared with a direct root connection;
  a dead redirect, unknown destinations or a crash loop (≥5 unclean starts in 120 s) → safe mode (rules flushed). DoH
  failures fall back to the network's own DNS server.
- Relayed connections keep their pf state, so the helper's per-app block rules would not cut them: the service reads the
  helper anchor every 2 s and resets relayed connections of newly blocked ports. Helper download limits have lo0 variants.
- Accounting: the relay process (`ident.path == DPI.installPath`) is a carrier like a VPN tunnel (category `dpiRelay`, left
  out of internet totals); an app's lo0 flow with a public remote is redirected internet traffic (`FlowInfo.viaDPI`).
- Without root: `WatchtowerDPI --selftest`, `--test-proxy PORT [--notlsrec --nosplit --disorder --fake --fakettl N --fakebadseq
  --hosttricks --noauto --strongall --strong HOST]` (the fake needs root) (curl `--connect-to ::127.0.0.1:PORT`), `--test-dns PORT` (dig `@127.0.0.1 -p
  PORT`). In zsh pass flags as separate words (`${=flags}`; test mode refuses an unsplit "--a --b"). Never try a blocked
  site directly before a relayed try: the reset puts Türk Telekom into its strict phase (wait a minute or more).

## Network accounting notes
- nettop can print several sockets of one process under the same key (one mDNS listener per interface:
  `udp6 *:5353<->*:*`). `NetworkEngine` sums such rows per sample; comparing them row by row produced phantom traffic
  (15 MB/s, hundreds of GB per day). nettop's per-process counters are the upper bound for what its flows may account.
- Internet totals (today, history, data-limit rules, the overview "İnternet" figures, live header rates) leave out the
  `vpnTunnel` carrier (would count every byte twice) and the `local` category (`UsageStore.internetOnly`): Continuity
  Camera alone moved 8.5 GB a day over link-local addresses. Local bytes are kept apart (`todayLocal`, `localInRate`).
  A socket with no fixed peer (`*` remote, e.g. WebRTC) is not "local" unless it sits on a discovery port, and a
  private address reached through the VPN interface is a remote network.
- Run nettop with a never-written pipe as stdin (stdin `/dev/null` makes it spin at ~130% CPU). It dies with the app
  (SIGPIPE on its stdout), so a crash does not leave it behind.
- Small live charts use `Sparkline` (plain `Shape`s). Swift Charts builds views per data point; use it only for the
  big, axis-bearing charts.
- UI cost: monitors publish through `UIBeat` (one window update per second, not one per monitor). Assign observed
  properties only when the value changed (an equal write still redraws its readers), and don't animate values that
  change every second (a width/trim animation redraws the window every frame).

## Layout
- `Sources/WatchtowerKit` — shared by app + helper + bridge: JSONValue, LineSocket (newline JSON over unix
  sockets), Nettop parser/runner, HelperProtocol (commands/events, NetPolicy), CodeSign, ProcCounters, Fmt.
- `Sources/WatchtowerHelper` — root launchd daemon `io.watchtower.helper` (pf anchor `com.apple/250.Watchtower`,
  dummynet pipes, /etc/hosts block markers, pktap capture with DNS/SNI/HTTP host sniffing, fs_usage, procStats).
  Socket `/var/run/io.watchtower.helper/helper.sock`; clients must be signed with our leaf cert.
- `Sources/WatchtowerDPI` — `io.watchtower.dpi` DPI bypass daemon (relay, desync, DoH forwarder, pf), bundled at
  `Contents/Helpers/WatchtowerDPI` and installed from the app's "DPI Bypass" tab.
- `Sources/WatchtowerMCP` — `watchtower-mcp` stdio⇄unix-socket bridge to the app's agent socket
  (`~/Library/Application Support/Watchtower/agent.sock`). Bundled at `Contents/Helpers/watchtower-mcp`.
- `Sources/Watchtower` — the app:
  - `Engine/` system/process sampling, helper client, AppCore (ActivityLog, RulesStore, InsightEngine, permissions)
  - `Network/` nettop engine, traffic classifier (category per hostname), usage DB (SQLite), diagnostics
  - `Storage/` getattrlistbulk scanner → FileTree (struct of arrays), SmartCleaner, AppInventory, FileDetails
  - `Security/`, `Devices/` engines; `AI/` DeepSeek; `Agent/` tool registry + MCP server + approvals; `Update/`
  - `UI/` SwiftUI screens, `App/` entry point + AppModel (single @MainActor @Observable store)

## Rules that must hold
- AI (DeepSeek or MCP) never acts by itself: every action tool goes through an in‑app approval card.
- AI only ever receives metadata (names, paths with home → `~`, sizes, dates) — never file contents.
- If `deepseek-api-key.txt` (in the data folder) has no key, no AI UI is shown anywhere.
- Deleting defaults to moving to Trash; permanent deletion needs an extra confirmation.
- Swift 5 language mode; `@MainActor @Observable` models; heavy work on background queues.
- **Never write `@State` in views — use `@ViewState`** (typealias in UI/Components). The macOS 27 SDK makes `@State` a
  macro whose plugin (SwiftUIMacros) exists only in Xcode; with Command Line Tools it fails to compile.
- Views read the store as `private var app: AppModel { AppModel.shared }` — never `@Environment(AppModel.self)` and no
  `.environment(app)`: on macOS 27 the environment lookup failed inside dynamic lists ("No Observable object" crash).
- An `Int` interpolated into `Text("…")` is localized with a thousands dot ("5.000", "PID 1.164"): wrap ports, PIDs,
  build numbers and pixel sizes in `String(...)`.
- Never read files in a loop with `FileHandle.readData` on a background task: the chunks are autoreleased and never
  freed (the duplicate finder reached 14 GB and filled the disk with swap). Use `FileHash` (POSIX read, one buffer).
- Per-process GPU time: the AGXDeviceUserClient entries are not registered services, so IOServiceGetMatching finds
  none; walk the children of each IOAccelerator (`SystemSampler.gpuTimeByPid`).
