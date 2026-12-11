import AppKit
import ImageIO

/// Decoded image levels sized for the destination's actual device pixels. Encoded
/// document data stays untouched; exports and close zooms request the original level.
enum ImageRasterCache {
    // Only the interactive canvas may temporarily use a smaller decoded level.
    // Exports and image adjustments always request their exact resolution.
    @TaskLocal static var interactiveRedraw: (() -> Void)?
    private static let decoding: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "studio.creativeroom.shared-image-decode"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private final class Source: NSObject {
        let source: CGImageSource
        let decodeLock = NSLock()
        let workLock = NSLock()
        var scheduled = Set<Int>()
        let size: CGSize
        init?(_ data: Data) {
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? NSNumber,
                  let height = info[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
            self.source = source
            let rotated = ((info[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
            size = rotated ? CGSize(width: height.doubleValue, height: width.doubleValue) : CGSize(width: width.doubleValue, height: height.doubleValue)
        }
    }
    private static let sources: NSCache<NSData, Source> = {
        let cache = NSCache<NSData, Source>(); cache.countLimit = 64
        cache.totalCostLimit = 256 * 1024 * 1024; return cache
    }()
    private static let images: NSCache<NSArray, NSImage> = {
        let cache = NSCache<NSArray, NSImage>()
        // A single 6K RGBA image is 108 MiB. The old 96 MiB cache could not keep it.
        cache.totalCostLimit = Int(min(512 * 1024 * 1024, max(256 * 1024 * 1024, ProcessInfo.processInfo.physicalMemory / 64))); return cache
    }()
    private static func source(_ data: Data) -> Source? {
        let key = data as NSData
        if let cached = sources.object(forKey: key) { return cached }
        guard let result = Source(data) else { return nil }
        sources.setObject(result, forKey: key, cost: data.count)
        return result
    }
    static func size(_ data: Data) -> CGSize? { source(data)?.size }

    static func prepareReceived(_ data: Data) {
        guard data.count >= 256 * 1024, size(data) != nil else { return }
        _ = image(data, pixels: 1024)
    }

    static func image(_ data: Data, pixels: CGFloat? = nil) -> NSImage? {
        guard let source = source(data) else { return NSImage(data: data) }
        let original = max(source.size.width, source.size.height)
        guard original.isFinite, original > 0 else { return nil }
        // Power-of-two levels avoid a new decode at every small pinch/scroll step.
        let requested = max(1, pixels ?? original)
        let level = min(original, max(256, pow(2, ceil(log2(requested)))))
        let key = [data as NSData, NSNumber(value: Double(level))] as NSArray
        if let cached = images.object(forKey: key) { return cached }
        // Crossing a mip boundary during a pinch should not block the UI on a
        // second decode. Prefer a nearby level, including a larger cached one.
        if let redraw = interactiveRedraw, let fallback = [min(original, level * 2), level / 2, min(original, 1024)]
            .lazy.compactMap({ size -> NSImage? in
                guard size != level else { return nil }
                return images.object(forKey: [data as NSData, NSNumber(value: Double(size))] as NSArray)
            }).first {
            let target = Int(ceil(level))
            source.workLock.lock()
            let first = source.scheduled.insert(target).inserted
            source.workLock.unlock()
            if first {
                decoding.addOperation {
                    _ = image(data, pixels: level)
                    source.workLock.lock()
                    source.scheduled.remove(target)
                    source.workLock.unlock()
                    DispatchQueue.main.async { redraw() }
                }
            }
            return fallback
        }
        source.decodeLock.lock(); defer { source.decodeLock.unlock() }
        if let cached = images.object(forKey: key) { return cached }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(ceil(level)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source.source, 0, options as CFDictionary) else { return nil }
        let result = NSImage(cgImage: bitmap, size: source.size)
        images.setObject(result, forKey: key, cost: bitmap.bytesPerRow * bitmap.height)
        return result
    }
    static func pixels(in target: CGRect, context: CGContext) -> CGFloat {
        let t = context.ctm
        // Keep a 2× detail margin before the final high-quality resample. A mip
        // chosen only just above the destination can soften fine text in photos.
        return 2 * max(target.width * hypot(t.a, t.b), target.height * hypot(t.c, t.d))
    }
    /// Used by regression benchmarks to measure cold/warm draws consistently.
    static func clear() { images.removeAllObjects(); sources.removeAllObjects() }
}
