import AppKit

/// Resolved page coordinates for drawing and hit testing. Documents store parent-relative positions.
struct PlacedLayer: Identifiable {
    var layer: Layer
    var rect: CGRect
    var depth: Int
    var roundedClips: [CGPath]
    var toPage: CGAffineTransform
    var parentToPage: CGAffineTransform
    var pageAngle: Double { -atan2(toPage.b, toPage.a) * 180 / .pi }
    var childToPage: CGAffineTransform { toPage.translatedBy(x: layer.x, y: layer.y) }
    var visualRect: CGRect { layer.rect.applying(toPage) }
    func inPage(_ path: CGPath) -> NSBezierPath {
        var t = toPage
        return NSBezierPath(cgPath: path.copy(using: &t)!)
    }
    func pathInPage() -> NSBezierPath {
        inPage(layer.path().cgPath)
    }

    func allowsHit(at point: CGPoint) -> Bool {
        clip.contains(point) && roundedClips.allSatisfy { $0.contains(point) }
    }
    func hits(_ point: CGPoint, tolerance: CGFloat, includingLocked: Bool = false) -> Bool {
        guard visible, includingLocked || !locked, allowsHit(at: point) else { return false }
        let margin = max(tolerance, layer.strokeOutset, 1)
        if ![.arrow, .pen, .pencil].contains(layer.kind),
           !visualRect.insetBy(dx: -margin, dy: -margin).contains(point) { return false }
        let local = point.applying(toPage.inverted())
        return layer.contains(local, tolerance: tolerance, includingLocked: includingLocked)
    }

    func intersectsSelection(_ marquee: CGRect) -> Bool {
        let region = marquee.intersection(clip)
        guard !region.isEmpty else { return false }
        let outset = layer.strokeOutset
        if ![.pen, .pencil, .arrow].contains(layer.kind),
           !region.intersects(visualRect.insetBy(dx: -outset, dy: -outset)) { return false }
        var area = CGPath(rect: region, transform: nil)
        for mask in roundedClips { area = area.intersection(mask) }
        guard !area.isEmpty else { return false }
        var shift = toPage.inverted()
        guard let local = area.copy(using: &shift) else { return false }
        if layer.isUnpaintedGroupBody {
            return layer.strokes?.contains { $0.visible && local.intersects(layer.strokeOutline($0)) } == true
        }
        let outline = layer.path().cgPath
        if let regions = layer.vectorFillPaths {
            if regions.contains(where: { local.intersects($0.path.cgPath) }) { return true }
        } else if layer.hasClosedOutline && (layer.kind == .frame || layer.hasVisibleFill) && local.intersects(outline) { return true }
        if let strokes = layer.strokes {
            return strokes.contains { $0.visible && local.intersects(layer.strokeOutline($0)) }
        }
        let stroke = outline.copy(strokingWithWidth: max(0.5, layer.strokeWidth), lineCap: .round, lineJoin: .round, miterLimit: 2)
        return local.intersects(stroke)
    }
    var clip: CGRect
    var visible: Bool
    var locked: Bool
    var id: UUID { layer.id }
}

private extension Layer {
    mutating func adopt(_ parent: PlacedLayer?, at center: CGPoint, orientation: CGAffineTransform) {
        let local = center.applying(parent?.childToPage.inverted() ?? .identity)
        x = local.x-width/2; y = local.y-height/2
        parentID = parent?.id
        setOrientation(orientation.concatenating(parent?.childToPage.inverted() ?? .identity), flipX: flippedX == true)
    }
}

struct PageScene {
    let hasPlayingVideo: Bool
    let hasLiveShader: Bool
    let titledFrames: [PlacedLayer]
    let children: [UUID?: [Layer]]
    let ordered: [PlacedLayer]
    let byID: [UUID: PlacedLayer]

