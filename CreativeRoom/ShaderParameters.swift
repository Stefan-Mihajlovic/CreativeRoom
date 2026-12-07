import Foundation

enum ShaderValue: Codable, Hashable {
    case number(Double), flag(Bool), text(String), object([String:ShaderValue]), array([ShaderValue])
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let value = try? c.decode(Bool.self) { self = .flag(value) }
        else if let value = try? c.decode(Double.self) { self = .number(value) }
        else if let value = try? c.decode(String.self) { self = .text(value) }
        else if let value = try? c.decode([ShaderValue].self) { self = .array(value) }
        else { self = .object(try c.decode([String:ShaderValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .number(let v): try c.encode(v)
        case .flag(let v): try c.encode(v)
        case .text(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        }
    }

    // Older documents carry an extra parameter dictionary. Keep it as inert data
    // on round-trip, independently of the native renderer and its controls.
    var isFinite: Bool {
        switch self {
        case .number(let number): return number.isFinite
        case .array(let values): return values.allSatisfy(\.isFinite)
        case .object(let fields): return fields.values.allSatisfy(\.isFinite)
        case .text, .flag: return true
        }
    }
}
