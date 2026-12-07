import Foundation

struct ComponentDefinition: Codable, Equatable, Identifiable {
    var exposed: [ComponentProperty]?
    var id = UUID()
    var family = UUID()
    var name: String
    var properties = ["State":"Default"]
}

enum OverrideField: String, CaseIterable, Codable {
    case instanceOf, text, fill, stroke, opacity, visible, bold, fontSize, fontName, width, height, corner, strokeWidth, imageData, frameFill
    case flippedX, flippedY, rotation, horizontalConstraint, verticalConstraint, sides, vectorPath
    case effects, name, locked, videoPlaying, videoMuted, videoLoop
    case typography, numberVariables, slideEffects, slideTransition
    case stack, clipsContent, widthMode, heightMode, localX, localY, absolutePosition, columnSpan, rowSpan, gridColumn, gridRow
    case minWidth, minHeight, maxWidth, maxHeight, autoWidth
    func apply(from source: Layer,to target: inout Layer) {
        switch self {
        case .instanceOf: target.instanceOf = source.instanceOf
        case .horizontalConstraint: target.horizontalConstraint = source.horizontalConstraint
        case .verticalConstraint: target.verticalConstraint = source.verticalConstraint
        case .sides: target.sides = source.sides
        case .vectorPath:
            target.kind = source.kind
            target.points = source.points
            target.nodes = source.nodes
            target.contours = source.contours
            target.closedPath = source.closedPath
        case .name: target.name = source.name
        case .locked: target.locked = source.locked
        case .slideEffects: target.slideEffects = source.slideEffects
        case .slideTransition: target.slideTransition = source.slideTransition
        case .numberVariables: target.numberVariables = source.numberVariables
        case .typography: target.typeSettings = source.typeSettings
        case .stack: target.stack = source.stack
        case .clipsContent: target.clipsContent = source.clipsContent
        case .widthMode: target.widthMode = source.widthMode
        case .heightMode: target.heightMode = source.heightMode
        case .localX: target.x = source.x
        case .localY: target.y = source.y
        case .absolutePosition: target.absolutePosition = source.absolutePosition
        case .columnSpan: target.columnSpan = source.columnSpan
        case .rowSpan: target.rowSpan = source.rowSpan
        case .gridRow: target.gridRow = source.gridRow
        case .gridColumn: target.gridColumn = source.gridColumn
        case .minWidth: target.minWidth = source.minWidth
        case .minHeight: target.minHeight = source.minHeight
        case .maxWidth: target.maxWidth = source.maxWidth
        case .maxHeight: target.maxHeight = source.maxHeight
        case .autoWidth: target.autoWidth = source.autoWidth; target.fixedTextHeight = source.fixedTextHeight
        case .text: target.textRuns = source.textRuns; target.text = source.text; target.textVariable = source.textVariable
        case .effects: target.effects = source.effects
        case .fill: target.fill = source.fill; target.paint = source.paint; target.extraFills = source.extraFills; target.noFill = source.noFill; target.frameFill = source.frameFill
        case .stroke: target.stroke = source.stroke; target.strokes = source.strokes
        case .opacity: target.opacity = source.opacity
        case .visible: target.visible = source.visible
        case .bold: target.bold = source.bold
        case .fontSize: target.fontSize = source.fontSize
        case .fontName: target.fontName = source.fontName
        case .width: target.width = source.width
        case .height: target.height = source.height
        case .flippedX: target.flippedX = source.flippedX
        case .flippedY: target.flippedY = source.flippedY
        case .rotation: target.rotation = source.rotation
        case .corner: target.corner = source.corner; target.cornerRadii = source.cornerRadii
        case .strokeWidth: target.strokeWidth = source.strokeWidth
        case .imageData: target.imageData = source.imageData; target.originalImageData = source.originalImageData; target.movie = source.movie
        case .videoPlaying: target.videoPlaying = source.videoPlaying
        case .videoMuted: target.videoMuted = source.videoMuted
        case .videoLoop: target.videoLoop = source.videoLoop
        case .frameFill: target.frameFill = source.frameFill
        }
    }
}

