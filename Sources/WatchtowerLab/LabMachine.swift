import Foundation
import Virtualization
import WatchtowerKit

/// The lab Mac's hardware. Kept as close to an ordinary 13-inch Mac as Apple's virtual hardware allows: a common
/// screen, an Apple network card address that stays the same, no shared folders, no clipboard, no microphone.
/// (What cannot be hidden: the model reports itself as a virtual Mac, and there is no Wi-Fi, Bluetooth or battery.)
enum LabMachine {
    struct Files {
        let dir: URL
        var disk: URL { dir.appendingPathComponent("disk.img") }
        var aux: URL { dir.appendingPathComponent("aux.img") }
        var hardware: URL { dir.appendingPathComponent("hw.bin") }
        var identifier: URL { dir.appendingPathComponent("mid.bin") }
        var mac: URL { dir.appendingPathComponent("mac.txt") }
    }

    static let diskSize: UInt64 = 72 << 30            // sparse: only what is written takes space

    static func cpuCount() -> Int {
        let host = ProcessInfo.processInfo.processorCount
        return max(VZVirtualMachineConfiguration.minimumAllowedCPUCount, min(4, host - 2))
    }

    static func memorySize() -> UInt64 {
        let host = ProcessInfo.processInfo.physicalMemory
        let want: UInt64 = host >= 24 << 30 ? 8 << 30 : 4 << 30
        return max(VZVirtualMachineConfiguration.minimumAllowedMemorySize, min(want, VZVirtualMachineConfiguration.maximumAllowedMemorySize))
    }

    /// New, empty machine files for installing macOS.
    static func create(_ f: Files, hardware: VZMacHardwareModel) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: f.dir, withIntermediateDirectories: true)
        _ = try VZMacAuxiliaryStorage(creatingStorageAt: f.aux, hardwareModel: hardware, options: [.allowOverwrite])
        try hardware.dataRepresentation.write(to: f.hardware)
        try VZMacMachineIdentifier().dataRepresentation.write(to: f.identifier)
        fm.createFile(atPath: f.disk.path, contents: nil)
        let h = try FileHandle(forWritingTo: f.disk)
        try h.truncate(atOffset: diskSize)
        try h.close()
        // An Apple network card address (Apple's own prefix), the same on every run of this lab Mac.
        let tail = (0..<3).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined(separator: ":")
        try ("a4:83:e7:" + tail).write(to: f.mac, atomically: true, encoding: .utf8)
    }

    static func configuration(_ f: Files, network: VZNetworkDeviceAttachment?) throws -> VZVirtualMachineConfiguration {
        guard let hw = VZMacHardwareModel(dataRepresentation: try Data(contentsOf: f.hardware)),
              let id = VZMacMachineIdentifier(dataRepresentation: try Data(contentsOf: f.identifier)) else {
            throw NSError(domain: "lab", code: 1, userInfo: [NSLocalizedDescriptionKey: "The lab Mac's hardware files are damaged."])
        }
        let platform = VZMacPlatformConfiguration()
        platform.hardwareModel = hw
        platform.machineIdentifier = id
        platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: f.aux)

        let c = VZVirtualMachineConfiguration()
        c.platform = platform
        c.bootLoader = VZMacOSBootLoader()
        c.cpuCount = cpuCount()
        c.memorySize = memorySize()
        let g = VZMacGraphicsDeviceConfiguration()
        g.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: 2560, heightInPixels: 1664, pixelsPerInch: 224)]
        c.graphicsDevices = [g]
        c.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(
            url: f.disk, readOnly: false, cachingMode: .automatic, synchronizationMode: .full))]
        if let network {
            let n = VZVirtioNetworkDeviceConfiguration()
            n.attachment = network
            if let s = try? String(contentsOf: f.mac, encoding: .utf8), let mac = VZMACAddress(string: s.trimmingCharacters(in: .whitespacesAndNewlines)) {
                n.macAddress = mac
            }
            c.networkDevices = [n]
        }
        c.pointingDevices = [VZMacTrackpadConfiguration(), VZUSBScreenCoordinatePointingDeviceConfiguration()]
        c.keyboards = [VZMacKeyboardConfiguration()]
        let sound = VZVirtioSoundDeviceConfiguration()
        let out = VZVirtioSoundDeviceOutputStreamConfiguration()
        out.sink = VZHostAudioOutputStreamSink()
        sound.streams = [out]
        c.audioDevices = [sound]
        c.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        try c.validate()
        return c
    }

    /// An instant copy of the clean lab Mac for one run (APFS clone: costs only what the run changes).
    static func cloneBase(to dir: URL, from base: URL = Lab.base) throws -> Files {
        let src = Files(dir: base), dst = Files(dir: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (a, b) in [(src.disk, dst.disk), (src.aux, dst.aux), (src.hardware, dst.hardware), (src.identifier, dst.identifier), (src.mac, dst.mac)] {
            try? FileManager.default.removeItem(at: b)
            guard clonefile(a.path, b.path, 0) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Could not copy the lab Mac (\(String(cString: strerror(errno))))."])
            }
        }
        return dst
    }
}
