import AppKit

private extension CGPoint {
    func mix(_ other: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: x + (other.x - x) * t, y: y + (other.y - y) * t)
    }
    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
}

extension EditableVector {
    struct SegmentHit {
        var index: Index
        var t: CGFloat
    }

    struct Cubic {
        var a, b, c, d: CGPoint

        func split(_ t: CGFloat) -> (Cubic, Cubic) {
            let ab = a.mix(b, t), bc = b.mix(c, t), cd = c.mix(d, t)
            let left = ab.mix(bc, t), right = bc.mix(cd, t), p = left.mix(right, t)
            return (Cubic(a: a, b: ab, c: left, d: p), Cubic(a: p, b: right, c: cd, d: d))
        }

        func point(_ t: CGFloat) -> CGPoint { split(t).0.d }

        func append(to path: NSBezierPath) { path.curve(to: d, controlPoint1: b, controlPoint2: c) }

        // Bound the error relative to the linearly parameterized chord. This also subdivides
        // straight cubics with repeated endpoint controls, whose speed is nonlinear.
        func visit(tolerance: CGFloat, from: CGFloat = 0, to: CGFloat = 1, depth: Int = 0,
                   _ body: (CGPoint, CGPoint, CGFloat, CGFloat) -> Void) {
            if depth >= 14 || max(b.distance(to: a.mix(d, 1 / 3)), c.distance(to: a.mix(d, 2 / 3))) <= tolerance {
                body(a, d, from, to)
            } else {
                let (left, right) = split(0.5), mid = (from + to) / 2
                left.visit(tolerance: tolerance, from: from, to: mid, depth: depth + 1, body)
                right.visit(tolerance: tolerance, from: mid, to: to, depth: depth + 1, body)
            }
        }
    }

    func edges(in contour: Int) -> Range<Int> {
        let c = contours[contour]
        return 0..<max(0, c.vertices.count - (c.closed ? 0 : 1))
    }

    func next(_ i: Index) -> Index { Index(contour: i.contour, vertex: (i.vertex + 1) % contours[i.contour].vertices.count) }

    func cubic(_ index: Index) -> Cubic {
        let points = contours[index.contour].vertices, a = points[index.vertex], d = points[next(index).vertex]
        return Cubic(a: a.point, b: a.outgoing ?? a.point, c: d.incoming ?? d.point, d: d.point)
    }

    func nearestSegment(to p: CGPoint, within tolerance: CGFloat) -> SegmentHit? {
        var distance = tolerance, hit: SegmentHit?
        for c in contours.indices {
            for v in edges(in: c) {
                let index = Index(contour: c, vertex: v), curve = cubic(index)
                let box = CGRect.enclosing([curve.a, curve.b, curve.c, curve.d]).insetBy(dx: -tolerance, dy: -tolerance)
                guard box.contains(p) else { continue }
                curve.visit(tolerance: tolerance / 24) { a, b, start, end in
                    let dx = b.x - a.x, dy = b.y - a.y
                    let f = max(0, min(1, ((p.x-a.x)*dx + (p.y-a.y)*dy) / max(1e-15, dx*dx+dy*dy)))
                    let delta = a.mix(b, f).distance(to: p)
                    if delta < distance { distance = delta; hit = SegmentHit(index: index, t: start + f * (end-start)) }
                }
            }
        }
        return hit
    }

    mutating func insert(_ hit: SegmentHit) -> Index {
        let i = hit.index, j = next(i)
        if hit.t < 0.00001 { return i }
        if hit.t > 0.99999 { return j }
        let (left, right) = cubic(i).split(hit.t)
        contours[i.contour].vertices[i.vertex].outgoing = left.b
        contours[i.contour].vertices[j.vertex].incoming = right.c
        let inserted = Index(contour: i.contour, vertex: i.vertex + 1)
        contours[i.contour].vertices.insert(Vertex(point: left.d, incoming: left.c, outgoing: right.b), at: inserted.vertex)
        return inserted
    }

    mutating func cut(at hit: SegmentHit) {
        let i = insert(hit), contour = contours[i.contour]
        var points = contour.vertices
        if contour.closed {
            points = Array(points[i.vertex...]) + Array(points[...i.vertex])
            points[0].incoming = nil
            points[points.count-1].outgoing = nil
            contours[i.contour] = Contour(vertices: points, closed: false)
        } else if i.vertex > 0 && i.vertex < points.count-1 {
            var left = Array(points[...i.vertex]), right = Array(points[i.vertex...])
            left[left.count-1].outgoing = nil
            right[0].incoming = nil
            contours.replaceSubrange(i.contour...i.contour, with: [Contour(vertices: left, closed: false), Contour(vertices: right, closed: false)])
        }
    }

