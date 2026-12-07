import AppKit

/// Indices are in drawing order (back to front), independent of the inspector's display order.
struct PaintRows: Equatable {
    let layerID: UUID
    let source: CopiedPaint.Source
    var anchor: Int
    var indices: IndexSet

    init(layer: UUID, source: CopiedPaint.Source, index: Int) {
        layerID = layer
        self.source = source
        anchor = index
        indices = [index]
    }

    func belongs(to layer: UUID, _ stack: CopiedPaint.Source) -> Bool {
        layerID == layer && source == stack
    }

    static func selecting(_ index: Int, layer: UUID, source: CopiedPaint.Source, extending: Bool, previous: Self?) -> Self {
        if extending, var previous, previous.belongs(to: layer, source) {
            previous.indices = IndexSet(integersIn: min(index, previous.anchor)...max(index, previous.anchor))
            return previous
        }
        return Self(layer: layer, source: source, index: index)
    }
}

enum GradientHandle: CaseIterable { case start, end, width }

extension LayerPaint {
    var isGradient: Bool { [.linear, .radial, .angular, .diamond].contains(kind) }

    func gradientPoint(_ handle: GradientHandle) -> CGPoint {
        if kind == .linear {
            return handle == .start ? endpoints.0 : endpoints.1
        }
        let center = CGPoint(x: centerX, y: centerY)
        guard handle != .start else { return center }
        let radians = angle * .pi / 180
        let radius = length / 2
        if handle == .width {
            let side = radius * (radialAspect ?? 1)
            return CGPoint(x: center.x - sin(radians) * side, y: center.y + cos(radians) * side)
        }
        return CGPoint(x: center.x + cos(radians) * radius, y: center.y + sin(radians) * radius)
    }

    mutating func moveGradientHandle(_ handle: GradientHandle, to point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        if kind != .linear && handle == .start {
            centerX = point.x
            centerY = point.y
            return
        }
        if handle == .width {
            let radians = angle * .pi / 180
            let perpendicular = -(point.x - centerX) * sin(radians) + (point.y - centerY) * cos(radians)
            radialAspect = min(1000, max(0.001, abs(perpendicular) / (length / 2)))
            return
        }
        let a = handle == .start ? point : gradientPoint(.start)
        let b = handle == .end ? point : gradientPoint(.end)
        let dx = b.x - a.x, dy = b.y - a.y
        let distance = hypot(dx, dy)
        guard distance > 0.0001 else { return }
        let radians = atan2(dy, dx)
        angle = radians * 180 / .pi
        if kind == .linear {
            centerX = (a.x + b.x) / 2
            centerY = (a.y + b.y) / 2
            length = distance / (abs(cos(radians)) + abs(sin(radians)))
        } else {
            length = distance * 2
        }
    }
}

/// Converts between paint coordinates and resolved page coordinates, including nested frames.
struct CanvasGradient {
    let rows: PaintRows
    let transform: CGAffineTransform
    let index: Int
    let rect: CGRect
    var paint: LayerPaint

    init?(_ rows: PaintRows?, selection: Set<UUID>, scene: PageScene) {
        guard let rows, rows.indices.count == 1, let index = rows.indices.first,
              selection == [rows.layerID], let item = scene.byID[rows.layerID], item.visible, !item.locked else { return nil }
        transform = item.toPage
        self.rows = rows
        self.index = index
        switch rows.source {
        case .fill:
            let fills = item.layer.fillStack
            guard fills.indices.contains(index), fills[index].hidden != true else { return nil }
            paint = fills[index]
            rect = item.layer.kind == .pencil ? item.layer.rect.insetBy(dx: -item.layer.strokeWidth/2, dy: -item.layer.strokeWidth/2) : item.layer.rect
        case .stroke:
            let strokes = item.layer.strokeStack
            guard strokes.indices.contains(index), strokes[index].visible else { return nil }
            paint = strokes[index].paint
            rect = item.layer.strokeOutline(strokes[index]).boundingBoxOfPath
        }
        guard paint.isGradient, !rect.isEmpty else { return nil }
    }

    enum Target: Equatable { case axis(GradientHandle), stop(UUID) }
    struct Marker {
        let target: Target
        let anchor: CGPoint
        var center: CGPoint
        let color: NSColor?
    }

