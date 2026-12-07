import AppKit
import CoreImage

enum ShaderPreset: String, CaseIterable, Codable {
    case refraction = "Pattern refraction", halftone = "Halftone", metal = "Chromatic metal", lens = "Lens distortion"
    case bloom = "Bloom", bokeh = "Bokeh blur", channels = "Channel mixer", adjust = "Color adjustment"
    case edges = "Colored edges", dither = "Dither", filters = "Filter presets", goo = "Gooey merge"
    case gradient = "Gradient map", hatch = "Hatching", outlines = "Outlines", stretch = "Pixel stretch"
    case pixelate = "Pixelate", slice = "Slice shift", warp = "Warp"

    var modes: [String] {
        switch self {
        case .refraction: ["Waves", "Lenticular", "Zigzag", "Circular", "Curved square", "Flat square"]
        case .halftone: ["CMYK", "Black and white", "Inverted", "RGB"]
        case .filters: ["Noir", "Sepia", "Chrome", "Fade", "Instant", "Process", "Tonal", "Transfer"]
        case .dither: ["Bayer", "Scatter", "Threshold"]
        case .hatch: ["Waves", "Zigzag", "Circles"]
        case .warp: ["Ripple", "Twist", "Bulge", "Pinch", "Flag", "Sine wave", "Squeeze", "Swirl"]
        default: []
        }
    }
    var sizeLabel: String? {
        switch self {
        case .filters, .gradient, .adjust, .channels: nil
        case .bloom, .bokeh, .goo: "Radius"
        case .outlines: "Spacing"
        case .edges: "Line width"
        default: "Size"
        }
    }
    var angleControl: Bool { [.refraction, .halftone, .metal, .hatch, .stretch, .slice, .warp].contains(self) }
    var centerControl: Bool { [.lens, .stretch, .warp].contains(self) }
    var colorLabels: [String] {
        switch self {
        case .channels: ["Red channel", "Green channel", "Blue channel"]
        case .gradient, .hatch: ["Shadows", "Highlights"]
        case .edges, .outlines: ["Ink"]
        default: []
        }
    }
    var detailLabel: String? {
        switch self {
        case .adjust: "Contrast"
        case .goo: "Threshold"
        case .dither: "Levels"
        case .lens: "RGB split"
        case .warp, .refraction, .slice, .stretch: "Displacement"
        case .hatch: "Density"
        case .metal: "RGB split"
        case .edges: "Sensitivity"
        case .outlines: "Line thickness"
        default: nil
        }
    }
}

struct ShaderSettings: Codable, Equatable {
    var parameters: [String:ShaderValue]?
    var preset: ShaderPreset
    var mix = 1.0, size = 10.0, angle = 20.0, detail = 0.55, centerX = 0.5, centerY = 0.5
    var exposure = 0.0, saturation = 1.25
    var mode = 0
    var first = "261740", second = "FFB56B", third = "5299FF"
    init(_ preset: ShaderPreset) {
        self.preset = preset
        switch preset {
        case .channels: first = "FE655A"; second = "64CFBA"; third = "7152E9"
        case .outlines: first = "FC7968"
        case .dither: size = 2
        case .edges: first = "FC7968"; size = 2
        case .goo: size = 6
        default: break
        }
    }
    var valid: Bool {
        (parameters?.values.allSatisfy(\.isFinite) ?? true) && [mix, detail, centerX, centerY].allSatisfy { (0...1).contains($0) } && (1...80).contains(size) &&
        (-180...180).contains(angle) && (-3...3).contains(exposure) && (0...3).contains(saturation) && (0..<max(1,preset.modes.count)).contains(mode) &&
        [first,second,third].allSatisfy { $0.utf8.count == 6 && $0.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) } }
    }
    var usesAngle: Bool {
        if preset == .warp { return (4...6).contains(mode) }
        if preset == .hatch && mode == 2 { return false }
        return preset.angleControl
    }

    var padding: CGFloat {
        guard mix > 0 else { return 0 }
        switch preset {
        case .bokeh, .bloom, .outlines, .goo: return ceil(size * 3) + 2
        case .pixelate: return ceil(size)
        case .slice, .warp, .refraction, .stretch: return ceil(size * 2) + 2
        default: return 0
        }
    }
}

