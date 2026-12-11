import AppKit
import MetalKit
import CoreText

/// A retained display list, in document coordinates. Paths and glyph outlines are
/// rasterized by Metal at the current camera scale, never enlarged from a bitmap.
/// Effect groups keep an isolated raster fallback so unsupported effects stay exact.
struct CanvasMetalScene {
    struct Draw {
        let mask: MTLBuffer?
        let count: Int
        let cover: MTLBuffer
        let bounds: CGRect
        let paint: MTLBuffer
        let texture: MTLTexture?
    }
    let revision: UInt64
    let density: CGFloat
    let draws: [Draw]
    let vectorCount: Int
    let rasterCount: Int
    let bytes: Int

    static func prepare(board: Artboard, graph: PageScene, revision: UInt64, excluding: UUID?,
                        background: String, density: CGFloat, appearance: NSAppearance,
                        device: MTLDevice, budget: Int, cancelled: @escaping () -> Bool) -> Self? {
        let builder = Builder(board: board, graph: graph, excluding: excluding, background: background,
                              density: density, device: device, budget: budget, cancelled: cancelled)
        appearance.performAsCurrentDrawingAppearance { builder.build() }
        guard !cancelled(), !builder.failed else { return nil }
        return Self(revision: revision, density: density, draws: builder.draws, vectorCount: builder.vectors,
                    rasterCount: builder.rasters, bytes: builder.bytes)
    }

