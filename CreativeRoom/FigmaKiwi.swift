import Foundation
import Compression
import libzstd

/// Figma clipboard archives carry the schema used by their writer. Interpret it as data so
/// additional fields in newer Figma releases can be read without generating or executing code.
enum FigmaKiwi {
    typealias Object = [String: Any]
    enum Failure: Error { case invalid, unsupported, tooLarge }
    static let limit = 48 * 1024 * 1024

    struct Reader {
        let data: Data
        var offset = 0
        var budget = 1_000_000

        mutating func take(_ count: Int) throws -> Data {
            guard count >= 0, count <= data.count - offset else { throw Failure.invalid }
            defer { offset += count }
            return data.subdata(in: offset..<offset + count)
        }
        mutating func byte() throws -> UInt8 {
            guard offset < data.count else { throw Failure.invalid }
            defer { offset += 1 }
            return data[offset]
        }
        mutating func word() throws -> UInt32 {
            guard data.count - offset >= 4 else { throw Failure.invalid }
            defer { offset += 4 }
            return data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        mutating func uint() throws -> Int {
            var value = 0
            for shift in stride(from: 0, through: 28, by: 7) {
                let b = Int(try byte())
                if shift == 28, b > 15 { throw Failure.invalid }
                value |= (b & 127) << shift
                if b < 128 { return value }
            }
            throw Failure.invalid
        }
        mutating func int() throws -> Int {
            let u = try uint()
            return u & 1 == 0 ? u >> 1 : ~(u >> 1)
        }
        mutating func string() throws -> String {
            guard let end = data[offset...].firstIndex(of: 0),
                  let value = String(data: data[offset..<end], encoding: .utf8) else { throw Failure.invalid }
            offset = end + 1
            return value
        }
        mutating func float() throws -> Double {
            if try byte() == 0 { return 0 }
            offset -= 1
            let bits = try word()
            let value = Float(bitPattern: (bits << 23) | (bits >> 9))
            guard value.isFinite else { throw Failure.invalid }
            return Double(value)
        }
    }

    struct Field {
        let name: String
        let type: Int
        let array: Bool
        let tag: Int
    }
    struct Definition {
        let name: String
        let kind: UInt8
        let fields: [Field]
        let tags: [Int: Field]
    }
    struct Schema {
        let definitions: [Definition]
        let root: Int
        init(_ bytes: Data) throws {
            var r = Reader(data: bytes)
            let count = try r.uint()
            guard count <= 8192 else { throw Failure.tooLarge }
            var types: [Definition] = []
            for _ in 0..<count {
                let name = try r.string(), kind = try r.byte(), count = try r.uint()
                guard kind <= 2, count <= 8192 else { throw Failure.invalid }
                var fields: [Field] = [], tags: [Int: Field] = [:]
                for _ in 0..<count {
                    let f = try Field(name: r.string(), type: r.int(), array: r.byte() & 1 == 1, tag: r.uint())
                    guard tags.updateValue(f, forKey: f.tag) == nil else { throw Failure.invalid }
                    fields.append(f)
                }
                types.append(Definition(name: name, kind: kind, fields: fields, tags: tags))
            }
            guard let root = types.firstIndex(where: { $0.name == "Message" && $0.kind == 2 }) else { throw Failure.invalid }
            definitions = types
            self.root = root
        }
        func read(_ type: Int, array: Bool = false, from r: inout Reader, depth: Int = 0) throws -> Any {
            r.budget -= 1
            guard depth < 100, r.budget > 0 else { throw Failure.tooLarge }
            if array {
                let count = try r.uint()
                if type == -2 { return try r.take(count) }
                guard count <= r.budget else { throw Failure.tooLarge }
                return try (0..<count).map { _ in try read(type, from: &r, depth: depth+1) }
            }
            switch type {
            case -1: return try r.byte() != 0
            case -2: return Int(try r.byte())
            case -3: return try r.int()
            case -4: return try r.uint()
            case -5: return try r.float()
            case -6: return try r.string()
            case -8, -7:
                // These fields are metadata. Consume Kiwi's 1–9 byte integer.
                for _ in 0..<8 { if try r.byte() < 128 { return 0 } }
                _ = try r.byte()
                return 0
            default: break
            }
            guard definitions.indices.contains(type) else { throw Failure.invalid }
            let def = definitions[type]
            if def.kind == 0 { return def.tags[try r.uint()]?.name ?? "" }
            var result: Object = [:]
            if def.kind == 1 {
                for field in def.fields {
                    result[field.name] = try read(field.type, array: field.array, from: &r, depth: depth+1)
                }
            } else {
                while true {
                    let tag = try r.uint()
                    if tag == 0 { break }
                    guard let f = def.tags[tag] else { throw Failure.invalid }
                    result[f.name] = try read(f.type, array: f.array, from: &r, depth: depth+1)
                }
            }
            return result
        }

