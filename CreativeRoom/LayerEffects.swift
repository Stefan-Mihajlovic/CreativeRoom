import AppKit
import CoreImage
import Metal

enum StudioImageRenderer {
    static let context: CIContext = {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false]
        if let device = MTLCreateSystemDefaultDevice() { return CIContext(mtlDevice: device, options: options) }
        return CIContext(options: options)
    }()
}

enum EffectKind: String, Codable, CaseIterable {
    case drop = "Drop shadow", inner = "Inner shadow", blur = "Layer blur", background = "Background blur"
    case grain = "Noise", texture = "Texture", glass = "Glass", shader = "Shader effect"
    var radiusRange: ClosedRange<Double> {
        switch self {
        case .blur, .background: 0...2000
        default: 0...100
        }
    }
    var usesBackdrop: Bool { self == .background || self == .glass }
}

struct GlassOptics: Codable, Equatable {
    var angle = -45.0, intensity = 80.0, refraction = 85.0, depth = 75.0
    var dispersion = 60.0, frost = 4.0, splay = 0.0
    static let distanceRange = 0.0...2000.0
    static let strengthRange = 0.0...400.0

    var valid: Bool {
        (-180...180).contains(angle) && Self.distanceRange.contains(depth) && Self.distanceRange.contains(frost) &&
        [intensity, refraction, dispersion, splay].allSatisfy(Self.strengthRange.contains)
    }
    func bevel(for size: CGSize) -> CGFloat {
        min(max(1, depth), min(size.width, size.height) / 2)
    }
    // The bevels meet at the middle. Beyond that width, extra depth increases
    // optical travel while the distance field still falls smoothly to zero.
    func travel(for size: CGSize) -> CGFloat {
        let width = bevel(for: size)
        return (width + max(0, depth - max(100, width))) * refraction / 100
    }

    var spectralSpread: Double { dispersion * 0.001 }
    var lightExponent: Double {
        if splay <= 100 { return 1.65 - 1.05 * splay / 100 }
        return 0.6 * 100 / splay
    }
    var usesExtendedRange: Bool { [intensity, refraction, depth, dispersion, frost, splay].contains { $0 > 100 } }
    var frostSigma: CGFloat { frost * 0.43 }
}

enum NoiseMode: String, Codable, CaseIterable { case mono = "Mono", duo = "Duo", multi = "Multi" }

struct LayerEffect: Codable, Equatable, Identifiable {
    var numberVariables: [String: UUID]?
    var id = UUID()
    var kind: EffectKind
    var enabled = true
    var radius = 8.0
    var x = 0.0
    var y = 4.0
    var spread = 0.0
    var hex = "000000"
    var opacity = 0.3
    var scale = 3.0
    var tintOpacity: Double?
    var optics: GlassOptics?
    var noiseMode: NoiseMode?
    var noiseDensity: Double?
    var secondHex: String?
    var secondOpacity: Double?
    var scaleY: Double?
    var clipToShape: Bool?
    var shader: ShaderSettings?
    // Old files stored a single Lens slider and a blur radius.
    var resolvedGlass: GlassOptics {
        optics ?? GlassOptics(refraction: min(100, opacity * 200), frost: radius / 2)
    }
    var padding: CGFloat {
        switch kind {
        case .drop: max(abs(x), abs(y)) + 3 * radius + abs(spread) + 1
        // Keep existing export bounds and allow three standard deviations for the added radius.
        case .blur: 3 * min(radius, 100) + 1.5 * max(0, radius - 100) + 1
        case .texture: radius + 1
        case .shader: shader?.padding ?? 0
        default: 0
        }
    }
}

extension Layer {
    mutating func setInspectorEffects(_ list: [LayerEffect]) {
        if list.contains(where: { $0.kind == .glass }), effects?.contains(where: { $0.kind == .glass }) != true,
           supportsFillInspector {
            var paints = fillStack
            for i in paints.indices where paints[i].hidden != true { paints[i].opacity = 0.20 }
            if !paints.isEmpty { setFills(paints) }
        }
        effects = list.isEmpty ? nil : list
    }

