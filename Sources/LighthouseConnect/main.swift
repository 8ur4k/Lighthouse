import AppKit
import LighthouseKit

if CommandLine.arguments.contains("--version") {
    print(Connect.serviceBuild)
    exit(0)
}
// One copy at a time.
if let fd = UnixSocket.connect(path: Connect.socketPath) {
    close(fd)
    exit(0)
}
signal(SIGPIPE, SIG_IGN)

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let agent = Agent()
    private var term: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        agent.run()
        // launchd stops the agent with SIGTERM.
        signal(SIGTERM, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        s.setEventHandler { NSApp.terminate(nil) }
        s.resume()
        term = s
    }
    func applicationWillTerminate(_ notification: Notification) { agent.shutDown() }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
