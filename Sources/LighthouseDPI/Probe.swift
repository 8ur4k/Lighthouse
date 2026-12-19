import Foundation
import Darwin
import LighthouseKit

/// Self-check: a child process running as an ordinary user (pf only redirects users' sockets) opens an HTTPS connection
/// and completes a TLS hello. The service then asks the relay how that connection was handled.
enum Probe {
    static let targets: [(ip: String, host: String)] = [("1.1.1.1", "one.one.one.one"), ("8.8.8.8", "dns.google"),
                                                         ("9.9.9.9", "dns.quad9.net")]

    /// `LighthouseDPI --probe`. Prints "local <port>" once connected, then "tls <ip>" or "noreply <ip>".
    /// Exit codes: 0 TLS answer received, 2 no connection, 3 connected but no answer, 4 could not drop privileges.
    static func runChild() -> Int32 {
        if getuid() == 0 {
            let nobody = UInt32(bitPattern: -2)
            guard setgroups(0, nil) == 0, setgid(nobody) == 0, setuid(nobody) == 0, getuid() == nobody else {
                print("error privileges")
                return 4
            }
        }
        for t in targets {
            guard let addr = SockAddr(ip: t.ip, port: 443) else { continue }
            let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            Sock.setInt(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
            guard BlockingIO.connect(fd, to: addr, timeout: 4) else {
                print("noconnect \(t.ip)")
                continue
            }
            if let local = SockAddr.local(fd) { print("local \(local.port)") }
            fflush(stdout)
            BlockingIO.setTimeouts(fd, seconds: 5)
            guard BlockingIO.writeAll(fd, FakeHello.make(host: t.host)) else {
                print("nowrite \(t.ip)")
                return 3
            }
            // Any TLS record back (handshake or alert) proves the path works end to end.
            if BlockingIO.waitReadable(fd, timeout: 5), let b = BlockingIO.readExact(fd, 1), b[0] == 0x16 || b[0] == 0x15 {
                print("tls \(t.ip)")
                return 0
            }
            print("noreply \(t.ip)")
            return 3
        }
        return 2
    }

    /// The same targets straight from the service: root's sockets are never redirected, so this is the plain path out.
    /// Tells a dead redirect (direct works, the probe does not) from a dead network.
    static func directReachable() -> Bool {
        for t in targets {
            guard let addr = SockAddr(ip: t.ip, port: 443) else { continue }
            let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            Sock.setInt(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
            if BlockingIO.connect(fd, to: addr, timeout: 4) { return true }
        }
        return false
    }

    static func localPort(in output: String) -> UInt16? {
        for line in output.split(separator: "\n") where line.hasPrefix("local ") {
            return UInt16(line.dropFirst(6).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}
