import Foundation
import Darwin
import WatchtowerKit

/// Append-only log at /Library/Logs/Watchtower/dpi.log (rotated at 4 MB). In test mode it goes to stderr only.
enum Log {
    private static let queue = DispatchQueue(label: "wt.dpi.log")
    private static var handle: FileHandle?
    static var toFile = getuid() == 0
    static var toStderr = isatty(2) != 0
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func write(_ msg: String) {
        let now = Date()
        queue.async {
            let line = "\(formatter.string(from: now)) \(msg)\n"
            if toStderr { FileHandle.standardError.write(Data(line.utf8)) }
            guard toFile else { return }
            let path = DPI.logPath
            if handle == nil {
                try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                if let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber, size.intValue > 4_000_000 {
                    try? FileManager.default.removeItem(atPath: path + ".1")
                    try? FileManager.default.moveItem(atPath: path, toPath: path + ".1")
                }
                if !FileManager.default.fileExists(atPath: path) {
                    FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o644])
                }
                handle = FileHandle(forWritingAtPath: path)
                handle?.seekToEndOfFile()
            }
            handle?.write(Data(line.utf8))
        }
    }

    static func flush() { queue.sync {} }

    /// Stops writing the log file (the service is being removed together with its log).
    static func stopFileLogging() {
        queue.sync {
            toFile = false
            handle?.closeFile()
            handle = nil
        }
    }

    static func tail(lines: Int) -> String {
        flush()
        guard let text = try? String(contentsOfFile: DPI.logPath, encoding: .utf8) else { return "" }
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    }
}

/// Logs a message at most once per `seconds` for the same key (errors that can repeat for every connection).
final class RateLimitedLog: @unchecked Sendable {
    private let lock = NSLock()
    private var last: [String: Date] = [:]
    func write(_ key: String, every seconds: TimeInterval = 60, _ msg: @autoclosure () -> String) {
        lock.lock()
        let now = Date()
        if let t = last[key], now.timeIntervalSince(t) < seconds { lock.unlock(); return }
        last[key] = now
        lock.unlock()
        Log.write(msg())
    }
}

struct ServiceFailure: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}

struct RunResult {
    var status: Int32
    var out: String
    var err: String
}

/// Runs a command synchronously with a timeout. Never uses a shell.
@discardableResult
func run(_ path: String, _ args: [String], input: String? = nil, timeout: Double = 30) -> RunResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    var inPipe: Pipe?
    if input != nil { inPipe = Pipe(); p.standardInput = inPipe } else { p.standardInput = FileHandle.nullDevice }
    var outData = Data(), errData = Data()
    let lock = NSLock()
    out.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; lock.lock(); outData.append(d); lock.unlock() }
    err.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; lock.lock(); errData.append(d); lock.unlock() }
    do { try p.run() } catch { return RunResult(status: -1, out: "", err: error.localizedDescription) }
    if let input, let inPipe {
        inPipe.fileHandleForWriting.write(Data(input.utf8))
        try? inPipe.fileHandleForWriting.close()
    }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { usleep(10_000) }
    if p.isRunning {
        p.terminate()
        usleep(300_000)
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
    }
    p.waitUntilExit()
    out.fileHandleForReading.readabilityHandler = nil
    err.fileHandleForReading.readabilityHandler = nil
    let restOut = out.fileHandleForReading.readDataToEndOfFile()
    let restErr = err.fileHandleForReading.readDataToEndOfFile()
    lock.lock()
    outData.append(restOut)
    errData.append(restErr)
    let result = RunResult(status: p.terminationStatus, out: String(decoding: outData, as: UTF8.self), err: String(decoding: errData, as: UTF8.self))
    lock.unlock()
    return result
}

func ensureDir(_ path: String, mode: mode_t) {
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    chmod(path, mode)
    if getuid() == 0 { chown(path, 0, 0) }
}

func errnoMessage(_ e: Int32 = errno) -> String { String(cString: strerror(e)) }

/// Owner of the console (the logged-in user), used when no --uid was given.
func consoleUID() -> uid_t {
    var st = stat()
    return stat("/dev/console", &st) == 0 ? st.st_uid : 0
}

