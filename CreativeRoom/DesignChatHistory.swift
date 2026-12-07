import SwiftUI
import CryptoKit

/// Local identity follows a library move and the first save of an untitled document.
/// A separately opened copy gets its own history, even when its layers have identical IDs.
struct DesignChatDocumentIdentity {
    private(set) var id = UUID()
    private static func key(_ url: URL) -> String { "designChatDocument:" + url.standardizedFileURL.resolvingSymlinksInPath().path }

    mutating func attach(_ url: URL, defaults: UserDefaults = .standard) {
        let key = Self.key(url)
        if let stored = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) { id = stored }
        else { defaults.set(id.uuidString, forKey: key) }
    }

    static func moved(from: URL, to: URL, defaults: UserDefaults = .standard) {
        let old = key(from), new = key(to)
        guard old != new, let id = defaults.string(forKey: old) else { return }
        defaults.set(id, forKey: new)
        defaults.removeObject(forKey: old)
    }
}

/// Only provider-designated summaries, commentary and editor activity enter a transcript.
struct DesignWorkUpdate: Sendable {
    let id: String
    let text: String
    var isDelta = false
}
typealias DesignWorkHandler = @MainActor @Sendable (DesignWorkUpdate) -> Void

struct DesignChatWork: Codable {
    struct Entry: Identifiable, Codable {
        let id: String
        var text: String
    }

    var started = Date()
    var finished: Date?
    private(set) var entries: [Entry] = []

    mutating func record(_ update: DesignWorkUpdate) {
        guard !update.text.isEmpty else { return }
        if let index = entries.firstIndex(where: { $0.id == update.id }) {
            let previous = update.isDelta ? entries[index].text : ""
            let room = 6000 - previous.count
            if room > 0 { entries[index].text = previous + update.text.prefix(room) }
        } else if entries.count < 64 {
            entries.append(Entry(id: update.id, text: String(update.text.prefix(6000))))
        }
    }

    mutating func step(_ text: String) {
        record(.init(id: UUID().uuidString, text: text))
    }
}

struct DesignChatMessage: Identifiable, Codable {
    enum Role: String, Codable { case user, assistant, notice }
    var id = UUID()
    let role: Role
    let text: String
    var previews: [DesignChatAttachment.Preview] = []
    var work: DesignChatWork?
}

final class DesignChatState: ObservableObject {
    @Published private(set) var threads = [String: [DesignChatMessage]]()
    @Published private(set) var storageErrors = [String: String]()
    @Published var drafts = [String: String]()
    @Published var attachments = [String: [DesignChatAttachment]]()
    @Published var sending = false
    @Published var panelReady = false
    private let directory: URL

    private func recentFile(_ document: String) -> URL { file("recent/" + document) }

    private func recentKeys(_ document: String) -> [String] {
        guard let data = try? Data(contentsOf: recentFile(document)) else { return [] }
        return (try? PropertyListDecoder().decode([String].self, from: data)) ?? []
    }

    private func record(_ thread: String, removed: Bool = false) throws {
        guard let document = thread.components(separatedBy: "/").first else { return }
        var keys = recentKeys(document)
        keys.removeAll { $0 == thread }
        if !removed { keys.insert(thread, at: 0) }
        try PropertyListEncoder().encode(keys).write(to: recentFile(document), options: .atomic)
    }

    func lastSavedKey(for document: UUID) -> String? {
        recentKeys(document.uuidString).first { FileManager.default.fileExists(atPath: file($0).path) }
    }

    func latest(document: UUID, boards: [Artboard], provider: String, account: String) -> String? {
        let prefix = document.uuidString + "/", suffix = "/" + provider + "/" + account
        if let key = recentKeys(document.uuidString).first(where: {
            $0.hasPrefix(prefix) && $0.hasSuffix(suffix) && FileManager.default.fileExists(atPath: file($0).path)
        }) { return key }
        // Older archives have hashed filenames. Match them to this document's known scopes.
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let archived = Set(urls.map(\.lastPathComponent))
        guard !archived.isEmpty else { return nil }
        var newest: (key: String, date: Date)?
        func consider(_ scope: String) {
            let key = prefix + scope + suffix, url = file(key)
            guard archived.contains(url.lastPathComponent),
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return }
            if newest == nil || date > newest!.date { newest = (key, date) }
        }
        consider("file/document")
        for board in boards {
            for layer in board.layers { consider(board.id.uuidString + "/" + layer.id.uuidString) }
        }
        return newest?.key
    }

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "CreativeRoom/Design Chat")) {
        self.directory = directory
    }

    private func file(_ thread: String) -> URL {
        let key = SHA256.hash(data: Data(thread.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(key + ".plist")
    }

    func load(_ thread: String) {
        guard threads[thread] == nil else { return }
        do {
            threads[thread] = try PropertyListDecoder().decode([DesignChatMessage].self, from: Data(contentsOf: file(thread)))
            storageErrors[thread] = nil
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            threads[thread] = []
            storageErrors[thread] = nil
        } catch {
            storageErrors[thread] = "Couldn’t read this chat: " + error.localizedDescription
        }
    }

    func append(_ role: DesignChatMessage.Role, _ text: String, in thread: String, id: UUID = UUID(), previews: [DesignChatAttachment.Preview] = [], work: DesignChatWork? = nil) {
        load(thread)
        guard var messages = threads[thread] else { return } // Never overwrite an unreadable archive.
        messages.append(.init(id: id, role: role, text: text, previews: previews, work: work))
        threads[thread] = messages
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(messages).write(to: file(thread), options: .atomic)
            try record(thread)
            storageErrors[thread] = nil
        } catch {
            storageErrors[thread] = "Couldn’t save this chat: " + error.localizedDescription
        }
    }

    func clear(_ thread: String) {
        do { try FileManager.default.removeItem(at: file(thread)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { /* Nothing on disk. */ }
        catch { storageErrors[thread] = "Couldn’t clear this chat: " + error.localizedDescription; return }
        try? record(thread, removed: true)
        threads[thread] = []
        drafts[thread] = nil
        attachments[thread] = nil
        storageErrors[thread] = nil
    }
}
