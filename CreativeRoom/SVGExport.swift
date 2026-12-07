import AppKit

enum SVGExport {
    static func data(for board: Artboard) throws -> Data {
        let root = element("svg", ["xmlns":"http://www.w3.org/2000/svg", "xmlns:xlink":"http://www.w3.org/1999/xlink",
            "width":n(board.width), "height":n(board.height), "viewBox":"0 0 \(n(board.width)) \(n(board.height))"])
        if board.layers.contains(where: { $0.effects?.contains { $0.enabled && $0.kind.usesBackdrop } == true }) {
            // A backdrop reads already composited siblings. Preserve its appearance in standalone SVG viewers.
            root.addChild(try raster(board, at: .zero))
            return XMLDocument(rootElement: root).xmlData(options: .nodePrettyPrint)
        }
        let definitions = element("defs", [:])
        root.addChild(definitions)
        if board.transparent != true { root.addChild(element("rect", ["width":"100%", "height":"100%", "fill":color(board.background)])) }
        let children = Dictionary(grouping: resolvedBooleanLayers(board.layers), by: \.parentID)
        func append(_ layer: Layer, to parent: XMLElement) throws {
            guard layer.visible else { return }
            let group = element("g", ["id":"layer-\(layer.id.uuidString)", "opacity":n(layer.opacity)])
            group.addChild(XMLElement(name:"title",stringValue:layer.name))
            if layer.effects?.contains(where: \.enabled) == true {
                let area = EffectRenderer.visualBounds(layer, children: children).integral
                var root = layer
                root.parentID = nil
                root.x -= area.minX
                root.y -= area.minY
                var branch = [root]
                func collect(_ id: UUID) {
                    for child in children[id] ?? [] { branch.append(child); collect(child.id) }
                }
                collect(layer.id)
                let art = Artboard(width: area.width, height: area.height, transparent: true, layers: branch)
                let image = try raster(art, at: area.origin)
                group.attribute(forName: "opacity")?.stringValue = "1"
                group.addChild(image)
                parent.addChild(group)
                return
            }
            if layer.flippedX == true || layer.flippedY == true {
                let t = layer.turn
                let values = [t.a, t.b, t.c, t.d, t.tx, t.ty].map { n($0) }.joined(separator: " ")
                group.addAttribute(XMLNode.attribute(withName: "transform", stringValue: "matrix(" + values + ")") as! XMLNode)
            } else if layer.angle != 0 {
                group.addAttribute(XMLNode.attribute(withName: "transform", stringValue: "rotate("+n(-layer.angle)+" "+n(layer.rect.midX)+" "+n(layer.rect.midY)+")") as! XMLNode)
            }
            let fill = try paintReference(layer, definitions: definitions)
            if layer.booleanOperation != nil {
                group.addChild(element("path",["d":dataString(layer.path().cgPath),"fill":fill]))
            } else if layer.kind == .frame {
                let container = element("svg", ["x":n(layer.x),"y":n(layer.y),"width":n(layer.width),"height":n(layer.height),
                    "overflow":layer.clipsContent == false ? "visible" : "hidden"])
                let bounds = CGRect(origin: .zero, size: layer.rect.size)
                if layer.frameFill != false {
                    container.addChild(roundedBox(layer, bounds, ["fill": fill]))
                }
                var content = container
                if layer.hasRoundedCorners && layer.clipsContent != false {
                    let id = "clip-" + layer.id.uuidString
                    let clip = element("clipPath", ["id": id, "clipPathUnits": "userSpaceOnUse"])
                    clip.addChild(roundedBox(layer, bounds, [:]))
                    definitions.addChild(clip)
                    content = element("g", ["clip-path": "url(#" + id + ")"])
                    container.addChild(content)
                }
                let members = children[layer.id] ?? []
                if let mode = layer.maskMode, let mask = members.first {
                    let id = "mask-" + layer.id.uuidString
                    if mode == .vector {
                        let clip = element("clipPath",["id":id,"clipPathUnits":"userSpaceOnUse"])
                        var t = mask.turn
                        clip.addChild(element("path",["d":dataString(mask.path().cgPath.copy(using:&t)!)]))
                        definitions.addChild(clip)
                        let clipped = element("g",["clip-path":"url(#"+id+")"])
                        content.addChild(clipped); content = clipped
                    } else {
                        let maskNode = element("mask",["id":id,"maskUnits":"userSpaceOnUse","x":"0","y":"0","width":n(layer.width),"height":n(layer.height),"style":"mask-type:alpha"])
                        try append(mask,to:maskNode); definitions.addChild(maskNode)
                        let masked = element("g",["mask":"url(#"+id+")"])
                        content.addChild(masked); content = masked
                    }
                    for child in members.dropFirst() { try append(child,to:content) }
                } else { for child in members { try append(child,to:content) } }
                group.addChild(container)
            } else {
                var shapeLayer = layer
                if layer.strokes != nil || (layer.kind == .pencil && layer.noFill == true) { shapeLayer.strokeWidth = 0 }
                let node = try shape(shapeLayer, fill: fill, definitions: definitions)
                if (layer.kind == .video || (layer.kind == .image && layer.imageData != nil)) && layer.hasRoundedCorners {
                    let id = "media-clip-" + layer.id.uuidString
                    let clip = element("clipPath", ["id":id, "clipPathUnits":"userSpaceOnUse"])
                    clip.addChild(element("path", ["d":dataString(layer.path().cgPath)]))
                    definitions.addChild(clip)
                    let clipped = element("g", ["clip-path":"url(#" + id + ")"])
                    clipped.addChild(node)
                    group.addChild(clipped)
                } else {
                    group.addChild(node)
                }
            }
            for stroke in layer.strokes ?? [] where stroke.visible && stroke.maxWidth > 0 {
                let path = layer.strokeOutline(stroke)
                guard !path.isEmpty else { continue }
                var bounds = layer
                bounds.width = path.boundingBoxOfPath.width
                bounds.height = path.boundingBoxOfPath.height
                let ref = try paintReference(stroke.paint, layer:bounds, id:"stroke-"+layer.id.uuidString+"-"+stroke.id.uuidString, definitions:definitions)
                group.addChild(element("path", ["d":dataString(path),"fill":ref,"opacity":n(stroke.paint.opacity ?? 1),
                                               "style":"mix-blend-mode:"+(stroke.paint.blend ?? .normal).css]))
            }
            parent.addChild(group)
        }
        for layer in children[nil] ?? [] { try append(layer,to:root) }
        return XMLDocument(rootElement:root).xmlData(options:.nodePrettyPrint)
    }

