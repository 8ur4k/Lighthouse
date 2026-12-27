import AppKit
import QuickLookThumbnailing

/// What a file looks like in the Finder, as the picture that travels ahead of it when it is dragged over.
enum Portrait {
    /// The longer side, in points.
    static let size: CGFloat = 64
    /// A message of the line carries 32 KB, and the picture is written in letters there.
    private static let most = 24_000

    /// Answers on the main thread, at the latest after a moment: files that are hard to look into show their icon.
    static func of(_ file: URL, _ done: @escaping (Data?) -> Void) {
        var answered = false
        func answer(_ image: @autoclosure () -> NSImage) {
            guard !answered else { return }
            answered = true
            done(png(image()))
        }
        let icon = { NSWorkspace.shared.icon(forFile: file.path) }
        let r = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: size, height: size), scale: 2, representationTypes: .thumbnail)
        r.iconMode = true
        QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { t, _ in DispatchQueue.main.async { answer(t?.nsImage ?? icon()) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { answer(icon()) }
    }

    private static func png(_ image: NSImage) -> Data? {
        let longer = max(image.size.width, image.size.height)
        guard longer > 0 else { return nil }
        for pixels in [128.0, 96, 64] {
            let w = max(1, (image.size.width / longer * pixels).rounded()), h = max(1, (image.size.height / longer * pixels).rounded())
            guard let map = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w), pixelsHigh: Int(h), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: map)
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
            NSGraphicsContext.restoreGraphicsState()
            if let d = map.representation(using: .png, properties: [:]), d.count <= most { return d }
        }
        return nil
    }
}
