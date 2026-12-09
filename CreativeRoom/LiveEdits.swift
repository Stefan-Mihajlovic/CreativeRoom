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
    func applied(to tree: LiveValue, matching expected: LiveValue? = nil) throws -> LiveValue {
        guard changes.count <= 200_000 else { throw CocoaError(.fileReadCorruptFile) }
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
        let previous = Dictionary(uniqueKeysWithValues: base.layers.map { ($0.id, $0) })
        let ids = Set(next.layers.map(\.id))
        for old in base.layers where !ids.contains(old.id) { updates.append(.remove(old.id)) }
        for layer in next.layers {
            guard var old = previous[layer.id] else { updates.append(.insert(layer)); continue }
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
        let indices = Dictionary(uniqueKeysWithValues: board.layers.indices.map { (board.layers[$0].id, $0) })
        var removed = Set<UUID>()
        for update in updates {
            switch update {
            case let .remove(id): removed.insert(id)
            case let .insert(layer):
                if indices[layer.id] == nil { result.layers.append(layer) }
            case let .pose(id, r, angle):
                guard let i = indices[id] else { continue }
                result.layers[i].x = r.origin.x; result.layers[i].y = r.origin.y
                result.layers[i].width = r.width; result.layers[i].height = r.height; result.layers[i].rotation = angle
            case let .fields(id, patch):
                guard let i = indices[id] else { continue }
                let media = RoomMedia()
                guard let old = try? LiveValue.tree(result.layers[i]), let tree = try? patch.applied(to:old),
                      let data = try? media.encoder().encode(tree), let layer = try? media.decoder().decode(Layer.self, from:data),
                      layer.id == id else { return nil }
                result.layers[i] = layer
            }
        }
        if !removed.isEmpty { result.layers.removeAll { removed.contains($0.id) } }
        return Artboard.validLayers(result.layers) ? result : nil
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
    // Arrow repeats only need two numbers per moved layer. Never encode the board's images.
    static func movement(_ before: Design, _ after: Design) -> Self? {
        guard before.boards.count == after.boards.count else { return nil }
        var candidate = before
        var patch = Self(.null, .null)
        for p in before.boards.indices where before.boards[p] != after.boards[p] {
            let old = before.boards[p], new = after.boards[p]
            guard old.id == new.id, old.layers.count == new.layers.count else { return nil }
            for i in old.layers.indices where old.layers[i] != new.layers[i] {
                let a = old.layers[i], b = new.layers[i]
                guard a.id == b.id else { return nil }
                let path: [Key] = [.field("boards"), .item(old.id.uuidString), .field("layers"), .item(a.id.uuidString)]
                if a.x != b.x { patch.changes.append(Change(path: path + [.field("x")], value: .number(b.x))) }
                if a.y != b.y { patch.changes.append(Change(path: path + [.field("y")], value: .number(b.y))) }
                candidate.boards[p].layers[i].x = b.x
                candidate.boards[p].layers[i].y = b.y
            }
        }
        return !patch.changes.isEmpty && candidate == after ? patch : nil
    }

    func applyingMovement(to base: Design) -> Design? {
        guard let first = changes.first, first.path.last == .field("x") || first.path.last == .field("y") else { return nil }
        var result = base
        let pages = Dictionary(uniqueKeysWithValues: base.boards.indices.map { (base.boards[$0].id.uuidString, $0) })
        var layers: [Int: [String: Int]] = [:]
        for change in changes {
            let path = change.path
            guard change.order == nil, case let .number(value)? = change.value, value.isFinite, path.count == 5,
                  path[0] == .field("boards"), case let .item(page) = path[1], path[2] == .field("layers"),
                  case let .item(id) = path[3], path[4] == .field("x") || path[4] == .field("y") else { return nil }
            guard let p = pages[page] else { continue }
            if layers[p] == nil {
                let items = base.boards[p].layers
                layers[p] = Dictionary(uniqueKeysWithValues: items.indices.map { (items[$0].id.uuidString, $0) })
            }
            guard let i = layers[p]?[id] else { continue } // A concurrent deletion wins.
            if path[4] == .field("x") { result.boards[p].layers[i].x = value }
            else { result.boards[p].layers[i].y = value }
        }
        return result
    }

    func applyingIncremental(to design: Design) -> Design? {
        applyingMovement(to: design) ?? applyingTyping(to: design)
    }
}
