import Foundation
import CoreImage
import CoreVideo
import Metal

/// The picture effects of the editor (blackout, blur, pixelate, fades to black), the same for the live preview and the
/// saved file.
public enum ReplayVideoFX {
    public static func apply(_ src: CIImage, look: ReplayLook, dim: Double) -> CIImage {
        let ext = src.extent
        guard ext.width > 0 else { return src }
        let unit = max(ext.width, ext.height) / 1920
        var img = src
        switch look {
        case .none:
            break
        case .black:
            img = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: ext)
        case .blur:
            // Shrink, blur a little, scale back up: strong and cheap at any size.
            let f = 1.0 / 24
            img = src.clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: f, y: f))
                .applyingGaussianBlur(sigma: 1.5)
                .transformed(by: CGAffineTransform(scaleX: 1 / f, y: 1 / f))
                .cropped(to: ext)
        case .pixelate:
            img = src.clampedToExtent()
                .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: max(8, 30 * unit), kCIInputCenterKey: CIVector(x: ext.minX, y: ext.minY)])
                .cropped(to: ext)
        }
        if dim > 0.001 {
            let a = min(1, dim)
            img = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: a)).cropped(to: ext).composited(over: img)
        }
        return img
    }

    /// Renders effects into new pixel buffers of the same size and format (export).
    public final class Renderer: @unchecked Sendable {
        private let context: CIContext
        private var pool: CVPixelBufferPool?
        private var poolKey = (0, 0, OSType(0))

        public init() {
            let opts: [CIContextOption: Any] = [.cacheIntermediates: false, .name: "replay-fx"]
            if let dev = MTLCreateSystemDefaultDevice() {
                context = CIContext(mtlDevice: dev, options: opts)
            } else {
                context = CIContext(options: opts)
            }
        }

        public func render(_ pb: CVPixelBuffer, look: ReplayLook, dim: Double) -> CVPixelBuffer? {
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), fmt = CVPixelBufferGetPixelFormatType(pb)
            if pool == nil || poolKey != (w, h, fmt) {
                let attrs: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: fmt,
                    kCVPixelBufferWidthKey as String: w,
                    kCVPixelBufferHeightKey as String: h,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                ]
                var p: CVPixelBufferPool?
                CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 4] as CFDictionary, attrs as CFDictionary, &p)
                pool = p
                poolKey = (w, h, fmt)
            }
            guard let pool else { return nil }
            var out: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
            guard let out else { return nil }
            let src = CIImage(cvPixelBuffer: pb)
            context.render(ReplayVideoFX.apply(src, look: look, dim: dim), to: out, bounds: src.extent,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            CVBufferPropagateAttachments(pb, out)
            return out
        }
    }
}
