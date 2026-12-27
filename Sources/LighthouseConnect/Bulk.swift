import CryptoKit
import Foundation

/// Files on a line of their own, so that the mouse never waits for them. Each transfer has a thread that simply reads and
/// writes. The stream: "d" or "f", the length of the path (2 bytes), the path, the size (8 bytes), what is in it; "e" at
/// the end, which the receiver answers with "k".
enum Bulk {
    struct Failed: Error {}
    static let timeout: Int32 = 15_000

    private final class Pipe {
        let fd: Int32
        var noise: Noise
        private var input: Data
        private var plain = Data()

        init(fd: Int32, noise: Noise, input: Data = Data()) {
            self.fd = fd
            self.noise = noise
            self.input = input
        }
        deinit { close(fd) }

        private func wait(_ events: Int32) throws {
            var p = pollfd(fd: fd, events: Int16(events), revents: 0)
            guard poll(&p, 1, Bulk.timeout) > 0 else { throw Failed() }
        }
        func writeAll(_ data: Data) throws {
            try data.withUnsafeBytes { raw in
                var at = 0
                while at < raw.count {
                    let n = Darwin.send(fd, raw.baseAddress! + at, raw.count - at, 0)
                    if n > 0 { at += n; continue }
                    guard errno == EAGAIN else { throw Failed() }
                    try wait(POLLOUT)
                }
            }
        }
        func readMessage() throws -> Data {
            while true {
                if input.count >= 2 {
                    let size = Int(input[input.startIndex]) << 8 | Int(input[input.startIndex + 1])
                    if input.count >= size + 2 {
                        defer { input = Data(input.dropFirst(size + 2)) }
                        return Data(input.dropFirst(2).prefix(size))
                    }
                }
                var part = [UInt8](repeating: 0, count: 65536)
                let n = recv(fd, &part, part.count, 0)
                if n > 0 { input += part[0..<n]; continue }
                guard n < 0, errno == EAGAIN else { throw Failed() }
                try wait(POLLIN)
            }
        }
        func frame(_ d: Data) throws { try writeAll(Data([UInt8(d.count >> 8), UInt8(d.count & 255)]) + d) }
        func send(_ word: Word, _ data: Data) throws { try frame(noise.seal(Data([word.rawValue]) + data)) }
        /// The line is only being made when this begins, and macOS refuses to write before it stands.
        func handshake() throws {
            try wait(POLLOUT)
            while !noise.isDone {
                if noise.isMyTurn { try frame(noise.write()) } else { try noise.read(readMessage()) }
            }
        }

        private var pending = Data()
        func put(_ data: Data) throws {
            pending += data
            while pending.count >= 16384 {
                try send(.data, Data(pending.prefix(16384)))
                pending = Data(pending.dropFirst(16384))
            }
        }
        func finish() throws { if !pending.isEmpty { try send(.data, pending); pending = Data() } }

        /// Whatever has come, at most `most` bytes, at least one.
        func some(_ most: Int) throws -> Data {
            while plain.isEmpty {
                let m = try noise.open(readMessage())
                if m[m.startIndex] == Word.data.rawValue { plain = Data(m.dropFirst()) }
            }
            defer { plain = Data(plain.dropFirst(most)) }
            return Data(plain.prefix(most))
        }
        func exactly(_ n: Int) throws -> Data {
            var out = Data()
            while out.count < n { out += try some(n - out.count) }
            return out
        }
    }

    private static func inBackground(_ work: @escaping () throws -> Void, _ done: @escaping (Bool) -> Void) {
        let t = Thread {
            let ok = (try? work()) != nil
            DispatchQueue.main.async { done(ok) }
        }
        t.name = "connect.files"
        t.qualityOfService = .userInitiated
        t.start()
    }

    // MARK: Giving

    struct Item { var url: URL; var name: String; var isFolder: Bool; var size: UInt64 }