    init(_ page: Artboard) {
        let children = Dictionary(grouping: resolvedBooleanLayers(page.layers), by: \.parentID)
        self.children = children
        var entries: [PlacedLayer] = []
        func visit(_ parent: UUID?, _ basis: CGAffineTransform, _ clip: CGRect, _ roundedClips: [CGPath], _ visible: Bool, _ locked: Bool, _ depth: Int) {
            for layer in children[parent] ?? [] {
                let t = layer.turn.concatenating(basis)
                let center = CGPoint(x: layer.rect.midX, y: layer.rect.midY).applying(basis)
                let rect = CGRect(x: center.x-layer.width/2, y: center.y-layer.height/2, width: layer.width, height: layer.height)
                let item = PlacedLayer(layer: layer, rect: rect, depth: depth, roundedClips: roundedClips, toPage: t, parentToPage: basis, clip: clip,
                                       visible: visible && layer.visible, locked: locked || layer.locked)
                entries.append(item)
                if layer.kind == .frame {
                    var childClips = roundedClips
                    if layer.booleanOperation != nil { childClips.append(item.pathInPage().cgPath) }
                    if let mask = children[layer.id]?.first, layer.maskMode != nil {
                        var transform = mask.turn.concatenating(item.childToPage)
                        childClips.append(mask.path().cgPath.copy(using:&transform)!)
                    }
                    if (layer.hasRoundedCorners || abs(item.pageAngle) > 1e-9) && layer.clipsContent != false {
                        childClips.append(item.pathInPage().cgPath)
                    }
                    visit(layer.id, t.translatedBy(x: layer.x, y: layer.y), layer.clipsContent != false ? clip.intersection(item.visualRect) : clip,
                          childClips, item.visible, item.locked, depth + 1)
                }
            }
        }
        visit(nil, .identity, .infinite, [], true, false, 0)
        hasPlayingVideo = entries.contains { $0.visible && $0.layer.kind == .video && $0.layer.videoPlaying == true }
        hasLiveShader = page.layers.contains { $0.effects?.contains { $0.enabled && $0.kind == .shader } == true }
        ordered = entries
        let lookup = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        byID = lookup
        titledFrames = entries.filter { item in
            item.visible && item.layer.kind == .frame &&
            (item.depth == 0 || item.layer.parentID.flatMap { lookup[$0]?.layer.isSection } == true)
        }
    }

    func ancestors(of id: UUID) -> [UUID] {
        var result: [UUID] = []
        var parent = byID[id]?.layer.parentID
        while let current = parent {
            result.append(current)
            parent = byID[current]?.layer.parentID
        }
        return result
    }

    func roots(of ids: Set<UUID>) -> Set<UUID> {
        ids.filter { byID[$0] != nil && ids.isDisjoint(with: ancestors(of: $0)) }
    }

    func subtree(_ ids: Set<UUID>) -> [PlacedLayer] {
        ordered.filter { ids.contains($0.id) || !ids.isDisjoint(with: ancestors(of: $0.id)) }
    }

    func hit(at point: CGPoint, tolerance: Double) -> PlacedLayer? {
        ordered.last { $0.hits(point, tolerance: tolerance) }
    }

    /// A regular frame on the page (or in a section) acts as a canvas for its
    /// contents. Groups and components are picked as objects even at that level.
    func isCanvasContainer(_ item: PlacedLayer) -> Bool {
        let l = item.layer
        return l.isSection == true || (l.kind == .frame && l.isGroup != true && l.component == nil &&
            l.instanceOf == nil && l.componentSet == nil && l.booleanOperation == nil && l.maskMode == nil &&
            (l.parentID == nil || l.parentID.flatMap { byID[$0]?.layer.isSection } == true))
    }

    func openContainers(for selection: Set<UUID>) -> Set<UUID> {
        Set(selection.flatMap { ancestors(of: $0) })
    }

    func pick(_ leaf: PlacedLayer, selection: Set<UUID>, open: Set<UUID>,
              deep: Bool, descend: Bool = false) -> PlacedLayer {
        if deep { return leaf }
        let branch = ancestors(of: leaf.id).reversed() + [leaf.id]
        for (i, id) in branch.enumerated() {
            guard let item = byID[id] else { continue }
            if selection.contains(id) {
                if descend, i + 1 < branch.count { return byID[branch[i + 1]]! }
                return item
            }
            if !open.contains(id) && !isCanvasContainer(item) { return item }
        }
        return leaf
    }

