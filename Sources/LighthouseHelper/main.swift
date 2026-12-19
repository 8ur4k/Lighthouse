import Foundation
import Darwin
import LighthouseKit

// Lighthouse privileged helper (launchd daemon io.lighthouse.helper, runs as root).
//   --version          print the protocol version and exit
//   --selftest         run parser / filter / rule-syntax checks (no root needed)
//   --uid <uid>        the user allowed to connect (set by the installer)
//   --socket <path>    unprivileged test mode on a custom socket

signal(SIGPIPE, SIG_IGN)

var allowedUID: uid_t = 0
var socketPath = WT.helperSocketPath
var testMode = false
var argIterator = CommandLine.arguments.dropFirst().makeIterator()
while let arg = argIterator.next() {
    switch arg {
    case "--version":
        print(WT.helperVersion)
        exit(0)
    case "--selftest":
        exit(SelfTest.run() ? 0 : 1)
    case "--uid":
        if let v = argIterator.next(), let u = UInt32(v) { allowedUID = u }
    case "--socket":
        if let v = argIterator.next() {
            socketPath = v
            testMode = true
        }
    default:
        break
    }
}

if !testMode && getuid() != 0 {
    FileHandle.standardError.write(Data("LighthouseHelper must run as root (installed by Lighthouse as a launchd daemon).\n".utf8))
    exit(1)
}
if allowedUID == 0 { allowedUID = testMode ? getuid() : consoleUID() }

let helper = HelperServer(allowedUID: allowedUID, socketPath: socketPath, privileged: !testMode)
guard helper.start() else { exit(1) }

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler {
        Log.write("signal \(sig): shutting down")
        helper.shutdown()
        exit(0)
    }
    src.resume()
    signalSources.append(src)
}

dispatchMain()
