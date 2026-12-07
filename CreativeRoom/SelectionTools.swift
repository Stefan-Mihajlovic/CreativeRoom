import AppKit

/// Selection operations share the same scene geometry as drawing and hit testing.
enum SelectionMatch: String, CaseIterable {
    case type = "Type", fill = "Fill", stroke = "Stroke", effects = "Effects"
    case text = "Text", font = "Font", instance = "Instance"
    func matches(_ a: Layer, _ b: Layer) -> Bool {
        switch self {
        case .type: return a.kind == b.kind
        case .fill: return a.hasMatchingFills(b)
        case .stroke: return a.hasMatchingStrokes(b)
        case .effects:
            let left = a.effects ?? [], right = b.effects ?? []
            return left.count == right.count && zip(left,right).allSatisfy { a,b in
                var comparable = b; comparable.id = a.id; return a == comparable
            }
        case .text: return a.kind == .text && b.kind == .text && a.text == b.text
        case .font: return a.kind == .text && b.kind == .text && a.font == b.font
        case .instance: return a.instanceOf != nil && a.instanceOf == b.instanceOf
        }
    }
}

extension PageScene {
    func selectingSame(_ match: SelectionMatch, as ids: Set<UUID>) -> Set<UUID> {
        let sources = ids.compactMap { byID[$0]?.layer }
        return Set(ordered.filter { item in
            item.visible && !item.locked && sources.contains { match.matches($0, item.layer) }
        }.map(\.id))
    }
    func invertedSelection(_ ids: Set<UUID>) -> Set<UUID> {
        let parents = Set(ids.compactMap { byID[$0] }.map { $0.layer.parentID })
        return Set(ordered.filter { $0.visible && !$0.locked && (parents.isEmpty ? $0.depth == 0 : parents.contains($0.layer.parentID)) && !ids.contains($0.id) }.map(\.id))
    }
}

enum NudgePreferences {
    static func amount(large: Bool) -> Double {
        let value = UserDefaults.standard.double(forKey: large ? "largeNudge" : "smallNudge")
        return value.isFinite && value > 0 ? min(value, 10000) : (large ? 10 : 1)
    }
}

extension Artboard {
    /// Transform root centers in page coordinates, descendants in local coordinates.
    /// Uniform scaling is exact even inside rotated / reflected parents.
    mutating func resizeSelection(_ ids: Set<UUID>, from old: CGRect, to new: CGRect, scaleContents: Bool, wholePixels: Bool = false) {
        guard old.width > 0, old.height > 0, new.width > 0, new.height > 0 else { return }
        let graph = scene, roots = graph.roots(of: ids).filter { graph.byID[$0]?.locked == false }
        let affected = Set(graph.subtree(roots).map(\.id))
        let sx = new.width / old.width, sy = new.height / old.height
        for i in layers.indices where affected.contains(layers[i].id) {
            let source = layers[i]
            guard let item = graph.byID[source.id] else { continue }
            // Project axis scale onto the layer's own axes. Orthogonal scale does not
            // introduce unsupported shear into a rotated rectangle.
            let t = item.toPage
            let lx = hypot(t.a * sx, t.b * sy), ly = hypot(t.c * sx, t.d * sy)
            layers[i].width = max(1, source.width * lx)
            layers[i].height = max(1, source.height * ly)
            if roots.contains(source.id) {
                let center = CGPoint(x: source.rect.midX, y: source.rect.midY).applying(item.parentToPage)
                let transformed = CGPoint(x: new.minX + (center.x-old.minX)*sx, y: new.minY + (center.y-old.minY)*sy)
                    .applying(item.parentToPage.inverted())
                layers[i].x = transformed.x-layers[i].width/2
                layers[i].y = transformed.y-layers[i].height/2
                layers[i].widthMode = .fixed; layers[i].heightMode = .fixed
            } else if let parent = source.parentID.flatMap({ graph.byID[$0] }) {
                let p = parent.toPage
                layers[i].x *= hypot(p.a*sx, p.b*sy)
                layers[i].y *= hypot(p.c*sx, p.d*sy)
            }
            if wholePixels {
                if layers[i].x != source.x { layers[i].x.round() }
                if layers[i].y != source.y { layers[i].y.round() }
                if layers[i].width != source.width { layers[i].width.round() }
                if layers[i].height != source.height { layers[i].height.round() }
            }
            layers[i].resizeTextBox(widthChanged: sx != 1, heightChanged: sy != 1)
            if scaleContents { layers[i].scaleAppearance(by: sqrt(sx*sy)) }
        }
    }
}