    private static func dataString(_ path: CGPath) -> String {
        var commands = [String]()
        path.applyWithBlock { ptr in
            let e = ptr.pointee
            let (cmd,count): (String,Int)
            switch e.type {
            case .moveToPoint: (cmd,count) = ("M",1)
            case .addLineToPoint: (cmd,count) = ("L",1)
            case .addQuadCurveToPoint: (cmd,count) = ("Q",2)
            case .addCurveToPoint: (cmd,count) = ("C",3)
            case .closeSubpath: (cmd,count) = ("Z",0)
            @unknown default: return
            }
            commands.append(([cmd] + (0..<count).map { n(e.points[$0].x)+" "+n(e.points[$0].y) }).joined(separator:" "))
        }
        return commands.joined(separator:" ")
    }

    private static func raster(_ board: Artboard, at origin: CGPoint) throws -> XMLElement {
        let png = try BoardRenderer.png(board)
        return element("image", ["x": n(origin.x), "y": n(origin.y), "width": n(board.width), "height": n(board.height),
                                 "xlink:href": "data:image/png;base64," + png.base64EncodedString()])
    }

    private static func paintReference(_ layer: Layer, definitions: XMLElement) throws -> String {
        if layer.noFill == true { return "none" }
        guard let paint = layer.paint else { return color(layer.fill) }
        let baseID = "paint-" + layer.id.uuidString
        let stack = ([paint] + (layer.extraFills ?? [])).filter { $0.hidden != true }
        guard let first = stack.first else { return "none" }
        if stack.count == 1 && (first.opacity ?? 1) == 1 {
            return try paintReference(first, layer: layer, id: baseID, definitions: definitions)
        }
        let pattern = element("pattern", ["id":baseID, "width":"1", "height":"1", "patternUnits":"objectBoundingBox",
            "viewBox":"0 0 " + n(layer.width) + " " + n(layer.height), "preserveAspectRatio":"none"])
        var local = layer
        local.x = 0; local.y = 0
        for (index, fill) in stack.enumerated() {
            let reference = try paintReference(fill, layer: local, id: baseID+"-"+String(index), definitions: definitions)
            pattern.addChild(element("rect", ["width": n(layer.width), "height": n(layer.height), "fill": reference,
                "opacity":n(fill.opacity ?? 1), "style":"mix-blend-mode:" + (fill.blend ?? .normal).css]))
        }
        definitions.addChild(pattern)
        return "url(#" + baseID + ")"
    }