/// Seconds since 1970 at which the kernel booted (changes once per boot).
func bootTime() -> Int {
    var tv = timeval()
    var size = MemoryLayout<timeval>.size
    var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
    guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return 0 }
    return Int(tv.tv_sec)
}

func flushSystemDNSCache() {
    run("/usr/bin/dscacheutil", ["-flushcache"], timeout: 10)
    run("/usr/bin/killall", ["-HUP", "mDNSResponder"], timeout: 10)
}

/// RLIM_INFINITY of <sys/resource.h> (not imported into Swift).
let rlimInfinity = rlim_t(Int64.max)

/// Raises the open-file limit: every relayed connection holds two sockets (launchd daemons start with 256).
func raiseFileLimit(to wanted: rlim_t = 65_536) {
    var rl = rlimit()
    guard getrlimit(RLIMIT_NOFILE, &rl) == 0 else { return }
    var maxFiles: Int32 = 0
    var size = MemoryLayout<Int32>.size
    sysctlbyname("kern.maxfilesperproc", &maxFiles, &size, nil, 0)
    var target = wanted
    if maxFiles > 0 { target = min(target, rlim_t(maxFiles)) }
    if rl.rlim_max != rlimInfinity { target = min(target, rl.rlim_max) }
    if rl.rlim_cur < target {
        if getuid() == 0 && (rl.rlim_max == rlimInfinity || rl.rlim_max < target) {
            var hard = rlimit(rlim_cur: target, rlim_max: max(target, rl.rlim_max == rlimInfinity ? target : rl.rlim_max))
            if setrlimit(RLIMIT_NOFILE, &hard) == 0 { return }
        }
        rl.rlim_cur = target
        setrlimit(RLIMIT_NOFILE, &rl)
    }
}

// MARK: - Socket addresses

/// An IPv4/IPv6 address and port, independent of the sockaddr layout.
struct SockAddr: Hashable, CustomStringConvertible, Sendable {
    var family: Int32
    /// 4 or 16 bytes, network order.
    var ip: [UInt8]
    /// Host order.
    var port: UInt16
    var scope: UInt32 = 0

    init(family: Int32, ip: [UInt8], port: UInt16, scope: UInt32 = 0) {
        self.family = family
        self.ip = ip
        self.port = port
        self.scope = scope
    }

