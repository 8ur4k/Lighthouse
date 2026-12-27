import AVFoundation
import CoreAudio
import CryptoKit
import LighthouseFlow
import LighthouseKit

/// The speakers and microphones of linked computers, for the apps here, and ours for them. The sound does not take the line
/// of the mouse: it goes as UDP straight to the same part of the other computer; share.c in PharOS describes the packets. The
/// devices themselves are made by the plug-in of Core Audio (Drivers/ConnectAudio.c), which asks nobody but this service.
///
/// Our camera goes the same way, see Camera.swift.
///
/// Everything happens on a queue of its own, because Core Audio may take its time to begin and the mouse must not wait.
final class Sound {
    private enum Kind: UInt8 { case sound = 1, voice, wish, picture }
    /// Whoever wants our microphone says so again and again; when that ends it is closed, whatever happened over there.
    private enum Pause { static let again = 0.4, forgotten = 1.5, silent = 2.0 }

    /// Once it was there it stays, because the numbers of its packets must never begin again with the same key.
    private final class Guest {
        let slot: Int
        var share: Share
        var here = true
        var sent: [UInt64] = [0, 0, 0, 0, 0], got: [UInt64] = [0, 0, 0, 0, 0]
        /// The last number the plug-in gave to a block for its speakers.
        var played: UInt64 = 0
        /// An app here uses its microphone.
        var listens = false
        /// What it wants of ours, and when it last said so.
        var wants = Gives()
        var wished = 0.0, wantsUs = 0.0, soundsAt = 0.0
        var playback: OpaquePointer?, playsOn: AudioDeviceID?
        var capture: OpaquePointer?, hearsWith: AudioDeviceID?
        init(slot: Int, share: Share) { self.slot = slot; self.share = share }
    }

    private let queue = DispatchQueue(label: "connect.sound", qos: .userInteractive)
    private let center: Center
    private var guests: [Guest] = []
    private var given = Gives()
    private var socket: Int32 = -1
    private var source: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var plug: Plug?
    private var camera: Camera?
    /// Our own devices, also while one of another computer is chosen.
    private var speaker = "", microphone = ""
    /// What a leading computer has taken over, and what was chosen before.
    private var taken: [Bool: (ours: String, before: String)] = [:]

    init(center: Center) { self.center = center }