    // Older files multiplied the composited paint stack by a separate Tint value.
    // Factor that weight into the editable paints, starting with the topmost one.
    mutating func migrateGlassTint() {
        guard let items = effects, items.contains(where: { $0.kind == .glass }) else { return }
        if let glass = items.last(where: { $0.kind == .glass && $0.enabled }),
           supportsFillInspector, kind != .text {
            var paints = fillStack
            let visible = paints.filter { $0.hidden != true }
            // A spatially varying top alpha or a blend mode cannot be factored
            // into constant per-paint weights. Retain its editable group opacity.
            if visible.dropFirst().contains(where: { $0.kind != .solid || ($0.blend ?? .normal) != .normal }) {
                if let i = items.lastIndex(where: { $0.kind == .glass && $0.enabled }) {
                    effects?[i].tintOpacity = glass.tintOpacity ?? 0.22
                }
                return
            }
            var remaining = 1.0, originalRemaining = glass.tintOpacity ?? 0.22
            for i in paints.indices.reversed() where paints[i].hidden != true {
                let old = paints[i].opacity ?? 1
                let weight = min(1, originalRemaining / max(0.000001, remaining))
                paints[i].opacity = old * weight
                let coverage = paints[i].kind == .solid ? old * (paints[i].stops.first?.alpha ?? 1) : old
                originalRemaining *= 1 - coverage
                remaining -= coverage * weight
            }
            if !paints.isEmpty { setFills(paints) }
        }
        for i in items.indices where items[i].kind == .glass { effects?[i].tintOpacity = nil }
    }
}

/// Per-editor cache; tied to a single immutable scene revision. Never shared with export.
final class CanvasEffectCache {
    final class Raster {
        let area: CGRect, density: CGFloat, image: CGImage
        init(_ area: CGRect, _ density: CGFloat, _ image: CGImage) {
            self.area = area; self.density = density; self.image = image
        }
        func draw(in cg: CGContext) {
            cg.saveGState()
            cg.translateBy(x:area.minX,y:area.minY+CGFloat(image.height)/density)
            cg.scaleBy(x:1/density,y:-1/density)
            cg.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
            cg.restoreGState()
        }
    }
    let rasters = NSCache<NSUUID,Raster>()
    var zooming = false
    init() { rasters.totalCostLimit = 32*1024*1024; rasters.countLimit = 64 }
}
enum EffectRenderer {
    private static let context = StudioImageRenderer.context
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func visualBounds(_ layer: Layer, children: [UUID?: [Layer]], exact: Bool = false, rotated: Bool = true) -> CGRect {
        var rect = layer.kind == .arrow ? layer.rect.union(layer.path().bounds) : layer.rect
        if layer.kind == .text { rect = rect.union(layer.textDrawingRect) }
        if exact, let strokes = layer.strokes {
            for s in strokes where s.visible && s.maxWidth > 0 { rect = rect.union(layer.strokeOutline(s).boundingBoxOfPath) }
        }
        if layer.kind == .frame && layer.clipsContent == false {
            for child in children[layer.id] ?? [] where child.visible {
                rect = rect.union(visualBounds(child, children: children, exact:exact).offsetBy(dx: layer.x, dy: layer.y))
            }
        }
        let pad = (layer.effects ?? []).filter(\.enabled).reduce(exact && layer.strokes != nil ? 0 : layer.strokeOutset) { $0 + $1.padding }
        let padded = rect.insetBy(dx: -pad, dy: -pad)
        return rotated && layer.hasTransform ? padded.applying(layer.turn) : padded
    }

