import Foundation
import Darwin

/// Counts the CPU time Watchtower's own features spend inside the app process (Self Control screen). Code wraps a
/// short piece of work in `measure("feature") { … }`; the time the calling thread spent on the CPU during it is added
/// to that feature. Cost: two thread clock reads (well under a microsecond). Keep measured blocks short (one sample,
/// one directory, one parse): a total lands only when its block ends, so a block that runs for a minute would show up
/// as one spike.
public enum SelfMeter {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var totals: [String: UInt64] = [:]
    /// Part of the totals measured on the main thread (subtracted from the interface's own share).
    private nonisolated(unsafe) static var onMain: UInt64 = 0

    @inline(__always)
    public static func measure<T>(_ key: String, _ body: () throws -> T) rethrows -> T {
        let t0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        defer {
            let dt = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) &- t0
            let main = pthread_main_np() != 0
            lock.lock()
            totals[key, default: 0] &+= dt
            if main { onMain &+= dt }
            lock.unlock()
        }
        return try body()
    }

    /// Cumulative nanoseconds per feature and the part of them spent on the main thread.
    public static func snapshot() -> (totals: [String: UInt64], onMain: UInt64) {
        lock.lock(); defer { lock.unlock() }
        return (totals, onMain)
    }
}

/// CPU time of each thread of this process, read with the Mach thread calls (no privileges needed for our own task).
public enum OwnThreads {
    public struct Sample: Sendable {
        public var id: UInt64
        public var cpuNanos: UInt64
        public var name: String
        public var isMain: Bool
    }

    /// The main thread's Mach port in this task; read once on the main thread.
    public nonisolated(unsafe) static var mainPort: mach_port_t = 0

    public static func rememberMainThread() {
        if pthread_main_np() != 0 { mainPort = pthread_mach_thread_np(pthread_self()) }
    }

    public static func sample() -> [Sample] {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return [] }
        defer {
            for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        }
        var out: [Sample] = []
        out.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let th = list[i]
            var basic = thread_basic_info()
            var bc = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
            let r1 = withUnsafeMutablePointer(to: &basic) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(bc)) { thread_info(th, thread_flavor_t(THREAD_BASIC_INFO), $0, &bc) }
            }
            guard r1 == KERN_SUCCESS else { continue }
            var ident = thread_identifier_info()
            var ic = mach_msg_type_number_t(MemoryLayout<thread_identifier_info>.size / MemoryLayout<integer_t>.size)
            let r2 = withUnsafeMutablePointer(to: &ident) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(ic)) { thread_info(th, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &ic) }
            }
            let ns = UInt64(basic.user_time.seconds + basic.system_time.seconds) * 1_000_000_000
                + UInt64(basic.user_time.microseconds + basic.system_time.microseconds) * 1000
            var name = ""
            if let pt = pthread_from_mach_thread_np(th) {
                var buf = [CChar](repeating: 0, count: 64)
                if pthread_getname_np(pt, &buf, buf.count) == 0 { name = String(cString: buf) }
            }
            out.append(Sample(id: r2 == KERN_SUCCESS ? ident.thread_id : UInt64(th), cpuNanos: ns, name: name, isMain: th == mainPort))
        }
        return out
    }
}