    /// Every file and folder below these, in order; links are left out, they lead nowhere over there.
    static func list(_ urls: [URL]) -> [Item] {
        var out: [Item] = []
        func add(_ u: URL, _ name: String) {
            var s = stat()
            guard lstat(u.path, &s) == 0 else { return }
            switch s.st_mode & S_IFMT {
            case S_IFREG: out.append(Item(url: u, name: name, isFolder: false, size: UInt64(s.st_size)))
            case S_IFDIR:
                out.append(Item(url: u, name: name, isFolder: true, size: 0))
                for n in (try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? [] {
                    add(u.appendingPathComponent(n), name + "/" + n)
                }
            default: break
            }
        }
        // Names travel composed, as Linux has them.
        for u in urls { add(u, u.lastPathComponent.precomposedStringWithCanonicalMapping) }
        return out
    }

    static func give(_ items: [Item], token: String, to ip: in_addr, id: Data, secret: Curve25519.KeyAgreement.PrivateKey, done: @escaping (Bool) -> Void) {
        inBackground({
            guard let fd = Net.dial(ip) else { throw Failed() }
            Net.set(fd, IPPROTO_IP, IP_TOS, 0x20)       // after everything else
            let pipe = Pipe(fd: fd, noise: Noise(secret: secret, caller: true))
            try pipe.handshake()
            guard pipe.noise.theirID == id else { throw Failed() }
            try pipe.send(.bulk, Data(token.utf8))
            for i in items {
                let name = Data(i.name.utf8)
                var head = Data([i.isFolder ? 0x64 : 0x66, UInt8(name.count >> 8 & 255), UInt8(name.count & 255)]) + name
                head += withUnsafeBytes(of: i.size.bigEndian) { Data($0) }
                try pipe.put(head)
                guard !i.isFolder else { continue }
                let f = try FileHandle(forReadingFrom: i.url)
                var left = Int(i.size)
                while left > 0 {
                    guard let d = try f.read(upToCount: min(left, 262_144)), !d.isEmpty else { throw Failed() }
                    try pipe.put(d)
                    left -= d.count
                }
            }
            try pipe.put(Data("e".utf8))
            try pipe.finish()
            guard try pipe.exactly(1) == Data("k".utf8) else { throw Failed() }
        }, done)
    }

    // MARK: Taking

    /// Writes what comes into `folder`; `progress` (bytes so far) comes on the main thread, a few times a second.
    static func take(fd: Int32, noise: Noise, input: Data, into folder: URL, progress: @escaping (UInt64) -> Void, done: @escaping (Bool) -> Void) {
        inBackground({
            let pipe = Pipe(fd: fd, noise: noise, input: input)
            var moved: UInt64 = 0
            var told = DispatchTime.now()
            while true {
                let kind = try pipe.exactly(1)[0]
                if kind == 0x65 { break }
                let n = try pipe.exactly(2)
                guard let name = String(data: try pipe.exactly(Int(n[0]) << 8 | Int(n[1])), encoding: .utf8),
                      !name.isEmpty, !name.contains("\0"), !name.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == ".." || $0 == "." })
                else { throw Failed() }     // nothing may lead out of the folder
                var left = try pipe.exactly(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                let at = folder.appendingPathComponent(name)
                if kind == 0x64 { try FileManager.default.createDirectory(at: at, withIntermediateDirectories: true); continue }
                let out = open(at.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard kind == 0x66, out >= 0 else { throw Failed() }
                let f = FileHandle(fileDescriptor: out, closeOnDealloc: true)
                while left > 0 {
                    let d = try pipe.some(Int(min(left, 1 << 20)))
                    try f.write(contentsOf: d)
                    left -= UInt64(d.count)
                    moved += UInt64(d.count)
                    if DispatchTime.now() > told + .milliseconds(200) {
                        told = .now()
                        DispatchQueue.main.async { [moved] in progress(moved) }
                    }
                }
                try f.close()
            }
            try pipe.send(.data, Data("k".utf8))
        }, done)
    }
}
