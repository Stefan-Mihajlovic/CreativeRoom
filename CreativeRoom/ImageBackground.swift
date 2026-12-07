import SwiftUI
import Vision
import CoreImage

enum ImageBackground {
    enum Method { case automatic, color(UInt32, Double) }
    enum Failure: LocalizedError {
        case unreadable, noSubject, noMatch
        var errorDescription: String? {
            switch self {
            case .unreadable: return "This image could not be processed."
            case .noSubject: return "No foreground subject found. Try choosing a background color."
            case .noMatch: return "No pixels matched. Pick another color or increase the tolerance."
            }
        }
    }
    private static let context = StudioImageRenderer.context
    private static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

    // Blurring premultiplied reference pixels gives a local weighted mean after
    // unpremultiplication. Keep mixed edge colors out of both reference sets.
    private static let referenceKernel = CIColorKernel(source: """
        kernel vec4 referenceColor(__sample image, __sample confidence, float foreground) {
            float certainty = mix(1.0 - confidence.r, confidence.r, foreground);
            return image * smoothstep(0.90, 0.995, certainty);
        }
        """)

    private static let matteKernel = CIColorKernel(source: """
        kernel vec4 refineEdge(__sample image, __sample mask, __sample fore, __sample back) {
            float prior = clamp(mask.r, 0.0, 1.0);
            vec3 color = unpremultiply(image).rgb;
            vec3 background = unpremultiply(back).rgb;
            vec3 axis = unpremultiply(fore).rgb - background;
            vec3 observed = color - background;
            float contrast = dot(axis, axis);
            float coverage = clamp(dot(observed, axis) / max(contrast, 0.0001), 0.0, 1.0);
            float error = length(observed - coverage * axis);
            float support = smoothstep(0.003, 0.06, min(fore.a, back.a))
                          * smoothstep(0.0025, 0.04, contrast);
            support *= 1.0 - smoothstep(0.97, 1.0, prior);
            float fit = 1.0 - smoothstep(0.06, 0.24, error);
            // On light studio backdrops chromatic fringes can disagree with the
            // two-color model. Contract that uncertain band toward its solid side.
            float lightBackdrop = smoothstep(0.65, 0.90, min(min(background.r, background.g), background.b));
            float tightened = mix(prior, smoothstep(0.22, 0.91, prior), support * lightBackdrop);
            float alpha = mix(tightened, min(coverage, tightened), support * fit);
            // Keep the extent of Vision's subject. Similar colors nearby should
            // never resurrect a different object that Vision completely excluded.
            alpha *= smoothstep(0.0, 0.025, prior);
            vec3 clean = clamp((color - (1.0-alpha)*background) / max(alpha, 0.004), 0.0, 1.0);
            // When the mask misses some coverage, subtraction alone can leave
            // a black seam. Bound it with the nearby solid subject color.
            clean = max(clean, 0.8 * min(color, unpremultiply(fore).rgb));
            vec3 edge = mix(color, clean, support);
            float fringe = support * lightBackdrop * (1.0 - fit);
            edge = mix(edge, unpremultiply(fore).rgb, fringe);
            return vec4(edge, 1.0) * (alpha * image.a);
        }
        """)

    static func refine(image: CIImage, mask: CIImage) throws -> CIImage {
        let extent = image.extent
        let inset = min(7, max(1, max(extent.width, extent.height) / 640))
        let confidence = mask.clampedToExtent()
        func reference(foreground: Bool) throws -> CIImage {
            let filter = foreground ? "CIMorphologyMinimum" : "CIMorphologyMaximum"
            let core = confidence.applyingFilter(filter, parameters: [kCIInputRadiusKey: inset])
            guard let samples = referenceKernel?.apply(extent: extent, arguments: [image, core, foreground ? 1.0 : 0.0]) else {
                throw Failure.unreadable
            }
            return samples.clampedToExtent().applyingGaussianBlur(sigma: inset * 2.5).cropped(to: extent)
        }
        let foreground = try reference(foreground: true)
        let background = try reference(foreground: false)
        guard let result = matteKernel?.apply(extent: extent, arguments: [image, mask, foreground, background]) else {
            throw Failure.unreadable
        }
        return result
    }

