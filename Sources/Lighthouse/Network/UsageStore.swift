import Foundation

/// Persistent per-app network usage history (hourly, per category) and per-host daily totals.
final class UsageStore: @unchecked Sendable {
    static let shared = UsageStore()

    private let queue = DispatchQueue(label: "wt.usage-store", qos: .utility)
    private var db: SQLiteDB?

    struct Delta: Sendable {
        var app: String
        var name: String
        var category: String
        var host: String?
        var bytesIn: Int64
        var bytesOut: Int64
    }

    private var pending: [String: Delta] = [:]
    private var pendingHosts: [String: Delta] = [:]

    private init() {
        queue.async { [self] in
            try? FileManager.default.createDirectory(at: AppPaths.dataDir, withIntermediateDirectories: true)
            db = SQLiteDB(path: AppPaths.dataDir.appendingPathComponent("usage.sqlite").path)
            db?.exec("""
            CREATE TABLE IF NOT EXISTS usage (day TEXT, hour INTEGER, app TEXT, name TEXT, category TEXT, bin INTEGER, bout INTEGER,
              PRIMARY KEY(day, hour, app, category));
            CREATE TABLE IF NOT EXISTS hosts (day TEXT, app TEXT, host TEXT, category TEXT, bin INTEGER, bout INTEGER,
              PRIMARY KEY(day, app, host));
            CREATE TABLE IF NOT EXISTS seen_apps (app TEXT PRIMARY KEY, name TEXT, first_seen REAL);
            CREATE INDEX IF NOT EXISTS usage_day ON usage(day);
            CREATE INDEX IF NOT EXISTS hosts_day ON hosts(day);
            """)
            let cutoff = UsageStore.dayString(Date().addingTimeInterval(-120 * 86400))
            db?.run("DELETE FROM usage WHERE day < ?", [.text(cutoff)])
            db?.run("DELETE FROM hosts WHERE day < ?", [.text(cutoff)])
        }
    }

