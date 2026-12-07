import Foundation

struct LayerRowSnapshot: Equatable {
    let id: UUID
    let name: String
    let icon: String
    let isFrame: Bool
    let locked: Bool
    let effectiveLocked: Bool
    let layerVisible: Bool
    let effectiveVisible: Bool
    let depth: Int
}

/// Derived geometry is shared across inspector, layer list and pointer updates in one editor.
final class EditorSceneIndex {
    private var layers: [Layer]?
    private var graph: PageScene?
    private var collapsed: Set<UUID>?
    private var rows: [PlacedLayer] = []
    private(set) var ids: [UUID] = []
    private(set) var rowSnapshots: [LayerRowSnapshot] = []
    private var selection: Set<UUID>?
    private var inspectedIDs: Set<UUID>?
    private var inspected: (selected: [Layer], editable: [Layer]) = ([], [])
    private var colorSelection: Set<UUID>?
    private var colors: [SelectionColor] = []
    private var branches: [UUID: UUID] = [:]
    private(set) var screens: [Layer] = []

    func scene(_ board: Artboard) -> PageScene {
        if let graph, layers == board.layers { return graph }
        let next = board.scene
        graph = next
        layers = board.layers
        screens = next.screens
        collapsed = nil
        colorSelection = nil
        inspectedIDs = nil
        return next
    }

    func inspectedLayers(_ board: Artboard, selected ids: Set<UUID>) -> (selected: [Layer], editable: [Layer]) {
        guard !ids.isEmpty else { return ([], []) }
        let graph = scene(board)
        if inspectedIDs != ids {
            let selected: [Layer]
            if ids.count == 1, let id = ids.first {
                selected = graph.byID[id].map { [$0.layer] } ?? []
            } else {
                selected = board.layers.filter { ids.contains($0.id) }
            }
            inspected = (selected, selected.filter { graph.byID[$0.id]?.locked == false })
            inspectedIDs = ids
        }
        return inspected
    }

    func selectionColors(_ board: Artboard, selected: Set<UUID>) -> [SelectionColor] {
        let graph = scene(board)
        if colorSelection != selected {
            colors = SelectionColor.rows(in: graph, selection: selected)
            colorSelection = selected
        }
        return colors
    }

    func tree(_ board: Artboard, collapsed: Set<UUID>) -> [PlacedLayer] {
        let graph = scene(board)
        if self.collapsed == collapsed { return rows }
        self.collapsed = collapsed
        rows.removeAll(keepingCapacity: true)
        func append(_ parent: UUID?) {
            for layer in (graph.children[parent] ?? []).reversed() {
                if let item = graph.byID[layer.id] { rows.append(item) }
                if layer.kind == .frame && !collapsed.contains(layer.id) { append(layer.id) }
            }
        }
        append(nil)
        ids = rows.map(\.id)
        rowSnapshots = rows.map { row in
            LayerRowSnapshot(
                id: row.id,
                name: row.layer.name,
                icon: row.layer.icon,
                isFrame: row.layer.kind == .frame,
                locked: row.layer.locked,
                effectiveLocked: row.locked,
                layerVisible: row.layer.visible,
                effectiveVisible: row.visible,
                depth: row.depth
            )
        }
        selection = nil
        return rows
    }

    func selectedBranches(_ selected: Set<UUID>) -> [UUID: UUID] {
        if selection == selected { return branches }
        selection = selected
        branches.removeAll(keepingCapacity: true)
        guard !selected.isEmpty else { return branches }
        for row in rows {
            if let parent = row.layer.parentID, let root = branches[parent] {
                branches[row.id] = root
            } else if selected.contains(row.id) { branches[row.id] = row.id }
        }
        return branches
    }
}
