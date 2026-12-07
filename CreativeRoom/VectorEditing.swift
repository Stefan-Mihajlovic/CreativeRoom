import AppKit

enum VectorMirroring: String, Codable, CaseIterable {
    case independent = "No mirroring"
    case angle = "Mirror angle"
    case symmetric = "Mirror angle and length"
}

extension ShapeKind {
    var supportsPointEditing: Bool {
        [.pen, .line, .arrow, .pencil, .rectangle, .ellipse, .polygon, .star].contains(self)
    }
}

/// Editable cubic paths in page coordinates. The document stores coordinates relative to the layer.
struct EditableVector {
    struct Vertex: Equatable {
        var point: CGPoint
        var incoming: CGPoint?
        var outgoing: CGPoint?
        var mirroring: VectorMirroring?
        var radius: CGFloat?
    }
    struct Contour: Equatable {
        var vertices: [Vertex]
        var closed: Bool
        var excludesFill: Bool?
        var regionPaint: LayerPaint?
    }
    struct Index: Hashable {
        let contour: Int
        let vertex: Int
    }
    enum Part { case anchor, incoming, outgoing }
    struct Target {
        let index: Index
        let part: Part
        let point: CGPoint
    }
    let layerID: UUID
    let toPage, parentToPage: CGAffineTransform
    var contours: [Contour]

    init?(_ item: PlacedLayer) {
        let layer = item.layer
        guard layer.kind.supportsPointEditing, item.visible, !item.locked else { return nil }
        layerID = item.id
        toPage = item.toPage; parentToPage = item.parentToPage
        func world(_ p: CGPoint) -> CGPoint {
            CGPoint(x: layer.x + p.x*layer.width, y: layer.y + p.y*layer.height).applying(item.toPage)
        }
        if let paths = layer.contours {
            contours = paths.compactMap { path in
                guard !path.edges.isEmpty else { return nil }
                var vertices = [Vertex(point: world(path.start))]
                for (i, edge) in path.edges.enumerated() {
                    vertices[vertices.count-1].outgoing = world(edge.control1)
                    if path.closed && i == path.edges.count-1 && edge.to == path.start {
                        vertices[0].incoming = world(edge.control2)
                    } else {
                        vertices.append(Vertex(point: world(edge.to), incoming: world(edge.control2)))
                    }
                }
                if path.closed && vertices[0].incoming == nil {
                    vertices[0].incoming = vertices[0].point
                    vertices[vertices.count-1].outgoing = vertices.last?.point
                }
                if let radii = path.radii, radii.count == vertices.count {
                    for i in vertices.indices where radii[i] > 0 { vertices[i].radius = radii[i] }
                }
                if let modes = path.mirroring, modes.count == vertices.count {
                    for i in vertices.indices { vertices[i].mirroring = modes[i] }
                }
                return Contour(vertices: vertices, closed: path.closed, excludesFill: path.excludesFill, regionPaint: path.regionPaint)
            }
        } else if let nodes = layer.nodes, nodes.count >= 2 {
            let closed = layer.closedPath == true
            let vertices = nodes.enumerated().map { i, n in
                Vertex(point: world(n.point), incoming: closed || i > 0 ? world(n.point.offset(-n.handle.width, -n.handle.height)) : nil,
                       outgoing: closed || i < nodes.count-1 ? world(n.point.offset(n.handle.width, n.handle.height)) : nil)
            }
            contours = [Contour(vertices: vertices, closed: closed)]
        } else if layer.kind != .pen {
            contours = Self.readContours(item.pathInPage().cgPath)
            if layer.kind == .arrow && layer.strokes != nil { contours = Array(contours.prefix(1)) }
        } else { return nil }
        guard !contours.isEmpty else { return nil }
    }

    var markers: [Target] {
        var result: [Target] = []
        for (c, contour) in contours.enumerated() {
            for (v, vertex) in contour.vertices.enumerated() {
                let index = Index(contour: c, vertex: v)
                result.append(Target(index: index, part: .anchor, point: vertex.point))
                if let p = vertex.incoming, p != vertex.point {
                    result.append(Target(index: index, part: .incoming, point: p))
                }
                if let p = vertex.outgoing, p != vertex.point {
                    result.append(Target(index: index, part: .outgoing, point: p))
                }
            }
        }
        return result
    }

    func markers(selected: Set<Index>) -> [Target] {
        markers.filter { $0.part == .anchor || selected.contains($0.index) }
    }

