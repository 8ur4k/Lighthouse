import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// Keeps this Mac from falling asleep by itself while it has mains power; the screen may turn off. On the main thread.
final class Power {
    static let hasBattery: Bool = {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return list.contains { (IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any])?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }
    }()

    private var assertion: IOPMAssertionID = 0
    private var source: CFRunLoopSource?

    /// Listens for the plug only while it matters.
    func hold(_ on: Bool) {
        guard on != (source != nil) else { return }
        if on {
            source = IOPSNotificationCreateRunLoopSource({ me in Unmanaged<Power>.fromOpaque(me!).takeUnretainedValue().look() }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        } else {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            source = nil
        }
        look()
    }

    private func look() {
        let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let plugged = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPSACPowerValue
        let want = source != nil && plugged
        if want, assertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "PharOS Connect" as CFString, &assertion)
        } else if !want, assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
    }
}