extension Layer {
    mutating func scaleAppearance(by factor: Double) {
        if var runs = textRuns { for i in runs.indices { runs[i].size = min(2048,max(1,runs[i].size*factor)); runs[i].tracking *= factor }; textRuns = runs }
        fontSize *= factor; corner *= factor; strokeWidth *= factor
        if var radii = cornerRadii {
            radii.topLeft *= factor; radii.topRight *= factor
            radii.bottomLeft *= factor; radii.bottomRight *= factor; cornerRadii = radii
        }
        if var style = typeSettings { style.tracking *= factor; style.lineHeight *= factor; typeSettings = style }
        if var list = strokes {
            for i in list.indices {
                list[i].width = min(1024,list[i].width*factor); list[i].dash = min(8192,list[i].dash*factor); list[i].gap = min(8192,list[i].gap*factor)
                if var sides = list[i].sides {
                    sides.top = min(1024,sides.top*factor); sides.right = min(1024,sides.right*factor)
                    sides.bottom = min(1024,sides.bottom*factor); sides.left = min(1024,sides.left*factor); list[i].sides = sides
                }
                if var points = list[i].widthPoints { for j in points.indices { points[j].width = min(1024,points[j].width*factor) }; list[i].widthPoints = points }
            }
            strokes = list
        }
        if var list = effects {
            for i in list.indices {
                list[i].radius = min(list[i].kind.radiusRange.upperBound,max(list[i].kind.radiusRange.lowerBound,list[i].radius*factor))
                list[i].x = min(100,max(-100,list[i].x*factor)); list[i].y = min(100,max(-100,list[i].y*factor))
                list[i].spread = min(50,max(-50,list[i].spread*factor))
            }
            effects = list
        }
        if var layout = stack {
            layout.gap *= factor; layout.padding *= factor
            layout.top = layout.top.map { $0*factor }; layout.bottom = layout.bottom.map { $0*factor }
            layout.left = layout.left.map { $0*factor }; layout.right = layout.right.map { $0*factor }
            layout.crossGap = layout.crossGap.map { $0*factor }; stack = layout
        }
    }
}

struct SelectionMeasurement {
    static func guides(from source: CGRect, to target: CGRect) -> [GapGuide] {
        SpacingAxis.allCases.flatMap { axis -> [GapGuide] in
            let a = axis.project(source), b = axis.project(target)
            let y = min(max(a.midY, b.minY), b.maxY)
            let spans: [(CGFloat, CGFloat)]
            if a.maxX <= b.minX { spans = [(a.maxX, b.minX)] }
            else if b.maxX <= a.minX { spans = [(b.maxX, a.minX)] }
            else { spans = [(min(a.minX,b.minX), max(a.minX,b.minX)), (min(a.maxX,b.maxX), max(a.maxX,b.maxX))] }
            return spans.filter { $0.1-$0.0 > 0.001 }.map {
                GapGuide(axis: axis, span: axis.project(CGRect(x:$0.0,y:y,width:$0.1-$0.0,height:0)), gap:$0.1-$0.0)
            }
        }
    }
}

import SwiftUI
struct ScaleSelectionInspector: View {
    let apply: (Double,CGPoint) -> Void
    @State private var percent = 100.0
    @State private var anchor = 4
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Divider()
            Text("Scale contents").font(.headline)
            HStack(spacing:16) {
                VStack(spacing:4) {
                    ForEach(0..<3) { row in
                        HStack(spacing:4) {
                            ForEach(0..<3) { column in
                                let id = row*3+column
                                Button { anchor = id } label: {
                                    Circle().fill(anchor == id ? Color.accentColor : .secondary.opacity(0.5)).frame(width:7,height:7).frame(width:18,height:18).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityLabel("Scale anchor row \(row+1), column \(column+1)")
                            }
                        }
                    }
                }.padding(4).background(.quaternary,in:RoundedRectangle(cornerRadius:5))
                VStack(alignment:.leading,spacing:6) {
                    Text("Scale (%)").font(.caption).foregroundStyle(.secondary)
                    TextField("Scale (%)",value:$percent,format:.number)
                    Button("Apply scale") { apply(percent/100,CGPoint(x:Double(anchor%3)/2,y:Double(anchor/3)/2)); percent = 100 }
                        .disabled(!percent.isFinite || !(1...10000).contains(percent))
                }
            }
        }
    }
}
