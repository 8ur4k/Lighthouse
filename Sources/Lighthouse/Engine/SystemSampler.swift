import Foundation
import IOKit
import IOKit.ps
import Darwin

struct CoreLoad: Sendable, Hashable {
    var index: Int
    var isEfficiency: Bool
    var user: Double
    var system: Double
    var total: Double { user + system }
}

struct MemoryStats: Sendable {
    var total: UInt64 = 0
    var app: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var cached: UInt64 = 0
    var free: UInt64 = 0
    var used: UInt64 { app + wired + compressed }
    var swapUsed: UInt64 = 0
    var swapTotal: UInt64 = 0
    /// 1 normal, 2 warning, 4 critical
    var pressureLevel: Int = 1
    var pageins: UInt64 = 0
    var pageouts: UInt64 = 0
    var swapins: UInt64 = 0
    var swapouts: UInt64 = 0
    var compressions: UInt64 = 0
}

struct GPUStats: Sendable {
    var model: String = "GPU"
    var utilization: Double = 0
    var renderer: Double = 0
    var tiler: Double = 0
    var memoryInUse: UInt64 = 0
    var memoryAllocated: UInt64 = 0
    var coreCount: Int = 0
}

struct BatteryStats: Sendable {
    var present = false
    var percent: Double = 0
    var isCharging = false
    var externalConnected = false
    var cycleCount = 0
    var healthPercent: Double = 0
    var temperatureC: Double = 0
    var voltage: Double = 0
    var amperage: Double = 0
    var watts: Double { voltage * amperage / 1_000_000 }
    var timeRemainingMinutes: Int?
    var adapterWatts: Int?
    var designCapacity = 0
    var maxCapacity = 0
    var condition: String = ""
}

struct SystemSnapshot: Sendable {
    var time = Date()
    var cores: [CoreLoad] = []
    var cpuUser: Double = 0
    var cpuSystem: Double = 0
    var cpuTotal: Double { cpuUser + cpuSystem }
    var eCoreLoad: Double = 0
    var pCoreLoad: Double = 0
    var memory = MemoryStats()
    var gpu = GPUStats()
    var battery = BatteryStats()
    var diskReadRate: Double = 0
    var diskWriteRate: Double = 0
    var diskReadTotal: UInt64 = 0
    var diskWriteTotal: UInt64 = 0
    var loadAvg: (Double, Double, Double) = (0, 0, 0)
    var bootTime = Date()
    var thermal: ProcessInfo.ThermalState = .nominal
}

/// Samples whole-system metrics. Not thread-safe: call from one serial queue.
final class SystemSampler {
    private var prevTicks: [[UInt32]] = []
    private var prevDisk: (UInt64, UInt64, Date)?
    private let eCoreCount: Int
    private let totalMemory: UInt64
    private let pageSize: UInt64 = UInt64(vm_kernel_page_size)
    let chipName: String
    let modelID: String
    private var gpuCoreCount = 0
    private var gpuModel = "GPU"

    init() {
        eCoreCount = SystemSampler.sysctlInt("hw.perflevel1.logicalcpu") ?? 0
        totalMemory = UInt64(SystemSampler.sysctlInt64("hw.memsize") ?? 0)
        chipName = SystemSampler.sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        modelID = SystemSampler.sysctlString("hw.model") ?? "Mac"
    }

    func sample() -> SystemSnapshot {
        var s = SystemSnapshot()
        sampleCPU(&s)
        s.memory = sampleMemory()
        s.gpu = sampleGPU()
        s.battery = sampleBattery()
        sampleDisk(&s)
        var la = [Double](repeating: 0, count: 3)
        getloadavg(&la, 3)
        s.loadAvg = (la[0], la[1], la[2])
        s.bootTime = SystemSampler.bootTime()
        s.thermal = ProcessInfo.processInfo.thermalState
        return s
    }

