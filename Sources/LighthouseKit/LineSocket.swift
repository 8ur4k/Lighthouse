import Foundation
import Darwin

/// Newline-delimited message connection over a stream socket (Unix domain sockets).
/// Each message is one line of UTF-8 JSON. Reads are delivered on the given queue.
public final class LineConnection: @unchecked Sendable {
    public let fd: Int32
    private let queue: DispatchQueue
    private let writeQueue: DispatchQueue
    private var readSource: DispatchSourceRead?
    private var buffer = Data()
    private var closed = false
    private let stateLock = NSLock()

    public var onLine: ((Data) -> Void)?
    public var onClose: (() -> Void)?
    public var userInfo: [String: Any] = [:]

    public init(fd: Int32, queue: DispatchQueue = DispatchQueue(label: "wt.line.read")) {
        self.fd = fd
        self.queue = queue
        self.writeQueue = DispatchQueue(label: "wt.line.write.\(fd)")
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    public var isClosed: Bool { stateLock.lock(); defer { stateLock.unlock() }; return closed }

    public func start() {
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.readAvailable() }
        src.setCancelHandler { [fd] in Darwin.close(fd) }
        readSource = src
        src.resume()
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if n <= 0 {
            if n < 0 && (errno == EAGAIN || errno == EINTR) { return }
            close()
            return
        }
        buffer.append(contentsOf: chunk[0..<n])
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.isEmpty { onLine?(line) }
        }
        if buffer.count > 64 * 1024 * 1024 { close() } // protect against runaway peers
    }

    /// Sends one message (a newline is appended). Thread-safe; writes are serialized.
    public func send(_ data: Data) {
        var payload = data
        payload.append(0x0A)
        writeQueue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            payload.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let w = Darwin.write(self.fd, raw.baseAddress!.advanced(by: off), raw.count - off)
                    if w < 0 {
                        if errno == EINTR || errno == EAGAIN { usleep(1000); continue }
                        break
                    }
                    off += w
                }
            }
        }
    }

    public func send(json: JSONValue) {
        send(Data(json.compactString().utf8))
    }

    /// Writes synchronously (used by short-lived clients before exiting).
    public func sendSync(json: JSONValue) {
        send(json: json)
        writeQueue.sync {}
    }

    public func close() {
        stateLock.lock()
        if closed { stateLock.unlock(); return }
        closed = true
        stateLock.unlock()
        if let src = readSource { src.cancel() } else { Darwin.close(fd) }
        readSource = nil
        let cb = onClose
        onClose = nil
        cb?()
    }

    // MARK: Peer identity
    public var peerPID: pid_t {
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len)
        return pid
    }

    public var peerUID: uid_t {
        var uid: uid_t = 0, gid: gid_t = 0
        getpeereid(fd, &uid, &gid)
        return uid
    }

    /// Raw audit token of the connected peer (for code-signature validation).
    public var peerAuditToken: Data? {
        var token = audit_token_t()
        var len = socklen_t(MemoryLayout<audit_token_t>.size)
        let r = getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &len)
        guard r == 0 else { return nil }
        return withUnsafeBytes(of: &token) { Data($0) }
    }
}

public enum UnixSocket {
    private static func makeAddr(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < cap else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    /// Connects to a Unix socket; returns the fd or nil.
    public static func connect(path: String) -> Int32? {
        guard var addr = makeAddr(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if r != 0 { Darwin.close(fd); return nil }
        return fd
    }

    /// Creates a listening socket at `path` (removing any stale socket) and applies `mode`.
    public static func listen(path: String, mode: mode_t, owner: uid_t? = nil) -> Int32? {
        unlink(path)
        guard var addr = makeAddr(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard r == 0 else { Darwin.close(fd); return nil }
        chmod(path, mode)
        if let owner { chown(path, owner, gid_t(20)) }
        guard Darwin.listen(fd, 32) == 0 else { Darwin.close(fd); return nil }
        return fd
    }
}

/// Accept loop for a listening Unix socket.
public final class UnixSocketServer: @unchecked Sendable {
    public let path: String
    private let mode: mode_t
    private let owner: uid_t?
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "wt.socket.accept")
    public var onAccept: ((LineConnection) -> Void)?

    public init(path: String, mode: mode_t = 0o600, owner: uid_t? = nil) {
        self.path = path
        self.mode = mode
        self.owner = owner
    }

    @discardableResult
    public func start() -> Bool {
        guard let fd = UnixSocket.listen(path: path, mode: mode, owner: owner) else { return false }
        listenFD = fd
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let c = accept(self.listenFD, nil, nil)
            guard c >= 0 else { return }
            let conn = LineConnection(fd: c, queue: DispatchQueue(label: "wt.conn.\(c)"))
            self.onAccept?(conn)
        }
        src.setCancelHandler { Darwin.close(fd) }
        source = src
        src.resume()
        return true
    }

    public func stop() {
        source?.cancel()
        source = nil
        unlink(path)
    }
}
