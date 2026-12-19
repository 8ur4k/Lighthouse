import Foundation
import SwiftUI
import IOBluetooth
import CoreBluetooth
import CoreAudio
import CoreMediaIO
import LighthouseKit

// MARK: - Models ----------------------------------------------------------------------------------

struct BTBattery: Hashable, Sendable { var label: String; var percent: Int }

struct BTDevice: Identifiable, Hashable, Sendable {
    var id: String { address }
    var name: String
    var address: String
    var connected: Bool
    var minorType: String?
    var rssi: Int?
    var batteries: [BTBattery]
    var vendorID: String?
    var productID: String?
    var firmware: String?
    var services: [String]

    var symbol: String {
        let t = (minorType ?? "").lowercased(), n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods.gen3" }
        if t.contains("headphone") || t.contains("headset") { return "headphones" }
        if t.contains("mouse") { return "magicmouse" }
        if t.contains("keyboard") { return "keyboard" }
        if t.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
        if t.contains("gamepad") || t.contains("joystick") || n.contains("controller") { return "gamecontroller" }
        if t.contains("speaker") || n.contains("speaker") || n.contains("homepod") { return "hifispeaker" }
        if n.contains("iphone") { return "iphone" }
        if n.contains("ipad") { return "ipad" }
        if n.contains("macbook") { return "laptopcomputer" }
        if n.contains("watch") { return "applewatch" }
        return "dot.radiowaves.left.and.right"
    }
    var lowestBattery: Int? { batteries.map(\.percent).min() }
    var vendorName: String? {
        switch vendorID?.lowercased() {
        case "0x004c": return "Apple"
        case "0x046d": return "Logitech"
        case "0x005d": return "Realtek / JBL"
        case "0x0075": return "Samsung"
        case "0x0006": return "Microsoft"
        case "0x054c": return "Sony"
        case "0x0057": return "Harman"
        case "0x009e": return "Bose"
        case "0x00e0": return "Google"
        default: return nil
        }
    }
}

struct BTController: Sendable, Equatable {
    var address = ""
    var poweredOn = false
    var discoverable = false
    var chipset = ""
    var transport = ""
    var firmware = ""
}

struct USBDeviceInfo: Identifiable, Hashable, Sendable {
    var id: String { location + name }
    var name: String
    var vendor: String?
    var vendorID: String?
    var productID: String?
    var speed: String?
    var power: String?
    var depth: Int
    var isBus: Bool
    var location: String
    var isHub: Bool { name.lowercased().contains("hub") }
    var symbol: String {
        let n = name.lowercased()
        if isBus { return "point.3.connected.trianglepath.dotted" }
        if isHub { return "cable.connector.horizontal" }
        if n.contains("keyboard") || n.contains("keychron") { return "keyboard" }
        if n.contains("mouse") { return "computermouse" }
        if n.contains("microphone") || n.contains("mic") { return "mic" }
        if n.contains("iphone") { return "iphone" }
        if n.contains("ipad") { return "ipad" }
        if n.contains("disk") || n.contains("ssd") || n.contains("drive") || n.contains("storage") { return "externaldrive" }
        if n.contains("camera") || n.contains("webcam") { return "web.camera" }
        if n.contains("audio") || n.contains("dac") { return "hifispeaker" }
        return "cable.connector"
    }
}

struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    var id: UInt32
    var name: String
    var manufacturer: String
    var hasInput: Bool
    var hasOutput: Bool
    var isDefaultInput: Bool
    var isDefaultOutput: Bool
    var sampleRate: Double
    var transport: String
    var inUse: Bool
}

struct AudioClient: Identifiable, Hashable, Sendable {
    var id: Int32 { pid }
    var pid: Int32
    var name: String
    var bundleID: String?
    var input: Bool
    var output: Bool
}

struct DisplayInfo: Identifiable, Hashable, Sendable {
    var id: UInt32
    var name: String
    var width: Int
    var height: Int
    var pointsWidth: Int
    var pointsHeight: Int
    var refresh: Int
    /// The highest refresh rate the display offers at its current resolution.
    var maxRefresh: Int = 0
    var builtin: Bool
    var main: Bool
    var hdr: Bool
}

