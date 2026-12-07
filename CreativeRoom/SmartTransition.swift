import AppKit

/// Frame names may differ. Pair their descendants within each matching parent by
/// name, kind and sibling order, so repeated labels in separate groups stay separate.
struct SmartTransition {
    let source: Artboard
    let destination: Artboard
    private let sourceForDestination: [UUID: Layer]
    private let exiting: [Layer]

    init(from source: Artboard, to destination: Artboard) {
        self.source = source
        self.destination = destination
        let old = Dictionary(grouping: source.layers, by: \.parentID)
        let new = Dictionary(grouping: destination.layers, by: \.parentID)
        var matched: [UUID: Layer] = [:], newParent: [UUID: UUID] = [:]
        struct Name: Hashable { let name: String; let kind: ShapeKind }
        func pair(_ a: Layer, _ b: Layer) {
            matched[b.id] = a
            newParent[a.id] = b.id
            var buckets = Dictionary(grouping: (old[a.id] ?? []).reversed(), by: { Name(name: $0.name, kind: $0.kind) })
            for child in new[b.id] ?? [] {
                let key = Name(name: child.name, kind: child.kind)
                if let peer = buckets[key]?.popLast() { pair(peer, child) }
            }
        }
        if let a = old[nil]?.first, let b = new[nil]?.first { pair(a, b) }
        sourceForDestination = matched
        // A duplicate frame or nested-frame destination may share layer IDs with
        // the source. Allocate independent transient IDs for unmatched old branches.
        let missing = source.layers.filter { newParent[$0.id] == nil }
        let exitIDs = Dictionary(uniqueKeysWithValues: missing.map { ($0.id, UUID()) })
        exiting = missing.map { item in
            var layer = item
            layer.id = exitIDs[item.id]!
            layer.parentID = item.parentID.flatMap { newParent[$0] ?? exitIDs[$0] }
            return layer
        }
    }
    func sample(_ progress: Double, motion: PrototypeMotion = PrototypeMotion()) -> Artboard {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b-a)*progress }
        let fade = min(1, max(0, progress))
        func hex(_ a: String, _ b: String) -> String {
            guard a != b, let left = Int(a, radix: 16), let right = Int(b, radix: 16) else { return b }
            return [16,8,0].map { shift in
                let v = mix(Double((left >> shift) & 255), Double((right >> shift) & 255))
                return String(format: "%02X", Int(min(255,max(0,v.rounded()))))
            }.joined()
        }
        var result = destination
        result.width = max(1, mix(source.width, destination.width))
        result.height = max(1, mix(source.height, destination.height))
        let matchedIDs = sourceForDestination
        let placement = motion.placement(progress)
        func enterOrExit(_ layer: inout Layer, entering: Bool) {
            if motion.animation.directional {
                let offset = entering ? placement.new : placement.old
                layer.x += result.width * offset * motion.direction.vector.width
                layer.y += result.height * offset * motion.direction.vector.height
                layer.opacity *= entering ? placement.newAlpha : placement.oldAlpha
            } else { layer.opacity *= entering ? fade : 1-fade }
        }
        result.layers = exiting.map { item in
            var layer = item
            if item.parentID.map({ matchedIDs[$0] != nil }) ?? true { enterOrExit(&layer, entering: false) }
            return layer
        } + destination.layers.map { item in
            var layer = item
            guard let a = matchedIDs[item.id] else {
                if item.parentID.map({ matchedIDs[$0] != nil }) ?? true { enterOrExit(&layer, entering: true) }
                return layer
            }
            layer.visible = a.visible || item.visible
            layer.opacity = min(1, max(0, mix(a.visible ? a.opacity : 0, item.visible ? item.opacity : 0)))
            layer.x = mix(a.x, item.x); layer.y = mix(a.y, item.y)
            layer.width = max(0.01, mix(a.width, item.width)); layer.height = max(0.01, mix(a.height, item.height))
            layer.setAngle(a.angle + mix(0, Layer.normalizedAngle(item.angle - a.angle)))
            layer.corner = max(0, mix(a.corner, item.corner))
            if a.cornerRadii != nil || item.cornerRadii != nil {
                let from = a.resolvedCorners, to = item.resolvedCorners
                layer.cornerRadii = CornerRadii(topLeft: mix(from.topLeft, to.topLeft), topRight: mix(from.topRight, to.topRight),
                                                bottomRight: mix(from.bottomRight, to.bottomRight), bottomLeft: mix(from.bottomLeft, to.bottomLeft))
            }
            layer.fontSize = max(1, mix(a.fontSize, item.fontSize))
            layer.fill = hex(a.fill, item.fill)
            layer.stroke = hex(a.stroke, item.stroke); layer.strokeWidth = max(0, mix(a.strokeWidth, item.strokeWidth))
            if item.paint != nil || a.paint != nil {
                let left = a.paint ?? LayerPaint(a.fill), right = item.paint ?? LayerPaint(item.fill)
                if left.kind == right.kind, left.stops.count == right.stops.count, left.imageData == right.imageData {
                    var paint = right
                    paint.opacity = min(1, max(0, mix(left.opacity ?? 1, right.opacity ?? 1)))
                    paint.angle = mix(left.angle, right.angle)
                    paint.centerX = mix(left.centerX, right.centerX); paint.centerY = mix(left.centerY, right.centerY)
                    paint.length = max(0.00001, mix(left.length, right.length))
                    paint.pitch = max(0.01, mix(left.pitch, right.pitch))
                    for i in paint.stops.indices {
                        let start = left.stops[i], end = right.stops[i]
                        paint.stops[i].hex = hex(start.hex, end.hex)
                        paint.stops[i].alpha = min(1, max(0, mix(start.alpha, end.alpha)))
                        paint.stops[i].position = min(1, max(0, mix(start.position, end.position)))
                    }
                    layer.paint = paint
                } else {
                    // Composite unlike fill types at the interpolated geometry.
                    var incoming = right
                    incoming.opacity = (right.opacity ?? 1)*fade
                    layer.setFills([left, incoming] + (item.extraFills ?? []))
                }
            }
            return layer
        }
        return result
    }
}
