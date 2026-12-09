import XCTest
@testable import CreativeRoom

final class LiveRoomTests: XCTestCase {
    func testEditsAndSelectiveUndoPreserveIndependentChanges() throws {
        var base = Design()
        let a = Layer(kind:.rectangle,name:"Card",x:10,y:20,width:30,height:40)
        let b = Layer(kind:.rectangle,name:"Title",x:0,y:0,width:40,height:20)
        base.boards[0].layers = [a,b]
        var left = base, right = base
        left.boards[0].layers[0].name = "Portrait"
        left.boards[0].layers.reverse()
        right.boards[0].layers[0].x = 75
        let extra = Layer(kind:.rectangle,name:"New",x:0,y:0,width:20,height:20)
        right.boards[0].layers.append(extra)
        let old = try LiveValue.tree(base), l = try LiveValue.tree(left), r = try LiveValue.tree(right)
        let merged = try LiveEdits(old,l).applied(to:r)
        let layers = try merged.design().boards[0].layers
        XCTAssertEqual(layers.map(\.id),[b.id,a.id,extra.id])
        XCTAssertEqual(layers[1].x,75); XCTAssertEqual(layers[1].name,"Portrait")
        let undone = try LiveEdits(l,old).applied(to:merged,matching:l).design()
        XCTAssertEqual(undone,right)
        var deleted = base; deleted.boards[0].layers.removeFirst()
        XCTAssertEqual(try LiveEdits(old,l).applied(to:LiveValue.tree(deleted)).design(),deleted)
    }

    func testRichTypingSendsOnlyChangedLayerFieldsAndKeepsCharacterColors() throws {
        let layer = Layer(kind: .text, name: "Title", x: 0, y: 0, width: 80, height: 40, text: "A")
        var base = Design()
        base.boards[0].layers = [layer]
        var edited = base
        edited.boards[0].layers[0].readRichText(NSAttributedString(string: "AB", attributes: [.foregroundColor: NSColor.red]))
        let patch = try XCTUnwrap(LiveEdits.typing(base, edited))
        XCTAssertEqual(patch.changes.map { $0.path.last }, [.field("text"), .field("textRuns")])
        XCTAssertEqual(patch.applyingTyping(to: base), edited)
        XCTAssertEqual(try patch.applied(to: LiveValue.tree(base)).design(), edited)
    }

    func testConcurrentFirstCommentsMergeByID() throws {
        let initial = Design()
        func adding(_ body: String) -> Design {
            var next = initial
            var thread = CanvasThread(at:.zero,scene:initial.boards[0].scene)
            _ = thread.post(body)
            _ = next.boards[0].saveComment(thread)
            return next
        }
        let base = try LiveValue.tree(initial)
        let left = try LiveValue.tree(adding("First"))
        let right = try LiveValue.tree(adding("Second"))
        let merged = try LiveEdits(base,left).applied(to:right)
        XCTAssertEqual(try merged.design().boards[0].comments?.count,2)
        XCTAssertEqual(try LiveEdits(left,base).applied(to:merged,matching:left),right)
    }

    func testProfileIsLocalAndResetUsesMacDefaults() throws {
        let key = UUID().uuidString, prefs = try XCTUnwrap(UserDefaults(suiteName:key))
        defer { prefs.removePersistentDomain(forName:key) }
        let mac = StudioIdentity(name:"Local Mac",username:"mac",photo:nil)
        let profile = StudioProfile(defaults:prefs,system:mac)
        XCTAssertEqual(profile.identity,mac)
        let other = StudioIdentity(name:"Designer",username:"design",photo:nil)
        profile.save(other)
        XCTAssertEqual(StudioProfile(defaults:prefs,system:mac).identity,other)
        profile.save(mac)
        XCTAssertEqual(StudioProfile(defaults:prefs,system:mac).identity,mac)
        XCTAssertNil(RoomInvitation("https://example.com"))
    }

