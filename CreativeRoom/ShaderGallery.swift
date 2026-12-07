import SwiftUI
import CoreImage

// Each tile actually runs its preset. The standard swatch includes highlights,
// shadow, fine detail and alpha gaps so shape and photographic effects both read.
enum ShaderSwatches {
    static let bounds = CGRect(x:0,y:0,width:136,height:100)
    static let sample: CIImage = {
        let space = CGColorSpace(name:CGColorSpace.sRGB)!
        let ctx = CGContext(data:nil,width:136,height:100,bitsPerComponent:8,bytesPerRow:0,space:space,
                            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        func color(_ r: CGFloat,_ g: CGFloat,_ b: CGFloat) -> CGColor {
            CGColor(srgbRed:r,green:g,blue:b,alpha:1)
        }
        let palette = [color(0.12,0.11,0.32),color(0.36,0.35,0.82),color(0.94,0.43,0.40),color(1,0.89,0.62)]
        let gradient = CGGradient(colorsSpace:space,colors:palette as CFArray,locations:[0,0.38,0.70,1])!
        ctx.saveGState()
        ctx.addEllipse(in:CGRect(x:12,y:7,width:104,height:86)); ctx.clip()
        ctx.drawLinearGradient(gradient,start:CGPoint(x:15,y:85),end:CGPoint(x:111,y:16),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        for i in 0..<6 {
            ctx.setStrokeColor(color(1,0.88,0.64)); ctx.setLineWidth(1.4)
            ctx.strokeEllipse(in:CGRect(x:46+i*6,y:18-i*3,width:87,height:42+i*3))
        }
        ctx.restoreGState()
        ctx.setFillColor(color(0.45,0.86,0.87)); ctx.fillEllipse(in:CGRect(x:111,y:61,width:13,height:13))
        return CIImage(cgImage:ctx.makeImage()!)
    }()
    private static let context = StudioImageRenderer.context
    private static let cache = NSCache<NSString,CGImage>()
    static func image(_ preset: ShaderPreset) -> CGImage? {
        let key = preset.rawValue as NSString
        if let value = cache.object(forKey:key) { return value }
        let s = ShaderSettings(preset)
        let result = ShaderRenderer.render(s,on:sample,extent:bounds,layer:bounds,density:1)
        guard let image = context.createCGImage(result,from:bounds) else { return nil }
        cache.setObject(image,forKey:key)
        return image
    }
}

struct ShaderGallery: View {
    let choose: (ShaderPreset) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Shader effects").font(.headline)
                Spacer()
                Button { dismiss() } label: { Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel("Close")
            }
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Search effects",text:$query).textFieldStyle(.plain)
            }.padding(7).background(.primary.opacity(0.07),in:RoundedRectangle(cornerRadius:6))
            let presets = ShaderPreset.allCases.filter { query.isEmpty || $0.rawValue.localizedCaseInsensitiveContains(query) }
            ScrollView {
                if presets.isEmpty { Text("No matching effects").foregroundStyle(.secondary).padding(.vertical,24) }
                LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:10) {
                    ForEach(presets,id: \.self) { preset in
                        Button { choose(preset) } label: {
                            VStack(alignment:.leading,spacing:4) {
                                ShaderTile(preset:preset)
                                Text(preset.rawValue).font(.callout).lineLimit(1)
                            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("Add "+preset.rawValue)
                    }
                }
            }
        }.padding(12).frame(width:280,height:410)
    }
}

private struct ShaderTile: View {
    let preset: ShaderPreset
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            Color(red:0.11,green:0.12,blue:0.16)
            if let image { Image(decorative:image,scale:1).resizable().scaledToFit() }
        }.frame(height:77).clipShape(RoundedRectangle(cornerRadius:6))
            .task(id:preset) {
                let value = await Task.detached(priority:.utility) { ShaderSwatches.image(preset) }.value
                if !Task.isCancelled { image = value }
            }
    }
}

struct ShaderControls: View {
    let settings: ShaderSettings
    let apply: (ShaderSettings) -> Void
    private func bind<T>(_ key: WritableKeyPath<ShaderSettings,T>) -> Binding<T> {
        Binding(get:{ settings[keyPath:key] },set:{ value in var s = settings; s[keyPath:key] = value; apply(s) })
    }
    private func slider(_ name: String, _ key: WritableKeyPath<ShaderSettings,Double>, _ range: ClosedRange<Double>, percent: Bool = false, step: Double? = nil) -> some View {
        HStack {
            Text(name).frame(width:83,alignment:.leading)
            InspectorSlider(value:bind(key),in:range,step:step ?? (percent ? 0.01 : 1)).accessibilityLabel(name)
            Text(percent ? settings[keyPath:key].formatted(.percent.precision(.fractionLength(0))) : settings[keyPath:key].formatted(.number.precision(.fractionLength(0...(step == nil ? 0 : 1)))))
                .monospacedDigit().frame(width:36,alignment:.trailing)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(settings.preset.rawValue).font(.headline)
                Spacer()
                Button { apply(ShaderSettings(settings.preset)) } label: { Image(systemName:"arrow.counterclockwise") }
                    .buttonStyle(.plain).help("Restore default settings")
            }
            if !settings.preset.modes.isEmpty {
                Picker("Style",selection:bind(\.mode)) {
                    ForEach(settings.preset.modes.indices,id:\.self) { i in Text(settings.preset.modes[i]).tag(i) }
                }
            }
            slider("Intensity",\.mix,0...1,percent:true)
            if let label = settings.preset.sizeLabel { slider(label,\.size,1...80) }
            if let label = settings.preset.detailLabel { slider(label,\.detail,0...1,percent:true) }
            if settings.preset == .adjust {
                slider("Exposure",\.exposure,-3...3,step:0.1)
                slider("Saturation",\.saturation,0...3,percent:true)
            }
            if settings.usesAngle { slider("Angle °",\.angle,-180...180) }
            if settings.preset.centerControl {
                slider("Center X",\.centerX,0...1,percent:true)
                slider("Center Y",\.centerY,0...1,percent:true)
            }
            ForEach(settings.preset.colorLabels.indices,id:\.self) { i in
                let key: WritableKeyPath<ShaderSettings,String> = [\.first,\.second,\.third][i]
                PaintInspector(label:settings.preset.colorLabels[i],paint:LayerPaint(settings[keyPath:key]),solidOnly:true) { paint in
                    if let hex = paint.stops.first?.hex { bind(key).wrappedValue = hex }
                }
            }
        }.padding(14).frame(width:286)
    }
}
