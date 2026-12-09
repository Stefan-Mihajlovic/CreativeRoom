import AppKit

/// DrawingML coordinates are EMUs. Text sizes are hundredths of a point.
enum PowerPointShape {
    /// Local geometry and the PowerPoint transform share the same unrotated coordinate system.
    struct Placement {
        var transform: String
        var geometry: String
    }

    static func placement(_ item: PlacedLayer, slide: CGRect) -> Placement? {
        let layer = item.layer
        let image = imagePaint(layer) != nil
        guard layer.width > 0, layer.height > 0, layer.kind != .video,
              layer.booleanOperation == nil, layer.maskMode == nil, layer.vectorFillPaths == nil,
              (layer.effects ?? []).filter(\.enabled).count <= 1,
              layer.effects?.contains(where: { $0.enabled && ($0.kind != .blur || image) }) != true, simpleOutline(layer),
              layer.extraFills?.isEmpty != false, layer.paint?.blend ?? .normal == .normal,
              image || [.solid, .linear].contains(layer.paint?.kind ?? .solid),
              layer.kind != .text || (layer.hasVisibleFill && layer.paint?.kind ?? .solid == .solid),
              layer.kind != .pencil && layer.kind != .arrow else { return nil }
        let angle = Int((-item.pageAngle * 60000).rounded())
        let t = item.toPage
        let transform = " rot=\"\(angle)\"" + (t.a*t.d - t.b*t.c < 0 ? " flipV=\"1\"" : "")
        let rect = layer.rect
        let ink: CGRect
        if layer.kind == .text {
            // Empty space in a text box may cross its parent while every glyph is inside.
            let glyphs = layer.textOutline().boundingBoxOfPath
            ink = (glyphs.isNull ? layer.textInkBounds : glyphs).applying(t)
        } else { ink = item.visualRect.insetBy(dx: -layer.strokeOutset, dy: -layer.strokeOutset) }
        let visible = ink.intersection(slide)
        let inset = min(0.01, max(0, min(visible.width, visible.height)/4))
        let corners = visible.insetBy(dx: inset, dy: inset)
        let needsClip = !visible.isNull && (!item.clip.insetBy(dx: -0.01, dy: -0.01).contains(visible) ||
            item.roundedClips.contains { clip in
                [CGPoint(x: corners.minX, y: corners.minY), CGPoint(x: corners.maxX, y: corners.minY),
                 CGPoint(x: corners.minX, y: corners.maxY), CGPoint(x: corners.maxX, y: corners.maxY)].contains { !clip.contains($0) }
            })
        var geometry: String
        if needsClip {
            guard layer.kind != .text, layer.hasClosedOutline, !layer.strokeStack.contains(where: \.visible) else { return nil }
            var clipped = item.pathInPage().cgPath
            if !item.clip.isInfinite { clipped = clipped.intersection(CGPath(rect: item.clip, transform: nil)) }
            for clip in item.roundedClips { clipped = clipped.intersection(clip) }
            var inverse = t.inverted()
            guard !clipped.isEmpty, let local = clipped.copy(using: &inverse) else { return nil }
            geometry = pathGeometry(local, in: rect)
        } else if [.ellipse, .text, .frame, .rectangle, .image].contains(layer.kind),
                  layer.nodes == nil, layer.contours == nil, layer.resolvedCorners.uniform != nil {
            geometry = presetGeometry(layer)
        } else {
            geometry = pathGeometry(layer.path().cgPath, in: rect)
        }
        return Placement(transform: transform, geometry: geometry)
    }

    static func imagePaint(_ layer: Layer) -> LayerPaint? {
        guard layer.noFill != true, layer.frameFill != false, layer.paint?.hidden != true else { return nil }
        if layer.paint?.kind == .image { return layer.paint }
        if layer.kind == .image, layer.paint == nil, let data = layer.imageData { return LayerPaint(image: data, stretch: true) }
        return nil
    }

    static func presetGeometry(_ layer: Layer) -> String {
        let rounded = layer.kind != .ellipse && layer.kind != .text && layer.hasRoundedCorners
        let type = layer.kind == .ellipse ? "ellipse" : rounded ? "roundRect" : "rect"
        var adjust = "<a:avLst/>"
        if rounded {
            let radius = min(0.5, (layer.resolvedCorners.uniform ?? 0) / min(layer.width,layer.height))
            adjust = #"<a:avLst><a:gd name="adj" fmla="val \#(Int((radius*100000).rounded()))"/></a:avLst>"#
        }
        return #"<a:prstGeom prst="\#(type)">\#(adjust)</a:prstGeom>"#
    }

