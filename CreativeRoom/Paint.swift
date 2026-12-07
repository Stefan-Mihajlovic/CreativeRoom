import AppKit

enum PaintKind: String, Codable, CaseIterable {
    case solid = "Solid", linear = "Linear", radial = "Radial", angular = "Angular", diamond = "Diamond", pattern = "Texture", image = "Image"
}

enum PatternTile: String, Codable, CaseIterable { case dots = "Dots", grid = "Grid", stripes = "Stripes", checker = "Checker", grain = "Grain" }

enum PaintBlend: String, Codable, CaseIterable {
    case normal = "Normal", multiply = "Multiply", screen = "Screen", overlay = "Overlay", softLight = "Soft light"
    var mode: CGBlendMode {
        switch self {
        case .normal: .normal
        case .multiply: .multiply
        case .screen: .screen
        case .overlay: .overlay
        case .softLight: .softLight
        }
    }
    var css: String { self == .softLight ? "soft-light" : rawValue.lowercased() }
}

struct ColorStop: Codable, Equatable, Identifiable {
    var id = UUID()
    var hex: String
    var position: Double
    var alpha = 1.0
    var color: NSColor { NSColor(hex: hex).withAlphaComponent(alpha) }
}

struct LayerPaint: Codable, Equatable {
    var numberVariables: [String: UUID]?
    var colorVariable: UUID?
    var kind = PaintKind.solid
    var stops: [ColorStop]
    var angle = 0.0
    var centerX = 0.5
    var centerY = 0.5
    var length = 1.0
    var radialAspect: Double?
    var hidden: Bool?
    var opacity: Double?
    var blend: PaintBlend?
    var imageData: Data?
    var originalImageData: Data?
    // Legacy image layers stretched their pixels when resized.
    var stretchImage: Bool?
    var imagePlacement: CGRect?
    var adjustments: ImageAdjustments?
    var tile = PatternTile.dots
    var pitch = 12.0

    init(_ hex: String) {
        stops = [ColorStop(hex: hex, position: 0), ColorStop(hex: hex == "8058F5" ? "FF6579" : "8058F5", position: 1)]
    }

    init(image data: Data, original: Data? = nil, stretch: Bool = false) {
        self.init("FFFFFF")
        kind = .image
        imageData = data
        originalImageData = original
        stretchImage = stretch ? true : nil
    }

    var isValid: Bool {
        (adjustments?.valid ?? true) && (0...1).contains(opacity ?? 1) && (2...12).contains(stops.count) &&
        (0.01...200).contains(pitch) && (0.00001...1000000).contains(length) && abs(angle) <= 3600 &&
        abs(centerX) <= 1000000 && abs(centerY) <= 1000000 && (0.001...1000).contains(radialAspect ?? 1) &&
        stops.allSatisfy { (0...1).contains($0.position) && (0...1).contains($0.alpha) } &&
        (imagePlacement.map { $0.origin.x.isFinite && $0.origin.y.isFinite && $0.size.width.isFinite && $0.size.height.isFinite && $0.size.width > 0 && $0.size.height > 0 } ?? true) &&
        (kind != .image || imageData?.isEmpty == false)
    }

    func matchesAppearance(of other: LayerPaint) -> Bool {
        guard stops.count == other.stops.count else { return false }
        var comparable = other
        for i in stops.indices { comparable.stops[i].id = stops[i].id }
        return self == comparable
    }

    var sorted: [ColorStop] { stops.sorted { $0.position < $1.position } }

    func interpolatedStop(at position: Double) -> ColorStop {
        let ordered = sorted
        let x = max(0, min(1, position))
        guard let first = ordered.first, let last = ordered.last else { return ColorStop(hex: "000000", position: x) }
        let a = ordered.last(where: { $0.position <= x }) ?? first
        let b = ordered.first(where: { $0.position > x }) ?? last
        let t = b.position > a.position ? max(0, min(1, (x-a.position)/(b.position-a.position))) : 0
        let color = NSColor(hex: a.hex).blended(withFraction: t, of: NSColor(hex: b.hex)) ?? a.color
        return ColorStop(hex: color.hex, position: x, alpha: a.alpha+(b.alpha-a.alpha)*t)
    }