    func start() {
        center.shared = { [unowned self] shares, given in queue.async { [self] in heard(shares, given) } }
        queue.async { [self] in
            socket = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
            var a = Net.address(in_addr(), 0), n = socklen_t(MemoryLayout<sockaddr_in>.size)
            guard socket >= 0, Net.with(a, { bind(socket, $0, $1) }) == 0,
                  withUnsafeMutablePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &n) } }) == 0 else { return }
            _ = fcntl(socket, F_SETFL, O_NONBLOCK)
            _ = fcntl(socket, F_SETFD, FD_CLOEXEC)
            Net.set(socket, IPPROTO_IP, IP_TOS, 0xb8)
            Net.set(socket, SOL_SOCKET, SO_NET_SERVICE_TYPE, NET_SERVICE_TYPE_VO)
            let s = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
            s.setEventHandler { [unowned self] in arrived() }
            s.resume()
            source = s
            for what in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices, kAudioHardwarePropertyPlugInList, kAudioHardwarePropertyServiceRestarted] {
                Audio.listen(what, queue) { [unowned self] in devicesChanged() }
            }
            // A camera may come and go.
            for what in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
                NotificationCenter.default.addObserver(forName: what, object: nil, queue: nil) { [unowned self] _ in look() }
            }
            devicesChanged()
            let port = UInt16(bigEndian: a.sin_port), salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            center.queue.async { [center] in center.listens(port: port, salt: salt) }
        }
    }

    func close() {
        queue.sync {
            heard([], [])
            plug?.end()
        }
    }

    /// The permission to use the microphone or the camera may have changed.
    func look() { queue.async { [self] in devicesChanged() } }

    // MARK: Who is there

    private func heard(_ shares: [Share], _ given: Gives) {
        self.given = given
        for g in guests { g.here = false }
        for s in shares {
            guard let g = guests.first(where: { $0.share.id == s.id }) else {
                if guests.count < 16 { guests.append(Guest(slot: guests.count, share: s)) }
                continue
            }
            if g.share.receive != s.receive { g.got = [0, 0, 0, 0, 0] }        // it has begun anew
            g.share = s
            g.here = true
        }
        for g in guests where !g.here { g.wantsUs = 0; g.wants = []; g.soundsAt = 0; g.listens = false }
        show()
        beat()
    }

    private static func uid(_ s: Share, output: Bool) -> String { "io.lighthouse.connect.\(id(s)).\(output ? "speaker" : "microphone")" }
    private static func id(_ s: Share) -> String { s.id.prefix(8).map { String(format: "%02x", $0) }.joined() }
    private static func isOurs(_ uid: String) -> Bool { uid.hasPrefix("io.lighthouse.connect.") }

    /// The devices of those who are linked now.
    private func show() {
        let here = guests.filter(\.here)
        let leader = here.first { $0.share.leads }
        // What goes gives its place back first, else macOS chooses for itself.
        for output in [true, false] {
            guard let t = taken[output] else { continue }
            if let leader, leader.share.gives.contains(output ? .speaker : .microphone), Self.uid(leader.share, output: output) == t.ours { continue }
            if Audio.uid(Audio.chosen(output: output)) == t.ours, let d = Audio.device(t.before) { Audio.choose(d, output: output) }
            taken[output] = nil
        }
        if here.isEmpty, plug == nil { return }
        if plug == nil {
            plug = Plug(queue: queue, over: { [unowned self] in
                plug = nil
                for g in guests { g.listens = false }
                // Core Audio has begun again; it needs a moment.
                queue.asyncAfter(deadline: .now() + 1) { [self] in if guests.contains(where: \.here) { show() } }
            }, used: { [unowned self] slot, _, microphone in
                guard let g = guests.first(where: { $0.slot == slot }) else { return }
                g.listens = microphone && g.here
                beat()
            }, sound: { [unowned self] slot, number, blocks in
                guard let g = guests.first(where: { $0.slot == slot }), g.here else { return }
                // The plug-in counts anew when Core Audio does, we must not.
                g.sent[1] += number > g.played && number - g.played < 10_000 ? number - g.played : UInt64(FlowSkippedBlocks)
                g.played = number
                post(g, .sound, g.sent[1], blocks)
            })
        }
        plug?.show(here.map { g in
            let clean = g.share.name.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
            return "\(g.slot)\t\(Self.id(g.share))\t\(g.share.gives.contains(.speaker) ? String(localized: "\(clean) Speakers") : "")\t\(g.share.gives.contains(.microphone) ? String(localized: "\(clean) Microphone") : "")\n"
        }.joined())
    }

    // MARK: Devices of this Mac

    private func devicesChanged() {
        // The plug-in may have been installed just now.
        if plug == nil, guests.contains(where: \.here) { show() }
        for output in [true, false] {
            let now = Audio.uid(Audio.chosen(output: output))
            if !now.isEmpty, !Self.isOurs(now) { if output { speaker = now } else { microphone = now } }
        }
        // Whoever leads brings its speakers and microphone along; what is chosen by hand afterwards stays.
        if let leader = guests.first(where: { $0.here && $0.share.leads }) {
            for output in [true, false] where taken[output] == nil && leader.share.gives.contains(output ? .speaker : .microphone) {
                let uid = Self.uid(leader.share, output: output)
                guard let d = Audio.device(uid) else { continue }
                taken[output] = (uid, output ? speaker : microphone)
                Audio.choose(d, output: output)
            }
        }
        for g in guests {
            // The real device may be another one now.
            if let p = g.playback, own(output: true) != g.playsOn { playback_stop(p); g.playback = nil }
            if let c = g.capture, own(output: false) != g.hearsWith { capture_stop(c); g.capture = nil }
        }
        beat()
        var has = Gives()
        if own(output: true) != nil { has.insert(.speaker) }
        if own(output: false) != nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { has.insert(.microphone) }
        if Camera.chosen() != nil, AVCaptureDevice.authorizationStatus(for: .video) == .authorized { has.insert(.camera) }
        center.queue.async { [center] in center.there(has) }
    }

    /// The real device that is chosen, or was before one of another computer was.
    private func own(output: Bool) -> AudioDeviceID? {
        if let d = Audio.device(output ? speaker : microphone) { return d }
        let all = Audio.devices().filter { !Self.isOurs(Audio.uid($0)) && Audio.has($0, output: output) }
        return all.first { Audio.isBuiltIn($0) } ?? all.first
    }

    // MARK: Packets

    /// Beside what is wanted: no picture comes out of the pieces over there.
    private static let whole = 64

    private func post(_ g: Guest, _ kind: Kind, _ number: UInt64, _ data: Data) {
        // Each kind counts for itself, so the kind belongs to the nonce.
        guard let nonce = try? Noise.nonce(UInt64(kind.rawValue) << 56 | number), let box = try? ChaChaPoly.seal(data, using: g.share.send, nonce: nonce) else { return }
        let packet = Data([kind.rawValue]) + withUnsafeBytes(of: number.bigEndian) { Data($0) } + box.ciphertext + box.tag
        _ = packet.withUnsafeBytes { raw in Net.with(Net.address(in_addr(s_addr: g.share.address), g.share.port)) { sendto(socket, raw.baseAddress, raw.count, 0, $0, $1) } }
    }

    private func arrived() {
        var buffer = [UInt8](repeating: 0, count: 2048)
        var from = sockaddr_in()
        while true {
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(socket, &buffer, buffer.count, 0, $0, &size) } }
            guard n > 0 else { return }
            guard n >= 26, let kind = Kind(rawValue: buffer[0]), let g = guests.first(where: { $0.here && $0.share.address == from.sin_addr.s_addr && $0.share.port == UInt16(bigEndian: from.sin_port) }) else { continue }
            let number = buffer[1..<9].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }, k = Int(kind.rawValue)
            // No old packet counts; sound may overtake itself a little.
            guard number >> 56 == 0, number + (kind == .wish ? 0 : 64) > g.got[k], let nonce = try? Noise.nonce(UInt64(k) << 56 | number),
                  let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: buffer[9..<(n - 16)], tag: buffer[(n - 16)..<n]), let plain = try? ChaChaPoly.open(box, using: g.share.receive) else { continue }
            g.got[k] = max(g.got[k], number)
            let now = ProcessInfo.processInfo.systemUptime
            switch kind {
            case .wish:
                let said = Int(plain[plain.startIndex]), wants = Gives(rawValue: said).intersection([.microphone, .camera]), was = g.wants
                g.wants = wants
                g.wantsUs = now
                if said & Self.whole != 0 { camera?.whole() }
                if was != wants { beat() }
            case .sound where plain.count == 2 * Int(FlowBlockBytes):
                let was = g.soundsAt > 0
                g.soundsAt = now
                if !was { beat() }
                if let p = g.playback { plain.withUnsafeBytes { playback_feed(p, number, $0.baseAddress!) } }
            case .voice where plain.count == 2 * Int(FlowBlockBytes): plug?.voice(g.slot, number, plain)
            default: break
            }
        }
    }

    /// What begins and ends by itself; the clock runs only while something does.
    private func beat() {
        let now = ProcessInfo.processInfo.systemUptime
        var busy = false
        for g in guests {
            if g.soundsAt > 0, now > g.soundsAt + Pause.silent { g.soundsAt = 0 }
            if g.wantsUs > 0, now > g.wantsUs + Pause.forgotten { g.wantsUs = 0; g.wants = [] }
            let plays = g.soundsAt > 0 && given.contains(.speaker), hears = g.wants.contains(.microphone) && given.contains(.microphone)
            if plays, g.playback == nil, let d = own(output: true) { g.playback = playback_start(d); g.playsOn = d }
            if !plays, let p = g.playback { playback_stop(p); g.playback = nil }
            if hears, g.capture == nil, let d = own(output: false) {
                g.hearsWith = d
                g.sent[2] += UInt64(FlowSkippedBlocks)
                g.capture = capture_start(d, queue) { [unowned self, unowned g] blocks in
                    g.sent[2] += 1
                    post(g, .voice, g.sent[2], Data(bytes: blocks, count: 2 * Int(FlowBlockBytes)))
                }
            }
            if !hears, let c = g.capture { capture_stop(c); g.capture = nil }
            if g.listens, now >= g.wished + Pause.again - 0.05 { g.sent[3] += 1; g.wished = now; post(g, .wish, g.sent[3], Data([UInt8(Gives.microphone.rawValue)])) }
            if !g.listens, g.wished > 0 { g.sent[3] += 1; g.wished = 0; if g.here { post(g, .wish, g.sent[3], Data([0])) } }
            busy = busy || plays || hears || g.listens
        }
        let films = given.contains(.camera) && guests.contains { $0.wants.contains(.camera) }
        if films, camera == nil {
            camera = Camera { [weak self] pieces in
                self?.queue.async { [weak self] in
                    guard let self, camera != nil else { return }
                    for g in guests where g.here && g.wants.contains(.camera) {
                        for p in pieces { g.sent[4] += 1; post(g, .picture, g.sent[4], p) }
                    }
                }
            }
        }
        if !films { camera?.end(); camera = nil }
        busy = busy || films
        guard busy != (timer != nil) else { return }
        guard busy else { timer?.cancel(); timer = nil; return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + Pause.again / 2, repeating: Pause.again / 2, leeway: .milliseconds(20))
        t.setEventHandler { [unowned self] in beat() }
        t.resume()
        timer = t
    }
}