    func marquee(in rect: CGRect, selection: Set<UUID>, deep: Bool) -> Set<UUID> {
        let open = openContainers(for: selection)
        var hits = Set<UUID>()
        var topFrames = Set<UUID>()
        for item in ordered where item.visible && !item.locked {
            if isCanvasContainer(item) {
                if rect.contains(item.visualRect), !item.visualRect.intersection(item.clip).isEmpty {
                    topFrames.insert(item.id)
                    hits.insert(item.id)
                }
                continue
            }
            guard item.intersectsSelection(rect) else { continue }
            if (deep || open.contains(item.id)), item.layer.kind == .frame, children[item.id] != nil {
                // The descendants provide their own hits. Do not add their
                // container just because the marquee crossed its background.
                continue
            }
            hits.insert(pick(item, selection: selection, open: open, deep: deep).id)
        }
        if !topFrames.isEmpty {
            hits = hits.filter { id in
                guard let item = byID[id] else { return false }
                return item.depth == 0 || item.layer.parentID.flatMap { byID[$0]?.layer.isSection } == true
            }
        }
        return roots(of: hits)
    }

    /// Follow the same named path through peer screens. Repeated names retain
    /// their sibling order; automatically named text uses style and proximity.
    func matchingLayers(for id: UUID) -> Set<UUID> {
        guard let leaf = byID[id] else { return [] }
        let branch = (ancestors(of: id).reversed() + [id]).compactMap { byID[$0]?.layer }
        let path = branch.drop(while: { $0.isSection == true })
        guard let screen = path.first, screen.kind == .frame, path.count > 1 else { return [] }
        var matches = Set<UUID>()
        for peer in children[screen.parentID] ?? [] where peer.kind == .frame && peer.id != screen.id && peer.isSection != true {
            var candidate: Layer? = peer
            for source in path.dropFirst() {
                guard let parent = candidate else { break }
                let autoText = source.kind == .text && source.name == source.text
                func equivalent(_ layer: Layer) -> Bool {
                    guard layer.kind == source.kind else { return false }
                    if autoText {
                        return layer.name == layer.text && source.font == layer.font && source.typography == layer.typography
                    }
                    if let sourceParent = source.parentID, byID[sourceParent]?.layer.componentSet != nil,
                       parent.componentSet != nil, source.component != nil { return layer.component != nil }
                    return layer.name == source.name
                }
                let peers = (children[parent.id] ?? []).filter(equivalent)
                if autoText {
                    candidate = peers.min { a, b in
                        hypot(a.x-source.x, a.y-source.y) < hypot(b.x-source.x, b.y-source.y)
                    }
                } else {
                    let siblings = (children[source.parentID] ?? []).filter(equivalent)
                    let index = siblings.firstIndex(where: { $0.id == source.id }) ?? 0
                    candidate = peers.indices.contains(index) ? peers[index] : nil
                }
            }
            if let match = candidate.flatMap({ byID[$0.id] }), match.visible && !match.locked && match.id != leaf.id {
                matches.insert(match.id)
            }
        }
        return matches
    }

    func layersUnderPointer(at point: CGPoint, tolerance: CGFloat, title: UUID?) -> [PlacedLayer] {
        let hits = ordered.filter { $0.visible && ($0.id == title || $0.hits(point, tolerance: tolerance, includingLocked: true)) }
        let ids = Set(hits.map(\.id)).union(hits.flatMap { ancestors(of: $0.id) })
        var rows: [PlacedLayer] = []
        func append(_ parent: UUID?) {
            for layer in (children[parent] ?? []).reversed() where ids.contains(layer.id) {
                if let item = byID[layer.id] { rows.append(item) }
                append(layer.id)
            }
        }
        append(nil)
        return rows
    }

    func frame(at point: CGPoint, excluding ids: Set<UUID> = []) -> UUID? {
        // A covered frame cannot receive a drop through the layer above it.
        for item in ordered.reversed() where item.visible && !item.locked && item.allowsHit(at: point) && item.layer.rect.contains(point.applying(item.toPage.inverted())) {
            guard !ids.contains(item.id), ids.isDisjoint(with: ancestors(of: item.id)) else { continue }
            if item.layer.kind == .frame {
                let local = point.applying(item.toPage.inverted())
                if item.layer.hasRoundedCorners && !item.layer.path().contains(local) { continue }
                return item.id
            }
            if let parent = item.layer.parentID { return parent }
        }
        return nil
    }

