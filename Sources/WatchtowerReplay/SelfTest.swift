import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import WatchtowerReplayKit
import CoreGraphics

/// `WatchtowerReplay --selftest`: runs the buffer → save → edit → export chain on synthetic frames and tones (no screen
/// recording permission needed) and the voice isolation filter on noise.
enum SelfTest {
    static func run() -> Bool {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wt-replay-selftest-\(getpid())")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: String = "") {
            print("\(pass ? "✓" : "✗") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            if !pass { ok = false }
        }

        // 1. Buffer: 10 s of 30 fps video, stereo system tone, mono mic tone (mic missing for 2 s in the middle).
        let queue = DispatchQueue(label: "selftest.capture")
        let buffer = SegmentBuffer(queue: queue, dir: tmp.appendingPathComponent("buffer"))
        let w = 640, h = 360
        queue.sync {
            buffer.keepSeconds = 8 + ReplayVideo.segmentSeconds
            buffer.systemAudio = true
            buffer.mic = true
            buffer.configure(.init(codec: .hevc, width: w, height: h, bitrate: 2_000_000, fps: 30))
        }
        let t0 = 1000.0
        let fps = 30.0, seconds = 14.0
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                           kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
                                           kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pool)
        var audioPos = 0
        let chunk = 1024
        for f in 0..<Int(fps * seconds) {
            let t = t0 + Double(f) / fps
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &pb)
            guard let pb else { continue }
            CVPixelBufferLockBaseAddress(pb, [])
            for plane in 0..<2 {
                let base = CVPixelBufferGetBaseAddressOfPlane(pb, plane)!
                let bytes = CVPixelBufferGetBytesPerRowOfPlane(pb, plane) * CVPixelBufferGetHeightOfPlane(pb, plane)
                memset(base, plane == 0 ? Int32(16 + (f * 3) % 200) : 128, bytes)
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            queue.sync { buffer.appendVideo(pb, pts: CMTime(seconds: t, preferredTimescale: 90_000)) }
            // Audio up to this frame
            while Double(audioPos) / Replay.sampleRate < Double(f + 1) / fps {
                let at = t0 + Double(audioPos) / Replay.sampleRate
                var st = [Float](repeating: 0, count: chunk * 2)
                var mo = [Float](repeating: 0, count: chunk)
                for i in 0..<chunk {
                    let x = Double(audioPos + i) / Replay.sampleRate
                    st[2 * i] = Float(0.3 * sin(2 * .pi * 440 * x)); st[2 * i + 1] = st[2 * i]
                    mo[i] = Float(0.3 * sin(2 * .pi * 880 * x))
                }
                let pts = CMTime(value: CMTimeValue((at * Replay.sampleRate).rounded()), timescale: CMTimeScale(Replay.sampleRate))
                let sys = st.withUnsafeBufferPointer { PCM.sampleBuffer($0.baseAddress!, frames: chunk, channels: 2, pts: pts) }
                let mic = mo.withUnsafeBufferPointer { PCM.sampleBuffer($0.baseAddress!, frames: chunk, channels: 1, pts: pts) }
                let micGap = (at - t0) > 6 && (at - t0) < 8
                queue.sync {
                    if let sys { buffer.appendSystem(sys) }
                    if let mic, !micGap { buffer.appendMic(mic) }
                }
                audioPos += chunk
            }
            usleep(2500)
        }
        let sem = DispatchSemaphore(value: 0)
        var segs: [SegmentBuffer.Segment] = []
        queue.sync { buffer.snapshot(seconds: 8) { s in segs = s; sem.signal() } }
        _ = sem.wait(timeout: .now() + 20)
        let total = segs.reduce(0) { $0 + $1.duration }
        check("Buffer segments", segs.count >= 2 && total >= 7.9, "\(segs.count) segments, \(String(format: "%.2f", total)) s, dropped frames \(queue.sync { buffer.droppedFrames })")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: tmp.appendingPathComponent("buffer").path)) ?? []
        check("Old segments deleted", files.count <= segs.count + 1, "\(files.count) files")

        // 2. Save (join without re-encoding)
        let saved = tmp.appendingPathComponent("clip.mp4")
        let pieces = segs.map { ReplayPiece(url: $0.url, laneHint: .init(system: $0.hasSystem, mic: $0.hasMic)) }
        let r1 = blocking { try await ReplayPipeline(pieces: pieces, output: saved, options: ReplayOutput(container: .mp4, video: .passthrough)).run() }
        check("Joining", r1 == nil, r1 ?? "")
        if r1 == nil {
            let info = describe(saved)
            check("Clip length", abs(info.duration - total) < 0.3, String(format: "%.2f sn", info.duration))
            check("Tracks (picture + mixed + system + microphone)", info.video == 1 && info.audio == 3, "picture \(info.video), audio \(info.audio), lanes \(info.lanes)")
            check("Roles of the audio tracks", info.lanes == "system+mic")
        }

        // 2b. Saving from the notice: the file appears only when complete; a write cancelled for QuickCut leaves
        // nothing behind, and the restart writes just the last pieces.
        do {
            let target = tmp.appendingPathComponent("notice.mp4")
            let cfg = ReplayConfig()
            let flag = ClipJob.Flag()
            flag.set()
            nonisolated(unsafe) var first: Result<Double, Error>?
            nonisolated(unsafe) var second: Result<Double, Error>?
            let segsCopy = segs
            _ = blocking {
                first = await ReplayAgent.write(segsCopy, to: target, config: cfg, cancel: flag)
                second = await ReplayAgent.write(ReplayAgent.tail(segsCopy, seconds: 3), to: target, config: cfg, cancel: ClipJob.Flag())
            }
            var cancelled = false
            if case .failure(let e)? = first, e is CancellationError { cancelled = true }
            var tailSeconds = 0.0
            if case .success(let d)? = second { tailSeconds = d }
            Thread.sleep(forTimeInterval: 3.5)
            let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []).filter { $0.contains(".saving") }
            check("Clip from the notice: cancel + only the last segments", cancelled && tailSeconds >= 3 && tailSeconds < total
                  && FileManager.default.fileExists(atPath: target.path) && leftovers.isEmpty,
                  String(format: "last segments %.1f s, temporary: %@", tailSeconds, leftovers.joined(separator: ",")))
        }

        // 2c. The notice keeps working once the clip is saved and nothing else holds it (1.4.3: QuickCut vanished and
        // Edit did nothing).
        MainActor.assumeIsolated {
            let url = tmp.appendingPathComponent("held.mp4")
            var job: ClipJob? = ClipJob(url: url, config: ReplayConfig())
            job?.seconds = 900
            job?.done = true
            weak var weakJob = job
            var opened: URL?
            var cutWith: Int?
            let view = ReplayAgent.hudView(job!.notice, job: job, edit: { opened = $0 }, quickCut: { _, m in cutWith = m },
                                           relayout: {}, close: {})
            job = nil
            let choices = view.choices()
            view.edit()
            view.quickCut(3)
            check("QuickCut and Edit on the ready notice", weakJob != nil && choices == [1, 3, 5, 10] && opened == url && cutWith == 3,
                  choices.map(String.init).joined(separator: ","))
        }

        // 3. Edit: two parts, a muted span, smaller picture
        let edited = tmp.appendingPathComponent("edited.mp4")
        func range(_ a: Double, _ b: Double) -> CMTimeRange {
            CMTimeRange(start: CMTime(seconds: a, preferredTimescale: 90_000), end: CMTime(seconds: b, preferredTimescale: 90_000))
        }
        // Editor layers: both sound layers muted over 1.5–2.5 s, the mic at 200 %, the picture pixelated over 5–6 s
        // with a fade from black.
        var edit = ReplayEdit(duration: 10)
        edit.laneGain[ReplayEdit.mic] = 2
        for lane in [ReplayEdit.system, ReplayEdit.mic] {
            var a = ReplaySegment(start: 0, end: 1.5), b = ReplaySegment(start: 1.5, end: 2.5), c = ReplaySegment(start: 2.5, end: 10)
            b.gain = 0
            a.gain = 1; c.gain = 1
            edit.lanes[lane] = [a, b, c]
        }
        var v0 = ReplaySegment(start: 0, end: 5), v1 = ReplaySegment(start: 5, end: 6), v2 = ReplaySegment(start: 6, end: 10)
        v1.look = .pixelate
        v1.fadeIn = 0.5
        edit.lanes[ReplayEdit.video] = [v0, v1, v2]
        v0.removed = false; v2.removed = false
        check("Layer volume (muted / 200% / fade)", edit.audioGain(lane: 2, at: 2) == 0 && edit.audioGain(lane: 2, at: 1) == 2
              && edit.audioGain(lane: 2, at: 1.5) > 0.5 && edit.audioGain(lane: 2, at: 1.5) < 1.5,
              String(format: "%.2f %.2f %.2f", edit.audioGain(lane: 2, at: 2), edit.audioGain(lane: 2, at: 1), edit.audioGain(lane: 2, at: 1.5)))
        check("Picture effect timing", edit.look(at: 5.5).look == .pixelate && edit.look(at: 5.0).dim > 0.9 && edit.look(at: 4).look == .none)
        let gains = ReplayGains(edit: edit)
        let r2 = blocking {
            try await ReplayPipeline(pieces: [ReplayPiece(url: saved, range: range(1, 3)), ReplayPiece(url: saved, range: range(5, 7.5))],
                                     output: edited, options: ReplayOutput(container: .mp4, video: .encode(codec: .h264, quality: .medium, bitrate: nil, maxHeight: 240, maxFPS: 24),
                                                                          keepLanes: true, fadeJoins: true), gains: gains).run()
        }
        check("Edited export", r2 == nil, r2 ?? "")
        if r2 == nil {
            let info = describe(edited)
            check("Edit length (4.5 s)", abs(info.duration - 4.5) < 0.15, String(format: "%.2f sn", info.duration))
            check("Downscaled picture", info.height == 240, "\(info.width)x\(info.height)")
            let rms = loudness(edited, at: 0.6...1.4), loud = loudness(edited, at: 0.1...0.4)
            check("Muted part is silent", rms < 0.01 && loud > 0.1, String(format: "silent %.4f, normal %.3f", rms, loud))
        }

        // 3a. Editor time line: a removed part leaves a gap until it is closed; closing it moves the rest left.
        do {
            var e = ReplayEdit(duration: 10)
            var a = ReplaySegment(start: 0, end: 3), b = ReplaySegment(start: 3, end: 5), c = ReplaySegment(start: 5, end: 10)
            b.removed = true
            e.lanes[ReplayEdit.video] = [a, b, c]
            let open = e.timeline
            e.lanes[ReplayEdit.video][1].collapsed = true
            let closed = e.timeline
            a.removed = true; a.collapsed = true; _ = c
            e.lanes[ReplayEdit.video][0] = a
            let lead = e.timeline
            check("Timeline gaps", open.length == 10 && open.position(6) == 6
                  && closed.length == 8 && closed.position(6) == 4 && closed.position(4) == 3 && closed.time(3.5) == 5.5
                  && lead.length == 5 && lead.position(5) == 0 && lead.time(0) == 5 && e.keptRanges == [5...10],
                  String(format: "%.1f / %.1f / %.1f", open.length, closed.length, lead.length))
            // An open gap in the middle stays in the result, black and silent; a closed one is left out.
            var g = ReplayEdit(duration: 10)
            var g1 = ReplaySegment(start: 3, end: 5)
            g1.removed = true
            g.lanes[ReplayEdit.video] = [ReplaySegment(start: 0, end: 3), g1, ReplaySegment(start: 5, end: 10)]
            let openKept = g.keptRanges, openLook = g.look(at: 4).look, openSound = g.audioGain(lane: ReplayEdit.system, at: 4)
            let edgeSound = g.audioGain(lane: ReplayEdit.system, at: 2.5), effects = g.hasVideoEffects
            g.lanes[ReplayEdit.video][1].collapsed = true
            check("A gap stays black and silent", openKept == [0...10] && openLook == .black && openSound == 0 && edgeSound == 1 && effects
                  && g.keptRanges == [0...3, 5...10] && g.audioGain(lane: ReplayEdit.system, at: 4) > 0.99 && g.look(at: 4).look == .none,
                  "\(openKept) \(g.keptRanges)")
            MainActor.assumeIsolated {
                let m = ReplayEditorModel(url: tmp.appendingPathComponent("missing.mp4"))
                m.toggleAudioSplit()
                let split = m.audioSplit && m.canUndo
                m.undo()
                let undone = !m.audioSplit
                m.redo()
                check("Split sounds is undone", split && undone && m.audioSplit)
            }
            check("QuickCut options", ReplayQuickCut.choices(forSeconds: 300) == [1, 3] && ReplayQuickCut.choices(forSeconds: 30).isEmpty
                  && ReplayQuickCut.choices(forSeconds: 1500) == [1, 3, 5, 10, 15, 20],
                  ReplayQuickCut.choices(forSeconds: 1500).map(String.init).joined(separator: ","))
        }

        // 3c. QuickCut path (minutes are too long for the 8 s test clip): find the key frame at or before 5 s and copy
        // the tail from there without re-encoding.
        if r1 == nil {
            nonisolated(unsafe) var kf: Double?
            let r = blocking {
                let a = AVURLAsset(url: saved)
                let t = try await ReplayTracks.load(a)
                if let v = t.video { kf = await ReplayQuickCut.keyFrameForTest(atOrBefore: 5, track: v) }
            }
            check("QuickCut key frame", r == nil && (kf ?? -1) >= 0 && (kf ?? 99) <= 5.0005, kf.map { String(format: "%.2f sn", $0) } ?? (r ?? String(localized: "none")))
            if let k = kf {
                let tail = tmp.appendingPathComponent("tail.mp4")
                let full = describe(saved).duration
                let rt = blocking {
                    try await ReplayPipeline(pieces: [ReplayPiece(url: saved, range: range(k, full))], output: tail,
                                             options: ReplayOutput(container: .mp4, video: .passthrough)).run()
                }
                let info = describe(tail)
                check("QuickCut tail (copying)", rt == nil && abs(info.duration - (full - k)) < 0.2 && info.lanes == "system+mic",
                      rt ?? String(format: "%.2f s (expected %.2f), %@", info.duration, full - k, info.lanes))
            }
        }

        // 3b. Editor waveform (1.1.0 asked the reader for 4 kHz and crashed the editor)
        if r1 == nil {
            nonisolated(unsafe) var peaks: [Float] = []
            let r = blocking {
                let a = AVURLAsset(url: saved)
                let t = try await ReplayTracks.load(a)
                let d = try await a.load(.duration).seconds
                if let sys = t.system { peaks = ReplayEditorModel.peaks(asset: a, track: sys, duration: d, buckets: 1200) }
            }
            check("Editor waveform", r == nil && peaks.count == 1200 && (peaks.max() ?? 0) > 0.9, r ?? "\(peaks.count) nokta")
        }

        // 3c. Export with the microphone cleaned by voice isolation (editor option): length kept, speed
        if r1 == nil && VoiceIsolation.isAvailable {
            let cleaned = tmp.appendingPathComponent("cleaned.mp4")
            let start = CFAbsoluteTimeGetCurrent()
            let r = blocking {
                try await ReplayPipeline(pieces: [ReplayPiece(url: saved)], output: cleaned,
                                         options: ReplayOutput(container: .mp4, video: .passthrough, keepLanes: true, cleanMic: true)).run()
            }
            let took = CFAbsoluteTimeGetCurrent() - start
            let info = r == nil ? describe(cleaned) : (duration: 0.0, video: 0, audio: 0, width: 0, height: 0, lanes: "")
            check("Export with AI microphone cleanup", r == nil && abs(info.duration - total) < 0.3 && info.lanes == "system+mic",
                  r ?? String(format: "%.2f s clip in %.1f s (%.0f× real time)", info.duration, took, info.duration / max(took, 0.001)))
        }

        // 3d. Live denoiser: steady noise is lowered, a tone above it passes; cost per minute of sound
        if let dn = SpectralDenoiser(strength: 0.7) {
            let rate = Int(Replay.sampleRate)
            var x = [Float](repeating: 0, count: rate * 3)
            for i in 0..<x.count {
                x[i] = Float.random(in: -0.05...0.05)
                if i >= rate * 2 { x[i] += Float(0.3 * sin(2 * .pi * 440 * Double(i) / Replay.sampleRate)) }
            }
            var y: [Float] = []
            for i in stride(from: 0, to: x.count, by: 480) { y += dn.process(Array(x[i..<min(i + 480, x.count)])) }
            let lag = Int(dn.latency * Replay.sampleRate)
            func rms(_ a: ArraySlice<Float>) -> Float { sqrt(a.map { $0 * $0 }.reduce(0, +) / Float(max(a.count, 1))) }
            let noiseIn = rms(x[rate..<(rate * 2)]), noiseOut = rms(y[(rate + lag)..<(rate * 2 + lag)])
            let toneIn = rms(x[(rate * 2 + rate / 4)..<(rate * 3 - 1000)]), toneOut = rms(y[(rate * 2 + rate / 4 + lag)..<min(y.count, rate * 3 - 1000 + lag)])
            let bench = SpectralDenoiser(strength: 0.7)!
            let minute = [Float](repeating: 0.01, count: rate * 60)
            let t0b = threadCPU()
            for i in stride(from: 0, to: minute.count, by: 480) { _ = bench.process(Array(minute[i..<(i + 480)])) }
            let cost = threadCPU() - t0b
            check("Light noise reduction", noiseOut < noiseIn * 0.4 && toneOut > toneIn * 0.85 && y.count >= x.count - 512,
                  String(format: "noise %.4f → %.4f, tone %.3f → %.3f, 1 min of audio %.0f ms processing (%.2f%% of a core)",
                         noiseIn, noiseOut, toneIn, toneOut, cost * 1000, cost / 60 * 100))
        }

        // 3e. Censor
        do {
            let main = CGDisplayBounds(CGMainDisplayID())
            let cw = 1280, chh = Int((Double(cw) * main.height / main.width).rounded() / 2) * 2
            var cpool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                               kCVPixelBufferWidthKey: cw, kCVPixelBufferHeightKey: chh,
                                               kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &cpool)
            var src: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, cpool!, &src)
            CVPixelBufferLockBaseAddress(src!, [])
            for plane in 0..<2 {
                let base = CVPixelBufferGetBaseAddressOfPlane(src!, plane)!.assumingMemoryBound(to: UInt8.self)
                let bpr = CVPixelBufferGetBytesPerRowOfPlane(src!, plane)
                for y in 0..<CVPixelBufferGetHeightOfPlane(src!, plane) {
                    for x in 0..<bpr { base[y * bpr + x] = plane == 0 ? UInt8(180 + (x / 8 % 2) * 40) : 128 }
                }
            }
            CVPixelBufferUnlockBaseAddress(src!, [])
            /// Luma of the output at a point of the display (global points), and how much of the frame changed.
            func probe(_ out: CVPixelBuffer?, _ points: [CGPoint]) -> (luma: [Int], changed: Double) {
                guard let out else { return (points.map { _ in -1 }, 0) }
                CVPixelBufferLockBaseAddress(out, .readOnly)
                CVPixelBufferLockBaseAddress(src!, .readOnly)
                defer {
                    CVPixelBufferUnlockBaseAddress(src!, .readOnly)
                    CVPixelBufferUnlockBaseAddress(out, .readOnly)
                }
                let a = CVPixelBufferGetBaseAddressOfPlane(src!, 0)!.assumingMemoryBound(to: UInt8.self)
                let b = CVPixelBufferGetBaseAddressOfPlane(out, 0)!.assumingMemoryBound(to: UInt8.self)
                let ba = CVPixelBufferGetBytesPerRowOfPlane(src!, 0), bb = CVPixelBufferGetBytesPerRowOfPlane(out, 0)
                var changed = 0
                for y in 0..<chh { for x in 0..<cw where a[y * ba + x] != b[y * bb + x] { changed += 1 } }
                let l = points.map { p -> Int in
                    let x = Int((p.x - main.minX) / main.width * Double(cw)), y = Int((p.y - main.minY) / main.height * Double(chh))
                    return Int(b[min(chh - 1, max(0, y)) * bb + min(cw - 1, max(0, x))])
                }
                return (l, Double(changed) / Double(cw * chh))
            }

            // A window still in the picture (its app just started): covered from the frame by its bundle folder.
            let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
            let target = list.first { info in
                guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                      let bd = info[kCGWindowBounds as String] as? NSDictionary,
                      let b = CGRect(dictionaryRepresentation: bd as CFDictionary) else { return false }
                return b.width > 200 && b.height > 200 && main.contains(b)
            }
            if let target, let pid = (target[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value {
                var pbuf = [CChar](repeating: 0, count: 4096)
                let folder = proc_pidpath(pid, &pbuf, UInt32(pbuf.count)) > 0 ? URL(fileURLWithPath: String(cString: pbuf)).deletingLastPathComponent().path + "/" : "/nowhere/"
                let censor = Censor()
                censor.style = .black
                censor.displayBounds = main
                censor.censoredPaths = [folder]
                let t0c = CFAbsoluteTimeGetCurrent(), c0 = threadCPU()
                var out: CVPixelBuffer?
                for _ in 0..<30 { out = censor.apply(src!) }
                let per = (CFAbsoluteTimeGetCurrent() - t0c) / 30, perCPU = (threadCPU() - c0) / 30
                let wb = CGRect(dictionaryRepresentation: target[kCGWindowBounds as String] as! NSDictionary as CFDictionary)!
                let r = probe(out, [CGPoint(x: wb.midX, y: wb.midY)])
                check("Censor: window not yet excluded (real window, list every frame)", out != nil && r.changed > 0 && r.luma[0] < 60,
                      String(format: "%.0f%% of the frame covered, %.1f ms per frame (CPU %.1f ms)", r.changed * 100, per * 1000, perCPU * 1000))
            } else {
                print("• Real window test skipped (no suitable window on screen)")
            }

            // The overlay stream: the censored app alone on a clear background, laid over the frame where its alpha is.
            let ow = 640, oh = Int((Double(ow) * main.height / main.width).rounded() / 2) * 2
            var opool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                                               kCVPixelBufferWidthKey: ow, kCVPixelBufferHeightKey: oh,
                                               kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &opool)
            var ov: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, opool!, &ov)
            // A "window" over the middle half of the display: opaque white, the rest fully transparent.
            let win = CGRect(x: main.minX + main.width / 4, y: main.minY + main.height / 4, width: main.width / 2, height: main.height / 2)
            CVPixelBufferLockBaseAddress(ov!, [])
            let obase = CVPixelBufferGetBaseAddress(ov!)!, obpr = CVPixelBufferGetBytesPerRow(ov!)
            for y in 0..<oh {
                let row = (obase + y * obpr).assumingMemoryBound(to: UInt32.self)
                for x in 0..<ow {
                    let inside = x >= ow / 4 && x < ow * 3 / 4 && y >= oh / 4 && y < oh * 3 / 4
                    row[x] = inside ? 0xFFFF_FFFF : 0
                }
            }
            CVPixelBufferUnlockBaseAddress(ov!, [])
            let box = Censor.alphaBox(ov!)
            check("Censor: the overlay's filled area is found", box.map { abs($0.width - Double(ow / 2)) <= 1 && abs($0.height - Double(oh / 2)) <= 1 } ?? false,
                  box.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? String(localized: "none"))
            let oc = Censor()
            oc.style = .black
            oc.displayBounds = main
            oc.censoredPIDs = [99999]
            oc.setOverlay(ov)
            let censoredWindow: [String: Any] = [kCGWindowOwnerPID as String: NSNumber(value: 99999), kCGWindowNumber as String: NSNumber(value: 1),
                                                 kCGWindowLayer as String: NSNumber(value: 0), kCGWindowAlpha as String: NSNumber(value: 1.0),
                                                 kCGWindowBounds as String: win.dictionaryRepresentation]
            let center = CGPoint(x: win.midX, y: win.midY), corner = CGPoint(x: main.minX + 20, y: main.minY + 20)
            let t1 = CFAbsoluteTimeGetCurrent(), c1 = threadCPU()
            var o1: CVPixelBuffer?
            for _ in 0..<30 { o1 = oc.applyForTest(src!, windows: [censoredWindow]) }
            let per1 = (CFAbsoluteTimeGetCurrent() - t1) / 30, cpu1 = (threadCPU() - c1) / 30
            let p1 = probe(o1, [center, corner])
            check("Censor: the overlay covers the window's place, the rest is untouched", p1.luma[0] < 60 && p1.luma[1] >= 170,
                  String(format: "%.0f%% of the frame covered, %.1f ms per frame (CPU %.1f ms)", p1.changed * 100, per1 * 1000, cpu1 * 1000))
            // The Cmd+Tab switcher: a whole-display window of the Dock above everything. It must not lift the cover.
            let switcher: [String: Any] = [kCGWindowOwnerPID as String: NSNumber(value: 99998), kCGWindowNumber as String: NSNumber(value: 2),
                                           kCGWindowLayer as String: NSNumber(value: 20), kCGWindowAlpha as String: NSNumber(value: 1.0),
                                           kCGWindowBounds as String: main.dictionaryRepresentation]
            let p2 = probe(oc.applyForTest(src!, windows: [switcher, censoredWindow]), [center])
            check("Censor: Cmd+Tab (Dock layer covering the whole screen) doesn't lift the cover", p2.luma[0] < 60)
            // An ordinary window in front of the censored one stays readable where it covers it.
            let front = CGRect(x: win.minX, y: win.minY, width: win.width / 3, height: win.height / 3)
            let frontWindow: [String: Any] = [kCGWindowOwnerPID as String: NSNumber(value: 99997), kCGWindowNumber as String: NSNumber(value: 3),
                                              kCGWindowLayer as String: NSNumber(value: 0), kCGWindowAlpha as String: NSNumber(value: 1.0),
                                              kCGWindowBounds as String: front.dictionaryRepresentation]
            let p3 = probe(oc.applyForTest(src!, windows: [frontWindow, censoredWindow]), [CGPoint(x: front.midX, y: front.midY), center])
            check("Censor: the window in front stays readable, the censored one behind is covered", p3.luma[0] >= 170 && p3.luma[1] < 60)
            oc.setOverlay(nil)
            oc.censoredPIDs = []
            check("Frame untouched when no app is censored", oc.applyForTest(src!, windows: []) == nil)
        }

        // 4. Voice isolation
        if VoiceIsolation.isAvailable, let fmt = AVAudioFormat(standardFormatWithSampleRate: Replay.sampleRate, channels: 1),
           let iso = VoiceIsolation(format: fmt, wet: 100) {
            var noise = [Float](repeating: 0, count: 48_000)
            for i in 0..<noise.count { noise[i] = Float.random(in: -0.2...0.2) }
            var out: [Float] = []
            for i in stride(from: 0, to: noise.count, by: 480) { out += iso.process(Array(noise[i..<min(i + 480, noise.count)])) }
            let inRMS = sqrt(noise.map { $0 * $0 }.reduce(0, +) / Float(noise.count))
            let tail = out.suffix(24_000)
            let outRMS = sqrt(tail.map { $0 * $0 }.reduce(0, +) / Float(max(tail.count, 1)))
            check("Voice isolation (noise suppression)", out.count == noise.count && outRMS < inRMS * 0.7 && outRMS.isFinite,
                  String(format: "noise %.3f → %.4f, latency %.0f ms", inRMS, outRMS, iso.latency * 1000))
        } else {
            print("• Voice isolation isn't available on this Mac (the noise gate will be used)")
        }

        // 5. Mic processor on a 44.1 kHz stereo input
        let mp = MicProcessor(settings: MicProcessor.Settings({ var c = ReplayConfig(); c.noise = .auto; return c }()))
        var asbd = AudioStreamBasicDescription(mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var fd: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
        var produced = 0
        for k in 0..<20 {
            var data = [Float](repeating: 0, count: 441 * 2)
            for i in 0..<441 { data[2 * i] = Float(0.5 * sin(Double(k * 441 + i) * 0.06)); data[2 * i + 1] = data[2 * i] }
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count * 4, blockAllocator: nil, customBlockSource: nil,
                                               offsetToData: 0, dataLength: data.count * 4, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            data.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: data.count * 4) }
            var sb: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: fd!, sampleCount: 441,
                                                                 presentationTimeStamp: CMTime(value: CMTimeValue(k * 441), timescale: 44_100),
                                                                 packetDescriptions: nil, sampleBufferOut: &sb)
            if let sb, let out = mp.process(sb) { produced += CMSampleBufferGetNumSamples(out) }
        }
        check("Microphone conversion (44.1 kHz stereo → 48 kHz mono, filtered)", abs(produced - 9600) < 1100, "\(produced) samples")

        // 6. Settings round trip (cleared shortcut stays cleared, unknown keys ignored)
        var cfg = ReplayConfig()
        cfg.saveHotkey = nil
        cfg.bufferSeconds = 600
        cfg.rules = [ReplayAppRule(app: ReplayApp(bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp", path: "/Applications/WhatsApp.app"), action: .hide)]
        let cfgURL = tmp.appendingPathComponent("settings.json")
        cfg.save(to: cfgURL)
        let back = ReplayConfig.load(from: cfgURL)
        check("Settings are saved and read", back == cfg, back.saveHotkey == nil ? "" : "shortcut came back")

        print(ok ? "ALL TESTS PASSED" : "SOME TESTS FAILED")
        return ok
    }

    private static func threadCPU() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
    }

    private static func blocking(_ body: @escaping @Sendable () async throws -> Void) -> String? {
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var err: String?
        Task.detached {
            do { try await body() } catch { err = "\(error)" }
            sem.signal()
        }
        sem.wait()
        return err
    }

    private static func describe(_ url: URL) -> (duration: Double, video: Int, audio: Int, width: Int, height: Int, lanes: String) {
        nonisolated(unsafe) var out = (0.0, 0, 0, 0, 0, "")
        _ = blocking {
            let a = AVURLAsset(url: url)
            let tracks = try await a.load(.tracks)
            let v = tracks.filter { $0.mediaType == .video }
            var size = CGSize.zero
            if let first = v.first { size = try await first.load(.naturalSize) }
            let roles = try await ReplayTracks.load(a)
            let lanes = [roles.system != nil ? "system" : nil, roles.mic != nil ? "mic" : nil].compactMap { $0 }.joined(separator: "+")
            out = (try await a.load(.duration).seconds, v.count, tracks.filter { $0.mediaType == .audio }.count, Int(size.width), Int(size.height), lanes)
        }
        return out
    }

    /// RMS of the played (mixed) track over a span.
    private static func loudness(_ url: URL, at span: ClosedRange<Double>) -> Float {
        nonisolated(unsafe) var rms: Float = -1
        _ = blocking {
            let a = AVURLAsset(url: url)
            guard let t = try await a.loadTracks(withMediaType: .audio).first else { return }
            let r = try AVAssetReader(asset: a)
            r.timeRange = CMTimeRange(start: CMTime(seconds: span.lowerBound, preferredTimescale: 600), end: CMTime(seconds: span.upperBound, preferredTimescale: 600))
            let o = AVAssetReaderTrackOutput(track: t, outputSettings: PCM.readerSettings(channels: 2))
            r.add(o)
            r.startReading()
            var sum: Float = 0, n = 0
            while let sb = o.copyNextSampleBuffer() {
                for v in PCM.floats(sb) { sum += v * v; n += 1 }
            }
            rms = n > 0 ? sqrt(sum / Float(n)) : -1
        }
        return rms
    }
}
