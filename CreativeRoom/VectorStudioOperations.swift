import AppKit
import Vision
import CoreText

/// Operations expand to ordinary editable paths, so undo, SVG/PDF and collaboration
/// share the same geometry instead of relying on editor-only effects.
enum VectorStudioOperation: String, CaseIterable, Identifiable {
    case trace = "Trace black and white", typeOnPath = "Text along path (outlines)"
    case offset = "Offset path", simplify = "Simplify", smooth = "Smooth", reverse = "Reverse path"
    case join = "Join endpoints", close = "Close paths", compound = "Make compound path", release = "Release compound path"
    case outline = "Outline strokes", textOutline = "Create text outlines", divide = "Divide"
    case linear = "Linear repeat", radial = "Radial repeat", grid = "Grid repeat", blend = "Blend", shear = "Shear"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .trace: "photo.badge.checkmark"
        case .typeOnPath: "textformat.abc"
        case .offset: "square.on.square.dashed"
        case .simplify: "point.3.connected.trianglepath.dotted"
        case .smooth: "point.topleft.down.to.point.bottomright.curvepath"
        case .reverse: "arrow.left.arrow.right"
        case .join: "point.bottomleft.forward.to.point.topright.scurvepath"
        case .close: "link"
        case .compound: "square.on.circle"
        case .release: "square.stack.3d.up.slash"
        case .outline, .textOutline: "pencil.tip.crop.circle"
        case .divide: "square.split.2x2"
        case .linear: "square.stack.3d.forward.dottedline"
        case .radial: "circle.dotted"
        case .grid: "square.grid.3x3"
        case .blend: "circle.lefthalf.filled"
        case .shear: "angle"
        }
    }
    var hint: String {
        switch self {
        case .trace: "Trace a high-contrast image into editable black vector contours. The original image is kept."
        case .typeOnPath: "Select one text layer and one path. Place outlined glyphs along the path; the original text and path are kept."
        case .offset: "Create an inset or outset copy of closed paths. Positive expands; negative contracts."
        case .simplify: "Reduce anchor points within the chosen tolerance. Curves are approximated by straight segments."
        case .smooth: "Fit smooth handles through the existing anchors."
        case .reverse: "Reverse path direction and swap the incoming and outgoing handles."
        case .join: "Connect the nearest endpoints of two open contours, or close a single open contour."
        case .close: "Connect the first and last anchor of each open contour."
        case .compound: "Combine selected paths into one editable path. Nested contours become holes."
        case .release: "Separate contours into individual editable paths."
        case .outline: "Turn visible strokes into filled vector paths, keeping the original fills."
        case .textOutline: "Convert text glyphs into editable vector outlines."
        case .divide: "Split overlapping closed shapes into separate regions."
        case .linear: "Repeat artwork with a horizontal and vertical step. Count includes the original."
        case .radial: "Repeat around the center of the selection, with a radius and rotation."
        case .grid: "Repeat the selection in rows and columns with spacing between copies."
        case .blend: "Interpolate two paths with matching contour and anchor counts. Steps are inserted between them."
        case .shear: "Slant paths horizontally around the center of the selection."
        }
    }
}

struct VectorStudioOptions: Equatable {
    var amount = 12.0
    var count = 8
    var rows = 3
    var x = 120.0
    var y = 0.0
    var rotate = true
}

struct VectorStudioResult {
    var page: Artboard
    var selection: Set<UUID>
}

