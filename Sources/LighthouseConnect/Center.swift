import CryptoKit
import Foundation
import LighthouseKit
import Network

/// A computer that was accepted once.
final class Peer {
    let id: Data
    var name: String
    var kind: String
    var side = ConnectSide.right
    var offset = 0
    /// Its screen, in its own pixels, and how many of them are a metre; 0: unknown.
    var width = 1920, height = 1080, density = 0
    /// How often somebody switched whether real sizes count between the two; odd: they do not.
    var turns = 0
    var address = in_addr()
    /// Not 0: linked, the pointer goes over the edge without resistance.
    var session: UInt64 = 0
    var line: Line?
    /// It has linked us, so its speakers and microphone are meant to be ours too.
    var leads = false
    /// Where its part for sound listens (0: nobody is logged in there), what its keys are made with, what others may use.
    var sharePort: UInt16 = 0, shareSalt = Data(), gives = Gives()
    init(id: Data, name: String, kind: String) { self.id = id; self.name = name; self.kind = kind }
}

/// The devices of a computer that others may use; the numbers go over the wire.
struct Gives: OptionSet, Equatable {
    let rawValue: Int
    static let speaker = Gives(rawValue: 1), microphone = Gives(rawValue: 2), camera = Gives(rawValue: 4)
}

/// A linked computer, as `Sound` needs to know it.
struct Share: Equatable {
    var id: Data
    var name: String
    var address: UInt32, port: UInt16
    var send: SymmetricKey, receive: SymmetricKey
    var gives: Gives
    var leads: Bool
}

/// What the other computer sends: files that wait for somebody to take them.
struct Incoming {
    var peer: Data
    var token: String
    /// "clip" (what was copied, one file for each form), "clipfiles", "drag"
    var kind: String
    var bytes: UInt64
    var count: Int
    var name: String
    /// What the first of them looks like (PNG).
    var picture: Data?
}

/// Finds the other computers, keeps the lines to them and knows who is linked with whom: the counterpart of
/// pharos-connect.c, which describes the words. Everything happens on `queue`.
final class Center {
    struct Settings: Codable {
        struct Known: Codable { var id: Data; var name, kind: String; var side: ConnectSide; var offset, width, height: Int; var density, turns: Int?; var address: UInt32 }
        struct Blocked: Codable { var id: Data; var name, kind: String }
        var enabled = true
        var clipboard = true
        /// A portable Mac beside another computer goes to sleep first; a desktop decides for itself.
        var awake = Power.hasBattery
        /// The devices the others may not use, and whether a computer that links this Mac brings its own along.
        var keeps: Int?
        var follow: Bool?
        var known: [Known] = []
        var blocked: [Blocked] = []
    }
    private struct Near { var id: Data; var name, kind: String; var address: in_addr }

    static let work = DispatchQueue(label: "connect.center", qos: .userInteractive)
    let queue = Center.work
    let hands: Hands
    private(set) var settings = Settings()
    private let secret: Curve25519.KeyAgreement.PrivateKey
    private var myID: Data { secret.publicKey.rawRepresentation }
    private let name: String
    private var width = 1920, height = 1080, density = 0
    private var peers: [Peer] = []
    private var near: [Near] = []
    private var lines: [Line] = []
    /// Files that are announced or already here, but not both.
    private var wanted: [String: (URL, (UInt64) -> Void, (Bool) -> Void)] = [:]
    private var arrived: [String: Line] = [:]
    /// Whose mouse moves here now / where our mouse is now.
    private(set) var guest: Peer?, host: Peer?
    private var pushedPeer: Peer?
    /// Our mouse has come home from there last; files may follow it.
    private weak var bringer: Peer?
    private var tcp: DispatchSourceRead?, udp: DispatchSourceRead?
    private var udpSocket: Int32 = -1
    private var monitor: NWPathMonitor?
    private var searchRound = 0, searchStep = 0
    private var beat: DispatchSourceTimer?

    /// What became of our last question.
    private var declined = "", unreachable = false

    // All of these are called on `queue`.
    var changed: ((ConnectStatus) -> Void)?
    var cameIn: ((ConnectSide, Int) -> Void)?
    var wentOut: (() -> Void)?
    /// Our mouse is back; no place: the line is gone.
    var cameBack: ((ConnectSide, Int?) -> Void)?
    var pushed: ((ConnectSide, Int, Int) -> Void)?
    /// Somebody arranges the screens: the lines 1 to 3 belong here.
    var marked: ((ConnectSide, [Int]) -> Void)?
    var incoming: ((Incoming) -> Void)?
    var dropped: ((String) -> Void)?
    /// The guest has gone home and taken these files along: the drag here has to end. None: they were its own.
    var tookFiles: (([URL], Peer) -> Void)?
    private var picture = (token: "", png: Data())
    /// Who is linked, for the sound, and which of our devices they may use now.
    var shared: (([Share], Gives) -> Void)?
    /// Where our part for sound listens, and what its keys are made with.
    private var media = (port: UInt16(0), salt: Data())
    /// Which devices there are; a locked Mac lends only its speakers.
    private var has = Gives(), locked = false

