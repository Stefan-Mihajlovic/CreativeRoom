import SwiftUI

private extension LayerPaint {
    // A solid only renders the first stop. Imported files can retain other stops
    // and can store the same visible opacity on either the stop or the paint.
    var selectionAppearance: LayerPaint {
        var value = self
        if kind == .solid {
            value = LayerPaint(stops[0].hex.uppercased())
            value.opacity = (opacity ?? 1) * stops[0].alpha
            value.colorVariable = colorVariable
            value.numberVariables = numberVariables
            value.blend = blend
        }
        if value.opacity == 1 { value.opacity = nil }
        if value.blend == .normal { value.blend = nil }
        value.hidden = nil
        return value
    }
}

struct SelectionColor: Identifiable {
    enum Slot: Hashable { case fill(Int), stroke(Int), text(Int), region(Int) }
    struct Target: Hashable {
        var layer: UUID
        var slot: Slot
    }
    let id: Target
    let paint: LayerPaint
    let style: UUID?
    var editable: [UUID: [Slot]] = [:]
    var hasTextRuns = false

    static func rows(in scene: PageScene, selection: Set<UUID>) -> [Self] {
        var rows: [Self] = []
        var buckets: [String: [Int]] = [:]
        var excluded = Set<UUID>()
        for item in scene.subtree(selection) {
            let layer = item.layer
            guard item.visible else { continue }
            if let parent = layer.parentID,
               excluded.contains(parent) || scene.byID[parent]?.layer.booleanOperation != nil ||
                (scene.byID[parent]?.layer.maskMode != nil && scene.children[parent]?.first?.id == layer.id) {
                excluded.insert(item.id)
                continue
            }
            func add(_ original: LayerPaint, _ slot: Slot, style: UUID? = nil) {
                guard original.hidden != true, original.kind != .image, original.kind != .pattern else { return }
                let paint = original.selectionAppearance
                let key = paint.stops[0].hex
                let index: Int
                if let found = buckets[key]?.first(where: { rows[$0].style == style && rows[$0].paint.matchesAppearance(of: paint) }) {
                    index = found
                } else {
                    index = rows.count
                    rows.append(Self(id: Target(layer: item.id, slot: slot), paint: paint, style: style))
                    buckets[key, default: []].append(index)
                }
                if !item.locked {
                    rows[index].editable[item.id, default: []].append(slot)
                    if case .text = slot { rows[index].hasTextRuns = true }
                }
            }

            let runs = layer.hasVisibleFill ? layer.textRuns ?? [] : []
            var covered = IndexSet()
            for run in runs where run.valid {
                covered.insert(integersIn: run.location..<(run.location + run.length))
            }
            let usesBaseTextColor = runs.isEmpty || !covered.contains(integersIn: 0..<layer.text.utf16.count)
            if (layer.supportsFillInspector || layer.kind == .frame) && !layer.isUnpaintedGroupBody && usesBaseTextColor {
                for (i, paint) in layer.fillStack.enumerated() {
                    add(paint, .fill(i), style: layer.styleBindings?[DesignStyle.Kind.fill.rawValue])
                }
            }
            for (i, stroke) in layer.strokeStack.enumerated() where stroke.visible {
                add(stroke.paint, .stroke(i))
            }
            for (i, run) in runs.enumerated() {
                var paint = LayerPaint(run.color)
                paint.opacity = run.opacity
                add(paint, .text(i))
            }
            for (i, contour) in (layer.contours ?? []).enumerated() where contour.closed && contour.excludesFill != true {
                if let paint = contour.regionPaint { add(paint, .region(i)) }
            }
        }
        return rows
    }

    func replace(with newPaint: LayerPaint, in page: inout Artboard) {
        for i in page.layers.indices {
            guard let slots = editable[page.layers[i].id] else { continue }
            var layer = page.layers[i]
            for slot in slots {
                switch slot {
                case let .fill(n):
                    var fills = layer.fillStack
                    guard fills.indices.contains(n) else { continue }
                    fills[n] = newPaint
                    layer.setFills(fills)
                    layer.styleBindings?.removeValue(forKey: DesignStyle.Kind.fill.rawValue)
                case let .stroke(n):
                    var strokes = layer.strokeStack
                    guard strokes.indices.contains(n) else { continue }
                    strokes[n].paint = newPaint
                    layer.setStrokes(strokes)
                case let .text(n):
                    guard newPaint.kind == .solid, layer.textRuns?.indices.contains(n) == true else { continue }
                    layer.textRuns?[n].color = newPaint.stops[0].hex
                    layer.textRuns?[n].opacity = newPaint.selectionAppearance.opacity
                case let .region(n):
                    guard layer.contours?.indices.contains(n) == true else { continue }
                    layer.contours?[n].regionPaint = newPaint
                }
            }
            page.layers[i] = layer
        }
    }
}

struct SelectionColors: View {
    let rows: [SelectionColor]
    let selection: Set<UUID>
    let replace: (SelectionColor, LayerPaint) -> Void
    let select: (Set<UUID>) -> Void

    @State private var expanded = false
    private let previewCount = 11

    var body: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Divider().padding(.horizontal, -15)
                Text("Selection colors").font(.headline).frame(height: 24)
                ForEach(rows.prefix(expanded ? rows.count : previewCount)) { row in
                    SelectionColorRow(row: row, replace: replace, select: select)
                }
                if rows.count > previewCount {
                    Button(expanded ? "Show fewer colors" : "See all \(rows.count) colors") { expanded.toggle() }
                        .buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.top, 3)
                }
            }
            .onChange(of: selection) { expanded = false }
        }
    }
}

@Observable private final class SelectionRowHover {
    var active = false
}

private struct SelectionColorScopeButton: View {
    let hover: SelectionRowHover
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "scope").frame(width: 22, height: 26)
        }
        .buttonStyle(.plain)
        .opacity(hover.active ? 1 : 0)
        .accessibilityLabel("Select layers with this color")
        .help("Select layers with this color")
    }
}

private struct SelectionColorRow: View {
    let row: SelectionColor
    let replace: (SelectionColor, LayerPaint) -> Void
    let select: (Set<UUID>) -> Void
    @State private var hover = SelectionRowHover()

    var body: some View {
        HStack(spacing: 2) {
            PaintInspector(label: "Selection color", paint: row.paint, solidOnly: row.hasTextRuns,
                           showLabel: false, showOpacity: true) { replace(row, $0) }
            SelectionColorScopeButton(hover: hover) { select(Set(row.editable.keys)) }
            Spacer().frame(width: 27)
        }
        .frame(height: 26)
        .contentShape(Rectangle())
        .onHover { if !$0 || !InspectorScrollGate.scrolling { hover.active = $0 } }
        .disabled(row.editable.isEmpty)
    }
}