    private static func paintReference(_ paint: LayerPaint, layer: Layer, id: String, definitions: XMLElement) throws -> String {
        guard let first = paint.stops.first else { return color(layer.fill) }
        if paint.kind == .solid && first.alpha == 1 { return color(first.hex) }
        let node: XMLElement
        if paint.kind == .image {
            guard let data = paint.imageData else { throw CocoaError(.fileWriteUnknown) }
            node = element("pattern", ["id":id, "width":"1", "height":"1", "patternUnits":"objectBoundingBox",
                "viewBox":"0 0 " + n(layer.width) + " " + n(layer.height), "preserveAspectRatio":"none"])
            guard let image = paint.renderedImage else { throw CocoaError(.fileReadCorruptFile) }
            let payload: Data
            if paint.adjustments != nil {
                guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let png = NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                payload = png
            } else { payload = data }
            let rect = paint.imageRect(in: CGRect(x: 0, y: 0, width: layer.width, height: layer.height), imageSize: image.size)
            node.addChild(element("image", ["x": n(rect.minX), "y": n(rect.minY), "width": n(rect.width), "height": n(rect.height),
                "preserveAspectRatio":"none",
                "xlink:href":try imageURL(payload)]))
        } else if [.solid,.linear,.radial].contains(paint.kind) {
            if paint.kind == .radial {
                node = element("radialGradient", ["id":id, "cx":"0", "cy":"0", "r":n(paint.length/2),
                    "gradientTransform":"translate(\(n(paint.centerX)) \(n(paint.centerY))) rotate(\(n(paint.angle))) scale(1 \(n(paint.radialAspect ?? 1)))"])
            } else {
                let (start,end) = paint.endpoints
                node = element("linearGradient", ["id":id, "x1":n(start.x), "y1":n(start.y), "x2":n(end.x), "y2":n(end.y)])
            }
            for stop in paint.kind == .solid ? [first] : paint.sorted {
                node.addChild(element("stop", ["offset": n(stop.position), "stop-color": color(stop.hex), "stop-opacity": n(stop.alpha)]))
            }
        } else {
            guard let tile = paint.sampleBitmap(), let png = NSBitmapImageRep(cgImage: tile).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            let repeatTile = paint.kind == .pattern
            let length = repeatTile ? n(paint.pitch) : "1"
            node = element("pattern", ["id":id, "patternUnits": repeatTile ? "userSpaceOnUse" : "objectBoundingBox",
                "x":repeatTile ? n(layer.kind == .frame ? 0 : layer.x) : "0",
                "y":repeatTile ? n(layer.kind == .frame ? 0 : layer.y) : "0",
                "width":length,"height":length,"viewBox":"0 0 1 1","preserveAspectRatio":"none"])
            node.addChild(element("image", ["width":"1","height":"1","preserveAspectRatio":"none",
                "xlink:href":"data:image/png;base64," + png.base64EncodedString()]))
        }
        definitions.addChild(node)
        return "url(#" + id + ")"
    }
    private static func imageURL(_ data: Data) throws -> String {
        guard let original = BoardRenderer.cachedImage(data:data), let tiff = original.tiffRepresentation,
              let rep = NSBitmapImageRep(data:tiff), let png = rep.representation(using:.png,properties:[:])
        else { throw CocoaError(.fileWriteUnknown) }
        return "data:image/png;base64," + png.base64EncodedString()
    }