    mutating func bend(_ hit: SegmentHit, dx: CGFloat, dy: CGFloat) {
        let i = hit.index, j = next(i), curve = cubic(i)
        let t = max(0.02, min(0.98, hit.t)), u = 1-t
        let w1 = 3*u*u*t, w2 = 3*u*t*t, denom = w1*w1 + w2*w2
        contours[i.contour].vertices[i.vertex].outgoing = CGPoint(x: curve.b.x + dx*w1/denom, y: curve.b.y + dy*w1/denom)
        contours[i.contour].vertices[j.vertex].incoming = CGPoint(x: curve.c.x + dx*w2/denom, y: curve.c.y + dy*w2/denom)
    }

    mutating func smooth(_ i: Index, enabled: Bool) {
        let points = contours[i.contour].vertices, n = points.count, p = points[i.vertex].point
        let closed = contours[i.contour].closed
        let prev = (closed || i.vertex > 0) ? points[(i.vertex+n-1)%n].point : p
        let next = (closed || i.vertex+1 < n) ? points[(i.vertex+1)%n].point : p
        let length = max(0.0001, prev.distance(to: next))
        let dx = enabled ? (next.x-prev.x)/length : 0, dy = enabled ? (next.y-prev.y)/length : 0
        if closed || i.vertex > 0 {
            let reach = prev.distance(to: p)/3
            contours[i.contour].vertices[i.vertex].incoming = CGPoint(x: p.x-dx*reach, y: p.y-dy*reach)
        }
        if closed || i.vertex+1 < n {
            let reach = p.distance(to: next)/3
            contours[i.contour].vertices[i.vertex].outgoing = CGPoint(x: p.x+dx*reach, y: p.y+dy*reach)
        }
    }

    func contourPath(_ c: Int) -> NSBezierPath {
        let path = NSBezierPath()
        guard let first = contours[c].vertices.first else { return path }
        path.move(to: first.point)
        for v in edges(in: c) { cubic(Index(contour: c, vertex: v)).append(to: path) }
        if contours[c].closed { path.close() }
        return path
    }

    // Find crossings on the original curve before splitting. Work backwards so indices and
    // parameters of the unprocessed edges stay valid even when a contour is cut several times.
    mutating func slice(from p: CGPoint, to q: CGPoint, tolerance: CGFloat) {
        let sx = q.x-p.x, sy = q.y-p.y
        var hits: [SegmentHit] = []
        for c in contours.indices {
            for v in edges(in: c) {
                let i = Index(contour: c, vertex: v)
                cubic(i).visit(tolerance: tolerance) { a,b,lo,hi in
                    let dx = b.x-a.x, dy = b.y-a.y, cross = dx*sy-dy*sx
                    guard abs(cross) > 1e-10 else { return }
                    let t = ((p.x-a.x)*sy-(p.y-a.y)*sx)/cross
                    let s = ((p.x-a.x)*dy-(p.y-a.y)*dx)/cross
                    if (0...1).contains(t), (0...1).contains(s) {
                        hits.append(SegmentHit(index: i, t: lo + (hi-lo)*t))
                    }
                }
            }
        }
        // Splitting a closed contour changes its starting vertex. Insert every intersection
        // first, then break the resulting point sequence in a single pass.
        var cuts: [Int: Set<Int>] = [:]
        for c in contours.indices.reversed() {
            for v in edges(in: c).reversed() {
                let i = Index(contour: c, vertex: v)
                var previous: CGFloat = 1
                for t in hits.filter({ $0.index == i }).map(\.t).sorted(by: >) {
                    if previous < 1 && previous-t < 0.00001 { continue }
                    let count = contours[c].vertices.count
                    let point = insert(.init(index: i, t: t/previous))
                    if contours[c].vertices.count > count {
                        cuts[c] = Set((cuts[c] ?? []).map { $0 >= point.vertex ? $0+1 : $0 })
                    }
                    cuts[c, default: []].insert(point.vertex)
                    previous = max(t, 1e-10)
                }
            }
            guard let anchors = cuts[c], !anchors.isEmpty else { continue }
            let points = contours[c].vertices, closed = contours[c].closed
            let breaks = closed ? anchors.sorted() : anchors.union([0, points.count-1]).sorted()
            var pieces: [Contour] = []
            for k in breaks.indices {
                let start = breaks[k]
                if !closed && k+1 == breaks.count { break }
                let last = breaks[(k+1)%breaks.count]
                var part = last > start ? Array(points[start...last]) : Array(points[start...])+Array(points[...last])
                part[0].incoming = nil
                part[part.count-1].outgoing = nil
                pieces.append(.init(vertices: part, closed: closed && breaks.count > 1,
                                    excludesFill: contours[c].excludesFill, regionPaint: contours[c].regionPaint))
            }
            contours.replaceSubrange(c...c, with: pieces)
        }
    }

