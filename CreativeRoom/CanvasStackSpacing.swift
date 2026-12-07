import AppKit

struct CanvasStackSpacing {
    let frame: UUID
    let property: NumberProperty
    let point: CGPoint
    let transform: CGAffineTransform
    let horizontal: Bool
    let initial: Double

    static func handles(_ selection: Set<UUID>, scene: PageScene, scale: Double) -> [Self] {
        guard selection.count == 1, let id = selection.first, let item = scene.byID[id],
              let flow = item.layer.stack, !item.locked, item.visible else { return [] }
        let w = item.layer.width, h = item.layer.height, inset = 10 / scale
        guard min(w, h) > inset * 2 else { return [] }
        var handles: [Self] = []
        func add(_ key: NumberProperty, _ x: Double, _ y: Double, horizontal: Bool) {
            let p = CGPoint(x: x, y: y).applying(item.childToPage)
            guard item.allowsHit(at: p), let value = key.read(item.layer) else { return }
            handles.append(Self(frame: id, property: key, point: p, transform: item.childToPage,
                                horizontal: horizontal, initial: value))
        }
        func edge(_ value: Double, _ dimension: Double) -> Double { min(dimension / 3, max(inset, value / 2)) }
        add(.left, edge(flow.left ?? flow.padding, w), h / 2, horizontal: true)
        add(.right, w - edge(flow.right ?? flow.padding, w), h / 2, horizontal: true)
        add(.top, w / 2, edge(flow.top ?? flow.padding, h), horizontal: false)
        add(.bottom, w / 2, h - edge(flow.bottom ?? flow.padding, h), horizontal: false)
        let children = (scene.children[id] ?? []).filter { $0.visible && $0.absolutePosition != true }
        func gaps(_ ordered: [Layer], horizontal: Bool, key: NumberProperty) {
            for (a, b) in zip(ordered, ordered.dropFirst()) {
                let r = a.rect, s = b.rect
                let lo = horizontal ? max(r.minY,s.minY) : max(r.minX,s.minX)
                let hi = horizontal ? min(r.maxY,s.maxY) : min(r.maxX,s.maxX)
                let end = horizontal ? r.maxX : r.maxY, start = horizontal ? s.minX : s.minY
                guard hi > lo, start >= end else { continue }
                let main = (end + start) / 2, cross = (lo + hi) / 2
                add(key, horizontal ? main : cross, horizontal ? cross : main, horizontal: horizontal)
            }
        }
        let horizontal = flow.axis != .vertical
        if flow.spaceBetween != true || flow.axis == .grid {
            let ordered = children.sorted { a,b in
                horizontal ? (a.y,a.x) < (b.y,b.x) : (a.x,a.y) < (b.x,b.y)
            }
            gaps(flow.wrap == true || flow.axis == .grid ? ordered : children, horizontal: horizontal, key: .gap)
        }
        if flow.axis == .grid || flow.wrap == true {
            gaps(children.sorted { a,b in horizontal ? (a.x,a.y) < (b.x,b.y) : (a.y,a.x) < (b.y,b.x) },
                 horizontal: !horizontal, key: .crossGap)
        }
        return handles
    }

    func apply(dx: Double, dy: Double, to page: inout Artboard) {
        guard let i = page.layers.firstIndex(where: { $0.id == frame }), page.layers[i].stack != nil else { return }
        let t = transform.inverted()
        let delta = horizontal ? t.a * dx + t.c * dy : t.b * dx + t.d * dy
        let sign = property == .right || property == .bottom ? -1.0 : 1.0
        let value = min(property.range.upperBound, max(0, (initial + sign * delta).rounded()))
        page.layers[i].numberVariables?[property.rawValue] = nil
        property.write(value, to: &page.layers[i])
        page.reflow()
    }
}
