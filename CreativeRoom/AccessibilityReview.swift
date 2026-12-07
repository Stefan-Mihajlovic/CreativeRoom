import SwiftUI
import CoreImage

struct AccessibilityAudit {
    struct Finding: Identifiable {
        let id: UUID
        let name: String
        let notes: [String]
        let lowContrast: Bool
    }
    var scanned = 0
    var findings: [Finding] = []

    static func contrast(_ first: String, _ second: String) -> Double {
        func luminance(_ hex: String) -> Double {
            let rgb = Int(hex,radix:16) ?? 0
            func channel(_ shift: Int) -> Double {
                let c = Double((rgb >> shift) & 255)/255
                return c <= 0.04045 ? c/12.92 : pow((c+0.055)/1.055,2.4)
            }
            return 0.2126*channel(16) + 0.7152*channel(8) + 0.0722*channel(0)
        }
        let a = luminance(first), b = luminance(second)
        return (max(a,b)+0.05)/(min(a,b)+0.05)
    }

    private static func flatColor(_ layer: Layer) -> String? {
        guard layer.opacity == 1, layer.effects?.contains(where:\.enabled) != true,
              layer.noFill != true, layer.extraFills?.contains(where:{ $0.hidden != true }) != true else { return nil }
        guard let paint = layer.paint else { return layer.fill }
        guard paint.kind == .solid, paint.hidden != true, paint.opacity ?? 1 == 1,
              paint.blend ?? .normal == .normal, let stop = paint.stops.first, stop.alpha == 1 else { return nil }
        return stop.hex
    }

    init(page: Artboard, background: String) {
        let scene = page.scene
        let visible = scene.ordered.filter { $0.visible && $0.layer.opacity > 0 && $0.clip.intersects($0.visualRect) }
        for (i,item) in visible.enumerated() where item.layer.kind == .text {
            let layer = item.layer
            guard layer.hasVisibleFill, !layer.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { continue }
            let ancestors = scene.ancestors(of:item.id).compactMap { scene.byID[$0]?.layer }
            guard !ancestors.contains(where:{ $0.opacity == 0 }) else { continue }
            scanned += 1
            let region = item.visualRect.intersection(item.clip)
            var behind: String? = page.transparent == true ? nil : background
            for lower in visible[..<i].reversed() {
                let surface = lower.layer
                let bounds = lower.visualRect.intersection(lower.clip)
                guard bounds.intersects(region) else { continue }
                let hasEdges = surface.strokeWidth > 0 || surface.strokes?.contains(where:\.visible) == true
                if (!surface.hasVisibleFill || surface.frameFill == false) && !hasEdges && surface.effects?.contains(where:\.enabled) != true { continue }
                behind = nil
                let radius = surface.resolvedCorners.clockwise.max() ?? 0
                if [.frame,.rectangle].contains(surface.kind), abs(lower.pageAngle) < 0.001,
                   bounds.insetBy(dx:radius,dy:radius).contains(region),
                   lower.roundedClips.isEmpty, !hasEdges, surface.booleanOperation == nil, surface.maskMode == nil {
                    behind = Self.flatColor(surface)
                }
                break
            }
            let styled = layer.attributedText
            let complex = ancestors.contains { $0.opacity != 1 || $0.maskMode != nil || $0.effects?.contains(where:\.enabled) == true }
            var notes: [String] = []
            var lowContrast = false
            var size = Double.infinity
            var worst: (ratio:Double, target:Double)?
            let ink = Self.flatColor(layer)
            let mixed = layer.textRuns != nil
            let measurable = behind != nil && !complex && ink != nil
            styled.enumerateAttributes(in:NSRange(location:0,length:styled.length)) { attrs,_,_ in
                let font = attrs[.font] as? NSFont ?? layer.font
                size = min(size,font.pointSize)
                guard measurable, let behind, let ink else { return }
                let color = mixed ? ((attrs[.foregroundColor] as? NSColor)?.hex ?? layer.fill) : ink
                let bold = font.fontDescriptor.symbolicTraits.contains(.bold) ||
                    (!mixed && (layer.typeSettings?.weight ?? 0) >= 700)
                let target = font.pointSize >= 24 || (bold && font.pointSize >= 14*96/72.0) ? 3.0 : 4.5
                let ratio = Self.contrast(color,behind)
                if ratio < target, worst == nil || ratio/target < worst!.ratio/worst!.target {
                    worst = (ratio,target)
                }
            }
            if let worst {
                lowContrast = true
                notes.append(String(format:"Text contrast %.2f:1 · AA requires %.1f:1",worst.ratio,worst.target))
            } else if !measurable { notes.append("Review contrast visually · mixed styling, transparency or background.") }
            if size < 12 { notes.append(String(format:"Small text (%.1f px) · check readability at actual size.",size)) }
            if !notes.isEmpty { findings.append(Finding(id:item.id,name:layer.name,notes:notes,lowContrast:lowContrast)) }
        }
    }
}