/// The connection to the plug-in inside Core Audio; what is said on it stands at the top of Drivers/ConnectAudio.c.
private final class Plug {
    private enum Word: UInt8 { case devices = 1, voice, used, sound }
    private let queue: DispatchQueue
    private let over: () -> Void, used: (Int, Bool, Bool) -> Void, sound: (Int, UInt64, Data) -> Void
    private var fd: Int32 = -1
    private var reader: DispatchSourceRead?
    private var input = Data()
    private var isOver = false

    /// Nothing when the plug-in is not installed.
    init?(queue: DispatchQueue, over: @escaping () -> Void, used: @escaping (Int, Bool, Bool) -> Void, sound: @escaping (Int, UInt64, Data) -> Void) {
        self.queue = queue; self.over = over; self.used = used; self.sound = sound
        guard let plugIn = Audio.plugIn(Connect.soundID) else { return nil }
        let door = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(door) }
        var a = Net.address(in_addr(s_addr: UInt32(0x7f000001).bigEndian), 0), n = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard door >= 0, Net.with(a, { bind(door, $0, $1) }) == 0, listen(door, 4) == 0,
              withUnsafeMutablePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(door, $0, &n) } }) == 0 else { return nil }
        // Whoever comes in has to know the number, and only Core Audio was told.
        let ticket = UInt64.random(in: 1 ..< 1 << 47) << 16 | UInt64(UInt16(bigEndian: a.sin_port))
        guard Audio.tell(plugIn, ticket) else { return nil }
        for _ in 0..<4 {
            var p = pollfd(fd: door, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 1000) == 1 else { return nil }
            let c = accept(door, nil, nil)
            var limit = timeval(tv_sec: 1, tv_usec: 0), said: UInt64 = 0
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            if recv(c, &said, 8, MSG_WAITALL) == 8, said == ticket { fd = c; break }
            Darwin.close(c)
        }
        guard fd >= 0 else { return nil }
        Net.prepare(fd)
        let r = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        r.setEventHandler { [unowned self] in readable() }
        r.setCancelHandler { [fd] in Darwin.close(fd) }
        r.resume()
        reader = r
    }

    func end() {
        guard !isOver else { return }
        isOver = true
        reader?.cancel()
    }

    func show(_ text: String) { send(.devices, Data(text.utf8)) }
    func voice(_ slot: Int, _ number: UInt64, _ blocks: Data) {
        send(.voice, Data([UInt8(slot)]) + withUnsafeBytes(of: number.littleEndian) { Data($0) } + blocks)
    }
    /// Core Audio on the same Mac takes it at once; if it does not, it hangs, and half a message would confuse it.
    private func send(_ word: Word, _ data: Data) {
        guard !isOver else { return }
        let m = Data([UInt8(data.count & 255), UInt8(data.count >> 8), word.rawValue]) + data
        if m.withUnsafeBytes({ Darwin.send(fd, $0.baseAddress, $0.count, 0) }) != m.count { end(); queue.async(execute: over) }
    }

    private func readable() {
        var part = [UInt8](repeating: 0, count: 65536)
        let n = recv(fd, &part, part.count, 0)
        guard n > 0 else {
            if n == 0 || errno != EAGAIN, !isOver { end(); over() }
            return
        }
        input += part[0..<n]
        while input.count >= 3 {
            let b = input.startIndex, size = Int(input[b]) | Int(input[b + 1]) << 8
            guard input.count >= size + 3 else { return }
            let word = Word(rawValue: input[b + 2]), m = Data(input.dropFirst(3).prefix(size))
            input = Data(input.dropFirst(size + 3))
            switch word {
            case .used where size == 3: used(Int(m[0]), m[1] != 0, m[2] != 0)
            case .sound where size > 9: sound(Int(m[0]), m[1..<9].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }, Data(m.dropFirst(9)))
            default: break
            }
        }
    }
}

