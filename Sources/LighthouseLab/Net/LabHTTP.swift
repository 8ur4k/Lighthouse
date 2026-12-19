import Foundation

/// Reads HTTP/1.x message heads out of a byte stream (one direction of a connection). Bodies are skipped by their
/// length; a request body's first bytes are kept as a preview (the lab's data is made up, so nothing real leaks).
final class HTTPSniffer {
    struct Head { let first: String; let headers: [String: String]; var bodyPreview: Bytes = [] }
    private var buf = Bytes()
    private var skip = 0
    private var stopped = false
    private var pending: Head?
    private var previewWanted = 0
    let isRequest: Bool
    var onHead: (Head) -> Void = { _ in }

    init(request: Bool) { isRequest = request }

    static func looksLikeHTTP(_ b: Bytes) -> Bool {
        let s = String(decoding: b.prefix(8), as: UTF8.self)
        return ["GET ", "POST ", "PUT ", "HEAD ", "DELETE ", "OPTIONS ", "PATCH ", "CONNECT "].contains { s.hasPrefix($0) }
    }

    func feed(_ data: Bytes) {
        guard !stopped else { return }
        var d = data[...]
        while !d.isEmpty || !buf.isEmpty {
            if skip > 0 {
                let n = min(skip, d.count)
                if previewWanted > 0, var p = pending {
                    let take = min(previewWanted, n)
                    p.bodyPreview += d.prefix(take)
                    previewWanted -= take
                    pending = p
                }
                d = d.dropFirst(n); skip -= n
                if skip == 0, let p = pending { pending = nil; onHead(p) }
                if d.isEmpty { return }
            }
            buf += d; d = []
            guard let end = Self.headEnd(buf) else {
                if buf.count > 65536 { stopped = true }
                return
            }
            let text = String(decoding: buf[0..<end], as: UTF8.self)
            let rest = Bytes(buf[(end + 4)...])
            buf = []
            var lines = text.components(separatedBy: "\r\n")
            let first = lines.removeFirst()
            var headers: [String: String] = [:]
            for l in lines { if let c = l.firstIndex(of: ":") { headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces) } }
            let head = Head(first: first, headers: headers)
            if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
                onHead(head); stopped = true; return      // later messages of this stream are not followed
            }
            let length = Int(headers["content-length"] ?? "") ?? 0
            if !isRequest, length == 0, headers["content-length"] == nil, !first.contains(" 204 "), !first.contains(" 304 ") {
                onHead(head); stopped = true; return      // body until the connection closes
            }
            if length > 0 {
                skip = length
                pending = head
                previewWanted = isRequest ? min(length, 1024) : 0
            } else { onHead(head) }
            d = rest[...]
        }
    }

    private static func headEnd(_ b: Bytes) -> Int? {
        guard b.count >= 4 else { return nil }
        for i in 0...(b.count - 4) where b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10 { return i }
        return nil
    }
}

/// Pairs requests with their responses on one connection and writes one "http" log line per exchange.
final class HTTPExchangeLog {
    private let log: LabNetLog
    private let base: [String: Any]
    private var waiting: [HTTPSniffer.Head] = []
    let requests = HTTPSniffer(request: true)
    let responses = HTTPSniffer(request: false)
    private(set) var count = 0

    init(log: LabNetLog, base: [String: Any]) {
        self.log = log; self.base = base
        requests.onHead = { [weak self] h in self?.waiting.append(h) }
        responses.onHead = { [weak self] h in
            guard let self else { return }
            let req = self.waiting.isEmpty ? nil : self.waiting.removeFirst()
            self.write(req, h)
        }
    }

    func finish() { for r in waiting { write(r, nil) }; waiting = [] }