    func draw(path: NSBezierPath, selected: Set<Index>, handles: Set<Index>, scale: CGFloat, accent: NSColor) {
        let controls = markers(selected: handles)
        let tangents = NSBezierPath()
        for m in controls where m.part != .anchor {
            tangents.move(to: contours[m.index.contour].vertices[m.index.vertex].point)
            tangents.line(to: m.point)
        }
        accent.withAlphaComponent(0.8).setStroke()
        tangents.lineWidth = 1 / scale
        tangents.stroke()

        accent.setStroke()
        path.lineWidth = 1.5 / scale
        path.stroke()
        for m in controls {
            let side: CGFloat = (m.part == .anchor ? 7 : 6) / scale
            let box = CGRect(x: m.point.x-side/2, y: m.point.y-side/2, width: side, height: side)
            let shape = NSBezierPath(ovalIn: box)
            (selected.contains(m.index) && m.part == .anchor ? accent : .white).setFill()
            shape.fill()
            shape.lineWidth = 1.5 / scale
            shape.stroke()
        }
    }

    mutating func drag(_ target: Target, dx: CGFloat, dy: CGFloat, option: Bool) {
        var v = contours[target.index.contour].vertices[target.index.vertex]
        let dest = target.point.offset(dx, dy)
        switch target.part {
        case .anchor where option:
            if v.outgoing != nil { v.outgoing = dest }
            if v.incoming != nil { v.incoming = v.outgoing == nil ? dest : v.point.offset(-dx, -dy) }
        case .anchor:
            v.point = dest
            v.incoming = v.incoming?.offset(dx, dy)
            v.outgoing = v.outgoing?.offset(dx, dy)
        case .incoming, .outgoing:
            let incoming = target.part == .incoming
            let opposite = incoming ? v.outgoing : v.incoming
            if !option, let opposite {
                let a = target.point.offset(-v.point.x, -v.point.y)
                let b = opposite.offset(-v.point.x, -v.point.y)
                let length = hypot(b.x, b.y)
                let to = dest.offset(-v.point.x, -v.point.y)
                let newLength = hypot(to.x, to.y)
                let aligned = a.x*b.x+a.y*b.y < 0 && abs(a.x*b.y-a.y*b.x) < 0.001*hypot(a.x,a.y)*length
                let mode = v.mirroring ?? (aligned ? .angle : .independent)
                if mode != .independent, newLength > 0 {
                    let length = mode == .symmetric ? newLength : length
                    let mirrored = v.point.offset(-to.x*length/newLength, -to.y*length/newLength)
                    if incoming { v.outgoing = mirrored } else { v.incoming = mirrored }
                }
            }
            if option { v.mirroring = .independent }
            if incoming { v.incoming = dest } else { v.outgoing = dest }
        }
        contours[target.index.contour].vertices[target.index.vertex] = v
    }

    func write(to layer: inout Layer) {
        guard !contours.isEmpty else { return }
        if layer.kind == .pencil && layer.strokes == nil {
            layer.strokes = layer.strokeStack
            layer.setFills([])
        }
        layer.kind = .pen
        layer.points = []
        layer.closedPath = contours.contains(where: \.closed)
        var bounds = CGRect.null
        for contour in contours {
            for v in contour.vertices {
                for p in [v.point, v.incoming, v.outgoing].compactMap({ $0 }) {
                    bounds = bounds.union(CGRect(origin: p.applying(toPage.inverted()), size: .zero))
                }
            }
        }
        let center = CGPoint(x:bounds.midX,y:bounds.midY).applying(toPage).applying(parentToPage.inverted())
        layer.x = center.x-max(1,bounds.width)/2
        layer.y = center.y-max(1,bounds.height)/2
        layer.width = max(1, bounds.width)
        layer.height = max(1, bounds.height)
        let width = layer.width, height = layer.height
        func unit(_ p: CGPoint) -> CGPoint {
            let local = p.applying(toPage.inverted())
            return CGPoint(x: (local.x-bounds.minX)/width, y: (local.y-bounds.minY)/height)
        }
        layer.contours = contours.map { contour in
            let vertices = contour.vertices
            var edges: [VectorContour.Edge] = []
            for i in vertices.indices {
                let from = vertices[i], next = (i+1) % vertices.count
                if next == 0 && !contour.closed { continue }
                let to = vertices[next]
                edges.append(.init(to: unit(to.point), control1: unit(from.outgoing ?? from.point), control2: unit(to.incoming ?? to.point)))
            }
            return VectorContour(start: unit(vertices[0].point), edges: edges, closed: contour.closed, excludesFill: contour.excludesFill,
                                 regionPaint: contour.regionPaint, mirroring: vertices.contains { $0.mirroring != nil } ? vertices.map(\.mirroring) : nil,
                                 radii: vertices.contains { $0.radius != nil } ? vertices.map { $0.radius ?? 0 } : nil)
        }
        layer.nodes = nil
    }
}

private extension CGPoint {
    func offset(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: x+dx, y: y+dy) }
}

extension EditableVector.Vertex {
    var handleMode: VectorMirroring {
        if let mirroring { return mirroring }
        guard let a = incoming, let b = outgoing else { return .independent }
        let ax = a.x-point.x, ay = a.y-point.y, bx = b.x-point.x, by = b.y-point.y
        return ax*bx+ay*by < 0 && abs(ax*by-ay*bx) < 0.001*hypot(ax,ay)*hypot(bx,by) ? .angle : .independent
    }
}
