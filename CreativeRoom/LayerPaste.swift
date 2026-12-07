import AppKit

/// Additional native clipboard data. The layer payload itself stays in page coordinates
/// so older versions and external applications can still read it.
struct LayerPasteSource: Codable {
    struct Root: Codable {
        let parent: UUID?
        let parentSize: CGSize?
        let origin: CGPoint
        let angle: Double
        let flippedX, flippedY: Bool?
    }

    let page: UUID
    let roots: [UUID: Root]

    init(scene: PageScene, selection: Set<UUID>, page: UUID) {
        self.page = page
        roots = Dictionary(uniqueKeysWithValues: scene.roots(of: selection).compactMap { id in
            guard let layer = scene.byID[id]?.layer else { return nil }
            let size = layer.parentID.flatMap { scene.byID[$0]?.layer.rect.size }
            return (id, Root(parent: layer.parentID, parentSize: size, origin: layer.rect.origin,
                             angle: layer.angle, flippedX: layer.flippedX, flippedY: layer.flippedY))
        })
    }
}

enum LayerPasteMode {
    case normal, here(CGPoint), overSelection
}

private struct PasteTarget {
    var parent: UUID?
    var after: UUID?
    var point: CGPoint? // Page-space top left for an explicit placement.

    func position(_ group: [Layer], from source: LayerPasteSource?, in parent: PlacedLayer?,
                  centerInView: Bool, canvasCenter: CGPoint, nearby: CGRect) -> [Layer] {
        var local = group
        let hasOrigin = group.allSatisfy { source?.roots[$0.id] != nil }
        // For relative placement, restore the original parent-space pose.
        // Explicit cursor placement instead retains the page-space orientation.
        let relative = point == nil && parent != nil && hasOrigin
        if relative {
            for i in local.indices {
                guard let pose = source?.roots[local[i].id] else { continue }
                local[i].x = pose.origin.x; local[i].y = pose.origin.y
                local[i].setAngle(pose.angle)
                local[i].flippedX = pose.flippedX; local[i].flippedY = pose.flippedY
            }
        }
        let box = local.reduce(CGRect.null) { $0.union($1.rect.applying($1.turn)) }
        var origin = point ?? box.origin
        if point == nil, let parent {
            if relative {
                let size = parent.layer.rect.size
                let old = source?.roots[group[0].id]?.parentSize
                origin = CGPoint(x: coordinate(box.minX, box.width, size.width, old?.width),
                                 y: coordinate(box.minY, box.height, size.height, old?.height))
            } else {
                origin = CGPoint(x: parent.rect.midX - box.width / 2, y: parent.rect.midY - box.height / 2)
            }
            if centerInView {
                let center = relative ? canvasCenter.applying(parent.childToPage.inverted()) : canvasCenter
                origin = CGPoint(x: center.x - box.width / 2, y: center.y - box.height / 2)
            }
        } else if point == nil && !nearby.intersects(box) {
            origin = CGPoint(x: canvasCenter.x - box.width / 2, y: canvasCenter.y - box.height / 2)
        }
        return local.map { original in
            var layer = original
            if point != nil, parent?.layer.stack != nil {
                layer.absolutePosition = true
            }
            layer.x += origin.x - box.minX; layer.y += origin.y - box.minY
            if relative, let parent {
                let center = CGPoint(x: layer.rect.midX, y: layer.rect.midY).applying(parent.childToPage)
                let orientation = layer.turn.concatenating(parent.childToPage)
                layer.x = center.x - layer.width / 2; layer.y = center.y - layer.height / 2
                layer.setOrientation(orientation, flipX: layer.flippedX == true)
            }
            return layer
        }
    }

    private func coordinate(_ start: CGFloat, _ span: CGFloat, _ limit: CGFloat, _ original: CGFloat?) -> CGFloat {
        let overflowedAtSource = original.map { start < -0.000001 || start + span > $0 + 0.000001 } ?? false
        if overflowedAtSource || (start >= -0.000001 && start + span <= limit + 0.000001) { return start }
        return (limit - span) / 2
    }
}