extension Design {
    var mainComponents: [Layer] { boards.flatMap(\.layers).filter { $0.component != nil } }

    func canUseComponent(_ key: UUID, inside instance: UUID, on page: UUID) -> Bool {
        guard let board = boards.first(where:{ $0.id == page }) else { return false }
        let graph = board.scene
        let forbidden = Set(graph.ancestors(of:instance).compactMap { graph.byID[$0]?.layer.component?.id ?? graph.byID[$0]?.layer.instanceOf })
        var seen = Set<UUID>()
        func depends(_ candidate: UUID) -> Bool {
            if forbidden.contains(candidate) { return true }
            guard seen.insert(candidate).inserted,
                  let sourcePage = boards.first(where:{ $0.layers.contains { $0.component?.id == candidate } }),
                  let master = sourcePage.layers.first(where:{ $0.component?.id == candidate }) else { return false }
            return sourcePage.scene.subtree([master.id]).contains { item in
                if let nested = item.layer.instanceOf, depends(nested) { return true }
                return (item.layer.componentValues ?? [:]).values.contains { value in
                    if case .component(let nested) = value { return depends(nested) }
                    return false
                }
            }
        }
        return !depends(key)
    }

    /// Keep a concrete branch for each instance so the regular editor, exporters and clipboard share one geometry model.
    mutating func syncInstances() {
        func refresh(_ id: UUID, page: Int, visiting: Set<UUID>, design: inout Design) {
            guard let instance = design.boards[page].layers.first(where:{ $0.id == id }), let key = instance.instanceOf else { return }
            guard !visiting.contains(key), visiting.count < 128 else { return }
            guard let sourcePage = design.boards.first(where:{ $0.layers.contains { $0.component?.id == key } }),
                  let master = sourcePage.layers.first(where:{ $0.component?.id == key }) else {
                design.boards[page].detach(id); return
            }
            design.boards[page].refresh(instance,from:master,branch:sourcePage.scene.subtree([master.id]))
            let graph = design.boards[page].scene
            let nested = graph.subtree([id]).dropFirst().filter { item in
                item.layer.instanceOf != nil && graph.ancestors(of:item.id).first(where:{ graph.byID[$0]?.layer.instanceOf != nil }) == id
            }.map(\.id)
            for child in nested { refresh(child,page:page,visiting:visiting.union([key]),design:&design) }
            // Nested refreshes may rebuild descendants; apply exposed leaf values last.
            let current = design.boards[page].scene
            for property in master.component?.exposed ?? [] {
                guard let value = instance.componentValues?[property.id], property.kind != .swap else { continue }
                let source = sourcePage.scene.byID[property.target]?.layer
                let candidates = current.subtree([id]).filter { item in
                    item.layer.componentSource == property.target || (source?.componentSource != nil && item.layer.componentSource == source?.componentSource) || (property.target == master.id && item.id == id)
                }
                for candidate in candidates {
                    guard let i = design.boards[page].layers.firstIndex(where:{ $0.id == candidate.id }) else { continue }
                    switch value {
                    case .text(let text): design.boards[page].layers[i].text = text; design.boards[page].layers[i].textRuns = nil
                    case .boolean(let visible): design.boards[page].layers[i].visible = visible
                    case .component: break
                    }
                }
            }
        }
        for p in boards.indices {
            let graph = boards[p].scene
            let roots = graph.ordered.filter { item in
                item.layer.instanceOf != nil && !graph.ancestors(of:item.id).contains { graph.byID[$0]?.layer.instanceOf != nil }
            }.map(\.id)
            for id in roots { refresh(id,page:p,visiting:[],design:&self) }
            if !roots.isEmpty { boards[p].reflow() }
        }
    }