struct NearbyDevice: Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String?
    var rssi: Int
    var txPower: Int?
    var company: String?
    var appleType: String?
    var connectable: Bool
    var firstSeen: Date
    var lastSeen: Date
    var sightings: Int
    /// Rough distance in metres from signal strength. The reference is the signal 1 m away: the advertised TX power
    /// is measured at the antenna (about 41 dB stronger) and phones overstate it, so it is kept in a realistic range;
    /// using it as-is put a phone at -56 dBm 2.5 km away. Path-loss exponent 2.5 (indoors); BLE seldom reaches 80 m.
    var distance: Double {
        let reference = txPower.map { min(-45, max(-75, Double($0) - 41)) } ?? -59
        let d = pow(10, (reference - Double(rssi)) / 25)
        return min(max(d, 0.1), 80)
    }
    var isTrackerLike: Bool { appleType == String(localized: "Find My beacon (AirTag or offline Apple device)") || company == "Tile" || company == String(localized: "Samsung (may be a SmartTag)") }
    /// A tracker-like signal that has stayed around for more than 10 minutes.
    var isFollowing: Bool { isTrackerLike && lastSeen.timeIntervalSince(firstSeen) > 600 }
}

// MARK: - Engine ----------------------------------------------------------------------------------

@MainActor
@Observable
final class DevicesModel: NSObject, CBCentralManagerDelegate {
    var controller = BTController()
    var bluetooth: [BTDevice] = []
    var usb: [USBDeviceInfo] = []
    var audioDevices: [AudioDeviceInfo] = []
    var audioClients: [AudioClient] = []
    var cameras: [(name: String, inUse: Bool)] = []
    var displays: [DisplayInfo] = []
    var nearby: [NearbyDevice] = []
    var radarOn = false
    var bluetoothAuthorized: Bool { WT.isDemo || CBManager.authorization == .allowedAlways }
    var lastError: String?
    var cameraInUse: Bool { cameras.contains { $0.inUse } }
    var micClients: [AudioClient] { audioClients.filter(\.input) }

    @ObservationIgnored var onEvent: ((ActivityEvent.Kind, String, String?, Int) -> Void)?
    @ObservationIgnored private var slowTimer: Timer?
    @ObservationIgnored private var fastTimer: Timer?
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var prevBT: [String: Bool] = [:]
    @ObservationIgnored private var prevUSB: Set<String>?
    @ObservationIgnored private var prevMic: Set<Int32> = []
    @ObservationIgnored private var prevCamera = false
    @ObservationIgnored private var nearbyMap: [UUID: NearbyDevice] = [:]
    @ObservationIgnored private var fastScanRunning = false

