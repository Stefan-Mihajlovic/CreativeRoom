import AppKit

enum MaskMode: String, Codable, CaseIterable { case vector = "Vector", alpha = "Alpha" }

extension PathOperation {
    func combine(_ a: CGPath, _ b: CGPath) -> CGPath {
        switch self {
        case .union: a.union(b)
        case .subtract: a.subtracting(b)
        case .intersect: a.intersection(b)
        case .exclude: a.symmetricDifference(b)
        }
    }
    func applyLive(to page: inout Artboard, selection: Set<UUID>) throws -> UUID {
        let entries = page.layers.filter { selection.contains($0.id) }
        guard entries.count > 1, entries.allSatisfy({ $0.hasClosedOutline && !$0.locked }), let first = entries.first,
              Set(entries.map(\.parentID)).count == 1,
              let id = page.wrap(selection) else { throw AssistantError("Select two or more closed shapes with the same parent.") }
        if let i = page.layers.firstIndex(where: { $0.id == id }) {
            page.layers[i].booleanOperation = self
            page.layers[i].name = rawValue
            page.layers[i].setFills(first.fillStack)
            page.layers[i].clipsContent = false
        }
        return id
    }
}

/// Resolve boolean outlines without mutating source operands. Used by both the
/// canvas scene and exports, so dragging an operand updates its result immediately.
func resolvedBooleanLayers(_ source: [Layer]) -> [Layer] {
    guard source.contains(where: { $0.booleanOperation != nil }) else { return source }
    let children = Dictionary(grouping:source,by:\.parentID)
    var resolved: [UUID:Layer] = [:]
    func resolve(_ input: Layer, ancestors: Set<UUID>) -> Layer {
        if let cached = resolved[input.id] { return cached }
        guard let operation = input.booleanOperation, !ancestors.contains(input.id) else { return input }
        var output = input
        let operands = (children[input.id] ?? []).filter(\.visible).map { resolve($0,ancestors:ancestors.union([input.id])) }
        let paths = operands.map { operand -> CGPath in
            var t = operand.turn
            var path = operand.path().cgPath.copy(using:&t)!
            for stroke in operand.strokeStack where stroke.visible && stroke.width > 0 {
                path = path.union(operand.strokeOutline(stroke).copy(using:&t)!)
            }
            return path
        }
        let path = paths.dropFirst().reduce(paths.first ?? CGMutablePath()) { operation.combine($0,$1) }
        let contours = EditableVector.readContours(path)
        func unit(_ p: CGPoint) -> CGPoint { CGPoint(x:p.x/max(1,input.width),y:p.y/max(1,input.height)) }
        output.contours = contours.compactMap { contour in
            guard let first = contour.vertices.first else { return nil }
            var edges: [VectorContour.Edge] = []
            for i in contour.vertices.indices {
                let a = contour.vertices[i], b = contour.vertices[(i+1)%contour.vertices.count]
                edges.append(.init(to:unit(b.point),control1:unit(a.outgoing ?? a.point),control2:unit(b.incoming ?? b.point)))
            }
            return VectorContour(start:unit(first.point),edges:edges,closed:true)
        }
        resolved[input.id] = output
        return output
    }
    return source.map { resolve($0,ancestors:[]) }
}