    // Clip strokes against a swept disk. Only intervals on the brush boundary are subdivided.
    // Untouched curves retain their original control points.
    mutating func erase(from p: CGPoint, to q: CGPoint, radius: CGFloat, inheritedFill: Bool = false) {
        let dx = q.x-p.x, dy = q.y-p.y, length2 = dx*dx+dy*dy
        func distance(_ v: CGPoint) -> CGFloat {
            let t = min(1, max(0, ((v.x-p.x)*dx + (v.y-p.y)*dy)/max(length2, 1e-15)))
            return p.mix(q, t).distance(to: v)
        }
        let brush: CGPath
        if p == q {
            brush = CGPath(ellipseIn: CGRect(x:p.x-radius,y:p.y-radius,width:2*radius,height:2*radius), transform: nil)
        } else {
            let line = CGMutablePath()
            line.move(to: p); line.addLine(to: q)
            brush = line.copy(strokingWithWidth: radius*2, lineCap: .round, lineJoin: .round, miterLimit: 1)
        }
        var result: [Contour] = [], visited = Set<Int>()
        for c in contours.indices where !visited.contains(c) {
            let contour = contours[c]
            if contour.closed && contour.excludesFill != true && (inheritedFill || contour.regionPaint != nil) {
                let group = contours.indices.filter { contours[$0].closed && contours[$0].excludesFill != true && contours[$0].regionPaint == contour.regionPaint }
                visited.formUnion(group)
                let path = CGMutablePath()
                for member in group { path.addPath(contourPath(member).cgPath) }
                if !path.intersects(brush) { result.append(contentsOf: group.map { contours[$0] }); continue }
                var parts = Self.readContours(path.subtracting(brush))
                for i in parts.indices { parts[i].regionPaint = contour.regionPaint }
                result.append(contentsOf: parts)
                continue
            }
            var pieces: [[Cubic]] = [], run: [Cubic] = [], changed = false
            for v in edges(in: c) {
                let segment = cubic(.init(contour: c, vertex: v))
                var ranges: [ClosedRange<CGFloat>] = []
                func keep(_ low: CGFloat, _ high: CGFloat) {
                    if let last = ranges.last, last.upperBound == low { ranges[ranges.count-1] = last.lowerBound...high }
                    else { ranges.append(low...high) }
                }
                func clip(_ curve: Cubic, _ low: CGFloat, _ high: CGFloat, depth: Int) {
                    let controls = [curve.a, curve.b, curve.c, curve.d]
                    let reach = controls.map { curve.a.distance(to: $0) }.max() ?? 0
                    if distance(curve.a) > radius+reach { keep(low,high); return }
                    let inside = controls.allSatisfy { distance($0) <= radius }
                    if inside || reach < radius/32 || depth == 18 {
                        if inside || distance(curve.point(0.5)) <= radius { changed = true }
                        else { keep(low,high) }
                    } else {
                        let (left,right) = curve.split(0.5), mid = (low+high)/2
                        clip(left,low,mid,depth:depth+1)
                        clip(right,mid,high,depth:depth+1)
                    }
                }
                clip(segment,0,1,depth:0)
                for range in ranges {
                    if range.lowerBound != 0 && !run.isEmpty { pieces.append(run); run = [] }
                    if range == 0...1 { run.append(segment) }
                    else {
                        let left = segment.split(range.upperBound).0
                        run.append(left.split(range.lowerBound/range.upperBound).1)
                    }
                }
                if ranges.last?.upperBound != 1 && !run.isEmpty { pieces.append(run); run = [] }
            }
            guard changed else { result.append(contours[c]); continue }
            if !run.isEmpty { pieces.append(run) }
            if contours[c].closed, pieces.count > 1, pieces.last?.last?.d == pieces.first?.first?.a {
                let last = pieces.removeLast()
                pieces[0] = last + pieces[0]
            }
            for piece in pieces {
                var points = [Vertex(point: piece[0].a)]
                for curve in piece {
                    points[points.count-1].outgoing = curve.b
                    points.append(Vertex(point: curve.d, incoming: curve.c))
                }
                result.append(.init(vertices: points, closed: false))
            }
        }
        contours = result
    }
}

