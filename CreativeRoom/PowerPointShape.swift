import AppKit

/// DrawingML coordinates are EMUs. Text sizes are hundredths of a point.
enum PowerPointShape {
    static func supports(_ item: PlacedLayer) -> Bool {
        let layer = item.layer, t = item.toPage
        guard [.rectangle, .ellipse, .text].contains(layer.kind), layer.booleanOperation == nil,
              layer.contours == nil, layer.nodes == nil, layer.effects?.isEmpty != false,
              simpleOutline(layer), layer.extraFills?.isEmpty != false,
              layer.resolvedCorners.uniform != nil, layer.kind != .text || layer.hasVisibleFill, layer.paint?.kind ?? .solid == .solid,
              layer.paint?.blend ?? .normal == .normal, layer.paint?.hidden != true,
              item.clip.contains(item.visualRect.insetBy(dx: -layer.strokeOutset, dy: -layer.strokeOutset)), abs(t.a-1) < 0.00001, abs(t.d-1) < 0.00001,
              abs(t.b) < 0.00001, abs(t.c) < 0.00001 else { return false }
        let r = item.visualRect
        return [CGPoint(x:r.minX,y:r.minY), CGPoint(x:r.maxX,y:r.minY),
                CGPoint(x:r.minX,y:r.maxY), CGPoint(x:r.maxX,y:r.maxY)].allSatisfy { point in
            item.roundedClips.allSatisfy { $0.contains(point) }
        }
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

    static func xml(_ layer: Layer, id: Int, name: String, box: CGRect, emu: (CGFloat) -> Int, points: Double) -> String {
        let text = layer.kind == .text
        let color = layer.paint?.stops.first
        let opacity = layer.opacity * (layer.paint?.opacity ?? 1)
        let fill = text || !layer.hasVisibleFill ? "<a:noFill/>" : solid(NSColor(hex: color?.hex ?? layer.fill).hex, opacity * (color?.alpha ?? 1))
        let rounded = layer.kind == .rectangle && layer.hasRoundedCorners
        let type = layer.kind == .ellipse ? "ellipse" : rounded ? "roundRect" : "rect"
        var adjust = "<a:avLst/>"
        if rounded {
            let radius = min(0.5, (layer.resolvedCorners.uniform ?? 0) / min(layer.width,layer.height))
            adjust = #"<a:avLst><a:gd name="adj" fmla="val \#(Int((radius*100000).rounded()))"/></a:avLst>"#
        }
        var outline = "<a:ln><a:noFill/></a:ln>"
        if let s = layer.strokeStack.first(where: \.visible), let ink = s.paint.stops.first {
            let lineFill = solid(NSColor(hex: ink.hex).hex, ink.alpha * (s.paint.opacity ?? 1) * layer.opacity)
            outline = #"<a:ln w="\#(Int((s.width * points * 12700).rounded()))" algn="\#(s.position == .inside ? "in" : "ctr")">\#(lineFill)<a:prstDash val="solid"/></a:ln>"#
        }
        let geometry = #"<a:xfrm><a:off x="\#(emu(box.minX))" y="\#(emu(box.minY))"/><a:ext cx="\#(emu(box.width))" cy="\#(emu(box.height))"/></a:xfrm><a:prstGeom prst="\#(type)">\#(adjust)</a:prstGeom>"#
        var body = ""
        if text {
            let value = layer.attributedText, settings = layer.typography
            let alignment: String = switch settings.alignment { case .left: "l"; case .center: "ctr"; case .right: "r"; case .justified: "just" }
            let anchor: String = switch settings.resolvedVerticalAlignment { case .top: "t"; case .center: "ctr"; case .bottom: "b" }
            var spacing = ""
            if let percent = settings.lineHeightPercent { spacing = #"<a:lnSpc><a:spcPct val="\#(Int((percent*1000).rounded()))"/></a:lnSpc>"# }
            else if settings.lineHeight > 0 { spacing = #"<a:lnSpc><a:spcPts val="\#(Int((settings.lineHeight*points*100).rounded()))"/></a:lnSpc>"# }
            body = #"<p:txBody><a:bodyPr wrap="\#(layer.autoWidth == true ? "none" : "square")" lIns="0" rIns="0" tIns="0" bIns="0" anchor="\#(anchor)"/><a:lstStyle/>"#
            var location = 0
            for line in value.string.components(separatedBy: "\n") {
                let bullet = BulletParagraph(line)
                var margins = "", marker = ""
                if let bullet {
                    let base = layer.textAttributes()[.paragraphStyle] as? NSParagraphStyle ?? .default
                    let head = bullet.style(base: base, font: layer.font).headIndent
                    let start = CGFloat(bullet.level) * max(6, layer.fontSize * 1.25)
                    margins = #" marL="\#(Int((head * points * 12700).rounded()))" indent="\#(Int(((start - head) * points * 12700).rounded()))" lvl="\#(min(8, bullet.level))""#
                    marker = #"<a:buChar char="•"/>"#
                }
                body += #"<a:p><a:pPr algn="\#(alignment)"\#(margins)>\#(spacing)\#(marker)</a:pPr>"#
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
                    let kern = Int(((attrs[.kern] as? Double ?? 0) * points * 100).rounded())
                    let underline = (attrs[.underlineStyle] as? Int ?? 0) != 0 ? "sng" : "none"
                    let strike = (attrs[.strikethroughStyle] as? Int ?? 0) != 0 ? "sngStrike" : "noStrike"
                    let run = (value.string as NSString).substring(with: range)
                    body += #"<a:r><a:rPr sz="\#(size)" b="\#(bold ? 1 : 0)" i="\#(traits.contains(.italicFontMask) ? 1 : 0)" spc="\#(kern)" u="\#(underline)" strike="\#(strike)">\#(solid(ink.hex, ink.alphaComponent * (layer.textRuns == nil ? opacity : layer.opacity)))<a:latin typeface="\#(escaped(family))"/></a:rPr><a:t xml:space="preserve">\#(escaped(run))</a:t></a:r>"#
                }
                body += "</a:p>"
                location += length + 1
            }
            body += "</p:txBody>"
        }
        return #"<p:sp><p:nvSpPr><p:cNvPr id="\#(id)" name="\#(escaped(name))"/><p:cNvSpPr txBox="\#(text ? 1 : 0)"/><p:nvPr/></p:nvSpPr><p:spPr>\#(geometry)\#(fill)\#(outline)</p:spPr>\#(body)</p:sp>"#
    }
}