extension VectorStudioOperation {
    func apply(to original: Artboard, selection: Set<UUID>, options o: VectorStudioOptions) throws -> VectorStudioResult {
        guard [o.amount,o.x,o.y].allSatisfy({ $0.isFinite && abs($0) <= 100000 }), (1...128).contains(o.count), (1...32).contains(o.rows) else {
            throw AssistantError("Use finite values and at most 128 copies or 32 rows.")
        }
        var page = original
        let scene = original.scene
        let roots = scene.roots(of:selection)
        let items = scene.ordered.filter { roots.contains($0.id) }
        guard !items.isEmpty, items.allSatisfy({ $0.visible && !$0.locked }), Set(items.map { $0.layer.parentID }).count == 1 else {
            throw AssistantError("Select unlocked objects with the same parent.")
        }
        let parent = items[0].layer.parentID
        var output = Set<UUID>()
        func checked(_ page: Artboard, _ selection: Set<UUID>) throws -> VectorStudioResult {
            guard Artboard.validLayers(page.layers) else { throw AssistantError("The operation exceeds the document's supported geometry limits.") }
            return .init(page:page,selection:selection)
        }
        func pathLayer(_ path: CGPath, source: PlacedLayer, name: String, fill: LayerPaint? = nil) throws -> Layer {
            var seed = source
            seed.layer.kind = .rectangle; seed.layer.contours = nil; seed.layer.nodes = nil
            guard var vector = EditableVector(seed) else { throw AssistantError("This object cannot be converted to a path.") }
            vector.contours = EditableVector.readContours(path)
            guard !vector.contours.isEmpty else { throw AssistantError("The operation produces an empty path. Try a smaller value.") }
            var layer = source.layer
            layer.id = UUID(); layer.name = name; layer.component = nil; layer.instanceOf = nil
            layer.componentSource = nil; layer.componentValues = nil; layer.booleanOperation = nil; layer.maskMode = nil
            layer.textVariable = nil; layer.numberVariables = nil; layer.styleBindings = nil
            vector.write(to:&layer)
            if let fill { layer.setFills([fill]); layer.setStrokes([]) }
            return layer
        }
        if self == .trace {
            guard items.count == 1, let item = items.first, (item.layer.fillStack.contains(where:{ $0.kind == .image && $0.imageData != nil }) || (item.layer.kind == .image && item.layer.imageData != nil)) else {
                throw AssistantError("Select one image-filled object to trace.")
            }
            let bounds = item.visualRect
            let imagePage = Artboard(background:"FFFFFF",layers:scene.branchCopies([item.id]))
            let bytes = try BoardRenderer.selectionPreview(imagePage,in:bounds)
            let request = VNDetectContoursRequest()
            request.contrastAdjustment = Float(max(0.1,min(3,o.amount)))
            request.detectsDarkOnLight = o.rotate
            request.maximumImageDimension = 1024
            try VNImageRequestHandler(data:bytes,options:[:]).perform([request])
            guard let observation = request.results?.first, observation.contourCount > 0 else {
                throw AssistantError("No contours found. Try a higher-contrast image or adjust contrast.")
            }
            var transform = CGAffineTransform(a:bounds.width,b:0,c:0,d:-bounds.height,tx:bounds.minX,ty:bounds.maxY)
            let path = observation.normalizedPath.normalized(using:.evenOdd).copy(using:&transform)!
            let traced = try pathLayer(path,source:item,name:item.layer.name+" traced",fill:LayerPaint("000000"))
            guard (traced.contours ?? []).reduce(0,{ $0+$1.edges.count }) <= 10000 else { throw AssistantError("The image is too detailed. Use a simpler source image.") }
            page.layers.append(traced)
            return try checked(page,[traced.id])
        }
        if self == .typeOnPath {
            guard items.count == 2, let text = items.first(where:{ $0.layer.kind == .text }),
                  let curve = items.first(where:{ $0.layer.kind.supportsPointEditing }),
                  let sampler = VectorPathSampler(curve.pathInPage().cgPath) else {
                throw AssistantError("Select one text layer and one continuous path.")
            }
            guard !text.layer.attributedText.string.contains(where: { $0.isNewline }) else {
                throw AssistantError("Use a single line of text for text along a path.")
            }
            let line = CTLineCreateWithAttributedString(text.layer.attributedText)
            let width = CTLineGetTypographicBounds(line,nil,nil,nil)
            guard width <= sampler.length else { throw AssistantError("The text is longer than the path. Reduce the font size or lengthen the path.") }
            let path = CGMutablePath()
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating:0,count:count), positions = [CGPoint](repeating:.zero,count:count)
                CTRunGetGlyphs(run,CFRange(location:0,length:0),&glyphs)
                CTRunGetPositions(run,CFRange(location:0,length:0),&positions)
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let font = attributes[kCTFontAttributeName] as! CTFont
                for i in glyphs.indices {
                    let frame = sampler.frame(at:positions[i].x)
                    let dx = frame.tangent.x, dy = frame.tangent.y
                    var transform = CGAffineTransform(a:dx,b:dy,c:dy,d:-dx,
                        tx:frame.point.x-dy*o.amount,ty:frame.point.y+dx*o.amount)
                    if let glyph = CTFontCreatePathForGlyph(font,glyphs[i],&transform) { path.addPath(glyph) }
                }
            }
            var seed = text; seed.toPage = text.parentToPage; seed.parentToPage = text.parentToPage
            var outlined = try pathLayer(path,source:seed,name:text.layer.name+" on path")
            outlined.rotation = nil; outlined.flippedX = nil; outlined.flippedY = nil
            page.layers.append(outlined)
            return try checked(page,[outlined.id])
        }
        if [.linear,.radial,.grid].contains(self) {
            let copies = scene.branchCopies(roots)
            let bounds = items.reduce(CGRect.null) { $0.union($1.visualRect) }
            let total = self == .grid ? o.count*o.rows : o.count
            guard copies.count * total <= 8192 else { throw AssistantError("Reduce the number of copies; this repeat exceeds 8,192 layers.") }
            output = roots
            for n in 1..<total {
                var batch = copies
                let angle = Double(n)*2*Double.pi/Double(o.count)
                for i in batch.indices where batch[i].parentID == nil {
                    let center = CGPoint(x:batch[i].rect.midX,y:batch[i].rect.midY)
                    if self == .radial {
                        let dx = center.x-bounds.midX, dy = center.y-bounds.midY-o.amount
                        batch[i].x = bounds.midX+dx*cos(angle)-dy*sin(angle)-batch[i].width/2
                        batch[i].y = bounds.midY+o.amount+dx*sin(angle)+dy*cos(angle)-batch[i].height/2
                        if o.rotate { batch[i].rotation = Layer.normalizedAngle(batch[i].angle-Double(n)*360/Double(o.count)) }
                    } else {
                        batch[i].x += self == .grid ? Double(n%o.count)*(bounds.width+o.x) : Double(n)*o.x
                        batch[i].y += self == .grid ? Double(n/o.count)*(bounds.height+o.y) : Double(n)*o.y
                    }
                }
                output.formUnion(page.insertCopies(batch,in:parent,offset:0))
            }
            return try checked(page,output)
        }
        if self == .outline || self == .textOutline {
            for item in items {
                if self == .textOutline {
                    guard item.layer.kind == .text else { throw AssistantError("Select text layers to create outlines.") }
                    let layer = try pathLayer(item.inPage(item.layer.textOutline()).cgPath,source:item,name:item.layer.name+" outlines")
                    page.removeBranches([item.id]); page.layers.append(layer); output.insert(layer.id)
                } else {
                    let strokes = item.layer.strokeStack.filter { $0.visible && $0.width > 0 }
                    guard !strokes.isEmpty else { throw AssistantError("Every selected object needs a visible stroke.") }
                    for stroke in strokes {
                        let layer = try pathLayer(item.inPage(item.layer.strokeOutline(stroke)).cgPath,source:item,name:item.layer.name+" stroke",fill:stroke.paint)
                        page.layers.append(layer); output.insert(layer.id)
                    }
                    if let i = page.layers.firstIndex(where:{ $0.id == item.id }) { page.layers[i].setStrokes([]) }
                    output.insert(item.id)
                }
            }
            return try checked(page,output)
        }
        let vectors = items.compactMap(EditableVector.init)
        guard vectors.count == items.count, items.allSatisfy({ scene.children[$0.id]?.isEmpty != false }) else {
            throw AssistantError("Select paths or simple shapes. Enter groups to select their paths.")
        }
        if self == .blend {
            guard vectors.count == 2 else { throw AssistantError("Select exactly two paths for a blend.") }
            let a = vectors[0], b = vectors[1]
            guard a.contours.count == b.contours.count, zip(a.contours,b.contours).allSatisfy({ $0.vertices.count == $1.vertices.count && $0.closed == $1.closed }) else {
                throw AssistantError("The two paths need matching contour and anchor counts.")
            }
            output = roots
            for n in 1...o.count {
                let t = Double(n)/Double(o.count+1)
                var vector = a
                func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t) }
                for c in vector.contours.indices {
                    for v in vector.contours[c].vertices.indices {
                        let p = a.contours[c].vertices[v], q = b.contours[c].vertices[v]
                        vector.contours[c].vertices[v] = .init(point:mix(p.point,q.point),incoming:mix(p.incoming ?? p.point,q.incoming ?? q.point),outgoing:mix(p.outgoing ?? p.point,q.outgoing ?? q.point))
                    }
                }
                var layer = items[0].layer; layer.id = UUID(); layer.name = "Blend \(n)"; vector.write(to:&layer)
                layer.opacity = items[0].layer.opacity+(items[1].layer.opacity-items[0].layer.opacity)*t
                if let first = items[0].layer.fillStack.first, let last = items[1].layer.fillStack.first,
                   first.kind == .solid, last.kind == .solid {
                    let ca = NSColor(hex:first.stops[0].hex), cb = NSColor(hex:last.stops[0].hex)
                    if let color = ca.blended(withFraction:t,of:cb) { layer.setFills([LayerPaint(color.hex)]) }
                }
                page.layers.append(layer); output.insert(layer.id)
            }
        } else if self == .compound || self == .join {
            var vector = vectors[0]
            vector.contours = vectors.flatMap(\.contours)
            if self == .join { try vector.joinEndpoints() }
            else {
                let compound = CGMutablePath()
                for c in vector.contours.indices { compound.addPath(vector.contourPath(c).cgPath) }
                vector.contours = EditableVector.readContours(compound.normalized(using:.evenOdd))
            }
            var layer = items[0].layer; layer.id = UUID(); layer.name = self == .compound ? "Compound path" : "Joined path"
            vector.write(to:&layer)
            page.removeBranches(roots); page.layers.append(layer); output = [layer.id]
        } else if self == .divide {
            guard items.count > 1, items.count <= 12, vectors.allSatisfy({ $0.contours.allSatisfy(\.closed) }) else { throw AssistantError("Select 2–12 closed shapes to divide.") }
            var regions: [(CGPath,PlacedLayer)] = []
            for item in items {
                let shape = item.pathInPage().cgPath
                var remainder = shape, next: [(CGPath,PlacedLayer)] = []
                for (region,source) in regions {
                    let overlap = region.intersection(shape), outside = region.subtracting(shape)
                    if !outside.isEmpty { next.append((outside,source)) }
                    if !overlap.isEmpty { next.append((overlap,item)) }
                    remainder = remainder.subtracting(region)
                }
                if !remainder.isEmpty { next.append((remainder,item)) }
                regions = next
                guard regions.count <= 1024 else { throw AssistantError("This selection creates too many regions. Divide fewer shapes at once.") }
            }
            page.removeBranches(roots)
            for (i,region) in regions.enumerated() {
                let layer = try pathLayer(region.0,source:region.1,name:"Region \(i+1)")
                page.layers.append(layer); output.insert(layer.id)
            }
        } else {
            for (item,originalVector) in zip(items,vectors) {
                var vector = originalVector
                if self == .offset {
                    guard vector.contours.allSatisfy(\.closed), abs(o.amount) > 0.001 else { throw AssistantError("Offset needs closed paths and a nonzero distance.") }
                    let path = item.pathInPage().cgPath
                    let edge = path.copy(strokingWithWidth:abs(o.amount)*2,lineCap:.round,lineJoin:.round,miterLimit:4)
                    let result = o.amount > 0 ? path.union(edge) : path.subtracting(edge)
                    let layer = try pathLayer(result,source:item,name:item.layer.name+" offset")
                    page.layers.append(layer); output.insert(layer.id); continue
                }
                if self == .release {
                    guard vector.contours.count > 1 else { throw AssistantError("Select a path with multiple contours.") }
                    page.removeBranches([item.id])
                    for contour in vector.contours {
                        var part = vector; part.contours = [contour]
                        var layer = item.layer; layer.id = UUID(); layer.name += " contour"; part.write(to:&layer)
                        page.layers.append(layer); output.insert(layer.id)
                    }
                    continue
                }
                for c in vector.contours.indices {
                    switch self {
                    case .reverse:
                        vector.contours[c].vertices = vector.contours[c].vertices.reversed().map { v in
                            var p = v; p.incoming = v.outgoing; p.outgoing = v.incoming; return p
                        }
                    case .close: vector.contours[c].closed = true
                    case .smooth:
                        for v in vector.contours[c].vertices.indices { vector.smooth(.init(contour:c,vertex:v),enabled:true) }
                    case .simplify:
                        let path = vector.contourPath(c).cgPath.flattened(threshold:max(0.05,o.amount/4))
                        let flat = EditableVector.readContours(path).first?.vertices.map(\.point) ?? []
                        let points = Self.simplified(flat,tolerance:max(0.05,o.amount),closed:vector.contours[c].closed)
                        vector.contours[c].vertices = points.map { .init(point:$0) }
                    case .shear:
                        guard abs(o.amount) <= 80 else { throw AssistantError("Choose a shear angle between −80° and 80°.") }
                        let center = items.reduce(CGRect.null) { $0.union($1.visualRect) }.midY
                        func slant(_ p: CGPoint) -> CGPoint { CGPoint(x:p.x+(p.y-center)*tan(o.amount * .pi/180),y:p.y) }
                        vector.contours[c].vertices = vector.contours[c].vertices.map { v in
                            var p = v; p.point = slant(v.point); p.incoming = v.incoming.map(slant); p.outgoing = v.outgoing.map(slant); return p
                        }
                    default: break
                    }
                }
                if let i = page.layers.firstIndex(where:{ $0.id == item.id }) { vector.write(to:&page.layers[i]); output.insert(item.id) }
            }
        }
        return try checked(page,output)
    }

    static func simplified(_ points: [CGPoint], tolerance: Double, closed: Bool) -> [CGPoint] {
        guard points.count > (closed ? 3 : 2) else { return points }
        func reduce(_ values: ArraySlice<CGPoint>) -> [CGPoint] {
            guard values.count > 2, let a = values.first, let b = values.last else { return Array(values) }
            let dx = b.x-a.x, dy = b.y-a.y, d2 = dx*dx+dy*dy
            var best = 0.0, pivot = values.startIndex
            for i in values.indices.dropFirst().dropLast() {
                let p = values[i], t = min(1,max(0,((p.x-a.x)*dx+(p.y-a.y)*dy)/max(d2,1e-12)))
                let distance = hypot(p.x-a.x-t*dx,p.y-a.y-t*dy)
                if distance > best { best = distance; pivot = i }
            }
            if best <= tolerance { return [a,b] }
            return reduce(values[...pivot]).dropLast()+reduce(values[pivot...])
        }
        if !closed { return reduce(points[...]) }
        // Split the ring into two arcs to avoid a zero-length baseline.
        let middle = points.count/2
        let result = Array(reduce(points[...middle]).dropLast()) + Array(reduce((Array(points[middle...])+[points[0]])[...]).dropLast())
        return result.count >= 3 ? result : points
    }
}

