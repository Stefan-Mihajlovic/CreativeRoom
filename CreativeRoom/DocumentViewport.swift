import Foundation

/// Local workspace state. Panning and selecting never dirty the design or enter its undo history.
struct DocumentViewport: Codable, Equatable {
    var page: UUID
    var selection: Set<UUID>
    var center: CGPoint
    var zoom: Double
}

final class DocumentViewportStore {
    private let defaults: UserDefaults
    private var url: URL?
    private var pendingWrite = false
    private(set) var current: DocumentViewport?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private static func key(_ url: URL) -> String { "canvasView:" + url.standardizedFileURL.path }

    func attach(_ url: URL?) {
        guard let url, self.url != url else { return }
        flush()
        self.url = url
        if let current { write(current) }
        else if let data = defaults.data(forKey: Self.key(url)),
                let saved = try? JSONDecoder().decode(DocumentViewport.self, from: data),
                saved.center.x.isFinite, saved.center.y.isFinite, (0.005...12).contains(saved.zoom) {
            current = saved
        }
    }

    func record(_ view: DocumentViewport, continuous: Bool = false) {
        if current != view {
            current = view
            pendingWrite = true
        }
        if !continuous { flush() }
    }

    func flush() {
        guard pendingWrite, let current else { return }
        write(current)
        pendingWrite = false
    }

    private func write(_ view: DocumentViewport) {
        guard let url, let data = try? JSONEncoder().encode(view) else { return }
        defaults.set(data, forKey: Self.key(url))
    }

    static func moved(from: URL, to: URL) {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: key(from)) {
            defaults.set(data, forKey: key(to))
            defaults.removeObject(forKey: key(from))
        }
    }
}
