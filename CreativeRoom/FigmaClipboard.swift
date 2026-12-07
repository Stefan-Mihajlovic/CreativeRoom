import AppKit
import CryptoKit
import UniformTypeIdentifiers

enum FigmaClipboard {
    typealias Object = FigmaKiwi.Object
    static let svg = NSPasteboard.PasteboardType(UTType.svg.identifier)
    static let externalTypes: [NSPasteboard.PasteboardType] = [.fileURL, .html, svg, .png, .tiff, .string]

    static func archive(in html: String) -> Data? {
        guard let start = html.range(of: "(figma)"),
              let end = html.range(of: "(/figma)", range: start.upperBound..<html.endIndex) else { return nil }
        let text = html[start.upperBound..<end.lowerBound]
        guard text.utf8.count <= FigmaKiwi.limit * 4 / 3 + 4 else { return nil }
        return Data(base64Encoded: String(text))
    }

    static func read(from pb: NSPasteboard) throws -> [Layer]? {
        let files = MediaImport.fileURLs(on: pb)
        if !files.isEmpty {
            var x: CGFloat = 0
            let layers = try files.filter { MediaImport.type($0)?.conforms(to: .image) == true }.map { url in
                var layer = try MediaImport.imageLayer(url)
                layer.x = x
                x += layer.width + 12
                return layer
            }
            return layers.isEmpty ? nil : layers
        }
        if let html = pb.string(forType: .html), let data = archive(in: html) {
            do { return try layers(from: FigmaKiwi.decode(data)) }
            catch {
                if let fallback = imageLayer(on: pb) { return [fallback] }
                throw error
            }
        }
        if let image = imageLayer(on: pb) { return [image] }
        return nil
    }

    private static func imageLayer(on pb: NSPasteboard) -> Layer? {
        let svgText = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let vector = pb.data(forType: svg) ?? svgText.flatMap { value in
            value.hasPrefix("<svg") || (value.hasPrefix("<?xml") && value.prefix(512).contains("<svg")) ? Data(value.utf8) : nil
        }
        guard let data = vector ?? pb.data(forType: .png) ?? pb.data(forType: .tiff),
              data.count <= FigmaKiwi.limit, let image = NSImage(data: data),
              image.size.width > 0, image.size.height > 0, max(image.size.width, image.size.height) <= 32768 else { return nil }
        return Layer(kind:.image, name:vector == nil ? "Image" : "SVG", x:0,y:0,width:image.size.width,height:image.size.height,paint:LayerPaint(image:data))
    }

    static func write(_ layers: [Layer], to pb: NSPasteboard) {
        let roots = Set(layers.filter { $0.parentID == nil }.map(\.id))
        guard let board = try? Artboard(layers:layers).exportArea(selection:roots) else { return }
        if let native = try? html(for: board.layers) {
            pb.setString(native, forType:.html)
            return
        } else if board.width * board.height <= 16_000_000, let bytes = try? BoardRenderer.png(board) {
            // Editor-only effects (including backdrop glass) need the composited selection.
            let image = Layer(kind:.image,name:board.name,x:0,y:0,width:board.width,height:board.height,
                              paint:LayerPaint(image:bytes))
            if let native = try? html(for:[image]) { pb.setString(native, forType:.html) }
            pb.setData(bytes, forType:.png)
            return
        }
        if let data = try? SVGExport.data(for: board), let text = String(data:data, encoding:.utf8) {
            pb.setData(data, forType:svg)
            pb.setString(text, forType:.string)
        }
    }

    private static func id(_ obj: Object?) -> String? {
        guard let session = obj?["sessionID"] as? Int, let local = obj?["localID"] as? Int else { return nil }
        return "\(session):\(local)"
    }
    private static func matrix(_ obj: Object?) -> CGAffineTransform {
        CGAffineTransform(a:obj.number("m00",1), b:obj.number("m10"), c:obj.number("m01"), d:obj.number("m11",1),
                          tx:obj.number("m02"), ty:obj.number("m12"))
    }
    private static func matrixObject(_ m: CGAffineTransform) -> Object {
        ["m00":m.a,"m01":m.c,"m02":m.tx,"m10":m.b,"m11":m.d,"m12":m.ty]
    }
    private static func hex(_ color: Object?) -> String {
        ["r","g","b"].map { String(format:"%02X",Int((min(1,max(0,color.number($0))) * 255).rounded())) }.joined()
    }
    private static func color(_ hex: String, alpha: Double) -> Object {
        let rgb = UInt32(hex,radix:16) ?? 0
        return ["r":Double(rgb >> 16 & 255)/255,"g":Double(rgb >> 8 & 255)/255,"b":Double(rgb & 255)/255,"a":alpha]
    }