enum ShaderRenderer {
    private static let blend = CIColorKernel(source: """
        kernel vec4 blendShader(__sample a, __sample b, float t) { return mix(a,b,t); }
        """)
    // Coordinates are relative to the layer; Core Image may tile or crop the input
    // differently as the viewport moves. Sampling always uses the sampler transform.
    private static let common = """
        vec4 tap(sampler s, vec2 p) { return sample(s, samplerTransform(s,p)); }
        float light(vec3 rgb) { return dot(rgb, vec3(0.2126,0.7152,0.0722)); }
        float hashCell(vec2 n) { return fract(sin(dot(n, vec2(12.9898,78.233))) * 4375.5453); }
        kernel vec4 stylize(sampler src, vec4 box, vec4 args, vec2 center, __color lo, __color hi, __color third) {
            vec2 p = destCoord();
            float sz = args.x, angle = args.y, t = args.z, mode = args.w;
            vec2 dir = vec2(cos(angle), sin(angle)), normal = vec2(-dir.y,dir.x);
            vec2 local = p-box.xy;
            vec2 uv = vec2(dot(local,dir),dot(local,normal))/sz;
            vec2 delta = p-center;
            vec4 base = tap(src,p);
            vec3 rgb = unpremultiply(base).rgb;
            float lum = light(rgb);
        """
    private static func body(_ preset: ShaderPreset) -> String? {
        switch preset {
        case .refraction: return """
            float wave = sin(uv.y*1.5);
            float shift = sin(uv.x*3.14 + wave);
            if (mode == 1.0) { shift = sin(uv.x*3.14); }
            if (mode == 2.0) { shift = 4.0*abs(fract(uv.x*0.5 + abs(fract(uv.y)-0.5))-0.5)-1.0; }
            vec2 bend = dir*shift;
            if (mode == 3.0) { bend = dir*sin(uv.x*6.283) + normal*sin(uv.y*6.283); }
            vec2 tile = fract(uv)-0.5;
            if (mode == 4.0) { bend = dir*sin(tile.x*3.14)*abs(tile.x) + normal*sin(tile.y*3.14)*abs(tile.y); }
            if (mode == 5.0) { bend = dir*tile.x + normal*tile.y; }
            return tap(src,p+bend*sz*t*1.8);
            """
        case .metal: return """
            vec2 unit = local/max(box.zw,vec2(1.0));
            float edge = tap(src,p+dir*sz*0.4).a - tap(src,p-dir*sz*0.4).a;
            float phase = dot(unit,dir)*9.0 + sin(uv.y*0.32)*1.8 + sin(uv.x*0.26)*0.65 + edge*1.4 + lum;
            vec3 bands = 0.5 + 0.5 * sin(phase + vec3(-t,0.0,t)*1.8);
            vec3 metal = (0.05 + 0.88*smoothstep(0.14,0.81,bands)) * (0.7+0.3*lum);
            metal += vec3(0.25)*exp(-10.0*abs(sin(phase)));
            return vec4(metal*base.a,base.a);
            """
        case .lens: return """
            float radius = max(1.0,0.5*length(box.zw));
            vec2 n = delta/radius;
            float r2 = dot(n,n);
            vec2 q = center + delta * (1.0-0.65*(sz/(sz+radius*0.10))*max(0.0,1.0-r2));
            vec2 split = n * sz * t * 0.45;
            vec4 m = tap(src,q);
            vec3 color = vec3(unpremultiply(tap(src,q+split)).r, unpremultiply(m).g, unpremultiply(tap(src,q-split)).b);
            return vec4(color*m.a,m.a);
            """
        case .channels: return "return vec4(clamp(rgb.r*lo.rgb + rgb.g*hi.rgb + rgb.b*third.rgb,0.0,1.0)*base.a,base.a);"
        case .gradient: return "return vec4(mix(lo.rgb,hi.rgb,sqrt(clamp(lum,0.0,1.0)))*base.a,base.a);"
        case .edges: return """
            vec4 dx = tap(src,p+vec2(sz,0.0))-tap(src,p-vec2(sz,0.0));
            vec4 dy = tap(src,p+vec2(0.0,sz))-tap(src,p-vec2(0.0,sz));
            float edge = smoothstep(0.015,1.05-t*0.97,length(dx)+length(dy));
            vec3 ink = mix(lo.rgb,lo.gbr,0.5+0.5*sin(atan(dy.r,dx.r)*2.0));
            return vec4(mix(rgb*0.10,ink,edge)*base.a,base.a);
            """
        case .dither: return """
            vec2 cell = floor(local/sz);
            vec2 b = mod(cell,2.0), a = mod(floor(cell/2.0),2.0);
            float rank = 4.0*(2.0*mod(b.x+b.y,2.0)+b.y) + 2.0*mod(a.x+a.y,2.0)+a.y;
            float bias = (rank+0.5)/16.0;
            if (mode == 1.0) { bias = hashCell(cell); }
            if (mode == 2.0) {
                bias = 0.5;
                rgb = unpremultiply(tap(src, box.xy + (cell+0.5)*sz)).rgb;
            }
            float levels = 1.0+floor(t*6.0);
            vec3 stepped = floor(sqrt(clamp(rgb,0.0,1.0))*levels+bias)/levels;
            return vec4(stepped*stepped*base.a,base.a);
            """
        case .hatch: return """
            float v = uv.y + 0.35*sin(uv.x*2.0);
            if (mode == 1.0) { v = uv.y + abs(fract(uv.x)-0.5); }
            if (mode == 2.0) { v = length(p-(box.xy+0.5*box.zw))/sz; }
            float line = abs(fract(v)-0.5)*2.0;
            float cut = clamp((1.0-sqrt(lum))*(0.6+t),0.05,0.95);
            return vec4(mix(lo.rgb,hi.rgb,smoothstep(cut-0.04,cut+0.04,line))*base.a,base.a);
            """
        case .stretch: return """
            float across = abs(dot(delta,normal));
            float band = 1.0-smoothstep(sz*0.3,sz*2.2,across);
            float along = dot(delta,dir);
            return tap(src,p-dir*clamp(along,0.0,sz*2.0*t)*band);
            """
        case .slice: return """
            float band = floor(uv.y);
            return tap(src,p-dir*(hashCell(vec2(band,2.0))*2.0-1.0)*sz*t*2.0);
            """
        case .warp: return """
            float r = length(delta), span = max(1.0,length(box.zw)*0.5);
            float falloff = max(0.0,1.0-r/span);
            vec2 offset = delta/max(1.0,r) * sin(r/sz*2.0)*sz*t;
            if (mode == 1.0) { float a = falloff*falloff*t*3.0*(0.65+sz/(span+sz)); return tap(src,center+vec2(delta.x*cos(a)-delta.y*sin(a),delta.x*sin(a)+delta.y*cos(a))); }
            if (mode == 2.0 || mode == 3.0) { offset = delta*falloff*t*(0.65+sz/(span+sz))*(mode == 2.0 ? -0.9 : 0.9); }
            vec2 phase = vec2(dot(delta,dir),dot(delta,normal))/sz;
            if (mode == 4.0) { offset = normal*sin(phase.x)*sz*t; }
            if (mode == 5.0) { offset = sz*t*(dir*sin(phase.y)+normal*sin(phase.x)); }
            if (mode == 6.0) { offset = normal*dot(delta,normal)*0.65*t*cos(r/sz)*falloff; }
            if (mode == 7.0) { float a = t*falloff*5.0*sin(r/(2.0*sz)); return tap(src,center+vec2(delta.x*cos(a)-delta.y*sin(a),delta.x*sin(a)+delta.y*cos(a))); }
            return tap(src,p+offset);
            """
        default: return nil
        }
    }
    private static let kernels: [ShaderPreset: CIKernel] = Dictionary(uniqueKeysWithValues: ShaderPreset.allCases.compactMap { p in
        guard let code = body(p), let kernel = CIKernel(source: common + "\n" + code + "\n}") else { return nil }
        return (p,kernel)
    })
    private static let rgbDots = CIColorKernel(source: """
        kernel vec4 rgbDots(__sample base, vec2 center, float size, float angle) {
            vec2 p = (destCoord()-center)/size;
            vec3 c = unpremultiply(base).rgb;
            vec2 r = vec2(dot(p,vec2(cos(angle),sin(angle))),dot(p,vec2(-sin(angle),cos(angle))));
            vec2 g = vec2(dot(r,vec2(0.866,0.5)),dot(r,vec2(-0.5,0.866)));
            vec2 b = vec2(dot(r,vec2(0.866,-0.5)),dot(r,vec2(0.5,0.866)));
            vec3 dist = vec3(length(fract(r)-0.5),length(fract(g)-0.5),length(fract(b)-0.5));
            vec3 dots = 1.0-smoothstep(vec3(-0.025),vec3(0.025),dist-0.68*sqrt(clamp(c,0.0,1.0)));
            return vec4(dots*base.a,base.a);
        }
        """)
    private static let alphaLimit = CIColorKernel(source: """
        kernel vec4 maskAlpha(__sample value,__sample source) {
            return vec4(unpremultiply(value).rgb*source.a,source.a);
        }
        """)
    private static let goo = CIColorKernel(source: """
        kernel vec4 goo(__sample blurred, float t) {
            float edge = 0.16+0.30*t;
            return vec4(unpremultiply(blurred).rgb,1.0)*smoothstep(edge-0.025,edge+0.025,blurred.a);
        }
        """)
    private static let rings = CIColorKernel(source: """
        kernel vec4 rings(__sample base,__sample a,__sample b,__sample c,__sample d,__color ink) {
            float line = clamp((a.a-b.a)+(c.a-d.a),0.0,1.0);
            return base + ink*line*(1.0-base.a);
        }
        """)

