import XCTest
@testable import CreativeRoom

@MainActor final class SharedRoomTests: XCTestCase {
    private func until(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(45)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        if !condition() { XCTFail(message); throw CocoaError(.coderInvalidValue) }
    }
    func testHostIdentityAndGuestBookmarkPersistIndependently() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = SharedRoomLibrary(directory: root)
        let id = UUID(), identity = try first.identity(for: id)
        XCTAssertEqual(try SharedRoomLibrary(directory: root).identity(for: id), identity)
        XCTAssertNotEqual(try first.identity(for: UUID()), identity)
        let invitation = RoomInvitation(route: #"{"id":"endpoint-one","addrs":[]}"#, secret: String(repeating: "a", count: 32))
        let host = StudioIdentity(name: "Host", username: "host", photo: nil)
        first.remember(invitation, title: "Deck", host: host, workspace: .slides, access: .comment)
        let project = root.appendingPathComponent("Client work")
        first.toggleFavorite("endpoint-one")
        first.move("endpoint-one", to: project)
        first.remember(invitation, title: "Renamed deck", host: host, workspace: .slides, access: .edit)
        let restored = SharedRoomLibrary(directory: root)
        XCTAssertEqual(restored.bookmarks.count, 1)
        XCTAssertEqual(restored.bookmarks.first?.title, "Renamed deck")
        XCTAssertEqual(restored.bookmarks.first?.access, .edit)
        let saved = try XCTUnwrap(restored.bookmarks.first)
        XCTAssertTrue(saved.isFavorite)
        XCTAssertEqual(saved.projectPath, project.path)
        XCTAssertTrue(saved.matches(.favorites))
        XCTAssertTrue(saved.matches(.slides))
        XCTAssertTrue(saved.matches(.project(project), query: "renamed"))
        XCTAssertFalse(saved.matches(.vector))
        XCTAssertFalse(saved.matches(.all))
        XCTAssertFalse(saved.matches(.templates))
        XCTAssertFalse(saved.matches(.project(root)))
        let renamed = root.appendingPathComponent("Renamed client")
        restored.movedProject(from: project, to: renamed)
        XCTAssertEqual(restored.bookmarks.first?.projectPath, renamed.path)
        restored.movedProject(from: renamed, to: nil)
        XCTAssertNil(restored.bookmarks.first?.projectPath)
        XCTAssertTrue(restored.bookmarks.first?.isFavorite == true)
        XCTAssertNil(restored.availability["endpoint-one"], "Online status must never be restored from disk")
        let mode = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("connections.json").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        restored.forget("endpoint-one")
        XCTAssertTrue(SharedRoomLibrary(directory: root).bookmarks.isEmpty)
        XCTAssertEqual(try SharedRoomLibrary(directory: root).identity(for: id), identity)
    }

    func testSavedInviteRejoinsReopenedHostAndChecksStatusWithoutJoining() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("Deck.crslide")
        let hostStore = root.appendingPathComponent("host"), guestStore = root.appendingPathComponent("guest")
        let host = RoomDocument(), guest = RoomDocument(), reopened = RoomDocument(), rejoining = RoomDocument()
        let docs = [host, guest, reopened, rejoining]
        defer {
            docs.forEach { $0.room.connections.stopChecking(); $0.room.stop() }
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removeObject(forKey: "designChatDocument:" + file.standardizedFileURL.resolvingSymlinksInPath().path)
        }
        host.loadTemplate(DesignWorkspace.slides.newDocument())
        try host.data(ofType: "studio.creativeroom.slides").write(to: file)
        host.fileURL = file
        host.room.connections = SharedRoomLibrary(directory: hostStore)
        guest.room.connections = SharedRoomLibrary(directory: guestStore)
        host.room.start()
        try await until("Host did not start") { host.room.invite != nil }
        let original = try XCTUnwrap(host.room.invite.flatMap(RoomInvitation.init))
        let comment = try XCTUnwrap(host.room.commentInvite.flatMap(RoomInvitation.init))
        guest.room.start(invitation: original)
        try await until("Guest did not join: \(guest.room.notice ?? "")") { guest.room.phase == .joined }
        let saved = try XCTUnwrap(guest.room.connections.bookmarks.first)
        XCTAssertEqual(saved.workspace, .slides)
        XCTAssertNotNil(saved.preview)
        XCTAssertEqual(saved.invitation.link, original.link)
        // Authenticated status checks must not create transient participants or download a document.
        guest.room.connections.check(saved)
        try await until("Online probe did not finish") { !guest.room.connections.isChecking(saved.id) && guest.room.connections.availability[saved.id] == .online }
        XCTAssertEqual(host.room.members.count, 2)
        host.room.stop()
        try await until("Guest did not disconnect") { guest.room.phase == .offline }
        XCTAssertEqual(guest.room.connections.bookmarks.count, 1)
        XCTAssertEqual(guest.room.connections.availability[saved.id], .offline)
        // New store and document objects simulate both applications restarting.
        let restored = SharedRoomLibrary(directory: guestStore)
        let bookmark = try XCTUnwrap(restored.bookmarks.first)
        restored.check(bookmark)
        try await until("Offline probe did not finish") { restored.availability[bookmark.id] == .offline }
        reopened.fileURL = file
        try reopened.read(from: Data(contentsOf: file), ofType: "studio.creativeroom.slides")
        reopened.room.connections = SharedRoomLibrary(directory: hostStore)
        var changed = reopened.design; changed.boards[0].name = "Latest from host"
        reopened.loadTemplate(changed)
        reopened.room.start()
        try await until("Reopened host did not start: \(reopened.room.notice ?? "")") { reopened.room.invite != nil }
        let current = try XCTUnwrap(reopened.room.invite.flatMap(RoomInvitation.init))
        XCTAssertEqual(current.endpointID, original.endpointID)
        XCTAssertEqual(current.secret, original.secret)
        XCTAssertEqual(reopened.room.commentInvite.flatMap(RoomInvitation.init)?.secret, comment.secret)
        restored.check(bookmark)
        try await until("Old invite did not detect restarted host") { restored.availability[bookmark.id] == .online }
        XCTAssertEqual(reopened.room.members.count, 1)
        rejoining.room.connections = restored
        rejoining.room.start(invitation: bookmark.invitation)
        try await until("Saved invite did not rejoin: \(rejoining.room.notice ?? "")") { rejoining.room.phase == .joined }
        XCTAssertEqual(rejoining.design.boards[0].name, "Latest from host")
        XCTAssertEqual(restored.bookmarks.count, 1)
        // An invalid capability cannot discover an online room.
        var invalid = bookmark
        invalid.invitation = RoomInvitation(route: current.route, secret: String(repeating: "0", count: 32))
        restored.check(invalid)
        try await until("Invalid capability reported online") { restored.availability[bookmark.id] == .offline }
        restored.stopChecking()
    }
}