    private static func n(_ value: Double) -> String { String(value) }
    private static func color(_ hex: String) -> String { "#" + NSColor(hex:hex).hex }
    private static func cssWeight(_ font: NSFont) -> Double {
        let weights = [100,100,200,300,300,400,500,500,600,700,800,800,900,900,900,900]
        return Double(weights[min(weights.count - 1, max(0, NSFontManager.shared.weight(of: font)))])
    }

    private static func element(_ name: String, _ attributes: [String:String]) -> XMLElement {
        let node = XMLElement(name:name)
        node.setAttributesWith(attributes)
        return node
    }

    private static func roundedBox(_ layer: Layer, _ bounds: CGRect, _ attributes: [String:String]) -> XMLElement {
        var fields = attributes
        if let radius = layer.resolvedCorners.uniform {
            fields["x"] = n(bounds.minX); fields["y"] = n(bounds.minY)
            fields["width"] = n(bounds.width); fields["height"] = n(bounds.height)
            fields["rx"] = n(max(0, min(radius, bounds.width / 2, bounds.height / 2)))
            return element("rect", fields)
        }
        fields["d"] = dataString(layer.resolvedCorners.path(in: bounds).cgPath)
        return element("path", fields)
    }

    private static func shape(_ layer: Layer, fill: String, definitions: XMLElement) throws -> XMLElement {
        var frame = ["x":n(layer.x),"y":n(layer.y),"width":n(layer.width),"height":n(layer.height)]
        var paint = ["fill":fill,"stroke":color(layer.stroke),"stroke-width":n(layer.strokeWidth)]
        switch layer.kind {
        case .image where layer.imageData == nil, .frame, .rectangle:
            return roundedBox(layer, layer.rect, paint)
        case .polygon, .star, .line, .arrow:
            var commands: [String] = []
            for contour in layer.shapeContours {
                for (index, point) in contour.enumerated() {
                    commands.append((index == 0 ? "M " : "L ") + n(point.x) + " " + n(point.y))
                }
                if layer.hasClosedOutline { commands.append("Z") }
            }
            if !layer.hasClosedOutline { paint["fill"] = "none" }
            paint["stroke-linejoin"] = "round"
            paint["stroke-linecap"] = "round"
            paint["d"] = commands.joined(separator: " ")
            return element("path", paint)
        case .ellipse:
            paint["cx"] = n(layer.rect.midX)
            paint["cy"] = n(layer.rect.midY)
            paint["rx"] = n(layer.width/2)
            paint["ry"] = n(layer.height/2)
            return element("ellipse",paint)
        case .pen:
            if layer.closedPath != true { paint["fill"] = "none" }
            paint["d"] = dataString(layer.path().cgPath)
            paint["stroke-linecap"] = "round"
            paint["stroke-linejoin"] = "round"
            if let regions = layer.vectorFillPaths {
                let group = element("g", [:])
                for (i, region) in regions.enumerated() {
                    let ref = try region.paint.map { try paintReference($0, layer:layer, id:"region-"+layer.id.uuidString+"-"+String(i), definitions:definitions) } ?? fill
                    group.addChild(element("path", ["fill":ref, "opacity":n(region.paint?.opacity ?? 1), "d":dataString(region.path.cgPath)]))
                }
                paint["fill"] = "none"
                if layer.strokeWidth > 0 { group.addChild(element("path", paint)) }
                return group
            }
            return element("path",paint)
        case .pencil:
            let points = layer.points.map { "\(n(layer.x+$0.x*layer.width)),\(n(layer.y+$0.y*layer.height))" }.joined(separator:" ")
            return element("polyline",["points":points, "fill":"none","stroke":fill,
                "stroke-width":n(layer.strokeWidth),"stroke-linecap":"round","stroke-linejoin":"round"])
        case .image, .video:
            guard let data = layer.imageData else { throw CocoaError(.fileWriteUnknown) }
            frame["preserveAspectRatio"] = "none"
            frame["xlink:href"] = try imageURL(data)
            return element("image",frame)
        case .text:
            let content = layer.textDrawingRect
            let textSize = content.size
            frame["y"] = n(content.minY)
            frame["height"] = n(textSize.height)
            if layer.resolvedLineHeight > 0 { frame["overflow"] = "visible" }
            let clip = element("svg",frame)
            let font = layer.font
            let text = NSTextStorage(attributedString:layer.attributedText)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size:textSize)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            text.addLayoutManager(layout)
            layout.ensureLayout(for:container)
            layout.enumerateLineFragments(forGlyphRange:layout.glyphRange(for:container)) { fragment,_,_,range,_ in
                let chars = layout.characterRange(forGlyphRange:range,actualGlyphRange:nil)
                let line = (layer.text as NSString).substring(with:chars).trimmingCharacters(in:.newlines)
                guard !line.isEmpty else { return }
                let baseline = layout.location(forGlyphAt:range.location)
                let node = element("text",["x":n(fragment.minX+baseline.x),"y":n(fragment.minY+baseline.y),
                    "font-family":layer.fontName.flatMap { _ in font.familyName } ?? "-apple-system, BlinkMacSystemFont, Helvetica Neue, sans-serif",
                    "font-size":n(layer.fontSize),"font-weight":n(layer.typography.weight ?? cssWeight(font)),
                    "font-style":NSFontManager.shared.traits(of:font).contains(.italicFontMask) ? "italic" : "normal",
                    "letter-spacing":n(layer.typography.tracking),"fill":fill,
                    "xml:space":"preserve"])
                if layer.textRuns == nil { node.stringValue = line }
                else {
                    text.enumerateAttributes(in:chars) { attributes,range,_ in
                        let segment = (layer.text as NSString).substring(with:range).trimmingCharacters(in:.newlines)
                        guard !segment.isEmpty else { return }
                        let runFont = attributes[.font] as? NSFont ?? font
                        let decorations = [(attributes[.underlineStyle] as? Int ?? 0) != 0 ? "underline" : "",(attributes[.strikethroughStyle] as? Int ?? 0) != 0 ? "line-through" : ""].filter { !$0.isEmpty }.joined(separator:" ")
                        let span = element("tspan",["font-family":runFont.familyName ?? "sans-serif","font-size":n(runFont.pointSize),"font-weight":n(cssWeight(runFont)),
                            "font-style":NSFontManager.shared.traits(of:runFont).contains(.italicFontMask) ? "italic" : "normal",
                            "fill":color((attributes[.foregroundColor] as? NSColor)?.hex ?? layer.fill),
                            "letter-spacing":n(attributes[.kern] as? Double ?? 0),"text-decoration":decorations.isEmpty ? "none" : decorations])
                        if let ink = attributes[.foregroundColor] as? NSColor, ink.alphaComponent < 1 {
                            span.addAttribute(XMLNode.attribute(withName: "fill-opacity", stringValue: n(ink.alphaComponent)) as! XMLNode)
                        }
                        span.stringValue = segment; node.addChild(span)
                    }
                }
                clip.addChild(node)
            }
            return clip
        }
    }
}