    private static func pathGeometry(_ path: CGPath, in box: CGRect) -> String {
        func point(_ p: CGPoint) -> String {
            let x = Int(((p.x-box.minX)*100000/box.width).rounded())
            let y = Int(((p.y-box.minY)*100000/box.height).rounded())
            return #"<a:pt x="\#(x)" y="\#(y)"/>"#
        }
        var segments = ""
        path.applyWithBlock { pointer in
            let element = pointer.pointee, p = element.points
            switch element.type {
            case .moveToPoint: segments += "<a:moveTo>" + point(p[0]) + "</a:moveTo>"
            case .addLineToPoint: segments += "<a:lnTo>" + point(p[0]) + "</a:lnTo>"
            case .addQuadCurveToPoint: segments += "<a:quadBezTo>" + point(p[0]) + point(p[1]) + "</a:quadBezTo>"
            case .addCurveToPoint: segments += "<a:cubicBezTo>" + point(p[0]) + point(p[1]) + point(p[2]) + "</a:cubicBezTo>"
            case .closeSubpath: segments += "<a:close/>"
            @unknown default: break
            }
        }
        return #"<a:custGeom><a:avLst/><a:gdLst/><a:ahLst/><a:cxnLst/><a:rect l="l" t="t" r="r" b="b"/><a:pathLst><a:path w="100000" h="100000">\#(segments)</a:path></a:pathLst></a:custGeom>"#
    }

    private static func simpleOutline(_ layer: Layer) -> Bool {
        let visible = layer.strokeStack.filter(\.visible)
        guard let s = visible.first else { return true }
        return layer.kind != .text && visible.count == 1 && s.paint.kind == .solid &&
            s.paint.blend ?? .normal == .normal && s.paint.hidden != true && s.pattern == .solid &&
            s.sides == nil && s.profile == nil && s.widthPoints == nil && s.position != .outside &&
            s.width < min(layer.width, layer.height)
    }

