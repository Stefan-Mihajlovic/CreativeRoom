import Foundation

// Keys address properties; IDs address pages, layers, stops and comments independently
// of their current index. Reordering a known subset keeps concurrently inserted items.
enum LiveValue: Codable, Equatable {
    case object([String: LiveValue]), list([LiveValue]), string(String), number(Double), bool(Bool), bytes(Data), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([LiveValue].self) { self = .list(v) }
        else if let media = decoder.userInfo[RoomMedia.context] as? RoomMedia,
                let ref = try? c.decode(RoomMedia.Reference.self) { self = .bytes(try media.bytes(ref)) }
        else { self = .object(try c.decode([String: LiveValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .object(v): try c.encode(v)
        case let .list(v): try c.encode(v)
        case let .string(v): try c.encode(v)
        case let .number(v): try c.encode(v)
        case let .bool(v): try c.encode(v)
        case let .bytes(v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    var id: String? { if case let .object(o) = self, case let .string(s) = o["id"] { return s }; return nil }
    static func tree<T: Encodable>(_ value: T) throws -> Self {
        let media = RoomMedia()
        let structure = try media.encoder().encode(value)
        return try media.decoder().decode(Self.self, from: structure)
    }
    func design() throws -> Design {
        let media = RoomMedia()
        let structure = try media.encoder().encode(self)
        let value = try media.decoder().decode(Design.self, from: structure)
        guard value.hasReadableStructure else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }
}

struct LiveEdits: Codable, Equatable {
    enum Key: Codable, Equatable { case field(String), item(String) }
    struct Change: Codable, Equatable {
        var path: [Key]
        var value: LiveValue?
        var order: [String]?
    }
    var changes: [Change] = []
    init(_ before: LiveValue, _ after: LiveValue) { diff(before, after, []) }

    var onlyComments: Bool {
        changes.allSatisfy { change in
            let path = change.path
            guard path.count >= 3, path[0] == .field("boards"), case .item = path[1] else { return false }
            return path[2] == .field("comments")
        }
    }

    private mutating func diff(_ a: LiveValue, _ b: LiveValue, _ path: [Key]) {
        guard a != b else { return }
        switch (a,b) {
        case let (.object(x), .object(y)):
            for key in Set(x.keys).union(y.keys).sorted() {
                let p = path + [.field(key)]
                if key == "comments", path.count == 2, path.first == .field("boards"), y[key] == nil, let previous = x[key] {
                    diff(previous, .list([]), p)
                } else if let old = x[key], let new = y[key] { diff(old,new,p) }
                else { changes.append(Change(path: p, value: y[key])) }
            }
        case let (.list(x), .list(y)) where (x + y).allSatisfy({ $0.id != nil }) &&
            Set(x.compactMap(\.id)).count == x.count && Set(y.compactMap(\.id)).count == y.count:
            let old = Dictionary(uniqueKeysWithValues: x.map { ($0.id!, $0) })
            let new = Dictionary(uniqueKeysWithValues: y.map { ($0.id!, $0) })
            for item in x where new[item.id!] == nil { changes.append(Change(path: path + [.item(item.id!)])) }
            for item in y {
                let p = path + [.item(item.id!)]
                if let prev = old[item.id!] { diff(prev,item,p) } else { changes.append(Change(path: p,value: item)) }
            }
            if x.compactMap(\.id) != y.compactMap(\.id) { changes.append(Change(path:path,order:y.compactMap(\.id))) }
        default: changes.append(Change(path:path,value:b))
        }
    }
    // Paint, typography, effects, insertion and reordering use the same wire
    // paths as a full diff. Only encode layers that actually changed.
    static func layerChanges(_ before: Design, _ after: Design) throws -> Self? {
        guard before.boards.count == after.boards.count else { return nil }
        var metadata = before
        for p in before.boards.indices { metadata.boards[p].layers = after.boards[p].layers }
        guard metadata == after else { return nil }
        var patch = Self(.null, .null)
        for p in before.boards.indices {
            let old = before.boards[p], new = after.boards[p]
            if old.layers == new.layers { continue }
            let path: [Key] = [.field("boards"), .item(old.id.uuidString), .field("layers")]
            let prior = Dictionary(uniqueKeysWithValues: old.layers.indices.map { (old.layers[$0].id, $0) })
            let ids = new.layers.map(\.id)
            let current = Set(ids)
            for layer in old.layers where !current.contains(layer.id) {
                patch.changes.append(Change(path: path + [.item(layer.id.uuidString)]))
            }
            for layer in new.layers {
                if let i = prior[layer.id] {
                    let previous = old.layers[i]
                    guard previous != layer else { continue }
                    patch.diff(try LiveValue.tree(previous), try LiveValue.tree(layer), path + [.item(layer.id.uuidString)])
                } else {
                    patch.changes.append(Change(path: path + [.item(layer.id.uuidString)], value: try LiveValue.tree(layer)))
                }
            }
            if !old.layers.elementsEqual(new.layers, by: { $0.id == $1.id }) {
                patch.changes.append(Change(path: path, order: ids.map(\.uuidString)))
            }
        }
        return patch.changes.isEmpty ? nil : patch
    }

    // Batch direct property edits on one page. Copy its layer list once for an
    // entire multi-selection, not once per coordinate per object.
    private func applyingFields(to tree: LiveValue) -> LiveValue? {
        guard let first = changes.first, first.path.count == 5, first.path[0] == .field("boards"),
              case let .item(page) = first.path[1], first.path[2] == .field("layers"),
              case var .object(root) = tree, case var .list(pages)? = root["boards"],
              let p = pages.firstIndex(where: { $0.id == page }), case var .object(board) = pages[p],
              case var .list(layers)? = board["layers"] else { return nil }
        var fields = [String: [Change]]()
        for change in changes {
            let path = change.path
            guard path.count == 5, path.prefix(3) == first.path.prefix(3), change.order == nil,
                  case let .item(id) = path[3], case let .field(field) = path[4], field != "id" else { return nil }
            fields[id, default: []].append(change)
        }
        for i in layers.indices {
            guard let id = layers[i].id, let edits = fields.removeValue(forKey: id),
                  case var .object(layer) = layers[i] else { continue }
            for change in edits {
                if case let .field(field) = change.path[4] { layer[field] = change.value }
            }
            layers[i] = .object(layer)
            if fields.isEmpty { break }
        }
        board["layers"] = .list(layers)
        pages[p] = .object(board)
        root["boards"] = .list(pages)
        return .object(root)
    }

    func applied(to tree: LiveValue, matching expected: LiveValue? = nil) throws -> LiveValue {
        guard changes.count <= 200_000 else { throw CocoaError(.fileReadCorruptFile) }
        if expected == nil, changes.count > 2, let updated = applyingFields(to: tree) { return updated }
        var result = tree
        for c in changes {
            guard c.path.count <= 48 else { throw CocoaError(.fileReadCorruptFile) }
            if let expected {
                let a = tree.at(c.path[...]), b = expected.at(c.path[...])
                if c.order == nil && a != b { continue }
                if c.order != nil, case let .list(x)? = a, case let .list(y)? = b {
                    let ids = Set(x.compactMap(\.id)).intersection(y.compactMap(\.id))
                    if x.compactMap(\.id).filter(ids.contains) != y.compactMap(\.id).filter(ids.contains) { continue }
                }
            }
            // Two peers can both post the first thread on a page with no comments field.
            if c.path.count == 3, c.path.first == .field("boards"), c.path.last == .field("comments"),
               case let .list(added)? = c.value, case let .list(existing)? = result.at(c.path[...]) {
                let ids = Set(existing.compactMap(\.id))
                let merged = existing + added.filter { !ids.contains($0.id ?? "") }
                try result.edit(c.path[...], Change(path:c.path,value:.list(merged)))
            } else { try result.edit(c.path[...], c) }
        }
        return result
    }
}
private extension LiveValue {
    func at(_ path: ArraySlice<LiveEdits.Key>) -> LiveValue? {
        guard let head = path.first else { return self }
        switch (self,head) {
        case let (.object(o), .field(k)): return o[k]?.at(path.dropFirst())
        case let (.list(a), .item(k)): return a.first { $0.id == k }?.at(path.dropFirst())
        default: return nil
        }
    }
    mutating func edit(_ path: ArraySlice<LiveEdits.Key>, _ change: LiveEdits.Change) throws {
        guard let head = path.first else {
            if let ids = change.order, case let .list(list) = self {
                let positions = Set(ids)
                guard positions.count == ids.count else { throw CocoaError(.fileReadCorruptFile) }
                var map: [String:LiveValue] = [:]
                for v in list { if let id = v.id { map[id] = v } }
                var iter = ids.compactMap { map[$0] }.makeIterator()
                self = .list(list.map { v in v.id.map(positions.contains) == true ? iter.next() ?? v : v })
            } else if let v = change.value { self = v }
            return
        }
        let leaf = path.count == 1 && change.order == nil
        switch (self,head) {
        case (var .object(o), let .field(k)):
            if leaf { o[k] = change.value } else { try o[k]?.edit(path.dropFirst(),change) }
            self = .object(o)
        case (var .list(a), let .item(k)):
            if let i = a.firstIndex(where: { $0.id == k }) {
                if leaf && change.value == nil { a.remove(at:i) } else { try a[i].edit(path.dropFirst(),change) }
            } else if leaf, let v = change.value, v.id == k { a.append(v) }
            self = .list(a)
        default: break // Concurrent deletion wins over an edit inside the deleted object.
        }
    }
}

// A complete, disposable preview relative to the committed page, never an undoable edit.
// Geometry is the common case: dragging a photo must not transmit its pixels.
struct RoomDraft: Codable {
    enum Update: Codable {
        case pose(UUID, CGRect, Double?)
        case insert(Layer), remove(UUID), fields(UUID, LiveEdits)
    }
    var updates: [Update] = []
    init() {}
    init(from base: Artboard, to next: Artboard) throws {
        // During a drag, IDs and stacking order normally stay fixed. Do not copy
        // every layer (including its paints and media) into a dictionary per sample.
        let aligned = base.layers.elementsEqual(next.layers, by: { $0.id == $1.id })
        var previous = [UUID: Int]()
        if !aligned {
            for i in base.layers.indices { previous[base.layers[i].id] = i }
            let ids = Set(next.layers.map(\.id))
            for old in base.layers where !ids.contains(old.id) { updates.append(.remove(old.id)) }
        }
        for i in next.layers.indices {
            let layer = next.layers[i]
            guard let j = aligned ? i : previous[layer.id] else { updates.append(.insert(layer)); continue }
            var old = base.layers[j]
            guard old != layer else { continue }
            let original = old
            old.x = layer.x; old.y = layer.y; old.width = layer.width; old.height = layer.height; old.rotation = layer.rotation
            if old == layer { updates.append(.pose(layer.id, layer.rect, layer.rotation)) }
            else { updates.append(.fields(layer.id, LiveEdits(try LiveValue.tree(original), try LiveValue.tree(layer)))) }
        }
    }
    func applying(to board: Artboard) -> Artboard? {
        guard updates.count <= 8192 else { return nil }
        var result = board
        // Only build an index for a larger selection. Poses cannot change
        // hierarchy, text, effects or references, so validate just the geometry.
        let indices = updates.count > 4 ? Dictionary(uniqueKeysWithValues: board.layers.indices.map { (board.layers[$0].id, $0) }) : nil
        func index(_ id: UUID) -> Int? {
            if let indices { return indices[id] }
            return board.layers.firstIndex { $0.id == id }
        }
        var posesOnly = true
        var removed = Set<UUID>()
        for update in updates {
            switch update {
            case let .remove(id): posesOnly = false; removed.insert(id)
            case let .insert(layer):
                posesOnly = false
                if index(layer.id) == nil { result.layers.append(layer) }
            case let .pose(id, r, angle):
                guard r.origin.x.isFinite, r.origin.y.isFinite, r.width.isFinite, r.height.isFinite,
                      r.size.width > 0, r.size.height > 0, angle?.isFinite != false else { return nil }
                guard let i = index(id) else { continue }
                result.layers[i].x = r.origin.x; result.layers[i].y = r.origin.y
                result.layers[i].width = r.width; result.layers[i].height = r.height; result.layers[i].rotation = angle
            case let .fields(id, patch):
                posesOnly = false
                guard let i = index(id) else { continue }
                let media = RoomMedia()
                guard let old = try? LiveValue.tree(result.layers[i]), let tree = try? patch.applied(to:old),
                      let data = try? media.encoder().encode(tree), let layer = try? media.decoder().decode(Layer.self, from:data),
                      layer.id == id else { return nil }
                result.layers[i] = layer
            }
        }
        if !removed.isEmpty { result.layers.removeAll { removed.contains($0.id) } }
        return posesOnly || Artboard.validLayers(result.layers) ? result : nil
    }
}

extension LiveEdits {
    // Inline typing usually changes just text and its measured box. Keep image-heavy
    // documents out of the JSON encoder on each keystroke; use the normal wire format.
    static func typing(_ before: Design, _ after: Design) -> Self? {
        guard before.boards.count == after.boards.count else { return nil }
        for (p,b) in before.boards.enumerated() where b != after.boards[p] {
            let next = after.boards[p]
            guard b.id == next.id, b.layers.count == next.layers.count else { return nil }
            for (i,old) in b.layers.enumerated() where old != next.layers[i] {
                let new = next.layers[i]
                guard old.kind == .text, old.text != new.text else { return nil }
                var candidate = before
                var edited = old; edited.text = new.text; edited.width = new.width; edited.height = new.height
                edited.textRuns = new.textRuns
                edited.textVariable = new.textVariable
                candidate.boards[p].layers[i] = edited
                guard candidate == after else { return nil }
                let prefix: [Key] = [.field("boards"),.item(b.id.uuidString),.field("layers"),.item(old.id.uuidString)]
                var edits = Self(.null,.null)
                func set(_ field: String, _ value: LiveValue?) {
                    edits.changes.append(Change(path:prefix + [.field(field)],value:value))
                }
                set("text",.string(new.text))
                if old.textRuns != new.textRuns {
                    if let runs = new.textRuns {
                        guard let value = try? LiveValue.tree(runs) else { return nil }
                        set("textRuns", value)
                    } else { set("textRuns", nil) }
                }
                if old.width != new.width { set("width",.number(new.width)) }
                if old.height != new.height { set("height",.number(new.height)) }
                if old.textVariable != new.textVariable { set("textVariable",new.textVariable.map { .string($0.uuidString) }) }
                return edits
            }
            return nil
        }
        return nil
    }

    func applyingTyping(to base: Design) -> Design? {
        guard (1...5).contains(changes.count), let first = changes.first, first.path.count == 5,
              first.path[0] == .field("boards"), first.path[2] == .field("layers"),
              case let .item(page) = first.path[1], case let .item(layer) = first.path[3],
              let p = base.boards.firstIndex(where:{ $0.id.uuidString == page }),
              let i = base.boards[p].layers.firstIndex(where:{ $0.id.uuidString == layer && $0.kind == .text }) else { return nil }
        var updated = base.boards[p].layers[i]
        for c in changes {
            guard c.order == nil, c.path.count == 5, c.path.prefix(4) == first.path.prefix(4) else { return nil }
            switch (c.path[4], c.value) {
            case let (.field("text"),.string(value)?): updated.text = value
            case let (.field("width"),.number(v)?) where v.isFinite && v > 0: updated.width = v
            case let (.field("height"),.number(v)?) where v.isFinite && v > 0: updated.height = v
            case (.field("textRuns"), nil): updated.textRuns = nil
            case let (.field("textRuns"), value?):
                guard case .list = value, let bytes = try? JSONEncoder().encode(value),
                      let runs = try? JSONDecoder().decode([TextRun].self, from: bytes) else { return nil }
                updated.textRuns = runs
            case (.field("textVariable"),nil): updated.textVariable = nil
            default: return nil
            }
        }
        let length = updated.text.utf16.count
        guard updated.textRuns?.allSatisfy({ $0.valid && $0.location + $0.length <= length }) != false else { return nil }
        var result = base; result.boards[p].layers[i] = updated
        return result
    }
}

extension LiveEdits {
    // Compare document and page metadata separately so unchanged layers are
    // visited once, even when the edited object is at the end of a large page.
    static func movement(_ before: Design, _ after: Design) -> Self? {
        guard before.boards.count == after.boards.count else { return nil }
        var metadata = before
        var patch = Self(.null, .null)
        for p in before.boards.indices {
            let old = before.boards[p], new = after.boards[p]
            guard old.id == new.id, old.layers.count == new.layers.count else { return nil }
            metadata.boards[p].layers = new.layers
            for i in old.layers.indices where old.layers[i] != new.layers[i] {
                var a = old.layers[i]
                let b = new.layers[i]
                let path: [Key] = [.field("boards"), .item(old.id.uuidString), .field("layers"), .item(a.id.uuidString)]
                func set(_ key: String, _ value: Double?) {
                    patch.changes.append(Change(path: path + [.field(key)], value: value.map(LiveValue.number)))
                }
                if a.x != b.x { set("x", b.x); a.x = b.x }
                if a.y != b.y { set("y", b.y); a.y = b.y }
                if a.width != b.width { set("width", b.width); a.width = b.width }
                if a.height != b.height { set("height", b.height); a.height = b.height }
                if a.rotation != b.rotation { set("rotation", b.rotation); a.rotation = b.rotation }
                if a.opacity != b.opacity { set("opacity", b.opacity); a.opacity = b.opacity }
                guard a == b else { return nil }
            }
        }
        return !patch.changes.isEmpty && metadata == after ? patch : nil
    }

    func applyingMovement(to base: Design) -> Design? {
        guard !changes.isEmpty else { return nil }
        var result = base
        var layers: [Int: [UUID: Int]] = [:]
        var last: (page: String, id: String, p: Int, i: Int)?
        for change in changes {
            let path = change.path
            guard change.order == nil, path.count == 5, path[0] == .field("boards"),
                  case let .item(page) = path[1], path[2] == .field("layers"),
                  case let .item(id) = path[3], case let .field(field) = path[4] else { return nil }
            let p: Int, i: Int
            if let last, last.page == page, last.id == id {
                (p, i) = (last.p, last.i)
            } else {
                guard let pageID = UUID(uuidString: page), pageID.uuidString == page,
                      let layerID = UUID(uuidString: id), layerID.uuidString == id else { return nil }
                guard let index = base.boards.firstIndex(where: { $0.id == pageID }) else { continue }
                p = index
                let items = base.boards[p].layers
                if changes.count > 6, layers[p] == nil {
                    layers[p] = Dictionary(uniqueKeysWithValues: items.indices.map { (items[$0].id, $0) })
                }
                let match: Int?
                if let indices = layers[p] { match = indices[layerID] }
                else { match = items.firstIndex { $0.id == layerID } }
                guard let match else { continue }
                i = match
                last = (page, id, p, i)
            }
            if field == "rotation", change.value == nil { result.boards[p].layers[i].rotation = nil; continue }
            guard case let .number(value)? = change.value, value.isFinite else { return nil }
            switch field {
            case "x": result.boards[p].layers[i].x = value
            case "y": result.boards[p].layers[i].y = value
            case "width" where value > 0: result.boards[p].layers[i].width = value
            case "height" where value > 0: result.boards[p].layers[i].height = value
            case "rotation": result.boards[p].layers[i].rotation = value
            case "opacity" where (0...1).contains(value): result.boards[p].layers[i].opacity = value
            default: return nil
            }
        }
        return result
    }

    func applyingIncremental(to design: Design, updated: LiveValue? = nil) -> Design? {
        if let simple = applyingMovement(to: design) ?? applyingTyping(to: design) { return simple }
        // Structural changes go through full decoding. For edits inside existing
        // layers, read only their final values from the already-patched snapshot.
        guard let updated, let first = changes.first, first.path.count >= 5,
              first.path[0] == .field("boards"), case let .item(page) = first.path[1],
              first.path[2] == .field("layers"), let p = design.boards.firstIndex(where: { $0.id.uuidString == page }),
              case let .list(layers)? = updated.at(first.path.prefix(3)),
              layers.count == design.boards[p].layers.count else { return nil }
        var dirty = Set<String>()
        for change in changes {
            guard change.path.count >= 5, change.path.prefix(3) == first.path.prefix(3),
                  case let .item(id) = change.path[3], case let .field(key) = change.path[4], key != "id" else { return nil }
            dirty.insert(id)
        }
        var result = design
        for i in layers.indices {
            guard let id = layers[i].id, dirty.remove(id) != nil else { continue }
            let media = RoomMedia()
            guard let data = try? media.encoder().encode(layers[i]),
                  let layer = try? media.decoder().decode(Layer.self, from: data),
                  layer.id == design.boards[p].layers[i].id else { return nil }
            result.boards[p].layers[i] = layer
        }
        guard dirty.isEmpty, Artboard.validLayers(result.boards[p].layers) else { return nil }
        return result
    }
}
