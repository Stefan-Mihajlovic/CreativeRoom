import Foundation

// The design tree holds the original bytes. Its JSON structure can therefore
// be diffed, validated and sent without repeatedly expanding images to base64.
final class RoomMedia {
    struct Reference: Codable {
        let index: Int
        enum CodingKeys: String, CodingKey { case index = "$creativeRoomMedia" }
    }
    static let context = CodingUserInfoKey(rawValue: "studio.creativeroom.media")!
    private(set) var assets: [Data]
    private var indices: [Data: Int] = [:]

    init(_ assets: [Data] = []) { self.assets = assets }

    func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dataEncodingStrategy = .custom { data, target in
            let index: Int
            if let existing = self.indices[data] {
                index = existing
            } else {
                index = self.assets.count
                self.assets.append(data)
                self.indices[data] = index
            }
            try Reference(index: index).encode(to: target)
        }
        return encoder
    }

    func bytes(_ reference: Reference) throws -> Data {
        guard assets.indices.contains(reference.index) else { throw CocoaError(.fileReadCorruptFile) }
        return assets[reference.index]
    }

    func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.userInfo[Self.context] = self
        decoder.dataDecodingStrategy = .custom { source in
            if let reference = try? Reference(from: source) { return try self.bytes(reference) }
            let string = try source.singleValueContainer().decode(String.self)
            guard let data = Data(base64Encoded: string) else { throw CocoaError(.fileReadCorruptFile) }
            return data
        }
        return decoder
    }
}

// One ordered series of blocks immediately precedes the packet that uses it.
// A batch is private to its sender and discarded after delivery or disconnect.
struct RoomMediaBlock: Codable {
    static let chunkSize = 256 * 1024
    let index: Int
    let offset: Int
    let total: Int
    let data: Data
}

struct RoomMediaInbox {
    static let limit = 1024 << 20
    private(set) var count = 0
    private var assets: [Data] = []
    private var partial = Data()
    private var currentSize: Int?

    mutating func append(_ block: RoomMediaBlock) throws {
        guard block.index == assets.count, assets.count < 100_000,
              block.offset == partial.count, (0...Self.limit).contains(block.total),
              currentSize == nil || currentSize == block.total,
              block.total >= block.offset,
              block.data.count == min(block.total - block.offset, RoomMediaBlock.chunkSize),
              count <= Self.limit - block.data.count else { throw CocoaError(.fileReadCorruptFile) }
        currentSize = block.total
        partial.append(block.data)
        count += block.data.count
        if partial.count == block.total {
            assets.append(partial)
            partial = Data()
            currentSize = nil
        }
    }

    func finish() throws -> RoomMedia {
        guard currentSize == nil else { throw CocoaError(.fileReadCorruptFile) }
        return RoomMedia(assets)
    }
}

final class RoomMessageReader {
    private struct Envelope: Decodable {
        let kind: String
        let id: String?
        let packet: PacketTag?
        struct PacketTag: Decodable {
            let mediaBlock: Payload?
            struct Payload: Decodable { let _0: RoomMediaBlock }
        }
    }
    private var batches: [String: RoomMediaInbox] = [:]
    private var buffered = 0

    func message(_ data: Data) throws -> PeerIO {
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard let peer = envelope.id else { return try JSONDecoder().decode(PeerIO.self, from: data) }
        // Take ownership before appending to avoid a copy of the partial image.
        var batch = batches.removeValue(forKey: peer) ?? RoomMediaInbox()
        buffered -= batch.count
        if envelope.kind == "message", let block = envelope.packet?.mediaBlock?._0 {
            try batch.append(block)
            guard buffered <= RoomMediaInbox.limit - batch.count else { throw CocoaError(.fileReadTooLarge) }
            buffered += batch.count
            batches[peer] = batch
            return PeerIO(kind: "progress", id: peer)
        }
        let decoder = envelope.kind == "message" ? try batch.finish().decoder() : JSONDecoder()
        return try decoder.decode(PeerIO.self, from: data)
    }
}

enum RoomMessageWriter {
    static func write(_ message: PeerIO, streamMedia: Bool, line: (Data) throws -> Void) throws {
        let media = RoomMedia()
        let encoder = streamMedia ? media.encoder() : JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let metadata = try encoder.encode(message)
        guard metadata.count < 64 << 20,
              media.assets.reduce(0, { $0 + $1.count }) <= RoomMediaInbox.limit else { throw CocoaError(.fileReadTooLarge) }
        let plain = JSONEncoder()
        plain.outputFormatting = [.withoutEscapingSlashes]
        for (index, asset) in media.assets.enumerated() {
            var offset = 0
            repeat {
                let end = min(asset.count, offset + RoomMediaBlock.chunkSize)
                let block = RoomMediaBlock(index: index, offset: offset, total: asset.count,
                                           data: asset.subdata(in: (asset.startIndex + offset)..<(asset.startIndex + end)))
                try line(plain.encode(PeerIO(kind: "send", id: message.id, packet: .mediaBlock(block))))
                offset = end
            } while offset < asset.count
        }
        try line(metadata)
    }
}