    static func dayString(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    func add(_ deltas: [Delta]) {
        queue.async { [self] in
            for d in deltas {
                let k = d.app + "|" + d.category
                if var e = pending[k] { e.bytesIn += d.bytesIn; e.bytesOut += d.bytesOut; e.name = d.name; pending[k] = e } else { pending[k] = d }
                if let h = d.host, !h.isEmpty {
                    let hk = d.app + "|" + h
                    if var e = pendingHosts[hk] { e.bytesIn += d.bytesIn; e.bytesOut += d.bytesOut; pendingHosts[hk] = e } else { pendingHosts[hk] = d }
                }
            }
        }
    }

    /// Days with recorded traffic (the Network module's vault; 0 = nothing recorded).
    func dayCount() -> Int {
        queue.sync {
            guard let db, let row = db.query("SELECT COUNT(DISTINCT day) FROM usage").first, let v = row.first else { return 0 }
            if case .int(let n) = v { return Int(n) }
            return 0
        }
    }

    /// Deletes the whole history (removing the Network module with its history ticked).
    func wipe() {
        queue.async { [self] in
            pending.removeAll()
            pendingHosts.removeAll()
            guard let db else { return }
            db.exec("DELETE FROM usage; DELETE FROM hosts; DELETE FROM seen_apps; VACUUM;")
        }
    }

    /// Writes buffered deltas (called every ~30 s and on quit).
    func flush(sync: Bool = false) {
        let work = { [self] in
            guard let db, !(pending.isEmpty && pendingHosts.isEmpty) else { return }
            let now = Date()
            let day = UsageStore.dayString(now)
            let hour = Int64(Calendar.current.component(.hour, from: now))
            db.transaction {
                for d in pending.values where d.bytesIn > 0 || d.bytesOut > 0 {
                    db.run("""
                    INSERT INTO usage(day,hour,app,name,category,bin,bout) VALUES(?,?,?,?,?,?,?)
                    ON CONFLICT(day,hour,app,category) DO UPDATE SET bin=bin+excluded.bin, bout=bout+excluded.bout, name=excluded.name
                    """, [.text(day), .int(hour), .text(d.app), .text(d.name), .text(d.category), .int(d.bytesIn), .int(d.bytesOut)])
                }
                for d in pendingHosts.values where d.bytesIn > 0 || d.bytesOut > 0 {
                    db.run("""
                    INSERT INTO hosts(day,app,host,category,bin,bout) VALUES(?,?,?,?,?,?)
                    ON CONFLICT(day,app,host) DO UPDATE SET bin=bin+excluded.bin, bout=bout+excluded.bout
                    """, [.text(day), .text(d.app), .text(d.host ?? ""), .text(d.category), .int(d.bytesIn), .int(d.bytesOut)])
                }
            }
            pending.removeAll()
            pendingHosts.removeAll()
        }
        if sync { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    /// Demo mode only: writes made-up history rows (day, hour, app, name, category, in, out) and host rows.
    func seedDemo(usage: [(String, Int, String, String, String, Int64, Int64)], hosts: [(String, String, String, String, Int64, Int64)]) {
        queue.sync { [self] in
            guard let db else { return }
            db.transaction {
                for u in usage {
                    _ = db.run("INSERT OR REPLACE INTO usage(day,hour,app,name,category,bin,bout) VALUES(?,?,?,?,?,?,?)",
                           [.text(u.0), .int(Int64(u.1)), .text(u.2), .text(u.3), .text(u.4), .int(u.5), .int(u.6)])
                }
                for h in hosts {
                    _ = db.run("INSERT OR REPLACE INTO hosts(day,app,host,category,bin,bout) VALUES(?,?,?,?,?,?)",
                           [.text(h.0), .text(h.1), .text(h.2), .text(h.3), .int(h.4), .int(h.5)])
                }
            }
        }
    }

    /// Returns true the first time an app is ever seen using the network.
    func markSeen(app: String, name: String, completion: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            guard let db else { completion(false); return }
            let rows = db.query("SELECT first_seen FROM seen_apps WHERE app=?", [.text(app)])
            if rows.isEmpty {
                db.run("INSERT OR IGNORE INTO seen_apps(app,name,first_seen) VALUES(?,?,?)", [.text(app), .text(name), .double(Date().timeIntervalSince1970)])
                completion(true)
            } else {
                completion(false)
            }
        }
    }

    func seenAppsCount() -> Int {
        queue.sync { Int(db?.query("SELECT COUNT(*) FROM seen_apps").first?.first?.int ?? 0) }
    }

    struct AppTotal: Identifiable, Sendable {
        var id: String { app }
        var app: String
        var name: String
        var bytesIn: Int64
        var bytesOut: Int64
        var total: Int64 { bytesIn + bytesOut }
    }

    func appTotals(sinceDays days: Int) -> [AppTotal] {
        let since = UsageStore.dayString(Date().addingTimeInterval(-Double(max(0, days - 1)) * 86400))
        return queue.sync {
            (db?.query("SELECT app, MAX(name), SUM(bin), SUM(bout) FROM usage WHERE day >= ? AND \(UsageStore.internetOnly) GROUP BY app ORDER BY SUM(bin)+SUM(bout) DESC", [.text(since)]) ?? [])
                .map { AppTotal(app: $0[0].text, name: $0[1].text, bytesIn: $0[2].int, bytesOut: $0[3].int) }
        }
    }

    struct DayTotal: Identifiable, Sendable {
        var id: String { day + "|" + app }
        var day: String
        var app: String
        var name: String
        var bytesIn: Int64
        var bytesOut: Int64
        var date: Date {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.date(from: day) ?? Date()
        }
    }

    func dailyByApp(days: Int) -> [DayTotal] {
        let since = UsageStore.dayString(Date().addingTimeInterval(-Double(max(0, days - 1)) * 86400))
        return queue.sync {
            (db?.query("SELECT day, app, MAX(name), SUM(bin), SUM(bout) FROM usage WHERE day >= ? AND \(UsageStore.internetOnly) GROUP BY day, app", [.text(since)]) ?? [])
                .map { DayTotal(day: $0[0].text, app: $0[1].text, name: $0[2].text, bytesIn: $0[3].int, bytesOut: $0[4].int) }
        }
    }

    struct HourPoint: Identifiable, Sendable {
        var id: String { "\(day)-\(hour)" }
        var day: String
        var hour: Int
        var bytesIn: Int64
        var bytesOut: Int64
    }

    func hourly(app: String?, days: Int) -> [HourPoint] {
        let since = UsageStore.dayString(Date().addingTimeInterval(-Double(max(0, days - 1)) * 86400))
        return queue.sync {
            let sql: String
            var params: [SQLiteDB.Value] = [.text(since)]
            if let app {
                sql = "SELECT day, hour, SUM(bin), SUM(bout) FROM usage WHERE day >= ? AND app = ? AND category != 'local' GROUP BY day, hour ORDER BY day, hour"
                params.append(.text(app))
            } else {
                sql = "SELECT day, hour, SUM(bin), SUM(bout) FROM usage WHERE day >= ? AND \(UsageStore.internetOnly) GROUP BY day, hour ORDER BY day, hour"
            }
            return (db?.query(sql, params) ?? []).map { HourPoint(day: $0[0].text, hour: Int($0[1].int), bytesIn: $0[2].int, bytesOut: $0[3].int) }
        }
    }

    func categories(app: String, days: Int) -> [(String, Int64, Int64)] {
        let since = UsageStore.dayString(Date().addingTimeInterval(-Double(max(0, days - 1)) * 86400))
        return queue.sync {
            (db?.query("SELECT category, SUM(bin), SUM(bout) FROM usage WHERE day >= ? AND app = ? GROUP BY category ORDER BY SUM(bin)+SUM(bout) DESC", [.text(since), .text(app)]) ?? [])
                .map { ($0[0].text, $0[1].int, $0[2].int) }
        }
    }

    func hosts(app: String?, days: Int, limit: Int = 200) -> [(app: String, host: String, category: String, bin: Int64, bout: Int64)] {
        let since = UsageStore.dayString(Date().addingTimeInterval(-Double(max(0, days - 1)) * 86400))
        return queue.sync {
            var sql = "SELECT app, host, MAX(category), SUM(bin), SUM(bout) FROM hosts WHERE day >= ?"
            var params: [SQLiteDB.Value] = [.text(since)]
            if let app { sql += " AND app = ?"; params.append(.text(app)) }
            sql += " GROUP BY app, host ORDER BY SUM(bin)+SUM(bout) DESC LIMIT \(limit)"
            return (db?.query(sql, params) ?? []).map { (app: $0[0].text, host: $0[1].text, category: $0[2].text, bin: $0[3].int, bout: $0[4].int) }
        }
    }

    /// SQL condition for internet traffic: the VPN carrier's tunnel and the DPI bypass relay would count every byte
    /// twice, and the local network (iPhone camera, AirDrop, printers, NAS) never reaches the internet.
    static let internetOnly = "category NOT IN ('vpnTunnel', 'local', 'dpiRelay')"

    struct TodayTotal: Sendable {
        var bytesIn: Int64 = 0
        var bytesOut: Int64 = 0
        var local: Int64 = 0
    }

    func todayTotalsByApp() -> [String: TodayTotal] {
        let day = UsageStore.dayString(Date())
        return queue.sync {
            var out: [String: TodayTotal] = [:]
            let sql = """
                SELECT app,
                       SUM(CASE WHEN \(UsageStore.internetOnly) THEN bin ELSE 0 END),
                       SUM(CASE WHEN \(UsageStore.internetOnly) THEN bout ELSE 0 END),
                       SUM(CASE WHEN category = 'local' THEN bin + bout ELSE 0 END)
                FROM usage WHERE day = ? GROUP BY app
                """
            for r in db?.query(sql, [.text(day)]) ?? [] {
                out[r[0].text] = TodayTotal(bytesIn: r[1].int, bytesOut: r[2].int, local: r[3].int)
            }
            return out
        }
    }
}

/// Per-user locations used by the app.
enum AppPaths {
    static var dataDir: URL { LighthouseKit.WT.userDataDir }
    static var rulesFile: URL { dataDir.appendingPathComponent("rules.json") }
    static var activityFile: URL { dataDir.appendingPathComponent("activity.json") }
    static var settingsFile: URL { dataDir.appendingPathComponent("settings.json") }
    static var quarantineDir: URL { dataDir.appendingPathComponent("Quarantine", isDirectory: true) }
    static var capturesDir: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!.appendingPathComponent("Lighthouse Captures", isDirectory: true) }
}
