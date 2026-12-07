import AppKit
import Combine
import CryptoKit

/// Local-only capabilities. Never embedded in a design, export or collaboration snapshot.
struct HostedRoomIdentity: Codable, Equatable {
    var identityKey: String
    var editSecret: String
    var commentSecret: String
    static func make() -> Self {
        Self(identityKey: Curve25519.Signing.PrivateKey().rawRepresentation.map { String(format: "%02x", $0) }.joined(),
             editSecret: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
             commentSecret: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
    }
}

struct SharedRoomBookmark: Codable, Identifiable {
    let id: String // Host's authenticated endpoint ID, stable across host restarts.
    var invitation: RoomInvitation
    var title: String
    var host: StudioIdentity
    var workspace: DesignWorkspace
    var access: RoomAccess
    var lastJoined: Date
    var favorite: Bool?
    var projectPath: String?
    var preview: Data?
    var isFavorite: Bool { favorite == true }
    func matches(_ location: LibraryLocation, query: String = "") -> Bool {
        guard location != .templates && location != .settings,
              location.workspace == nil || location.workspace == workspace,
              location != .favorites || isFavorite,
              location.folder == nil || location.folder?.standardizedFileURL.path == projectPath else { return false }
        return query.isEmpty || title.localizedCaseInsensitiveContains(query) || host.name.localizedCaseInsensitiveContains(query)
    }
}

@MainActor final class SharedRoomLibrary: ObservableObject {
    static let shared = SharedRoomLibrary()
    enum Availability: String { case checking = "Checking…", online = "Online", offline = "Offline" }
    private struct Archive: Codable {
        var hosts: [String: HostedRoomIdentity] = [:]
        var bookmarks: [SharedRoomBookmark] = []
    }
    @Published private(set) var bookmarks: [SharedRoomBookmark] = []
    @Published private(set) var availability: [String: Availability] = [:]
    @Published private(set) var error: String?
    private var archive = Archive()
    private let directory: URL
    private var loadError: Error?
    private var probes: [String: PeerProcess] = [:]
    private var timeouts: [String: Task<Void, Never>] = [:]
    private var tokens: [String: UUID] = [:]
    private var cursor = 0
    init(directory: URL = URL.applicationSupportDirectory.appending(path: "CreativeRoom/Shared Rooms")) {
        self.directory = directory
        do {
            let bytes = try Data(contentsOf: directory.appendingPathComponent("connections.json"))
            archive = try JSONDecoder().decode(Archive.self, from: bytes)
            bookmarks = archive.bookmarks
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile { }
        catch { loadError = error; self.error = "Saved connections could not be loaded: " + error.localizedDescription }
    }
    private func save(_ next: Archive) throws {
        if let loadError { throw loadError }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent("connections.json")
        try JSONEncoder().encode(next).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        archive = next; bookmarks = next.bookmarks; error = nil
    }
    func identity(for document: UUID) throws -> HostedRoomIdentity {
        if let loadError { throw loadError }
        if let existing = archive.hosts[document.uuidString] { return existing }
        var next = archive
        let identity = HostedRoomIdentity.make()
        next.hosts[document.uuidString] = identity
        try save(next)
        return identity
    }
    func remember(_ invitation: RoomInvitation, title: String, host: StudioIdentity, workspace: DesignWorkspace, access: RoomAccess, design: Design? = nil) {
        guard let id = invitation.endpointID else { return }
        var next = archive
        let previous = next.bookmarks.first { $0.id == id }
        next.bookmarks.removeAll { $0.id == id }
        next.bookmarks.insert(SharedRoomBookmark(id: id, invitation: invitation, title: String(title.prefix(100)),
                                                host: host, workspace: workspace, access: access, lastJoined: Date(),
                                                favorite: previous?.favorite, projectPath: previous?.projectPath,
                                                preview: design.flatMap(Self.thumbnail) ?? previous?.preview), at: 0)
        do { try save(next); setAvailability(.online, for: id) }
        catch { self.error = "This connection could not be saved: " + error.localizedDescription }
    }
    func updatePreview(_ id: String, design: Design) {
        guard let image = Self.thumbnail(design) else { return }
        changeBookmark(id) { $0.preview = image }
    }
    func toggleFavorite(_ id: String) {
        changeBookmark(id) { $0.favorite = !$0.isFavorite }
    }
    func move(_ id: String, to project: URL?) {
        changeBookmark(id) { $0.projectPath = project?.standardizedFileURL.path }
    }
    private func changeBookmark(_ id: String, edit: (inout SharedRoomBookmark) -> Void) {
        var next = archive
        guard let index = next.bookmarks.firstIndex(where: { $0.id == id }) else { return }
        edit(&next.bookmarks[index])
        do { try save(next) } catch { self.error = error.localizedDescription }
    }
    func movedProject(from: URL, to: URL?) {
        var next = archive
        for i in next.bookmarks.indices where next.bookmarks[i].projectPath == from.standardizedFileURL.path {
            next.bookmarks[i].projectPath = to?.standardizedFileURL.path
        }
        do { try save(next) } catch { self.error = error.localizedDescription }
    }
    private static func thumbnail(_ design: Design) -> Data? {
        guard let page = design.boards.first else { return nil }
        let ids: Set<UUID> = design.workspace == .slides ? Set(page.slides.first(where: \.visible).map { [$0.id] } ?? []) : []
        guard let area = try? page.exportArea(selection: ids), area.width > 0, area.height > 0,
              let data = try? BoardRenderer.png(area, scale: min(640 / area.width, 360 / area.height, 1)),
              let bitmap = NSBitmapImageRep(data: data) else { return nil }
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.75])
    }
    func connectionFailed(_ id: String, message: String) {
        setAvailability(.offline, for: id)
        error = message
    }
    func forget(_ id: String) {
        var next = archive; next.bookmarks.removeAll { $0.id == id }
        do { try save(next); cancelProbe(id); availability[id] = nil }
        catch { self.error = error.localizedDescription }
    }
    func setAvailability(_ status: Availability, for id: String) {
        cancelProbe(id)
        availability[id] = status
    }
    private func cancelProbe(_ id: String) {
        tokens[id] = nil
        timeouts.removeValue(forKey: id)?.cancel()
        probes.removeValue(forKey: id)?.stop()
    }
    func isChecking(_ id: String) -> Bool { probes[id] != nil }
    func stopChecking() { for id in Array(probes.keys) { cancelProbe(id) } }
    /// At most four lightweight transports at once. Poll only while Home is visible.
    func refresh() {
        guard !bookmarks.isEmpty else { return }
        for _ in 0..<bookmarks.count {
            guard probes.count < 4 else { break }
            cursor %= bookmarks.count
            let bookmark = bookmarks[cursor]; cursor += 1
            check(bookmark)
        }
    }
    func check(_ bookmark: SharedRoomBookmark) {
        guard probes[bookmark.id] == nil, probes.count < 4 else { return }
        let id = bookmark.id, token = UUID()
        tokens[id] = token
        if availability[id] == nil { availability[id] = .checking }
        let proc = PeerProcess { [weak self] event in
            guard let self, self.tokens[id] == token else { return }
            if event.kind == "status" { self.setAvailability(event.online == true ? .online : .offline, for: id) }
            else if event.kind == "error" || event.kind == "ended" { self.setAvailability(.offline, for: id) }
        }
        probes[id] = proc
        do { try proc.start(PeerIO(kind: "probe", route: bookmark.invitation.route, secret: bookmark.invitation.secret)) }
        catch { setAvailability(.offline, for: id); return }
        timeouts[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(19))
            guard !Task.isCancelled, let self, self.tokens[id] == token else { return }
            self.setAvailability(.offline, for: id)
        }
    }
}
