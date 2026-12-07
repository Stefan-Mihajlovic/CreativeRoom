import SwiftUI
import CoreText

enum StrokePosition: String, Codable, CaseIterable { case inside, center, outside }
enum StrokePattern: String, Codable, CaseIterable { case solid, dashed, dotted }
enum StrokeCap: String, Codable, CaseIterable {
    case butt, round, square
    var cg: CGLineCap { self == .round ? .round : self == .square ? .square : .butt }
}
enum StrokeJoin: String, Codable, CaseIterable {
    case miter, round, bevel
    var cg: CGLineJoin { self == .round ? .round : self == .bevel ? .bevel : .miter }
}
enum WidthProfile: String, Codable, CaseIterable {
    case uniform = "Uniform", growing = "Taper start", shrinking = "Taper end", lens = "Taper both"
    func factor(_ t:Double) -> Double {
        switch self { case .uniform: 1; case .growing: t; case .shrinking: 1-t; case .lens: sin(.pi*t) }
    }
}
enum StrokeEnd: String, Codable, CaseIterable { case none, arrow, triangle, circle, square }
struct StrokeSides: Codable, Equatable {
    var top, right, bottom, left: Double
    var widths: [Double] { [top,right,bottom,left] }
    init(_ width: Double) { top = width; right = width; bottom = width; left = width }
}
struct LayerStroke: Codable, Equatable, Identifiable {
    var numberVariables: [String: UUID]?
    var id = UUID()
    var paint = LayerPaint("222038")
    var width = 1.0
    var position = StrokePosition.inside
    var pattern = StrokePattern.solid
    var dash = 6.0, gap = 4.0
    var cap = StrokeCap.butt
    var join = StrokeJoin.miter
    var start = StrokeEnd.none, end = StrokeEnd.none
    var sides: StrokeSides?
    var visible = true
    var profile: WidthProfile?
    var widthPoints: [StrokeWidthPoint]?
    var miterLimit: Double?
    var maxWidth: Double { max(sides?.widths.max() ?? width, widthPoints?.map(\.width).max() ?? 0) }
    var valid: Bool {
        (widthPoints ?? []).allSatisfy { (0...1).contains($0.position) && (0...1024).contains($0.width) } &&
        ([width] + (sides?.widths ?? [])).allSatisfy { (0...1024).contains($0) } &&
        (0.01...8192).contains(dash) && (0.01...8192).contains(gap) && (1...20).contains(miterLimit ?? 4)
    }
}

extension Layer {
    func hasMatchingStrokes(_ other: Layer) -> Bool {
        let a = strokeStack, b = other.strokeStack
        guard a.count == b.count else { return false }
        return zip(a, b).allSatisfy { left, right in
            guard left.paint.matchesAppearance(of: right.paint) else { return false }
            var comparable = right
            comparable.id = left.id
            comparable.paint = left.paint
            return left == comparable
        }
    }

    var strokeStack: [LayerStroke] {
        if let strokes { return strokes }
        guard strokeWidth > 0, !(kind == .pencil && noFill == true) else { return [] }
        let rounded = [.pen,.pencil,.arrow,.line,.star,.polygon].contains(kind)
        return [LayerStroke(id:id, paint:kind == .pencil ? (paint ?? LayerPaint(fill)) : LayerPaint(stroke),
                            width:strokeWidth, position:.center, cap:rounded ? .round : .butt, join:rounded ? .round : .miter,end:kind == .arrow ? .arrow : .none)]
    }
    mutating func setStrokes(_ list: [LayerStroke]) {
        strokes = list
        strokeWidth = list.first?.width ?? 0
        if let hex = list.first?.paint.stops.first?.hex { stroke = hex }
    }
    var strokeOutset: Double {
        guard let strokes else { return strokeWidth / 2 }
        return strokes.filter(\.visible).reduce(0) { result, s in
            let extra = (s.start != .none || s.end != .none) ? max(5, s.width * 4) : 0
            let edge = hasClosedOutline && s.position == .inside ? 0 : s.maxWidth * (s.join == .miter ? (s.miterLimit ?? 4) : 1)
            return max(result, edge, extra)
        }
    }
    var supportsSideStrokes: Bool { [.frame,.rectangle,.image,.video].contains(kind) }

