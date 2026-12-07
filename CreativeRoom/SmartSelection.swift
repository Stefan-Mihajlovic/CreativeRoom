import AppKit

struct SmartSelection {
    let controls: [SelectionSpacing]
    let transform: CGAffineTransform
    let layers: [Layer]
    init?(_ ids: Set<UUID>, scene: PageScene) {
        let entries = scene.ordered.filter { ids.contains($0.id) && $0.visible && !$0.locked }
        guard entries.count > 1, entries.count == ids.count,
              Set(entries.map { $0.layer.parentID }).count == 1,
              entries.allSatisfy({ abs($0.layer.angle) < 0.001 }),
              entries[0].layer.parentID.flatMap({ scene.byID[$0]?.layer.stack }) == nil else { return nil }
        layers = entries.map(\.layer)
        transform = entries[0].parentToPage
        controls = SelectionSpacing.controls(for: layers).filter {
            guard let first = $0.gaps.first else { return false }
            return $0.gaps.allSatisfy { abs($0-first) < 0.5 }
        }
        if controls.isEmpty { return nil }
    }
    var gapHandles: [(SelectionSpacing, CGPoint)] {
        controls.flatMap { control in
            control.lanes.flatMap { lane in
                zip(lane,lane.dropFirst()).map { a,b in
                    let a = control.axis.project(a.rect), b = control.axis.project(b.rect)
                    let rect = control.axis.project(CGRect(x:(a.maxX+b.minX)/2,y:(max(a.minY,b.minY)+min(a.maxY,b.maxY))/2,width:0,height:0))
                    return (control, rect.origin.applying(transform))
                }
            }
        }
    }
    func reordered(_ id: UUID, toward point: CGPoint, in board: Artboard, marked: Set<UUID> = [], swap: Bool = false) -> Artboard {
        var result = board
        let localPoint = point.applying(transform.inverted())
        if controls.count > 1 || swap {
            guard let source = layers.first(where:{ $0.id == id }),
                  let target = layers.min(by:{ hypot($0.rect.midX-localPoint.x,$0.rect.midY-localPoint.y) < hypot($1.rect.midX-localPoint.x,$1.rect.midY-localPoint.y) }), target.id != id else { return result }
            if swap {
                for i in result.layers.indices {
                    if result.layers[i].id == source.id { result.layers[i].x = target.x; result.layers[i].y = target.y }
                    if result.layers[i].id == target.id { result.layers[i].x = source.x; result.layers[i].y = source.y }
                }
            } else {
                let order = layers.sorted { abs($0.y-$1.y) < 0.5 ? $0.x < $1.x : $0.y < $1.y }
                guard let from = order.firstIndex(where:{ $0.id == id }), let to = order.firstIndex(where:{ $0.id == target.id }) else { return result }
                var moved = order; moved.insert(moved.remove(at:from),at:to)
                for (slot,layer) in zip(order,moved) {
                    if let i = result.layers.firstIndex(where:{ $0.id == layer.id }) { result.layers[i].x = slot.x; result.layers[i].y = slot.y }
                }
            }
            return result
        }
        guard let control = controls.first, let lane = control.lanes.first(where: { $0.contains { $0.id == id } }),
              let source = lane.firstIndex(where: { $0.id == id }) else { return result }
        let local = point.applying(transform.inverted())
        let coordinate = control.axis == .horizontal ? local.x : local.y
        let target = lane.indices.min { abs(control.axis.project(lane[$0].rect).midX-coordinate) < abs(control.axis.project(lane[$1].rect).midX-coordinate) } ?? source
        let movingIDs = marked.isEmpty ? Set([id]) : marked
        let moving = lane.filter { movingIDs.contains($0.id) }
        var order = lane.filter { !movingIDs.contains($0.id) }
        let insertion = min(order.count,max(0,target - (moving.firstIndex(where:{ $0.id == id }) ?? 0)))
        order.insert(contentsOf:moving,at:insertion)
        var next = control.axis.project(lane[0].rect).minX
        let gap = control.gaps.first ?? 0
        for layer in order {
            if let i = result.layers.firstIndex(where: { $0.id == layer.id }) {
                if control.axis == .horizontal { result.layers[i].x = next } else { result.layers[i].y = next }
            }
            next += control.axis.project(layer.rect).width + gap
        }
        return result
    }
}

extension SmartSelection {
    func editing(_ marked: Set<UUID>, duplicate: Bool, in page: inout Artboard) -> Set<UUID> {
        let graph = page.scene
        var copies: [UUID:UUID] = [:]
        if duplicate {
            for item in layers where marked.contains(item.id) {
                copies[item.id] = page.insertCopies(graph.branchCopies([item.id]),in:item.parentID,offset:0).first
            }
        } else { page.removeBranches(marked) }
        let control = controls.first(where:{ $0.axis == .vertical }) ?? controls[0]
        for lane in control.lanes {
            var cursor = control.axis.project(lane[0].rect).minX
            for item in lane {
                let ids = duplicate ? [Optional(item.id),copies[item.id]].compactMap { $0 } : (marked.contains(item.id) ? [] : [item.id])
                for id in ids {
                    guard let i = page.layers.firstIndex(where:{ $0.id == id }) else { continue }
                    if control.axis == .horizontal { page.layers[i].x = cursor } else { page.layers[i].y = cursor }
                    cursor += control.axis.project(page.layers[i].rect).width+(control.gaps.first ?? 0)
                }
            }
        }
        return duplicate ? Set(layers.map(\.id)).union(copies.values) : Set(layers.map(\.id)).subtracting(marked)
    }
    func reflow(_ page: inout Artboard) {
        for control in controls {
            for lane in control.lanes {
                var cursor = control.axis.project(lane[0].rect).minX
                for item in lane {
                    guard let i = page.layers.firstIndex(where:{ $0.id == item.id }) else { continue }
                    if control.axis == .horizontal { page.layers[i].x = cursor } else { page.layers[i].y = cursor }
                    cursor += control.axis.project(page.layers[i].rect).width+(control.gaps.first ?? 0)
                }
            }
        }
    }
}