    func draw(in rect: CGRect, context cg: CGContext) {
        guard !rect.isEmpty, let first = stops.first else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.clip(to: rect)
        if kind == .image {
            guard let image = renderedImage(in:rect,context:cg),
                  let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let target = imageRect(in: rect, imageSize: image.size)
            cg.translateBy(x: 0, y: target.minY + target.maxY)
            cg.scaleBy(x: 1, y: -1)
            if cg.interpolationQuality == .default { cg.interpolationQuality = .high }
            cg.draw(bitmap, in: target)
            return
        }
        if kind == .solid {
            cg.setFillColor(first.color.cgColor)
            cg.fill(rect)
            return
        }
        if kind == .pattern {
            let side = max(2, min(128, pitch))
            let origin = CGPoint(x: rect.minX, y: rect.minY)
            cg.translateBy(x: origin.x, y: origin.y)
            cg.scaleBy(x: 1, y: -1)
            if let image = sampleBitmap() { cg.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side), byTiling: true) }
            return
        }
        if kind == .angular || kind == .diamond {
            if let image = sampleBitmap() {
                cg.translateBy(x: 0, y: rect.minY + rect.maxY)
                cg.scaleBy(x: 1, y: -1)
                cg.draw(image, in: rect)
            }
            return
        }
        cg.translateBy(x: rect.minX, y: rect.minY)
        cg.scaleBy(x: rect.width, y: rect.height)
        let colors = sorted
        let locations = colors.map { CGFloat(min(1, max(0, $0.position))) }
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: colors.map { $0.color.cgColor } as CFArray, locations: locations) else { return }
        let ends: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        if kind == .linear {
            let (a,b) = endpoints
            cg.drawLinearGradient(gradient, start: a, end: b, options: ends)
        } else {
            cg.translateBy(x: centerX, y: centerY)
            cg.rotate(by: angle * .pi / 180)
            cg.scaleBy(x: 1, y: radialAspect ?? 1)
            cg.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero,
                                  endRadius: length * 0.5, options: ends)
        }
    }

    var endpoints: (CGPoint, CGPoint) {
        let radians = angle * .pi / 180
        let extent = (abs(cos(radians)) + abs(sin(radians))) * length / 2
        let x = cos(radians) * extent, y = sin(radians) * extent
        return (CGPoint(x: centerX-x, y: centerY-y), CGPoint(x: centerX+x, y: centerY+y))
    }

    private static let cache = NSCache<NSString, CGImage>()
    func sampleBitmap() -> CGImage? {
        let key = "\(kind)-\(stops.map { "\($0.hex):\($0.position):\($0.alpha)" })-\(tile)-\(angle)-\(centerX)-\(centerY)-\(length)" as NSString
        if let image = Self.cache.object(forKey: key) { return image }
        let side = kind == .pattern ? 64 : 384
        let colors = sorted.map { stop -> (Double,[Double]) in
            let c = stop.color.usingColorSpace(.sRGB)!
            return (stop.position, [c.redComponent,c.greenComponent,c.blueComponent,c.alphaComponent])
        }
        guard let first = colors.first, let last = colors.last else { return nil }
        let resolution = 1024
        var ramp = [[UInt8]]()
        ramp.reserveCapacity(resolution+1)
        for i in 0...resolution {
            let t = Double(i)/Double(resolution)
            let hi = colors.firstIndex { $0.0 >= t } ?? colors.count-1
            let a = t <= first.0 ? first : colors[max(0, hi-1)], b = t >= last.0 ? last : colors[hi]
            let f = max(0, min(1, (t-a.0)/max(0.000001,b.0-a.0)))
            ramp.append((0..<4).map { UInt8(clamping: Int(((1-f)*a.1[$0]+f*b.1[$0])*255)) })
        }
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let theta = angle * .pi / 180, cosA = cos(theta), sinA = sin(theta)
        for y in 0..<side {
            for x in 0..<side {
                let u = (Double(x)+0.5)/Double(side), v = (Double(y)+0.5)/Double(side)
                let dx = u-centerX, dy = v-centerY
                let t: Double
                if kind == .angular {
                    let turn = (atan2(dy, dx) - theta) / (2 * .pi)
                    t = turn - floor(turn)
                } else if kind == .diamond {
                    t = min(1,(abs(dx*cosA+dy*sinA) + abs(-dx*sinA+dy*cosA))*2/max(0.001,length))
                } else {
                    switch tile {
                    case .dots: t = hypot(u-0.5,v-0.5) < 0.17 ? 1 : 0
                    case .grid: t = u < 0.085 || v < 0.085 ? 1 : 0
                    case .stripes: t = (u+v).truncatingRemainder(dividingBy: 1) < 0.24 ? 1 : 0
                    case .checker: t = (u < 0.5) == (v < 0.5) ? 1 : 0
                    case .grain:
                        var seed = UInt32(x+y*side) &* 747796405 &+ 2891336453
                        seed = ((seed >> ((seed >> 28) + 4)) ^ seed) &* 277803737
                        t = Double((seed >> 22) ^ seed) / Double(UInt32.max)
                    }
                }
                let index = 4*(x+y*side)
                let sample = ramp[min(resolution,max(0,Int(t*Double(resolution))))]
                for ch in 0..<4 { bytes[index+ch] = sample[ch] }
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4*side,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        Self.cache.totalCostLimit = 12*1024*1024
        Self.cache.setObject(image, forKey: key, cost: bytes.count)
        return image
    }
}

extension Layer {
    var supportsFillInspector: Bool {
        ![.video, .line, .arrow].contains(kind) && (kind != .pencil || strokes == nil) && isGroup != true
    }

    mutating func migrateImageFill() {
        guard kind == .image, let imageData else { return }
        setFills([LayerPaint(image: imageData, original: originalImageData, stretch: true)])
        self.imageData = nil
        originalImageData = nil
        if overrides?.remove(.imageData) != nil { overrides?.insert(.fill) }
    }

    func hasMatchingFills(_ other: Layer) -> Bool {
        let lhs = fillStack, rhs = other.fillStack
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { $0.matchesAppearance(of: $1) }
    }

    var fillStack: [LayerPaint] {
        guard noFill != true else { return [] }
        let stack = [paint ?? LayerPaint(fill)] + (extraFills ?? [])
        guard kind == .frame, frameFill == false else { return stack }
        // Older documents could hide every paint with one frame-level switch.
        return stack.map { paint in var hidden = paint; hidden.hidden = true; return hidden }
    }
    var hasVisibleFill: Bool {
        noFill != true && (paint?.hidden != true || extraFills?.contains(where: { $0.hidden != true }) == true)
    }
    mutating func setFills(_ paints: [LayerPaint]) {
        noFill = paints.isEmpty ? true : nil
        paint = paints.first
        extraFills = paints.count > 1 ? Array(paints.dropFirst()) : nil
        if let hex = paint?.stops.first?.hex { fill = hex }
        if kind == .frame { frameFill = nil }
    }
    func drawPaint(in rect: CGRect, context cg: CGContext) {
        guard noFill != true else { return }
        guard let paint else { cg.setFillColor(NSColor(hex: fill).cgColor); cg.fill(rect); return }
        let visible = ([paint] + (extraFills ?? [])).filter { $0.hidden != true }
        guard !visible.isEmpty else { return }
        // A normal image fill is already one compositing operation. Avoid allocating
        // and blending a viewport-sized transparency surface on every pan/zoom.
        if visible.count == 1, let image = visible.first, image.kind == .image,
           (image.opacity ?? 1) == 1, (image.blend?.mode ?? .normal) == .normal {
            image.draw(in: rect, context: cg)
            return
        }
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        for item in visible {
            cg.saveGState()
            cg.setBlendMode(item.blend?.mode ?? .normal)
            cg.setAlpha(item.opacity ?? 1)
            item.draw(in: rect, context: cg)
            cg.restoreGState()
        }
        cg.endTransparencyLayer()
    }
}

/// A row carries its paint across documents. Its source determines which stack
/// receives it when the paste target is a layer rather than another paint row.
struct CopiedPaint: Codable {
    enum Source: String, Codable { case fill, stroke }
    static let type = NSPasteboard.PasteboardType("studio.creativeroom.paint")
    var paint: LayerPaint
    var source: Source
    var additional: [LayerPaint]?
    var paints: [LayerPaint] { [paint] + (additional ?? []) }

    init(paint: LayerPaint, source: Source) { self.paint = paint; self.source = source }

    init?(paints: [LayerPaint], source: Source) {
        guard let first = paints.first, paints.count <= 16 else { return nil }
        self.init(paint: first, source: source)
        additional = paints.count > 1 ? Array(paints.dropFirst()) : nil
    }

    func write(to board: NSPasteboard = .general) {
        guard let data = try? PropertyListEncoder().encode(self) else { return }
        board.clearContents()
        board.setData(data, forType: Self.type)
    }

    static func read(from board: NSPasteboard = .general) -> Self? {
        guard let data = board.data(forType: type),
              let item = try? PropertyListDecoder().decode(Self.self, from: data), item.paints.count <= 16, item.paints.allSatisfy(\.isValid) else { return nil }
        return item
    }

    func append(to layer: inout Layer) {
        switch source {
        case .fill:
            guard layer.supportsFillInspector, layer.fillStack.count + paints.count <= 16 else { return }
            layer.setFills(layer.fillStack + paints)
        case .stroke:
            guard layer.isGroup != true, layer.strokeStack.count + paints.count <= 16 else { return }
            let strokes = paints.map { paint in
                var stroke = LayerStroke(paint: paint)
                if !layer.hasClosedOutline { stroke.position = .center }
                if layer.kind == .arrow { stroke.end = .arrow }
                return stroke
            }
            layer.setStrokes(layer.strokeStack + strokes)
        }
    }

    /// Replace just the selected paints. Stroke geometry belongs to the destination.
    func replacing(_ indices: IndexSet, in fills: [LayerPaint]) -> [LayerPaint]? {
        guard let first = indices.first, indices.isSubset(of: IndexSet(integersIn: fills.indices)),
              fills.count - indices.count + paints.count <= 16 else { return nil }
        var result = fills
        for index in indices.reversed() { result.remove(at: index) }
        result.insert(contentsOf: paints, at: first)
        return result
    }

    func replacing(_ indices: IndexSet, in strokes: [LayerStroke]) -> [LayerStroke]? {
        guard let first = indices.first, indices.isSubset(of: IndexSet(integersIn: strokes.indices)),
              strokes.count - indices.count + paints.count <= 16 else { return nil }
        let originals = indices.map { strokes[$0] }
        var result = strokes
        for index in indices.reversed() { result.remove(at: index) }
        for (offset, paint) in paints.enumerated() {
            var stroke = originals[min(offset, originals.count - 1)]
            if offset >= originals.count { stroke.id = UUID() }
            stroke.paint = paint
            stroke.paint.hidden = nil
            result.insert(stroke, at: first + offset)
        }
        return result
    }

    func forRow(_ destination: Source) -> LayerPaint {
        var result = paint
        if destination == .stroke { result.hidden = nil }
        return result
    }
}