    // Use the layout manager's actual line breaks, offsets and baseline, also used by text export.
    func textOutline() -> CGPath {
        let storage = NSTextStorage(attributedString:attributedText), lm = NSLayoutManager()
        let content = textDrawingRect
        let box = NSTextContainer(size:content.size); box.lineFragmentPadding = 0
        storage.addLayoutManager(lm); lm.addTextContainer(box); lm.ensureLayout(for:box)
        let result = CGMutablePath()
        lm.enumerateLineFragments(forGlyphRange:lm.glyphRange(for:box)) { line,_,_,range,_ in
            for i in range.location..<NSMaxRange(range) {
                let glyph = lm.glyph(at:i), p = lm.location(forGlyphAt:i)
                var matrix = CGAffineTransform(a:1,b:0,c:0,d:-1,tx:x+line.minX+p.x,ty:content.minY+line.minY+p.y)
                let character = lm.characterIndexForGlyph(at:i)
                let glyphFont = storage.attribute(.font,at:character,effectiveRange:nil) as? NSFont ?? font
                if let g = CGGlyph(exactly:glyph), let path = CTFontCreatePathForGlyph(glyphFont as CTFont,g,&matrix) { result.addPath(path) }
            }
        }
        return result
    }

    func strokeOutline(_ s: LayerStroke) -> CGPath {
        let base: CGPath
        if kind == .arrow, let ends = shapeContours.first, ends.count == 2 {
            let shaft = CGMutablePath(); shaft.move(to:ends[0]); shaft.addLine(to:ends[1]); base = shaft
        } else { base = kind == .text ? textOutline() : path().cgPath }
        func tapered(_ width:Double,_ profile:WidthProfile) -> CGPath {
            // Sample in arc length rather than Bézier parameter space so the profile is stable along a curved path.
            var points = [CGPoint](), lengths = [Double]()
            func append(_ p: CGPoint) {
                if let last = points.last {
                    let distance = hypot(p.x-last.x,p.y-last.y)
                    guard distance > 0.00001 else { return }
                    // Interpolate the profile even on a single long, perfectly straight segment.
                    let count = max(1,Int(min(32,ceil(distance / max(width/2,1)))))
                    let start = lengths.last!
                    for i in 1...count {
                        let f = Double(i)/Double(count)
                        points.append(CGPoint(x:last.x+(p.x-last.x)*f,y:last.y+(p.y-last.y)*f))
                        lengths.append(start+distance*f)
                    }
                } else { points.append(p); lengths.append(0) }
            }
            base.flattened(threshold:0.3).applyWithBlock { ptr in
                let e = ptr.pointee
                if e.type == .moveToPoint || e.type == .addLineToPoint { append(e.points[0]) }
            }
            let path = CGMutablePath()
            guard points.count > 1, let total = lengths.last, total > 0 else { return path }
            var right = [CGPoint]()
            for i in points.indices {
                let here = points[i], a = points[max(0,i-1)], b = points[min(points.count-1,i+1)]
                let dx = b.x-a.x, dy = b.y-a.y, length = max(0.00001,hypot(dx,dy))
                let radius = width/2*profile.factor(lengths[i]/total)
                let p = CGPoint(x:here.x-dy/length*radius,y:here.y+dx/length*radius)
                if i == 0 { path.move(to:p) } else { path.addLine(to:p) }
                right.append(CGPoint(x:here.x+dy/length*radius,y:here.y-dx/length*radius))
            }
            for p in right.reversed() { path.addLine(to:p) }; path.closeSubpath()
            return path
        }
        func outline(_ w: Double) -> CGPath {
            guard w > 0 else { return CGMutablePath() }
            if s.pattern == .solid, s.widthPoints?.isEmpty == false, let axis = StrokeAxis(base) { return axis.outline(s) }
            if !hasClosedOutline, let profile = s.profile, profile != .uniform, s.pattern == .solid { return tapered(w,profile) }
            let aligned = hasClosedOutline && s.position != .center
            let curve: CGPath
            switch s.pattern {
            case .solid: curve = base
            case .dashed: curve = base.copy(dashingWithPhase:0,lengths:[s.dash,s.gap])
            case .dotted: curve = base.copy(dashingWithPhase:0,lengths:[0.01,s.gap + w])
            }
            let ink = curve.copy(strokingWithWidth: aligned ? 2*w : w,lineCap:s.pattern == .dotted ? .round : s.cap.cg,lineJoin:s.join.cg,miterLimit:s.miterLimit ?? 4)
            if aligned { return s.position == .inside ? ink.intersection(base) : ink.subtracting(base) }
            return ink
        }
        if let sides = s.sides, supportsSideStrokes {
            let result = CGMutablePath(), mid = CGPoint(x:rect.midX,y:rect.midY)
            let corners = [CGPoint(x:x,y:y),CGPoint(x:x+width,y:y),CGPoint(x:x+width,y:y+height),CGPoint(x:x,y:y+height)]
            // Extend the partition beyond the corners so it covers outside strokes, too.
            let factor = 2 + 8 * sides.widths.max()! / max(0.001,min(width,height))
            let ends = corners.map { CGPoint(x:mid.x+($0.x-mid.x)*factor,y:mid.y+($0.y-mid.y)*factor) }
            for (i,w) in sides.widths.enumerated() where w > 0 {
                let wedge = CGMutablePath(); wedge.move(to:mid); wedge.addLine(to:ends[i]); wedge.addLine(to:ends[(i+1)%4]); wedge.closeSubpath()
                result.addPath(outline(w).intersection(wedge))
            }
            return result
        }
        var ink = outline(s.width)
        if !hasClosedOutline, s.width > 0, s.start != .none || s.end != .none {
            let paths: [[CGPoint]]
            if kind == .pen, let contours {
                paths = contours.compactMap { contour in
                    guard !contour.closed, let first = contour.edges.first, let last = contour.edges.last else { return nil }
                    let previous = contour.edges.dropLast().last?.to ?? contour.start
                    let points = [contour.start, first.control1 == contour.start ? first.to : first.control1,
                                  last.control2 == last.to ? previous : last.control2, last.to]
                    return points.map { CGPoint(x:x+$0.x*width,y:y+$0.y*height) }
                }
            } else if kind == .pen, let a = nodes?.first, let b = nodes?.last, let nodes, nodes.count > 1 {
                paths = [[penPoint(a),a.handle == .zero ? penPoint(nodes[1]) : penPoint(a,tangent:1),
                       b.handle == .zero ? penPoint(nodes[nodes.count-2]) : penPoint(b,tangent:-1),penPoint(b)]]
            } else if kind == .pencil { paths = [points.map { CGPoint(x:x+$0.x*width,y:y+$0.y*height) }] }
            else { paths = Array(shapeContours.prefix(1)) }
            for pts in paths where pts.count >= 2 {
                for (style,p,inner) in [(s.start,pts[0],pts[1]),(s.end,pts.last!,pts[pts.count-2])] where style != .none {
                    let d = max(5,s.width*3.5), marker = CGMutablePath()
                    switch style {
                    case .triangle,.arrow:
                        marker.move(to:CGPoint(x:-d,y:-d/2)); marker.addLine(to:.zero); marker.addLine(to:CGPoint(x:-d,y:d/2))
                        if style == .triangle { marker.closeSubpath() }
                    case .circle: marker.addEllipse(in:CGRect(x:-d/2,y:-d/2,width:d,height:d))
                    case .square: marker.addRect(CGRect(x:-d/2,y:-d/2,width:d,height:d))
                    case .none: break
                    }
                    let path = style == .arrow ? marker.copy(strokingWithWidth:s.width,lineCap:.round,lineJoin:.round,miterLimit:4) : marker
                    var t = CGAffineTransform(translationX:p.x,y:p.y).rotated(by:atan2(p.y-inner.y,p.x-inner.x))
                    if let part = path.copy(using:&t) { ink = ink.union(part) }
                }
            }
        }
        return ink
    }

    func drawStrokes(_ strokes: [LayerStroke], in cg: CGContext) {
        for stroke in strokes where stroke.visible && stroke.maxWidth > 0 {
            let path = strokeOutline(stroke), bounds = path.boundingBoxOfPath
            guard !bounds.isEmpty else { continue }
            cg.saveGState(); cg.addPath(path); cg.clip()
            cg.setBlendMode(stroke.paint.blend?.mode ?? .normal)
            cg.setAlpha(stroke.paint.opacity ?? 1); stroke.paint.draw(in:bounds,context:cg)
            cg.restoreGState()
        }
    }
}

