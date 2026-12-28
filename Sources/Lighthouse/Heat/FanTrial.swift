import Foundation
import LighthouseKit

/// `Lighthouse --fan-trial`: the real fans of this Mac to the middle and back, slowly, through the installed helper. When this
/// ends for whatever reason, the helper gives them back to macOS.
enum FanTrial {
    static func run() -> Never {
        guard let fd = UnixSocket.connect(path: WT.helperSocketPath) else { print("the helper does not answer"); exit(1) }
        let answers = DispatchSemaphore(value: 0)
        let c = LineConnection(fd: fd, queue: DispatchQueue(label: "wt.fan-trial"))
        c.onLine = { data in
            guard let m = JSONValue.parse(data), m["id"] != nil else { return }
            print("  helper:", m["ok"]?.boolValue == true ? "ok" : m["error"]?.stringValue ?? "refused")
            answers.signal()
        }
        c.onClose = { print("the helper closed the connection"); exit(1) }
        c.start()
        var id = 0, largest = 0.0, last: Double?
        func ask(_ wish: FanWish) {
            id += 1
            print(wish)
            c.send(json: ["id": .num(id), "cmd": .string(HelperCmd.fans), "args": wish.json])
            if answers.wait(timeout: .now() + 20) == .timedOut { print("no answer"); exit(1) }
        }
        func watch(_ seconds: Double) {
            for i in 0..<Int(seconds * 5) {
                let fans = FanReading.all()
                if let asked = fans.first?.asked { if let last { largest = max(largest, abs(asked - last)) }; last = asked }
                if i % 5 == 0 { print("  " + fans.map { "\(Int($0.now)) rpm, asked \(Int($0.asked)), \($0.byHand ? "held" : "macOS")" }.joined(separator: " | ")) }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        watch(1)
        ask(.hand(0)); watch(2)
        ask(.hand(0.5)); watch(9)
        ask(.hand(0)); watch(9)
        ask(.automatic); watch(6)
        print("largest change in 0.2 s: \(Int(largest)) rpm")
        exit(FanReading.all().contains(where: \.byHand) ? 1 : 0)
    }
}