extension EditableVector {
    mutating func joinEndpoints() throws {
        let open = contours.indices.filter { !contours[$0].closed }
        guard (1...2).contains(open.count) else { throw AssistantError("Join needs one or two open contours. Select fewer paths.") }
        if open.count == 1 { contours[open[0]].closed = true; return }
        let a = open[0], b = open[1]
        var left = contours[a].vertices, right = contours[b].vertices
        let choices = [(false,false),(false,true),(true,false),(true,true)]
        let best = choices.min { p,q in
            func distance(_ choice: (Bool,Bool)) -> Double {
                let u = choice.0 ? left[0].point : left.last!.point, v = choice.1 ? right.last!.point : right[0].point
                return hypot(u.x-v.x,u.y-v.y)
            }
            return distance(p) < distance(q)
        }!
        func reversed(_ input: [Vertex]) -> [Vertex] { input.reversed().map { v in var p = v; p.incoming = v.outgoing; p.outgoing = v.incoming; return p } }
        if best.0 { left = reversed(left) }; if best.1 { right = reversed(right) }
        left[left.count-1].outgoing = nil; right[0].incoming = nil
        if hypot(left.last!.point.x-right[0].point.x,left.last!.point.y-right[0].point.y) < 0.0001 {
            left[left.count-1].outgoing = right[0].outgoing; right.removeFirst()
        }
        contours[a].vertices = left+right; contours.remove(at:b)
    }
}