    func snapTargets(for ids: Set<UUID>, parent: UUID?, includeContainer: Bool = true) -> [CGRect] {
        var targets: [CGRect] = []
        if includeContainer, let parent, let container = byID[parent] { targets.append(container.rect) }
        for layer in children[parent] ?? [] where !ids.contains(layer.id) {
            guard let item = byID[layer.id], item.visible, item.rect.intersects(item.clip) else { continue }
            targets.append(item.rect)
        }
        return targets
    }

    func bounds(of ids: Set<UUID>? = nil) -> CGRect {
        ordered.reduce(.null) { result, item in
            guard item.visible, ids?.contains(item.id) != false else { return result }
            return result.union(item.visualRect.intersection(item.clip))
        }
    }

    func branchCopies(_ selection: Set<UUID>) -> [Layer] {
        let roots = roots(of: selection)
        let items = subtree(roots)
        return items.map { item in
            var layer = item.layer
            if roots.contains(item.id) {
                layer.parentID = nil
                layer.setOrientation(item.toPage, flipX: layer.flippedX == true)
                layer.x = item.rect.minX
                layer.y = item.rect.minY
            }
            return layer
        }
    }
}

extension Artboard {
    var scene: PageScene { PageScene(self) }

    enum TransformAction: String, CaseIterable {
        case rotateRight = "Rotate 90° right", flipHorizontal = "Flip horizontal", flipVertical = "Flip vertical"
        var symbol: String {
            switch self {
            case .rotateRight: return "rotate.right"
            case .flipHorizontal: return "arrow.left.and.right.righttriangle.left.righttriangle.right"
            case .flipVertical: return "arrow.up.and.down.righttriangle.up.righttriangle.down"
            }
        }
    }

    mutating func transformSelection(_ ids: Set<UUID>, _ action: TransformAction) {
        let graph = scene
        let roots = graph.roots(of: ids.filter { graph.byID[$0].map { !$0.locked && $0.visible } == true })
        let box = roots.compactMap { graph.byID[$0]?.visualRect }.reduce(CGRect.null) { $0.union($1) }
        guard !box.isNull else { return }
        if action == .rotateRight {
            rotate(roots, by: -90, around: CGPoint(x: box.midX, y: box.midY), scene: graph)
            return
        }
        let horizontal = action == .flipHorizontal
        let mirror = CGAffineTransform(translationX: box.midX, y: box.midY)
            .scaledBy(x: horizontal ? -1 : 1, y: horizontal ? 1 : -1)
            .translatedBy(x: -box.midX, y: -box.midY)
        for i in layers.indices where roots.contains(layers[i].id) {
            if roots.count == 1 {
                if horizontal { layers[i].flippedX = layers[i].flippedX == true ? nil : true }
                else { layers[i].flippedY = layers[i].flippedY == true ? nil : true }
            } else if let item = graph.byID[layers[i].id] {
                let toParent = mirror.concatenating(item.parentToPage.inverted())
                let center = CGPoint(x: item.rect.midX, y: item.rect.midY).applying(toParent)
                layers[i].x = center.x - item.layer.width/2
                layers[i].y = center.y - item.layer.height/2
                layers[i].setOrientation(item.toPage.concatenating(toParent), flipX: (item.layer.flippedX == true) != horizontal)
            }
        }
    }

    /// Rotate selection roots in page space, then map their centers back into each parent.
    mutating func rotate(_ ids: Set<UUID>, by degrees: Double, around pivot: CGPoint, scene graph: PageScene) {
        let roots = graph.roots(of: ids)
        let transform = Layer.turn(degrees, about: pivot)
        for i in layers.indices where roots.contains(layers[i].id) {
            guard let item = graph.byID[layers[i].id], item.visible, !item.locked else { continue }
            if roots.count > 1 {
                let center = CGPoint(x: item.rect.midX, y: item.rect.midY).applying(transform).applying(item.parentToPage.inverted())
                layers[i].x = center.x - item.layer.width/2; layers[i].y = center.y - item.layer.height/2
            }
            let t = item.parentToPage
            layers[i].setAngle(item.layer.angle + (t.a*t.d - t.b*t.c < 0 ? -degrees : degrees))
        }
    }