        func write(_ value: Any, type: Int, array: Bool = false, to out: inout Data) throws {
            guard out.count <= FigmaKiwi.limit else { throw Failure.tooLarge }
            if array {
                if type == -2, let data = value as? Data {
                    put(data.count, in: &out)
                    out.append(data)
                } else {
                    guard let values = value as? [Any] else { throw Failure.invalid }
                    put(values.count, in: &out)
                    for item in values { try write(item, type: type, to: &out) }
                }
                return
            }
            switch type {
            case -1: out.append((value as? Bool) == true ? 1 : 0)
            case -2: out.append(UInt8(clamping: value as? Int ?? 0))
            case -3:
                let signed = value as? Int ?? 0
                put((signed << 1) ^ (signed >> 63), in: &out)
            case -4: put(value as? Int ?? 0, in: &out)
            case -5:
                let bits = Float((value as? NSNumber)?.doubleValue ?? 0).bitPattern
                let encoded = bits << 9 | bits >> 23
                if encoded & 255 == 0 { out.append(0) } else { putWord(encoded, in: &out) }
            case -6:
                guard let s = value as? String, !s.utf8.contains(0) else { throw Failure.invalid }
                out.append(contentsOf: s.utf8)
                out.append(0)
            default:
                guard definitions.indices.contains(type) else { throw Failure.invalid }
                let def = definitions[type]
                if def.kind == 0 {
                    guard let name = value as? String, let field = def.fields.first(where: { $0.name == name }) else { throw Failure.unsupported }
                    put(field.tag, in: &out)
                } else {
                    guard let obj = value as? Object else { throw Failure.invalid }
                    for field in def.fields {
                        guard let item = obj[field.name] else {
                            if def.kind == 1 { throw Failure.invalid }
                            continue
                        }
                        if def.kind == 2 { put(field.tag, in: &out) }
                        try write(item, type: field.type, array: field.array, to: &out)
                    }
                    if def.kind == 2 { out.append(0) }
                }
            }
        }
    }

    private static func put(_ n: Int, in out: inout Data) {
        var v = UInt32(truncatingIfNeeded: n)
        while v >= 128 {
            out.append(UInt8(truncatingIfNeeded: v) | 128)
            v >>= 7
        }
        out.append(UInt8(v))
    }
    private static func putWord(_ value: UInt32, in out: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) }
    }
    private static func inflate(_ data: Data, limit: Int) throws -> Data {
        guard !data.isEmpty else { throw Failure.invalid }
        return try data.withUnsafeBytes { src in
            if data.starts(with: [0x28, 0xb5, 0x2f, 0xfd]) {
                let reported = ZSTD_getFrameContentSize(src.baseAddress, src.count)
                guard reported <= UInt64(limit) || reported == UInt64.max else { throw Failure.tooLarge }
                let capacity = reported == UInt64.max ? limit : Int(reported)
                var buffer = Data(count: capacity)
                let size = buffer.withUnsafeMutableBytes { ZSTD_decompress($0.baseAddress, $0.count, src.baseAddress, src.count) }
                guard ZSTD_isError(size) == 0 else { throw Failure.invalid }
                buffer.count = size
                return buffer
            }
            var capacity = min(limit, max(4096, data.count * 4))
            while true {
                var buffer = Data(count: capacity)
                let size = buffer.withUnsafeMutableBytes {
                    compression_decode_buffer($0.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                              src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
                }
                guard size > 0 else { throw Failure.invalid }
                if size < capacity { buffer.count = size; return buffer }
                guard capacity < limit else { throw Failure.tooLarge }
                capacity = min(limit, capacity * 2)
            }
        }
    }
    private static func header(_ r: inout Reader) throws -> Schema {
        guard try r.take(8) == Data("fig-kiwi".utf8) else { throw Failure.invalid }
        _ = try r.word()
        let bytes = try r.take(Int(r.word()))
        return try Schema(inflate(bytes, limit: 2 * 1024 * 1024))
    }
    static func decode(_ data: Data) throws -> Object {
        guard data.count <= limit else { throw Failure.tooLarge }
        var r = Reader(data: data)
        let schema = try header(&r)
        var message = try Reader(data: inflate(r.take(Int(r.word())), limit: limit))
        guard let object = try schema.read(schema.root, from: &message) as? Object,
              message.offset == message.data.count else { throw Failure.invalid }
        return object
    }
    // Standard Figma schema header from @figit/fig-kiwi 0.2.0 (MIT).
    private static let encodingSchema: (Data, Schema)? = {
        guard let url = Bundle.main.url(forResource: "FigmaClipboard", withExtension: "header"),
              let bytes = try? Data(contentsOf: url) else { return nil }
        var r = Reader(data: bytes)
        return (try? header(&r)).map { (bytes, $0) }
    }()
    static func encode(_ object: Object) throws -> Data {
        guard var (archive, schema) = encodingSchema else { throw Failure.unsupported }
        var data = Data()
        try schema.write(object, type: schema.root, to: &data)
        guard data.count <= limit else { throw Failure.tooLarge }
        let compressed = try (data as NSData).compressed(using: .zlib) as Data
        putWord(UInt32(compressed.count), in: &archive)
        archive.append(compressed)
        return archive
    }
}