    @MainActor func testThreeEditorsShareEditsPresenceAndSessionLifetime() async throws {
        func until(_ message: @autoclosure () -> String, _ condition: () -> Bool) async throws {
            let limit = Date().addingTimeInterval(25)
            while !condition() && Date() < limit { try await Task.sleep(for:.milliseconds(25)) }
            if !condition() { XCTFail(message()); throw CocoaError(.coderInvalidValue) }
        }
        let host = RoomDocument(), a = RoomDocument(), b = RoomDocument(), reviewer = RoomDocument()
        let docs = [host,a,b,reviewer]
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: storage) }
        for doc in docs { doc.room.connections = SharedRoomLibrary(directory: storage.appendingPathComponent(doc.session.uuidString)) }
        let key = UUID().uuidString, prefs = try XCTUnwrap(UserDefaults(suiteName:key))
        defer { docs.forEach { $0.room.stop() }; prefs.removePersistentDomain(forName:key) }
        for (i,doc) in docs.enumerated() {
            doc.room.profile = StudioProfile(defaults:prefs,system:StudioIdentity(name:"Tester \(i)",username:"user\(i)",photo:nil))
        }
        var initial = Design()
        initial.boards[0].layers = [Layer(kind:.rectangle,name:"Card",x:0,y:0,width:100,height:50)]
        host.loadTemplate(initial); host.room.start()
        try await until("Host invitation not ready: \(host.room.phase), \(host.room.notice ?? "no error")") { host.room.invite != nil }
        let invite = try XCTUnwrap(host.room.invite.flatMap(RoomInvitation.init))
        let commentLink = try XCTUnwrap(host.room.commentInvite.flatMap(RoomInvitation.init))
        XCTAssertNotEqual(invite.secret, commentLink.secret)
        a.room.start(invitation:invite); b.room.start(invitation:invite); reviewer.room.start(invitation:commentLink)
        try await until("Guests did not synchronize: \(a.room.notice ?? "")") {
            docs.allSatisfy { $0.room.members.count == 4 && $0.design == initial }
        }
        XCTAssertEqual(Set(a.room.members.map(\.colorIndex)).count,4)
        XCTAssertTrue(reviewer.room.commentOnly)
        XCTAssertFalse(a.room.commentOnly)
        var forbidden = initial
        forbidden.boards[0].layers.removeAll()
        reviewer.replace(with:forbidden)
        XCTAssertEqual(reviewer.design, initial)
        // Exercise the host check independently of the local editor's guard.
        reviewer.room.local(initial,forbidden)
        try await until("Host did not reject a design change from a commenter") { reviewer.room.notice != nil }
        XCTAssertEqual(host.design,initial)
        var commented = initial
        var thread = CanvasThread(at:CGPoint(x:10,y:10),scene:initial.boards[0].scene)
        XCTAssertTrue(thread.post("Adjust the spacing here"))
        _ = commented.boards[0].saveComment(thread)
        reviewer.replace(with:commented)
        try await until("Review comment not shared") { docs.allSatisfy { $0.design == commented } }
        XCTAssertTrue(thread.post("Including on mobile"))
        _ = commented.boards[0].saveComment(thread)
        reviewer.replace(with:commented)
        try await until("Reply not shared") { docs.allSatisfy { $0.design == commented } }

        var editA = a.design, editB = b.design
        editA.boards[0].layers[0].name = "Guest A"
        editB.boards[0].layers[0].x = 123
        a.replace(with:editA); b.replace(with:editB)
        try await until("Concurrent edits did not converge") {
            docs.allSatisfy { $0.design.boards[0].layers[0].name == "Guest A" && $0.design.boards[0].layers[0].x == 123 }
        }
        // Drive real AppKit gestures. Other peers see the draft, but their saved document
        // remains unchanged until mouse-up. Cancel clears it without a compensating edit.
        let canvas = DrawingView(frame:CGRect(x:0,y:0,width:600,height:400))
        let window = NSWindow(contentRect:canvas.bounds,styleMask:[.borderless],backing:.buffered,defer:false)
        window.contentView = canvas
        canvas.liveRoom = a.room; canvas.board = a.design.boards[0]; canvas.scale = 1; canvas.needsFit = false
        canvas.commit = { board in var design = a.design; design.boards[0] = board; a.replace(with:design) }
        let card = canvas.board.layers[0], page = canvas.board.id
        canvas.selection = [card.id]
        try await until("Selection missing while pointer is stationary") { b.room.pointers[a.room.myID]?.selection == [card.id] }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with:type,location:canvas.convert(CGPoint(x:300+x,y:190+y),to:nil),
                modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:0))
        }
        func arrow(_ code: UInt16, repeats: Int) throws {
            let character = code == 124 ? "\u{F703}" : "\u{F702}"
            for index in 0..<repeats {
                canvas.updateDocumentBoard(a.design.boards[0])
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
                    isARepeat: index > 0, keyCode: code))
                canvas.keyDown(with: event)
            }
        }
        try arrow(124, repeats: 24)
        try await until("Arrow repeats did not converge") {
            docs.allSatisfy { abs($0.design.boards[0].layers[0].x - card.x - 24 * NudgePreferences.amount(large: false)) < 0.001 }
        }
        try arrow(123, repeats: 24)
        try await until("Reverse movement did not converge") { docs.allSatisfy { $0.design.boards[0].layers[0].x == card.x } }
        canvas.updateDocumentBoard(a.design.boards[0])
        let corner = CGPoint(x:card.x-10,y:card.y-10)
        let turned = corner.applying(Layer.turn(39, about:CGPoint(x:card.rect.midX,y:card.rect.midY)))
        canvas.mouseDown(with:try mouse(.leftMouseDown,corner.x,corner.y))
        canvas.mouseDragged(with:try mouse(.leftMouseDragged,turned.x,turned.y))
        try await until("Rotation not visible until mouse-up") {
            (host.room.preview(on:host.design.boards[0])?.layers[0].angle ?? 0) != 0 &&
            (b.room.preview(on:b.design.boards[0])?.layers[0].angle ?? 0) != 0
        }
        XCTAssertEqual(host.design.boards[0].layers[0].angle,0)
        canvas.cancelGesture()
        try await until("Cancelled gesture still visible") { b.room.preview(on:b.design.boards[0]) == nil }
        canvas.tool = .pencil
        canvas.mouseDown(with:try mouse(.leftMouseDown,-30,-30))
        canvas.mouseDragged(with:try mouse(.leftMouseDragged,-18,-24))
        try await until("Missing unfinished stroke") { b.room.preview(on:b.design.boards[0])?.layers.last?.kind == .pencil }
        canvas.mouseDragged(with:try mouse(.leftMouseDragged,-5,-12))
        canvas.mouseUp(with:try mouse(.leftMouseUp,-5,-12))
        try await until("Stroke not committed") { b.design.boards[0].layers.last?.kind == .pencil && b.room.preview(on:b.design.boards[0]) == nil }
        canvas.board = a.design.boards[0]; canvas.tool = .text
        canvas.mouseDown(with:try mouse(.leftMouseDown,-60,50)); canvas.mouseUp(with:try mouse(.leftMouseUp,-60,50))
        let field = try XCTUnwrap(canvas.inlineText)
        for (key, expected) in [("H","H"),("i","Hi")] {
            field.insertText(key,replacementRange:field.selectedRange())
            try await until("Typing not visible before blur") { b.design.boards[0].layers.last?.text == expected }
            XCTAssertTrue(field === canvas.inlineText)
        }
        window.makeFirstResponder(canvas)
        a.room.select([],page:page)
        try await until("Selection did not clear") { b.room.pointers[a.room.myID]?.selection?.isEmpty == true }
        let marker = CGPoint(x:204,y:304)
        a.room.point(marker,page:initial.boards[0].id)
        try await until("Cursor was not delivered") { b.room.pointers[a.room.myID]?.point == marker }
        a.room.profile.save(StudioIdentity(name:"New name",username:"new",photo:nil))
        try await until("Profile not updated across session") { b.room.members.contains { $0.profile.name == "New name" } }
        var pageChange = host.design
        pageChange.boards.append(Artboard(name:"Second page",background:"000000"))
        host.replace(with:pageChange)
        let camera = RoomCamera(page:initial.boards[0].id,center:marker,zoom:2.25)
        b.room.movedCamera(camera)
        try await until("Missing initial camera") { reviewer.room.pointers[b.room.myID]?.camera == camera }
        var seen: RoomCamera?
        let subscription = reviewer.room.followUpdates.sink { seen = $0 }
        defer { subscription.cancel() }
        let closeWorkspace = makeTestWorkspaceIfNeeded()
        defer { closeWorkspace?() }
        DocumentTabs.shared.present(reviewer)
        defer { reviewer.close() }
        try await until("Reviewer canvas did not open") { reviewer.viewport.current != nil }
        reviewer.room.follow(b.room.myID)
        XCTAssertEqual(seen,camera)
        let next = RoomCamera(page:pageChange.boards[1].id,center:.zero,zoom:0.4)
        b.room.movedCamera(next)
        try await until("Follow did not change page and zoom") { seen == next }
        try await until("Reviewer canvas did not match the followed page, center and zoom") {
            guard let view = reviewer.viewport.current else { return false }
            return view.page == next.page && view.center == next.center && view.zoom == next.zoom
        }
        reviewer.room.follow(nil)
        b.room.movedCamera(camera)
        try await until("Missing subsequent camera") { reviewer.room.pointers[b.room.myID]?.camera == camera }
        XCTAssertEqual(seen,next)
        reviewer.room.follow(b.room.myID)
        b.room.stop()
        try await until("Departed editor remained on roster") { host.room.members.count == 3 && a.room.members.count == 3 && reviewer.room.following == nil }
        host.room.stop()
        try await until("Session remained open after host left") { !a.room.running }
        try await until("Guest tab remained open after host ended the session") { !DocumentTabs.shared.items.contains { $0.document === reviewer } }
        XCTAssertEqual(a.design.boards[0].layers[0].x,123)
    }
}

extension LiveRoomTests {
    func testMultiLayerMovesMatchWirePatchesWithoutSendingEmbeddedImages() throws {
        var left = Layer(kind: .image, name: "Artwork", x: 0, y: 0, width: 400, height: 240)
        left.imageData = Data(repeating: 42, count: 2 << 20)
        var right = left
        right.id = UUID()
        var original = Design()
        original.boards[0].layers = [left, right]
        var moved = original
        moved.boards[0].layers[0].x += 1
        moved.boards[0].layers[1].y -= 10
        let patch = try XCTUnwrap(LiveEdits.movement(original, moved))
        XCTAssertLessThan(try JSONEncoder().encode(patch).count, 1024)
        XCTAssertEqual(patch.applyingIncremental(to: original), moved)
        var concurrent = original
        concurrent.boards[0].layers[0].name = "Collaborator's name"
        concurrent.boards[0].layers.removeLast()
        XCTAssertEqual(patch.applyingIncremental(to: concurrent), try patch.applied(to: LiveValue.tree(concurrent)).design())
        moved.boards[0].layers[0].fill = "123456"
        XCTAssertNil(LiveEdits.movement(original, moved))
    }
}
