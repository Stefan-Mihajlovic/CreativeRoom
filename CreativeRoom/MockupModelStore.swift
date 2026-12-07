import Foundation
import CryptoKit

/// USDZ is an uncompressed archive. The app ships a lossless LZFSE envelope and
/// materializes the original bytes only when SceneKit needs that model.
enum MockupModelStore {
    private static let lock = NSLock()
    static func url(for key: String, bundle: Bundle = .main) throws -> URL {
        if let original = bundle.url(forResource: key, withExtension: "usdz", subdirectory: "MockupAssets") { return original }
        guard let packed = bundle.url(forResource: key, withExtension: "usdz.lzfse", subdirectory: "MockupAssets") else { throw MockupError.asset }
        return try unpack(packed)
    }
    static func unpack(_ packed: URL, cache: URL? = nil) throws -> URL {
        lock.lock(); defer { lock.unlock() }
        let encoded = try Data(contentsOf: packed, options: .mappedIfSafe)
        let digest = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
        let folder = try cache ?? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                          appropriateFor: nil, create: true)
            .appendingPathComponent("CreativeRoom/Models", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(digest + ".usdz")
        if !FileManager.default.fileExists(atPath: destination.path) {
            let decoded = try (encoded as NSData).decompressed(using: .lzfse) as Data
            try decoded.write(to: destination, options: .atomic)
        }
        return destination
    }
}