    static func render(_ effects: [LayerEffect], rect: CGRect, shape: Layer, in cg: CGContext,
                       cache: CanvasEffectCache? = nil, backdrop: () -> Void, content: () -> Void) {
        let clip = cg.boundingBoxOfClipPath
        let margin = effects.map { $0.padding + $0.radius * 3 }.reduce(0,+)
        var innerPad: CGFloat = 0
        for effect in effects where effect.kind == .inner {
            let distance = max(abs(effect.x), abs(effect.y)) + abs(effect.spread)
            innerPad = max(innerPad, CGFloat(2 * effect.radius + distance + 1))
        }
        let samplePad = effects.filter { $0.kind.usesBackdrop }.reduce(CGFloat.zero) { pad, fx in
            if fx.kind == .glass {
                let g = fx.resolvedGlass
                return pad + g.travel(for: shape.rect.size) * (1 + g.spectralSpread) + 3 * g.frostSigma + 3
            }
            return pad + 3 * fx.radius + 2
        }
        let pad = max(innerPad, samplePad)
        let fullArea = rect.insetBy(dx:-pad,dy:-pad)
        let viewport = clip.insetBy(dx:-max(margin,samplePad),dy:-max(margin,samplePad))
        guard fullArea.intersects(viewport) else { return }
        // Lens and warp may sample a distant part of the layer even at a small size.
        let needsFullLayer = effects.contains { effect in
            guard let shader = effect.shader else { return false }
            return shader.mix > 0 && (shader.preset == .lens || shader.preset == .warp)
        }
        let area = (needsFullLayer ? fullArea : fullArea.intersection(viewport)).integral
        guard !area.isNull, !area.isEmpty else { return }
        // A broad layer blur has no sharp edges left. Sample it at a lower density
        // while keeping the Gaussian radius in document points.
        let maxBlurDensity = effects.count == 1 && effects[0].kind == .blur && effects[0].radius > 100
            ? 128 / effects[0].radius : CGFloat.greatestFiniteMagnitude
        let density = min(maxBlurDensity, max(0.05, hypot(cg.ctm.a, cg.ctm.b)), 4096 / max(area.width, area.height),
                          sqrt(8_000_000 / (area.width*area.height)))
        // A shadow needs the rasterized silhouette, but its foreground can stay resolution independent.
        let shadowOnly = shape.opacity == 1 && effects.allSatisfy { $0.kind == .drop }
        if let cache, let raster = cache.rasters.object(forKey:shape.id as NSUUID),
           raster.area.contains(area),
           raster.density == density || (cache.zooming && (0.8...1.25).contains(raster.density/density)) {
            raster.draw(in:cg)
            if shadowOnly { content() }
            return
        }
        let w = max(1, Int(ceil(area.width*density))), h = max(1, Int(ceil(area.height*density)))
        let extent = CGRect(x: 0, y: 0, width: w, height: h)
        func capture(_ draw: () -> Void) -> CIImage? {
            guard let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
            bitmap.translateBy(x: 0, y: CGFloat(h))
            bitmap.scaleBy(x: density, y: -density)
            bitmap.translateBy(x: -area.minX, y: -area.minY)
            draw()
            NSGraphicsContext.restoreGraphicsState()
            return bitmap.makeImage().map { CIImage(cgImage: $0) }
        }
        guard let original = capture(content) else { content(); return }
        var result = original
        func composite(_ image: CIImage, _ mode: String, _ background: CIImage) -> CIImage {
            image.applyingFilter(mode, parameters: [kCIInputBackgroundImageKey: background]).cropped(to: extent)
        }
        func tint(_ image: CIImage, _ color: NSColor) -> CIImage {
            composite(CIImage(color: CIColor(cgColor: color.cgColor)), "CISourceInCompositing", image)
        }
        if let effect = effects.reversed().first(where: { $0.kind.usesBackdrop }), let behind = capture(backdrop) {
            var mask = original
            if shape.kind == .text, effect.kind == .glass, let glyphs = capture({
                let bounds = shape.textDrawingRect
                bounds.clip()
                (shape.text as NSString).draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading],
                                              attributes: shape.textAttributes())
            }) {
                mask = glyphs
            } else if shape.hasClosedOutline, shape.kind != .text && shape.kind != .video && (shape.kind != .image || effect.kind == .glass),
                      let silhouette = capture({ NSColor.white.setFill(); shape.path().fill() }) {
                mask = silhouette
            }
            let sample: CIImage
            if effect.kind == .glass {
                let box = CGRect(x: (shape.x-area.minX)*density, y: CGFloat(h)-(shape.y+shape.height-area.minY)*density,
                                 width: shape.width*density, height: shape.height*density)
                sample = GlassLens.render(behind: behind, mask: mask, extent: extent, shape: shape,
                                          box: box, density: density, optics: effect.resolvedGlass)
            } else {
                sample = behind.clampedToExtent().applyingGaussianBlur(sigma: effect.radius*density/2).cropped(to: extent)
            }
            let filtered = composite(sample, "CISourceInCompositing", mask)
            func faded(_ image: CIImage) -> CIImage {
                image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: shape.opacity)])
            }
            if effect.kind == .glass {
                let paint = original.applyingFilter("CILinearToSRGBToneCurve")
                let lens = filtered.applyingFilter("CILinearToSRGBToneCurve")
                result = faded(paint.composited(over: lens).applyingFilter("CISRGBToneCurveToLinear"))
            } else {
                result = faded(original).composited(over: faded(filtered))
            }
        }
        func makeShadow(_ effect: LayerEffect, from source: CIImage) -> CIImage {
            var mask = source
            if effect.spread != 0 {
                mask = mask.applyingFilter(effect.spread > 0 ? "CIMorphologyMaximum" : "CIMorphologyMinimum",
                                           parameters: [kCIInputRadiusKey: abs(effect.spread)*density])
            }
            mask = mask.applyingGaussianBlur(sigma: effect.radius*density/2)
                .transformed(by: CGAffineTransform(translationX: effect.x*density, y: -effect.y*density))
            return tint(mask, NSColor(hex: effect.hex).withAlphaComponent(effect.opacity))
        }
        for effect in effects where effect.kind == .inner {
            let outside = composite(CIImage(color: .white), "CISourceOutCompositing", original)
            let shadow = makeShadow(effect, from: outside)
            result = composite(shadow, "CISourceInCompositing", original).composited(over: result)
        }

        // Keep shadows separate until an effect expands the silhouette. Grain alone
        // leaves a shadow clean; clipped texture changes the contour casting it.
        var drops = effects.filter { $0.kind == .drop }
        func mergeShadows(_ surface: CIImage) -> CIImage {
            guard !drops.isEmpty else { return surface }
            var under = CIImage.empty()
            for effect in drops { under = makeShadow(effect, from: surface).composited(over: under) }
            drops.removeAll()
            return (shadowOnly ? under : surface.composited(over: under)).cropped(to: extent)
        }
        let origin = CGPoint(x: (shape.x-area.minX)*density, y: CGFloat(h)-(shape.y-area.minY)*density)
        for effect in effects {
            switch effect.kind {
            case .blur:
                result = mergeShadows(result).applyingGaussianBlur(sigma: effect.radius*density/2)
            case .grain:
                result = SurfacePattern.grain(result, effect, extent, origin, density)
            case .texture:
                if effect.clipToShape != true { result = mergeShadows(result) }
                result = SurfacePattern.distress(result, effect, extent, origin, density)
            case .shader:
                if let settings = effect.shader {
                    let box = CGRect(x:origin.x,y:origin.y-shape.height*density,width:shape.width*density,height:shape.height*density)
                    result = ShaderRenderer.render(settings,on:mergeShadows(result),extent:extent,layer:box,density:density)
                }
            default: continue
            }
            result = result.cropped(to: extent)
        }
        result = mergeShadows(result)
        guard let image = (result.extent == extent ? result.cgImage : nil) ?? context.createCGImage(result, from: extent) else { content(); return }
        let raster = CanvasEffectCache.Raster(area,density,image)
        if let cache { cache.rasters.setObject(raster,forKey:shape.id as NSUUID,cost:image.bytesPerRow*image.height) }
        raster.draw(in:cg)
        if shadowOnly { content() }
    }
}