    // An endpoint at exactly 0% or 100% shares the existing axis handle.
    // All other stops get their own marker, even when several occupy the same position.
    func markers(scale: CGFloat) -> [Marker] {
        let start = position(.start), end = position(.end)
        let dx = end.x - start.x, dy = end.y - start.y
        let length = max(0.000001, hypot(dx, dy))
        let sorted = paint.sorted
        let first = sorted.first.flatMap { $0.position == 0 ? $0 : nil }
        let last = sorted.last.flatMap { $0.position == 1 ? $0 : nil }
        var result = [Marker(target: .axis(.start), anchor: start, center: start, color: first?.color),
                      Marker(target: .axis(.end), anchor: end, center: end, color: last?.color)]
        if paint.kind == .radial {
            let side = position(.width)
            result.append(Marker(target: .axis(.width), anchor: side, center: side, color: nil))
        }
        for stop in sorted where stop.id != first?.id && stop.id != last?.id {
            let anchor = CGPoint(x: start.x + dx * stop.position, y: start.y + dy * stop.position)
            var center = anchor
            let step = 14 / scale
            // Offset only crowded markers. A leader still points at the exact stop.
            while result.contains(where: { hypot(center.x - $0.center.x, center.y - $0.center.y) < step * 0.95 }) {
                center.x += dy / length * step
                center.y -= dx / length * step
                if length <= 0.000001 { center.y -= step }
            }
            result.append(Marker(target: .stop(stop.id), anchor: anchor, center: center, color: stop.color))
        }
        return result
    }

    func position(_ handle: GradientHandle) -> CGPoint {
        let p = paint.gradientPoint(handle)
        return CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height).applying(transform)
    }

    func hit(_ point: CGPoint, scale: CGFloat) -> Target? {
        func distance(_ marker: Marker) -> CGFloat { hypot(marker.center.x - point.x, marker.center.y - point.y) }
        return markers(scale: scale).min { distance($0) < distance($1) }.flatMap { distance($0) * scale <= 10 ? $0.target : nil }
    }

    func applying(_ target: Target, delta: CGPoint, to board: inout Artboard) {
        guard let layer = board.layers.firstIndex(where: { $0.id == rows.layerID }) else { return }
        var updated = paint
        switch target {
        case .axis(let handle):
            let t = transform.inverted()
            let delta = CGPoint(x:t.a*delta.x+t.c*delta.y,y:t.b*delta.x+t.d*delta.y)
            let initial = paint.gradientPoint(handle)
            updated.moveGradientHandle(handle, to: CGPoint(x: initial.x + delta.x / rect.width, y: initial.y + delta.y / rect.height))
        case .stop(let id):
            guard let i = paint.stops.firstIndex(where: { $0.id == id }) else { return }
            let a = position(.start), b = position(.end)
            let dx = b.x - a.x, dy = b.y - a.y, squared = dx * dx + dy * dy
            guard squared > 0 else { return }
            updated.stops[i].position = min(1, max(0, paint.stops[i].position + (delta.x * dx + delta.y * dy) / squared))
        }
        guard updated.isValid, updated != paint else { return }
        updated.colorVariable = nil
        switch rows.source {
        case .fill:
            var list = board.layers[layer].fillStack
            guard list.indices.contains(index) else { return }
            list[index] = updated
            board.layers[layer].setFills(list)
        case .stroke:
            var list = board.layers[layer].strokeStack
            guard list.indices.contains(index) else { return }
            list[index].paint = updated
            board.layers[layer].setStrokes(list)
        }
    }

    func draw(scale: CGFloat) {
        let line = NSBezierPath()
        let visible = markers(scale: scale)
        line.move(to: position(.start)); line.line(to: position(.end))
        if paint.kind == .radial { line.move(to: position(.start)); line.line(to: position(.width)) }
        for marker in visible where marker.anchor != marker.center {
            line.move(to: marker.anchor); line.line(to: marker.center)
        }
        NSColor.black.withAlphaComponent(0.65).setStroke()
        line.lineWidth = 3 / scale
        line.stroke()
        NSColor.white.setStroke()
        line.lineWidth = 1 / scale
        line.stroke()
        for marker in visible {
            let p = marker.center
            let radius: CGFloat
            switch marker.target {
            case .axis(.width): radius = 4 / scale
            case .stop: radius = 5 / scale
            default: radius = 6 / scale
            }
            let dot = NSBezierPath(ovalIn: CGRect(x: p.x-radius, y: p.y-radius, width: 2*radius, height: 2*radius))
            NSColor.black.withAlphaComponent(0.8).setStroke()
            dot.lineWidth = 4 / scale
            dot.stroke()
            NSColor.white.setFill()
            dot.fill()
            if let color = marker.color {
                if color.alphaComponent < 1 {
                    NSGraphicsContext.saveGraphicsState()
                    dot.addClip()
                    NSColor.lightGray.setFill()
                    NSBezierPath(rect: CGRect(x: p.x-radius, y: p.y-radius, width: radius, height: radius)).fill()
                    NSBezierPath(rect: CGRect(x: p.x, y: p.y, width: radius, height: radius)).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }
                color.setFill()
                dot.fill()
            }
            NSColor.white.setStroke()
            dot.lineWidth = 1.5 / scale
            dot.stroke()
        }
    }
}
