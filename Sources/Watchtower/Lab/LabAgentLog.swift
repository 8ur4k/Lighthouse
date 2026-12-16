import Foundation

/// The detailed mode's record: what the recorder inside the lab Mac sent (Apple's eslogger as JSON lines, or fs_usage
/// lines when eslogger was not allowed). Gives each change its program and lists the programs that ran.
enum LabAgentLog {
    struct Event {
        var t: Date
        var process: String          // executable path
        var pid: Int
        var ppid: Int
        var op: String               // create | write | rename | delete | exec | loginItem
        var path: String             // lab Mac path
    }

    /// The recorder's own tools and macOS's busy background processes.
    static let ignored: Set<String> = ["nc", "grep", "eslogger", "fs_usage", "sleep", "kill"]

    static func read(_ url: URL, day: Date) -> (mode: String, events: [Event]) {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return ("", []) }
        defer { try? fh.close() }
        let data = (try? fh.readToEnd()) ?? Data()
        var mode = ""
        var out: [Event] = []
        let iso = ISO8601DateFormatter()
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: day)
        var recorderPids = Set<Int>()
        for raw in data.split(separator: UInt8(ascii: "\n")) {
            guard !raw.isEmpty else { continue }
            if raw.first == UInt8(ascii: "#") {
                let l = String(decoding: raw, as: UTF8.self)
                if l.hasPrefix("#mode ") { mode = String(l.dropFirst(6)) }
                continue
            }
            if raw.first == UInt8(ascii: "{") {
                guard let o = (try? JSONSerialization.jsonObject(with: Data(raw))) as? [String: Any],
                      let ev = o["event"] as? [String: Any], let (kind, body) = ev.first, let body = body as? [String: Any] else { continue }
                let proc = o["process"] as? [String: Any]
                let exe = ((proc?["executable"] as? [String: Any])?["path"] as? String) ?? ""
                let pid = ((proc?["audit_token"] as? [String: Any])?["pid"] as? Int) ?? 0
                let ppid = proc?["ppid"] as? Int ?? 0
                let t = (o["time"] as? String).flatMap { iso.date(from: String($0.prefix(19)) + "Z") } ?? day
                if exe.hasSuffix("/recorder.sh") || recorderPids.contains(ppid) { recorderPids.insert(pid) }
                if recorderPids.contains(pid) || ignored.contains((exe as NSString).lastPathComponent) { continue }
                func file(_ f: Any?) -> String? { ((f as? [String: Any])?["path"] as? String) }
                func dest(_ d: Any?) -> String? {
                    guard let d = d as? [String: Any] else { return nil }
                    if let p = file(d["existing_file"]) { return p }
                    if let n = d["new_path"] as? [String: Any], let dir = file(n["dir"]), let name = n["filename"] as? String { return dir + "/" + name }
                    return nil
                }
                var op = "", path = ""
                switch kind {
                case "exec": op = "exec"; path = file((body["target"] as? [String: Any])?["executable"]) ?? ""
                    if let args = body["args"] as? [String], args.count > 1, path.hasPrefix("/bin/"), args[1].hasPrefix("/") { path = args[1] }
                case "create": op = "create"; path = dest(body["destination"]) ?? ""
                case "rename": op = "rename"; path = dest(body["destination"]) ?? ""
                case "unlink": op = "delete"; path = file(body["target"]) ?? ""
                case "close": op = "write"; path = file(body["target"]) ?? ""
                case "btm_launch_item_add":
                    op = "loginItem"
                    let item = body["item"] as? [String: Any]
                    path = (body["executable_path"] as? String) ?? (item?["item_url"] as? String) ?? ""
                default: continue
                }
                if path.isEmpty { continue }
                out.append(Event(t: t, process: exe, pid: pid, ppid: ppid, op: op, path: path))
            } else {
                // fs_usage -w: time, call, …, path, elapsed, process.pid
                let line = String(decoding: raw, as: UTF8.self)
                let f = line.split(separator: " ", omittingEmptySubsequences: true)
                guard f.count >= 4, let slash = f.firstIndex(where: { $0.hasPrefix("/") }) else { continue }
                let call = String(f[1])
                let procTok = String(f[f.count - 1])
                let name = procTok.split(separator: ".").dropLast().joined(separator: ".")
                let pid = Int(procTok.split(separator: ".").last ?? "") ?? 0
                if ignored.contains(name) { continue }
                // The path may contain spaces: from the first "/" to before the elapsed time.
                var end = f.count - 1
                if end - 1 > slash, Double(f[end - 1]) != nil { end -= 1 }
                let path = f[slash..<end].joined(separator: " ")
                var op = ""
                switch call {
                case "open":
                    guard let flags = f.first(where: { $0.hasPrefix("(") }), flags.contains("W") || flags.contains("C") else { continue }
                    op = flags.contains("C") ? "create" : "write"
                case "creat", "mkdir", "symlink", "link": op = "create"
                case "rename", "renameat": op = "rename"
                case "unlink", "unlinkat", "rmdir": op = "delete"
                case "WrData", "truncate": op = "write"
                case "exec", "execve", "posix_spawn": op = "exec"
                default: continue
                }
                let parts = f[0].split(separator: ":")
                var t = day
                if parts.count == 3, let h = Int(parts[0]), let m = Int(parts[1]), let s = Double(parts[2]) {
                    t = dayStart.addingTimeInterval(Double(h * 3600 + m * 60) + s)
                }
                out.append(Event(t: t, process: name, pid: pid, ppid: 0, op: op, path: path))
            }
        }
        return (mode, out)
    }
}