// Pattern coordinates are local to the layer, independent of the raster capture,
// viewport and export origin. All color operations preserve premultiplied alpha.
private enum SurfacePattern {
    private static let hash = """
        float randAt(vec2 p) {
            vec3 q = fract(vec3(p.x, p.y, p.x) * vec3(0.1031, 0.1030, 0.0973));
            q += dot(q, q.yzx + 33.33);
            return fract((q.x + q.y) * q.z);
        }
        """
    private static let noise = CIColorKernel(source: hash + """
        kernel vec4 grain(__sample base, vec4 grid, vec2 seed, vec4 options, __color first, __color second) {
            vec2 cell = floor((destCoord() - grid.xy) / grid.zw) + seed;
            float intensity = randAt(cell + vec2(5.0, 61.0));
            float coverage = step(randAt(cell), options.y);
            vec4 ink = first;
            if (options.x == 1.0 && randAt(cell + vec2(43.0, 3.0)) > 0.5) { ink = second; }
            if (options.x == 2.0) {
                ink = vec4(randAt(cell+17.0), randAt(cell+31.0), randAt(cell+47.0), 1.0);
            } else if (options.x == 3.0) {
                ink = vec4(vec3(intensity), 1.0);
            }
            float opacity = (options.x == 1.0 && randAt(cell + vec2(43.0, 3.0)) > 0.5) ? options.w : options.z;
            return vec4(mix(base.rgb, ink.rgb * base.a, opacity * intensity * coverage), base.a);
        }
        """)
    private static let warp = CIWarpKernel(source: hash + """
        kernel vec2 distress(vec4 grid, vec2 seed, float radius) {
            vec2 p = (destCoord() - grid.xy) / grid.zw;
            vec2 cell = floor(p) + seed;
            vec2 t = smoothstep(vec2(0.0), vec2(1.0), fract(p));
            vec2 a = vec2(randAt(cell), randAt(cell+37.0));
            cell.x += 1.0;
            vec2 b = vec2(randAt(cell), randAt(cell+37.0));
            cell.y += 1.0;
            vec2 d = vec2(randAt(cell), randAt(cell+37.0));
            cell.x -= 1.0;
            vec2 c = vec2(randAt(cell), randAt(cell+37.0));
            return destCoord() + radius * (2.0 * mix(mix(a,b,t.x), mix(c,d,t.x), t.y) - 1.0);
        }
        """)
    private static let clip = CIColorKernel(source: """
        kernel vec4 clipDistressed(__sample warped, __sample before) {
            return warped * (min(warped.a, before.a) / max(0.000001, warped.a));
        }
        """)
    private static func grid(_ e: LayerEffect, _ origin: CGPoint, _ density: CGFloat) -> CIVector {
        CIVector(x: origin.x, y: origin.y, z: e.scale*density, w: (e.scaleY ?? e.scale)*density)
    }
    private static func seed(_ id: UUID) -> CIVector {
        let bytes = id.uuid
        return CIVector(x: CGFloat(Int(bytes.0)*8+Int(bytes.1)), y: CGFloat(Int(bytes.2)*8+Int(bytes.3)))
    }
    static func grain(_ surface: CIImage, _ e: LayerEffect, _ extent: CGRect, _ origin: CGPoint, _ density: CGFloat) -> CIImage {
        guard e.noiseDensity != 0 else { return surface }
        let mode: CGFloat
        switch e.noiseMode { case .mono: mode = 0; case .duo: mode = 1; case .multi: mode = 2; case nil: mode = 3 }
        let options = CIVector(x: mode, y: e.noiseDensity ?? 1, z: e.opacity, w: e.secondOpacity ?? e.opacity)
        return noise?.apply(extent: extent, arguments: [surface, grid(e, origin, density), seed(e.id), options,
            CIColor(cgColor: NSColor(hex: e.hex).cgColor), CIColor(cgColor: NSColor(hex: e.secondHex ?? "FFFFFF").cgColor)]) ?? surface
    }
    static func distress(_ surface: CIImage, _ e: LayerEffect, _ extent: CGRect, _ origin: CGPoint, _ density: CGFloat) -> CIImage {
        let radius = e.radius*density
        guard radius > 0, let warped = warp?.apply(extent: extent, roiCallback: { _, r in
            r.insetBy(dx: -ceil(radius)-1, dy: -ceil(radius)-1)
        }, image: surface, arguments: [grid(e, origin, density), seed(e.id), radius]) else { return surface }
        return e.clipToShape == true ? (clip?.apply(extent: extent, arguments: [warped, surface]) ?? surface) : warped
    }
}