    static func render(_ s: ShaderSettings, on input: CIImage, extent: CGRect, layer: CGRect, density: CGFloat) -> CIImage {
        guard s.mix > 0 else { return input }
        let sz = s.size*density, angle = s.angle * .pi/180, ink = CIColor(cgColor:NSColor(hex:s.first).cgColor)
        let center = CIVector(x: layer.minX+layer.width*s.centerX,y:layer.maxY-layer.height*s.centerY)
        let output: CIImage
        switch s.preset {
        case .bloom:
            output = input.applyingFilter("CIBloom", parameters:[kCIInputRadiusKey:sz,kCIInputIntensityKey:1.25])
        case .bokeh:
            output = input.applyingFilter("CIBokehBlur",parameters:[kCIInputRadiusKey:sz,"inputRingAmount":0.70,"inputRingSize":0.35])
        case .adjust:
            output = input.applyingFilter("CIExposureAdjust",parameters:[kCIInputEVKey:s.exposure]).applyingFilter("CIColorControls",parameters:[kCIInputContrastKey:0.6+s.detail*1.6,kCIInputSaturationKey:s.saturation])
        case .filters:
            let keys = ["CIPhotoEffectNoir","CISepiaTone","CIPhotoEffectChrome","CIPhotoEffectFade","CIPhotoEffectInstant","CIPhotoEffectProcess","CIPhotoEffectTonal","CIPhotoEffectTransfer"]
            let filtered = input.applyingFilter(keys[s.mode],parameters:s.mode == 1 ? [kCIInputIntensityKey:1.0] : [:])
            output = alphaLimit?.apply(extent:extent,arguments:[filtered,input]) ?? input
        case .goo:
            output = goo?.apply(extent:extent,arguments:[input.applyingGaussianBlur(sigma:sz*0.7),s.detail]) ?? input
        case .halftone:
            if s.mode == 3 {
                output = rgbDots?.apply(extent:extent,arguments:[input,center,sz,angle]) ?? input
                break
            }
            let mono = s.mode != 0
            var params: [String:Any] = [kCIInputWidthKey:sz,kCIInputCenterKey:center,kCIInputAngleKey:angle,kCIInputSharpnessKey:0.84]
            if !mono { params["inputGCR"] = 1.0 }
            var filter = input.applyingFilter(mono ? "CIDotScreen" : "CICMYKHalftone",parameters:params)
            if s.mode == 2 { filter = filter.applyingFilter("CIColorInvert") }
            output = alphaLimit?.apply(extent:extent,arguments:[filter,input]) ?? input
        case .pixelate:
            output = input.applyingFilter("CIPixellate",parameters:[kCIInputScaleKey:max(1,sz),kCIInputCenterKey:center])
        case .outlines:
            func grow(_ r: CGFloat) -> CIImage { input.applyingFilter("CIMorphologyMaximum",parameters:[kCIInputRadiusKey:r]) }
            let width = sz*(0.18+0.68*s.detail)
            output = rings?.apply(extent:extent,arguments:[input,grow(sz),grow(sz-width),grow(sz*2),grow(sz*2-width),ink]) ?? input
        default:
            let box = CIVector(x:layer.minX,y:layer.minY,z:layer.width,w:layer.height)
            let args = CIVector(x:sz,y:angle,z:s.detail,w:CGFloat(s.mode))
            let reach = s.preset == .warp || s.preset == .lens ? hypot(layer.width,layer.height)+sz : sz*3+2
            output = kernels[s.preset]?.apply(extent:extent,roiCallback:{ _,r in r.insetBy(dx:-reach,dy:-reach) },
                arguments:[input,box,args,center,ink,CIColor(cgColor:NSColor(hex:s.second).cgColor),CIColor(cgColor:NSColor(hex:s.third).cgColor)]) ?? input
        }
        let result = output.cropped(to:extent)
        return s.mix == 1 ? result : blend?.apply(extent:extent,arguments:[input,result,s.mix]) ?? result
    }
}