extension Artboard {
    /// Resolve all destinations against the original scene before inserting any copies.
    mutating func pasteLayers(_ layersToPaste: [Layer], source: LayerPasteSource?, importing: Bool,
                              selection: Set<UUID>, viewport: CGRect, mode: LayerPasteMode) -> Set<UUID> {
        guard !layersToPaste.isEmpty, Self.validLayers(layersToPaste), !viewport.isEmpty else { return [] }
        let graph = scene
        let copied = Artboard(layers: layersToPaste).scene
        let roots = copied.children[nil] ?? []
        let selectedIDs = graph.roots(of: selection)
        let selected = graph.ordered.filter { selectedIDs.contains($0.id) }
        let samePage = !importing && source?.page == id
        let near = viewport.insetBy(dx: -viewport.width / 4, dy: -viewport.height / 4)
        let canvasCenter = CGPoint(x: viewport.midX, y: viewport.midY)
        let sourceBox = roots.reduce(CGRect.null) { $0.union($1.rect.applying($1.turn)) }
        // Use the nearest shared parent when the selection spans multiple branches.
        let anchor = selected.last
        let commonParent = anchor.flatMap { last in
            graph.ancestors(of: last.id).first { ancestor in
                selected.allSatisfy { graph.ancestors(of: $0.id).contains(ancestor) }
            }
        }
        let sibling = anchor.flatMap { last in
            ([last.id] + graph.ancestors(of: last.id)).first { graph.byID[$0]?.layer.parentID == commonParent }
        }
        let centered = CGPoint(x: canvasCenter.x - sourceBox.width / 2, y: canvasCenter.y - sourceBox.height / 2)
        var targets: [PasteTarget]
        switch mode {
        case .here(let point):
            var parent = graph.frame(at: point)
            if let frame = parent.flatMap({ graph.byID[$0] }), frame.layer.stack != nil { parent = frame.layer.parentID }
            targets = [PasteTarget(parent: parent, point: point)]
        case .overSelection:
            if !selected.isEmpty {
                let box = selected.reduce(CGRect.null) { $0.union($1.visualRect) }
                targets = [PasteTarget(parent: commonParent, after: sibling, point: box.origin)]
            } else {
                targets = [PasteTarget(point: centered)]
            }
        case .normal:
            if selected.isEmpty {
                if samePage, near.intersects(sourceBox) {
                    // Preserve separate source parents on an ordinary same-page paste.
                    var seen = Set<UUID?>()
                    targets = roots.compactMap { root in
                        let originalParent = source?.roots[root.id]?.parent
                        let parent = originalParent.flatMap { graph.byID[$0]?.id }
                        return seen.insert(parent).inserted ? PasteTarget(parent: parent) : nil
                    }
                } else {
                    targets = [PasteTarget(point: centered)]
                }
            } else if selected.allSatisfy({ $0.layer.kind == .frame && !(samePage && copied.byID[$0.id] != nil) }) {
                targets = selected.filter { !$0.locked }.map { PasteTarget(parent: $0.id) }
            } else {
                targets = [PasteTarget(parent: commonParent, after: sibling)]
            }
            if targets.count == 1, let parent = targets[0].parent.flatMap({ graph.byID[$0] }),
               !near.intersects(parent.visualRect) {
                targets = [PasteTarget(point: centered)]
            }
        }
        guard !targets.isEmpty else { return [] }

        // A source frame is one batch. Cycle batches across destination frames,
        // assigning any surplus to the final destination in the same operation.
        var groups = [[Layer]]()
        var groupIndex = [UUID?: Int]()
        for root in roots {
            let key = source?.roots[root.id]?.parent
            if let index = groupIndex[key] { groups[index].append(root) }
            else { groupIndex[key] = groups.count; groups.append([root]) }
        }
        var result = Set<UUID>()
        for (index, target) in targets.enumerated() {
            let parent = target.parent.flatMap { graph.byID[$0] }
            if let parent, parent.locked || parent.layer.instanceOf != nil ||
                graph.ancestors(of: parent.id).contains(where: { graph.byID[$0]?.layer.instanceOf != nil }) { continue }
            let assigned: [[Layer]]
            if target.point != nil { assigned = [roots] }
            else if selected.isEmpty && samePage {
                assigned = groups.filter { group in
                    let original = group.first.flatMap { source?.roots[$0.id]?.parent }
                    return original.flatMap { graph.byID[$0]?.id } == target.parent
                }
            } else if index == targets.count - 1 && groups.count > targets.count {
                assigned = Array(groups[index...])
            } else { assigned = [groups[index % groups.count]] }

            var updated = [UUID: Layer]()
            for group in assigned {
                let centerInView = parent.map { selectedIDs.contains($0.id) && $0.visualRect.contains(viewport) } ?? false
                let placed = target.position(group, from: source, in: parent, centerInView: centerInView,
                                             canvasCenter: canvasCenter, nearby: near)
                for layer in placed { updated[layer.id] = layer }
            }
            var insertion = target
            if case .normal = mode, targets.count == 1, let parent, parent.layer.stack == nil,
               !parent.visualRect.contains(viewport) {
                let placed = updated.values.reduce(CGRect.null) { $0.union($1.rect.applying($1.turn)) }
                // An intentionally overflowing child stays attached to its frame.
                if placed.intersects(parent.visualRect), !near.intersects(placed) {
                    insertion = PasteTarget()
                    for id in Array(updated.keys) {
                        updated[id]?.x += canvasCenter.x - placed.midX
                        updated[id]?.y += canvasCenter.y - placed.midY
                    }
                }
            }
            let branch = copied.subtree(Set(updated.keys)).map { updated[$0.id] ?? $0.layer }
            let start = layers.count
            let ids = insertCopies(branch, in: insertion.parent, offset: 0, importing: importing)
            if let anchor = insertion.after, let slot = layers[..<start].firstIndex(where: { $0.id == anchor }) {
                let inserted = Array(layers[start...])
                layers.removeSubrange(start...)
                layers.insert(contentsOf: inserted, at: slot + 1)
            }
            result.formUnion(ids)
        }
        if !result.isEmpty { reflow() }
        return result
    }
}
