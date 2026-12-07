import Foundation

struct AssistantLayoutProblem: LocalizedError {
    var details: String
    var errorDescription: String? { "The proposed layout would cut off text: " + details + ". No changes were applied." }
}

enum AssistantLayoutCheck {
    static func prepare(_ page: inout Artboard, original: Artboard, target: AssistantTarget, changed: Set<UUID>) throws {
        // Preview with the same layout engine used when committing. Only write inset changes
        // to the proposal; reflowing here must not commit changes elsewhere on the page.
        var preview = page
        preview.reflow()
        let scene = preview.scene
        for i in page.layers.indices where changed.contains(page.layers[i].id) && !target.locked.contains(page.layers[i].id) {
            guard let resolved = scene.byID[page.layers[i].id]?.layer, var flow = resolved.stack,
                  flow.axis != .grid, flow.wrap != true else { continue }
            let children = (scene.children[resolved.id] ?? []).filter { $0.visible && $0.absolutePosition != true }
            guard !children.isEmpty, !children.contains(where: { target.locked.contains($0.id) }) else { continue }
            // Reserve space for fixed children before accepting decorative padding.
            for horizontal in [true, false] {
                guard (horizontal ? resolved.widthMode : resolved.heightMode) != .hug else { continue }
                let main = (flow.axis == .horizontal) == horizontal
                let sizes = children.map { child in
                    (horizontal ? child.widthMode : child.heightMode) == .fill
                        ? (horizontal ? child.minWidth : child.minHeight) ?? 1
                        : horizontal ? child.width : child.height
                }
                let required = main ? sizes.reduce(0,+) : sizes.max() ?? 0
                let count = main ? Double(children.count - 1) : 0
                let extent = horizontal ? resolved.width : resolved.height
                let gap = flow.spaceBetween == true ? 0 : flow.gap
                let budget = max(0, extent - required - count * gap)
                let a = (horizontal ? flow.left : flow.top) ?? flow.padding
                let b = (horizontal ? flow.right : flow.bottom) ?? flow.padding
                if a+b > budget && a+b > 0 {
                    let first = budget * a / (a+b)
                    if horizontal { flow.left = first; flow.right = budget-first }
                    else { flow.top = first; flow.bottom = budget-first }
                }
            }
            page.layers[i].stack = flow
        }
        if preview.layers.contains(where: { changed.contains($0.id) && $0.stack != nil }) {
            preview = page; preview.reflow()
        }
        let prior = original.scene, result = preview.scene
        var issues: [String] = []
        func lost(_ item: PlacedLayer) -> Double {
            guard item.visible, item.layer.kind == .text, !item.layer.text.isEmpty else { return 0 }
            // Use measured ink bounds: extra blank space in a wide text box can be clipped harmlessly.
            let size = item.layer.measuredTextSize
            let width = min(size.width,item.rect.width)
            var x = item.rect.minX
            switch item.layer.typography.alignment {
            case .center: x += (item.rect.width-width)/2
            case .right: x += item.rect.width-width
            default: break
            }
            let block = item.layer.textDrawingRect
            let rect = CGRect(x: x, y: item.rect.minY + block.minY - item.layer.y, width: width, height: block.height)
            let visible = rect.intersection(item.clip)
            return max(rect.width-visible.width, rect.height-visible.height)
        }
        for item in (target.documentScope ? result.ordered : result.subtree([target.root])) where item.layer.kind == .text && !item.locked {
            let missing = lost(item)
            if missing > max(3, (prior.byID[item.id].map(lost) ?? 0) + 1) {
                let parent = item.layer.parentID.flatMap { result.byID[$0]?.layer.name } ?? "selection"
                issues.append("“\(item.layer.name)” in “\(parent)” (\(Int(ceil(missing))) pt)")
                if issues.count == 5 { break }
            }
        }
        if !issues.isEmpty { throw AssistantLayoutProblem(details: issues.joined(separator: ", ")) }
    }
}
