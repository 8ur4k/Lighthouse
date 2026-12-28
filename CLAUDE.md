# Lighthouse — notes for Claude sessions

Lighthouse is a native macOS (26+) SwiftUI app: system "control tower" for network, performance, storage,
devices and security, with an optional root helper, DeepSeek AI and an MCP bridge. The interface is English (default) and
Turkish (Settings › General › Language). Everything in the repo (code, comments, README, media) is English.
The owner is non‑technical and writes in Turkish; answer in Turkish.

## The name (Watchtower → Lighthouse)
- The app was called Watchtower up to 1.6.6; 1.6.7–1.6.8 renamed what the user sees but kept the `io.watchtower.*`
  identifiers. **1.6.9 dropped every old identifier** (owner's wish, 2026-12-19): bundle IDs / labels / sockets /
  notifications `io.lighthouse.*`, root folders `/Library/Application Support/Lighthouse Helper|DPI`, `/Library/Logs/Lighthouse`,
  Replay's `~/Library/Application Support/Lighthouse Replay`, pf anchors `250.Lighthouse` / `251.LighthouseDPI`, hosts markers,
  signing identity "Lighthouse Local Code Signing" in `~/.lighthouse-signing` (new certificate, new leaf).
- Consequence: a copy ≤ 1.6.8 cannot update to ≥ 1.6.9 (its updater refuses another bundle ID / leaf, "Bundle ID mismatch").
  Users uninstall it (Settings › General › Uninstall, 1.6.8) and install fresh; every permission is granted again.
- The old names live ONLY in `App/LegacyCleanup.swift` (never written, only removed): at a normal start (not demo / `--` runs)
  it takes over `~/Library/Application Support/Watchtower` and the old defaults domain (not `onboardingDone`), then cleans the
  user-side leftovers (old Replay agent, its folder, `~/Movies/Watchtower Replay` → `Lighthouse Replay` if absent, prefs,
  caches, TCC, old app copies → Trash, Claude Desktop entry for `watchtower-mcp`). `LegacyCleanup.rootScript` (guarded, every
  line `|| true`) stops the old helper/DPI and removes their pf anchors, pipes, hosts block, folders and TCC entries; it runs
  inside the helper and DPI install scripts and the full uninstall (no extra password prompt). Lab base images made before
  still hold the old recorder: `LabAnalysis` filters both names.
- README media: `scripts/make-media.sh` → stills, `tour.mp4`/`hero.gif` (`scripts/compose-tour.py`: launch animation, one
  zoomed scene per feature with a caption, a closing card; zoom regions measured on a 1595×936 demo window) and the
  Replay censor scene + `replay-censor.gif` from `scripts/make-censor-clip.py` (drawn chat app + WhatsApp-style window, both
  invented; `--demo-clip`, `--demo-show replay/play`). README image links carry `?v=N`: raise it when media change (browsers
  kept showing the old Watchtower pictures under the same names).

## Build & release (no Xcode — Command Line Tools only)
- Always build with `swift build --build-system native` (the default build system fails on this machine).
- `scripts/build.sh [debug|release]` → assembles and signs `dist/Lighthouse.app` (app, helper, MCP bridge).
- Two update channels, the app reads both and offers the higher build (`UpdateManager`):
  - **Test builds** (this Mac only): `scripts/test-update.sh "<English note>"` bumps BUILD_NUMBER (and, first time after a
    release, VERSION to the next patch), builds release, zips to `~/Library/Application Support/Lighthouse/Local Updates/`
    with an `appcast.json` marked `"test": true`. The app finds that folder at run time (no path or user name is baked
    in; it watches the folder) and shows "Test build ready: <build>" within seconds.
  - **Releases**: `scripts/release.sh "<notes>"` bumps the build (VERSION = marketing version; an unreleased VERSION is
    used as is), zips to `dist/updates/` (staging for GitHub only) and runs `scripts/github-release.sh`. Copies check
    GitHub every 10 min, on wake and on activation.
  - `scripts/write-feed.py` writes both feeds. Notes are bilingual: `notes` = English (also the GitHub release text),
    `localizedNotes.tr` = Turkish; the app shows `Release.shownNotes` (interface language, English fallback) everywhere
    (sidebar strip's "What's new?" popover, Settings banner + history, the after-update sheet, notifications). **Always
    pass the Turkish notes as the second argument** of `test-update.sh` / `release.sh`. Every entry in
    `dist/updates/appcast.json` (gitignored, history up to 40) carries both; keep them when editing the feed by hand.
    "See all changes on GitHub" opens `releases/tag/v<version>` (a test build: `commits/main`); `github-release.sh`
    adds a "Full changelog" compare link to the previous published release. Module updates show `Module.notes`
    (localized strings) and, after the strip installed them, a sheet (`ModuleUpdates.justUpdated`).
  **When the user asks for a change: edit code → build/check → commit locally → `scripts/test-update.sh "<English note>" "<Turkish note>"`
  so the user can try it from the "Test build ready" strip (no push, no release). Only when the user says "release"
  ("release et"): run `scripts/release.sh "<English notes for every change since the last release>" "<same in Turkish>"`, commit, push.**
  For the very first install use `scripts/install.sh` (builds, copies to /Applications and launches; publishes nothing).
- The repo is public on GitHub (github.com/8ur4k/Lighthouse). `release.sh` ends with `scripts/github-release.sh`: a GitHub
  Release `v<version>` with the zip and the feed's notes (needs `gh auth login` once; without it, only a warning). After a
  release: commit + push as usual; if the release was skipped, run `scripts/github-release.sh <version>` by hand.
- The GitHub feed is `github.com/8ur4k/Lighthouse/releases/latest/download/appcast.json` (uploaded by `github-release.sh`
  to the newest release); a zip is downloaded from its own tag `v<version>`. Until 1.6.2 the app had the developer's
  local feed path baked into Info.plist (`WTUpdateFeed`, with the user name); 1.6.3 removed it. Remote installs need the SHA-256 and our leaf signature.
  The first GitHub release must be ≥ 1.5.11 (older builds have no GitHub fallback).
- Self-update needs macOS "App Management" on copies downloaded from the internet (Gatekeeper-checked bundles are
  protected; our self-signed cert has no Team ID, so not even our own updater may replace the bundle). Found 2026-12-19: a
  friend's Mac logged `kTCCServiceSystemPolicyAppBundles`, the install script's `mv` failed and the old version silently
  restarted for several releases. Locally built copies are not protected, so this Mac never sees it. `SelfUpdateCheck`
  (AppCore) writes/removes a probe file in the bundle (EPERM = App Management; also detects App Translocation and no write
  access); the first-run guide lists "App Management (updates)" as required, `install()` checks before downloading and
  opens the Settings pane, and the install script writes `result` (ok / move / copy) that the next start reports.
- README media live in `docs/media` and come ONLY from demo mode: `scripts/make-media.sh` (needs `dist/Lighthouse.app`,
  ffmpeg, screen recording permission) runs `Lighthouse --demo` next to the installed copy and renders the stills, the
  captioned tour (`tour.mp4`), `hero.gif` (launch animation via `--intro-video` + tour) and the feature GIFs. Never capture
  the real app for the repo: 1.5.11's media showed the owner's apps, IPs and devices and had to be purged from history.
- Demo mode (`Sources/Lighthouse/Demo`, `WT.isDemo`): `AppModel.start` fills every model with invented data and starts no
  monitor, helper, service, agent or AI call; data folder is a throwaway temp folder; `IdentityCache` answers made-up
  pids; apps are built-in Apple apps (icons), addresses are documentation ranges (192.0.2/198.51.100/203.0.113, 2001:db8).
  Views that read the system directly need a demo guard (e.g. mixer `viewAppeared`, `bluetoothAuthorized`). Scripts drive
  it with `Lighthouse --demo-show "section/tab|caption"` and find the window with `--window-id <pid>`. A new screen or
  field shown in the README needs demo data here, never real data.
- Signing identity: "Lighthouse Local Code Signing" in `~/.lighthouse-signing/lighthouse-signing.keychain-db`
  (password in `~/.lighthouse-signing/keychain.pass`; created by `scripts/setup-signing.sh`). The stable leaf
  certificate keeps TCC permissions across updates and lets the helper / agent socket authenticate clients.

## Privileged helper notes
- `LighthouseHelper --version` prints the protocol version (`WT.helperVersion`); the app refuses to install a helper
  that reports less and shows an older installed one as "outdated" (Settings › Reinstall, admin prompt). Bump
  `WT.helperVersion` whenever the helper protocol changes.
- Security model: the signing key sits in the user's home, so anything running as the user could sign with it. The
  helper therefore must never offer arbitrary root code execution or arbitrary root writes/deletes: no password-free
  self-update (removed on purpose), root deletion only for leftover locations with a symlink-safe check
  (`DeletionCheck`), critical system processes are never signalled or slowed (`CriticalProcesses`), and clients must be
  the app itself (identifier `io.lighthouse.app` + leaf cert). Root scripts go to osascript inline (base64), never via
  a file; the install script re-verifies the copied helper with `codesign -R` as root. Keep it that way.
- `LighthouseHelper --selftest` (no root) checks the packet parsers, the kernel BPF program and pf rule syntax
  (`pfctl -n`); `--socket <path>` runs an unprivileged test server for protocol checks.
- libpcap cannot compile filter expressions for the pktap link type, so the kernel filter is hand-assembled in
  `BPF.swift`. `pcap_set_pktap_hdr_v` is not exported on arm64 — do not call it.
- Per-app block/limit = pf rules on each socket's local port, refreshed every second in anchor `com.apple/250.Lighthouse`
  (loopback untouched); limits use dummynet pipes 61001+. Domain blocks live in a marked /etc/hosts section.
- Helper protocol 5: `watchPackets` takes `pids` (every process of an app; `pid` kept for old apps) and each packet event
  carries a 10th element, base64 of the IP packet (headers + up to 1 KB payload). The app decodes it
  (`Network/PacketDecoder`: IP/TCP/UDP/ICMP, DNS, TLS handshake (SNI, ALPN, versions), QUIC long header, plain HTTP,
  readable strings, hex; `Lighthouse --packet-selftest`). Encrypted content stays encrypted — never claim otherwise.
  The AI only gets packet header metadata, never payload text. Switching the watched app clears the log; packets older
  than the switch are dropped client-side.
- Rules: `remoteAddrs` scopes a rule to IPs (with `hostSuffixes`, either matches; `isAppWide` = no scope). Per-connection
  rules in the Connections tab are app + target rules (`AppModel.setTargetRule`). A limit of 0 kbps blocks that
  direction (dummynet reads bw 0 as unlimited, so the helper renders block rules). The app never sends the policy to an
  outdated helper: an old one would read a target rule as an app-wide one.
- Dummynet rules must be `quick` (helper 6). Measured 2026-12-13 on macOS 27: a non-quick `dummynet` rule counts the
  packets (pfctl -vv) but the pipe never queues them (`dnctl pipe show`: 0 queues) and nothing slows down; the same rule
  with `quick` held 800 Kbit/s to ~90 KB/s, also with `on ! lo0` and with the anchor reloaded every second. Because
  the first match wins, target-scoped rules are rendered before app-wide ones.
- Root daemons are subject to TCC: the helper never writes into user folders; e.g. captures go to its own folder and
  the app copies them.

- `WT.helperBuild` (hello `build`, absent = 1): raise it when helper code changes without a protocol change. A lower build shows
  the same orange sidebar button as an outdated helper (the user wants every update visible, 2026-12-14), but the app keeps
  working with it; only a lower `helperVersion` is "outdated" (required: features wait for it). Root changes always need
  the password (no password-free self-update, see above), so bump the helper only when it really changed. The install script waits for `bootout` to finish and retries `bootstrap`: a busy
  old helper made the first install fail with "Input/output error" (2026-12-14).
- fs_usage shows a write's path only on the `open` (writes go through the descriptor; path-bearing WrData come from
  kernel_task): helper build 2 reports opens for writing as `open_w` / `open_c` (create).
- Install detective also runs app-side FSEvents (`Installs/InstallFSEvents`, no root, nothing lost) over the install places;
  fs_usage only adds who did it (paths it reported within ~6 s are not counted twice). Relevance: sensitive places,
  the recorded app anywhere, the installer anywhere, and in install places only: installer tools, anything new (not in
  the before listing, not com.apple.*), later changes to such new items. Shells/git in other folders are ignored.
- Helper 7: `fsUsage` takes an optional `focus` {exclude, drop, prefixes, cap} (install detective). Excluded process names
  come only from `FSWatcher.excludable`; focused paths are sent first with a higher cap. Without it, a recording lost the
  installer's writes: unfocused fs_usage gives thousands of kernel/Spotlight writes a second and only 400/s are sent.
  The reader keeps one bounded inbox (4 MB, older text dropped) and one drain at a time; `stop()` never waits for the
  parser. Helper 6 queued a parse per chunk: under a flood it fell minutes behind (600 MB, 90 % CPU) and a stop queued
  behind it, so fs_usage ran on after the app turned it off. `--selftest` floods it with a stand-in command.

## DPI Bypass service notes
- `Sources/LighthouseDPI` is a second, independent root launchd daemon `io.lighthouse.dpi` (binary
  `/Library/PrivilegedHelperTools/io.lighthouse.dpi`, plist `/Library/LaunchDaemons/io.lighthouse.dpi.plist`, settings
  `/Library/Application Support/Lighthouse DPI`, log `/Library/Logs/Lighthouse/dpi.log`, socket
  `/var/run/io.lighthouse.dpi/control.sock`). It works without the app and starts at boot. The app (`Engine/DPIClient`,
  `UI/DPI/DPIView`) only shows its status, changes settings, installs/updates it (admin prompt, same osascript + `codesign -R`
  route as the helper), disables it (marker file + `launchctl disable`) or removes it. Shared types: `LighthouseKit/DPIShared`.
- Raise `DPI.serviceBuild` whenever the service code changes (the app then offers "Update"); raise `DPI.version` only for
  an incompatible control-protocol change (the app then calls the service outdated).
- pf anchor `com.apple/251.LighthouseDPI` (after the helper's 250) sends users' (uid > 0) TCP 80/443, and DNS when secure DNS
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
  first must already work. Many bank, government and operator sites (Ziraat, Is Bankasi, e-Devlet, Turkcell, PTT…)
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
- Without root: `LighthouseDPI --selftest`, `--test-proxy PORT [--notlsrec --nosplit --disorder --fake --fakettl N --fakebadseq
  --hosttricks --noauto --strongall --strong HOST]` (the fake needs root) (curl `--connect-to ::127.0.0.1:PORT`), `--test-dns PORT` (dig `@127.0.0.1 -p
  PORT`). In zsh pass flags as separate words (`${=flags}`; test mode refuses an unsplit "--a --b"). Never try a blocked
  site directly before a relayed try: the reset puts Türk Telekom into its strict phase (wait a minute or more).

## Replay Buffer notes
- `Sources/LighthouseReplay` is a user-level launchd agent `io.lighthouse.replay` (NOT root: ScreenCaptureKit needs the user
  session). It is its own LSUIElement bundle `Lighthouse Replay.app` (built into `Contents/Helpers/`, entitlement
  `device.audio-input`), installed by the app (`Engine/ReplayClient`, no admin prompt) to
  `~/Library/Application Support/Lighthouse Replay/` (bundle, `settings.json`, `buffer/`, `control.sock`), plist
  `~/Library/LaunchAgents/io.lighthouse.replay.plist`, log `~/Library/Logs/Lighthouse/replay.log`; recordings default to
  `~/Movies/Lighthouse Replay`. Uninstall removes all of that, the LaunchServices entry and the TCC grants (tccutil);
  recordings only on request (to the Trash). Raise `Replay.serviceBuild` whenever the service changes.
- Shared code `Sources/LighthouseReplayKit`: `ReplayConfig` (merge-with-defaults loading), `ReplayPipeline` (joins buffer
  segments / exports edits), the editor (`ReplayEditorWindows.open(url)`, used by the app and the service) and the library.
- Sound without ScreenCaptureKit (`directAudio`, default on, service build 15, `DirectAudio.swift`): a Core Audio global tap
  (all but hidden/censored apps, Lighthouse itself (the mixer's copies) and Replay; "only these apps" = mixdown of their
  processes, helpers matched by responsible pid; the list follows the process list via `kAudioTapPropertyDescription`) and
  an IOProc on the mic device (AVCaptureDevice uniqueID = Core Audio UID). SCK sound makes replayd record, which pauses
  the Sound Mixer; this way it does not. Needs the "system audio recording" permission (own prompt text in
  `Resources/Localization/replay/InfoPlist.tr.strings`); denied or failing → SCK sound (status `directAudio` false).
  Measured 2026-12-20: picture-only SCStream does not make replayd record; the tap and mic IOProc show only LighthouseReplay.
- Capture: three SCStreams — picture (hidden AND censored apps excluded), overlay (only the censored apps, ~640 px wide,
  BGRA on a clear background) and sound (system audio without hidden+censored apps, plus the microphone via
  `captureMicrophone`). `Censor` lays the overlay, blurred/pixelated/black, over the picture where its alpha is; windows
  in front of a censored one (window list, ≤10 reads/s) are cut out of it. Up to build 3 the censor covered the
  windows of an included app from the window list: it leaked the first frames of an appearing window, the whole genie
  animation (a window coming back from the Dock is not in the on-screen list for ~0.65 s) and the Cmd+Tab switcher
  lifted every cover (a Dock window at layer 20 the size of the display, counted as "in front"). Overlays at layer ≠ 0
  that span ≥ 90 % of the display never cut anything out. "Only these apps" = `SCContentFilter(display:including:)` for both. Filters are re-matched on app
  launch/quit with `updateContentFilter` (no restart). Microphone priority: first connected in `micPriority`, switched on
  device changes (AVCaptureDevice + Core Audio listeners) by restarting only the audio stream.
- Buffer = 4 s mp4 segments (each starts on a key frame), pruned by total duration (pauses leave no gaps). Saving joins
  them without re-encoding the picture; audio is written as a mixed (enabled) track + system (stereo) and mic (mono) as
  disabled tracks, so the editor can change them separately (`ReplayTracks.load` tells the roles apart that way).
- AVAssetWriter interleaves in ~1 s chunks: the pipeline reads picture and sound with independent cursors across pieces
  and never blocks on one input (a per-piece loop deadlocked at piece boundaries).
- Live noise suppression is light: `SpectralDenoiser` (vDSP FFT 1024/512, minimum-tracked noise floor ×2, ~0.4 % of a
  core) + low-cut + noise gate. Apple's `AUSoundIsolation` (`LighthouseReplayKit/VoiceIsolation`) ran live in 1.1.0 at
  ~35 % of a core (tiny buffers); now it only runs when exporting from the editor (`ReplayOutput.cleanMic`, ~18× real
  time; its 56 ms latency is dropped from the mic lane in the pipeline). Hotkeys: Carbon `RegisterEventHotKey`.
- Keep the service light (it runs all day). 1.1.0 lagged the whole Mac: the 1 s status read the free space with
  `volumeAvailableCapacityForImportantUsage` (wakes the CacheDelete daemon, ~12 % CPU) and listed displays, mics and
  permissions every second. Now statfs (the expensive figure only near the limit) and cached lists. The censor reads
  the window list 10×/s (moving windows covered over old + next place), copies the frame and renders only the covered
  region with a low-priority CIContext.
- The editor runs in its own process (`LighthouseReplay --edit <file>`, `ReplayEditorLauncher`), so a crash there never
  takes down the service's buffer or Lighthouse; library changes are announced with a distributed notification
  (`ReplayLibrary.notifyChanged`). AVAssetReader throws an ObjC exception (uncatchable) for sample rates below 8 kHz:
  the 1.1.0 waveform asked for 4 kHz and crashed both.
- Censor: a just-started app is not in ScreenCaptureKit's list for ~1 s: until the filter refresh has excluded it, its
  windows are matched by the process's bundle folder (`proc_pidpath`, `censoredPaths`/`hiddenPaths`) and covered from
  the frame itself, with the window list read every frame (4 s after an app (will)launches, and while such a window is
  on screen). `censoredPIDs`/`invisiblePIDs` are set only after the stream filter update (+150 ms): they mean "left out
  of the picture". A rule change passes the new config to `refreshFilters` (the engine kept the old one before).
- Pause = off: turning Replay Buffer off deletes the buffer (`clearing` state, waits for a clip being saved), so a clip
  never joins the time before a pause to the time after it. Quit (Lighthouse disables/updates/removes the service),
  SIGTERM and terminate delete it too; `disableService` also removes the folder. Lock/sleep/low-disk pauses keep it.
- `LighthouseReplay --censor-check <report>` (needs the screen recording permission, so only the installed bundle via
  `open -n … --args --censor-check …`; a copy elsewhere has no permission): a red window of its own through appear,
  genie, hide, fade and drag; the picture stream must never contain more red than its baseline (the least red frame:
  red the screen shows anyway, e.g. a menu bar icon). Measured 2026-12-13 on build 5: 375 frames, all at the same
  baseline (window alone ≈ 11 700 points) → no leak in any phase; overlay alpha 255 on the window, 0 outside.
- Editor (1.2): layers of segments (`ReplayEdit`: picture, system, mic; split, per-segment volume 0–400 %, fades, picture
  look none/black/blur/pixelate, `removed` = cut). Preview applies it live: an `MTAudioProcessingTap` per sound layer
  (`ReplayPreviewFX`) and a Core Image video composition, both reading a locked copy of the edit; export uses the same
  `ReplayEdit` via `ReplayGains.edit` and `ReplayVideoFX`. The editor is opened through LaunchServices
  (`openApplication`, new instance) so it comes to the front; a plain child process stayed behind other windows.
- Editor 1.4: one "Video" row by default (picture + its sound as a strip; picture edits/cuts apply to the sound too,
  `audioSelections`), "Split sounds" shows system/mic rows. Delete leaves an empty gap (removed segment) with a button
  that closes it (`collapsed`): the time line is drawn through `ReplayTimelineMap` (closed gaps take no room); drags use
  the map frozen at drag start. Gaps are never in the result either way. Only the ruler moves the playhead; Shift+scroll
  pans, Ctrl/⌘+scroll zooms (`ScrollCatcher`, local scroll monitor). Red "Quit" closes the window at once.
- Editor 1.4.1: no side panel (it was clutter). Settings live in small popovers: right click on a part (`RightClickCatcher`
  → our own `PartMenu` popover (coloured icons, Delete in red; not NSMenu): Effects / Volume / Delete; on a gap
  "Add back to the video" / "Close the gap") and clickable chips
  on the parts (`PartChip`: effect, sound level) that show what was done and open it to change/remove. Shortcuts sit
  behind the "?" button. `--edit-snapshot` also renders both popovers.
  `LighthouseReplay --edit-snapshot <clip> <folder>` renders the window to PNGs through split → delete → split sound →
  close gap (look check without screen recording permission).
- The "clip saved" notice is our own panel (HUD), not a system notification: "Edit" + "QuickCut" (keep the last
  1/3/5/10/… minutes shorter than the clip; `ReplayQuickCut`: passthrough from the key frame at or before the cut,
  re-encode fallback; the original goes to the Trash). The Replay bundle has its own icon (`Resources/ReplayIcon.icns`,
  `scripts/make-replay-icon.swift`) so Cmd+Tab tells the editor apart from Lighthouse.
- Saving is instant from the user's view (build 9): the hotkey shows the notice at once (`ClipJob` + observable
  `ClipNotice`, `ClipHUDView`) with the clip's final name fixed up front; the file is written to a hidden
  `.<name>.saving-<id>.<ext>` and renamed when complete, so the editor opened from "Edit" just waits for the file
  (`ReplayEditorModel.preparing`). QuickCut chosen while writing cancels the write and restarts it with only the last
  pieces (`ReplayAgent.tail`, ~N min + ≤4 s); after it is done, `ReplayQuickCut.run` cuts the file. A cancelled
  AVAssetWriter leaves a `.sb-…` scratch file a moment later: cleaned up 3 s after. `--hud-snapshot <folder>` renders the notice.
  The notice (`ReplayAgent.hudView`) must hold its `ClipJob` strongly: once saved nothing else does (1.4.3 held it weakly:
  QuickCut vanished and Edit did nothing when the clip became ready; selftest "QuickCut and Edit on the ready notice").
- Clips (first card of the Replay screen, big 16:9 tiles): click plays inside the Lighthouse window
  (`ReplayPlayerOverlay`, `replay.playing`; AVPlayerView's own button at the bottom right goes really full screen; Esc
  closes), the scissors button edits, the square boxes select for bulk Trash.
- Editor 1.4.6: "Cut" (was "Split"). "Save" saves at once with the remembered settings (`ExportSettings`, gear button,
  `editor-save.json` in the support folder) and closes the window; its arrow offers "Save with settings just for this clip…"
  (asked once, not remembered). The clip is written by `ReplayBackgroundSaves` to a hidden `.<name>.saving-edit-….<ext>`;
  the editor process stays without a Dock icon until done (`quitWhenIdle`), posts progress (distributed
  `io.lighthouse.replay.saveProgress`) and Lighthouse shows a "Kaydediliyor %" tile (`ReplayLibrary.saving`).
  "Split sounds" is part of the undo history. An open gap (removed, not closed, between kept parts) stays in the result
  black and silent (`ReplayEdit.isBlankIndex`), in the preview and the saved file; a closed gap and trimmed ends are
  left out.
- `LighthouseReplay --selftest` (no permissions) checks buffer → join → edit/export → waveform → AI-cleaned export →
  live denoiser (cost) → censor (a real on-screen window by folder; the overlay with made-up window lists: covers,
  Cmd+Tab switcher, a window in front; cost) → voice isolation on synthetic data. Measure costs with
  the release build (`swift build -c release`); debug Swift is ~30× slower.

## PharOS Connect notes
- `Sources/LighthouseConnect` is a user-level launchd agent `io.lighthouse.connect`, bundle `Lighthouse Connect.app` in
  Application Support/Lighthouse Connect (NOT root). It shares mouse, keyboard, clipboard and files with computers beside this
  one: PharOS (`~/repos/PharOS/src/system/connect/pharos-connect.c`, where the protocol is described) or another Mac with
  Lighthouse. Port 47815, UDP to find each other, TCP encrypted (Noise). Change both sides together.
- Nobody connects by pushing before both sides agreed once (request, same code on both, accept). Blocked ones get no answer.
  Bluetooth is left out on purpose: it cannot tell left from right; the side is the edge that was pushed, or the arrangement.
- Adding the module installs the service without a password and it is on from the start (user's wish). The app talks to it
  over `Connect.socketPath`: one JSON line per wish, every answer is the whole `ConnectStatus` (`ConnectShared.swift`).
  Raise `Connect.serviceBuild` when the service changes. Its permission is Accessibility, of its own; asked in Attention.
- "Stay awake" is on by default only on Macs with a battery, else two computers would keep each other awake for ever.
- Sound (service build 8): `Sound.swift` in the service sends and gets it as UDP straight between the computers (packets: `share.c` in
  PharOS); `Sources/LighthouseFlow` plays and records in C, its `flow.h` is the same file as in PharOS, change both together.
  The devices of the others are made by a Core Audio plug-in, `Drivers/ConnectAudio.c` (`Connect.soundPath`, no kernel, no paid
  membership), compiled by `build.sh`, installed with the password from the page (`ConnectClient.installSound`). It decides nothing:
  the service tells it a port of 127.0.0.1 and it calls there; when that line ends its devices are gone at once. Raise
  `Connect.soundBuild` with every change of it. Without the plug-in this Mac still lends its own speakers and microphone.
  A locked Mac lends only its speakers. The camera of another computer cannot come to a Mac without a paid membership: left out.
- Camera (service build 9): `Camera.swift` lends the camera of this Mac to PharOS computers, H.264 as RTP pieces in the packets of
  `Sound.swift` (kind 4, the other end is `camera.c` in PharOS). Open only while an app over there looks through it. The switch and
  the question for the permission are there only when a PharOS computer is known and this Mac has a camera.
- NEVER run the agent with a linked computer while the user is at the Mac without asking: it takes the real mouse.
- Whatever still has to be set up (sound devices, microphone and camera permission) is an item in `AppModel.attention` (red mark, strip, notification), not only a button in the card. "Don't Use" and Remove… set `connect.soundDeclined`, then nothing asks again.

## Launch animation notes
- `UI/Launch/LaunchIntro.swift`: a click-through borderless window at `.screenSaver` level over the whole screen (one
  `Canvas` in a `TimelineView`, `drawingGroup`). Dark falls, a tower rises, two beams turn calmly (4.5 s a turn; the first front pass after the lamp lights only sweeps the dark) until
  the main window has been on screen 0.4 s and at least 3.1 s have passed (fast launch: revealed on the second pass, ~6 s in all). The reveal is the beam itself: it waits for
  the next beam turning toward the viewer (`revealAngle`), and that beam's pool of light (x = lamp − D·cot angle) runs
  over the window left to right; what it has lit is cut out of the overlay (`destinationOut`), then the dark lifts.
  The main window is held at alpha 0 until then, then activated and made key (also after an update restart).
- SwiftUI did not open the main window at all when it was closed at quit (the app came up with no window):
  `.defaultLaunchBehavior(.presented)` on the scene, plus a fallback `openMainWindow` (set from the commands'
  `openWindow`) after 1 s, and a minimized window is deminiaturized.
- Only the main window is ever hidden, never a sheet: 1.2.5 also hid the "what's new" sheet shown after an update and
  never showed it again, so an invisible modal blocked the whole app. At the reveal and at the end every window of the
  app below alpha 1 is set back to 1.
- Off via the `launchAnimation` default (Settings › General) or Reduce Motion. Check the look without launching:
  `Lighthouse --intro-frames <folder>` writes still PNGs; `--intro-demo` runs the scene next to a running copy with a
  stand-in window (starts nothing) and prints its timings.

## Network accounting notes
- nettop can print several sockets of one process under the same key (one mDNS listener per interface:
  `udp6 *:5353<->*:*`). `NetworkEngine` sums such rows per sample; comparing them row by row produced phantom traffic
  (15 MB/s, hundreds of GB per day). nettop's per-process counters are the upper bound for what its flows may account.
- Internet totals (today, history, data-limit rules, the overview "Internet" figures, live header rates) leave out the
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

## Sound Mixer (1.5) notes
- `Audio/AppAudioRoute`: per app a Core Audio process tap (`CATapDescription`, `mutedWhenTapped`) + private aggregate device
  (chosen output as main sub-device, taps with drift compensation; a headset's microphone streams stay off) + the IOProc
  `blend_io` (`LighthouseFlow/Loud.c`): taps → output with gain 0–3 through a limiter that looks 5 ms ahead (measured
  2026-12-28 at ×3 of a 0.8 sine: 0.001 % distortion, the old tanh knee had 27 %). Muted = tap with `.muted`, no IO. The IOProc runs only while the app plays (stopped 3 s after it goes quiet).
  `Audio/AudioMixer` (`MixerEngine` on its own queue: Core Audio can stall) groups audio processes by `IdentityCache` group,
  listens to process/device changes; apps at 100 % on the system output are never tapped. Settings: `mixer.json`.
- System output 0–300 % (`AudioMixer.setOutputLevel`, 2026-12-28): up to 100 % the device's own volume, above it
  `outputBoost` (kept in the defaults, belongs to whatever output macOS has, stays when it changes; an output without a volume,
  e.g. HDMI, gets everything from us). While boosted ONE route `AudioMixer.systemKey` carries all of it: a tap of "everything
  on this device except our own process and the apps with a level of their own" plus one tap for each of those apps, so
  the sum goes through one limiter. Without our own process object nothing is boosted (else a feedback loop).
- System microphone row: only the input's own level (0–100 %) and mute. More would need a virtual microphone in its
  place; the owner declined that on 2026-12-28. Don't bring it back unasked. An iPhone microphone has no level at all ("—").
- Needs the "system audio recording" TCC permission (`NSAudioCaptureUsageDescription`; private TCCAccessPreflight/Request,
  `AudioCapturePermission`). `Lighthouse --mixer-selftest <report>` (run the bundle with `open -n … --args`) plays a quiet
  tone with afplay and measures it through routes at 50 %/200 % (measured 2026-12-14: 0.0250 / 0.1000).
- UI: `UI/Sound/MixerPanel` is a second `MenuBarExtra` drawn like Control Center (Liquid Glass modules, `CCSlider` with 100 %
  at two thirds); Apple lets third-party controls into Control Center itself only as simple buttons/toggles (WidgetKit),
  not per-app sliders. Per-app microphone choice is not possible without a virtual audio driver (HAL plug-in).
- Screen shares (1.6.10–1.6.12): our copy plays from Lighthouse, and captures get an app's sound BEFORE our mute
  (measured 2026-12-20: mixer at 0 % → a whole-screen capture still got the original at full level; at 50 % it got the
  original plus our delayed copy; a Core Audio tap also hears a process muted by another tap). So the mixer can never
  change what a share/stream hears, and its copies would be sent twice (a Discord stream echoed the callers). An app
  cannot keep its sound out of other apps' captures (no audio equivalent of `NSWindow.sharingType`).
  1.6.12: switch "Pause the mixer while the screen's sound is shared" (`mixerPauseWhileShared`, default on): while
  `/usr/libexec/replayd` runs input (a ScreenCaptureKit capture with sound) the WHOLE mixer pauses (every route dropped,
  mute too) until 5 s after (`paused`). Measured with Discord: a voice call shows only Discord (mic) as recording; a
  screen share with sound adds replayd. The capturing app is never visible, so there are no per-app lists (1.6.11's
  any / only / except rule on mic users was dropped: the owner found it paused during plain calls).
- Screen Share window (tried 2026-12-20 as test builds 1.6.11 (101–102), removed at the owner's wish: "not good"): a
  window outside every display, shared instead of the screen, with the censored picture and a mix muted to the speakers
  by a `.muted` tap. It worked in measurements (listed as on screen, ~28 fps, sound reached a window capture at full
  level, ~20 % CPU) but the owner rejected it; don't bring it back unasked. A whole-display capture also gets a muted
  process's sound; no public API says who captures a window (SCK audio shows only `replayd` recording).
- "Advanced mixer" (tried 2026-12-20, dropped): a HAL driver (AudioServerPlugIn) applying per-app gain in
  `ProcessOutput` does change what taps and ScreenCaptureKit hear (0.5 → 0.125 at ×0.25), but its sound must be
  replayed to the real output by a process, and a share captures every process but the sharer's own group: the copy
  went in too (player 0.5 → share 0.92). Measure SCK with `excludesCurrentProcessAudio` off: with it on, everything
  started from the same responsible app (Terminal/Claude) is left out and looks "invisible". Code: `git stash`
  "Advanced mixer experiment…". Injection into the apps would need SIP off. Don't bring it back unasked.
- Microphone Priority (1.5.10, Sound tab only): `AudioMixer.micPriority` (`mic-priority.json`: enabled + ordered UID/name list).
  On every change of the connected input set (and at launch, list edits) a 10 s window opens in which the highest
  connected entry (UID, else same name) is made the default input, retried each scan (≤2 s): macOS switches to new
  AirPods a moment after they appear, so a one-shot set would lose. Outside the window a hand-picked mic is left alone;
  picking one in the app closes the window. None of the list connected → the system input is not touched.

## Mouse Wheel (2.0.1) notes
- `Wheel/WheelTap`: a CGEvent tap (scroll events only) at the annotated session tap, where the event already carries the
  receiving pid (`eventTargetUnixProcessID`), so the per-app choice follows the window under the pointer. Every event of a
  notched wheel (not continuous, no phases) becomes ±`step` lines; trackpad / Magic Mouse events pass unchanged. Measured
  2026-12-23: a slow notch is line 0 / fixed 0.1 / NSEvent.scrollingDeltaY 0.1 (GLFW games act on whole lines); setting the
  line field rewrites the fixed and point fields, so it is set first. One event counts as one notch.
- `WheelModel`: settings `wheel.json` (scope everywhere / except / only with a list each, step), permission polled every 3 s
  (macOS announces no change); the tap is taken down when the permission goes. Needs Accessibility
  (`ModuleCapability.accessibility`). Minecraft's game is a bare `java`: matched by its responsible app, or by the
  launcher's folder when the launcher is chosen (`WheelTap.matches`).
- `Lighthouse --wheel-selftest`: arithmetic and matching; with Accessibility (granted to the terminal it runs from) also
  notches posted to its own small window through a real tap.

## Temperatures & Fans notes
- For every Mac of Apple, nothing else (his decision, 2026-12-28). Comes from PharOS (fans, heat map); its folder is only read.
- `LighthouseKit/Heat.swift`: `HeatSensors` finds the sensors (system controller through `CHeat`, on the M1 the names macOS
  gives), `FanLaw` the arithmetic of pharos-fans.c. A new chip: add its keys to `chips` (source: exelban/stats, MIT); until
  then its Tp/Te/Tg keys are averaged. Reading needs no rights.
- `LighthouseHelper/FanKeeper`: the only place that writes to the fans; the helper takes a wish (auto / hand + level / targets),
  never a key. Fans go back to macOS when the app's connection ends, a fan or the sensors stop answering, and at the helper's
  next start if it was killed (`fans-held`). M3 and M4 refuse until `Ftst` is 1 (known from others, not tried here).
- Automatic writes nothing to the fans, ever (his rule, 2026-12-29); own temperatures and a speed by hand are not Automatic, and
  only one of the three is on. The red line is macOS's own speed, not ours: `F0Tg` tells it only while macOS steers, so
  `FanHabit` watches it (every 10 s, 1 s with the screen open) and remembers it by warmth. He may go below the line.
  Percentages are of the fastest speed (his Mac mini idles at 1700 of 4499 = 38%); 0% of the way looked broken to him.
- `Heat/HeatMaps.swift`: places measured in Apple's repair manuals (support.apple.com, "Logic Board"). Never guess a place: a
  Mac without a map gets `drawing(of:)`, which says so. Without a map now: MacBook Pro PROLED, 14" M3, 13" M2 and Intel 13",
  Mac Studio, Mac Pro, Mac mini M2, M4 Pro, M5 Pro and M6. Look at one with `--demo --demo-mac <model>`.
- Every part on the map has its name beside it with a line (he could not tell the shapes apart, 2026-12-29); parts with a sensor
  but no measured place are named under the map. Mac mini M1: two storage chips, the M1 under the heat sink, no photo of Wi-Fi.
- `Lighthouse --heat-selftest`: maps and sensors, writes nothing. The fan part: `LighthouseHelper --selftest` (made-up fans).
- `Lighthouse --fan-trial` (signed copy only, the helper checks it): REAL fans to full speed and back to macOS in small steps, prints the
  speeds. Ask him first. Helper build 8 returns to macOS slowly too; at once only when something fails or the helper ends.
- Release builds are universal (arm64 + x86_64, `scripts/build.sh`); the Lab is arm64 only and hidden on Intel.

## Install Detective (1.5) notes
- `Installs/InstallDetective`: auto triggers cost nothing (NSWorkspace mount / launch notifications, a vnode watch on
  /Applications and ~/Applications; disk images checked with DiskArbitration, model "Disk Image"). A recording turns on the
  helper's focused fs_usage (`HelperClient.setDetectiveFS`; shared with the Storage live list), lists the known places
  before/after (`InstallPaths.snapshot`), keeps shell start-up files and the BTM dump (`sfltool dumpbtm`) to diff. fs_usage
  itself is heavy while it runs (~90 % of a core unfocused), so it only runs during a recording.
- Items are folded to the first entry under a known place (`InstallPaths.classify`); status from the before listing and
  birth times (`finalize`, background). Auto recordings end 25 s after the trigger is gone and nothing relevant happened
  (3 min while a disk image stays mounted); empty auto recordings leave no report. A recorded app's first launch (within a
  week, or during the recording) is added as a phase. Reports: `installs/<id>.json`, kept `installRetention` days (pinned kept).
- Clean uninstall: launch items via the helper's `disableLaunchItem` (user agents: launchctl bootout), user files to the
  Trash, root-owned ones via `deletePaths` (its allowed roots). Pre-existing files are never touched; shell files can be
  restored from the kept copy. `Lighthouse --install-selftest` checks classification, BTM parsing and a made-up install.
- Undo copies (1.7, helper build 3, `Installs/InstallUndo`, helper `InstallBackups`): every recording starts with an APFS
  snapshot (`tmutil localsnapshot`: works as the user, near instant; pending dates in `installSnapshots`, deleted after use or
  at the next start). After the report, items that existed before and were deleted / replaced (`replaced`: there before, born
  during the recording) / changed are copied out of it: the helper mounts it read-only (mounting needs root,
  `/var/run/io.lighthouse.helper/snapshot`), the app copies home-folder items into `installs/<id>.backup/`, the helper keeps the
  others in `Lighthouse Helper/install-backups/<id>/` (root 0700, only places `DeletionCheck` allows, no links on the way,
  ≤ 2 GB an item / 4 GB a call). Restore never overwrites and only copies what the helper saved itself (ownership kept), so it
  is no arbitrary root write. "Remove Without Leftovers" puts them back (current version first to the Trash / helper delete);
  changed ones only when ticked. Report deleted → copies deleted (helper copies of vanished reports pruned at start).
  Measured 2026-12-16: the helper's `mount_apfs -s` fails with "Operation not permitted" even as root without Full Disk
  Access. Helper build 4 answers `fullDiskAccess` (opens TCC.db) and throws "noFullDiskAccess" on such a mount; the
  Install Detective screen then shows a card that opens the Settings pane and reveals the helper binary in Finder.
  New helper commands are additive, so `helperBuild` 3 (not `helperVersion`): the app gates them on build ≥ 3.
- Helper build 4 (2026-12-16): `FSWatcher.stop` keeps draining the pipe and SIGKILLs after 2 s, `start` kills its own
  leftover fs_usage children. Build 3 removed the reader before SIGTERM: fs_usage blocked on the full pipe, never exited,
  held the kernel trace, and every later fs_usage exited at once (1) — recordings had no process names for hours.
  Focused mode picks change lines from the raw bytes (`FSUsageParser.changeLines`, > 40 MB/s release) instead of
  decoding everything: build 3 skipped 300–775 MB per recording ("skipped while busy").
- Hidden entries directly in the home folder are an install place (`InstallCategory.hidden`, root `~/.`, listed
  before/after; temporary ones dropped). A new launch item's program outside the report's items adds its item
  (`launchPayload`: the known-place item, elsewhere the highest folder born during the recording).
- Following (1.7, `Installs/InstallFollowUp`): a report follows its app for `installFollowDays` (default 7) after it ends —
  one FSEvents stream on a background queue, no root. Counts only what is plainly the app's: writes in items it added
  (counted on the item), its launch plist / bundle changing, its items deleted, a new item in an install place named after it
  (bundle id / name ≥ 4 letters) or a launch plist running its files, Terminal lines naming it (60 s poll). Those become
  `later` changes / `later` items (removable). Anything else needs a recording: "Record While It Runs" resumes the report with
  fs_usage while the app runs (now, or armed for its next launch).
- Endpoint Security (helper build 5, `ESWatcher` + app `Installs/InstallLineage`): during a recording the helper runs Apple's
  `/usr/bin/eslogger` (it holds the ES entitlement; needs the helper's Full Disk Access) instead of fs_usage, byte-filters it
  (unwritten `close`s dropped before parsing, ~500 MB/s release) and sends compact events with pid/ppid/original ppid/
  responsible pid, executable, signing id, team id, platform flag; `global_seq_num` gaps are counted (`traceLost`), nothing
  is dropped silently. Event names, focus/drop paths and the cap come from the app (helper only checks them), so tuning needs
  no new helper. The app keeps the process tree (`ProcessLineage`; exec keeps the script path: a script app runs as
  /bin/bash) and decides each write's origin: `install` (chain holds a seed — subject apps, the disk image, the opened file,
  items the recording added — or Apple's installer), `other` (a non-Apple program installed before the recording, outside a
  terminal's chain: another app updating itself) or `system` (only Apple tools: the old place rules decide). `other` writes go
  to `unrelated` (shown apart, never removed/copied; FSEvents for those keys are dropped too); installed software writing into
  a seed becomes a seed (app managers) and its earlier writes come back at finish. eslogger failing → fs_usage as before.
- AI review (`Installs/InstallAI`): the whole report as metadata (paths with ~, kinds, status, sizes, writers, launch
  programs, signer, servers, later changes; Terminal lines only as counts) → `aiReview` with flagged items by id.

## Analysis Lab (1.7) notes
- `Sources/LighthouseLab` = `Contents/Helpers/Lighthouse Lab.app` (`io.lighthouse.lab`, entitlement `com.apple.security.virtualization`,
  works with our self-signed leaf). A throwaway macOS VM (Virtualization.framework) per analysis; the app (`Lab/LabModel`,
  `UI/Lab`) only starts it (`--install`, `--setup`, `--run <id>`) and reads JSON files in `~/Library/Application Support/Lighthouse/Lab`
  (`state.json`, `runs/<id>/run.json|status.json|network.jsonl|agent.log|report.json`; shared types `LighthouseKit/LabShared`).
- Install: `VZMacOSRestoreImage.latestSupported` IPSW (~17 GB, resumable `.part`, deleted after), VZMacOSInstaller → `base/`
  (72 GB sparse raw disk, aux, hw model, machine id, an Apple-prefix MAC). Setup in 4 starts (`LabSetup`, resumable via
  `setup-stage.txt`): Setup Assistant by hand (name/account/password shown in the bar) → photos/documents written into the
  shut-down disk from the host (`LabProvision.life`: in the VM a script would hit TCC for Documents/Desktop/Downloads) + a one-time
  LaunchAgent script (`LabProvision.script`: computer name, no sleep/updates, autologin, the lab CA via `security add-trusted-cert`,
  some real browsing; reports steps to `http://192.168.1.1/step/…` and shuts down) → a quiet 4-min run (`quiet-run/`, the app
  diffs it into `noise.txt`) → `base-detailed/` = clone + the recorder (root LaunchDaemon: eslogger if allowed, else fs_usage,
  piped with nc to the router port `Lab.agentPort`, stored as `agent.log`). Invisible mode never boots that copy.
- Network: the VM's only NIC is a socketpair (`VZFileHandleNetworkDeviceAttachment`) into our own userspace stack (`Net/`): a
  fake home router 192.168.1.1 (DHCP/ARP/DNS/NTP/ICMP), TCP terminated in-process. Mediated (default): real connections out,
  logged; fake: every name resolves to a public-looking address answered by a fake server. Refused: private/LAN, mail ports,
  > 60 new destinations a minute; QUIC dropped while reading HTTPS. HTTPS read (default) = per-host leaf certs from the lab CA
  (openssl) on loopback NWListeners; a program that refuses it is remembered and passed through unread (`refusedByProgram`).
  NTP answers host time + `timeOffset`: "Move Clock Forward" adds to it and re-plugs the cable so the guest asks again.
  `LighthouseLab --net-selftest` checks all of it with a made-up guest.
- Each run: `clonefile` of the base, the file placed in the VM's `~/Downloads` with a Safari quarantine xattr + WhereFroms (disk
  mounted writable on the host while the VM is off: `LabDisk`, `hdiutil attach -imagekey diskimage-class=CRawDiskImage`), then
  the user drives the VM. Report (`LabAnalysis`, app side, VM off): Data volume mounted read-only and listed vs `base-index.tsv`,
  minus `noise.txt`; the guest home maps to this Mac's `~` so `InstallPaths.classify` and the Install Detective report UI work
  (`InstallReport.lab`, trigger `.lab`; removal/follow/undo hidden; "Install on My Mac" = `openAndRecord`); the VM's unified log
  read offline as a logarchive (launchd spawns, Gatekeeper, XProtect, BTM, TCC); network summary; detailed mode adds programs
  per change. The run's disk is deleted after the report. AI gets `analysis_lab` metadata (`LabAI`, query values stripped).
  `Lighthouse --lab-selftest` checks the report pieces on made-up data.
- Learned live (2026-12-16, macOS 27.3 guest):
  - The guest clock follows the VM's own clock (`AppleVirtualPlatformRTCPlugin`); timed never asks the router's NTP again, so
    "Move Clock Forward" only works in detailed mode: the root recorder polls `http://192.168.1.1/clock` ("<offset> <epoch>")
    every 5 s and sets `date` (network time off). Invisible mode hides it.
  - eslogger can start in the guest and report nothing (no Full Disk Access): the recorder checks it by real output, else fs_usage.
    When its source ends it kills its own `nc` (macOS nc waits forever after stdin closes).
  - Gatekeeper's online check (api.apple-cloudkit.com) and other Apple services pin certificates; a TLS 1.3 client may refuse
    with an alert and keep the socket open. A refusal = alert record from the guest or no local handshake within 8 s; Apple
    domains (`Lab.isAppleHost`) are remembered in `ca/apple-pinned.txt` and passed through unread in every later run.
  - The guest log: `log show` needs an Info.plist built from the timesync files (`LabGuestLog.archiveInfo`). Apple subjects
    (TCC), Apple spawns, routine trust and BTM store lines and the lab's own recorder are left out; per-kind caps.
  - Detailed runs diff against `base-detailed-index.tsv` (made at the first detailed run), not the plain base listing.
  - ARP for other home addresses is logged ("arp", refusedLocal) and never answered (one MAC for all would be detectable).
  - Shutdown: `requestStop` shows "shut down now?" in the guest; the session presses Return after 2.5 s.
  - Clean copies: Safari restored setup tabs as if the program opened them; the setup scripts turn off window restoring.
  - `WT_LAB_DEV=1` (e.g. `launchctl setenv`) makes the lab accept typed text via the distributed notification
    `io.lighthouse.lab.type` (Turkish Q key codes; for driving setup in tests only). Unset it afterwards.

## Modules (2.0, phase 1)
- Approved plan (2026-12-21): the app itself is Overview, Self Control and the Assistant (top untitled sidebar group); every
  other section is a module (`Modules/ModuleCatalog.swift`: `LHModule`, `ModuleCapability`, `ModuleRegistry` = UserDefaults
  `installedModules`). A new install has none; a copy set up before (`onboardingDone`) keeps every module, DPI/Replay/Lab only
  if set up. Later phases: JS module runtime with enforced capabilities, Studio MCP tools, native workers, community library,
  AI code review (only the module's own code, asked each time), trust card.
- `Modules/ModuleActions.swift`: `startModule`/`stopModule` (AppModel.start starts only installed modules), `addModule` (adds
  `requires` too: Rules needs Network), `removalPlan` (dependents go too; `released` = needs no remaining module has) and
  `removeModules` (services uninstalled; the helper only when ticked: password; FDA / Bluetooth / system audio reset with
  `tccutil reset <service> io.lighthouse.app`; what macOS refuses stays in the wallet's "held but not used" row).
  Removal leaves nothing behind (owner's wish, 2026-12-21; `Modules/ModuleFootprint.swift`): a module's vault = what it
  recorded or saved (Network history `UsageStore.wipe`, Rules `RulesStore.reset`, Quarantine, install reports + shell
  backups (+ helper `install-backups` kept with them), Lab runs / the VM, Replay clips (its folder only if named "Replay",
  else only the clips it lists), a script module's `ModuleData/<id>` minus trust/review). `RemoveModulesSheet` (one sheet
  for one, several or all modules, `RemovalRequest`) asks ONLY about vault places that hold something, ticked = Trash;
  no vault → plain confirmation. Settings files, defaults keys, snapshots and logs (`removeLeftovers`) always go; the
  Full Disk Access is never reset on removal (no app can ask for it again, so the user would have to add
  Lighthouse by hand; 2026-12-21 the owner then turned on `io.lighthouse.helper` instead: the notice names the right row): it shows as held but unused, turned off by the user in Settings. The
  helper uninstall also clears its state folder, logs, dummynet pipes and TCC. A new module or a new place it writes:
  add it to `ModuleFootprint.places` / `removeLeftovers`. Demo: `--demo-show remove/<key>` / `remove-all`. Rules reach the helper only while Network is installed (`effectivePolicy`).
- Gated by module: sidebar, Go menu, DetailRouter (`ModuleMissingView`), attention items, insights by area, health score parts,
  Overview cards, sidebar status pills, menu bar panel, mixer menu bar item, AI tools (`AgentTools.module`), `show_in_app`,
  Self Control features (`featureShown`). A new section must be added to `LHModule` with its needs.
- UI (redone 2026-12-21, owner: "no bordered cards, Apple design, in the app"): the Modules screen is a section
  (`AppSection.modules`, `UI/Modules/ModulesStoreView.swift`, state `app.modulesUI`), not a window. Opened by the
  puzzle-with-plus button, ⇧⌘M, "Add Module" in the sidebar, Overview and onboarding (`app.openModules(page)`). While
  open it owns the sidebar like the Assistant (`ModulesStoreSidebar`): Discover (hero + rows per category), Installed,
  the four categories, Create (template / AI / file), Permissions (the old wallet). App Store-like rows (icon, line,
  maker, Add/Open/Update capsule) and a module page (`ModuleDetailPage`: facts strip, tags, trust card). Search is the
  toolbar `.searchable`. Sheets (remove, create, Studio, install review) live in `ModuleSheetsHost` on the main window.
  Shared pieces (`ModuleGlyph`, tags, `RemoveModuleSheet`, `ModuleMissingView`) are in `ModuleParts.swift`.
  Tags: green granted (never asked again), grey asked when added (click on an installed one grants), blue information.
  Onboarding asks only notifications + App Management. Settings' old Modules tab is "Services".
- Categories (`Modules/ModuleCategories.swift`): every module has a kind (`ModuleKind`: security, network, tools, other;
  `LHModule.kind`, `module.json` "category", REQUIRED for new and development modules — installed copies from before
  load into Other). The sidebar's module part is the user's categories (`ModuleSidebarLayout`, UserDefaults
  `moduleSidebar`), like voice-channel categories: `sync` drops removed modules and puts a new one into the automatic
  category of its kind (made when missing, before a trailing Other); renaming makes a category the user's own (kind nil:
  the next module of that kind gets a fresh automatic one); deleting moves its modules to Other (made when missing);
  empty categories stay; a small chevron folds one (the open module stays visible). `SidebarMenuList` is a custom
  ScrollView (not List): rows report frames in a named space, one `DropDelegate` decides the drop (module → place in a
  category, header → category order) and draws the insertion line. Right click: our own popover menu (`SidebarRightClick` +
  `SidebarMenuRow`: coloured icons, delete in red; SwiftUI's contextMenu shows neither): category Rename / New / Delete;
  module New Category / Remove Module… (owner dropped Open and Move To). A rename is saved by any click outside the field
  (`SidebarClickWatch`) or Return; Esc cancels. Add Module + new category sit at the top, under a line after the
  Assistant. Demo: `--demo-show sidebar-menu/<h~n|i~key>`.
- Demo: `--demo-modules a,b|none`, `--demo-show modules-window[/page[/module id]]`, `modules/add/<id>`,
  `modules/remove/<id>`, `sidebar/<new|rename/n/name|delete/n|collapse/n|move/key/n/i|order/n/i>` (key `module~id`).
  The self-test layout is built with `persist: false` (an early run wrote into the real defaults).

## Script modules (2.0, phase 2)
- A user module is a folder: `module.json` (`ModuleManifest`: reverse-DNS id, `io.lighthouse.` reserved, version, icon,
  colour, `main`, `lighthouse` = SDK 1, `permissions` {system, processes, notifications, storage, network:[hosts]}) +
  `main.js`. `ModuleRuntime` runs it in JavaScriptCore: own JSVirtualMachine/JSContext and serial queue per module;
  `ModulePrelude` builds `lh` from `__host` (hidden after start) and the permissions: an undeclared part throws an
  error naming the module.json key. JSC watchdog (`JSContextGroupSetExecutionTimeLimit` via dlsym): a call > 2 s stops
  the module. `lh.fetch` HTTPS only, declared hosts + subdomains only (redirects checked), ephemeral session, counted in
  `ModuleCounters` (start of the trust card). Notifications ≤ 1 / 10 s; storage ≤ 5 MB (`ModuleData/<id>/storage.json`).
  `lh.system()` / `lh.processes()` read `ModuleHostData`, filled on main once a second only while a module may read it.
- Screen = JSON tree from `render()` (and optional `overview()` card on Overview) → `ModuleNode` → `ModuleNodeView`
  (Lighthouse's own components only: no HTML/CSS, so modules always look native). Callbacks get ids per render; a
  control's callback re-renders. Section `.custom` + `app.userModuleID`; the sidebar selection is a string tag
  (section rawValue or `module:<id>`).
- `UserModuleStore` (`app.userModules`): list in `Modules/modules.json`; installed copies `Modules/<id>/` (from a folder,
  `.lhmodule` = zip via ditto; an `author` that reads as Lighthouse is refused (`ModuleManifest.claimsLighthouse`, also
  hidden in the store; the library index refuses it too: Focus Timer once said "Lighthouse"); links refused, ≤ 50 MB; review sheet shows permissions, NEW ones on update, hosts found
  in the code); dev folders are linked in place and reloaded on save (FSEvents, 0.4 s). Removing: installed copy to
  the Trash, dev folder untouched, data only when ticked. Create = `ModuleTemplate` (example main.js, `lighthouse.d.ts`,
  `module.schema.json`, `jsconfig.json`, CLAUDE.md = AGENTS.md telling an AI it is a Lighthouse module, not a web page).
- Checks: `Lighthouse --module-selftest` (template, controls, storage, permission error, 2 s limit, blocked host,
  render error, folder watcher); `--module-template <folder> <name>`; demo `--demo-user-module <folder>` with
  `--demo-show user-module` / `module-install/<path>`.

## Native module parts (2.0, phase 4)
- `"permissions": {"native": true}` + `native/main.swift` (more `native/*.swift` allowed, Apple frameworks only). `ModuleBuilder`
  builds them on this Mac with `xcrun swiftc -O -swift-version 5` (only when `xcode-select -p` works: a bare swiftc would
  pop the install dialog) together with `WorkerSDK.source` into `<module>/.build/lighthouse-worker`; a SHA-256 of SDK +
  sources (`.build/sources.sha256`) skips unchanged builds (~1.3 s a build). Build errors go to the console with
  relative file:line; status `.building` meanwhile.
- `ModuleWorkerProcess`: child process (cwd/`LIGHTHOUSE_DATA` = the module's data folder, minimal env), newline JSON on
  stdin/stdout: `{id,method,params}` → `{id,result|error}`, `{event,data}`, `{log,level}`; the SDK moves stdout to
  stderr so `print()` lands in the console; stdin EOF ends it (also when Lighthouse is killed). Crash → restart, at
  most 3 a minute; calls time out after 30 s. JS: `lh.worker.call/on/running`. CPU/memory via `proc_pid_rusage` every
  2 s (`ModuleCounters.worker*`); Self Control feature `.modules` (worker processes by path, `module.<id>` meter keys).
- The SDK runs `RunLoop.main` (not `dispatchMain`): Timers in main.swift never fired with dispatchMain.
- NOT confined: a child of Lighthouse, so it gets the app's own TCC grants. The review sheet says so (`NativeWarning`,
  lists the app's granted permissions, not the helper's/Replay's) and whether it is built here from source. Install
  rebuilds from source when a compiler exists; without one a shipped `.build/lighthouse-worker` is used and marked
  "Prebuilt program". Export (`.lhmodule`) keeps only the binary + stamp of `.build`, drops .git/node_modules/.DS_Store.
- Checks: `--module-selftest` (build, skip, call, event, print, usage, crash restart, stop, build error).

## Library, trust card, AI review (2.0, phase 5)
- Community library = public repo `8ur4k/lighthouse-modules` (local copy `~/repos/lighthouse-modules`): `modules/<id>/` source,
  `packages/<id>-<version>.lhmodule` (zip, never rebuilt for a version), `index.json` (`scripts/build-index.py`: id = folder,
  id must be `io.github.<GitHub username>.<module>` = the publisher (`publisher` in the index; the PR check
  `scripts/check-owner.py` lets only that account (or the repo owner) touch it), category required,
  sha256, raw.githubusercontent download). `ModuleLibrary` reads the index (cached in `Modules/library.json`, ≥ 10 min apart,
  on Modules screen open and at start when a library module is installed), downloads only from GitHub hosts, checks the
  SHA-256 and that id + version match, then the normal review sheet. The store shows a community module's maker as that GitHub name (`ModuleLibrary.githubUser`, never the free `author`),
  clickable to the profile (`PublisherLink`). `UserModule.source == "library"` → its card shows
  "vX available" and the library card "Update…". Demo: `DemoData.libraryEntries` (downloads nothing).
- Trust card (`ModuleTrustRecord`, `ModuleData/<id>/trust.json`, saved every 60 s and at quit): what Lighthouse counted, never
  what the module reports: requests/bytes per host (sent = URL + headers + body), blocked hosts, notifications, storage
  size, eval attempts, CPU (JS + program), program peak memory, run time. Rows follow the owner's risk list (sends out,
  runs what it receives, deletes, collects, resources); a native part is shown as not counted / not limited.
- eval and every Function constructor (plain, async, generator) throw in the prelude and are counted (`codeRunBlocked`):
  a module can never run code it received.
- AI review (`ModuleReview`, `review.json`, with the code hash: "the code changed after this review"): only module.json,
  JS and `native/*.swift` (`ModuleCode.collect`, ≤ 400 KB, numbered lines), asked every time. DeepSeek: confirmation
  dialog → `AIService.reviewModule`. Claude: MCP `module_review_code` (approval card; module id or "pending" = the
  install review sheet) → `module_submit_review` (refused unless the code was handed out this run). The brief stays
  English (`ModuleCode.reviewBrief`); answers come in the interface language. Demo: `--demo-show approve` approves
  the oldest card, `trust-card` opens it, `modules-window/<page>/<id>` opens a page / module.

## Studio (2.0, phase 3): an AI builds a module over MCP
- `ModuleStudio` (`userModules.studio`): ONE development module an agent may work on until the user stops it (not
  stored: a restart closes it; removing the module closes it). Opened by the user ("Connect an AI" → `StudioSheet`) or by
  the agent's `studio_start` (an approval card; it can also create a module in `~/Lighthouse Modules`). That one approval
  covers the session's file writes (a card per save would make the loop unusable); the module page shows `StudioStrip`
  with Stop, every write is a console line, start/stop go to the activity log. Installed copies are never editable.
- Tools (`StudioTools`, core, not gated by an LHModule): `module_sdk_guide`, `list_user_modules`, `studio_start/stop`,
  `module_list_files/read_file/write_file/delete_file` (paths relative, no `..`/links, ≤ 1 MB, ≤ 200 files, delete = Trash,
  module.json + main stay), `module_status` (state, console, counters, screen tree with element ids), `module_screenshot`
  (`ModuleSnapshot`: offscreen NSHostingView → PNG; returned as an MCP image item via `_image_png`), `module_interact`
  (press / set a control by element id), `module_reload`. A write reloads and waits for the result.
- The module's own code reaching the AI is the approved exception to "metadata only", and only for the module the user
  opened the Studio on. The built-in DeepSeek assistant gets no Studio tools (`AgentTools.forAssistant`).
- Check: `Lighthouse --demo --demo-mcp --demo-user-module <folder>` (MCP server on the demo socket), `--demo-show
  studio/open` (Studio on that module) or `studio` (the sheet), then drive `lighthouse-mcp --demo` over stdio.

## Module updates (sidebar marks + yellow strip)
- `Update/ModuleUpdates` (`app.modules`): the services behind sections ("modules"): helper → Network + Rules + Install Detective,
  DPI → DPI Bypass, Replay → Replay Buffer. `pending` = outdated or a newer bundled build (`helperImprovementAvailable`,
  `dpi/replay.updateAvailable`). The sidebar row shows an orange mark that only informs (tooltip: shared sections and
  `Module.notes`); the yellow strip under the green app-update strip installs all pending modules at once: the root
  scripts of helper and DPI (`prepareInstall()` → joined, each part may fail alone, `WTFAIL:<module>` on stderr →
  `finishInstall`) go through ONE administrator prompt, then the Replay agent. Update `Module.notes` with every build bump.
- Overlap: one run at a time (`anyBusy` also covers installs started from Settings/DPI/Replay screens, and each client's
  install refuses to run twice); the app update waits while a module installs and modules wait while the app update runs.
  A cancelled/failed helper install falls back to the still-running old helper's status, so the update stays offered.
  A new service tied to a section must be added to `ModuleUpdates.Module`.
- Since 1.6.1 the install entry points are the strip at the top of the section (`SectionModuleStrip`, replaces the DPI/Replay
  screens' own update cards) and the yellow strip. "Not Now" on the green, yellow or section strip hides them and the
  sidebar marks (remembered per build: `updateDismissedBuild`, `moduleUpdatesDismissed` = `Module.bundledBuild`); the update
  then shows only as an orange dot on the version + gear pill at the top left (`SidebarSettingsButton`), which opens
  Settings on the Updates tab (install there, or "Remind Me in the Sidebar"). A newer build shows again. The sidebar
  cards (`UpdateStripCard`) do nothing on click: "Not Now" and "Update" share their bottom row.
- Settings: the Modules and Updates tab icons turn orange with a red dot while an update waits (`SettingsTabIcon`, a
  non-template image: the toolbar ignores colours on template ones), and orange cards above the form
  (`SettingsUpdateCards`: app update with notes, module updates with one button) show it first. A form row's
  `listRowBackground` is not drawn in a grouped Settings form, hence cards outside the form.
- Settings › Modules (`ModulesSettings`, replaced the Helper Service tab): helper, DPI and Replay with state, build,
  Install / Update / Reinstall / Remove each. `--demo-show settings/<tab>` opens a Settings tab in demo mode.
  The feed is checked every 10 min, on wake and on app activation (≥ 60 s apart). `--demo --demo-updates` shows fake
  updates; `--demo-show not-now` presses Not Now (demo never writes these defaults).

## Self Control (1.7) notes
- `SelfControl/` + `UI/SelfControl`: section "Self Control" (Öz Denetim) shows what Lighthouse itself costs: every own
  process (app, helper, DPI, Replay agent/editor, lighthouse-mcp bridges, and tools any of them start, two levels deep;
  tools map to a feature by name in `SelfSampler.toolFeature`, fs_usage to Install Detective / Storage / helper) plus
  the app split by feature: main thread → Interface, Core Audio IO threads → Sound Mixer, `SelfMeter.measure("<feature>")`
  blocks → that feature (thread CPU clock; keep blocks short), the rest → Other. Memory/disk of in-app features cannot be
  split (shown as the app's); their energy is estimated by CPU share. Root processes: helper `procStats`, else `ps` every 5 s.
- The screen shows ONLY Lighthouse's own use (owner's wish, 2026-12-20): nothing on it may come from whole-Mac usage.
  The Mac's fixed capacity (cores, RAM, battery present, line speed) is only the yardstick. Processes macOS starts on
  behalf of ours (responsible pid, e.g. the lab's `com.apple.Virtualization.VirtualMachine`, Replay's audio helpers)
  count for that feature; the Analysis Lab (`Lighthouse Lab.app`) is the feature `lab`.
- Ratings (`ImpactScale`, 7 steps None…Critical): CPU as share of all cores (a whole busy core ≥ "A lot"), memory as share
  of RAM, network as share of the line (`NetCapacity`: highest speed held 3 s, half-life 30 days, modest fallback until
  ≥ 4 Mbit/s was seen), GPU %, disk and energy absolute (energy steps ×2 without a battery). Until 1.6.13 (110) a step was
  added while the Mac was busy (CPU, memory pressure, full line, battery): removed, other apps must not change a rating.
  The DPI relay's traffic is other apps' (pass-through): never shown or rated, its process row shows no network. `Lighthouse --self-selftest` checks the split and the scale.
- Switches and modes (LITE/ECO/NORMAL/ULTRA/MONSTER, NORMAL = old behaviour) live in `SelfControlActions`: on/off of the
  app's own monitors is stored in `selfControl.settings` (UserDefaults `selfControl.settings`) and honoured in
  `AppModel.start`; DPI, Replay, MCP, update checks and Install Detective keep their own setting. Modes tune intervals
  (UIBeat, system, processes, nettop 5/2/1 s, security audit timer, devices, mixer scan/meters, Self Control sampling);
  Replay's modes are presets of resolution/fps/quality, the user's own values kept in `replayBaseline` and restored on
  NORMAL. A new feature or a new periodic job: add it to `SelfFeature` (texts for every mode) and measure its work.
- Demo: `DemoSelfControl.swift`; `--demo-show selfControl/<features|processes>/<feature,…>` opens and scrolls to cards.
- The screen must stay light (it measured itself as the heaviest feature in 1.6.5 (71)): ratings for the live pass are
  made without texts (`explain: false`), explanations only for what is shown; the sidebar reads `alarm`, not the
  ratings. Sampling runs on every n-th UIBeat (`beat()`), not a timer of its own: with two timers a window held one
  UI update, then two, and the interface line zigzagged. Measured 2026-12-15 (demo): Self Control 5–6 % vs Overview 0.4 %
  of a core (the rest is SwiftUI layout of the cards).
- Shown rates are 6 s averages (`SelfSmoother`, ≥ 3 samples): Lighthouse's own jobs run every 1–2 s, so 1 s readings
  alternated 0/20 % (15 ↔ 45 % for the app, 2026-12-15). The app's counters, its threads and the meters are read at the
  same moment (`Raw.time`); helper counters get their own time. "Heaviest first" ranks by the last 30 s every 15 s
  (`heavyOrder`). The self-test checks a 2 s job: raw swings, shown stays steady.
- `LiveLanguage` answers `String(localized:)` from a table read once: the private lookup with an explicit localization
  list reparses Localizable.strings on every call (1.6.5: over half of the main thread on the Self Control screen).

## Layout
- `Sources/LighthouseKit` — shared by app + helper + bridge: JSONValue, LineSocket (newline JSON over unix
  sockets), Nettop parser/runner, HelperProtocol (commands/events, NetPolicy), CodeSign, ProcCounters, Fmt.
- `Sources/LighthouseHelper` — root launchd daemon `io.lighthouse.helper` (pf anchor `com.apple/250.Lighthouse`,
  dummynet pipes, /etc/hosts block markers, pktap capture with DNS/SNI/HTTP host sniffing, fs_usage, procStats).
  Socket `/var/run/io.lighthouse.helper/helper.sock`; clients must be signed with our leaf cert.
- `Sources/LighthouseDPI` — `io.lighthouse.dpi` DPI bypass daemon (relay, desync, DoH forwarder, pf), bundled at
  `Contents/Helpers/LighthouseDPI` and installed from the app's "DPI Bypass" tab.
- `Sources/LighthouseReplay`, `Sources/LighthouseReplayKit` — Replay Buffer service and its shared code (see above).
- `Sources/LighthouseMCP` — `lighthouse-mcp` stdio⇄unix-socket bridge to the app's agent socket
  (`~/Library/Application Support/Lighthouse/agent.sock`). Bundled at `Contents/Helpers/lighthouse-mcp`.
- `Sources/Lighthouse` — the app:
  - `Engine/` system/process sampling, helper client, AppCore (ActivityLog, RulesStore, InsightEngine, permissions)
  - `Network/` nettop engine, traffic classifier (category per hostname), usage DB (SQLite), diagnostics
  - `Storage/` getattrlistbulk scanner → FileTree (struct of arrays), SmartCleaner, AppInventory, FileDetails
  - `Security/`, `Devices/` engines; `AI/` DeepSeek; `Agent/` tool registry + MCP server + approvals; `Update/`
  - `UI/` SwiftUI screens, `App/` entry point + AppModel (single @MainActor @Observable store)

## Interface languages (1.6)
- English is the development language: every text in the code is English. Turkish is `Resources/Localization/tr.lproj/
  Localizable.strings` (build.sh copies `en.lproj` + `tr.lproj` into the app and the Replay bundle; Info.plists say
  development region `en`, localizations en/tr). The helper, DPI service and MCP bridge are English only.
- SwiftUI literals (`Text("…")`, `Button("…")`, `Toggle`, `Section`, `.help`, alerts…) are looked up by themselves; any other
  user-facing `String` must be `String(localized: "…")`. Keys use `%lld` (Int), `%@` (String), `%lf`; a Turkish value with
  several arguments uses positional `%1$@`. Never build a sentence from fragments (word order differs): localize whole
  sentences, e.g. `pause ? String(localized: "Pause \(name)?") : String(localized: "Resume \(name)?")`.
- **Every new or changed text needs its Turkish line** in tr.lproj. `scripts/l10n-check.sh` lists texts without one
  (names such as "DeepSeek" or "PID" may stay).
- `AppLanguage` (Settings › General › Language): a new install starts in English; a copy set up before 1.6 (Turkish only
  back then, `onboardingDone` already true) keeps Turkish. The choice is stored as `appLanguage` and written to `AppleLanguages` for
  the app domain and `io.lighthouse.replay` in `LighthouseApp.init`, before any text loads (so it applies in that same
  launch). A change applies at once, no restart (1.6.3): `LighthouseKit/LiveLanguage` gives `Bundle.main` a subclass
  that answers `String(localized:)` (private `_localizedStringForKey:value:table:localizations:`, called with nil) and
  `NSLocalizedString` from the chosen lproj; SwiftUI `Text` looks up with the environment locale, so every window root
  has `.liveLanguage()` (sets `\.locale`, `.id(code)` rebuilds the content). Model texts are made again
  (`AppModel.evaluate`, demo `DemoData.relocalize`); dates use `LiveLanguage.locale`. The Replay agent follows a
  distributed notification (`LiveLanguage.distributed`, Replay build 12). AppKit's own menu items keep the launch
  language. `--demo-show language/<code>` switches a demo copy (never the user's stored choice).
  `Lighthouse --l10n-sample -AppleLanguages '(tr)'` prints the loaded language and a few texts.
- Stored or protocol values never depend on the language: activity actor "You" (older logs: "Siz"), AI verdicts
  "delete"/"review"/"keep" and risk "low"/"medium"/"high" (the Turkish prompts keep these English values; `AIVerdict.label`
  shows them translated). Dates and numbers use `Locale.current`.

## Attention marks (1.6.13)
- `App/Attention.swift` (`AppModel.attention`): what a section needs from the user (permission, helper, disk…), computed from
  observed state. Sidebar: red "!" (`stopped`: the feature does not run until fixed) or orange (`limited`), `SidebarAttentionMark`;
  top of the section, above the module strip: `SectionAttentionStrip` with the fix buttons. A newly stopped item sends one
  notification (5 s evaluation; click opens the section). A feature must never run half-broken silently: Install Detective
  records nothing while the helper lacks Full Disk Access (checked every 60 s, 10 s while missing, 2 s until the helper first answers); Replay (build 17)
  stops with state `noMicPermission` when the mic is on but not allowed. New needs go into `attention`, not into cards
  inside the screen. `--demo --demo-attention` shows some.

## Rules that must hold
- First-run setup (`OnboardingView`): every permission listed there is required (no "Later"; the sheet cannot be dismissed until
  all are granted; reopened later it can be closed). No Location permission (removed 2026-12-19, the owner's wish): it was
  only for the Wi‑Fi name, which is no longer shown. Don't add permissions for cosmetic data.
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
- Never compare a fixed token with `localizedCaseInsensitiveContains` / `localizedLowercase` / `lowercased(with:)`: with
  the Turkish interface "I" folds to dotless "ı", so "Disk Image" never matched "disk image" and no disk image started an
  Install Detective recording (found 2026-12-16). Use `range(of:options:.caseInsensitive, locale: nil)`; localized
  matching is only for what the user types into a search field.
- Segmented choices use `SegPicker` (UI/Components), not `.pickerStyle(.segmented)`: the system control sizes segments
  to their text and ignores a fixed width, so longer labels ("Highest") overflowed and broke the row's alignment.
