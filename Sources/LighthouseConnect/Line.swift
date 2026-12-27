import CryptoKit
import Foundation

/// What a message is: its first byte. The list and what stands behind each word are described in pharos-connect.c.
enum Word: UInt8 {
    case hello = 1, ask, commit, nonce, reveal, yes, no, bulk
    case enter = 16, move, button, scroll, key, leave, back
    case push = 32, link, unlink, place, data, drop, forget, size, picture, mark
    case ping = 47, share
}

enum Net {
    static let port: UInt16 = 47815

    static func address(_ ip: in_addr, _ port: UInt16 = port) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr = ip
        return a
    }

    static func with<R>(_ a: sockaddr_in, _ f: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R {
        withUnsafePointer(to: a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    }

    static func set(_ fd: Int32, _ level: Int32, _ option: Int32, _ value: Int32) {
        var v = value
        setsockopt(fd, level, option, &v, socklen_t(MemoryLayout<Int32>.size))
    }

    static func listener(_ kind: Int32) -> Int32? {
        let fd = socket(AF_INET, kind, 0)
        guard fd >= 0 else { return nil }
        set(fd, SOL_SOCKET, SO_REUSEADDR, 1)
        if kind == SOCK_DGRAM { set(fd, SOL_SOCKET, SO_BROADCAST, 1) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        guard with(address(in_addr()), { bind(fd, $0, $1) }) == 0, kind == SOCK_DGRAM || listen(fd, 8) == 0 else { close(fd); return nil }
        return fd
    }

    /// Starts to connect; the descriptor becomes writable when it is through or has failed.
    static func dial(_ ip: in_addr) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        prepare(fd)
        if with(address(ip), { connect(fd, $0, $1) }) != 0, errno != EINPROGRESS { close(fd); return nil }
        return fd
    }

    static func prepare(_ fd: Int32) {
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        set(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
        set(fd, IPPROTO_TCP, TCP_NODELAY, 1)
    }

    static func farEnd(_ fd: Int32) -> in_addr {
        var a = sockaddr_in()
        var n = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &a) { _ = $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &n) } }
        return a.sin_addr
    }
}

/// One encrypted connection. Everything happens on the queue of `Center`.
final class Line {
    let fd: Int32
    let caller: Bool
    var noise: Noise
    var peer: Peer?
    var heard = DispatchTime.now()
    // The first time (see "getting to know each other" in pharos-connect.c).
    var asking = false, asked = false
    var mine = Data(), theirs = Data(), commitment = Data()
    var code = "", name = "", kind = ""

    var onMessage: ((Word, Data) -> Void)?
    var onReady: (() -> Void)?
    var onOver: (() -> Void)?
    private(set) var isOver = false

    private let reader: DispatchSourceRead
    private let writer: DispatchSourceWrite
    private var writing = false
    private var connecting: Bool
    private var input = Data(), output = Data()

    init(fd: Int32, caller: Bool, secret: Curve25519.KeyAgreement.PrivateKey, queue: DispatchQueue) {
        self.fd = fd
        self.caller = caller
        connecting = caller
        noise = Noise(secret: secret, caller: caller)
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        writer = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        // The descriptor may be closed only when both have let go of it.
        let both = DispatchGroup()
        both.enter(); both.enter()
        reader.setCancelHandler { both.leave() }
        writer.setCancelHandler { both.leave() }
        both.notify(queue: queue) { [afterwards] in
            if let f = afterwards.work { f() } else { close(fd) }
        }
    }
    private final class Afterwards { var work: (() -> Void)? }
    private let afterwards = Afterwards()

    func start() {
        reader.setEventHandler { [self] in readable() }
        writer.setEventHandler { [self] in writable() }
        if caller { writing = true; writer.resume() }
        reader.resume()
    }

    /// Ends the line; `keeping` gets the open descriptor, the keys and what has been read already (for files).
    func end(keeping: ((Int32, Noise, Data) -> Void)? = nil) {
        guard !isOver else { return }
        isOver = true
        if let keeping { afterwards.work = { [fd, noise, input] in keeping(fd, noise, input) } }
        if !writing { writer.resume() }     // a source that sleeps cannot be cancelled
        if resting { reader.resume() }
        reader.cancel()
        writer.cancel()
        let over = onOver
        onMessage = nil; onReady = nil; onOver = nil
        over?()
    }

    /// Reads nothing more: what comes belongs to whoever takes the line over.
    func rest() {
        guard !isOver, !resting else { return }
        resting = true
        reader.suspend()
    }
    private var resting = false

    func send(_ word: Word, _ data: Data = Data()) {
        guard !isOver, noise.isDone, let sealed = try? noise.seal(Data([word.rawValue]) + data) else { return }
        put(sealed)
    }
    func send(_ word: Word, _ text: String) { send(word, Data(text.utf8)) }

    private func put(_ data: Data) {
        output += [UInt8(data.count >> 8), UInt8(data.count & 255)]
        output += data
        flush()
    }

    private func flush() {
        while !output.isEmpty, !connecting {
            let n = output.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            if n <= 0 {
                if errno == EAGAIN { break }
                end()
                return
            }
            output = n == output.count ? Data() : Data(output.dropFirst(n))
        }
        if output.isEmpty == writing, !isOver {
            writing.toggle()
            if writing { writer.resume() } else { writer.suspend() }
        }
    }

    private func writable() {
        guard !isOver else { return }
        if connecting {
            var wrong: Int32 = 0
            var n = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &wrong, &n)
            guard wrong == 0 else { end(); return }
            connecting = false
            shake()
            return
        }
        flush()
    }

    private func shake() {
        guard let m = try? noise.write() else { end(); return }
        put(m)
    }

    private func readable() {
        guard !isOver, !connecting else { return }
        var part = [UInt8](repeating: 0, count: 65536)
        let n = recv(fd, &part, part.count, 0)
        if n <= 0 {
            if n < 0, errno == EAGAIN { return }
            end()
            return
        }
        heard = .now()
        input += part[0..<n]
        while !isOver, !resting, input.count >= 2 {
            let size = Int(input[input.startIndex]) << 8 | Int(input[input.startIndex + 1])
            guard input.count >= size + 2 else { return }
            let message = Data(input.dropFirst(2).prefix(size))
            input = Data(input.dropFirst(size + 2))
            if noise.isDone {
                guard let plain = try? noise.open(message) else { end(); return }
                if let w = Word(rawValue: plain[plain.startIndex]) { onMessage?(w, Data(plain.dropFirst())) }
                continue
            }
            guard !noise.isMyTurn, (try? noise.read(message)) != nil else { end(); return }
            if noise.isMyTurn { shake() }
            if noise.isDone { onReady?() }
        }
    }
}