    static func escaped(_ text: String) -> String {
        String(text.unicodeScalars.filter { (0x20...0xFFFD).contains($0.value) || $0.value >= 0x10000 || [9, 10, 13].contains($0.value) })
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    private static func solid(_ hex: String, _ opacity: Double) -> String {
        let alpha = Int((min(1,max(0,opacity))*100000).rounded())
        return #"<a:solidFill><a:srgbClr val="\#(hex)"><a:alpha val="\#(alpha)"/></a:srgbClr></a:solidFill>"#
    }

    private static func linear(_ paint: LayerPaint, layer: Layer, opacity: Double) -> String {
        let radians = paint.angle * .pi / 180
        let x = cos(radians), y = sin(radians), span = abs(x) + abs(y)
        let center = (paint.centerX*x + paint.centerY*y - min(0,x) - min(0,y)) / span
        let start = center - paint.length/2
        func stop(_ color: ColorStop, at location: Double) -> String {
            let alpha = Int((color.alpha * opacity * 100000).rounded())
            return #"<a:gs pos="\#(Int((location*100000).rounded()))"><a:srgbClr val="\#(NSColor(hex: color.hex).hex)"><a:alpha val="\#(alpha)"/></a:srgbClr></a:gs>"#
        }
        var stops = stop(paint.interpolatedStop(at: -start / paint.length), at: 0)
        for color in paint.sorted {
            let location = start + color.position * paint.length
            if location > 0 && location < 1 { stops += stop(color, at: location) }
        }
        stops += stop(paint.interpolatedStop(at: (1-start)/paint.length), at: 1)
        let degrees = atan2(y/layer.height, x/layer.width) * 180 / .pi
        let angle = Int(((degrees + 360).truncatingRemainder(dividingBy: 360)*60000).rounded()) % 21600000
        return #"<a:gradFill rotWithShape="1"><a:gsLst>\#(stops)</a:gsLst><a:lin ang="\#(angle)" scaled="0"/></a:gradFill>"#
    }

    static func xml(_ layer: Layer, id: Int, name: String, box: CGRect, emu: (CGFloat) -> Int, points: Double, placement: Placement? = nil) -> String {
        let text = layer.kind == .text
        let color = layer.paint?.stops.first
        let opacity = layer.opacity * (layer.paint?.opacity ?? 1)
        let fill: String
        if text || !layer.hasVisibleFill || layer.frameFill == false || !layer.hasClosedOutline { fill = "<a:noFill/>" }
        else if let paint = layer.paint, paint.kind == .linear { fill = linear(paint, layer: layer, opacity: opacity) }
        else { fill = solid(NSColor(hex: color?.hex ?? layer.fill).hex, opacity * (color?.alpha ?? 1)) }
        var outline = "<a:ln><a:noFill/></a:ln>"
        if let s = layer.strokeStack.first(where: \.visible), let ink = s.paint.stops.first {
            let lineFill = solid(NSColor(hex: ink.hex).hex, ink.alpha * (s.paint.opacity ?? 1) * layer.opacity)
            outline = #"<a:ln w="\#(Int((s.width * points * 12700).rounded()))" algn="\#(s.position == .inside ? "in" : "ctr")">\#(lineFill)<a:prstDash val="solid"/></a:ln>"#
        }
        let geometry = #"<a:xfrm\#(placement?.transform ?? "")><a:off x="\#(emu(box.minX))" y="\#(emu(box.minY))"/><a:ext cx="\#(emu(box.width))" cy="\#(emu(box.height))"/></a:xfrm>\#(placement?.geometry ?? presetGeometry(layer))"#
        var effects = ""
        if let blur = layer.effects?.first(where: { $0.enabled && $0.kind == .blur }) {
            let radius = Int((blur.radius * points * 12700).rounded())
            effects = #"<a:effectLst><a:blur rad="\#(radius)" grow="1"/></a:effectLst>"#
        }
        var body = ""
        if text {
            let value = layer.attributedText, settings = layer.typography
            let alignment: String = switch settings.alignment { case .left: "l"; case .center: "ctr"; case .right: "r"; case .justified: "just" }
            let anchor: String = switch settings.resolvedVerticalAlignment { case .top: "t"; case .center: "ctr"; case .bottom: "b" }
            var spacing = ""
            if let percent = settings.lineHeightPercent { spacing = #"<a:lnSpc><a:spcPct val="\#(Int((percent*1000).rounded()))"/></a:lnSpc>"# }
            else if settings.lineHeight > 0 { spacing = #"<a:lnSpc><a:spcPts val="\#(Int((settings.lineHeight*points*100).rounded()))"/></a:lnSpc>"# }
            body = #"<p:txBody><a:bodyPr wrap="\#(layer.textResizing == .autoWidth ? "none" : "square")" lIns="0" rIns="0" tIns="0" bIns="0" anchor="\#(anchor)"><a:noAutofit/></a:bodyPr><a:lstStyle/>"#
            var location = 0
            for line in value.string.components(separatedBy: "\n") {
                let bullet = BulletParagraph(line)
                var margins = "", marker = "<a:buNone/>"
                if let bullet {
                    let base = layer.textAttributes()[.paragraphStyle] as? NSParagraphStyle ?? .default
                    let head = bullet.style(base: base, font: layer.font).headIndent
                    let start = CGFloat(bullet.level) * max(6, layer.fontSize * 1.25)
                    margins = #" marL="\#(Int((head * points * 12700).rounded()))" indent="\#(Int(((start - head) * points * 12700).rounded()))" lvl="\#(min(8, bullet.level))""#
                    marker = #"<a:buChar char="•"/>"#
                }
                body += #"<a:p><a:pPr algn="\#(alignment)"\#(margins)>\#(spacing)<a:spcBef><a:spcPts val="0"/></a:spcBef><a:spcAft><a:spcPts val="0"/></a:spcAft>\#(marker)</a:pPr>"#
                let length = line.utf16.count
                let skip = bullet?.prefix.utf16.count ?? 0
                value.enumerateAttributes(in: NSRange(location: location + skip, length: length - skip)) { attrs, range, _ in
                    let font = attrs[.font] as? NSFont ?? layer.font
                    let ink = layer.textRuns == nil ? color?.color ?? NSColor(hex: layer.fill) :
                        attrs[.foregroundColor] as? NSColor ?? NSColor(hex: layer.fill)
                    let traits = NSFontManager.shared.traits(of: font)
                    let bold = traits.contains(.boldFontMask) || (settings.weight ?? 0) >= 650 && layer.textRuns == nil
                    let family = font.familyName.flatMap { $0.hasPrefix(".") ? nil : $0 } ?? "Helvetica Neue"
                    let size = min(400000, max(100, Int((font.pointSize * points * 100).rounded())))
                    let run = (value.string as NSString).substring(with: range)
                    var tracking = attrs[.kern] as? Double ?? 0
                    // Office cannot request AppKit's private system font by name. Match the
                    // source advance with a public face so nearby words keep their positions.
                    if font.familyName?.hasPrefix(".") == true, run.count > 1,
                       let substitute = NSFontManager.shared.font(withFamily: family, traits: traits, weight: bold ? 9 : 5, size: font.pointSize) {
                        let originalWidth = (run as NSString).size(withAttributes: [.font: font]).width
                        let exportedWidth = (run as NSString).size(withAttributes: [.font: substitute]).width
                        tracking += (originalWidth-exportedWidth) / CGFloat(run.count)
                    }
                    let kern = min(4000, max(-4000, Int((tracking * points * 100).rounded())))
                    let underline = (attrs[.underlineStyle] as? Int ?? 0) != 0 ? "sng" : "none"
                    let strike = (attrs[.strikethroughStyle] as? Int ?? 0) != 0 ? "sngStrike" : "noStrike"
                    body += #"<a:r><a:rPr sz="\#(size)" b="\#(bold ? 1 : 0)" i="\#(traits.contains(.italicFontMask) ? 1 : 0)" spc="\#(kern)" u="\#(underline)" strike="\#(strike)">\#(solid(ink.hex, ink.alphaComponent * (layer.textRuns == nil ? opacity : layer.opacity)))<a:latin typeface="\#(escaped(family))"/></a:rPr><a:t>\#(escaped(run))</a:t></a:r>"#
                }
                body += "</a:p>"
                location += length + 1
            }
            body += "</p:txBody>"
        }
        return #"<p:sp><p:nvSpPr><p:cNvPr id="\#(id)" name="\#(escaped(name))"/><p:cNvSpPr txBox="\#(text ? 1 : 0)"/><p:nvPr/></p:nvSpPr><p:spPr>\#(geometry)\#(fill)\#(outline)\#(effects)</p:spPr>\#(body)</p:sp>"#
    }
}