/// The few things of Core Audio that are needed here.
private enum Audio {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static func address(_ what: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: what, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func listen(_ what: AudioObjectPropertySelector, _ queue: DispatchQueue, _ f: @escaping () -> Void) {
        var a = address(what)
        AudioObjectAddPropertyListenerBlock(system, &a, queue) { _, _ in f() }
    }
    private static func number(_ o: AudioObjectID, _ what: AudioObjectPropertySelector) -> UInt32 {
        var a = address(what), v: UInt32 = 0, n = UInt32(4)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v) == noErr ? v : 0
    }
    private static func find(_ text: String, _ what: AudioObjectPropertySelector) -> AudioObjectID? {
        var a = address(what), v = AudioObjectID(0), n = UInt32(4)
        let e = withUnsafePointer(to: text as CFString) { AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<CFString>.size), $0, &n, &v) }
        return e == noErr && v != 0 ? v : nil
    }
    static func plugIn(_ bundle: String) -> AudioObjectID? { find(bundle, kAudioHardwarePropertyTranslateBundleIDToPlugIn) }
    static func device(_ uid: String) -> AudioDeviceID? { uid.isEmpty ? nil : find(uid, kAudioHardwarePropertyTranslateUIDToDevice) }
    static func uid(_ d: AudioDeviceID) -> String {
        var a = address(kAudioDevicePropertyDeviceUID), v: Unmanaged<CFString>?, n = UInt32(MemoryLayout<CFString>.size)
        return d != 0 && AudioObjectGetPropertyData(d, &a, 0, nil, &n, &v) == noErr ? v?.takeRetainedValue() as String? ?? "" : ""
    }
    static func devices() -> [AudioDeviceID] {
        var a = address(kAudioHardwarePropertyDevices), n = UInt32(0)
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &n) == noErr else { return [] }
        var all = [AudioDeviceID](repeating: 0, count: Int(n) / 4)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &n, &all) == noErr else { return [] }
        return Array(all.prefix(Int(n) / 4))
    }
    static func has(_ d: AudioDeviceID, output: Bool) -> Bool {
        var a = address(kAudioDevicePropertyStreams, output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput), n = UInt32(0)
        return AudioObjectGetPropertyDataSize(d, &a, 0, nil, &n) == noErr && n > 0
    }
    static func isBuiltIn(_ d: AudioDeviceID) -> Bool { number(d, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn }
    static func chosen(output: Bool) -> AudioDeviceID { number(system, output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice) }
    static func choose(_ d: AudioDeviceID, output: Bool) {
        var a = address(output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice), v = d
        AudioObjectSetPropertyData(system, &a, 0, nil, 4, &v)
    }
    /// The plug-in's own property 'port'.
    static func tell(_ plugIn: AudioObjectID, _ ticket: UInt64) -> Bool {
        var a = address(0x706f7274)
        return withUnsafePointer(to: NSNumber(value: Int64(ticket)) as CFPropertyList) { AudioObjectSetPropertyData(plugIn, &a, 0, nil, UInt32(MemoryLayout<CFPropertyList>.size), $0) == noErr }
    }
}
