import Foundation
import Virtualization
import LighthouseKit

/// Gets macOS onto the clean lab Mac: downloads Apple's restore image (resumable), installs it, then deletes the image.
final class LabInstall: NSObject, URLSessionDataDelegate {
    private var state = LabState.load()
    private var handle: FileHandle?
    private var expected: Int64 = 0
    private var received: Int64 = 0
    private var finished: ((Error?) -> Void)?
    private var lastSave = Date.distantPast
    private var installer: VZMacOSInstaller?
    private var observation: NSKeyValueObservation?
    private var vm: VZVirtualMachine?

    func run(_ done: @escaping (Bool) -> Void) {
        if FileManager.default.fileExists(atPath: Lab.ipsw.path) { install(done); return }
        update(.downloading, 0, String(localized: "Finding the newest macOS for the lab…"))
        VZMacOSRestoreImage.fetchLatestSupported { r in
            DispatchQueue.main.async {
                switch r {
                case .failure(let e): self.fail(e); done(false)
                case .success(let img):
                    self.download(img.url) { err in
                        if let err { self.fail(err); done(false) } else { self.install(done) }
                    }
                }
            }
        }
    }

    private func update(_ p: LabState.Phase, _ progress: Double, _ message: String, force: Bool = true) {
        state.phase = p; state.progress = progress; state.message = message
        if force || Date().timeIntervalSince(lastSave) > 1 { lastSave = Date(); state.save() }
    }

    private func fail(_ e: Error) {
        update(.failed, 0, e.localizedDescription)
    }

    // MARK: download (resumable: continues a .part file)

    private func download(_ url: URL, _ done: @escaping (Error?) -> Void) {
        finished = done
        let fm = FileManager.default
        try? fm.createDirectory(at: Lab.dir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: Lab.ipswPart.path) { fm.createFile(atPath: Lab.ipswPart.path, contents: nil) }
        received = (try? fm.attributesOfItem(atPath: Lab.ipswPart.path)[.size] as? Int64) ?? 0
        handle = try? FileHandle(forWritingTo: Lab.ipswPart)
        _ = try? handle?.seekToEnd()
        var req = URLRequest(url: url)
        if received > 0 { req.setValue("bytes=\(received)-", forHTTPHeaderField: "Range") }
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        session.dataTask(with: req).resume()
        update(.downloading, 0, String(localized: "Downloading macOS for the lab…"))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        if http?.statusCode == 200, received > 0 {
            // The server ignored the range: start over.
            try? handle?.truncate(atOffset: 0); received = 0
        }
        expected = received + max(0, response.expectedContentLength)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handle?.write(data)
        received += Int64(data.count)
        let p = expected > 0 ? Double(received) / Double(expected) : 0
        DispatchQueue.main.async {
            let msg = String(localized: "Downloading macOS for the lab: \(ByteCountFormatter.string(fromByteCount: self.received, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: self.expected, countStyle: .file))")
            self.update(.downloading, p, msg, force: false)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        DispatchQueue.main.async {
            if let error { self.finished?(error); return }
            if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                self.finished?(NSError(domain: "lab", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Download failed (HTTP \(http.statusCode))."]))
                return
            }
            do {
                try? FileManager.default.removeItem(at: Lab.ipsw)
                try FileManager.default.moveItem(at: Lab.ipswPart, to: Lab.ipsw)
                self.finished?(nil)
            } catch { self.finished?(error) }
        }
        session.finishTasksAndInvalidate()
    }

    // MARK: install

    private func install(_ done: @escaping (Bool) -> Void) {
        update(.installing, 0, String(localized: "Reading the macOS restore image…"))
        VZMacOSRestoreImage.load(from: Lab.ipsw) { r in
            DispatchQueue.main.async {
                switch r {
                case .failure(let e):
                    // A broken image (cut download): delete it so the next try downloads it again.
                    try? FileManager.default.removeItem(at: Lab.ipsw)
                    self.fail(e); done(false)
                case .success(let img):
                    guard let req = img.mostFeaturefulSupportedConfiguration, req.hardwareModel.isSupported else {
                        self.fail(NSError(domain: "lab", code: 2, userInfo: [NSLocalizedDescriptionKey: String(localized: "This Mac cannot run that macOS version in a virtual machine.")]))
                        done(false); return
                    }
                    do {
                        try? FileManager.default.removeItem(at: Lab.base)
                        let files = LabMachine.Files(dir: Lab.base)
                        try LabMachine.create(files, hardware: req.hardwareModel)
                        let vm = VZVirtualMachine(configuration: try LabMachine.configuration(files, network: nil))
                        self.vm = vm
                        let inst = VZMacOSInstaller(virtualMachine: vm, restoringFromImageAt: Lab.ipsw)
                        self.installer = inst
                        let os = img.operatingSystemVersion
                        self.state.macOS = "\(os.majorVersion).\(os.minorVersion)\(os.patchVersion > 0 ? ".\(os.patchVersion)" : "") (\(img.buildVersion))"
                        self.observation = inst.progress.observe(\.fractionCompleted) { p, _ in
                            DispatchQueue.main.async {
                                self.update(.installing, p.fractionCompleted, String(localized: "Installing macOS \(self.state.macOS) on the lab Mac…"), force: false)
                            }
                        }
                        inst.install { res in
                            DispatchQueue.main.async {
                                self.observation = nil
                                switch res {
                                case .success:
                                    try? FileManager.default.removeItem(at: Lab.ipsw)
                                    self.update(.needsSetup, 1, String(localized: "macOS is installed. The one-time setup is next."))
                                    done(true)
                                case .failure(let e):
                                    self.fail(e); done(false)
                                }
                            }
                        }
                    } catch { self.fail(error); done(false) }
                }
            }
        }
    }
}
