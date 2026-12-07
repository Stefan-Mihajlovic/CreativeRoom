import AppKit

/// Imported pen paths can have multiple contours and independent incoming/outgoing handles.
struct VectorContour: Codable, Equatable {
    struct Edge: Codable, Equatable {
        var to: CGPoint
        var control1: CGPoint
        var control2: CGPoint
    }
    var start: CGPoint
    var edges: [Edge]
    var closed: Bool
    var excludesFill: Bool?
    var regionPaint: LayerPaint?
    var mirroring: [VectorMirroring?]?
    var radii: [CGFloat]?

    func append(to path: NSBezierPath, in rect: CGRect) {
        func point(_ p: CGPoint) -> CGPoint {
            CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height)
        }
        if let radii, radii.contains(where: { $0 > 0 }), !edges.isEmpty {
            var from = point(start)
            var curves = edges.map { edge in
                let curve = EditableVector.Cubic(a: from, b: point(edge.control1), c: point(edge.control2), d: point(edge.to))
                from = curve.d
                return curve
            }
            if closed, from != point(start) { curves.append(.init(a: from, b: from, c: point(start), d: point(start))) }
            appendRounded(curves, radii: radii, to: path)
            return
        }
        path.move(to: point(start))
        for edge in edges {
            path.curve(to: point(edge.to), controlPoint1: point(edge.control1), controlPoint2: point(edge.control2))
        }
        if closed { path.close() }
    }
}

enum FigmaVector {
    private struct Segment {
        let a, b: Int
        let outgoing, incoming: CGPoint
    }

    static func contours(_ data: Data, size: CGSize) throws -> [VectorContour] {
        var r = FigmaKiwi.Reader(data: data)
        let vertices = Int(try r.word()), count = Int(try r.word()), regions = Int(try r.word())
        guard vertices <= 100_000, count <= 100_000, regions <= 10_000,
              12 + vertices*12 + count*28 <= data.count else { throw FigmaKiwi.Failure.invalid }
        func point() throws -> CGPoint {
            let x = Double(Float(bitPattern: try r.word())), y = Double(Float(bitPattern: try r.word()))
            guard x.isFinite, y.isFinite else { throw FigmaKiwi.Failure.invalid }
            return CGPoint(x:x/max(0.00001,size.width), y:y/max(0.00001,size.height))
        }
        let points = try (0..<vertices).map { _ in _ = try r.word(); return try point() }
        var links = [[Int]](repeating: [], count: vertices)
        var segments: [Segment] = []
        for i in 0..<count {
            _ = try r.word()
            let a = Int(try r.word()), outgoing = try point(), b = Int(try r.word()), incoming = try point()
            guard points.indices.contains(a), points.indices.contains(b) else { throw FigmaKiwi.Failure.invalid }
            segments.append(Segment(a:a, b:b, outgoing:outgoing, incoming:incoming))
            links[a].append(i)
            links[b].append(i)
        }
        var result: [VectorContour] = [], used = Set<Int>()
        func trace(_ indices: [Int], start: Int, closed: Bool) throws {
            var current = start
            var path = VectorContour(start: points[start], edges: [], closed: closed)
            for index in indices {
                let edge = segments[index]
                guard edge.a == current || edge.b == current else { throw FigmaKiwi.Failure.invalid }
                let forward = current == edge.a
                let first = forward ? edge.outgoing : edge.incoming, last = forward ? edge.incoming : edge.outgoing
                let from = points[current]
                current = forward ? edge.b : edge.a
                let to = points[current]
                path.edges.append(.init(to:to, control1:CGPoint(x:from.x+first.x,y:from.y+first.y),
                                        control2:CGPoint(x:to.x+last.x,y:to.y+last.y)))
                used.insert(index)
            }
            path.closed = closed || current == start
            result.append(path)
        }
        for _ in 0..<regions {
            _ = try r.word()
            let loops = Int(try r.word())
            guard loops <= 100_000 else { throw FigmaKiwi.Failure.invalid }
            for _ in 0..<loops {
                let length = Int(try r.word())
                guard length <= count else { throw FigmaKiwi.Failure.invalid }
                let indices = try (0..<length).map { _ in
                    let i = Int(try r.word())
                    guard segments.indices.contains(i) else { throw FigmaKiwi.Failure.invalid }
                    return i
                }
                guard let first = indices.first else { continue }
                let edge = segments[first]
                let next = segments[indices.count > 1 ? indices[1] : first]
                try trace(indices, start: next.a == edge.b || next.b == edge.b ? edge.a : edge.b, closed:true)
            }
        }
        // Unfilled paths have no regions. Follow adjacent segments instead of closing each edge.
        var pending = Set(segments.indices).subtracting(used)
        func chain(from start: Int) throws {
            var current = start, indices: [Int] = []
            while let edge = links[current].popLast() {
                guard pending.remove(edge) != nil else { continue }
                indices.append(edge)
                current = segments[edge].a == current ? segments[edge].b : segments[edge].a
            }
            if !indices.isEmpty { try trace(indices, start:start, closed:false) }
        }
        for i in points.indices where links[i].count == 1 { try chain(from:i) }
        while let i = pending.first { try chain(from:segments[i].a) }
        return result
    }
}