    /// Multiplies the refresh intervals (Self Control mode; 1 = normal: 12 s slow, 2 s fast).
    @ObservationIgnored private(set) var scale: Double = 1
    private(set) var isRunning = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        refreshSlow()
        refreshFast()
        schedule()
    }

    func stop() {
        isRunning = false
        slowTimer?.invalidate(); slowTimer = nil
        fastTimer?.invalidate(); fastTimer = nil
    }

    func setScale(_ s: Double) {
        guard s != scale else { return }
        scale = s
        if isRunning { schedule() }
    }

    private func schedule() {
        slowTimer?.invalidate(); fastTimer?.invalidate()
        slowTimer = Timer.scheduledTimer(withTimeInterval: 12 * scale, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshSlow() } }
        fastTimer = Timer.scheduledTimer(withTimeInterval: 2 * scale, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshFast() } }
    }

    func refreshSlow() {
        Task.detached(priority: .utility) {
            let (ctrl, bt, usb) = SelfMeter.measure("devices") { () -> (BTController, [BTDevice], [USBDeviceInfo]) in
                let (c, b) = DeviceScanner.bluetooth()
                return (c, b, DeviceScanner.usb())
            }
            await MainActor.run {
                if self.controller != ctrl { self.controller = ctrl }
                self.diffBluetooth(bt)
                let sortedBT = bt.sorted { ($0.connected ? 0 : 1, $0.name) < ($1.connected ? 0 : 1, $1.name) }
                if self.bluetooth != sortedBT { self.bluetooth = sortedBT }
                self.diffUSB(usb)
                if self.usb != usb { self.usb = usb }
                let displays = DeviceScanner.displays()
                if self.displays != displays { self.displays = displays }
            }
        }
    }

    /// Core Audio / CoreMediaIO queries can stall, so they run off the main thread; results are applied on it.
    func refreshFast() {
        guard !fastScanRunning else { return }
        fastScanRunning = true
        Task.detached(priority: .utility) { [weak self] in
            let ((devs, clients), cams) = SelfMeter.measure("devices") { (DeviceScanner.audio(), DeviceScanner.cameras()) }
            await MainActor.run {
                guard let self else { return }
                self.fastScanRunning = false
                self.applyFast(devs, clients, cams)
            }
        }
    }

    private func applyFast(_ devs: [AudioDeviceInfo], _ clients: [AudioClient], _ cams: [(name: String, inUse: Bool)]) {
        // Assign only on change: these refresh every 2 s and every write redraws the views that read them.
        if audioDevices != devs { audioDevices = devs }
        if audioClients != clients { audioClients = clients }
        if cameras.count != cams.count || !zip(cameras, cams).allSatisfy({ $0.name == $1.name && $0.inUse == $1.inUse }) { cameras = cams }
        let micPids = Set(clients.filter(\.input).map(\.pid))
        for pid in micPids.subtracting(prevMic) {
            if let c = clients.first(where: { $0.pid == pid }) { onEvent?(.device, String(localized: "\(c.name) started using the microphone"), nil, 1) }
        }
        for pid in prevMic.subtracting(micPids) {
            let name = IdentityCache.shared.identity(pid: pid).displayName
            onEvent?(.device, String(localized: "\(name) released the microphone"), nil, 0)
        }
        prevMic = micPids
        if cameraInUse != prevCamera {
            onEvent?(.device, cameraInUse ? String(localized: "Camera turned on") : String(localized: "Camera turned off"), nil, cameraInUse ? 1 : 0)
            prevCamera = cameraInUse
        }
        if radarOn { pruneNearby() }
    }

    private func diffBluetooth(_ list: [BTDevice]) {
        var now: [String: Bool] = [:]
        for d in list { now[d.address] = d.connected }
        if !prevBT.isEmpty {
            for d in list where d.connected && prevBT[d.address] != true { onEvent?(.device, String(localized: "\(d.name) connected (Bluetooth)"), nil, 0) }
            for d in list where !d.connected && prevBT[d.address] == true { onEvent?(.device, String(localized: "\(d.name) disconnected (Bluetooth)"), nil, 0) }
        }
        prevBT = now
    }

    private func diffUSB(_ list: [USBDeviceInfo]) {
        let ids = Set(list.filter { !$0.isBus }.map { $0.id })
        if let prev = prevUSB {
            for d in list where !d.isBus && !prev.contains(d.id) { onEvent?(.device, String(localized: "USB device plugged in: \(d.name)"), d.vendor, 1) }
            for id in prev.subtracting(ids) { onEvent?(.device, String(localized: "USB device removed"), id, 0) }
        }
        prevUSB = ids
    }

    // MARK: Bluetooth actions

    func connect(_ d: BTDevice) -> String? {
        guard let dev = IOBluetoothDevice(addressString: d.address) else { return String(localized: "Device not found.") }
        let r = dev.openConnection()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in MainActor.assumeIsolated { self?.refreshSlow() } }
        return r == kIOReturnSuccess ? nil : String(localized: "Could not connect (code \(r)). Make sure the device is on and nearby.")
    }

    func disconnect(_ d: BTDevice) -> String? {
        guard let dev = IOBluetoothDevice(addressString: d.address) else { return String(localized: "Device not found.") }
        let r = dev.closeConnection()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in MainActor.assumeIsolated { self?.refreshSlow() } }
        return r == kIOReturnSuccess ? nil : String(localized: "Could not disconnect (code \(r)).")
    }

    func forget(_ d: BTDevice) -> String? {
        guard let dev = IOBluetoothDevice(addressString: d.address) else { return String(localized: "Device not found.") }
        let sel = Selector(("remove"))
        guard dev.responds(to: sel) else { return String(localized: "This macOS version doesn't let apps forget a device; remove it in System Settings › Bluetooth.") }
        dev.perform(sel)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in MainActor.assumeIsolated { self?.refreshSlow() } }
        return nil
    }

    // MARK: Nearby radar (CoreBluetooth)

    /// Makes macOS ask for Bluetooth access (setup) without starting the radar's scan.
    func requestBluetoothAccess() {
        if central == nil { central = CBCentralManager(delegate: self, queue: DispatchQueue(label: "wt.ble")) }
    }

    func setRadar(_ on: Bool) {
        radarOn = on
        if on {
            if central == nil { central = CBCentralManager(delegate: self, queue: DispatchQueue(label: "wt.ble")) }
            else if central?.state == .poweredOn { central?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]) }
        } else {
            central?.stopScan()
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor in
            if state == .poweredOn, self.radarOn {
                central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
                self.lastError = nil
            } else if state == .unauthorized {
                self.lastError = String(localized: "Bluetooth permission not granted. Allow Lighthouse in System Settings › Privacy › Bluetooth.")
            } else if state == .poweredOff {
                self.lastError = String(localized: "Bluetooth is off.")
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let tx = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? false
        let md = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let (company, appleType) = DeviceScanner.decodeManufacturer(md)
        let rssi = RSSI.intValue
        guard rssi < 0 && rssi > -105 else { return }
        Task { @MainActor in
            let now = Date()
            if var e = self.nearbyMap[id] {
                e.rssi = Int(Double(e.rssi) * 0.6 + Double(rssi) * 0.4)
                e.lastSeen = now
                e.sightings += 1
                if let name { e.name = name }
                if let company { e.company = company }
                if let appleType { e.appleType = appleType }
                if let tx { e.txPower = tx }
                self.nearbyMap[id] = e
            } else {
                self.nearbyMap[id] = NearbyDevice(id: id, name: name, rssi: rssi, txPower: tx, company: company, appleType: appleType, connectable: connectable, firstSeen: now, lastSeen: now, sightings: 1)
            }
        }
    }

    private func pruneNearby() {
        let cutoff = Date().addingTimeInterval(-20)
        nearbyMap = nearbyMap.filter { $0.value.lastSeen > cutoff }
        nearby = nearbyMap.values.sorted { $0.rssi > $1.rssi }
    }

    func eject(_ v: VolumeInfo) -> String? {
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: v.url); return nil } catch { return error.localizedDescription }
    }
}

