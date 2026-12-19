import SwiftUI
import LighthouseKit

/// The Analysis Lab's part of a report: how it ran, the network record, the lab Mac's own log, the person's files touched.
struct LabReportCards: View {
    var report: InstallReport
    var lab: InstallLabInfo
    @ViewState private var showAllHTTP = false
    @ViewState private var showAllLog = false
    @ViewState private var showSystem = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            howCard
            if !lab.userFiles.isEmpty { userFilesCard }
            networkCard
            if !lab.http.isEmpty { httpCard }
            if !lab.guestEvents.isEmpty { guestLogCard }
            if !lab.executed.isEmpty { executedCard }
            if let sys = lab.systemItems, !sys.isEmpty { systemCard(sys) }
        }
    }

    private func systemCard(_ items: [LabSystemItem]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                CardHeader(title: String(localized: "macOS's own background work"), symbol: "apple.logo", tint: .secondary,
                           subtitle: String(localized: "\(items.count) changes that look like macOS's own, kept apart")) {
                    Button(showSystem ? "Hide" : "Show") { showSystem.toggle() }.buttonStyle(.borderless)
                }
                Text("Caches, preferences and databases named after Apple's own services (App Store, Family Sharing, Gatekeeper…). Launch items, apps and helpers are never put here, whatever their name.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if showSystem {
                    ForEach(items) { it in
                        HStack(spacing: 8) {
                            Text(InstallPaths.display(it.path)).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).help(it.path)
                            Spacer()
                            Text(Self.systemReason(it.reason)).font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    static func systemReason(_ r: String) -> String {
        switch r {
        case "appleService": return String(localized: "named after an Apple service")
        case "appleFolder": return String(localized: "inside Apple's folders")
        default: return String(localized: "system database")
        }
    }

    private var howCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "testtube.2").foregroundStyle(.teal)
                    Text("Tried in the Analysis Lab").font(.headline)
                    Spacer()
                    Pill(text: lab.internet == "fake" ? String(localized: "Fake internet") : String(localized: "Real internet, through the lab"), color: .blue, symbol: "network")
                    Pill(text: lab.https == "read" ? String(localized: "HTTPS read") : String(localized: "HTTPS encrypted"), color: .indigo, symbol: "lock.open")
                    Pill(text: lab.watch == "detailed" ? String(localized: "Detailed") : String(localized: "Invisible"), color: .teal, symbol: "eye")
                }
                Text("It ran in a throwaway virtual Mac (macOS \(lab.macOS)) as the made-up user \"\(lab.account)\". Nothing of it is on your Mac; the lab Mac's copy has been thrown away.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !lab.timeJumps.isEmpty {
                    Label(String(localized: "The lab Mac's clock was moved forward by \(Self.days(lab.timeJumps.reduce(0, +))), to catch things that wait before acting."),
                          systemImage: "clock.arrow.2.circlepath").font(.caption).foregroundStyle(.secondary)
                }
                if lab.noiseDropped > 0 {
                    Label(String(localized: "\(lab.noiseDropped) changes macOS makes by itself in every run were left out."), systemImage: "line.3.horizontal.decrease.circle")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                if lab.notes.contains("quiet") {
                    Label("It changed nothing lasting and contacted no server. Some programs only act when opened again or after a while: try moving the clock forward.",
                          systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var userFilesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "The person's own files"), symbol: "person.crop.rectangle.stack.fill", tint: .orange,
                           subtitle: String(localized: "Documents, photos and downloads of the made-up user that it created, changed or deleted"))
                ForEach(lab.userFiles, id: \.path) { f in
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill").foregroundStyle(.orange).frame(width: 20)
                        Text(InstallPaths.display(f.path)).font(.callout.monospaced())
                        Spacer()
                        if f.created > 0 { Pill(text: String(localized: "\(f.created) new"), color: .green) }
                        if f.modified > 0 { Pill(text: String(localized: "\(f.modified) changed"), color: .orange) }
                        if f.deleted > 0 { Pill(text: String(localized: "\(f.deleted) deleted"), color: .red) }
                    }
                }
            }
        }
    }

    private var networkCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Network"), symbol: "network", tint: .blue,
                           subtitle: lab.hosts.isEmpty ? String(localized: "It contacted no server.")
                           : String(localized: "\(lab.hosts.count) servers · sent \(Fmt.bytes(lab.bytesOut)) · received \(Fmt.bytes(lab.bytesIn))"))
                // Servers other than Apple's first: macOS's own traffic would bury the program's.
                ForEach(lab.hosts.sorted { a, b in
                    let aa = Lab.isAppleHost(a.name), ba = Lab.isAppleHost(b.name)
                    return aa != ba ? !aa : a.up + a.down > b.up + b.down
                }.prefix(30)) { h in
                    HStack(spacing: 8) {
                        Text(h.name).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).help(h.addresses.joined(separator: ", "))
                            .foregroundStyle(Lab.isAppleHost(h.name) ? .secondary : .primary)
                        if Lab.isAppleHost(h.name) {
                            Pill(text: "Apple", color: .gray, symbol: "apple.logo").help("One of Apple's servers: usually macOS's own background traffic.")
                        }
                        if h.tls == "refusedByProgram" {
                            Pill(text: String(localized: "Refused the lab certificate"), color: .orange, symbol: "lock.trianglebadge.exclamationmark")
                                .help("It would not talk through the lab's certificate (certificate pinning), so what it sent stayed encrypted.")
                        } else if h.tls == "intercepted" {
                            Pill(text: String(localized: "Read by the lab"), color: .indigo, symbol: "lock.open")
                        }
                        Spacer()
                        Text(h.ports.map(String.init).joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.tertiary)
                        Text(String(localized: "↑ \(Fmt.bytes(h.up))")).font(.caption.monospacedDigit()).foregroundStyle(h.up > 1_000_000 ? .orange : .secondary).frame(width: 80, alignment: .trailing)
                        Text(String(localized: "↓ \(Fmt.bytes(h.down))")).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                    }
                }
                if lab.hosts.count > 30 { Text("+\(lab.hosts.count - 30) more servers").font(.caption).foregroundStyle(.secondary) }
                if !lab.refused.isEmpty {
                    Divider().opacity(0.5)
                    Text("Blocked by the lab").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Array(Self.grouped(lab.refused).prefix(12).enumerated()), id: \.offset) { _, g in
                        HStack(spacing: 8) {
                            Image(systemName: "hand.raised.fill").foregroundStyle(.red).frame(width: 18)
                            Text(g.target).font(.caption.monospaced()).lineLimit(1)
                            Spacer()
                            Text(Self.reason(g.reason)).font(.caption).foregroundStyle(.secondary)
                            if g.count > 1 { Text("×\(g.count)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary) }
                        }
                    }
                }
                if !lab.dnsNames.isEmpty {
                    DisclosureGroup(String(localized: "Names it looked up (\(lab.dnsNames.count))")) {
                        Text(lab.dnsNames.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                }
            }
        }
    }

    private var httpCard: some View {
        let list = showAllHTTP ? lab.http : Array(lab.http.prefix(25))
        return Card {
            VStack(alignment: .leading, spacing: 6) {
                CardHeader(title: String(localized: "Web requests"), symbol: "arrow.left.arrow.right", tint: .indigo,
                           subtitle: String(localized: "\(lab.http.count) requests it made, in order"))
                ForEach(Array(list.enumerated()), id: \.offset) { _, r in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 8) {
                            Text(TR.time(r.t)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 62, alignment: .leading)
                            Text(r.method).font(.caption.monospaced().weight(.semibold)).foregroundStyle(r.method == "POST" || r.method == "PUT" ? .orange : .primary)
                                .frame(width: 52, alignment: .leading)
                            Text(r.host + r.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).help(r.host + r.path)
                            Spacer()
                            if let b = r.requestBytes, b > 0 { Text(String(localized: "↑ \(Fmt.bytes(Int64(b)))")).font(.caption2.monospacedDigit()).foregroundStyle(.orange) }
                            if let s = r.status { Text(String(s)).font(.caption.monospacedDigit()).foregroundStyle(s >= 400 ? .red : .secondary) }
                            if r.tls { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.tertiary) }
                        }
                        if let p = r.bodyPreview, !p.isEmpty {
                            Text(p).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(2).padding(.leading, 122)
                        }
                    }
                }
                if lab.http.count > 25 {
                    Button(showAllHTTP ? String(localized: "Show fewer") : String(localized: "Show all \(lab.http.count)")) { showAllHTTP.toggle() }.controlSize(.small)
                }
            }
        }
    }

    private var guestLogCard: some View {
        let list = showAllLog ? lab.guestEvents : Array(lab.guestEvents.filter { $0.kind != "spawn" }.prefix(20))
        let started = Array(Set(lab.guestEvents.filter { $0.kind == "spawn" }.compactMap { LabAI.spawnedName($0.text) })).sorted()
        return Card {
            VStack(alignment: .leading, spacing: 6) {
                CardHeader(title: String(localized: "The lab Mac's own log"), symbol: "text.page.fill", tint: .gray,
                           subtitle: String(localized: "Programs started, permission requests, login items, Gatekeeper and XProtect checks"))
                if !started.isEmpty {
                    Text("Started: \(started.prefix(20).joined(separator: ", "))").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(list.enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .top, spacing: 8) {
                        Text(TR.time(e.t)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 62, alignment: .leading)
                        Pill(text: Self.kind(e.kind), color: e.kind == "xprotect" || e.kind == "permission" ? .orange : .secondary)
                        Text(e.text).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2).help(e.text)
                    }
                }
                Button(showAllLog ? String(localized: "Show fewer") : String(localized: "Show all \(lab.guestEvents.count) lines")) { showAllLog.toggle() }.controlSize(.small)
            }
        }
    }

    private var executedCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                CardHeader(title: String(localized: "Programs that ran"), symbol: "terminal.fill", tint: .gray,
                           subtitle: lab.agentMode == "es" ? String(localized: "Recorded inside the lab Mac with Endpoint Security") : String(localized: "Recorded inside the lab Mac with fs_usage"))
                let own = lab.executed.filter { !$0.hasPrefix("/System/") && !$0.hasPrefix("/usr/") && !$0.hasPrefix("/bin/") && !$0.hasPrefix("/sbin/") }
                let apple = lab.executed.count - own.count
                ForEach(own.prefix(30), id: \.self) { p in
                    Text(InstallPaths.display(p)).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).help(p)
                }
                if apple > 0 { Text("+ \(apple) macOS programs").font(.caption).foregroundStyle(.tertiary) }
            }
        }
    }

    static func days(_ secs: Double) -> String {
        if secs < 86_400 { return String(localized: "\(Int(secs / 3600)) hours") }
        return String(localized: "\(Int(secs / 86_400)) days")
    }

    static func grouped(_ r: [LabRefusal]) -> [(target: String, reason: String, count: Int)] {
        var out: [(target: String, reason: String, count: Int)] = []
        for x in r {
            if let i = out.firstIndex(where: { $0.target == x.target && $0.reason == x.reason }) { out[i].count += 1 } else { out.append((x.target, x.reason, 1)) }
        }
        return out
    }

    static func reason(_ r: String) -> String {
        switch r {
        case "refusedMail": return String(localized: "mail sending")
        case "refusedLocal": return String(localized: "your home network")
        case "refusedRate": return String(localized: "too many new addresses")
        case "quicDropped": return String(localized: "QUIC (falls back to HTTPS)")
        default: return r
        }
    }

    static func kind(_ k: String) -> String {
        switch k {
        case "spawn": return String(localized: "Started")
        case "xprotect": return "XProtect"
        case "gatekeeper": return "Gatekeeper"
        case "loginItem": return String(localized: "Login item")
        case "permission": return String(localized: "Permission")
        case "sandbox": return String(localized: "Sandbox")
        default: return String(localized: "Trust")
        }
    }
}