    mutating func place(_ layer: Layer, in parent: UUID?) {
        var local = layer
        local.adopt(parent.flatMap { scene.byID[$0] }, at: CGPoint(x: layer.rect.midX, y: layer.rect.midY), orientation: layer.turn)
        layers.append(local)
    }

    mutating func reparent(_ selection: Set<UUID>, to parent: UUID?) {
        let graph = scene
        let roots = graph.roots(of: selection)
        if let parent {
            guard graph.byID[parent]?.layer.kind == .frame, !roots.contains(parent),
                  roots.isDisjoint(with: graph.ancestors(of: parent)) else { return }
        }
        let destination = parent.flatMap { graph.byID[$0] }
        for i in layers.indices where roots.contains(layers[i].id) && layers[i].parentID != parent {
            guard let item = graph.byID[layers[i].id] else { continue }
            layers[i].adopt(destination, at: CGPoint(x: item.rect.midX, y: item.rect.midY), orientation: item.toPage)
        }
    }

    /// Each selected root gets its own copy at the target's position and sibling slot.
    mutating func replaceSelection(_ ids: Set<UUID>, with source: [Layer], importing: Bool) -> Set<UUID> {
        guard !source.isEmpty, Self.validLayers(source) else { return [] }
        let srcRoots = source.filter { $0.parentID == nil }
        let sourceBox = srcRoots.reduce(CGRect.null) { $0.union($1.rect) }
        guard !sourceBox.isNull else { return [] }
        let graph = scene, roots = graph.roots(of: ids)
        let targets = layers.filter { roots.contains($0.id) && graph.byID[$0.id]?.locked == false }
        var draft = self, selected = Set<UUID>()
        for target in targets {
            guard let slot = draft.layers.firstIndex(where: { $0.id == target.id }) else { return [] }
            let before = Set(draft.layers[..<slot].map(\.id))
            draft.removeBranches([target.id])
            let insertion = draft.layers.prefix { before.contains($0.id) }.count
            let first = draft.layers.count
            let copies = draft.insertCopies(source, in: nil, offset: 0, importing: importing)
            guard !copies.isEmpty else { return [] }
            var branch = Array(draft.layers[first...])
            draft.layers.removeSubrange(first...)
            for i in branch.indices where copies.contains(branch[i].id) {
                branch[i].parentID = target.parentID
                branch[i].x += target.x-sourceBox.minX; branch[i].y += target.y-sourceBox.minY
                branch[i].horizontalConstraint = target.horizontalConstraint; branch[i].verticalConstraint = target.verticalConstraint
                branch[i].absolutePosition = target.absolutePosition
                branch[i].gridRow = target.gridRow; branch[i].gridColumn = target.gridColumn
                branch[i].rowSpan = target.rowSpan; branch[i].columnSpan = target.columnSpan
            }
            draft.layers.insert(contentsOf: branch, at: insertion)
            selected.formUnion(copies)
        }
        if !selected.isEmpty { self = draft }
        return selected
    }

    mutating func removeBranches(_ ids: Set<UUID>) {
        let all = Set(scene.subtree(ids).map(\.id))
        layers.removeAll { all.contains($0.id) }
        clearPrototypeDestinations(all)
    }

    mutating func clearPrototypeDestinations(_ all: Set<UUID>) {
        if startingFrame.map(all.contains) == true { startingFrame = nil }
        for i in layers.indices where layers[i].prototypeInteractions != nil {
            layers[i].prototypeInteractions?.removeAll { $0.destination.map(all.contains) == true }
        }
        for i in layers.indices where layers[i].prototypeTarget.map(all.contains) == true { layers[i].prototypeTarget = nil }
    }

