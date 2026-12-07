import AppKit

/// Work in horizontal coordinates for both rows and columns.
enum SpacingAxis: CaseIterable {
    case horizontal, vertical

    func project(_ rect: CGRect) -> CGRect {
        self == .horizontal ? rect : CGRect(x: rect.minY, y: rect.minX, width: rect.height, height: rect.width)
    }

    /// Measure guides after both axes have settled. Matching edges can belong to different siblings.
    func alignmentGuides(for rect: CGRect, targets: [CGRect], scale: CGFloat) -> [CGRect] {
        let source = project(rect)
        let marks = [source.minX, source.midX, source.maxX]
        var spans = Array(repeating: CGRect.null, count: marks.count)
        for target in targets {
            let r = project(target)
            let sameEdges = abs(source.minX-r.minX) < 0.001 && abs(source.maxX-r.maxX) < 0.001
            for (index, mark) in marks.enumerated() where !(index == 1 && sameEdges) {
                if [r.minX, r.midX, r.maxX].contains(where: { abs($0-mark) < 0.001 }) {
                    spans[index] = spans[index].union(r)
                }
            }
        }
        return marks.indices.compactMap { index in
            guard !spans[index].isNull else { return nil }
            let span = source.union(spans[index])
            return project(CGRect(x: marks[index], y: span.minY, width: 1/scale, height: span.height))
        }
    }

    func snap(moving rect: CGRect, siblings: [CGRect], tolerance: CGFloat) -> GapSnap? {
        let source = project(rect)
        let lane = siblings.lazy.map(project).filter { $0.maxY > source.minY && $0.minY < source.maxY }
        func before(_ edge: CGRect) -> CGRect? {
            lane.filter { $0.maxX <= edge.minX && $0.maxY > edge.minY && $0.minY < edge.maxY }
                .max { $0.maxX < $1.maxX }
        }
        func after(_ edge: CGRect) -> CGRect? {
            lane.filter { $0.minX >= edge.maxX && $0.maxY > edge.minY && $0.minY < edge.maxY }
                .min { $0.minX < $1.minX }
        }
        let left = before(source), right = after(source)
        var best: GapSnap?
        func consider(_ delta: CGFloat, _ a: CGRect, _ b: CGRect, _ c: CGRect) {
            guard abs(delta) < tolerance, abs(delta) < abs(best?.delta ?? .infinity) else { return }
            let top = max(a.minY, b.minY, c.minY), bottom = min(a.maxY, b.maxY, c.maxY)
            guard top < bottom else { return }
            let gap = b.minX - a.maxX
            guard gap >= 0 else { return }
            let y = (top + bottom) / 2
            let spans = [CGRect(x: a.maxX, y: y, width: gap, height: 0),
                         CGRect(x: b.maxX, y: y, width: gap, height: 0)]
            best = GapSnap(delta: delta, guides: spans.map { GapGuide(axis: self, span: project($0), gap: gap) })
        }
        if let left, let right {
            let delta = ((right.minX - source.maxX) - (source.minX - left.maxX)) / 2
            consider(delta, left, source.offsetBy(dx: delta, dy: 0), right)
        }
        if let left, let outer = before(left) {
            let delta = left.maxX + left.minX - outer.maxX - source.minX
            consider(delta, outer, left, source.offsetBy(dx: delta, dy: 0))
        }
        if let right, let outer = after(right) {
            let delta = right.minX - (outer.minX - right.maxX) - source.maxX
            consider(delta, source.offsetBy(dx: delta, dy: 0), right, outer)
        }
        return best
    }
}

struct GapSnap {
    let delta: CGFloat
    let guides: [GapGuide]
}

struct GapGuide {
    let axis: SpacingAxis
    let span: CGRect
    let gap: CGFloat

    func draw(scale: CGFloat) {
        let color = NSColor(hex: "CA491F")
        let path = NSBezierPath()
        let r = axis.project(span)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            axis == .horizontal ? CGPoint(x: x, y: y) : CGPoint(x: y, y: x)
        }
        path.move(to: point(r.minX, r.midY))
        path.line(to: point(r.maxX, r.midY))
        for x in [r.minX, r.maxX] {
            path.move(to: point(x, r.midY - 3 / scale))
            path.line(to: point(x, r.midY + 3 / scale))
        }
        color.setStroke()
        path.lineWidth = 1 / scale
        path.stroke()
        let text = Double(gap).formatted(.number.grouping(.never).precision(.fractionLength(0...2))) as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10 / scale, weight: .semibold), .foregroundColor: NSColor.white]
        let size = text.size(withAttributes: attrs)
        let origin = CGPoint(x: span.midX - size.width / 2, y: span.midY - size.height / 2)
        let badge = CGRect(origin: origin, size: size).insetBy(dx: -3 / scale, dy: -1 / scale)
        color.setFill()
        NSBezierPath(roundedRect: badge, xRadius: 3 / scale, yRadius: 3 / scale).fill()
        text.draw(at: origin, withAttributes: attrs)
    }
}

/// Keep each row or column anchored at its first item. Gaps use facing edges,
/// so unequal sizes and incomplete grids can use the same inspector field.
struct SelectionSpacing {
    let axis: SpacingAxis
    let lanes: [[Layer]]

    init(_ layers: [Layer], axis: SpacingAxis, singleLane: Bool = false) {
        self.axis = axis
        let sorted = layers.sorted { axis.project($0.rect).minY < axis.project($1.rect).minY }
        var groups: [[Layer]] = []
        var crossEnd = -CGFloat.infinity
        for item in sorted {
            let r = axis.project(item.rect)
            if groups.isEmpty || (!singleLane && r.minY >= crossEnd) {
                groups.append([item])
                crossEnd = r.maxY
            } else {
                groups[groups.count - 1].append(item)
                crossEnd = min(crossEnd, r.maxY)
            }
        }
        lanes = groups.filter { $0.count > 1 }.map { row in
            row.sorted { axis.project($0.rect).minX < axis.project($1.rect).minX }
        }
    }

    static func controls(for layers: [Layer]) -> [SelectionSpacing] {
        guard layers.count > 1 else { return [] }
        let controls = SpacingAxis.allCases.map { Self(layers, axis: $0) }.filter { !$0.lanes.isEmpty }
        if !controls.isEmpty { return controls }
        // Staggered diagonal selections still have a useful primary direction.
        let centers = layers.map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) }
        let spread = centers.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        return [Self(layers, axis: spread.width >= spread.height ? .horizontal : .vertical, singleLane: true)]
    }

    var gaps: [Double] {
        lanes.flatMap { row in
            zip(row, row.dropFirst()).map { axis.project($1.rect).minX - axis.project($0.rect).maxX }
        }
    }

    func apply(_ gap: Double, to board: inout Artboard) {
        var positions: [UUID: Double] = [:]
        for row in lanes {
            var end = axis.project(row[0].rect).maxX
            for item in row.dropFirst() {
                positions[item.id] = end + gap
                end += gap + axis.project(item.rect).width
            }
        }
        for i in board.layers.indices {
            guard let position = positions[board.layers[i].id] else { continue }
            if axis == .horizontal { board.layers[i].x = position } else { board.layers[i].y = position }
        }
    }
}