    private func write(_ req: HTTPSniffer.Head?, _ resp: HTTPSniffer.Head?) {
        guard req != nil || resp != nil else { return }
        count += 1
        var o = base
        if let req {
            let parts = req.first.split(separator: " ", maxSplits: 2)
            o["method"] = parts.first.map(String.init) ?? ""
            o["path"] = parts.count > 1 ? String(parts[1].prefix(500)) : ""
            if let h = req.headers["host"] { o["host"] = h }
            if let ua = req.headers["user-agent"] { o["userAgent"] = String(ua.prefix(200)) }
            if let ct = req.headers["content-type"] { o["requestType"] = ct }
            if let l = req.headers["content-length"] { o["requestBytes"] = Int(l) ?? 0 }
            if !req.bodyPreview.isEmpty { o["bodyPreview"] = Self.printable(req.bodyPreview) }
        }
        if let resp {
            let parts = resp.first.split(separator: " ", maxSplits: 2)
            o["status"] = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            if let ct = resp.headers["content-type"] { o["responseType"] = ct }
            if let l = resp.headers["content-length"] { o["responseBytes"] = Int(l) ?? 0 }
            if let loc = resp.headers["location"] { o["location"] = String(loc.prefix(300)) }
        }
        log.write("http", o)
    }

    static func printable(_ b: Bytes) -> String {
        String(b.prefix(1024).map { (32...126).contains($0) || $0 == 10 || $0 == 9 ? Character(UnicodeScalar($0)) : "·" })
    }
}

/// The fake internet's web server: every request gets a plain, believable answer.
final class FakeHTTPServer {
    private let sniffer = HTTPSniffer(request: true)
    var send: (Bytes) -> Void = { _ in }

    init() {
        sniffer.onHead = { [weak self] h in self?.respond(h) }
    }

    func feed(_ b: Bytes) { sniffer.feed(b) }

    private func respond(_ h: HTTPSniffer.Head) {
        let parts = h.first.split(separator: " ")
        let method = parts.first.map(String.init) ?? "GET"
        let path = (parts.count > 1 ? String(parts[1]) : "/").lowercased()
        let accept = (h.headers["accept"] ?? "").lowercased()
        var type = "text/html; charset=utf-8"
        var body = Bytes("<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title></title></head><body></body></html>".utf8)
        if accept.contains("json") || path.hasSuffix(".json") || path.contains("/api") || method == "POST" {
            type = "application/json"; body = Bytes("{\"status\":\"ok\"}".utf8)
        } else if [".zip", ".dmg", ".pkg", ".bin", ".exe", ".gz", ".sh", ".app", ".tar"].contains(where: { path.hasSuffix($0) }) {
            type = "application/octet-stream"; body = []
        } else if [".png", ".jpg", ".gif", ".ico", ".svg", ".css", ".js"].contains(where: { path.hasSuffix($0) }) {
            type = path.hasSuffix(".css") ? "text/css" : path.hasSuffix(".js") ? "application/javascript" : "application/octet-stream"; body = []
        }
        let date = Self.httpDate.string(from: Date())
        let r = "HTTP/1.1 200 OK\r\nServer: nginx\r\nDate: \(date)\r\nContent-Type: \(type)\r\nContent-Length: \(method == "HEAD" ? 0 : body.count)\r\nConnection: keep-alive\r\n\r\n"
        if method == "HEAD" { body = [] }
        send(Bytes(r.utf8) + body)
    }

    private static let httpDate: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"; return f
    }()
}

enum TLSHello {
    static func isClientHello(_ b: Bytes) -> Bool { b.count >= 6 && b[0] == 0x16 && b[1] == 3 && b[5] == 1 }

    /// The server name of a ClientHello (nil when it has none or is cut short).
    static func serverName(_ b: Bytes) -> String? {
        guard isClientHello(b), b.count > 43 else { return nil }
        var i = 9 + 2 + 32                       // record + handshake headers, version, random
        guard i < b.count else { return nil }
        i += 1 + Int(b[i])                       // session id
        guard i + 2 <= b.count else { return nil }
        i += 2 + Int(b.u16(i))                   // cipher suites
        guard i < b.count else { return nil }
        i += 1 + Int(b[i])                       // compression
        guard i + 2 <= b.count else { return nil }
        let extEnd = min(b.count, i + 2 + Int(b.u16(i)))
        i += 2
        while i + 4 <= extEnd {
            let type = b.u16(i), len = Int(b.u16(i + 2))
            let body = i + 4
            if type == 0, body + 5 <= extEnd {
                let nameLen = Int(b.u16(body + 3))
                guard body + 5 + nameLen <= extEnd else { return nil }
                return String(decoding: b[(body + 5)..<(body + 5 + nameLen)], as: UTF8.self).lowercased()
            }
            i = body + len
        }
        return nil
    }
}