enum VisionPreview: String, CaseIterable {
    case original = "Original", protan = "Protanopia", deutan = "Deuteranopia", tritan = "Tritanopia"
    private static let context = CIContext()
    // Machado, Oliveira & Fernandes (2009), severity 1.0 in linear RGB.
    func image(_ input: CIImage) -> CGImage? {
        let rows: [[CGFloat]]
        switch self {
        case .original: rows = []
        case .protan: rows = [[0.152286,1.052583,-0.204868],[0.114503,0.786281,0.099216],[-0.003882,-0.048116,1.051998]]
        case .deutan: rows = [[0.367322,0.860646,-0.227968],[0.280085,0.672501,0.047413],[-0.011820,0.042940,0.968881]]
        case .tritan: rows = [[1.255528,-0.076749,-0.178779],[-0.078411,0.930809,0.147602],[0.004733,0.691367,0.303900]]
        }
        var image = input
        if !rows.isEmpty {
            var values: [String:Any] = [:]
            for (key,row) in zip(["inputRVector","inputGVector","inputBVector"],rows) {
                values[key] = CIVector(x:row[0],y:row[1],z:row[2],w:0)
            }
            image = input.applyingFilter("CIColorMatrix",parameters:values)
        }
        return Self.context.createCGImage(image,from:input.extent,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB))
    }
}

struct AccessibilityReview: View {
    let page: Artboard
    let background: String
    let select: (UUID) -> Void
    @State private var audit: AccessibilityAudit?
    @State private var preview = false
    @State private var vision = VisionPreview.deutan
    @State private var source: CIImage?
    @State private var image: CGImage?
    @State private var previewFailed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("Accessibility",systemImage:"accessibility").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Review",selection:$preview) {
                Text("Text checks").tag(false); Text("Color vision").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            if preview {
                Picker("Simulation",selection:$vision) {
                    ForEach(VisionPreview.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Group {
                    if let image { Image(decorative:image,scale:1).resizable().scaledToFit().accessibilityLabel("Page preview") }
                    else if previewFailed { Text("No page preview available").foregroundStyle(.secondary) }
                    else { ProgressView() }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                    .task(id:vision) {
                        guard !Task.isCancelled else { return }
                        if source == nil, var art = try? page.exportArea(selection:[]) {
                            art.background = background
                            if let data = try? BoardRenderer.png(art,scale:min(2,1000/max(art.width,art.height))) { source = CIImage(data:data) }
                        }
                        image = source.flatMap(vision.image)
                        previewFailed = image == nil
                    }
            } else if let audit {
                Text("\(audit.scanned) visible text layers · \(audit.findings.count) to review").font(.headline)
                if audit.findings.isEmpty {
                    ContentUnavailableView(audit.scanned == 0 ? "No visible text" : "No text issues found",systemImage:"checkmark.circle")
                } else {
                    List(audit.findings) { row in
                        Button { select(row.id) } label: {
                            HStack(alignment:.top,spacing:10) {
                                Image(systemName:row.lowContrast ? "exclamationmark.triangle" : "eye")
                                VStack(alignment:.leading,spacing:3) {
                                    Text(row.name).fontWeight(.medium)
                                    ForEach(row.notes,id:\.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                Image(systemName:"arrow.up.right")
                            }.contentShape(Rectangle()).padding(.vertical,4)
                        }.buttonStyle(.plain).help("Show layer on canvas")
                    }
                }
                Link("WCAG AA text contrast",destination:URL(string:"https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html")!)
                    .font(.caption)
            } else { ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity) }
        }.padding(20).frame(width:555,height:460)
            .modifier(StudioAppearance())
            .task { audit = AccessibilityAudit(page:page,background:background) }
    }
}