    init(hands: Hands, name: String) {
        self.hands = hands
        self.name = name
        let fm = FileManager.default
        try? fm.createDirectory(at: Connect.supportDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let d = try? Data(contentsOf: Connect.keyURL), let k = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: d) {
            secret = k
        } else {
            secret = .init()
            fm.createFile(atPath: Connect.keyURL.path, contents: secret.rawRepresentation, attributes: [.posixPermissions: 0o600])
        }
        if let d = try? Data(contentsOf: Connect.configURL), let s = try? JSONDecoder().decode(Settings.self, from: d) { settings = s }
        peers = settings.known.map {
            let p = Peer(id: $0.id, name: $0.name, kind: $0.kind)
            p.side = $0.side; p.offset = $0.offset; p.width = $0.width; p.height = $0.height; p.density = $0.density ?? 0; p.turns = $0.turns ?? 0; p.address.s_addr = $0.address
            return p
        }
    }

    private func save() {
        settings.known = peers.map { .init(id: $0.id, name: $0.name, kind: $0.kind, side: $0.side, offset: $0.offset, width: $0.width, height: $0.height, density: $0.density, turns: $0.turns, address: $0.address.s_addr) }
        if let d = try? JSONEncoder().encode(settings) { try? d.write(to: Connect.configURL, options: .atomic) }
        tell()
    }