    private final class Builder {
        let board: Artboard, graph: PageScene, excluding: UUID?, background: String
        let density: CGFloat, device: MTLDevice, budget: Int, cancelled: () -> Bool
        let loader: MTKTextureLoader
        var draws: [Draw] = [], vectors = 0, rasters = 0, bytes = 0, failed = false
        var imageTextures: [Data: MTLTexture] = [:]
        let imageAllowance: Int
        let images: Set<Data>
        init(board: Artboard, graph: PageScene, excluding: UUID?, background: String, density: CGFloat,
             device: MTLDevice, budget: Int, cancelled: @escaping () -> Bool) {
            self.board = board; self.graph = graph; self.excluding = excluding; self.background = background
            self.density = density; self.device = device; self.budget = budget; self.cancelled = cancelled
            loader = MTKTextureLoader(device: device)
            images = Set(graph.ordered.filter(\.visible).flatMap { item in
                item.layer.fillStack.compactMap(\.imageData) + (item.layer.imageData.map { [$0] } ?? [])
            })
            imageAllowance = max(4 * 1024 * 1024, min(192 * 1024 * 1024, budget / max(2, images.count + 1)))
        }
        func build() {
            // Decode independent sources on two workers; model/layout and Metal
            // resource preparation remain serialized on this background queue.
            let queue = OperationQueue(); queue.maxConcurrentOperationCount = 2
            queue.qualityOfService = .userInitiated
            for data in images {
                queue.addOperation { [self] in
                    guard !cancelled(), let limit = imageLimit(data) else { return }
                    guard CanvasMetalTextures.cache.object(forKey: textureKey(data, limit)) == nil else { return }
                    _ = ImageRasterCache.image(data, pixels: limit)
                }
            }
            queue.waitUntilAllOperationsAreFinished()

            // Root-level backdrop filters can sample other roots. Keep their entire
            // compositing context together; splitting it would change the effect.
            let roots = graph.children[nil] ?? []
            if roots.contains(where: { $0.effects?.contains(where: { $0.enabled && $0.kind.usesBackdrop }) == true }) {
                raster(roots, transform: .identity, clip: nil)
            } else {
                for root in roots { visit(root) }
            }
        }
        func visit(_ layer: Layer) {
            guard !cancelled(), layer.id != excluding, let item = graph.byID[layer.id], item.visible else { return }
            let children = graph.children[layer.id] ?? []
            let fills = layer.fillStack.filter { $0.hidden != true }
            let strokes = layer.strokeStack.filter { $0.visible && $0.maxWidth > 0 }
            let hasBackdropChild = children.contains { $0.effects?.contains(where: { $0.enabled && $0.kind.usesBackdrop }) == true }
            let complex = layer.effects?.contains(where: \.enabled) == true || layer.maskMode != nil || hasBackdropChild ||
                (layer.kind == .frame && layer.booleanOperation != nil) || layer.kind == .video ||
                (layer.opacity < 1 && (!children.isEmpty || fills.count + strokes.count > 1)) ||
                (fills + strokes.map(\.paint)).contains { ($0.blend ?? .normal) != .normal || $0.adjustments != nil }
            if complex { raster([layer], transform: item.parentToPage, clip: clipping(item)); return }
            let start = draws.count, previousBytes = bytes, previousVectors = vectors
            var textParts: [(CGPath, LayerPaint)]?
            if layer.kind == .text {
                textParts = glyphs(layer)
                if textParts == nil { raster([layer], transform: item.parentToPage, clip: clipping(item)); return }
            }
            let clip = clipping(item)
            func paint(_ path: CGPath, _ fill: LayerPaint, _ rect: CGRect) {
                append(path, transform: item.toPage, clip: clip, paint: fill, rect: rect, alpha: layer.opacity)
            }
            func outline() -> CGPath {
                if (layer.kind == .rectangle || layer.kind == .image || layer.kind == .frame),
                   !layer.hasRoundedCorners, layer.booleanOperation == nil {
                    return CGPath(rect: layer.rect, transform: nil)
                }
                return layer.path().cgPath
            }
            if layer.kind == .text {
                if layer.hasVisibleFill {
                    let bounds = layer.rect.union(layer.textInkBounds)
                    for (path, fill) in textParts! { paint(path, fill, bounds) }
                }
            } else if layer.kind == .image, layer.paint == nil, layer.noFill != true, let data = layer.imageData {
                paint(outline(), LayerPaint(image: data, stretch: true), layer.rect)
            } else if let regions = layer.vectorFillPaths {
                for (fill, path) in regions {
                    for fill in fill.map({ [$0] }) ?? fills { paint(path.cgPath, fill, layer.rect) }
                }
            } else if layer.hasClosedOutline {
                let path = outline()
                for fill in fills { paint(path, fill, layer.rect) }
            }
            // Drawing order matches BoardRenderer: frame body, children, strokes.
            for child in children where layer.kind == .frame { visit(child) }
            for stroke in strokes {
                let path = layer.strokeOutline(stroke)
                paint(path, stroke.paint, path.boundingBoxOfPath)
            }
            if failed {
                // Allocation/unsupported paint failures must not publish a partial scene.
                draws.removeSubrange(start...); bytes = previousBytes; vectors = previousVectors
            }
        }
        func clipping(_ item: PlacedLayer) -> CGPath? {
            var clip: CGPath? = item.clip.isInfinite ? nil : CGPath(rect: item.clip, transform: nil)
            for path in item.roundedClips { clip = clip.map { $0.intersection(path) } ?? path }
            return clip
        }
        func glyphs(_ layer: Layer) -> [(CGPath, LayerPaint)]? {
            // Color glyphs and decorations use the faithful text renderer. Ordinary
            // rich text retains its font, wrapping, ligatures, tracking and run colors.
            if layer.textRuns?.contains(where: { $0.underline != 0 || $0.strike != 0 || ($0.opacity ?? 1) < 1 }) == true { return nil }
            let storage = NSTextStorage(attributedString: layer.attributedText), layout = NSLayoutManager()
            let rect = layer.textDrawingRect, box = NSTextContainer(size: rect.size)
            box.lineFragmentPadding = 0; storage.addLayoutManager(layout); layout.addTextContainer(box)
            layout.ensureLayout(for: box)
            var parts: [String: CGMutablePath] = [:], order: [String] = [], unsupported = false
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: box)) { line, _, _, range, _ in
                for i in range.location..<NSMaxRange(range) {
                    let character = layout.characterIndexForGlyph(at: i)
                    let font = storage.attribute(.font, at: character, effectiveRange: nil) as? NSFont ?? layer.font
                    let key = (storage.attribute(.foregroundColor, at: character, effectiveRange: nil) as? NSColor)?.hex ?? layer.fill
                    let ns = storage.string as NSString
                    if character < ns.length {
                        var utf16 = ns.character(at: character), probe: CGGlyph = 0
                        // TextKit may substitute a fallback font without changing
                        // the storage attribute. Preserve those runs via TextKit.
                        if !CTFontGetGlyphsForCharacters(font as CTFont, &utf16, &probe, 1) { unsupported = true }
                    }
                    let p = layout.location(forGlyphAt: i)
                    var transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                        tx: layer.x + line.minX + p.x, ty: rect.minY + line.minY + p.y)
                    guard let glyph = CGGlyph(exactly: layout.glyph(at: i)),
                          let path = CTFontCreatePathForGlyph(font as CTFont, glyph, &transform) else {
                        let ns = storage.string as NSString
                        if character < ns.length {
                            if let scalar = UnicodeScalar(ns.character(at: character)) {
                                if !CharacterSet.whitespacesAndNewlines.contains(scalar) { unsupported = true }
                            } else { unsupported = true }
                        }
                        continue
                    }
                    if parts[key] == nil { parts[key] = CGMutablePath(); order.append(key) }
                    let width = storage.attribute(.strokeWidth, at: character, effectiveRange: nil) as? Double ?? 0
                    if width < 0 {
                        let edge = path.copy(strokingWithWidth: -width * font.pointSize / 100, lineCap: .round, lineJoin: .round, miterLimit: 2)
                        parts[key]?.addPath(path.union(edge))
                    } else { parts[key]?.addPath(path) }
                }
            }
            guard !unsupported else { return nil }
            func visible(_ path: CGPath) -> CGPath {
                layer.resolvedLineHeight > 0 ? path : path.intersection(CGPath(rect: rect, transform: nil))
            }
            if layer.paint != nil && layer.textRuns == nil {
                let whole = CGMutablePath(); for key in order { whole.addPath(parts[key]!) }
                return layer.fillStack.filter { $0.hidden != true }.map { (visible(whole), $0) }
            }
            return order.map { (visible(parts[$0]!), LayerPaint($0)) }
        }
        func texture(_ image: CGImage) -> MTLTexture? {
            // Normalize to the same sRGB premultiplied bytes used by Core Graphics.
            guard let cg = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            cg.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let normalized = cg.makeImage(), let result = try? loader.newTexture(cgImage: normalized,
                options: [.SRGB: false, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.topLeft,
                          .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue)]) else { return nil }
            bytes += result.width * result.height * 4 * 4 / 3
            return result
        }
        func imageLimit(_ data: Data) -> CGFloat? {
            guard let size = ImageRasterCache.size(data) else { return nil }
            let ratio = min(1, sqrt(CGFloat(imageAllowance) * 0.75 / (size.width * size.height * 4)), 16384 / max(size.width, size.height))
            return ratio < 1 ? pow(2, floor(log2(max(size.width, size.height) * ratio))) : max(size.width, size.height)
        }
        func textureKey(_ data: Data, _ limit: CGFloat) -> NSArray {
            [data as NSData, NSNumber(value: Double(limit)), NSNumber(value: device.registryID)] as NSArray
        }
        func imageTexture(_ data: Data) -> MTLTexture? {
            if let image = imageTextures[data] { return image }
            guard let limit = imageLimit(data) else { return nil }
            let key = textureKey(data, limit)
            if let cached = CanvasMetalTextures.cache.object(forKey: key) {
                imageTextures[data] = cached.texture
                bytes += cached.texture.width * cached.texture.height * 4 * 4 / 3
                return cached.texture
            }
            guard let image = ImageRasterCache.image(data, pixels: limit)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let result = texture(image) else { return nil }
            CanvasMetalTextures.cache.setObject(CanvasMetalTextures.Entry(result), forKey: key,
                                                cost: result.width * result.height * 4 * 4 / 3)
            imageTextures[data] = result; return result
        }
        func append(_ original: CGPath, transform: CGAffineTransform, clip: CGPath?, paint: LayerPaint,
                    rect: CGRect, alpha: Double, suppliedTexture: MTLTexture? = nil, raster: Bool = false) {
            guard !cancelled(), !rect.isEmpty, paint.hidden != true else { return }
            var transform = transform
            guard var path = original.copy(using: &transform) else { failed = true; return }
            if let clip {
                var rect = CGRect.zero
                if !clip.isRect(&rect) || !rect.contains(path.boundingBox) { path = path.intersection(clip) }
            }
            let bounds = path.boundingBoxOfPath
            guard !path.isEmpty, !bounds.isEmpty, bounds.width.isFinite, bounds.height.isFinite else { return }
            var texture = suppliedTexture, paintRect = rect
            var kind: Float
            switch paint.kind {
            case .solid: kind = 0
            case .linear: kind = 1
            case .radial: kind = 2
            case .angular: kind = 3
            case .diamond: kind = 4
            case .image:
                kind = 5
                if texture == nil, let data = paint.imageData {
                    texture = imageTexture(data)
                    if let size = ImageRasterCache.size(data) { paintRect = paint.imageRect(in: rect, imageSize: size) }
                }
                guard texture != nil else { failed = true; return }
            case .pattern:
                kind = 6
                guard let image = paint.sampleBitmap(), let tile = self.texture(image) else { failed = true; return }
                texture = tile
                let pitch = max(2, min(128, paint.pitch))
                paintRect = CGRect(x: rect.minX, y: rect.minY, width: pitch, height: pitch)
            }
            let inverse = transform.inverted()
            func vertex(_ p: CGPoint) -> SIMD4<Float> {
                let local = p.applying(inverse)
                return SIMD4(Float(p.x), Float(p.y), Float((local.x - paintRect.minX) / paintRect.width),
                             Float((local.y - paintRect.minY) / paintRect.height))
            }
            // Tessellate curves once to < 0.12 physical pixels at the editor's
            // maximum 1200% zoom on a 2x display. Winding is evaluated by Metal.
            var triangles: [SIMD4<Float>] = [], first: CGPoint?, previous: CGPoint?
            // For an axis-aligned rectangle the cover quad is already the
            // complete shape. No tessellation, extra buffer or stencil pass.
            var rectBounds = CGRect.zero
            if !path.isRect(&rectBounds) {
                path.flattened(threshold: 0.004).applyWithBlock { pointer in
                    let element = pointer.pointee
                    switch element.type {
                    case .moveToPoint: first = element.points[0]; previous = first
                    case .addLineToPoint:
                        let p = element.points[0]
                        if let a = first, let b = previous, a != b { triangles += [vertex(a), vertex(b), vertex(p)] }
                        previous = p
                    case .closeSubpath: first = nil; previous = nil
                    default: break
                    }
                }
                guard !triangles.isEmpty else { return }
            }
            let a = CGPoint(x: bounds.minX, y: bounds.minY), b = CGPoint(x: bounds.minX, y: bounds.maxY)
            let c = CGPoint(x: bounds.maxX, y: bounds.minY), d = CGPoint(x: bounds.maxX, y: bounds.maxY)
            let cover = [a,b,c,c,b,d].map(vertex)
            let stops = paint.kind == .solid ? paint.stops : paint.sorted
            var uniforms: [SIMD4<Float>] = [
                SIMD4(kind, Float(alpha * (paint.opacity ?? 1)), Float(stops.count), Float(paint.radialAspect ?? 1)),
                SIMD4(Float(paint.centerX), Float(paint.centerY), Float(paint.length), Float(paint.angle * .pi / 180))
            ]
            // The fragment shader reads a single color for flat fills and
            // no stops for textures. Only gradients need the full stop table.
            if kind < 5 {
                let count = kind == 0 ? 1 : stops.count
                for stop in stops.prefix(count) {
                    let color = stop.color.usingColorSpace(.sRGB)!
                    uniforms.append(SIMD4(Float(color.redComponent), Float(color.greenComponent), Float(color.blueComponent), Float(color.alphaComponent)))
                }
                if kind != 0 {
                    while uniforms.count < 14 { uniforms.append(.zero) }
                    for stop in stops { uniforms.append(SIMD4(Float(stop.position), 0, 0, 0)) }
                }
            }
            func buffer(_ values: [SIMD4<Float>]) -> MTLBuffer? {
                device.makeBuffer(bytes: values, length: values.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
            }
            let vertices = triangles.isEmpty ? nil : buffer(triangles)
            guard triangles.isEmpty || vertices != nil, let quad = buffer(cover),
                  let parameters = buffer(uniforms) else { failed = true; return }
            bytes += (vertices?.length ?? 0) + quad.length + parameters.length
            draws.append(Draw(mask: vertices, count: triangles.count, cover: quad, bounds: bounds,
                              paint: parameters, texture: texture))
            if !raster { vectors += 1 }
        }
        func raster(_ roots: [Layer], transform: CGAffineTransform, clip: CGPath?) {
            guard !cancelled() else { return }
            var area = CGRect.null
            for root in roots where root.visible && root.id != excluding {
                area = area.union(EffectRenderer.visualBounds(root, children: graph.children, exact: true).applying(transform))
            }
            if let clip { area = area.intersection(clip.boundingBoxOfPath) }
            guard !area.isNull, !area.isEmpty else { return }
            area = area.insetBy(dx: -1 / density, dy: -1 / density)
            let allowance = max(4 * 1024 * 1024, min(64 * 1024 * 1024, budget / max(4, graph.ordered.count)))
            let quality = min(density, sqrt(CGFloat(allowance) / (4 * area.width * area.height)), 8192 / max(area.width, area.height))
            let w = max(1, Int(ceil(area.width * quality))), h = max(1, Int(ceil(area.height * quality)))
            guard let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { failed = true; return }
            NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            cg.translateBy(x: 0, y: CGFloat(h)); cg.scaleBy(x: quality, y: -quality)
            cg.translateBy(x: -area.minX, y: -area.minY)
            if let clip { cg.addPath(clip); cg.clip() }
            cg.concatenate(transform); cg.interpolationQuality = .high
            var children = graph.children; children[nil] = roots
            BoardRenderer.drawLayers(board.layers, excluding: excluding, background: background, children: children)
            guard let image = cg.makeImage(), let texture = texture(image) else { failed = true; return }
            var paint = LayerPaint("FFFFFF"); paint.kind = .image
            // Exact pixel-aligned extent, including the final fractional row/column.
            area.size = CGSize(width: CGFloat(w) / quality, height: CGFloat(h) / quality)
            append(CGPath(rect: area, transform: nil), transform: .identity, clip: nil, paint: paint,
                   rect: area, alpha: 1, suppliedTexture: texture, raster: true)
            rasters += 1
        }
    }
}