    mutating func insertInstance(of key: UUID,on pageID: UUID) -> UUID? {
        guard let source = mainComponents.first(where:{ $0.component?.id == key }),
              let p = boards.firstIndex(where:{ $0.id == pageID }) else { return nil }
        let area = boards[p].scene.bounds()
        var root = source
        root.id = UUID()
        root.parentID = nil
        root.component = nil
        root.instanceOf = key
        root.x = area.isNull ? 0 : area.maxX+48
        root.y = area.isNull ? 0 : area.minY
        boards[p].layers.append(root)
        syncInstances()
        return root.id
    }
}

extension Artboard {
    func instanceRoot(of id: UUID) -> UUID? {
        let graph = scene
        return ([id]+graph.ancestors(of:id)).first { graph.byID[$0]?.layer.instanceOf != nil }
    }

    mutating func detach(_ id: UUID) {
        let ids = Set(scene.subtree([id]).map(\.id))
        for i in layers.indices where ids.contains(layers[i].id) {
            layers[i].instanceOf = nil
            layers[i].overrides = nil
            layers[i].slot = nil
            layers[i].componentSource = nil
            layers[i].componentValues = nil
        }
    }

    mutating func noteOverrides(from old: Artboard) {
        guard old.layers.contains(where:{ $0.instanceOf != nil }) else { return }
        let original = old.scene
        let instances = Set(old.layers.filter { $0.instanceOf != nil }.map(\.id))
        let members = Set(original.subtree(instances).map(\.id))
        for i in layers.indices where members.contains(layers[i].id) {
            let changed = layers[i]
            guard let previous = original.byID[changed.id]?.layer, previous != changed else { continue }
            var fields = changed.overrides ?? []
            for field in OverrideField.allCases {
                var probe = previous
                field.apply(from:changed,to:&probe)
                if probe != previous { fields.insert(field) }
            }
            if !fields.isEmpty { layers[i].overrides = fields }
        }
    }

    fileprivate mutating func refresh(_ instance: Layer,from master: Layer,branch: [PlacedLayer]) {
        let previous = scene.subtree([instance.id])
        var saved: [UUID:Layer] = [:]
        for item in previous.dropFirst() {
            if let source = item.layer.componentSource { saved[source] = item.layer }
            if let slot = item.layer.slot, saved[slot] == nil { saved[slot] = item.layer }
        }
        var mapped = [master.id:instance.id]
        var rebuilt: [Layer] = []
        let sourceLookup = Dictionary(uniqueKeysWithValues:branch.map { ($0.id,$0.layer) })
        let nestedRoots = Set(branch.dropFirst().filter { $0.layer.instanceOf != nil }.map(\.id))
        func insideNested(_ layer: Layer) -> Bool {
            var parent = layer.parentID
            while let id = parent, id != master.id {
                if nestedRoots.contains(id) { return true }
                parent = sourceLookup[id]?.parentID
            }
            return false
        }
        for item in branch where !insideNested(item.layer) {
            let isRoot = item.id == master.id
            let slot = item.layer.slot ?? item.id
            let existing = isRoot ? instance : (saved[item.id] ?? saved[slot])
            var layer = item.layer
            layer.id = existing?.id ?? UUID()
            mapped[item.id] = layer.id
            layer.component = nil
            layer.componentSet = nil
            layer.slot = isRoot ? instance.slot : slot
            layer.instanceOf = isRoot ? instance.instanceOf : item.layer.instanceOf
            layer.componentSource = isRoot ? instance.componentSource : item.id
            layer.componentValues = existing?.componentValues ?? item.layer.componentValues
            layer.overrides = existing?.overrides
            if let existing {
                for field in existing.overrides ?? [] { field.apply(from:existing,to:&layer) }
            }
            if isRoot {
                layer.parentID = instance.parentID
                layer.x = instance.x; layer.y = instance.y
                layer.locked = instance.locked
                if existing?.overrides?.contains(.name) != true { layer.name = master.component?.name ?? master.name }
            } else { layer.parentID = item.layer.parentID.flatMap { mapped[$0] } }
            for property in master.component?.exposed ?? [] where property.target == item.id {
                if let value = instance.componentValues?[property.id] {
                    switch value {
                    case .text(let text): layer.text = text; layer.textRuns = nil; layer.textVariable = nil
                    case .boolean(let visible): layer.visible = visible
                    case .component(let key): layer.instanceOf = key
                    }
                }
            }
            layer.sizeToText()
            rebuilt.append(layer)
        }
        let previousGraph = scene
        let retainedNested = Set(rebuilt.filter { $0.id != instance.id && $0.instanceOf != nil }.map(\.id))
        rebuilt += previous.filter { !retainedNested.isDisjoint(with:previousGraph.ancestors(of:$0.id)) }.map(\.layer)
        let slots = Set(previous.filter { $0.layer.isComponentSlot == true }.map(\.id))
        let keptIDs = Set(rebuilt.map(\.id))
        let oldGraph = scene
        let extraRoots = Set(previous.filter { !keptIDs.contains($0.id) && $0.layer.slot == nil && !slots.isDisjoint(with:oldGraph.ancestors(of:$0.id)) }.map(\.id))
        let extras = previous.filter { extraRoots.contains($0.id) || !extraRoots.isDisjoint(with:oldGraph.ancestors(of:$0.id)) }.map(\.layer)
        rebuilt += extras
        guard let position = layers.firstIndex(where:{ $0.id == instance.id }) else { return }
        let oldIDs = Set(previous.map(\.id))
        let index = layers[..<position].filter { !oldIDs.contains($0.id) }.count
        layers.removeAll { oldIDs.contains($0.id) }
        layers.insert(contentsOf:rebuilt,at:index)
    }