// The distance field is in raster pixels, so the lens follows the actual silhouette
// (including straight sides and vector contours) at any zoom or export scale.
private enum GlassLens {
    private static let shader = """
        vec2 p = DEST;
        float d;
        vec2 inward;
        if (geometry.z >= 0.0) {
            // Rounded-rectangle signed distance and its analytical inward normal.
            vec2 local = p - box.xy;
            vec2 q = abs(local) - box.zw + vec2(geometry.z);
            vec2 corner = max(q, vec2(0.0));
            d = geometry.z - length(corner) - min(max(q.x, q.y), 0.0);
            vec2 normal = length(corner) > 0.0001 ? corner / max(length(corner), 0.0001)
                : (q.x > q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
            inward = -sign(local) * normal;
        } else {
            d = DIST(p) * bevel;
            vec2 g = vec2(DIST(p+vec2(1.0,0.0))-DIST(p-vec2(1.0,0.0)),
                          DIST(p+vec2(0.0,1.0))-DIST(p-vec2(0.0,1.0)));
            inward = g / max(0.00001, length(g));
        }
        // Reference ramps show a displacement of one depth at full refraction,
        // followed by a steep falloff and an undisturbed interior.
        float u = clamp(1.0 - max(d - 1.5*geometry.x, 0.0) / bevel, 0.0, 1.0);
        vec2 bend = inward * optics.x * pow(u, 3.5) * smoothstep(0.0, geometry.x, d);
        vec4 center = SCENE(p + bend);
        vec4 red = SCENE(p + bend * (1.0 + optics.y));
        vec4 blue = SCENE(p + bend * (1.0 - optics.y));
        float a = center.a;
        vec3 rgb = vec3(red.r / max(red.a, 0.0001), center.g / max(center.a, 0.0001),
                        blue.b / max(blue.a, 0.0001)) * a;
        float facing = dot(-inward, light.xy);
        float directional = pow(abs(facing), optics.w);
        float rim = clamp((0.5*geometry.x + 0.5 - d), 0.0, 1.0);
        float reflection = facing >= 0.0 ? 1.1*rim : 0.72*rim + 0.055*u*u;
        float shine = clamp(light.z * directional * reflection, 0.0, 1.0);
        return vec4(rgb * (1.0-shine) + vec3(shine), a + (1.0-a)*shine);
        """
    private static let kernel: CIKernel? = {
        let metal = """
            #include <metal_stdlib>
            #include <CoreImage/CoreImage.h>
            using namespace metal;
            #define DEST dest.coord()
            #define SCENE(P) scene.sample(scene.transform(P))
            #define DIST(P) dist.sample(dist.transform(P)).r
            typedef float2 vec2;
            typedef float3 vec3;
            typedef float4 vec4;
            extern "C" [[stitchable]] float4 liquidLens(coreimage::sampler scene, coreimage::sampler dist,
                float bevel, float4 optics, float4 light, float4 box, float4 geometry, coreimage::destination dest) {
            \(shader)
            }
            """
        if let device = MTLCreateSystemDefaultDevice(), device.supportsDynamicLibraries,
           let compiled = try? CIKernel.kernels(withMetalString: metal).first { return compiled }
        // Intel GPUs without Metal dynamic libraries use the same Core Image kernel math.
        let legacy = """
            #define DEST destCoord()
            #define SCENE(P) sample(scene, samplerTransform(scene, P))
            #define DIST(P) sample(dist, samplerTransform(dist, P)).r
            kernel vec4 liquidLens(sampler scene, sampler dist, float bevel, vec4 optics, vec4 light, vec4 box, vec4 geometry) {
            \(shader)
            }
            """
        return CIKernel(source: legacy)
    }()