    /// Clipboard roots are in page coordinates. Descendants retain their local coordinates.
    mutating func insertCopies(_ input: [Layer], in parent: UUID?, offset: CGFloat, importing: Bool = false) -> Set<UUID> {
        guard Self.validLayers(input) else { return [] }
        let ids = Dictionary(uniqueKeysWithValues: input.map { ($0.id, UUID()) })
        let destination = parent.flatMap { scene.byID[$0] }
        var selection: Set<UUID> = []
        let copied = Artboard(layers:input).scene
        var definitions: [UUID: UUID] = [:], families: [UUID: UUID] = [:], slots: [UUID: UUID] = [:]
        if importing {
            for layer in input {
                if let def = layer.component {
                    definitions[def.id] = UUID()
                    families[def.family] = families[def.family] ?? UUID()
                }
                if copied.ancestors(of: layer.id).contains(where: { copied.byID[$0]?.layer.component != nil }) {
                    let sourceSlot = layer.slot ?? layer.id
                    // Variants share slot IDs; preserve that relationship when importing their masters.
                    if slots[sourceSlot] == nil { slots[sourceSlot] = ids[layer.id] }
                }
            }
        }
        for var layer in input {
            layer.migrateImageFill()
            if importing {
                if let def = layer.component, let key = definitions[def.id], let family = families[def.family] {
                    layer.component?.id = key
                    layer.component?.family = family
                }
                if let source = layer.componentSource { layer.componentSource = ids[source] ?? source }
                if var properties = layer.component?.exposed {
                    for i in properties.indices { properties[i].target = ids[properties[i].target] ?? properties[i].target }
                    layer.component?.exposed = properties
                }
                if var values = layer.componentValues {
                    for (id,value) in values { if case .component(let key) = value { values[id] = .component(definitions[key] ?? key) } }
                    layer.componentValues = values
                }
                if let set = layer.componentSet { layer.componentSet = families[set] }
                if let slot = layer.slot { layer.slot = slots[slot] ?? slot }
                else if let slot = slots[layer.id] { layer.slot = slot }
                if let master = layer.instanceOf, let newMaster = definitions[master] { layer.instanceOf = newMaster }
            } else if let def = layer.component {
                layer.component = nil
                layer.instanceOf = def.id
            } else if copied.ancestors(of:layer.id).contains(where:{ copied.byID[$0]?.layer.component != nil }) {
                layer.slot = layer.slot ?? layer.id
            }
            if !importing { layer.componentSet = nil }
            if let target = layer.prototypeTarget { layer.prototypeTarget = ids[target] ?? (importing ? nil : target) }
            if let rules = layer.prototypeInteractions {
                layer.prototypeInteractions = rules.map { rule in
                    var copy = rule
                    copy.id = UUID()
                    if let target = rule.destination { copy.destination = ids[target] ?? (importing ? nil : target) }
                    if let target = rule.elseDestination { copy.elseDestination = ids[target] ?? (importing ? nil : target) }
                    if let target = rule.instanceID { copy.instanceID = ids[target] ?? (importing ? nil : target) }
                    return copy
                }
            }
            layer.id = ids[layer.id]!
            if let original = layer.parentID {
                layer.parentID = ids[original]
            } else {
                layer.adopt(destination, at: CGPoint(x: layer.rect.midX+offset,y: layer.rect.midY+offset), orientation: layer.turn)
                selection.insert(layer.id)
            }
            layers.append(layer)
        }
        return selection
    }

    mutating func wrap(_ ids: Set<UUID>, stack: Bool = false, group: Bool = false) -> UUID? {
        let graph = scene
        let roots = graph.roots(of: ids)
        let items = layers.filter { roots.contains($0.id) }
        guard let first = items.first, items.allSatisfy({ $0.parentID == first.parentID }),
              items.allSatisfy({ graph.byID[$0.id]?.locked == false }),
              let z = layers.lastIndex(where: { roots.contains($0.id) }) else { return nil }
        let bounds = items.reduce(CGRect.null) { $0.union($1.rect) }
        var frame = Layer(kind: .frame, name: "Frame \(layers.filter { $0.kind == .frame }.count+1)",
                          x: bounds.minX, y: bounds.minY, width: max(1,bounds.width), height: max(1,bounds.height), fill: "FFFFFF")
        frame.parentID = first.parentID
        frame.frameFill = false
        if group {
            frame.isGroup = true
            frame.clipsContent = false
            frame.name = "Group"
        }
        if stack { frame.stack = StackLayout(axis: bounds.width >= bounds.height ? .horizontal : .vertical, gap: 0, padding: 0) }
        layers.insert(frame, at: z + 1)
        reparent(roots, to: frame.id)
        reflow()
        return frame.id
    }

