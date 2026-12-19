import Foundation
import LighthouseKit
import LighthouseReplayKit

/// Replay Buffer clips for demo mode: abstract animations rendered by ffmpeg (if installed), never a real recording.
enum DemoClips {
    static let sources = [
        "mandelbrot=size=1280x720:rate=30",
        "gradients=size=1280x720:rate=30:speed=0.04:n=5",
        "life=size=320x180:rate=30:mold=10:r=30:ratio=0.2:death_color=#1b4965:life_color=#62b6cb,scale=1280:720:flags=neighbor",
        "cellauto=size=320x180:rate=30:rule=110:random_fill_ratio=0.3,scale=1280:720:flags=neighbor,format=yuv420p",
    ]

    /// Made once per demo run: a language switch fills the screens again and must not render the clips anew
    /// (ffmpeg waited on the main thread, with new names each time).
    @MainActor private static var made: [ReplayRecording]?

    @MainActor static func make(_ now: Date) -> [ReplayRecording] {
        if let made { return made }
        let out = render(now)
        made = out
        return out
    }

    private static func render(_ now: Date) -> [ReplayRecording] {
        let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
        let dir = WT.userDataDir.appendingPathComponent("Clips", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        var out: [ReplayRecording] = []
        // `--demo-clip <file>` (scripts/make-media.sh): a made-up screen recording shown as the newest clip
        // (scripts/make-censor-clip.py: a desktop where the censored apps are pixelated).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--demo-clip"), i + 1 < args.count, FileManager.default.fileExists(atPath: args[i + 1]) {
            let date = now.addingTimeInterval(-180)
            let url = dir.appendingPathComponent("Replay \(df.string(from: date)).mp4")
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: args[i + 1]), to: url)
            if FileManager.default.fileExists(atPath: url.path) {
                out.append(ReplayRecording(url: url, name: url.lastPathComponent, date: date, size: 318_000_000))
            }
        }
        for (i, src) in sources.enumerated() {
            let date = now.addingTimeInterval(-Double(i) * 5400 - 600)
            let url = dir.appendingPathComponent("Replay \(df.string(from: date)).mp4")
            if !FileManager.default.fileExists(atPath: url.path), let ffmpeg {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: ffmpeg)
                p.arguments = ["-loglevel", "error", "-f", "lavfi", "-i", src, "-t", "4", "-pix_fmt", "yuv420p", "-c:v", "h264_videotoolbox", "-b:v", "6M", "-y", url.path]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
            }
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            out.append(ReplayRecording(url: url, name: url.lastPathComponent, date: date, size: (size ?? 0) * 45))
        }
        return out
    }
}