private extension CGRect {
    static func enclosing(_ points: [CGPoint]) -> CGRect {
        points.reduce(.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }
}

extension EditableVector {
    static func readContours(_ path: CGPath) -> [Contour] {
        var result: [Contour] = [], vertices: [Vertex] = []
        func finish(closed: Bool) {
            if closed, vertices.count > 1, vertices.first?.point == vertices.last?.point {
                let closing = vertices.removeLast()
                vertices[0].incoming = closing.incoming
            }
            if vertices.count >= 2 {
                for i in vertices.indices {
                    if vertices[i].incoming == nil, closed || i > 0 { vertices[i].incoming = vertices[i].point }
                    if vertices[i].outgoing == nil, closed || i+1 < vertices.count { vertices[i].outgoing = vertices[i].point }
                }
                result.append(.init(vertices: vertices, closed: closed))
            }
            vertices = []
        }
        path.applyWithBlock { element in
            let e = element.pointee, p = e.points
            switch e.type {
            case .moveToPoint: finish(closed: false); vertices = [Vertex(point: p[0])]
            case .addLineToPoint: vertices.append(Vertex(point: p[0]))
            case .addQuadCurveToPoint:
                guard let last = vertices.last else { return }
                vertices[vertices.count-1].outgoing = last.point.mix(p[0], 2/3)
                vertices.append(Vertex(point: p[1], incoming: p[1].mix(p[0], 2/3)))
            case .addCurveToPoint:
                guard !vertices.isEmpty else { return }
                vertices[vertices.count-1].outgoing = p[0]
                vertices.append(Vertex(point: p[2], incoming: p[1]))
            case .closeSubpath: finish(closed: true)
            @unknown default: break
            }
        }
        finish(closed: false)
        return result
    }
}

extension EditableVector {
    mutating func translate(_ selection: Set<Index>, dx: CGFloat, dy: CGFloat) {
        for target in markers where target.part == .anchor && selection.contains(target.index) {
            drag(target, dx: dx, dy: dy, option: false)
        }
    }

    func region(at point: CGPoint) -> Int? {
        // Prefer the innermost closed contour when filled outlines are nested.
        var best: Int?, bestArea = CGFloat.infinity
        for c in contours.indices where contours[c].closed {
            let path = contourPath(c), area = path.bounds.width * path.bounds.height
            if area <= bestArea, path.contains(point) { bestArea = area; best = c }
        }
        return best
    }
}

enum PathOperation: String, CaseIterable, Codable {
    case union = "Union", subtract = "Subtract front", intersect = "Intersect", exclude = "Exclude overlap"

    func apply(to page: inout Artboard, selection: Set<UUID>) throws -> UUID {
        let graph = page.scene
        let items = graph.ordered.filter { selection.contains($0.id) }
        guard items.count > 1, items.count == selection.count, let base = items.first, var vector = EditableVector(base),
              items.allSatisfy({ $0.layer.kind.supportsPointEditing && $0.layer.hasClosedOutline && $0.layer.parentID == base.layer.parentID && !$0.locked && $0.visible }) else {
            throw AssistantError("Select two or more unlocked closed shapes with the same parent.")
        }
        var path = base.pathInPage().cgPath
        for item in items.dropFirst() {
            let operand = item.pathInPage().cgPath
            switch self {
            case .union: path = path.union(operand)
            case .subtract: path = path.subtracting(operand)
            case .intersect: path = path.intersection(operand)
            case .exclude: path = path.symmetricDifference(operand)
            }
        }
        vector.contours = EditableVector.readContours(path)
        guard !vector.contours.isEmpty else { throw AssistantError("These shapes produce an empty path.") }
        var result = base.layer
        vector.write(to: &result)
        page.removeBranches(selection.subtracting([result.id]))
        if let i = page.layers.firstIndex(where: { $0.id == result.id }) { page.layers[i] = result }
        return result.id
    }
}
