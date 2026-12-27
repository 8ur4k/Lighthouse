import SwiftUI

/// "PharOS Connect": the same page as in the settings of PharOS. Where the computers stand, which ones are known, which
/// ones are near, and which ones may not ask again.
struct ConnectView: View {
    private var app: AppModel { AppModel.shared }
    /// The computer that was moved last; the buttons beside the title move it on.
    @ViewState private var last = ""

    var body: some View {
        let c = app.connect
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: "PharOS Connect", subtitle: String(localized: "One mouse, one keyboard and one clipboard for the computers beside this one"),
                             symbol: AppSection.connect.symbol, tint: AppSection.connect.tint) {
                    if c.isRunning {
                        Toggle("On", isOn: Binding(get: { c.status.enabled }, set: { c.send(.enable, on: $0) })).toggleStyle(.switch).controlSize(.small)
                    }
                }
                if let error = c.actionError {
                    Card { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }
                switch c.state {
                case .notInstalled:
                    Card {
                        HStack {
                            Text("The service that shares mouse, keyboard and clipboard is not installed.").foregroundStyle(.secondary)
                            Spacer()
                            Button("Install") { Task { await c.install() } }.buttonStyle(.borderedProminent)
                        }
                    }
                case .installing, .connecting:
                    Card { HStack(spacing: 10) { ProgressView().controlSize(.small); Text(c.state.title).foregroundStyle(.secondary) } }
                case .failed(let message):
                    Card {
                        HStack {
                            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Spacer()
                            Button("Reinstall") { Task { await c.install() } }
                        }
                    }
                case .running:
                    if c.status.enabled { cards(c.status) } else {
                        Card { Text("Other computers cannot reach this Mac while it is off.").foregroundStyle(.secondary) }
                    }
                }
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 16)
        }
        .onAppear { if c.isRunning { c.send(.find) } }
    }

    @ViewBuilder private func cards(_ s: ConnectStatus) -> some View {
        if !s.known.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    CardHeader(title: String(localized: "Arrangement"), symbol: "rectangle.on.rectangle", tint: .pharos,
                               subtitle: String(localized: "Drag a computer to where it really stands. Both screens then show the lines 1 to 3: where they go on straight from one screen to the other, the pointer does too.")) {
                        if let d = s.known.first(where: { $0.id == last }) ?? s.known.first { nudges(d, s) }
                    }
                    ConnectTable(status: s) { last = $0 }
                    if let real = s.real {
                        Divider()
                        option(String(localized: "Real Screen Size"),
                               String(localized: "The screens stand beside each other as large as they really are. When off, only their pixels count. This applies to both computers."), real, .real)
                    }
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardHeader(title: String(localized: "My Computers"), symbol: "laptopcomputer", tint: .blue)
                    ForEach(s.known) { known($0) }
                }
            }
        }
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Computers Nearby"), symbol: "dot.radiowaves.left.and.right", tint: .teal,
                           subtitle: s.unreachable ? String(localized: "The computer does not answer.")
                               : s.declined.isEmpty ? nil : String(localized: "\(s.declined) declined the request.")) {
                    Button { app.connect.send(.find) } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help("Search Again")
                }
                if s.near.isEmpty && s.waiting.isEmpty {
                    Text("None found. Turn PharOS Connect on there too: in PharOS under Settings, on a Mac in Lighthouse. Both must be in the same network.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(s.waiting) { waiting($0) }
                ForEach(s.near.filter { n in !s.waiting.contains { $0.id == n.id } }) { d in
                    row(d) { Button("Connect") { app.connect.send(.ask, d.id) }.buttonStyle(.borderedProminent) }
                }
            }
        }
        if let speaker = s.speaker, let microphone = s.microphone, let follow = s.follow { sound(speaker, microphone, follow, s.hearing ?? false) }
        Card {
            VStack(alignment: .leading, spacing: 12) {
                option(String(localized: "Share Clipboard"), String(localized: "What is copied on one computer can be pasted on the other: text, pictures and files."),
                       s.clipboard, .clipboard)
                Divider()
                option(String(localized: "Stay awake while connected"),
                       String(localized: "On mains power this Mac does not sleep while one of my computers is on; only the screen turns off."), s.awake, .awake)
            }
        }
        if !s.blocked.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardHeader(title: String(localized: "Blocked Computers"), symbol: "hand.raised.fill", tint: .red, subtitle: String(localized: "They can no longer send requests."))
                    ForEach(s.blocked) { d in row(d) { Button("Unblock") { app.connect.send(.unblock, d.id) } } }
                }
            }
        }
    }

    private func sound(_ speaker: Bool, _ microphone: Bool, _ follow: Bool, _ hearing: Bool) -> some View {
        let c = app.connect
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Sound"), symbol: "hifispeaker.fill", tint: .pink,
                           subtitle: String(localized: "While they are connected, the speakers and microphones of the other computers appear in the sound settings of this Mac.")) {
                    if c.settingUpSound {
                        ProgressView().controlSize(.small)
                    } else if c.soundBuild == nil {
                        Button("Set Up…") { Task { await c.installSound() } }.buttonStyle(.borderedProminent)
                    } else if c.soundUpdateAvailable {
                        Button("Update…") { Task { await c.installSound() } }.buttonStyle(.borderedProminent)
                    } else {
                        Menu { Button("Remove…", role: .destructive) { Task { await c.removeSound() } } } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    }
                }
                if c.soundBuild != nil {
                    option(String(localized: "Use the Main Computer's Sound"),
                           String(localized: "When another computer connects to this Mac, sound plays on its speakers and apps hear its microphone. Another device can be chosen at any time."), follow, .follow)
                    Divider()
                }
                option(String(localized: "Share Speakers"), String(localized: "The other computers can play their sound on this Mac."), speaker, .speaker)
                Divider()
                option(String(localized: "Share Microphone"), String(localized: "Apps on the other computers can use the microphone of this Mac, except while it is locked."), microphone, .microphone)
                if microphone && !hearing {
                    HStack {
                        Label("macOS does not let the service use the microphone yet.", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                        Spacer()
                        Button("Allow…") { c.send(.hearing) }
                    }
                }
            }
        }
    }

    /// Less than a millimetre at a time.
    private func nudges(_ d: ConnectStatus.Device, _ s: ConnectStatus) -> some View {
        let upright = d.side.isVertical, step = max(1, upright ? s.height / 500 : s.width / 800)
        return HStack(spacing: 6) {
            ForEach([-step, step], id: \.self) { by in
                Button {
                    let (side, offset) = ConnectTable.settle(d, ConnectTable.frame(d, s).offsetBy(dx: upright ? 0 : CGFloat(by), dy: upright ? CGFloat(by) : 0), s)
                    app.connect.place(d.id, side, offset)
                    app.connect.mark(d.id, side, offset)
                } label: { Image(systemName: upright ? (by < 0 ? "chevron.up" : "chevron.down") : (by < 0 ? "chevron.left" : "chevron.right")).frame(width: 14, height: 14) }
                    .buttonRepeatBehavior(.enabled).help("Move a Little")
            }
        }
    }

    private func option(_ title: String, _ about: String, _ on: Bool, _ r: ConnectRequest) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { app.connect.send(r, on: $0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.small)
    }

    private func row<Buttons: View>(_ d: ConnectStatus.Device, _ about: String = "", @ViewBuilder _ buttons: () -> Buttons) -> some View {
        HStack(spacing: 12) {
            Image(systemName: d.symbol).font(.title3).foregroundStyle(d.linked ? Color.pharos : .secondary).frame(width: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(d.name).lineLimit(1)
                if !about.isEmpty { Text(about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            buttons()
        }
    }

    private func known(_ d: ConnectStatus.Device) -> some View {
        row(d, d.linked && d.online ? String(localized: "Connected") : d.online ? String(localized: "Push the pointer against an edge of the screen to connect.") : String(localized: "Not reachable")) {
            if d.online { Button(d.linked ? String(localized: "Disconnect") : String(localized: "Connect")) { app.connect.send(d.linked ? .unlink : .link, d.id) } }
            Menu {
                Button("Forget This Computer") { app.connect.send(.forget, d.id) }
                Button("Block", role: .destructive) { app.connect.send(.block, d.id) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }

    private func waiting(_ d: ConnectStatus.Device) -> some View {
        row(d, String(localized: "It shows the same code: \(d.code.prefix(3) + " " + d.code.suffix(3))")) {
            if d.asksUs {
                Button("Block") { app.connect.send(.block, d.id) }
                Button("Decline") { app.connect.send(.reject, d.id) }
                Button("Accept") { app.connect.send(.accept, d.id) }.buttonStyle(.borderedProminent)
            } else {
                Button("Cancel") { app.connect.send(.reject, d.id) }
            }
        }
    }
}

private extension ConnectStatus.Device {
    var symbol: String { kind == "mac" ? "macbook" : "laptopcomputer" }
}

/// The computers as they stand: this one in the middle, the others can be moved around it.
private struct ConnectTable: View {
    var status: ConnectStatus
    var moved: (String) -> Void
    /// What is held already stands where it would stay.
    @ViewState private var held: ConnectStatus.Device?

    private struct Lay { var scale: CGFloat; var corner: CGPoint }
    static func frame(_ d: ConnectStatus.Device, _ s: ConnectStatus) -> CGRect {
        CGRect(x: d.side == .left ? -d.width : d.side == .right ? s.width : d.offset,
               y: d.side == .top ? -d.height : d.side == .bottom ? s.height : d.offset, width: d.width, height: d.height)
    }

    /// Everything is seen, and there is room to move a computer to another side.
    private func lay(_ size: CGSize) -> Lay {
        let all = status.known.reduce(CGRect(x: 0, y: 0, width: status.width, height: status.height)) { $0.union(Self.frame($1, status)) }
        let wide = CGFloat(status.known.map(\.width).max() ?? 0), high = CGFloat(status.known.map(\.height).max() ?? 0)
        let scale = min(size.width / max(all.width, CGFloat(status.width) + 2 * wide), size.height / max(all.height, CGFloat(status.height) + 2 * high)) * 0.94
        return Lay(scale: scale, corner: CGPoint(x: size.width / 2 - all.midX * scale, y: size.height / 2 - all.midY * scale))
    }

    var body: some View {
        GeometryReader { g in
            let l = lay(g.size)
            ZStack(alignment: .topLeading) {
                box(status.name, "desktopcomputer", CGRect(x: 0, y: 0, width: status.width, height: status.height), l, mine: true, faint: false)
                ForEach(status.known) { d in
                    let isHeld = held?.id == d.id
                    box(d.name, d.symbol, Self.frame(isHeld ? held! : d, status), l, mine: false, faint: !d.online)
                        .zIndex(isHeld ? 1 : 0)
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { v in
                                var h = d
                                (h.side, h.offset) = Self.settle(d, Self.frame(d, status).offsetBy(dx: v.translation.width / l.scale, dy: v.translation.height / l.scale), status)
                                guard h != held else { return }
                                held = h
                                AppModel.shared.connect.mark(h.id, h.side, h.offset)
                            }
                            .onEnded { _ in
                                guard let h = held else { return }
                                moved(h.id)
                                withAnimation(.spring(duration: 0.25)) {
                                    held = nil
                                    AppModel.shared.connect.place(h.id, h.side, h.offset)
                                }
                            })
                }
            }
        }
        .frame(height: 250)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.22)))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .environment(\.layoutDirection, .leftToRight)
    }

    private func box(_ name: String, _ symbol: String, _ r: CGRect, _ l: Lay, mine: Bool, faint: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.title3)
            Text(name).font(.caption.weight(.medium)).lineLimit(1).padding(.horizontal, 6)
        }
        .foregroundStyle(.white)
        .frame(width: r.width * l.scale - 3, height: r.height * l.scale - 3)
        .background(RoundedRectangle(cornerRadius: 7).fill(mine ? AnyShapeStyle(Color.pharos.gradient) : AnyShapeStyle(Color.white.opacity(0.16))))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.25)))
        .opacity(faint ? 0.5 : 1)
        .help(name)
        .offset(x: l.corner.x + r.minX * l.scale + 1.5, y: l.corner.y + r.minY * l.scale + 1.5)
    }

    /// It goes to the edge it is nearest to. At least a quarter of the smaller edge touches, and nobody stands on another one.
    static func settle(_ d: ConnectStatus.Device, _ r: CGRect, _ status: ConnectStatus) -> (ConnectSide, Int) {
        let w = CGFloat(status.width), h = CGFloat(status.height)
        // How far it reaches over each edge.
        let over: [(ConnectSide, CGFloat)] = [(.left, r.maxX), (.right, w - r.minX), (.top, r.maxY), (.bottom, h - r.minY)]
        let side = over.min { $0.1 < $1.1 }!.0
        let ours = side.isVertical ? h : w, its = side.isVertical ? r.height : r.width, touch = min(ours, its) / 4
        var at = side.isVertical ? r.minY : r.minX
        for o in status.known where o.id != d.id && o.side == side {
            let from = CGFloat(o.offset), long = CGFloat(side.isVertical ? o.height : o.width)
            if at + its <= from || at >= from + long { continue }
            at = at + its / 2 < from + long / 2 ? from - its : from + long
        }
        return (side, Int(max(touch - its, min(ours - touch, at))))
    }
}