    static func layers(from message: Object) throws -> [Layer] {
        guard message["type"] as? String == "NODE_CHANGES", let nodes = message["nodeChanges"] as? [Object],
              nodes.count <= 30_000 else { throw FigmaKiwi.Failure.unsupported }
        let blobs = (message["blobs"] as? [Object] ?? []).map { $0["bytes"] as? Data }
        var lookup: [String:Object] = [:], children: [String:[String]] = [:]
        var pages: [String] = []
        for node in nodes {
            guard let key = id(node["guid"] as? Object), lookup.updateValue(node,forKey:key) == nil else { throw FigmaKiwi.Failure.invalid }
            if let parent = (node["parentIndex"] as? Object)?["guid"] as? Object, let keyOfParent = id(parent) {
                children[keyOfParent, default:[]].append(key)
            }
            if node["type"] as? String == "CANVAS", node["internalOnly"] as? Bool != true { pages.append(key) }
        }
        for key in Array(children.keys) {
            children[key]?.sort {
                let a = (lookup[$0]?["parentIndex"] as? Object)?["position"] as? String ?? ""
                let b = (lookup[$1]?["parentIndex"] as? Object)?["position"] as? String ?? ""
                return a.utf8.lexicographicallyPrecedes(b.utf8)
            }
        }
        var result: [Layer] = [], visited = Set<String>()
        func visit(_ key: String, parent: UUID?, basis: CGAffineTransform, origin: CGPoint, depth: Int) throws {
            guard depth < 100, visited.insert(key).inserted, let n = lookup[key] else { throw FigmaKiwi.Failure.invalid }
            let kind: ShapeKind
            let type = n["type"] as? String ?? ""
            switch type {
            case "RECTANGLE","ROUNDED_RECTANGLE": kind = .rectangle
            case "ELLIPSE": kind = .ellipse
            case "TEXT": kind = .text
            case "LINE": kind = .line
            case "REGULAR_POLYGON": kind = .polygon
            case "STAR": kind = .star
            case "VECTOR": kind = .pen
            case "GROUP","FRAME","SECTION","SYMBOL","INSTANCE","BOOLEAN_OPERATION": kind = .frame
            default: throw FigmaKiwi.Failure.unsupported
            }
            let size = n["size"] as? Object
            let w = size.number("x"), h = size.number("y")
            var m = matrix(n["transform"] as? Object).concatenating(basis)
            let angle = -atan2(m.b, m.a)*180 / .pi
            // Strip orthogonal orientation about the center; children inherit it from the frame.
            let determinant = m.a*m.d-m.b*m.c
            let mirrored = determinant < 0
            let rigid = abs(determinant) > 1e-12 && abs(m.a*m.c+m.b*m.d) < 0.00001
            if rigid && (mirrored || abs(angle) > 1e-9) {
                let center = CGPoint(x:w/2,y:h/2).applying(m)
                let orientation = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: -angle * .pi / 180)
                    .scaledBy(x: 1, y: mirrored ? -1 : 1).translatedBy(x: -center.x, y: -center.y)
                m = m.concatenating(orientation.inverted())
            }
            let rect = CGRect(x:0,y:0,width:w,height:h).applying(m).standardized
            guard [rect.minX,rect.minY,rect.width,rect.height].allSatisfy({ $0.isFinite && abs($0) < 1e9 }) else { throw FigmaKiwi.Failure.invalid }
            var layer = Layer(kind:kind,name:n["name"] as? String ?? type.capitalized,x:rect.minX-origin.x,y:rect.minY-origin.y,
                              width:max(0.01,rect.width),height:max(0.01,rect.height))
            if rigid { layer.setAngle(angle); layer.flippedY = mirrored ? true : nil }
            layer.parentID = parent
            layer.opacity = n.number("opacity",1)
            layer.visible = n["visible"] as? Bool ?? true
            layer.locked = n["locked"] as? Bool ?? false
            layer.corner = n.number("cornerRadius")
            if n["rectangleCornerRadiiIndependent"] as? Bool == true {
                layer.cornerRadii = CornerRadii(topLeft: n.number("rectangleTopLeftCornerRadius"),
                                                topRight: n.number("rectangleTopRightCornerRadius"),
                                                bottomRight: n.number("rectangleBottomRightCornerRadius"),
                                                bottomLeft: n.number("rectangleBottomLeftCornerRadius"))
            }
            layer.sides = n["count"] as? Int
            let fills = try (n["fillPaints"] as? [Object] ?? []).map { try paint($0, blobs:blobs) }
            layer.setFills(fills)
            if kind == .rectangle && fills.contains(where: { $0.kind == .image }) { layer.kind = .image }
            let position = (n["strokeAlign"] as? String ?? "CENTER").lowercased()
            let strokes = try (n["strokePaints"] as? [Object] ?? []).map {
                LayerStroke(paint:try paint($0, blobs:blobs),width:n.number("strokeWeight",1), position:StrokePosition(rawValue:position) ?? .center)
            }
            layer.setStrokes(strokes)
            if kind == .frame {
                layer.isGroup = type == "GROUP" || type == "BOOLEAN_OPERATION"
                layer.isSection = type == "SECTION"
                layer.clipsContent = layer.isGroup != true && n["frameMaskDisabled"] as? Bool != true
                layer.frameFill = !fills.isEmpty
            }
            if kind == .text {
                switch n["textAutoResize"] as? String {
                case "WIDTH_AND_HEIGHT": layer.textResizing = .autoWidth
                case "HEIGHT": layer.textResizing = .autoHeight
                default: layer.textResizing = .fixed
                }
                layer.text = (n["textData"] as? Object)?["characters"] as? String ?? ""
                layer.fontSize = max(1,n.number("fontSize",12))
                let font = n["fontName"] as? Object
                layer.fontName = (font?["postscript"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? font?["family"] as? String
                layer.bold = (font?["style"] as? String)?.localizedCaseInsensitiveContains("bold") == true
                layer.typeSettings = TypeSettings(alignment:TextAlignmentChoice(rawValue:(n["textAlignHorizontal"] as? String ?? "LEFT").lowercased()) ?? .left,
                    verticalAlignment: VerticalTextAlignment(rawValue: (n["textAlignVertical"] as? String ?? "TOP").lowercased()) ?? .top)
            }
            if kind == .pen {
                let vector = n["vectorData"] as? Object, normalized = vector?["normalizedSize"] as? Object
                guard let i = vector?["vectorNetworkBlob"] as? Int, blobs.indices.contains(i), let data = blobs[i] else { throw FigmaKiwi.Failure.unsupported }
                let paths = try FigmaVector.contours(data,size:CGSize(width:normalized.number("x",w),height:normalized.number("y",h)))
                func placed(_ p: CGPoint) -> CGPoint {
                    let world = CGPoint(x:p.x*w,y:p.y*h).applying(m)
                    return CGPoint(x:(world.x-rect.minX)/layer.width,y:(world.y-rect.minY)/layer.height)
                }
                layer.contours = paths.map { path in
                    VectorContour(start:placed(path.start), edges:path.edges.map {
                        .init(to:placed($0.to),control1:placed($0.control1),control2:placed($0.control2))
                    }, closed:path.closed)
                }
                layer.closedPath = paths.contains(where: \.closed)
            } else if kind == .line {
                let a = CGPoint.zero.applying(m), b = CGPoint(x:w,y:0).applying(m)
                layer.points = [a,b].map { CGPoint(x:($0.x-rect.minX)/layer.width,y:($0.y-rect.minY)/layer.height) }
            }
            result.append(layer)
            if kind == .frame {
                for child in children[key] ?? [] { try visit(child,parent:layer.id,basis:m,origin:rect.origin,depth:depth+1) }
            }
        }
        let selected = (message["clipboardSelectionRegions"] as? [Object] ?? []).flatMap { ($0["nodes"] as? [Object] ?? []).compactMap(id) }
        let roots = pages.flatMap { children[$0] ?? [] }
        let selectedSet = Set(selected), rootSet = Set(roots)
        let candidates = selected.isEmpty ? roots : roots.filter(selectedSet.contains) + selected.filter { !rootSet.contains($0) }
        for root in candidates where !visited.contains(root) { try visit(root,parent:nil,basis:.identity,origin:.zero,depth:0) }
        guard !result.isEmpty, Artboard.validLayers(result) else { throw FigmaKiwi.Failure.unsupported }
        return result
    }

    private static let gradients: [String:PaintKind] = ["GRADIENT_LINEAR":.linear,"GRADIENT_RADIAL":.radial,"GRADIENT_ANGULAR":.angular,"GRADIENT_DIAMOND":.diamond]
    private static func paint(_ obj: Object, blobs: [Data?]) throws -> LayerPaint {
        let type = obj["type"] as? String ?? "SOLID"
        let color = obj["color"] as? Object
        var p = LayerPaint(hex(color))
        if type == "IMAGE" {
            let refs = [obj["image"], obj["imageThumbnail"]].compactMap { $0 as? Object }
            guard let bytes = refs.compactMap({ ref -> Data? in
                guard let i = ref["dataBlob"] as? Int, blobs.indices.contains(i) else { return nil }
                return blobs[i]
            }).first else { throw FigmaKiwi.Failure.unsupported }
            p = LayerPaint(image:bytes,stretch:obj["imageScaleMode"] as? String == "STRETCH")
        } else if let kind = gradients[type] {
            p.kind = kind
            p.stops = (obj["stops"] as? [Object] ?? []).map { stop in
                let c = stop["color"] as? Object
                return ColorStop(hex:hex(c), position:stop.number("position"),alpha:c.number("a",1))
            }
            let inv = matrix(obj["transform"] as? Object).inverted()
            let a = CGPoint(x:kind == .linear ? 0 : 0.5,y:0.5).applying(inv)
            let b = CGPoint(x:1,y:0.5).applying(inv)
            p.moveGradientHandle(.start,to:a)
            p.moveGradientHandle(.end,to:b)
            if kind != .linear { p.moveGradientHandle(.width,to:CGPoint(x:0.5,y:1).applying(inv)) }
        } else if type != "SOLID" { throw FigmaKiwi.Failure.unsupported }
        p.hidden = obj["visible"] as? Bool == false
        p.opacity = obj.number("opacity",1) * (type == "SOLID" ? color.number("a",1) : 1)
        p.blend = PaintBlend.allCases.first { $0.css == (obj["blendMode"] as? String ?? "").lowercased().replacingOccurrences(of:"_",with:"-") }
        return p
    }

    private static func encodePaint(_ p: LayerPaint, blobs: inout [Object]) throws -> Object {
        var paint: Object = ["visible":p.hidden != true,"opacity":p.opacity ?? 1,"blendMode":(p.blend ?? .normal).css.uppercased().replacingOccurrences(of:"-",with:"_")]
        guard let first = p.stops.first else { throw FigmaKiwi.Failure.invalid }
        if p.kind == .solid {
            paint["type"] = "SOLID"
            paint["color"] = color(first.hex,alpha:first.alpha)
        } else if p.kind == .image, let bytes = p.imageData {
            guard p.imagePlacement == nil else { throw FigmaKiwi.Failure.unsupported }
            paint["type"] = "IMAGE"
            paint["imageScaleMode"] = p.stretchImage == true ? "STRETCH" : "FILL"
            paint["image"] = ["hash":Data(Insecure.SHA1.hash(data:bytes)), "dataBlob":blobs.count] as Object
            blobs.append(["bytes":bytes])
        } else if let type = gradients.first(where: { $0.value == p.kind })?.key {
            paint["type"] = type
            paint["stops"] = p.sorted.map { ["position":$0.position,"color":color($0.hex,alpha:$0.alpha)] as Object }
            let a = p.gradientPoint(.start), b = p.gradientPoint(.end)
            let dx = b.x-a.x, dy = b.y-a.y
            let factor: Double = p.kind == .linear ? 1 : 2
            let x = CGPoint(x:dx*factor,y:dy*factor)
            let y = CGPoint(x:-x.y*(p.radialAspect ?? 1),y:x.x*(p.radialAspect ?? 1))
            let startX: Double = p.kind == .linear ? 0 : 0.5
            let forward = CGAffineTransform(a:x.x,b:x.y,c:y.x,d:y.y,tx:a.x-startX*x.x-0.5*y.x,ty:a.y-startX*x.y-0.5*y.y)
            paint["transform"] = matrixObject(forward.inverted())
        } else { throw FigmaKiwi.Failure.unsupported }
        return paint
    }

    static func html(for layers: [Layer]) throws -> String {
        func guid(_ local: Int) -> Object { ["sessionID":0,"localID":local] }
        let ids = Dictionary(uniqueKeysWithValues: layers.enumerated().map { ($0.element.id,$0.offset+2) })
        let pasteID = Int.random(in:1...Int(Int32.max))
        var blobs: [Object] = []
        var nodes: [Object] = [["guid":guid(0),"phase":"CREATED","type":"DOCUMENT","name":"Document"],
                               ["guid":guid(1),"phase":"CREATED","type":"CANVAS","name":"Page","parentIndex":["guid":guid(0),"position":"!"] as Object]]
        for (index,l) in layers.enumerated() {
            let type: String
            switch l.kind {
            case .frame: type = l.isGroup == true ? "GROUP" : l.isSection == true ? "SECTION" : "FRAME"
            case .rectangle,.image: type = "RECTANGLE"
            case .ellipse: type = "ELLIPSE"
            case .text: type = "TEXT"
            case .line,.arrow,.polygon,.star,.pencil,.pen: type = "VECTOR"
            case .video: throw FigmaKiwi.Failure.unsupported
            }
            guard l.effects?.contains(where: \.enabled) != true else { throw FigmaKiwi.Failure.unsupported }
            var n: Object = ["guid":guid(index+2),"phase":"CREATED","type":type,"name":l.name,
                             "parentIndex":["guid":guid(l.parentID.flatMap { ids[$0] } ?? 1),"position":String(format:"!%08X",index)] as Object,
                             "visible":l.visible,"locked":l.locked,"opacity":l.opacity,"size":["x":l.width,"y":l.height],
                             "transform":matrixObject(l.turn.translatedBy(x:l.x,y:l.y)), "cornerRadius":l.corner]
            if let r = l.cornerRadii {
                n["rectangleCornerRadiiIndependent"] = true
                n["rectangleTopLeftCornerRadius"] = r.topLeft; n["rectangleTopRightCornerRadius"] = r.topRight
                n["rectangleBottomLeftCornerRadius"] = r.bottomLeft; n["rectangleBottomRightCornerRadius"] = r.bottomRight
            }
            if type == "VECTOR" {
                n["vectorData"] = ["vectorNetworkBlob":blobs.count, "normalizedSize":["x":l.width,"y":l.height]] as Object
                blobs.append(["bytes":FigmaVector.blob(for:l)])
            }
            let fills = (l.kind == .frame && l.frameFill == false) || !l.hasClosedOutline ? [] : l.fillStack
            n["fillPaints"] = try fills.map { try encodePaint($0,blobs:&blobs) }
            if l.kind == .frame { n["frameMaskDisabled"] = l.clipsContent == false }
            if let s = l.strokeStack.first {
                guard l.strokeStack.allSatisfy({ $0.width == s.width && $0.position == s.position && $0.pattern == .solid && $0.sides == nil && $0.profile == .uniform }) else { throw FigmaKiwi.Failure.unsupported }
                n["strokeWeight"] = s.width
                n["strokeAlign"] = s.position.rawValue.uppercased()
                n["strokePaints"] = try l.strokeStack.map { stroke in
                    var paint = try encodePaint(stroke.paint,blobs:&blobs)
                    if !stroke.visible { paint["visible"] = false }
                    return paint
                }
            }
            if l.kind == .text {
                let font = l.font
                switch l.textResizing {
                case .autoWidth: n["textAutoResize"] = "WIDTH_AND_HEIGHT"
                case .autoHeight: n["textAutoResize"] = "HEIGHT"
                case .fixed: n["textAutoResize"] = "NONE"
                }
                n["textData"] = ["characters":l.text]
                n["fontName"] = ["family":font.familyName ?? "Helvetica Neue","style":l.bold ? "Bold" : "Regular","postscript":font.fontName]
                n["fontSize"] = l.fontSize
                n["textAlignHorizontal"] = l.typography.alignment.rawValue.uppercased()
                n["textAlignVertical"] = l.typography.resolvedVerticalAlignment.rawValue.uppercased()
            }
            nodes.append(n)
        }
        let region: Object = ["parent":guid(1),"nodes":layers.filter { $0.parentID == nil }.compactMap { ids[$0.id].map(guid) },"focusType":"NONE"]
        let key = "CreativeRoom"
        let message: Object = ["type":"NODE_CHANGES","sessionID":0,"ackID":0,"pasteID":pasteID,"pasteFileKey":key,
                               "pastePageId":guid(1),"pasteEditorType":"DESIGN","nodeChanges":nodes,"blobs":blobs,
                               "clipboardSelectionRegions":[region],"isCut":false]
        let data = try FigmaKiwi.encode(message)
        let meta = try JSONSerialization.data(withJSONObject:["fileKey":key,"pasteID":pasteID,"dataType":"scene"])
        return "<meta charset=\"utf-8\"><span data-metadata=\"<!--(figmeta)\(meta.base64EncodedString())(/figmeta)-->\"></span><span data-buffer=\"<!--(figma)\(data.base64EncodedString())(/figma)-->\"></span>"
    }
}

private extension Optional where Wrapped == FigmaKiwi.Object {
    func number(_ key: String, _ fallback: Double = 0) -> Double { (self?[key] as? NSNumber)?.doubleValue ?? fallback }
}
private extension Dictionary where Key == String, Value == Any {
    func number(_ key: String, _ fallback: Double = 0) -> Double { (self[key] as? NSNumber)?.doubleValue ?? fallback }
}