    mutating func defineComponent(_ selection: Set<UUID>) -> UUID? {
        let graph = scene
        let roots = graph.roots(of:selection)
        guard !roots.isEmpty, roots.allSatisfy({ graph.byID[$0]?.locked == false && instanceRoot(of:$0) == nil }),
              !graph.subtree(roots).contains(where:{ $0.layer.component != nil || $0.layer.componentSet != nil }),
              roots.allSatisfy({ id in !graph.ancestors(of:id).contains(where:{ graph.byID[$0]?.layer.component != nil }) }) else { return nil }
        let first = layers.first { roots.contains($0.id) }
        let title = roots.count == 1 ? first?.name ?? "Component" : "Component"
        let id = roots.count == 1 && first?.kind == .frame ? first?.id : wrap(roots)
        guard let id, let index = layers.firstIndex(where:{ $0.id == id }) else { return nil }
        layers[index].name = title
        layers[index].isGroup = nil
        layers[index].component = ComponentDefinition(name:title)
        return id
    }

    mutating func addVariant(to id: UUID) -> UUID? {
        guard let source = layers.first(where:{ $0.id == id }), var definition = source.component else { return nil }
        let container: UUID
        if let set = layers.first(where:{ $0.componentSet == definition.family }) { container = set.id }
        else {
            guard let setID = wrap([id]), let i = layers.firstIndex(where:{ $0.id == setID }) else { return nil }
            container = setID
            layers[i].componentSet = definition.family
            layers[i].name = definition.name + " variants"
            layers[i].clipsContent = false
            layers[i].stack = StackLayout(axis:.horizontal,gap:24,padding:16)
            layers[i].widthMode = .hug; layers[i].heightMode = .hug
        }
        let branch = scene.subtree([id])
        var ids: [UUID:UUID] = [:]
        let existing = layers.compactMap(\.component).filter { $0.family == definition.family }
        var number = existing.count+1
        while existing.contains(where:{ $0.properties["State"] == "Variant \(number)" }) { number += 1 }
        definition.id = UUID()
        definition.properties["State"] = "Variant \(number)"
        for item in branch {
            var copy = item.layer
            copy.id = UUID()
            ids[item.id] = copy.id
            if item.id == id {
                copy.parentID = container
                copy.component = definition
                copy.name = definition.properties["State"]!
            } else {
                copy.slot = item.layer.slot ?? item.id
                copy.parentID = item.layer.parentID.flatMap { ids[$0] }
            }
            layers.append(copy)
        }
        reflow()
        return ids[id]
    }
}