    mutating func ungroup(_ id: UUID) -> Set<UUID> {
        guard let index = layers.firstIndex(where:{ $0.id == id && $0.kind == .frame }),
              scene.byID[id]?.locked == false else { return [] }
        let frame = layers[index]
        let children = Set(layers.filter { $0.parentID == id }.map(\.id))
        reparent(children,to:frame.parentID)
        let ordered = layers.filter { children.contains($0.id) }
        let slot = layers[..<index].filter { !children.contains($0.id) }.count
        layers.removeAll { $0.id == id || children.contains($0.id) }
        layers.insert(contentsOf:ordered,at:slot)
        return children
    }

    mutating func fitGroups() {
        guard layers.contains(where:{ $0.isGroup == true }) else { return }
        let indices = Dictionary(uniqueKeysWithValues:layers.indices.map { (layers[$0].id,$0) })
        let children = Dictionary(grouping:layers.indices,by:{ layers[$0].parentID })
        for entry in scene.ordered.reversed() where entry.layer.isGroup == true {
            guard let i = indices[entry.id], let members = children[entry.id], !members.isEmpty else { continue }
            let rect = members.reduce(CGRect.null) { $0.union(layers[$1].rect) }
            layers[i].x += rect.minX
            layers[i].y += rect.minY
            layers[i].width = max(1,rect.width)
            layers[i].height = max(1,rect.height)
            for j in members {
                layers[j].x -= rect.minX
                layers[j].y -= rect.minY
            }
        }
    }

    static func validLayers(_ layers: [Layer]) -> Bool {
        var lookup = [UUID: Int](minimumCapacity: layers.count)
        for i in layers.indices {
            guard lookup.updateValue(i, forKey: layers[i].id) == nil else { return false }
        }
        for layer in layers {
            guard [layer.x,layer.y,layer.width,layer.height,layer.fontSize,layer.strokeWidth].allSatisfy(\.isFinite),
                  (layer.textRuns ?? []).allSatisfy({ $0.valid && $0.location + $0.length <= layer.text.utf16.count }),
                  (layer.layoutGuides ?? []).allSatisfy(\.valid) else { return false }
            if let radii = layer.cornerRadii, !radii.clockwise.allSatisfy({ $0.isFinite && $0 >= 0 }) { return false }
            if let effects = layer.slideEffects, !effects.allSatisfy(\.valid) || Set(effects.map(\.id)).count != effects.count { return false }
            if let transition = layer.slideTransition, !(1...10000).contains(transition.duration) { return false }
            if let rules = layer.prototypeInteractions,
               Set(rules.map(\.id)).count != rules.count || !rules.allSatisfy(\.valid) { return false }
            guard layer.angle.isFinite, layer.width > 0, layer.height > 0, layer.fontSize > 0, layer.strokeWidth >= 0,
                  (0...1).contains(layer.opacity) else { return false }
            if (layer.extraFills?.count ?? 0) > 15 || (layer.paint == nil && layer.extraFills?.isEmpty == false) { return false }
            if let strokes = layer.strokes, strokes.count > 16 || Set(strokes.map(\.id)).count != strokes.count || !strokes.allSatisfy({ $0.valid }) { return false }
            if let contours = layer.contours, contours.contains(where: { contour in
                contour.regionPaint?.isValid == false || contour.radii?.contains { !$0.isFinite || $0 < 0 } == true
            }) { return false }
            for paint in (layer.strokes ?? []).map(\.paint) + [layer.paint].compactMap({ $0 }) + (layer.extraFills ?? []) {
                guard paint.isValid else { return false }
            }
            if let effects = layer.effects, !effects.allSatisfy({
                ($0.kind != .shader || $0.shader?.valid == true) && ($0.optics?.valid ?? true) && $0.kind.radiusRange.contains($0.radius) && abs($0.x) <= 100 && abs($0.y) <= 100 &&
                abs($0.spread) <= 50 && (0...1).contains($0.opacity) && (0...1).contains($0.tintOpacity ?? 0.22) && (0.2...20).contains($0.scale) &&
                (0.2...20).contains($0.scaleY ?? $0.scale) && (0...1).contains($0.noiseDensity ?? 1) && (0...1).contains($0.secondOpacity ?? $0.opacity)
            }) { return false }
            guard layer.parentID != nil else { continue }
            var ancestor = layer.parentID
            var seen = Set([layer.id])
            while let id = ancestor {
                guard seen.count <= 128, seen.insert(id).inserted, let parent = lookup[id], layers[parent].kind == .frame else { return false }
                ancestor = layers[parent].parentID
            }
        }
        return true
    }

