import AppKit
import CoreImage

struct ImageAdjustments: Equatable, Codable {
    var exposure = 0.0, contrast = 0.0, saturation = 0.0, temperature = 0.0
    var tint = 0.0, highlights = 0.0, shadows = 0.0

    static let controls: [(String, WritableKeyPath<Self, Double>)] = [
        ("Exposure", \.exposure), ("Contrast", \.contrast), ("Saturation", \.saturation),
        ("Temperature", \.temperature), ("Tint", \.tint), ("Highlights", \.highlights), ("Shadows", \.shadows)
    ]
    var valid: Bool { Self.controls.allSatisfy { (-1...1).contains(self[keyPath: $0.1]) } }
    private static let images: NSCache<NSArray, NSImage> = {
        let cache = NSCache<NSArray, NSImage>()
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()

    func render(_ data: Data, original: NSImage) -> NSImage? {
        guard let bitmap = original.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let key = [data as NSData, Self.controls.map { self[keyPath: $0.1] } as NSArray, NSNumber(value:bitmap.width), NSNumber(value:bitmap.height)] as NSArray
        if let cached = Self.images.object(forKey:key) { return cached }
        var image = CIImage(cgImage: bitmap)
        if exposure != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": exposure * 2]) }
        if temperature != 0 || tint != 0 {
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 + 3200 * temperature, y: tint * 100),
                "inputTargetNeutral": CIVector(x: 6500, y: 0)])
        }
        if contrast != 0 || saturation != 0 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1 + contrast * 0.85, kCIInputSaturationKey: 1 + saturation])
        }
        if shadows != 0 || highlights != 0 {
            image = image.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: 0.25, y: 0.25 + 0.18 * shadows),
                "inputPoint2": CIVector(x: 0.5, y: 0.5 + 0.035 * (shadows + highlights)),
                "inputPoint3": CIVector(x: 0.75, y: 0.75 + 0.18 * highlights),
                "inputPoint4": CIVector(x: 1, y: 1)])
        }
        guard let result = StudioImageRenderer.context.createCGImage(image, from: image.extent) else { return nil }
        let adjusted = NSImage(cgImage: result, size: original.size)
        Self.images.setObject(adjusted, forKey: key, cost: result.bytesPerRow * result.height)
        return adjusted
    }
}

extension LayerPaint {
    func renderedImage(in rect: CGRect, context: CGContext) -> NSImage? {
        guard let imageData, let size = ImageRasterCache.size(imageData) else { return renderedImage }
        let target = imageRect(in:rect,imageSize:size)
        guard let original = BoardRenderer.cachedImage(data:imageData,in:target,context:context) else { return nil }
        guard let adjustments, adjustments != ImageAdjustments() else { return original }
        return adjustments.render(imageData,original:original) ?? original
    }
    var renderedImage: NSImage? {
        guard let imageData, let original = BoardRenderer.cachedImage(data: imageData) else { return nil }
        guard let adjustments, adjustments != ImageAdjustments() else { return original }
        return adjustments.render(imageData, original: original) ?? original
    }
}