// MARK: - Scanners --------------------------------------------------------------------------------

enum DeviceScanner {
    static func bluetooth() -> (BTController, [BTDevice]) {
        let out = Shell.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"], timeout: 20)
        guard let data = out.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let root = (json["SPBluetoothDataType"] as? [[String: Any]])?.first else { return (BTController(), []) }
        var c = BTController()
        if let p = root["controller_properties"] as? [String: Any] {
            c.address = p["controller_address"] as? String ?? ""
            c.poweredOn = (p["controller_state"] as? String) == "attrib_on"
            c.discoverable = (p["controller_discoverable"] as? String) == "attrib_on"
            c.chipset = p["controller_chipset"] as? String ?? ""
            c.transport = p["controller_transport"] as? String ?? ""
            c.firmware = p["controller_firmwareVersion"] as? String ?? ""
        }
        var devices: [BTDevice] = []
        for (key, connected) in [("device_connected", true), ("device_not_connected", false)] {
            for entry in root[key] as? [[String: Any]] ?? [] {
                for (name, v) in entry {
                    guard let p = v as? [String: Any] else { continue }
                    var bats: [BTBattery] = []
                    for (k, label) in [("device_batteryLevelMain", String(localized: "Battery")), ("device_batteryLevelLeft", String(localized: "Left")), ("device_batteryLevelRight", String(localized: "Right")), ("device_batteryLevelCase", String(localized: "Case"))] {
                        if let s = p[k] as? String, let n = Int(s.filter(\.isNumber)) { bats.append(BTBattery(label: label, percent: n)) }
                    }
                    var services: [String] = []
                    if let s = p["device_services"] as? String, let open = s.firstIndex(of: "<"), let close = s.lastIndex(of: ">") {
                        services = s[s.index(after: open)..<close].split(separator: " ").map(String.init)
                    }
                    devices.append(BTDevice(name: name, address: p["device_address"] as? String ?? name, connected: connected,
                                            minorType: p["device_minorType"] as? String, rssi: (p["device_rssi"] as? String).flatMap { Int($0) },
                                            batteries: bats, vendorID: p["device_vendorID"] as? String, productID: p["device_productID"] as? String,
                                            firmware: p["device_firmwareVersion"] as? String, services: services))
                }
            }
        }
        return (c, devices)
    }

