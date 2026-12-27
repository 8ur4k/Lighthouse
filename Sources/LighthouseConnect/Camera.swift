import AVFoundation
import VideoToolbox

/// The camera of this Mac for linked PharOS computers: H.264 in pieces that fit into a packet (RTP), as camera.c in PharOS
/// makes and undoes them. The camera is open only while an app over there looks through it; the pieces go out by `Sound`.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static func chosen() -> AVCaptureDevice? { AVCaptureDevice.userPreferredCamera ?? AVCaptureDevice.systemPreferredCamera }

    private let queue = DispatchQueue(label: "connect.camera", qos: .userInteractive)
    private let session = AVCaptureSession()
    private let film: Film

    /// `pieces` is called on a queue of its own, for each picture once.
    init?(pieces: @escaping ([Data]) -> Void) {
        film = Film(pieces: pieces)
        super.init()
        let output = AVCaptureVideoDataOutput()
        guard let device = Self.chosen(), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input), session.canAddOutput(output) else { return nil }
        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.setSampleBufferDelegate(self, queue: queue)
        session.commitConfiguration()
        queue.async { [session] in session.startRunning() }
    }

    func end() { queue.async { [self] in session.stopRunning(); film.end() } }
    /// The next picture has to stand for itself, because a piece was lost.
    func whole() { queue.async { [film] in film.wantsWhole = true } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        if let picture = CMSampleBufferGetImageBuffer(sample) { film.add(picture, at: CMSampleBufferGetPresentationTimeStamp(sample)) }
    }
}

/// Pictures into pieces; always used on one queue.
final class Film {
    private static let most = 1200          // CAMERA_PIECE in PharOS
    var wantsWhole = false
    private let pieces: ([Data]) -> Void
    private var press: VTCompressionSession?, size = (0, 0)
    private var number = UInt16.random(in: 0...UInt16.max)
    private let name = UInt32.random(in: 0...UInt32.max)

    init(pieces: @escaping ([Data]) -> Void) { self.pieces = pieces }

    func end() {
        if let press { VTCompressionSessionInvalidate(press) }
        press = nil
    }

    func add(_ picture: CVPixelBuffer, at time: CMTime) {
        let now = (CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
        if press == nil || now != size {
            end()
            size = now
            VTCompressionSessionCreate(allocator: nil, width: Int32(now.0), height: Int32(now.1), codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                                       imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &press)
            guard let press else { return }
            for (key, value) in [(kVTCompressionPropertyKey_RealTime, true), (kVTCompressionPropertyKey_AllowFrameReordering, false),
                                 (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Main_AutoLevel), (kVTCompressionPropertyKey_AverageBitRate, 5_000_000),
                                 (kVTCompressionPropertyKey_MaxKeyFrameInterval, 90), (kVTCompressionPropertyKey_ExpectedFrameRate, 30)] as [(CFString, Any)] {
                VTSessionSetProperty(press, key: key, value: value as CFTypeRef)
            }
        }
        guard let press else { return }
        let whole = wantsWhole ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        wantsWhole = false
        VTCompressionSessionEncodeFrame(press, imageBuffer: picture, presentationTimeStamp: time, duration: .invalid, frameProperties: whole, infoFlagsOut: nil) { [weak self] status, _, sample in
            guard status == noErr, let self, let sample, let parts = Self.parts(sample) else { return }
            self.pieces(self.packets(parts, UInt32(truncatingIfNeeded: CMTimeConvertScale(time, timescale: 90_000, method: .default).value)))
        }
    }

    /// The units of one picture, the ones it is read with first when it stands for itself.
    private static func parts(_ sample: CMSampleBuffer) -> [Data]? {
        guard let block = CMSampleBufferGetDataBuffer(sample), let all = try? block.dataBytes(), let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        var list: [Data] = []
        let about = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        if about?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true {
            for i in 0..<2 {
                var p: UnsafePointer<UInt8>?, n = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &n, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p else { return nil }
                list.append(Data(bytes: p, count: n))
            }
        }
        var at = all.startIndex
        while at + 4 < all.endIndex {
            let n = all[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            guard n > 0, at + 4 + n <= all.endIndex else { return nil }
            list.append(all[at + 4 ..< at + 4 + n])
            at += 4 + n
        }
        return list
    }

    /// RFC 6184: a unit that is too long is cut (FU-A), the last piece of a picture carries the mark.
    private func packets(_ parts: [Data], _ time: UInt32) -> [Data] {
        var out: [Data] = []
        func add(_ start: [UInt8], _ body: Data) {
            out.append(Data([0x80, 96, UInt8(number >> 8), UInt8(number & 255)]) + withUnsafeBytes(of: time.bigEndian) { Data($0) } + withUnsafeBytes(of: name.bigEndian) { Data($0) } + start + body)
            number &+= 1
        }
        for unit in parts {
            if unit.count <= Self.most - 12 { add([], unit); continue }
            let head = unit[unit.startIndex]
            var rest = unit.dropFirst()
            while !rest.isEmpty {
                let part = rest.prefix(Self.most - 14), first: UInt8 = rest.count == unit.count - 1 ? 0x80 : 0
                rest = rest.dropFirst(part.count)
                add([head & 0x60 | 28, first | (rest.isEmpty ? 0x40 : 0) | head & 0x1f], part)
            }
        }
        if !out.isEmpty { out[out.count - 1][1] |= 0x80 }
        return out
    }
}