    init?(storage s: sockaddr_storage) {
        var s = s
        switch Int32(s.ss_family) {
        case AF_INET:
            let sin = withUnsafeBytes(of: &s) { $0.load(as: sockaddr_in.self) }
            var a = sin.sin_addr
            self.init(family: AF_INET, ip: withUnsafeBytes(of: &a) { Array($0) }, port: UInt16(bigEndian: sin.sin_port))
        case AF_INET6:
            let sin6 = withUnsafeBytes(of: &s) { $0.load(as: sockaddr_in6.self) }
            var a = sin6.sin6_addr
            let bytes = withUnsafeBytes(of: &a) { Array($0) }
            // An IPv4-mapped IPv6 address is treated as the IPv4 address it carries.
            if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
                self.init(family: AF_INET, ip: Array(bytes[12..<16]), port: UInt16(bigEndian: sin6.sin6_port))
            } else {
                self.init(family: AF_INET6, ip: bytes, port: UInt16(bigEndian: sin6.sin6_port), scope: sin6.sin6_scope_id)
            }
        default:
            return nil
        }
    }

    init?(ip text: String, port: UInt16) {
        var a4 = in_addr()
        if inet_pton(AF_INET, text, &a4) == 1 {
            self.init(family: AF_INET, ip: withUnsafeBytes(of: &a4) { Array($0) }, port: port)
            return
        }
        var a6 = in6_addr()
        if inet_pton(AF_INET6, text, &a6) == 1 {
            self.init(family: AF_INET6, ip: withUnsafeBytes(of: &a6) { Array($0) }, port: port)
            return
        }
        return nil
    }

    static func peer(_ fd: Int32) -> SockAddr? {
        var ss = sockaddr_storage()
        var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let r = withUnsafeMutablePointer(to: &ss) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &len) } }
        return r == 0 ? SockAddr(storage: ss) : nil
    }

    static func local(_ fd: Int32) -> SockAddr? {
        var ss = sockaddr_storage()
        var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let r = withUnsafeMutablePointer(to: &ss) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return r == 0 ? SockAddr(storage: ss) : nil
    }

    func withSockaddr<R>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R {
        if family == AF_INET {
            var sin = sockaddr_in()
            sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sin.sin_family = sa_family_t(AF_INET)
            sin.sin_port = port.bigEndian
            withUnsafeMutableBytes(of: &sin.sin_addr) { $0.copyBytes(from: ip.prefix(4)) }
            return withUnsafePointer(to: &sin) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        var sin6 = sockaddr_in6()
        sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        sin6.sin6_family = sa_family_t(AF_INET6)
        sin6.sin6_port = port.bigEndian
        sin6.sin6_scope_id = scope
        withUnsafeMutableBytes(of: &sin6.sin6_addr) { $0.copyBytes(from: ip.prefix(16)) }
        return withUnsafePointer(to: &sin6) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
    }

    var ipString: String {
        var buf = [CChar](repeating: 0, count: 64)
        var bytes = ip
        let ok = bytes.withUnsafeMutableBytes { raw in inet_ntop(family, raw.baseAddress, &buf, socklen_t(buf.count)) != nil }
        return ok ? String(cString: buf) : "?"
    }

    var description: String { family == AF_INET6 ? "[\(ipString)]:\(port)" : "\(ipString):\(port)" }

    var isLoopback: Bool {
        if family == AF_INET { return ip[0] == 127 }
        return ip[0..<15].allSatisfy { $0 == 0 } && ip[15] == 1
    }

    var isUnspecified: Bool { ip.allSatisfy { $0 == 0 } }

    /// Private, link-local, CGNAT, loopback or multicast: never sent to a public resolver as "the original server" and
    /// never redirected by the pf rules either.
    var isPrivate: Bool {
        if family == AF_INET {
            let a = ip[0], b = ip[1]
            return a == 10 || a == 127 || a == 0 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
                || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b)) || a >= 224
        }
        if isLoopback || isUnspecified { return true }
        return (ip[0] == 0xfe && (ip[1] & 0xc0) == 0x80) || (ip[0] & 0xfe) == 0xfc || ip[0] == 0xff
    }

    func with(port p: UInt16) -> SockAddr {
        var c = self
        c.port = p
        return c
    }
}

// MARK: - File descriptor options

enum Sock {
    static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }

    static func setInt(_ fd: Int32, _ level: Int32, _ name: Int32, _ value: Int32) {
        var v = value
        setsockopt(fd, level, name, &v, socklen_t(MemoryLayout<Int32>.size))
    }

    static func getInt(_ fd: Int32, _ level: Int32, _ name: Int32) -> Int32? {
        var v: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(fd, level, name, &v, &len) == 0 ? v : nil
    }

    /// Common options for relayed TCP sockets.
    static func prepareStream(_ fd: Int32) {
        setNonBlocking(fd)
        setInt(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
        setInt(fd, IPPROTO_TCP, TCP_NODELAY, 1)
        setInt(fd, SOL_SOCKET, SO_KEEPALIVE, 1)
    }

    /// Closes with a TCP reset instead of a normal FIN.
    static func closeWithReset(_ fd: Int32) {
        var l = linger(l_onoff: 1, l_linger: 0)
        setsockopt(fd, SOL_SOCKET, SO_LINGER, &l, socklen_t(MemoryLayout<linger>.size))
        close(fd)
    }

    /// Opens a listening socket on a loopback address. Returns nil when the port is taken.
    static func listenLoopback(family: Int32, port: Int, type: Int32 = SOCK_STREAM) -> Int32? {
        let fd = socket(family, type, 0)
        guard fd >= 0 else { return nil }
        setInt(fd, SOL_SOCKET, SO_REUSEADDR, 1)
        if family == AF_INET6 { setInt(fd, IPPROTO_IPV6, IPV6_V6ONLY, 1) }
        let addr = family == AF_INET ? SockAddr(family: AF_INET, ip: [127, 0, 0, 1], port: UInt16(port))
                                     : SockAddr(family: AF_INET6, ip: [UInt8](repeating: 0, count: 15) + [1], port: UInt16(port))
        let r = addr.withSockaddr { bind(fd, $0, $1) }
        guard r == 0 else { close(fd); return nil }
        if type == SOCK_STREAM {
            guard Darwin.listen(fd, 1024) == 0 else { close(fd); return nil }
            setNonBlocking(fd)
        }
        return fd
    }
}