    static func remove(from data: Data, using method: Method) throws -> Data {
        var decoded = CIImage(data: data, options: [.applyOrientationProperty: true])
        if decoded == nil, let image = NSImage(data: data), let cg = image.cgImage(forProposedRect:nil, context:nil, hints:nil) {
            decoded = CIImage(cgImage: cg)
        }
        guard let decoded else { throw Failure.unreadable }
        let image = decoded.transformed(by: .init(translationX: -decoded.extent.minX, y: -decoded.extent.minY))
        let bounds = image.extent.integral
        guard !bounds.isEmpty, bounds.width * bounds.height <= 100_000_000 else { throw Failure.unreadable }
        let output: CIImage
        switch method {
        case .automatic:
            let handler = VNImageRequestHandler(ciImage: image)
            let request = VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request])
            guard let subject = request.results?.first, !subject.allInstances.isEmpty else { throw Failure.noSubject }
            let buffer = try subject.generateScaledMaskForImage(forInstances: subject.allInstances, from: handler)
            let mask = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
            try Task.checkCancellation()
            output = try refine(image: image, mask: mask)
        case let .color(hex, tolerance):
            let w = Int(bounds.width), h = Int(bounds.height), stride = w * 4
            let r = Double((hex >> 16) & 255), g = Double((hex >> 8) & 255), b = Double(hex & 255)
            let threshold = max(0, min(1, tolerance)) * 255
            var pixels = Data(count: stride * h)
            var matched = false
            try pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                context.render(image, toBitmap: bytes.baseAddress!, rowBytes: stride, bounds: bounds, format: .RGBA8, colorSpace: rgb)
                for y in 0..<h {
                    if y % 64 == 0 { try Task.checkCancellation() }
                    for x in 0..<w {
                        let i = y * stride + x * 4
                        guard bytes[i+3] != 0 else { continue }
                        let unpremultiply = 255 / Double(bytes[i+3])
                        let distance = max(abs(Double(bytes[i])*unpremultiply-r), abs(Double(bytes[i+1])*unpremultiply-g), abs(Double(bytes[i+2])*unpremultiply-b))
                        let keep = threshold == 0 ? (distance < 0.5 ? 0.0 : 1.0) : min(1,max(0,(distance-threshold)/8))
                        if keep < 1 {
                            matched = true
                            for c in i...i+3 { bytes[c] = UInt8((Double(bytes[c])*keep).rounded()) }
                        }
                    }
                }
            }
            guard matched else { throw Failure.noMatch }
            output = CIImage(bitmapData: pixels, bytesPerRow: stride, size: bounds.size, format: .RGBA8, colorSpace: rgb)
        }
        try Task.checkCancellation()
        guard let png = context.pngRepresentation(of: output, format: .RGBA8, colorSpace: rgb) else { throw Failure.unreadable }
        return png
    }
}

struct BackgroundRemovalControls: View {
    let source: Data
    let hasOriginal: Bool
    let apply: (Data?) -> Void
    @State private var pickColor = false
    @State private var hex = "FFFFFF"
    @State private var tolerance = 10.0
    @State private var working = false
    @State private var processed: Data?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Background removal", selection: $pickColor) {
                Text("Automatic").tag(false)
                Text("Color").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if pickColor {
                HStack {
                    PaintInspector(label: "Background color", paint: LayerPaint(hex), solidOnly: true, showLabel: false) { paint in
                        if let color = paint.stops.first?.hex { hex = color }
                    }
                    ScreenSamplerButton { hex = $0.hex }
                }
                Text("Tolerance · \(Int(tolerance))%").font(.caption).foregroundStyle(.secondary)
                InspectorSlider(value: $tolerance, in: 0...100, step: 1).accessibilityLabel("Color tolerance")
            }
            Button { error = nil; working = true } label: {
                Label(working ? "Removing background…" : "Remove background", systemImage: "person.crop.rectangle")
            }
            if let error { Text(error).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
            if hasOriginal { Button("Restore original image") { error = nil; apply(nil) } }
        }.disabled(working)
        .onChange(of: processed) { _, result in
            guard let result else { return }
            apply(result)
            processed = nil
        }
        .task(id: working) {
            guard working else { return }
            let method: ImageBackground.Method = pickColor ? .color(UInt32(hex, radix:16) ?? 0xFFFFFF, tolerance/100) : .automatic
            let job = Task.detached(priority: .userInitiated) { [source] in try ImageBackground.remove(from: source, using: method) }
            defer { working = false }
            do {
                let png = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                try Task.checkCancellation()
                processed = png
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