/// Stencil-and-cover path rendering preserves concavities and glyph counters.
/// 4x MSAA supplies edge coverage at the final display resolution.
final class CanvasMetalPainter {
    let samples: Int
    private let maskPipeline: MTLRenderPipelineState, paintPipeline: MTLRenderPipelineState
    private let winding: MTLDepthStencilState, covering: MTLDepthStencilState
    init?(device: MTLDevice) {
        samples = device.supportsTextureSampleCount(4) ? 4 : 1
        guard let library = try? device.makeLibrary(source: Self.shader, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "pathVertex")
        descriptor.rasterSampleCount = samples; descriptor.stencilAttachmentPixelFormat = .stencil8
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.colorAttachments[0].writeMask = []
        guard let mask = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        maskPipeline = mask
        descriptor.fragmentFunction = library.makeFunction(name: "pathPaint")
        let color = descriptor.colorAttachments[0]!
        color.writeMask = .all; color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one; color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha; color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let paint = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        paintPipeline = paint
        let stencil = MTLDepthStencilDescriptor()
        let front = MTLStencilDescriptor(), back = MTLStencilDescriptor()
        front.stencilCompareFunction = .always; back.stencilCompareFunction = .always
        front.depthStencilPassOperation = .incrementWrap; back.depthStencilPassOperation = .decrementWrap
        stencil.frontFaceStencil = front; stencil.backFaceStencil = back
        guard let winding = device.makeDepthStencilState(descriptor: stencil) else { return nil }
        self.winding = winding
        let cover = MTLStencilDescriptor(); cover.stencilCompareFunction = .notEqual
        cover.depthStencilPassOperation = .zero
        stencil.frontFaceStencil = cover; stencil.backFaceStencil = cover
        guard let covering = device.makeDepthStencilState(descriptor: stencil) else { return nil }
        self.covering = covering
    }
    func encode(_ scene: CanvasMetalScene, into encoder: MTLRenderCommandEncoder, size: CGSize, origin: CGPoint, scale: CGFloat) {
        var camera: [SIMD4<Float>] = [SIMD4(Float(origin.x), Float(origin.y), Float(scale), 0),
                                     SIMD4(Float(size.width), Float(size.height), 0, 0)]
        encoder.setVertexBytes(&camera, length: 32, index: 1)
        encoder.setCullMode(.none); encoder.setStencilReferenceValue(0)
        let visible = CGRect(x: -origin.x / scale, y: -origin.y / scale, width: size.width / scale, height: size.height / scale)
        for draw in scene.draws where draw.bounds.intersects(visible) {
            if let mask = draw.mask {
                encoder.setRenderPipelineState(maskPipeline); encoder.setDepthStencilState(winding)
                encoder.setVertexBuffer(mask, offset: 0, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: draw.count)
            }
            encoder.setRenderPipelineState(paintPipeline)
            encoder.setDepthStencilState(draw.mask == nil ? nil : covering)
            encoder.setVertexBuffer(draw.cover, offset: 0, index: 0)
            encoder.setFragmentBuffer(draw.paint, offset: 0, index: 0)
            encoder.setFragmentTexture(draw.texture, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
    }
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct V { float4 position [[position]]; float2 uv; };
    vertex V pathVertex(uint id [[vertex_id]], constant float4 *vertices [[buffer(0)]], constant float4 *camera [[buffer(1)]]) {
        float4 v = vertices[id]; float2 p = (v.xy * camera[0].z + camera[0].xy) / camera[1].xy;
        return {float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1), v.zw};
    }
    fragment float4 pathPaint(V v [[stage_in]], constant float4 *p [[buffer(0)]], texture2d<float> image [[texture(0)]]) {
        float kind = p[0].x, alpha = p[0].y;
        if (kind == 5 || kind == 6) {
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
            constexpr sampler tile(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
            // Keep UV derivatives continuous across tile boundaries; applying
            // fract before sampling would pick a blurry mip at every seam.
            if (kind == 6) return image.sample(tile, v.uv) * alpha;
            // Sample before testing coverage. Implicit mip derivatives are undefined
            // in divergent control flow, producing a stripe of the last mip level.
            float4 pixel = image.sample(s, v.uv);
            return (any(v.uv < 0) || any(v.uv > 1)) ? float4(0) : pixel * alpha;
        }
        float4 color = p[2];
        if (kind != 0) {
            float2 d = v.uv - p[1].xy; float a = p[1].w, length = p[1].z;
            float2 direction = float2(cos(a), sin(a)); float t = 0;
            if (kind == 1) t = 0.5 + dot(d, direction) / max(1e-8, (abs(direction.x) + abs(direction.y)) * length);
            else if (kind == 2) t = metal::length(float2(dot(d, direction), dot(d, float2(-direction.y,direction.x)) / p[0].w)) * 2 / length;
            else if (kind == 3) t = fract((atan2(d.y,d.x) - a) / (2 * M_PI_F));
            else t = (abs(dot(d,direction)) + abs(dot(d,float2(-direction.y,direction.x)))) * 2 / length;
            int count = int(p[0].z);
            for (int i = 1; i < count; ++i) {
                float low = p[14+i-1].x, high = p[14+i].x;
                if (t >= low) color = mix(p[2+i-1], p[2+i], clamp((t-low) / max(1e-8,high-low),0.0f,1.0f));
            }
        }
        color.a *= alpha; color.rgb *= color.a; return color;
    }
    """
}

private enum CanvasMetalTextures {
    final class Entry: NSObject {
        let texture: MTLTexture
        init(_ texture: MTLTexture) { self.texture = texture }
    }
    static let cache: NSCache<NSArray, Entry> = {
        let cache = NSCache<NSArray, Entry>()
        cache.totalCostLimit = 256 * 1024 * 1024; cache.countLimit = 32
        return cache
    }()
}