extension FigmaVector {
    /// Figma stores each cubic as two vertex indices and tangents relative to those vertices.
    static func blob(for layer: Layer) -> Data {
        var local = layer
        local.x = 0
        local.y = 0
        var vertices: [CGPoint] = [], segments: [(Int,Int,CGPoint,CGPoint)] = [], loops: [[Int]] = []
        var first = 0, current = 0, chain: [Int] = []
        func add(to index: Int, c1: CGPoint, c2: CGPoint) {
            let a = vertices[current], b = vertices[index]
            chain.append(segments.count)
            segments.append((current,index,CGPoint(x:c1.x-a.x,y:c1.y-a.y),CGPoint(x:c2.x-b.x,y:c2.y-b.y)))
            current = index
        }
        local.path().cgPath.applyWithBlock { ptr in
            let e = ptr.pointee
            switch e.type {
            case .moveToPoint:
                first = vertices.count
                current = first
                vertices.append(e.points[0])
                chain = []
            case .addLineToPoint, .addCurveToPoint, .addQuadCurveToPoint:
                let a = vertices[current]
                let b = e.points[e.type == .addCurveToPoint ? 2 : e.type == .addQuadCurveToPoint ? 1 : 0]
                let c1: CGPoint, c2: CGPoint
                switch e.type {
                case .addCurveToPoint: c1 = e.points[0]; c2 = e.points[1]
                case .addQuadCurveToPoint:
                    let q = e.points[0]
                    c1 = CGPoint(x:a.x+(q.x-a.x)*2/3,y:a.y+(q.y-a.y)*2/3)
                    c2 = CGPoint(x:b.x+(q.x-b.x)*2/3,y:b.y+(q.y-b.y)*2/3)
                default: c1 = a; c2 = b
                }
                let index: Int
                if b == vertices[first] { index = first }
                else { index = vertices.count; vertices.append(b) }
                add(to:index,c1:c1,c2:c2)
            case .closeSubpath:
                if current != first { add(to:first,c1:vertices[current],c2:vertices[first]) }
                if !chain.isEmpty { loops.append(chain) }
                chain = []
            @unknown default: break
            }
        }
        var data = Data()
        func word(_ value: UInt32) {
            withUnsafeBytes(of:value.littleEndian) { data.append(contentsOf:$0) }
        }
        func point(_ p: CGPoint) { word(Float(p.x).bitPattern); word(Float(p.y).bitPattern) }
        word(UInt32(vertices.count)); word(UInt32(segments.count)); word(loops.isEmpty ? 0 : 1)
        for p in vertices { word(0); point(p) }
        for (a,b,outgoing,incoming) in segments {
            word(0); word(UInt32(a)); point(outgoing); word(UInt32(b)); point(incoming)
        }
        if !loops.isEmpty {
            word(1); word(UInt32(loops.count))
            for loop in loops { word(UInt32(loop.count)); for index in loop { word(UInt32(index)) } }
        }
        return data
    }
}

extension Layer {
    /// Group subpaths that share a paint so their winding still describes holes.
    var vectorFillPaths: [(paint: LayerPaint?, path: NSBezierPath)]? {
        guard kind == .pen, let contours else { return nil }
        var groups: [(paint: LayerPaint?, path: NSBezierPath)] = []
        for c in contours where c.closed && c.excludesFill != true && (c.regionPaint != nil || hasVisibleFill) {
            if let group = groups.first(where: { $0.paint == c.regionPaint }) { c.append(to: group.path, in: rect) }
            else {
                let path = NSBezierPath()
                c.append(to: path, in: rect)
                groups.append((c.regionPaint, path))
            }
        }
        return groups
    }
}

private extension VectorContour {
    func appendRounded(_ curves: [EditableVector.Cubic], radii: [CGFloat], to path: NSBezierPath) {
        var starts = Array(repeating: CGFloat.zero, count: curves.count)
        var ends = Array(repeating: CGFloat(1), count: curves.count)
        for i in curves.indices where i < radii.count && radii[i] > 0 && (closed || i > 0) {
            let prev = (i+curves.count-1)%curves.count
            let a = curves[prev], b = curves[i], corner = b.a
            let l = a.point(0.99), r = b.point(0.01)
            let ux = l.x-corner.x, uy = l.y-corner.y, vx = r.x-corner.x, vy = r.y-corner.y
            let norm = hypot(ux,uy)*hypot(vx,vy)
            guard norm > 1e-12 else { continue }
            let halfAngle = acos(max(-1,min(1,(ux*vx+uy*vy)/norm)))/2
            guard halfAngle > 0.001 && halfAngle < .pi/2-0.001 else { continue }
            let reach = radii[i]/tan(halfAngle)
            func trim(_ curve: EditableVector.Cubic, start: Bool) -> CGFloat {
                var lo: CGFloat = 0, hi: CGFloat = 0.5
                for _ in 0..<18 {
                    let mid = (lo+hi)/2, point = curve.point(start ? mid : 1-mid)
                    if hypot(point.x-corner.x,point.y-corner.y) < reach { lo = mid } else { hi = mid }
                }
                return (lo+hi)/2
            }
            starts[i] = trim(b, start: true)
            ends[prev] = 1-trim(a, start: false)
        }
        path.move(to: curves[0].point(starts[0]))
        for i in curves.indices {
            let cropped = curves[i].split(ends[i]).0.split(starts[i]/ends[i]).1
            cropped.append(to: path)
            let next = (i+1)%curves.count
            guard (closed || next != 0), starts[next] > 0 else { continue }
            let end = curves[next].point(starts[next]), corner = curves[i].d
            let a = cropped.d
            let ux = a.x-corner.x, uy = a.y-corner.y, vx = end.x-corner.x, vy = end.y-corner.y
            let angle = acos(max(-1,min(1,(ux*vx+uy*vy)/max(1e-15,hypot(ux,uy)*hypot(vx,vy)))))
            let ratio = 4/3 * tan((.pi-angle)/4) * tan(angle/2)
            path.curve(to: end, controlPoint1: CGPoint(x:a.x-ratio*ux,y:a.y-ratio*uy),
                       controlPoint2: CGPoint(x:end.x-ratio*vx,y:end.y-ratio*vy))
        }
        if closed { path.close() }
    }
}