/// Arc-length sampling for one open or closed contour; it never bridges separate paths.
struct VectorPathSampler {
    var points: [CGPoint] = []
    var distances: [Double] = []
    var length: Double { distances.last ?? 0 }
    init?(_ path: CGPath) {
        var count = 0
        path.flattened(threshold:0.15).applyWithBlock { pointer in
            let e = pointer.pointee
            if e.type == .moveToPoint { count += 1 }
            if e.type == .moveToPoint || e.type == .addLineToPoint {
                let p = e.points[0]
                let distance = points.last.map { hypot(p.x-$0.x,p.y-$0.y) } ?? 0
                if points.isEmpty || distance > 0.0001 { distances.append(length+distance); points.append(p) }
            } else if e.type == .closeSubpath, let first = points.first, let last = points.last {
                let distance = hypot(first.x-last.x,first.y-last.y)
                if distance > 0.0001 { distances.append(length+distance); points.append(first) }
            }
        }
        if count != 1 || points.count < 2 || length <= 0 { return nil }
    }
    func frame(at distance: Double) -> (point:CGPoint,tangent:CGPoint) {
        let d = max(0,min(length,distance))
        var lo = 0, hi = distances.count-1
        while hi-lo > 1 { let mid = (hi+lo)/2; if distances[mid] <= d { lo = mid } else { hi = mid } }
        let a = points[lo], b = points[hi], span = distances[hi]-distances[lo]
        let tangent = CGPoint(x:(b.x-a.x)/span,y:(b.y-a.y)/span)
        return (CGPoint(x:a.x+tangent.x*(d-distances[lo]),y:a.y+tangent.y*(d-distances[lo])),tangent)
    }
}