    private static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
    private static func data(_ hex: String, _ bytes: Int = 32) -> Data? {
        guard hex.count == 2 * bytes else { return nil }
        var out = Data(), rest = Substring(hex)
        while !rest.isEmpty {
            guard let b = UInt8(rest.prefix(2), radix: 16) else { return nil }
            out.append(b)
            rest = rest.dropFirst(2)
        }
        return out
    }
    /// A name from outside: one line, not endless.
    private static func tidy(_ s: some StringProtocol) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.properties.generalCategory != .control }).prefix(63)).trimmingCharacters(in: .whitespaces)
    }

    private func online(_ p: Peer) -> Bool { p.line != nil }
    private func peer(_ id: Data) -> Peer? { peers.first { $0.id == id } }
    private func isBlocked(_ id: Data) -> Bool { settings.blocked.contains { $0.id == id } }

    func status() -> ConnectStatus {
        var s = ConnectStatus()
        s.build = Connect.serviceBuild
        s.name = name
        s.enabled = settings.enabled
        s.clipboard = settings.clipboard
        s.awake = settings.awake
        s.speaker = !keeps.contains(.speaker); s.microphone = !keeps.contains(.microphone); s.camera = !keeps.contains(.camera); s.follow = settings.follow ?? true
        s.real = peers.allSatisfy { $0.turns % 2 == 0 }
        s.declined = declined
        s.unreachable = unreachable
        s.accessibility = hands.isAllowed
        s.width = width; s.height = height
        s.known = peers.map {
            var d = ConnectStatus.Device(id: Self.hex($0.id), name: $0.name, kind: $0.kind)
            d.online = online($0); d.linked = $0.session != 0
            d.side = $0.side; d.offset = $0.offset; d.width = length($0, .top); d.height = length($0, .left)
            return d
        }
        s.near = near.map { .init(id: Self.hex($0.id), name: $0.name, kind: $0.kind) }
        s.blocked = settings.blocked.map { .init(id: Self.hex($0.id), name: $0.name, kind: $0.kind) }
        s.waiting = lines.filter { !$0.code.isEmpty }.map {
            var d = ConnectStatus.Device(id: Self.hex($0.noise.theirID), name: $0.name, kind: $0.kind)
            d.code = $0.code; d.asksUs = $0.asked
            return d
        }
        return s
    }
    func tell() { tellSound(); changed?(status()) }

    // MARK: On and off

    /// The network is used only while it is on.
    func turn() {
        guard settings.enabled != (tcp != nil) else { return }
        guard settings.enabled else {
            for p in peers { p.session = 0 }
            for l in lines { l.end() }
            tcp?.cancel(); udp?.cancel(); monitor?.cancel()
            tcp = nil; udp = nil; monitor = nil; udpSocket = -1
            near = []
            searchRound += 1
            tell()
            return
        }
        guard let t = Net.listener(SOCK_STREAM), let u = Net.listener(SOCK_DGRAM) else {
            FileHandle.standardError.write(Data("The port \(Net.port) is taken.\n".utf8))
            return
        }
        udpSocket = u
        tcp = source(t) { [unowned self] in
            let fd = Darwin.accept(t, nil, nil)
            guard fd >= 0 else { return }
            Net.prepare(fd)
            if lines.filter({ $0.peer == nil }).count < 8 { add(Line(fd: fd, caller: false, secret: secret, queue: queue)) } else { Darwin.close(fd) }
        }
        udp = source(u) { [unowned self] in heardShout() }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [unowned self] _ in search() }
        m.start(queue: queue)
        monitor = m
        search()
    }

    /// The service ends.
    func close() {
        back()
        guestGone()
        for l in lines { l.end() }
    }

    private func source(_ fd: Int32, _ f: @escaping () -> Void) -> DispatchSourceRead {
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        s.setEventHandler(handler: f)
        s.setCancelHandler { Darwin.close(fd) }
        s.resume()
        return s
    }

    // MARK: Who is there

    /// Looks around now and, less and less often, for two minutes; whoever comes later calls by itself.
    func search() {
        searchRound += 1
        searchStep = 0
        let round = searchRound
        func next(_ pauses: ArraySlice<Double>) {
            guard round == searchRound, udpSocket >= 0 else { return }
            searchStep += 1
            // One that was there a moment ago may not hear a call to everybody.
            for p in peers where p.line == nil && p.address.s_addr != 0 { shout("ask", to: p.address) }
            shout("ask")
            if let pause = pauses.first { queue.asyncAfter(deadline: .now() + pause) { next(pauses.dropFirst()) } }
        }
        next([0.7, 2, 5, 15, 30, 60])
    }

    private func shout(_ word: String, to: in_addr? = nil) {
        let text = Data("PHAROS-CONNECT 1 \(word) \(Self.hex(myID)) mac \(name)".utf8)
        func say(_ ip: in_addr) {
            _ = text.withUnsafeBytes { raw in Net.with(Net.address(ip)) { sendto(udpSocket, raw.baseAddress, raw.count, 0, $0, $1) } }
        }
        if let to { say(to); return }
        var all: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&all) == 0 else { return }
        defer { freeifaddrs(all) }
        for i in sequence(first: all!, next: { $0.pointee.ifa_next }) {
            let f = Int32(i.pointee.ifa_flags)
            guard f & IFF_BROADCAST != 0, f & IFF_RUNNING != 0, i.pointee.ifa_addr?.pointee.sa_family == sa_family_t(AF_INET), let b = i.pointee.ifa_dstaddr else { continue }
            say(b.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr })
        }
    }

    private func heardShout() {
        var buffer = [UInt8](repeating: 0, count: 512)
        var from = sockaddr_in()
        while true {
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(udpSocket, &buffer, buffer.count, 0, $0, &size) } }
            guard n > 0 else { return }
            let w = String(decoding: buffer[0..<n], as: UTF8.self).split(separator: " ", maxSplits: 5)
            guard w.count == 6, w[0] == "PHAROS-CONNECT", w[1] == "1", let id = Self.data(String(w[3])), id != myID, !isBlocked(id) else { continue }
            if w[2] == "ask" { shout("here", to: from.sin_addr) }
            if let p = peer(id) { call(p, from.sin_addr); continue }
            let new = Near(id: id, name: Self.tidy(w[5]), kind: Self.tidy(w[4]), address: from.sin_addr)
            if let i = near.firstIndex(where: { $0.id == id }) {
                let old = near[i]
                near[i] = new
                if old.name == new.name { continue }
            } else {
                if near.count == 16 { near.removeFirst() }
                near.append(new)
            }
            tell()
        }
    }

    /// Of two that know each other the one with the smaller id calls first; the other a little later, in case the door of
    /// the first is shut (firewall).
    private func call(_ p: Peer, _ ip: in_addr) {
        guard p.line == nil, myID.lexicographicallyPrecedes(p.id) || searchStep >= 3, !lines.contains(where: { $0.peer === p }) else { return }
        p.address = ip
        dial(ip)?.peer = p
    }

    @discardableResult
    private func dial(_ ip: in_addr) -> Line? {
        guard let fd = Net.dial(ip) else { return nil }
        let l = Line(fd: fd, caller: true, secret: secret, queue: queue)
        add(l)
        return l
    }

    private func add(_ l: Line) {
        lines.append(l)
        l.onReady = { [unowned self, unowned l] in met(l) }
        l.onMessage = { [unowned self, unowned l] in heard(l, $0, $1) }
        l.onOver = { [unowned self, unowned l] in over(l) }
        l.start()
        // One that does not say who it is, or whose question nobody answers.
        limit(l, 10)
    }
    private func limit(_ l: Line, _ seconds: Double) {
        queue.asyncAfter(deadline: .now() + seconds) { [weak self, weak l] in
            guard let self, let l, !l.isOver, l.peer?.line !== l else { return }
            if seconds < 100, l.asking || l.asked { limit(l, 110) } else { l.end() }
        }
    }

    private func over(_ l: Line) {
        lines.removeAll { $0 === l }
        arrived = arrived.filter { $0.value !== l }
        if let p = l.peer, p.line === l {
            if guest === p { guestGone() }
            p.line = nil
            if host === p { host = nil; cameBack?(p.side, nil) }
            pushed?(p.side, 0, 0)
            if pushedPeer === p { pushedPeer = nil }
            watch()
            search()
            tell()
        } else if l.asking {
            unreachable = l.code.isEmpty
            tell()
        } else if l.asked { tell() }
    }

    // MARK: Getting to know each other

    private func met(_ l: Line) {
        let id = l.noise.theirID
        guard !isBlocked(id), id != myID, l.peer == nil || l.peer?.id == id else { l.end(); return }
        if l.asking { l.send(.ask, "mac \(name)"); return }
        // One that is known and called; a caller tells first what it wants.
        if l.peer != nil { known(l) }
    }

    private func known(_ l: Line) {
        guard let p = l.peer else { return }
        let old = p.line
        p.line = l
        if let old, old !== l { old.end() }
        p.address = Net.farEnd(l.fd)
        p.sharePort = 0
        Net.set(l.fd, SOL_SOCKET, SO_KEEPALIVE, 1)
        Net.set(l.fd, IPPROTO_TCP, TCP_KEEPALIVE, 20)
        Net.set(l.fd, IPPROTO_TCP, TCP_KEEPINTVL, 5)
        Net.set(l.fd, IPPROTO_TCP, TCP_KEEPCNT, 4)
        Net.set(l.fd, IPPROTO_IP, IP_TOS, 0xb8)         // the mouse goes first, also in the air
        Net.set(l.fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, NET_SERVICE_TYPE_RD)
        greet(p)
    }

    private func greet(_ p: Peer) {
        p.line?.send(.hello, "mac \(width) \(height) \(String(format: "%016llx", p.session)) \(name)")
        sendSize(p)
        sendShare(p)
    }
    private func sendSize(_ p: Peer) { p.line?.send(.size, "\(metre(p)) \(p.turns)") }

    private func accept(_ l: Line) {
        let id = l.noise.theirID
        let p = peer(id) ?? {
            let p = Peer(id: id, name: l.name, kind: l.kind)
            p.turns = (peers.first?.turns ?? 0) % 2     // as with the others
            peers.append(p)
            return p
        }()
        p.name = l.name; p.kind = l.kind
        near.removeAll { $0.id == id }
        l.asking = false; l.asked = false; l.code = ""
        l.peer = p
        known(l)
        save()
    }

    private func makeCode(_ l: Line) {
        let sum = Data(SHA256.hash(data: l.noise.hash + (l.asking ? l.mine + l.theirs : l.theirs + l.mine)))
        l.code = String(format: "%06u", sum.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000)
        tell()
    }

    private static func random(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8.random(in: 0...255) }) }

    private func remove(_ p: Peer) {
        unlink(p)
        if pushedPeer === p { pushedPeer = nil }
        let l = p.line
        p.line = nil
        peers.removeAll { $0 === p }
        l?.end()
        save()
        search()
    }

    private func unlink(_ p: Peer) {
        if guest === p { guestGone() }
        if host === p { host = nil; watch(); cameBack?(p.side, nil) }
        p.session = 0
    }

    // MARK: What the others say

    private func heard(_ l: Line, _ word: Word, _ data: Data) {
        let text = String(decoding: data, as: UTF8.self)
        guard let p = l.peer, p.line === l else { heardStranger(l, word, data, text); return }
        let w = text.split(separator: " ", omittingEmptySubsequences: true)
        func int(_ i: Int) -> Int? { i < w.count ? Int(w[i]) : nil }
        let side = w.first.flatMap { ConnectSide(rawValue: String($0)) }
        func pair() -> (Double, Double)? {
            guard data.count == 4 else { return nil }
            let b = [UInt8](data)
            return (Double(Int16(bitPattern: UInt16(b[0]) << 8 | UInt16(b[1]))), Double(Int16(bitPattern: UInt16(b[2]) << 8 | UInt16(b[3]))))
        }
        switch word {
        case .hello:
            let h = text.split(separator: " ", maxSplits: 4)
            guard h.count == 5, let a = Int(h[1]), let b = Int(h[2]), a >= 100, b >= 100, let session = UInt64(h[3], radix: 16) else { return }
            let before = length(p, p.side)
            p.kind = Self.tidy(h[0]); p.width = a; p.height = b; p.name = Self.tidy(h[4])
            if metre(p) > 0, p.density > 0 { refit(p, before) }
            // The line was gone for a moment, but neither of the two was switched off: then both still know the number.
            if session != p.session { p.session = 0 }
            save()
        case .size:
            guard let a = int(0), 0...100_000 ~= a else { return }
            let turns = max(p.turns, int(1) ?? 0)
            guard a != p.density || turns != p.turns else { return }
            measure(p, a, turns)
            save()
        case .mark:
            let places = (1...3).compactMap(int)
            if let side, places.count == 3 { marked?(side, places) }
        case .enter:
            guard p.session != 0, let side, let place = int(1) else { return }
            guestComes(p, side, place)
        case .move: if guest === p, let m = pair() { guestMoves(m.0 / 16, m.1 / 16) }
        case .button: if guest === p, data.count == 2 { hands.button(Int(data[0]), data[1] != 0) }
        case .scroll: if guest === p, let m = pair() { hands.scroll(m.0 / 120, m.1 / 120) }
        case .key: if guest === p, data.count == 3 { hands.key(Int(data[0]) << 8 | Int(data[1]), data[2] != 0) }
        case .back: if guest === p { guestGone() }
        case .leave: if host === p { host = nil; bringer = p; watch(); cameBack?(p.side, int(0)) }
        case .push: if let side, let place = int(1), let strength = int(2) { pushed?(side, place, strength) }
        case .link:
            guard w.count == 3, let session = UInt64(w[0], radix: 16), session != 0, let side = ConnectSide(rawValue: String(w[1])), let offset = int(2) else { return }
            p.session = session; p.side = side; p.offset = offset; p.leads = true
            save()
        case .unlink: unlink(p); tell()
        case .place: if let side, let offset = int(1) { p.side = side; p.offset = offset; save() }
        case .drop: if guest === p { hands.freeze(); dropped?(text) }
        case .picture:
            let d = text.split(separator: " ")
            if d.count == 2, let png = Data(base64Encoded: String(d[1])) { picture = (String(d[0]), png) }
        case .share:
            guard w.count == 3, let port = UInt16(w[0]), let salt = port == 0 ? Data() : Self.data(String(w[1]), 16), let gives = int(2) else { return }
            p.sharePort = port; p.shareSalt = salt; p.gives = Gives(rawValue: gives)
            tellSound()
        case .forget: remove(p)
        case .data:
            let d = text.split(separator: " ", maxSplits: 4)
            guard p.session != 0, d.count >= 4, let bytes = UInt64(d[2]), let count = Int(d[3]) else { return }
            // It may have gone home again before they were announced.
            guard d[1] != "drag" || guest === p || bringer === p else { return }
            incoming?(Incoming(peer: p.id, token: String(d[0]), kind: String(d[1]), bytes: bytes, count: count, name: d.count > 4 ? String(d[4]) : "",
                               picture: picture.token == String(d[0]) ? picture.png : nil))
        default: break
        }
    }

    private func heardStranger(_ l: Line, _ word: Word, _ data: Data, _ text: String) {
        let friend = peer(l.noise.theirID)
        switch word {
        case .bulk where friend != nil:
            l.rest()
            if let w = wanted.removeValue(forKey: text) { hand(l, w) } else { arrived[text] = l }
        case .hello, .size:
            if let friend { l.peer = friend; known(l); heard(l, word, data) } else { l.send(.forget) }
        case .ask where !l.asking && !l.asked:
            let w = text.split(separator: " ", maxSplits: 1)
            guard w.count == 2 else { l.end(); return }
            l.kind = Self.tidy(w[0]); l.name = Self.tidy(w[1])
            for o in lines where o !== l && o.asked && o.noise.theirID == l.noise.theirID { o.end() }
            l.asked = true
            l.mine = Self.random(32)
            l.send(.commit, Data(SHA256.hash(data: l.mine)))
        case .commit where l.asking && l.commitment.isEmpty && data.count == 32:
            l.commitment = data
            l.mine = Self.random(32)
            l.send(.nonce, l.mine)
        case .nonce where l.asked && l.code.isEmpty && data.count == 32:
            l.theirs = data
            l.send(.reveal, l.mine)
            makeCode(l)
        case .reveal where l.asking && l.code.isEmpty && Data(SHA256.hash(data: data)) == l.commitment:
            l.theirs = data
            makeCode(l)
        case .yes where l.asking && !l.code.isEmpty: accept(l)
        case .no where l.asking:
            declined = l.name
            l.end()
        default: l.end()
        }
    }

    // MARK: The mouse of the other one, here

    private func guestGone(withFiles: Bool = false) {
        guard guest != nil else { return }
        guest = nil
        hands.letGo(butFiles: withFiles)
        watch()
        wentOut?()
    }

    private func guestComes(_ p: Peer, _ side: ConnectSide, _ place: Int) {
        guestGone()
        if let h = host { host = nil; cameBack?(h.side, nil) }
        guest = p
        bringer = nil
        hands.enter(side, place)
        watch()
        cameIn?(side, place)
    }

    private func guestMoves(_ x: Double, _ y: Double) {
        guard let p = guest else { return }
        // Back over the edge, but only where the other screen is.
        func home(_ place: Int) -> Bool { place >= p.offset && place < p.offset + length(p, p.side) }
        switch hands.move(x, y, over: p.side) {
        case .home(let place) where home(place):
            p.line?.send(.leave, "\(theirs(p, place - p.offset))")
            guestGone()
        case .homeWithFiles(let place, let files) where home(place):
            // The drag ends here; the files go on by themselves, and the hand over there still holds the button. What came
            // from there is there already.
            p.line?.send(.leave, "\(theirs(p, place - p.offset))")
            guestGone(withFiles: true)
            tookFiles?(files, p)
        default: break
        }
    }

    /// While a mouse is away a dead line has to be noticed at once.
    private func watch() {
        let busy = guest != nil || host != nil
        guard busy != (beat != nil) else { return }
        guard busy else { beat?.cancel(); beat = nil; return }
        (guest ?? host)?.line?.heard = .now()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 0.4, leeway: .milliseconds(50))
        t.setEventHandler { [unowned self] in
            guard let l = (guest ?? host)?.line else { return }
            if DispatchTime.now() > l.heard + 2 { l.end() } else { l.send(.ping) }
        }
        t.resume()
        beat = t
    }

    // MARK: How large the screens really are

    /// How many of our pixels are as long as one of its: two screens are laid beside each other as large as they really are.
    /// Where one of the two does not know its size, or the person does not want it, a pixel is a pixel.
    private func metre(_ p: Peer) -> Int { p.turns % 2 == 0 ? density : 0 }
    private func scale(_ p: Peer) -> Double { metre(p) > 0 && p.density > 0 ? Double(density) / Double(p.density) : 1 }
    /// Its measure along this side, in our pixels.
    private func length(_ p: Peer, _ side: ConnectSide) -> Int { Int((Double(side.isVertical ? p.height : p.width) * scale(p)).rounded()) }
    private func theirs(_ p: Peer, _ place: Int) -> Int { Int((Double(place) / scale(p)).rounded()) }
    /// It takes more or less room than before, so it stays around the same middle.
    private func refit(_ p: Peer, _ before: Int) { p.offset += (before - length(p, p.side)) / 2 }
    /// Both have reckoned by themselves then; that nothing is left between them, the one with the smaller id has the last word.
    private func settle(_ p: Peer) {
        if online(p), myID.lexicographicallyPrecedes(p.id) { p.line?.send(.place, "\(p.side.opposite.rawValue) \(theirs(p, -p.offset))") }
    }

    /// Whether real sizes count between the two has been switched, here or there. The other one has to know our size before
    /// our place, which has the last word.
    private func measure(_ p: Peer, _ itsDensity: Int, _ turns: Int) {
        let before = length(p, p.side), switched = turns % 2 != p.turns % 2
        p.density = itsDensity; p.turns = turns
        refit(p, before)
        if switched { sendSize(p) }
        settle(p)
    }
    /// It would stand there: three lines on each screen show where they meet.
    private func mark(_ p: Peer, _ side: ConnectSide, _ offset: Int) {
        let from = max(offset, 0), to = min(offset + length(p, side), side.isVertical ? height : width)
        guard let l = p.line, to > from else { return }
        let places = [from + (to - from) / 6, (from + to) / 2, to - (to - from) / 6]
        marked?(side, places)
        l.send(.mark, ([side.opposite.rawValue] + places.map { "\(theirs(p, $0 - offset))" }).joined(separator: " "))
    }

    // MARK: Our mouse, over there

    private func beside(_ side: ConnectSide, _ place: Int) -> Peer? {
        peers.first { $0.session != 0 && online($0) && $0.side == side && place >= $0.offset && place < $0.offset + length($0, side) }
    }
    /// Which one is meant when somebody pushes against this edge: the one that stands there, else any that is free. Nothing in
    /// a computer can tell left from right; the edge does.
    private func meant(_ side: ConnectSide) -> Peer? {
        let free = peers.filter { online($0) && $0.session == 0 }
        return free.first { $0.side == side } ?? free.first
    }
    /// Half of the difference, so that both stand in the middle of each other.
    private func centred(_ p: Peer, _ side: ConnectSide) -> Int { ((side.isVertical ? height : width) - length(p, side)) / 2 }

    /// Somebody pushes against our edge (strength 0…1000, 0: no more). False when nobody is there.
    @discardableResult
    func push(_ side: ConnectSide, _ place: Int, _ strength: Int) -> Bool {
        let to = strength > 0 ? meant(side) : pushedPeer
        if let old = pushedPeer, old !== to { old.line?.send(.push, "\(side.opposite.rawValue) 0 0") }
        pushedPeer = strength > 0 ? to : nil
        guard let to else { return false }
        to.line?.send(.push, "\(side.opposite.rawValue) \(theirs(to, place - centred(to, side))) \(strength)")
        return true
    }

    private func link(_ p: Peer, _ side: ConnectSide, _ offset: Int) {
        p.session = UInt64.random(in: 1...UInt64.max)
        p.leads = false
        p.side = side
        p.offset = offset
        p.line?.send(.link, "\(String(format: "%016llx", p.session)) \(side.opposite.rawValue) \(theirs(p, -offset))")
        save()
    }

    /// The pointer goes over; whoever is meant there is linked with it. `cameBack` follows at once when nobody is there.
    func cross(_ side: ConnectSide, _ place: Int) {
        var to = beside(side, place)
        if to == nil, let p = meant(side) { link(p, side, centred(p, side)); to = p }
        guard let to else { cameBack?(side, place); return }
        guestGone()
        host = to
        bringer = nil
        watch()
        to.line?.send(.enter, "\(side.opposite.rawValue) \(theirs(to, place - to.offset))")
    }

    private static func pair(_ x: Double, _ y: Double) -> Data {
        func two(_ v: Double) -> [UInt8] {
            let n = UInt16(bitPattern: Int16(max(-32768, min(32767, v.rounded()))))
            return [UInt8(n >> 8), UInt8(n & 255)]
        }
        return Data(two(x) + two(y))
    }
    func move(_ x: Double, _ y: Double) { host?.line?.send(.move, Self.pair(x * 16, y * 16)) }
    func scroll(_ x: Double, _ y: Double) { host?.line?.send(.scroll, Self.pair(x * 120, y * 120)) }
    func button(_ n: Int, _ down: Bool) { host?.line?.send(.button, Data([UInt8(n), down ? 1 : 0])) }
    func key(_ code: Int, _ down: Bool) { host?.line?.send(.key, Data([UInt8(code >> 8), UInt8(code & 255), down ? 1 : 0])) }
    func drop(_ token: String) { host?.line?.send(.drop, token) }

    /// The person takes the mouse back.
    func back() {
        guard let h = host else { return }
        h.line?.send(.back)
        host = nil
        watch()
        cameBack?(h.side, nil)
    }

    func screen(_ w: Int, _ h: Int, _ density: Int) {
        guard w != width || h != height || density != self.density else { return }
        width = w; height = h
        let was = self.density, before = peers.map { length($0, $0.side) }
        self.density = density
        for (p, before) in zip(peers, before) {
            // The same places, in the new pixels.
            if was > 0, metre(p) > 0, p.density > 0 { p.offset = Int((Double(p.offset) * Double(density) / Double(was)).rounded()) } else { refit(p, before) }
            greet(p)
            if density != was { settle(p) }
        }
        tell()
    }

    // MARK: Sound and camera

    private var keeps: Gives { Gives(rawValue: settings.keeps ?? 0) }
    private var gives: Gives { has.subtracting(keeps).intersection(locked ? .speaker : [.speaker, .microphone, .camera]) }

    private func sendShare(_ p: Peer) {
        p.line?.send(.share, "\(media.port) \(media.port == 0 ? "0" : Self.hex(media.salt)) \(gives.rawValue)")
    }
    private func shareAll() {
        for p in peers { sendShare(p) }
        tellSound()
    }
    private func tellSound() {
        guard media.port != 0 else { return }
        shared?(peers.compactMap { p in
            guard p.session != 0, p.sharePort != 0, let l = p.line else { return nil }
            let keys = l.noise.shareKeys(mine: media.salt, theirs: p.shareSalt)
            return Share(id: p.id, name: p.name, address: p.address.s_addr, port: p.sharePort, send: keys.send, receive: keys.receive, gives: p.gives, leads: p.leads && settings.follow ?? true)
        }, gives)
    }

    func listens(port: UInt16, salt: Data) { media = (port, salt); shareAll() }
    func there(_ devices: Gives) { if has != devices { has = devices; shareAll() } }
    func lock(_ on: Bool) { if locked != on { locked = on; shareAll() } }

    // MARK: Files

    /// Sends files to everybody that is linked, or to one; answers with the token.
    func give(_ urls: [URL], as kind: String, to one: Peer? = nil, picture: Data? = nil, done: @escaping (Bool) -> Void) -> String? {
        let to: [Peer] = one.map { [$0] } ?? peers.filter { $0.session != 0 && online($0) }
        let items = Bulk.list(urls)
        guard let first = items.first else { return nil }
        var token = ""
        for p in to {
            token = Self.hex(Self.random(16))
            if let picture { p.line?.send(.picture, "\(token) \(picture.base64EncodedString())") }
            p.line?.send(.data, "\(token) \(kind) \(items.reduce(0) { $0 + $1.size }) \(urls.count) \(first.name)")
            Bulk.give(items, token: token, to: p.address, id: p.id, secret: secret, done: done)
        }
        return token.isEmpty ? nil : token
    }

    func take(_ token: String, into folder: URL, progress: @escaping (UInt64) -> Void, done: @escaping (Bool) -> Void) {
        if let l = arrived.removeValue(forKey: token) { hand(l, (folder, progress, done)); return }
        wanted[token] = (folder, progress, done)
        queue.asyncAfter(deadline: .now() + 15) { [self] in
            if wanted.removeValue(forKey: token) != nil { DispatchQueue.main.async { done(false) } }
        }
    }
    private func hand(_ l: Line, _ to: (URL, (UInt64) -> Void, (Bool) -> Void)) {
        l.end { fd, noise, input in Bulk.take(fd: fd, noise: noise, input: input, into: to.0, progress: to.1, done: to.2) }
    }

    // MARK: Wishes of the person

    func handle(_ r: ConnectRequest, id: String, on: Bool, side: ConnectSide?, offset: Int) {
        let id = Self.data(id) ?? Data()
        let p = peer(id)
        let question = lines.first { !$0.code.isEmpty && $0.noise.theirID == id }
        func block(_ name: String, _ kind: String) {
            settings.blocked.append(.init(id: id, name: name, kind: kind))
            near.removeAll { $0.id == id }
        }
        switch r {
        case .status, .permission, .hearing, .seeing, .quit: break
        case .find: near = []; declined = ""; unreachable = false; search(); tell()
        case .enable: settings.enabled = on; save(); turn()
        case .clipboard: settings.clipboard = on; save()
        case .awake: settings.awake = on; save()
        case .speaker, .microphone, .camera:
            let d: Gives = r == .speaker ? .speaker : r == .microphone ? .microphone : .camera
            settings.keeps = (on ? keeps.subtracting(d) : keeps.union(d)).rawValue
            save()
            shareAll()
        case .follow: settings.follow = on; save()
        case .real:
            for p in peers where (p.turns % 2 == 0) != on { measure(p, p.density, p.turns + 1) }
            save()
        case .ask:
            guard let n = near.first(where: { $0.id == id }), question == nil, let l = dial(n.address) else { return }
            l.asking = true; l.name = n.name; l.kind = n.kind
            declined = ""; unreachable = false
            tell()
        case .accept: if let l = question, l.asked { l.send(.yes); accept(l) }
        case .reject: question?.send(.no); question?.end()      // the asking one takes its question back with it
        case .block:
            if let l = question { block(l.name, l.kind); save(); l.send(.no); l.end() }
            if let p { block(p.name, p.kind); p.line?.send(.forget); remove(p) }
        case .unblock: settings.blocked.removeAll { $0.id == id }; save(); search()
        case .link: if let p, online(p), p.session == 0 { link(p, p.side, p.offset) }
        case .unlink: if let p { p.line?.send(.unlink); unlink(p); tell() }
        case .forget: if let p { p.line?.send(.forget); remove(p) }
        case .place:
            guard let p, let side else { return }
            p.side = side; p.offset = offset
            p.line?.send(.place, "\(side.opposite.rawValue) \(theirs(p, -offset))")
            save()
        case .mark: if let p, let side { mark(p, side, offset) }
        }
    }
}