    // MARK: CPU
    private func sampleCPU(_ s: inout SystemSnapshot) {
        var numCPU: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &numCPU, &info, &infoCount) == KERN_SUCCESS,
              let info else { return }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        var ticks: [[UInt32]] = []
        for i in 0..<Int(numCPU) {
            let base = Int(CPU_STATE_MAX) * i
            ticks.append([UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                          UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                          UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                          UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])])
        }
        var cores: [CoreLoad] = []
        if prevTicks.count == ticks.count {
            var su = 0.0, ss = 0.0, eSum = 0.0, pSum = 0.0, eN = 0, pN = 0
            for i in 0..<ticks.count {
                let du = Double(ticks[i][0] &- prevTicks[i][0]) + Double(ticks[i][3] &- prevTicks[i][3])
                let ds = Double(ticks[i][1] &- prevTicks[i][1])
                let di = Double(ticks[i][2] &- prevTicks[i][2])
                let tot = max(1, du + ds + di)
                let isE = i < eCoreCount
                let c = CoreLoad(index: i, isEfficiency: isE, user: du / tot * 100, system: ds / tot * 100)
                cores.append(c)
                su += c.user; ss += c.system
                if isE { eSum += c.total; eN += 1 } else { pSum += c.total; pN += 1 }
            }
            let n = Double(max(1, ticks.count))
            s.cpuUser = su / n
            s.cpuSystem = ss / n
            s.eCoreLoad = eN > 0 ? eSum / Double(eN) : 0
            s.pCoreLoad = pN > 0 ? pSum / Double(pN) : 0
        } else {
            cores = (0..<ticks.count).map { CoreLoad(index: $0, isEfficiency: $0 < eCoreCount, user: 0, system: 0) }
        }
        prevTicks = ticks
        s.cores = cores
    }

    // MARK: Memory
    private func sampleMemory() -> MemoryStats {
        var m = MemoryStats()
        m.total = totalMemory
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        if r == KERN_SUCCESS {
            let internalPages = UInt64(stats.internal_page_count)
            let purgeable = UInt64(stats.purgeable_count)
            m.app = (internalPages > purgeable ? internalPages - purgeable : 0) * pageSize
            m.wired = UInt64(stats.wire_count) * pageSize
            m.compressed = UInt64(stats.compressor_page_count) * pageSize
            m.cached = (UInt64(stats.external_page_count) + purgeable) * pageSize
            m.free = (UInt64(stats.free_count) + UInt64(stats.speculative_count)) * pageSize
            m.pageins = stats.pageins
            m.pageouts = stats.pageouts
            m.swapins = stats.swapins
            m.swapouts = stats.swapouts
            m.compressions = stats.compressions
        }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            m.swapUsed = swap.xsu_used
            m.swapTotal = swap.xsu_total
        }
        m.pressureLevel = SystemSampler.sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
        return m
    }

    // MARK: GPU
    private func sampleGPU() -> GPUStats {
        var g = GPUStats()
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) == KERN_SUCCESS else { return g }
        defer { IOObjectRelease(iter) }
        var entry = IOIteratorNext(iter)
        while entry != 0 {
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = props?.takeRetainedValue() as? [String: Any] {
                if let perf = dict["PerformanceStatistics"] as? [String: Any] {
                    g.utilization = max(g.utilization, (perf["Device Utilization %"] as? NSNumber)?.doubleValue ?? 0)
                    g.renderer = max(g.renderer, (perf["Renderer Utilization %"] as? NSNumber)?.doubleValue ?? 0)
                    g.tiler = max(g.tiler, (perf["Tiler Utilization %"] as? NSNumber)?.doubleValue ?? 0)
                    g.memoryInUse += (perf["In use system memory"] as? NSNumber)?.uint64Value ?? 0
                    g.memoryAllocated += (perf["Alloc system memory"] as? NSNumber)?.uint64Value ?? 0
                }
                if let model = dict["model"] as? String { g.model = model }
                if let cores = dict["gpu-core-count"] as? NSNumber { g.coreCount = cores.intValue }
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iter)
        }
        return g
    }

    /// Cumulative GPU time (ns) per pid from the AGX user clients (Apple Silicon).
    /// GPU time per process. The GPU user clients are not "registered" IOServices, so a matching lookup finds
    /// none of them: walk the children of each accelerator instead (about 1 ms).
    static func gpuTimeByPid() -> [Int32: UInt64] {
        var result: [Int32: UInt64] = [:]
        var accIter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accIter) == KERN_SUCCESS else { return result }
        defer { IOObjectRelease(accIter) }
        var acc = IOIteratorNext(accIter)
        while acc != 0 {
            var it: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(acc, kIOServicePlane, &it) == KERN_SUCCESS {
                var child = IOIteratorNext(it)
                while child != 0 {
                    // "pid 428, WindowServer"
                    if let creator = IORegistryEntryCreateCFProperty(child, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? String,
                       let pid = Int32(creator.replacingOccurrences(of: "pid ", with: "").split(separator: ",").first?
                        .trimmingCharacters(in: .whitespaces) ?? "") {
                        var total: UInt64 = 0
                        if let usage = IORegistryEntryCreateCFProperty(child, "AppUsage" as CFString, kCFAllocatorDefault, 0)?
                            .takeRetainedValue() as? [[String: Any]] {
                            for u in usage { total += (u["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0 }
                        }
                        result[pid, default: 0] += total
                    }
                    IOObjectRelease(child)
                    child = IOIteratorNext(it)
                }
                IOObjectRelease(it)
            }
            IOObjectRelease(acc)
            acc = IOIteratorNext(accIter)
        }
        return result
    }

    // MARK: Battery
    private func sampleBattery() -> BatteryStats {
        var b = BatteryStats()
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return b }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = props?.takeRetainedValue() as? [String: Any] else { return b }
        func num(_ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        b.present = (d["BatteryInstalled"] as? Bool) ?? true
        b.isCharging = (d["IsCharging"] as? Bool) ?? false
        b.externalConnected = (d["ExternalConnected"] as? Bool) ?? false
        b.cycleCount = Int(num("CycleCount") ?? 0)
        b.designCapacity = Int(num("DesignCapacity") ?? 0)
        b.maxCapacity = Int(num("AppleRawMaxCapacity") ?? num("NominalChargeCapacity") ?? num("MaxCapacity") ?? 0)
        if b.designCapacity > 0 && b.maxCapacity > 0 { b.healthPercent = min(100, Double(b.maxCapacity) / Double(b.designCapacity) * 100) }
        if let cur = num("AppleRawCurrentCapacity"), b.maxCapacity > 0 { b.percent = min(100, cur / Double(b.maxCapacity) * 100) }
        else if let cur = num("CurrentCapacity") { b.percent = cur }
        b.temperatureC = (num("Temperature") ?? 0) / 100
        b.voltage = num("Voltage") ?? 0
        var amp = num("Amperage") ?? num("InstantAmperage") ?? 0
        if amp > 32767 { amp -= 65536 }
        b.amperage = amp
        if let t = num("TimeRemaining"), t > 0, t < 6000 { b.timeRemainingMinutes = Int(t) }
        if let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
           let w = adapter[kIOPSPowerAdapterWattsKey] as? NSNumber {
            b.adapterWatts = w.intValue
        }
        b.condition = b.healthPercent >= 80 || b.healthPercent == 0 ? "Normal" : String(localized: "Service recommended")
        return b
    }

    // MARK: Disk I/O
    private func sampleDisk(_ s: inout SystemSnapshot) {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iter) }
        var r: UInt64 = 0, w: UInt64 = 0
        var entry = IOIteratorNext(iter)
        while entry != 0 {
            if let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
                r += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                w += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iter)
        }
        let now = Date()
        if let p = prevDisk {
            let dt = max(0.1, now.timeIntervalSince(p.2))
            s.diskReadRate = Double(r &- p.0) / dt
            s.diskWriteRate = Double(w &- p.1) / dt
            if r < p.0 { s.diskReadRate = 0 }
            if w < p.1 { s.diskWriteRate = 0 }
        }
        s.diskReadTotal = r
        s.diskWriteTotal = w
        prevDisk = (r, w, now)
    }

    // MARK: sysctl helpers
    static func sysctlInt(_ name: String) -> Int? {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
        return Int(v)
    }

    static func sysctlInt64(_ name: String) -> Int64? {
        var v: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
        return v
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    static func bootTime() -> Date {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return Date() }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }
}

/// "macOS 27.2 (26B123)". ProcessInfo's own string is localized (e.g. "Version 27.2 (Build 26B123)" changes with the language).
enum OSInfo {
    static let display: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let number = v.patchVersion > 0 ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "\(v.majorVersion).\(v.minorVersion)"
        var size = 0
        var build = ""
        if sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 1 {
            var buf = [CChar](repeating: 0, count: size)
            if sysctlbyname("kern.osversion", &buf, &size, nil, 0) == 0 { build = String(cString: buf) }
        }
        return build.isEmpty ? "macOS \(number)" : "macOS \(number) (\(build))"
    }()
}