/// Interface index and name of each local address, for sending relayed traffic out through the interface the app used.
final class InterfaceIndex: @unchecked Sendable {
    static let shared = InterfaceIndex()
    private let lock = NSLock()
    private var map: [[UInt8]: (index: UInt32, name: String)] = [:]
    private var loaded = Date.distantPast

    func index(for ip: [UInt8]) -> UInt32? { entry(ip)?.index }
    func name(for ip: [UInt8]) -> String? { entry(ip)?.name }

    /// The address belongs to a VPN / tunnel interface (traffic inside it is already hidden from the censor).
    func isTunnel(_ ip: [UInt8]) -> Bool {
        guard let n = name(for: ip) else { return false }
        return ["utun", "ipsec", "ppp", "tun", "tap", "wg", "gif", "stf"].contains { n.hasPrefix($0) }
    }

    private func entry(_ ip: [UInt8]) -> (index: UInt32, name: String)? {
        lock.lock()
        defer { lock.unlock() }
        if let e = map[ip] { return e }
        guard Date().timeIntervalSince(loaded) > 2 else { return nil }
        reload()
        return map[ip]
    }

    private func reload() {
        loaded = Date()
        var out: [[UInt8]: (index: UInt32, name: String)] = [:]
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            if let sa = cur.pointee.ifa_addr, let name = cur.pointee.ifa_name {
                let fam = Int32(sa.pointee.sa_family)
                if fam == AF_INET || fam == AF_INET6 {
                    var ss = sockaddr_storage()
                    withUnsafeMutableBytes(of: &ss) { dst in
                        dst.copyMemory(from: UnsafeRawBufferPointer(start: sa, count: Int(sa.pointee.sa_len)))
                    }
                    if let a = SockAddr(storage: ss) { out[a.ip] = (if_nametoindex(name), String(cString: name)) }
                }
            }
            p = cur.pointee.ifa_next
        }
        map = out
    }
}

// MARK: - Blocking socket helpers (DNS fallback, probe)

enum BlockingIO {
    static func setBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
    }

    static func setTimeouts(_ fd: Int32, seconds: Double) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Restricts a socket to one interface (nil: any).
    static func bindInterface(_ fd: Int32, family: Int32, _ index: UInt32?) {
        guard let index else { return }
        if family == AF_INET { Sock.setInt(fd, IPPROTO_IP, IP_BOUND_IF, Int32(index)) }
        else { Sock.setInt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, Int32(index)) }
    }

    /// Connects with a timeout; the socket is left in blocking mode.
    static func connect(_ fd: Int32, to addr: SockAddr, timeout: Double) -> Bool {
        Sock.setNonBlocking(fd)
        let r = addr.withSockaddr { Darwin.connect(fd, $0, $1) }
        if r != 0 {
            guard errno == EINPROGRESS else { return false }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let deadline = Date().addingTimeInterval(timeout)
            while true {
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else { return false }
                let n = poll(&pfd, 1, Int32(left * 1000) + 1)
                if n > 0 { break }
                if n < 0 && errno == EINTR { continue }
                return false
            }
            guard (Sock.getInt(fd, SOL_SOCKET, SO_ERROR) ?? EIO) == 0 else { return false }
        }
        setBlocking(fd)
        return true
    }

    static func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n > 0 { off += n; continue }
            if n < 0 && errno == EINTR { continue }
            return false
        }
        return true
    }

    static func readExact(_ fd: Int32, _ count: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: count)
        var off = 0
        while off < count {
            let n = out[off...].withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n > 0 { off += n; continue }
            if n < 0 && errno == EINTR { continue }
            return nil
        }
        return out
    }

    /// Waits until `fd` is readable. False on timeout.
    static func waitReadable(_ fd: Int32, timeout: Double) -> Bool {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return false }
            let n = poll(&pfd, 1, Int32(left * 1000) + 1)
            if n > 0 { return true }
            if n < 0 && errno == EINTR { continue }
            return false
        }
    }
}