    static func render(behind: CIImage, mask: CIImage, extent: CGRect, shape: Layer, box: CGRect,
                       density: CGFloat, optics: GlassOptics) -> CIImage {
        let bevel = max(0.01, optics.bevel(for:shape.rect.size)*density)
        let radius: CGFloat
        switch shape.kind {
        case .rectangle, .frame, .image: radius = shape.resolvedCorners.uniform.map { min($0*density, min(box.width,box.height)/2) } ?? -1
        case .ellipse where abs(box.width-box.height) < 0.001: radius = box.width/2
        default: radius = -1
        }
        let dist: CIImage
        if radius >= 0 {
            dist = mask
        } else {
            let exterior = CIImage(color:.black).applyingFilter("CISourceInCompositing", parameters:[kCIInputBackgroundImageKey:mask])
                .composited(over:CIImage(color:.white)).cropped(to:extent)
            dist = exterior.applyingFilter("CIDistanceGradientFromRedMask", parameters:["inputMaximumDistance":bevel])
                .applyingGaussianBlur(sigma: min(bevel*0.1, max(0.8, density*0.8)))
        }
        // These operations are calibrated in display sRGB. Core Image's working
        // space is linear, so bracket the optical passes with transfer functions.
        let backdrop = behind.clampedToExtent().applyingFilter("CILinearToSRGBToneCurve")
        let frost = optics.frostSigma*density
        let scene = frost > 0 ? backdrop.applyingGaussianBlur(sigma:frost) : backdrop
        let travel = optics.travel(for: shape.rect.size) * density
        let params = CIVector(x:travel, y:optics.spectralSpread, z:0, w:optics.lightExponent)
        let geometry = CIVector(x:density, y:0, z:radius, w:0)
        let bounds = CIVector(x:box.midX, y:box.midY, z:box.width/2, w:box.height/2)
        let radians = optics.angle * .pi/180
        let light = CIVector(x:sin(radians),y:cos(radians),z:optics.intensity/100,w:0)
        return kernel?.apply(extent:extent, roiCallback:{ index, tile in
            let inset = index == 0 ? ceil(travel * (1 + optics.spectralSpread))+2 : 2
            return tile.insetBy(dx:-inset,dy:-inset)
        }, arguments:[scene, dist, bevel, params, light, bounds, geometry])?
            .applyingFilter("CISRGBToneCurveToLinear") ?? behind.cropped(to:extent)
    }
}
