import Foundation
import Darwin

/// Raw cumulative resource counters for one process (libproc). Times are in nanoseconds.
public struct ProcCounters: Sendable, Codable, Hashable {
    public var pid: Int32
    public var cpuNanos: UInt64
    public var footprint: UInt64
    public var resident: UInt64
    public var diskRead: UInt64
    public var diskWrite: UInt64
    public var energyNJ: UInt64
    public var wakeups: UInt64
    public var threads: Int32
    public var instructions: UInt64
    public var cycles: UInt64

    public var asArray: [JSONValue] {
        [.num(pid), .num(Double(cpuNanos)), .num(Double(footprint)), .num(Double(resident)), .num(Double(diskRead)),
         .num(Double(diskWrite)), .num(Double(energyNJ)), .num(Double(wakeups)), .num(threads),
         .num(Double(instructions)), .num(Double(cycles))]
    }

    public init?(array a: [JSONValue]) {
        guard a.count >= 9 else { return nil }
        pid = Int32(a[0].intValue ?? -1)
        cpuNanos = UInt64(max(0, a[1].doubleValue ?? 0))
        footprint = UInt64(max(0, a[2].doubleValue ?? 0))
        resident = UInt64(max(0, a[3].doubleValue ?? 0))
        diskRead = UInt64(max(0, a[4].doubleValue ?? 0))
        diskWrite = UInt64(max(0, a[5].doubleValue ?? 0))
        energyNJ = UInt64(max(0, a[6].doubleValue ?? 0))
        wakeups = UInt64(max(0, a[7].doubleValue ?? 0))
        threads = Int32(a[8].intValue ?? 0)
        instructions = a.count > 9 ? UInt64(max(0, a[9].doubleValue ?? 0)) : 0
        cycles = a.count > 10 ? UInt64(max(0, a[10].doubleValue ?? 0)) : 0
    }

    public init(pid: Int32, cpuNanos: UInt64, footprint: UInt64, resident: UInt64, diskRead: UInt64, diskWrite: UInt64,
                energyNJ: UInt64, wakeups: UInt64, threads: Int32, instructions: UInt64, cycles: UInt64) {
        self.pid = pid; self.cpuNanos = cpuNanos; self.footprint = footprint; self.resident = resident
        self.diskRead = diskRead; self.diskWrite = diskWrite; self.energyNJ = energyNJ; self.wakeups = wakeups
        self.threads = threads; self.instructions = instructions; self.cycles = cycles
    }

    private static let timebase: (UInt64, UInt64) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (UInt64(tb.numer), UInt64(max(1, tb.denom)))
    }()

    /// Mach absolute time units (Apple Silicon: 125/3 ns per tick) to nanoseconds.
    public static func machToNanos(_ t: UInt64) -> UInt64 {
        let (n, d) = timebase
        if n == d { return t }
        return t / d * n + (t % d) * n / d
    }

    /// Reads counters for `pid`. Returns nil when not permitted (e.g. root processes for a normal user).
    public static func read(pid: Int32) -> ProcCounters? {
        var ru = rusage_info_v6()
        let r = withUnsafeMutablePointer(to: &ru) { p in
            p.withMemoryRebound(to: Optional<rusage_info_t>.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        guard r == 0 else { return nil }
        var ti = proc_taskinfo()
        let tn = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, Int32(MemoryLayout<proc_taskinfo>.size))
        let threads: Int32 = tn == Int32(MemoryLayout<proc_taskinfo>.size) ? ti.pti_threadnum : 0
        return ProcCounters(
            pid: pid,
            cpuNanos: machToNanos(ru.ri_user_time &+ ru.ri_system_time),
            footprint: ru.ri_phys_footprint,
            resident: ru.ri_resident_size,
            diskRead: ru.ri_diskio_bytesread,
            diskWrite: ru.ri_diskio_byteswritten,
            energyNJ: ru.ri_energy_nj,
            wakeups: ru.ri_pkg_idle_wkups &+ ru.ri_interrupt_wkups,
            threads: threads,
            instructions: ru.ri_instructions,
            cycles: ru.ri_cycles)
    }
}

/// Basic process table entry from sysctl(KERN_PROC_ALL) — available for every process without privileges.
public struct KProcEntry: Sendable {
    public var pid: Int32
    public var ppid: Int32
    public var uid: uid_t
    public var comm: String
    public var startTime: Date
    public var isTranslated: Bool
    public var isStopped: Bool
    public var isZombie: Bool

    public static func all() -> [KProcEntry] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        size += size / 8
        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        let n = size / MemoryLayout<kinfo_proc>.stride
        var out: [KProcEntry] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            var kp = procs[i]
            let pid = kp.kp_proc.p_pid
            let comm = withUnsafeBytes(of: &kp.kp_proc.p_comm) { raw -> String in
                let bytes = raw.bindMemory(to: UInt8.self)
                let len = bytes.firstIndex(of: 0) ?? bytes.count
                return String(decoding: bytes.prefix(len), as: UTF8.self)
            }
            let tv = kp.kp_proc.p_starttime
            let start = Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
            let flags = kp.kp_proc.p_flag
            let stat = kp.kp_proc.p_stat
            out.append(KProcEntry(pid: pid, ppid: kp.kp_eproc.e_ppid, uid: kp.kp_eproc.e_ucred.cr_uid, comm: comm,
                                  startTime: start, isTranslated: (flags & 0x00020000) != 0,
                                  isStopped: stat == 4 /* SSTOP */, isZombie: stat == 5 /* SZOMB */))
        }
        return out
    }
}