    static func usb() -> [USBDeviceInfo] {
        let out = Shell.run("/usr/sbin/system_profiler", ["SPUSBHostDataType", "-json"], timeout: 20)
        guard let data = out.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let root = json["SPUSBHostDataType"] as? [[String: Any]] else { return [] }
        var list: [USBDeviceInfo] = []
        func walk(_ items: [[String: Any]], depth: Int) {
            for it in items {
                let isBus = it["USBDeviceKeyLinkSpeed"] == nil
                list.append(USBDeviceInfo(name: it["_name"] as? String ?? "USB", vendor: it["USBDeviceKeyVendorName"] as? String,
                                          vendorID: it["USBDeviceKeyVendorID"] as? String, productID: it["USBDeviceKeyProductID"] as? String,
                                          speed: it["USBDeviceKeyLinkSpeed"] as? String, power: it["USBDeviceKeyPowerAllocation"] as? String,
                                          depth: depth, isBus: isBus, location: it["USBKeyLocationID"] as? String ?? UUID().uuidString))
                walk(it["_items"] as? [[String: Any]] ?? [], depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        // Drop empty buses to keep the tree readable.
        var cleaned: [USBDeviceInfo] = []
        for (i, d) in list.enumerated() {
            if d.isBus, i + 1 >= list.count || list[i + 1].depth <= d.depth { continue }
            cleaned.append(d)
        }
        return cleaned
    }

    static func displays() -> [DisplayInfo] {
        NSScreen.screens.compactMap { s in
            guard let num = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = CGDirectDisplayID(num.uint32Value)
            let mode = CGDisplayCopyDisplayMode(id)
            let modes = (CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode]) ?? []
            let maxRefresh = modes.filter { $0.pixelWidth == mode?.pixelWidth && $0.pixelHeight == mode?.pixelHeight }
                .map { Int($0.refreshRate.rounded()) }.max() ?? 0
            return DisplayInfo(id: id, name: s.localizedName, width: mode?.pixelWidth ?? Int(s.frame.width * s.backingScaleFactor),
                               height: mode?.pixelHeight ?? Int(s.frame.height * s.backingScaleFactor),
                               pointsWidth: Int(s.frame.width), pointsHeight: Int(s.frame.height),
                               refresh: s.maximumFramesPerSecond, maxRefresh: maxRefresh,
                               builtin: CGDisplayIsBuiltin(id) != 0, main: CGDisplayIsMain(id) != 0,
                               hdr: s.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.0)
        }
    }

    // MARK: CoreAudio

    private static func prop<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ initial: T) -> T? {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var v = initial
        var size = UInt32(MemoryLayout<T>.size)
        let r = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, $0) }
        return r == noErr ? v : nil
    }

    private static func stringProp(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let r = AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &cf)
        guard r == noErr, let s = cf?.takeRetainedValue() else { return nil }
        return s as String
    }

    private static func objectList(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func channelCount(_ dev: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func audio() -> ([AudioDeviceInfo], [AudioClient]) {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        let defIn: AudioObjectID = prop(sys, kAudioHardwarePropertyDefaultInputDevice, AudioObjectID(0)) ?? 0
        let defOut: AudioObjectID = prop(sys, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) ?? 0
        var devices: [AudioDeviceInfo] = []
        for d in objectList(sys, kAudioHardwarePropertyDevices) {
            let inCh = channelCount(d, scope: kAudioObjectPropertyScopeInput)
            let outCh = channelCount(d, scope: kAudioObjectPropertyScopeOutput)
            let transport: UInt32 = prop(d, kAudioDevicePropertyTransportType, UInt32(0)) ?? 0
            let running: UInt32 = prop(d, kAudioDevicePropertyDeviceIsRunningSomewhere, UInt32(0)) ?? 0
            let rate: Float64 = prop(d, kAudioDevicePropertyNominalSampleRate, Float64(0)) ?? 0
            let name = stringProp(d, kAudioObjectPropertyName) ?? String(localized: "Audio device")
            if name.hasPrefix("CADefaultDevice") { continue }
            devices.append(AudioDeviceInfo(id: d, name: name, manufacturer: stringProp(d, kAudioObjectPropertyManufacturer) ?? "",
                                           hasInput: inCh > 0, hasOutput: outCh > 0, isDefaultInput: d == defIn, isDefaultOutput: d == defOut,
                                           sampleRate: rate, transport: transportName(transport), inUse: running != 0))
        }
        var clients: [AudioClient] = []
        for p in objectList(sys, kAudioHardwarePropertyProcessObjectList) {
            guard let pid: pid_t = prop(p, kAudioProcessPropertyPID, pid_t(0)), pid > 0 else { continue }
            let inRun: UInt32 = prop(p, kAudioProcessPropertyIsRunningInput, UInt32(0)) ?? 0
            let outRun: UInt32 = prop(p, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0
            guard inRun != 0 || outRun != 0 else { continue }
            let ident = IdentityCache.shared.identity(pid: pid)
            clients.append(AudioClient(pid: pid, name: ident.groupName, bundleID: stringProp(p, kAudioProcessPropertyBundleID), input: inRun != 0, output: outRun != 0))
        }
        return (devices, clients)
    }

    static func transportName(_ t: UInt32) -> String {
        switch t {
        case kAudioDeviceTransportTypeBuiltIn: return String(localized: "Built-in")
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeHDMI: return "HDMI"
        case kAudioDeviceTransportTypeDisplayPort: return "DisplayPort"
        case kAudioDeviceTransportTypeAirPlay: return "AirPlay"
        case kAudioDeviceTransportTypeVirtual: return String(localized: "Virtual")
        case kAudioDeviceTransportTypeAggregate: return String(localized: "Aggregate")
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: return String(localized: "iPhone (Continuity)")
        default: return String(localized: "Other")
        }
    }

    // MARK: Camera (CoreMediaIO)

    static func cameras() -> [(name: String, inUse: Bool)] {
        var addr = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &addr, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &addr, 0, nil, size, &used, &ids) == 0 else { return [] }
        var out: [(String, Bool)] = []
        for id in ids {
            var nAddr = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOObjectPropertyName), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var cf: Unmanaged<CFString>?
            var nUsed: UInt32 = 0
            _ = CMIOObjectGetPropertyData(id, &nAddr, 0, nil, UInt32(MemoryLayout<Unmanaged<CFString>?>.size), &nUsed, &cf)
            let name = cf?.takeRetainedValue() as String? ?? String(localized: "Camera")
            var rAddr = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
            var running: UInt32 = 0
            var rUsed: UInt32 = 0
            _ = CMIOObjectGetPropertyData(id, &rAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &rUsed, &running)
            out.append((name, running != 0))
        }
        return out
    }

    // MARK: BLE manufacturer decoding

    static func decodeManufacturer(_ data: Data?) -> (String?, String?) {
        guard let d = data, d.count >= 2 else { return (nil, nil) }
        let cid = UInt16(d[d.startIndex]) | (UInt16(d[d.startIndex + 1]) << 8)
        let companies: [UInt16: String] = [0x004C: "Apple", 0x0006: "Microsoft", 0x0075: String(localized: "Samsung (may be a SmartTag)"), 0x00E0: "Google", 0x0087: "Garmin",
                                           0x0157: "Huami / Amazfit", 0x038F: "Xiaomi", 0x0059: "Nordic", 0x02E5: "Espressif", 0x0499: "Ruuvi",
                                           0x00D2: "Bose", 0x0310: "Logitech", 0x0171: "Amazon", 0x067C: "Tile", 0x0131: "Cypress", 0x000F: "Broadcom",
                                           0x0002: "Intel", 0x01DA: "Logitech", 0x0822: "Oura", 0x05A7: "Sonos", 0x0059 + 1: "Nordic"]
        let company = companies[cid] ?? String(format: String(localized: "Manufacturer 0x%04X"), cid)
        var appleType: String?
        if cid == 0x004C, d.count >= 3 {
            switch d[d.startIndex + 2] {
            case 0x02: appleType = "iBeacon"
            case 0x05: appleType = "AirDrop"
            case 0x07: appleType = "AirPods / Beats"
            case 0x09: appleType = String(localized: "AirPlay target")
            case 0x0A: appleType = String(localized: "AirPlay source")
            case 0x0C: appleType = "Handoff"
            case 0x0D, 0x0E: appleType = String(localized: "Personal Hotspot")
            case 0x0F: appleType = String(localized: "Nearby Action")
            case 0x10: appleType = "iPhone / iPad / Mac / Watch"
            case 0x12: appleType = String(localized: "Find My beacon (AirTag or offline Apple device)")
            case 0x16: appleType = String(localized: "Find My network")
            default: appleType = String(localized: "Apple device")
            }
        }
        return (company, appleType)
    }
}