    func exportArea(selection: Set<UUID>) throws -> Artboard {
        let graph = scene
        let roots = selection.isEmpty ? Set(layers.filter { $0.parentID == nil }.map(\.id)) : graph.roots(of: selection)
        var copies = graph.branchCopies(roots)
        // A selected frame always exports its own rectangle.
        let rect: CGRect
        if roots.count == 1, let id = roots.first, let item = graph.byID[id], item.layer.kind == .frame {
            var frameRect = item.visualRect
            for s in item.layer.strokes ?? [] where s.visible {
                frameRect = frameRect.union(item.inPage(item.layer.strokeOutline(s)).bounds)
            }
            rect = frameRect
        } else {
            let branches = Dictionary(grouping: copies, by: \.parentID)
            rect = (branches[nil] ?? []).filter(\.visible).reduce(CGRect.null) {
                $0.union(EffectRenderer.visualBounds($1, children: branches, exact:true))
            }
        }
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { throw CocoaError(.fileWriteUnknown) }
        for i in copies.indices where copies[i].parentID == nil {
            copies[i].x -= rect.minX
            copies[i].y -= rect.minY
        }
        let title = roots.count == 1 ? graph.byID[roots.first!]?.layer.name : nil
        return Artboard(name: title ?? name, width: ceil(rect.width), height: ceil(rect.height),
                        background: background, transparent: !selection.isEmpty, layers: copies)
    }
}

extension Artboard {
    /// Swap only sibling slots so an unrelated branch keeps its original ordering.
    mutating func moveOneLevel(_ ids: Set<UUID>, forward: Bool) {
        let roots = scene.roots(of: ids)
        let siblings = Dictionary(grouping: layers.indices, by: { layers[$0].parentID })
        for slots in siblings.values where slots.count > 1 {
            let pairs = Array(zip(slots, slots.dropFirst()))
            for (lower, upper) in forward ? Array(pairs.reversed()) : pairs {
                let source = forward ? lower : upper
                let target = forward ? upper : lower
                if roots.contains(layers[source].id) && !roots.contains(layers[target].id) {
                    layers.swapAt(source, target)
                }
            }
        }
    }
}

/// Sidebar order runs front to back; the renderer traverses siblings back to front.
enum LayerDropSlot: Equatable {
    case above(UUID), inside(UUID), below(UUID), page

    var rowID: UUID? {
        switch self {
        case .above(let id), .inside(let id), .below(let id): id
        case .page: nil
        }
    }

    static func row(_ layer: Layer, y: CGFloat, height: CGFloat) -> Self {
        if layer.kind == .frame && y >= height/4 && y < 3*height/4 { return .inside(layer.id) }
        return y < height/2 ? .above(layer.id) : .below(layer.id)
    }
}

extension Artboard {
    @discardableResult
    mutating func moveLayers(_ ids: Set<UUID>, to slot: LayerDropSlot) -> Bool {
        let graph = scene
        let roots = graph.roots(of: ids)
        guard !roots.isEmpty, roots.allSatisfy({ graph.byID[$0]?.locked == false }) else { return false }
        let parent: UUID?
        if let id = slot.rowID {
            guard let row = graph.byID[id], !roots.contains(id), roots.isDisjoint(with: graph.ancestors(of: id)) else { return false }
            if case .inside = slot {
                guard row.layer.kind == .frame, !row.locked else { return false }
                parent = id
            } else { parent = row.layer.parentID }
        } else { parent = nil }
        if let parent, graph.byID[parent]?.locked != false { return false }

        reparent(roots, to: parent)
        let byID = Dictionary(uniqueKeysWithValues: layers.filter { roots.contains($0.id) }.map { ($0.id, $0) })
        let moved = graph.ordered.compactMap { byID[$0.id] }
        layers.removeAll { roots.contains($0.id) }
        switch slot {
        case .above(let id), .below(let id):
            let i = layers.firstIndex { $0.id == id }!
            layers.insert(contentsOf: moved, at: slot == .above(id) ? i+1 : i)
        case .inside: layers.append(contentsOf: moved)
        case .page: layers.insert(contentsOf: moved, at: 0)
        }
        return true
    }
}
