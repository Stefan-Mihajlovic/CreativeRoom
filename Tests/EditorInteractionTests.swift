import XCTest
import SwiftUI
@testable import CreativeRoom

/// XCTest may start the app without presenting its SwiftUI scene.
@MainActor func makeTestWorkspaceIfNeeded() -> (() -> Void)? {
    guard DocumentTabs.shared.workspaceWindow == nil else { return nil }
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1024, height: 720),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    let openLibrary = DocumentTabs.shared.openLibrary
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: ProjectsTab())
    DocumentTabs.shared.attachHome(window)
    window.makeKeyAndOrderFront(nil)
    return {
        window.contentView = nil
        window.close()
        DocumentTabs.shared.workspaceWindow = nil
        DocumentTabs.shared.openLibrary = openLibrary
    }
}

final class EditorInteractionTests: XCTestCase {
    func testLabelsChooseReadableEdgesAcrossRotationAndFlips() throws {
        for angle in [0.0, 7.73, 36.53, 48.17, 90, 135, 180, 225, 270, -36.53] {
            for flipped in [false, true] {
                var layer = Layer(kind: .frame, name: "Frame", x: 30, y: 60, width: 1200, height: 400)
                layer.setAngle(angle)
                layer.flippedX = flipped
                let item = try XCTUnwrap(Artboard(layers: [layer]).scene.byID[layer.id])
                let edges = CanvasLabelEdges(item)
                XCTAssertLessThanOrEqual(abs(edges.top.transform.b), sqrt(0.5) + 0.00001)
                XCTAssertGreaterThan(edges.top.transform.a, 0)
                XCTAssertLessThan(edges.top.point(edges.top.length/2, 0).y, edges.bottom.point(edges.bottom.length/2, 0).y)
                XCTAssertEqual(edges.top.length, edges.bottom.length, accuracy: 0.001)
                if angle == 36.53 { XCTAssertEqual(edges.top.length, 1200, accuracy: 0.001) }
                if angle == 48.17 { XCTAssertEqual(edges.top.length, 400, accuracy: 0.001) }
            }
        }
    }

    @MainActor func testRotatedFrameNameHitTracksItsDisplayedEdge() throws {
        for angle in [36.53, 48.17, 180.0] {
            let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 700, height: 500))
            let window = NSWindow(contentRect: canvas.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = canvas
            defer { window.orderOut(nil) }
            canvas.needsFit = false
            var layer = Layer(kind: .frame, name: "Rotated frame", x: -160, y: -60, width: 320, height: 120)
            layer.setAngle(angle)
            canvas.board.layers = [layer]
            let item = try XCTUnwrap(canvas.board.scene.byID[layer.id])
            let position = CanvasLabelEdges(item).top.point(12, -10)
            let viewPoint = CGPoint(x: 350+position.x, y: 240+position.y)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: canvas.convert(viewPoint, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 2, clickCount: 2, pressure: 0))
            canvas.mouseDown(with: event)
            XCTAssertEqual(canvas.nameField?.stringValue, layer.name)
        }
    }

    @MainActor func testCornerRotationAtTwoZoomLevelsSnapsAndCommitsOnce() throws {
        for zoom in [0.6, 1.75] {
            for (sx, sy) in [(-1.0,-1.0), (1,-1), (1,1), (-1,1)] {
                let canvas = DrawingView(frame: CGRect(x:0,y:0,width:600,height:400))
                let window = NSWindow(contentRect:canvas.bounds,styleMask:[.borderless],backing:.buffered,defer:false)
                window.contentView = canvas
                let box = Layer(kind:.rectangle,name:"Photo",x:-40,y:-20,width:80,height:40)
                canvas.board = Artboard(layers:[box]); canvas.selection = [box.id]; canvas.scale = zoom; canvas.needsFit = false
                var commits = [Artboard]()
                canvas.commit = { commits.append($0) }
                let initial = CGPoint(x:sx*(40*zoom+10), y:sy*(20*zoom+10))
                let end = initial.applying(Layer.turn(41, about:.zero))
                func event(_ type:NSEvent.EventType, _ p:CGPoint) throws -> NSEvent {
                    try XCTUnwrap(NSEvent.mouseEvent(with:type,location:canvas.convert(CGPoint(x:300+p.x,y:190+p.y),to:nil),
                        modifierFlags:[.shift],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:0))
                }
                canvas.mouseDown(with: try event(.leftMouseDown,initial))
                canvas.mouseDragged(with: try event(.leftMouseDragged,end))
                XCTAssertTrue(commits.isEmpty)
                canvas.mouseUp(with: try event(.leftMouseUp,end))
                XCTAssertEqual(commits.count,1)
                XCTAssertEqual(commits.first?.layers.first?.rotation,45)
                XCTAssertEqual(commits.first?.layers.first?.rect,box.rect)
            }
        }
    }

    func testRotatedFrameAppliesToRenderingPickingClipboardAndExport() throws {
        var frame = Layer(kind:.frame,name:"Frame",x:40,y:40,width:80,height:20)
        frame.setAngle(90); frame.frameFill = false
        let dot = Layer(kind:.rectangle,name:"Badge",x:0,y:0,width:20,height:20,fill:"FF0000",parentID:frame.id)
        let page = Artboard(width:160,height:120,transparent:true,layers:[frame,dot])
        let point = CGPoint(x:80,y:80)
        XCTAssertEqual(page.scene.hit(at:point,tolerance:0)?.id,dot.id)
        XCTAssertNil(page.scene.hit(at:CGPoint(x:49,y:49),tolerance:0))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data:BoardRenderer.png(page)))
        XCTAssertEqual(bitmap.colorAt(x:80,y:80)?.alphaComponent,1)
        XCTAssertEqual(bitmap.colorAt(x:49,y:49)?.alphaComponent,0)
        let export = try page.exportArea(selection:[frame.id])
        XCTAssertEqual(export.width,20,accuracy:0.001); XCTAssertEqual(export.height,80,accuracy:0.001)
        let svg = try XMLDocument(data:SVGExport.data(for:page))
        let transform = try XCTUnwrap(svg.nodes(forXPath:"//*[@transform]/@transform").first?.stringValue)
        XCTAssertTrue(transform.hasPrefix("rotate("))
        XCTAssertEqual(transform.dropFirst(7).dropLast().split(separator:" ").compactMap { Double($0) }, [-90,80,50])
        let paste = try FigmaClipboard.layers(from:FigmaKiwi.decode(XCTUnwrap(FigmaClipboard.archive(in:FigmaClipboard.html(for:page.layers)))))
        XCTAssertEqual(paste.first?.angle ?? 0,90,accuracy:0.001)
        XCTAssertEqual(paste.first?.width ?? 0,80,accuracy:0.001)
        XCTAssertEqual(Artboard(layers:paste).scene.hit(at:point,tolerance:0)?.layer.name,"Badge")
        var design = Design(); design.boards = [page]
        XCTAssertEqual(try Design.decode(design.encoded()).boards.first?.layers,page.layers)
    }

    func testRotateSeveralSelectionRootsAroundOneCenterWithoutRotatingChildrenTwice() throws {
        var a = Layer(kind:.frame,name:"A",x:10,y:0,width:10,height:10)
        a.setAngle(20)
        let b = Layer(kind:.image,name:"B",x:30,y:0,width:10,height:10)
        let child = Layer(kind:.text,name:"Child",x:2,y:1,width:8,height:5,parentID:a.id)
        var page = Artboard(layers:[a,child,b])
        let original = page.scene
        page.rotate([a.id,child.id,b.id],by:90,around:CGPoint(x:25,y:5),scene:original)
        XCTAssertEqual(page.layers[0].angle,110); XCTAssertEqual(page.layers[2].angle,90)
        XCTAssertEqual(page.layers[0].y,10,accuracy:0.001); XCTAssertEqual(page.layers[2].y,-10,accuracy:0.001)
        XCTAssertEqual(page.layers[1],child)
    }

    func testInspectorTransformsRenderAndRoundTripMirroredFrame() throws {
        var frame = Layer(kind: .frame, name: "Frame", x: 20, y: 20, width: 80, height: 40)
        frame.frameFill = false
        let badge = Layer(kind: .rectangle, name: "Badge", x: 0, y: 0, width: 10, height: 10, parentID: frame.id)
        let original = Artboard(width: 120, height: 100, transparent: true, layers: [frame, badge])
        for (action, point): (Artboard.TransformAction, CGPoint) in [
            (.flipHorizontal, CGPoint(x: 95, y: 25)), (.flipVertical, CGPoint(x: 25, y: 55)),
            (.rotateRight, CGPoint(x: 75, y: 5))
        ] {
            var page = original
            page.transformSelection([frame.id, badge.id], action)
            XCTAssertEqual(page.layers[1], badge)
            XCTAssertEqual(page.scene.hit(at: point, tolerance: 0)?.id, badge.id)
            let image = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(page)))
            XCTAssertEqual(image.colorAt(x: Int(point.x), y: Int(point.y))?.alphaComponent, 1)
            XCTAssertEqual(try JSONDecoder().decode(Artboard.self, from: JSONEncoder().encode(page)), page)
            let copied = try FigmaClipboard.layers(from: FigmaKiwi.decode(XCTUnwrap(FigmaClipboard.archive(in: FigmaClipboard.html(for: page.layers)))))
            XCTAssertEqual(Artboard(layers: copied).scene.hit(at: point, tolerance: 0)?.layer.name, "Badge")
            if action != .rotateRight {
                let svg = try XMLDocument(data: SVGExport.data(for: page))
                XCTAssertTrue(try XCTUnwrap(svg.nodes(forXPath: "//*[@transform]/@transform").first?.stringValue).hasPrefix("matrix("))
                page.transformSelection([frame.id], action)
                XCTAssertEqual(page, original)
            } else {
                XCTAssertEqual(page.layers[0].angle, -90)
            }
        }
    }

    func testMultiFlipUsesSharedCenterAndSurvivesReparenting() throws {
        let frame = Layer(kind: .frame, name: "Group", x: 10, y: 10, width: 40, height: 40)
        let child = Layer(kind: .rectangle, name: "Child", x: 3, y: 5, width: 10, height: 10, parentID: frame.id)
        let sibling = Layer(kind: .rectangle, name: "Right", x: 80, y: 12, width: 20, height: 20)
        var page = Artboard(layers: [frame, child, sibling])
        let original = page
        page.transformSelection([frame.id, child.id, sibling.id], .flipHorizontal)
        XCTAssertEqual(page.layers[0].x, 60); XCTAssertEqual(page.layers[2].x, 10)
        let dot = CGPoint(x: 92, y: 20)
        XCTAssertEqual(page.scene.hit(at: dot, tolerance: 0)?.id, child.id)
        var detached = page
        detached.reparent([child.id], to: nil)
        XCTAssertEqual(detached.scene.hit(at: dot, tolerance: 0)?.id, child.id)
        XCTAssertTrue(try XCTUnwrap(detached.layers.last(where: { $0.id == child.id })).hasTransform)
        page.transformSelection([frame.id, sibling.id], .flipHorizontal)
        XCTAssertEqual(page, original)
    }

    func testPasteToReplacePreservesPositionOrderConstraintsAndSource() throws {
        let parent = Layer(kind:.frame,name:"Deck",x:120,y:60,width:500,height:500)
        var one = Layer(kind:.frame,name:"Placeholder",x:20,y:30,width:40,height:40,parentID:parent.id)
        one.horizontalConstraint = .end
        let oldChild = Layer(kind:.text,name:"Old caption",x:2,y:2,width:20,height:10,parentID:one.id)
        let two = Layer(kind:.rectangle,name:"Placeholder 2",x:164,y:90,width:18,height:18,parentID:parent.id)
        let middle = Layer(kind:.image,name:"Keep",x:80,y:30,width:50,height:50,parentID:parent.id)
        let source = Layer(kind:.frame,name:"Logo",x:800,y:900,width:100,height:65)
        let caption = Layer(kind:.text,name:"Caption",x:7,y:11,width:35,height:10,parentID:source.id)
        var page = Artboard(layers:[parent,one,oldChild,middle,two,source,caption])
        let initial = page
        XCTAssertTrue(page.replaceSelection([one.id],with:[],importing:false).isEmpty)
        XCTAssertEqual(page,initial)
        let ids = page.replaceSelection([one.id,two.id,oldChild.id],with:[source,caption],importing:false)
        XCTAssertEqual(ids.count,2)
        let siblings = page.layers.filter { $0.parentID == parent.id }
        XCTAssertEqual(siblings.map(\.name),["Logo","Keep","Logo"])
        XCTAssertEqual(siblings.map(\.rect.origin),[one.rect.origin,middle.rect.origin,two.rect.origin])
        XCTAssertEqual(siblings.first?.horizontalConstraint,.end)
        XCTAssertEqual(siblings.last?.rect.size,source.rect.size)
        XCTAssertFalse(page.layers.contains { $0.id == oldChild.id })
        XCTAssertEqual(page.layers.filter { $0.name == "Caption" && ids.contains($0.parentID ?? UUID()) }.count,2)
        XCTAssertTrue(page.layers.contains(source))
    }


    @MainActor func testLineHeightHandleConvertsAutoToRelativeSpacing() throws {
        var text = Layer(kind: .text, name: "Paragraph", x: 0, y: 0, width: 240, height: 100)
        text.text = "First line\nSecond line"
        text.fontSize = 32
        let host = NSHostingView(rootView: TypefaceInspector(layer: text) { change in change(&text) })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 750),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func handles(in view: NSView) -> [NumericDrag.Handle] {
            view.subviews.compactMap { $0 as? NumericDrag.Handle } + view.subviews.flatMap { handles(in: $0) }
        }
        let scrub = try XCTUnwrap(handles(in: host).first { $0.step == 0.1 })
        let natural = NSLayoutManager().defaultLineHeight(for: text.font) / text.fontSize * 100
        XCTAssertEqual(scrub.value, natural, accuracy: 0.001)
        scrub.beginDrag(at: .zero)
        XCTAssertEqual(text.lineHeightLabel, "Auto")
        scrub.track(at: CGPoint(x: 2, y: 0), modifiers: .option, screens: []) { _ in false }
        let percent = try XCTUnwrap(text.typography.lineHeightPercent)
        XCTAssertEqual(percent, (natural * 10).rounded() / 10 + 0.2, accuracy: 0.001)
        XCTAssertTrue(text.lineHeightLabel.hasSuffix("%"))
        let stored = try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(text))
        text.fontSize = 64
        XCTAssertEqual(text.resolvedLineHeight, stored.resolvedLineHeight * 2, accuracy: 0.001)
        let paragraph = try XCTUnwrap(text.attributedText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(paragraph.minimumLineHeight, text.resolvedLineHeight, accuracy: 0.001)

        text.setLineHeight(from: "125,2%")
        XCTAssertEqual(text.typography.lineHeightPercent, 125.2)
        text.setLineHeight(from: "24")
        XCTAssertNil(text.typography.lineHeightPercent)
        XCTAssertEqual(text.resolvedLineHeight, 24)
        text.setLineHeight(from: "Auto")
        XCTAssertEqual(text.resolvedLineHeight, 0)
        XCTAssertEqual(text.lineHeightLabel, "Auto")
    }

    @MainActor func testNumericDraggingAccumulatesWholeUnitsAndReversesAtLimit() throws {
        let handle = NumericDrag.Handle()
        handle.value = 97.25
        handle.range = 0...100
        var applied: [Double] = []
        handle.apply = { applied.append($0) }
        handle.beginDrag(at: .zero)
        func move(_ x: CGFloat, _ modifiers: NSEvent.ModifierFlags = []) {
            handle.track(at: CGPoint(x: x, y: 20), modifiers: modifiers, screens: []) { _ in false }
        }
        move(10, .option)
        move(60)
        move(58)
        move(56, .shift)
        XCTAssertEqual(applied, [98, 100, 99, 89])
    }

    @MainActor func testScrubValueContinuesAcrossRepeatedWarpsAndReversals() {
        let handle = NumericDrag.Handle()
        handle.value = 300
        let displays = [CGRect(x: 0, y: 0, width: 100, height: 80)]
        var applied: [Double] = []
        var destinations: [CGFloat] = []
        handle.apply = { applied.append($0) }
        handle.beginDrag(at: CGPoint(x: 95, y: 20))
        func move(_ x: CGFloat) {
            handle.track(at: CGPoint(x: x, y: 20), modifiers: [], screens: displays) { destination in
                destinations.append(destination.x)
                return true
            }
        }
        move(99)  // 4 points to the right, then the system moves the cursor to 2.
        move(2)   // A queued drag notification with no further physical movement.
        move(6)
        move(99)  // Second rightward wrap.
        move(3)
        move(1)   // Reverse and wrap left to 98.
        move(96)
        XCTAssertEqual(destinations, [2, 2, 98])
        XCTAssertEqual(applied, [302, 304, 351, 350, 349])
    }

    @MainActor func testScrubWrapsOnlyAtOuterDisplayEdges() {
        let displays = [CGRect(x: -800, y: 0, width: 800, height: 600), CGRect(x: 0, y: 0, width: 1000, height: 800)]
        func wrapped(_ x: CGFloat, _ y: CGFloat, _ delta: Double) -> CGFloat? {
            NumericDrag.wrapTarget(at: CGPoint(x: x, y: y), delta: delta, screens: displays)?.x
        }
        XCTAssertNil(wrapped(-1, 200, 5))
        XCTAssertEqual(wrapped(999, 200, 5), -798)
        XCTAssertEqual(wrapped(-800, 200, -5), 998)
        XCTAssertNil(wrapped(999, 200, -5))
        XCTAssertEqual(wrapped(999, 680, 5), 2)
    }

    @MainActor func testQuickCommandsFindLayerAcrossPagesAndApplyGradient() async throws {
        let tabs = DocumentTabs.shared
        let closeWorkspace = makeTestWorkspaceIfNeeded()
        defer { closeWorkspace?() }
        let window = try XCTUnwrap(tabs.workspaceWindow)
        let doc = RoomDocument()
        var design = Design()
        let first = Layer(kind:.rectangle,name:"Palette target A",x:0,y:0,width:40,height:40)
        let second = Layer(kind:.rectangle,name:"Palette target B",x:100,y:100,width:80,height:80)
        design.boards[0].layers = [first]
        design.boards.append(Artboard(name:"Details",layers:[second]))
        doc.loadTemplate(design)
        tabs.present(doc)
        defer { doc.close() }
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        func pause() async throws { try await Task.sleep(for:.milliseconds(250)) }
        func key(_ text: String, _ code: UInt16, in w: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,timestamp:0,
                windowNumber:w.windowNumber,context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code))
        }
        func search(_ term: String, next: Bool = false) async throws {
            XCTAssertTrue(tabs.handleQuickCommands(try key("k",40,in:window,modifiers:.command)))
            try await pause()
            let sheet = try XCTUnwrap(window.attachedSheet)
            let input = try XCTUnwrap(sheet.firstResponder as? NSTextView)
            input.insertText(term,replacementRange:NSRange(location:NSNotFound,length:0))
            try await pause()
            if next { input.keyDown(with:try key("\u{F701}",125,in:sheet)); try await pause() }
            input.keyDown(with:try key("\r",36,in:sheet))
            try await pause()
            XCTAssertNil(window.attachedSheet)
        }
        try await pause()
        try await search("Palette target",next:true)
        func canvas(_ v: NSView) -> DrawingView? {
            (v as? DrawingView) ?? v.subviews.lazy.compactMap(canvas).first
        }
        let view = try XCTUnwrap(tabs.current.flatMap { canvas($0.host) })
        for _ in 0..<40 where view.selection != [second.id] {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(40))
        }
        XCTAssertEqual(view.board.id,design.boards[1].id)
        XCTAssertEqual(view.selection,[second.id])
        try await search("radial")
        XCTAssertEqual(doc.design.boards[1].layers[0].fillStack.last?.kind,.radial)
    }

    @MainActor func testSwitchingDocumentTabsRestoresCanvasPasteResponder() async throws {
        let tabs = DocumentTabs.shared
        let closeWorkspace = makeTestWorkspaceIfNeeded()
        defer { closeWorkspace?() }
        let window = try XCTUnwrap(tabs.workspaceWindow)
        window.makeKeyAndOrderFront(nil)
        let a = RoomDocument(), b = RoomDocument()
        defer { b.close(); a.close() }
        tabs.present(a); tabs.present(b)
        try await Task.sleep(for:.milliseconds(100))
        let number = window.windowNumber
        let editorB = try XCTUnwrap(tabs.current?.host)
        XCTAssertTrue(editorB.window === window)
        tabs.select(a.session)
        try await Task.sleep(for:.milliseconds(100))
        let editorA = try XCTUnwrap(tabs.current?.host)
        XCTAssertTrue(editorA.window === window)
        XCTAssertTrue(editorB.isHidden)
        XCTAssertEqual((window.firstResponder as? DrawingView)?.documentSession,a.session)
        XCTAssertEqual(editorA.window?.windowNumber,number)
        let count = tabs.items.count
        tabs.showSettings()
        tabs.showSettings()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(tabs.homeActive)
        XCTAssertEqual(tabs.libraryLocation, .settings)
        XCTAssertEqual(tabs.items.count, count)
        XCTAssertTrue(editorA.isHidden)
        tabs.libraryLocation = .all
        tabs.select(a.session)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual((window.firstResponder as? DrawingView)?.documentSession, a.session)
        tabs.showHome()
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertTrue(editorA.isHidden)
        XCTAssertFalse(window.firstResponder is DrawingView)
        tabs.select(b.session)
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertTrue(editorB.window === window)
        XCTAssertEqual((window.firstResponder as? DrawingView)?.documentSession,b.session)
    }

    @MainActor func testOpenDocumentsKeepIndependentUndoAndSaveToSelectedFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let a = dir.appendingPathComponent("A.creativeroom"), b = dir.appendingPathComponent("B.creativeroom")
        let original = Design()
        try original.encoded().write(to:a); try original.encoded().write(to:b)
        let tabs = DocumentTabs.shared
        try await tabs.open(a)
        let first = try XCTUnwrap(tabs.current?.document)
        defer { first.close() }
        try await tabs.open(b)
        let second = try XCTUnwrap(tabs.current?.document)
        defer { second.close() }
        var changed = second.design
        changed.boards[0].name = "Only B"
        let undo = try XCTUnwrap(second.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        second.replace(with:changed)
        undo.endUndoGrouping()
        // AppKit completes its autosave-safety check before recording the change.
        for _ in 0..<50 where !second.isDocumentEdited { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertTrue(second.isDocumentEdited)
        XCTAssertFalse(first.isDocumentEdited)
        undo.undo()
        XCTAssertEqual(second.design.boards[0].name,original.boards[0].name)
        undo.redo()
        try await second.save(to:b,ofType:"studio.creativeroom.document",for:.saveOperation)
        XCTAssertEqual(try Design.decode(Data(contentsOf:b)).boards[0].name,"Only B")
        XCTAssertEqual(try Design.decode(Data(contentsOf:a)).boards[0].name,original.boards[0].name)
    }

    @MainActor func testLayerClickSelectsBeforeSecondClickAndDoubleClickRenames() async throws {
        let layer = Layer(kind:.rectangle,name:"Latency sample",x:0,y:0,width:90,height:60)
        var design = Design()
        design.boards[0].layers = [layer]
        let host = NSHostingView(rootView:Editor(document:.constant(design),title:"Layer clicks"))
        let window = NSWindow(contentRect:CGRect(x:80,y:80,width:1100,height:720),styleMask:[.titled],backing:.buffered,defer:false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for:.milliseconds(180))
        func findView<T: NSView>(_ type:T.Type, in view:NSView) -> T? {
            (view as? T) ?? view.subviews.lazy.compactMap { findView(type,in:$0) }.first
        }
        let handle = try XCTUnwrap(findView(LayerRowPointer.Handle.self,in:host))
        let point = handle.convert(CGPoint(x:handle.bounds.midX,y:handle.bounds.midY),to:nil)
        func send(_ type: NSEvent.EventType, count: Int) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                eventNumber:count,clickCount:count,pressure:0))
            window.sendEvent(event)
        }
        let canvas = try XCTUnwrap(findView(DrawingView.self,in:host))
        try send(.leftMouseDown,count:1)
        try await Task.sleep(for:.milliseconds(40))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.selection,[layer.id], "Selection should update while the first mouse press is still held")
        try send(.leftMouseUp,count:1)
        try send(.leftMouseDown,count:2)
        try send(.leftMouseUp,count:2)
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertEqual(findView(NameField.self,in:host)?.stringValue,layer.name)
    }

    @MainActor func testCanvasClickRevealsOffscreenLayerOnRepeatedSelection() async throws {
        var design = Design()
        design.boards[0].layers = (0..<70).map { i in
            Layer(kind: .rectangle, name: "Tile " + String(i), x: Double(i * 100), y: 0, width: 70, height: 60)
        }
        let target = design.boards[0].layers[0]
        let host = NSHostingView(rootView: Editor(document: .constant(design), title: "Reveal"))
        let window = NSWindow(contentRect: CGRect(x: 60, y: 60, width: 1100, height: 680),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            (view as? T) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
        }
        let canvas = try XCTUnwrap(find(DrawingView.self, in: host))
        let table = try XCTUnwrap(find(NSTableView.self, in: host))
        // The table displays frontmost layers first.
        let row = design.boards[0].layers.count - 1
        canvas.applyFollowCamera(RoomCamera(page: design.boards[0].id, center: CGPoint(x: 35, y: 20), zoom: 1))
        let point = canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil)
        for _ in 0..<2 {
            table.scrollRowToVisible(0)
            XCTAssertFalse(table.visibleRect.intersects(table.rect(ofRow: row)))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(canvas.selection, [target.id])
            XCTAssertTrue(table.visibleRect.intersects(table.rect(ofRow: row)))
        }
    }

    @MainActor func testLayerDropInScrolledListUsesVisibleRow() async throws {
        var design = Design()
        design.boards[0].layers = (0..<70).map { index in
            Layer(kind: .frame, name: "Frame \(index)", x: Double(index)*90, y: 0, width: 80, height: 60)
        }
        let host = NSHostingView(rootView: Editor(document: Binding(get: { design }, set: { design = $0 }), title: "Reorder"))
        let window = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 1100, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        func handles(in view: NSView) -> [LayerRowPointer.Handle] {
            if let handle = view as? LayerRowPointer.Handle { return [handle] }
            return view.subviews.flatMap { handles(in: $0) }
        }
        try await Task.sleep(for: .milliseconds(160))
        let scroll = try XCTUnwrap(handles(in: host).first?.enclosingScrollView)
        let clip = scroll.contentView
        clip.scroll(to: CGPoint(x: 0, y: 690))
        scroll.reflectScrolledClipView(clip)
        try await Task.sleep(for: .milliseconds(120))
        let ordered = handles(in: host).compactMap { handle -> (LayerRowPointer.Handle, CGPoint)? in
            let point = handle.convert(CGPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
            return clip.bounds.insetBy(dx: 0, dy: 18).contains(clip.convert(point, from: nil)) ? (handle, point) : nil
        }.sorted { $0.1.y > $1.1.y }
        XCTAssertGreaterThan(ordered.count, 7)
        guard ordered.count > 7 else { return }
        let (source, start) = ordered[1]
        let end = ordered[7].1
        func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 0))
            switch type {
            case .leftMouseDown: source.mouseDown(with: event)
            case .leftMouseDragged: source.mouseDragged(with: event)
            default: source.mouseUp(with: event)
            }
        }
        let initialOrder = design.boards[0].layers.map(\.id)
        try send(.leftMouseDown, start)
        try send(.leftMouseDragged, end)
        try send(.leftMouseUp, end)
        let moved = try XCTUnwrap(design.boards[0].layers.first { $0.parentID != nil })
        let originalIndex = try XCTUnwrap(initialOrder.firstIndex(of: moved.id))
        XCTAssertGreaterThanOrEqual(originalIndex, 6)
        if originalIndex >= 6 { XCTAssertEqual(moved.parentID, initialOrder[originalIndex - 6]) }
    }

    @MainActor func testSidebarDividersReceiveDragsAcrossTheirFullHeight() async throws {
        let editor = NSHostingView(rootView: Editor(document: .constant(Design()), title: "Test"))
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 1200, height: 720), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = editor
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(120))
        window.contentView?.layoutSubtreeIfNeeded()
        func handles(_ view: NSView) -> [PanelDivider.Handle] {
            view.subviews.flatMap { child in (child as? PanelDivider.Handle).map { [$0] } ?? handles(child) }
        }
        func titleHandle(_ v: NSView) -> WindowHeaderDrag.Handle? {
            if let h = v as? WindowHeaderDrag.Handle { return h }
            return v.subviews.lazy.compactMap(titleHandle).first
        }
        let header = try XCTUnwrap(titleHandle(editor))
        XCTAssertGreaterThan(header.bounds.width,200)
        XCTAssertEqual(header.bounds.height,WorkspaceChrome.height,accuracy:0.5)
        if let close = window.standardWindowButton(.closeButton) {
            let button = close.convert(close.bounds,to:nil)
            let top = window.frame.height-button.maxY
            XCTAssertEqual(button.minX,top,accuracy:1,"Equal outer insets")
            XCTAssertEqual(button.midY,window.frame.height-WorkspaceChrome.height/2,accuracy:1)
        }
        let point = header.convert(CGPoint(x:header.bounds.midX,y:header.bounds.midY),to:nil)
        XCTAssertTrue(header.owns(point))
        XCTAssertFalse(header.owns(CGPoint(x:point.x,y:point.y-100)), "Header bounds \(header.bounds), visible \(header.visibleRect), point \(point)")
        let double = try XCTUnwrap(NSEvent.mouseEvent(with:.leftMouseDown,location:point,modifierFlags:[],timestamp:0,
            windowNumber:window.windowNumber,context:nil,eventNumber:2,clickCount:2,pressure:0))
        let original = window.frame
        NSApp.sendEvent(double)
        try await Task.sleep(for:.milliseconds(300))
        XCTAssertNotEqual(window.frame.size, original.size, "Double-clicking the header must zoom or restore its own window")
        let borders = handles(editor)
        XCTAssertEqual(borders.count, 2)
        for border in borders {
            XCTAssertGreaterThan(border.bounds.height, 500)
            let p = border.convert(CGPoint(x: border.bounds.midX, y: 150), to: editor)
            XCTAssertTrue(editor.hitTest(p) === border, "Dragging the visible border should reach its native handle")
            func event(_ type: NSEvent.EventType, dx: Double) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: p.x + dx, y: p.y), modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
            }
            var widths = [CGFloat]()
            border.resize = { widths.append($0) }
            border.mouseDown(with: try event(.leftMouseDown, dx: 0))
            border.mouseDragged(with: try event(.leftMouseDragged, dx: 40))
            XCTAssertEqual(widths, [border.width + 40 * border.direction])
        }
    }

    @MainActor func testCanvasTitleDoubleClickKeepsFieldEditorUntilReturn() async throws {
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 600, height: 500))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        canvas.needsFit = false
        let layer = Layer(kind: .frame, name: "Before", x: 0, y: 0, width: 100, height: 100)
        canvas.board.layers = [layer]
        var result: String?
        canvas.renameLayer = { _, name in result = name }
        let p = canvas.convert(CGPoint(x: canvas.bounds.midX+10, y: canvas.bounds.midY-20), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 2, pressure: 0))
            if type == .leftMouseDown { canvas.mouseDown(with: e) } else { canvas.mouseUp(with: e) }
        }
        await Task.yield()
        try await Task.sleep(for: .milliseconds(100))
        let field = try XCTUnwrap(canvas.nameField)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertEqual(editor.selectedRange().length, 6)
        editor.insertText("After", replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        XCTAssertEqual(result, "After")
        XCTAssertNil(canvas.nameField)
    }

    @MainActor func testFrameAndSectionClickPlacementAndDragAtLowZoom() throws {
        for tool: Tool in [.frame, .section] {
            for travel in [CGPoint.zero, CGPoint(x: 1, y: 2), CGPoint(x: 18, y: 36)] {
                let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 600, height: 500))
                let window = NSWindow(contentRect: canvas.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = canvas
                canvas.tool = tool
                canvas.scale = 0.36
                canvas.needsFit = false
                func mouse(_ type: NSEvent.EventType, offset: CGPoint = .zero) throws -> NSEvent {
                    try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: 200 + offset.x, y: 200 + offset.y),
                        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 1, pressure: 0))
                }
                canvas.mouseDown(with: try mouse(.leftMouseDown))
                if travel != .zero { canvas.mouseDragged(with: try mouse(.leftMouseDragged, offset: travel)) }
                canvas.mouseUp(with: try mouse(.leftMouseUp, offset: travel))
                let layer = try XCTUnwrap(canvas.board.layers.last)
                XCTAssertEqual(layer.kind, .frame)
                XCTAssertEqual(layer.isSection == true, tool == .section)
                XCTAssertEqual(layer.width, travel.x == 18 ? 50 : 400, accuracy: 0.001)
                XCTAssertEqual(layer.height, travel.x == 18 ? 100 : 400, accuracy: 0.001)
            }
        }
    }

    @MainActor func testClickWithTrackpadJitterStartsAutoWidthTextAndTypingGrowsAcrossLines() throws {
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 600, height: 500))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        canvas.tool = .text
        canvas.scale = 1.77
        canvas.needsFit = false
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 200), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
        }
        canvas.mouseDown(with: try mouse(.leftMouseDown, 200))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, 201))
        canvas.mouseUp(with: try mouse(.leftMouseUp, 201))
        let field = try XCTUnwrap(canvas.inlineText)
        XCTAssertEqual(canvas.board.layers.last?.autoWidth, true)
        canvas.needsDisplay = false
        XCTAssertTrue(field.string.isEmpty)
        field.insertText("First line\nSecond line", replacementRange: field.selectedRange())
        let layer = try XCTUnwrap(canvas.board.layers.last)
        XCTAssertTrue(canvas.needsDisplay, "Typing must invalidate the selection outline behind the editor")
        XCTAssertEqual(layer.text, "First line\nSecond line")
        XCTAssertGreaterThan(layer.width, layer.fontSize * 2)
        XCTAssertGreaterThan(layer.height, layer.fontSize * 1.8)
        XCTAssertGreaterThanOrEqual(field.convert(field.bounds, to: canvas).height, layer.height * canvas.scale - 0.001)
        XCTAssertEqual(field.convert(field.bounds, to: canvas).width, layer.width * canvas.scale, accuracy: 0.001)
        window.makeFirstResponder(canvas)
    }

    @MainActor func testDoubleClickSelectsLayerAndPartialWordStyleSurvivesInspectorFocus() throws {
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        let layer = Layer(kind: .text, name: "Title", x: 0, y: 0, width: 240, height: 50, fill: "000000", text: "👋 Creative Room")
        canvas.board.layers = [layer]
        var selected: CanvasTextSelection?
        canvas.textSelectionChanged = { selected = $0 }
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 310, y: 210), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 2, pressure: 0))
        canvas.startEditing(layer.id, click: event)
        let editor = try XCTUnwrap(canvas.inlineText)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: layer.text.utf16.count))
        let range = (layer.text as NSString).range(of: "ative")
        editor.setSelectedRange(range)
        window.makeFirstResponder(canvas)
        let span = try XCTUnwrap(selected)
        XCTAssertEqual(span.range, range)
        var edited = layer
        edited.formatCharacters(span) { $0.fontSize = 33; $0.setFills([LayerPaint("FF0000")]) }
        let saved = try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(edited))
        XCTAssertEqual(saved.characterStyle(at: range.location).fill, "FF0000")
        XCTAssertEqual(saved.characterStyle(at: range.location + 2).fontSize, 33)
        XCTAssertEqual(saved.characterStyle(at: range.location - 1).fill, "000000")
        XCTAssertEqual(saved.characterStyle(at: NSMaxRange(range)).fontSize, layer.fontSize)
        var enlarged = saved
        enlarged.fontSize = 41
        enlarged.reconcileTextStyle(afterEditing: saved)
        XCTAssertEqual(enlarged.characterStyle(at: range.location).fill, "FF0000")
        XCTAssertEqual(enlarged.characterStyle(at: range.location).fontSize, 41)
    }

    func testPointerResizeAtFractionalZoomPreservesUntouchedManualAxis() {
        let rect = CGRect(x: 12, y: 22, width: 80.25, height: 40.75)
        let result = ResizeHandle.right.resolve(rect, delta: CGPoint(x: 10 / 0.59, y: 0),
            targets: [], scale: 0.59, proportional: false, fromCenter: false, wholePixels: true)
        XCTAssertEqual(result.rect, CGRect(x: 12, y: 22, width: 97, height: 40.75))
    }

    @MainActor func testClickSelectsEntireInputInTypographyAndOtherForms() async throws {
        let label = Layer(kind: .text, name: "Title", x: 0, y: 0, width: 200, height: 60, text: "Title", fontSize: 44)
        let host = NSHostingView(rootView: VStack {
            TypefaceInspector(layer: label) { _ in }
            StringField(label: "Rotation", value: "0°", scrubValue: 0, inlineSymbol: "angle") { _ in }
            TextField("Search", text: .constant("Project name"))
            SecureField("Password", text: .constant("six123"))
        }.frame(width: 280).padding())
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        func click(_ view: NSView) async throws {
            let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
            let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                timestamp: down.timestamp + 0.08, windowNumber: window.windowNumber, context: nil,
                eventNumber: 2, clickCount: 1, pressure: 0))
            NSApp.postEvent(down, atStart: false)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) { NSApp.postEvent(up, atStart: false) }
            try await Task.sleep(for: .milliseconds(220))
        }
        let fields = descendants(host).compactMap { $0 as? NSTextField }
        for value in ["0°", "44", "Project name", "six123", "0°"] {
            let field = try XCTUnwrap(fields.first { $0.isEditable && $0.stringValue == value })
            try await click(field)
            let editor = try XCTUnwrap(field.currentEditor(), "Missing editor for " + value)
            XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: value.utf16.count), value)
            try await click(field)
            XCTAssertEqual(editor.selectedRange, NSRange(location: value.utf16.count, length: 0), "Caret after clicking past the text in " + value)
        }
        let composer = NSHostingView(rootView: DesignChatInput(text: .constant("First line\nSecond line"),
            focusRequest: 0, attach: { _ in false }, submit: {}, focusChanged: { _ in }).frame(width: 280, height: 60))
        window.contentView = composer
        try await Task.sleep(for: .milliseconds(150))
        let chat = try XCTUnwrap(descendants(composer).compactMap { $0 as? DesignChatTextView }.first)
        XCTAssertTrue(chat.window === window)
        try await click(chat)
        XCTAssertTrue(window.firstResponder === chat, "bounds=\(chat.bounds), visible=\(chat.visibleRect), focus=\(String(describing: window.firstResponder))")
        XCTAssertEqual(chat.selectedRange(), NSRange(location: 0, length: chat.string.utf16.count))
    }

    @MainActor func testTextResizingAcrossZoomEditingAndExport() throws {
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        canvas.needsFit = false
        canvas.scale = 0.55
        var label = Layer(kind: .text, name: "Caption", x: 0, y: 0, width: 120, height: 32, fontSize: 20)
        label.textResizing = .fixed
        canvas.board.layers = [label]
        canvas.startEditing(label.id)
        let field = try XCTUnwrap(canvas.inlineText)
        let content = "Prvi red\nDrugi red\nZavršni red"
        field.insertText(content, replacementRange: field.selectedRange())
        let fixed = canvas.board.layers[0]
        XCTAssertEqual(fixed.rect.size, label.rect.size)
        XCTAssertGreaterThan(fixed.textDrawingRect.height, fixed.height)
        let svg = try SVGExport.data(for: Artboard(layers: [fixed]))
        XCTAssertTrue(String(decoding: svg, as: UTF8.self).contains("Završni red"))
        canvas.scale = 1.8
        canvas.positionEditors()
        XCTAssertEqual(field.bounds.width, label.width, accuracy: 0.001)
        XCTAssertEqual(field.convert(field.bounds, to: canvas).width, label.width * canvas.scale, accuracy: 0.001)
        var resized = fixed
        resized.textResizing = .autoHeight
        resized.fitEditedText()
        XCTAssertEqual(resized.width, fixed.width)
        XCTAssertGreaterThan(resized.height, fixed.height)
        resized.text = "Kraj"
        resized.fitEditedText()
        XCTAssertLessThan(resized.height, fixed.textDrawingRect.height)
        window.makeFirstResponder(canvas)
    }

    @MainActor func testOldOnePixelTextCanBeEditedAndWrappedTextRetainsWidth() throws {
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let layer = Layer(kind: .text, name: "Caption", x: 30, y: 40, width: 1, height: 1, text: "Old caption")
        canvas.board.layers = [layer]
        canvas.startEditing(layer.id)
        XCTAssertEqual(canvas.board.layers[0].autoWidth, true)
        XCTAssertGreaterThan(canvas.board.layers[0].width, 50)
        var wrapped = layer
        wrapped.width = 80
        wrapped.text = "This is a much longer caption with multiple lines"
        wrapped.fitEditedText()
        XCTAssertEqual(wrapped.width, 80)
        XCTAssertGreaterThan(wrapped.height, wrapped.fontSize * 2)
    }

    func testStackingStepMovesAdjacentSelectionTogetherAndKeepsOtherBranchesInPlace() {
        func frame(_ name: String) -> Layer { Layer(kind: .frame, name: name, x: 0, y: 0, width: 100, height: 100) }
        let a = frame("A"), b = frame("B"), c = frame("C"), d = frame("D")
        var child = frame("Child")
        child.parentID = b.id
        var page = Artboard()
        page.layers = [a, b, child, c, d]
        page.moveOneLevel([b.id, c.id, child.id], forward: true)
        XCTAssertEqual(page.layers.map(\.name), ["A", "D", "Child", "B", "C"])
        page.moveOneLevel([b.id, c.id], forward: false)
        XCTAssertEqual(page.layers.map(\.name), ["A", "B", "Child", "C", "D"])
    }

    func testNewGradientStopInterpolatesOpacityAndHasIndependentIdentity() {
        var paint = LayerPaint("000000")
        paint.stops[0].alpha = 0.2
        paint.stops[1].alpha = 0.8
        let midpoint = paint.interpolatedStop(at: 0.5)
        XCTAssertEqual(midpoint.alpha, 0.5, accuracy: 0.0001)
        XCTAssertEqual(midpoint.position, 0.5)
        XCTAssertFalse(paint.stops.contains(where: { $0.id == midpoint.id || $0.hex == midpoint.hex }))
    }

    func testAllCoincidentEdgesGetGuidesButNearMissesDoNot() {
        let subject = CGRect(x: 120, y: 10, width: 40, height: 60)
        let row = [subject.offsetBy(dx: -60, dy: 0), subject.offsetBy(dx: -120, dy: 0)]
        let horizontalLines = SpacingAxis.vertical.alignmentGuides(for: subject, targets: row, scale: 2)
        XCTAssertEqual(horizontalLines.map(\.minY), [10, 70])
        XCTAssertTrue(horizontalLines.allSatisfy { $0.minX == 0 && $0.maxX == 160 })
        let column = [subject.offsetBy(dx: 0, dy: 80)]
        XCTAssertEqual(SpacingAxis.horizontal.alignmentGuides(for: subject, targets: column, scale: 2).map(\.minX), [120, 160])
        XCTAssertTrue(SpacingAxis.vertical.alignmentGuides(for: subject.offsetBy(dx: 0, dy: 1), targets: row, scale: 2).isEmpty)
    }

    func testSidebarReparentAndReorderPreserveSubtreeAndCanvasStacking() throws {
        func frame(_ name: String, _ x: Double) -> Layer {
            Layer(kind: .frame, name: name, x: x, y: 12, width: 120, height: 120)
        }
        var section = frame("Section", 100); section.isSection = true
        var group = frame("Group", 30); group.isGroup = true; group.parentID = section.id
        var child = frame("Child", 12); child.parentID = group.id
        let sibling = frame("Root", 310)
        var page = Artboard(layers: [section, group, child, sibling])
        let original = try XCTUnwrap(page.scene.byID[child.id]?.rect)
        XCTAssertFalse(page.moveLayers([section.id], to: .inside(child.id)))
        XCTAssertTrue(page.moveLayers([group.id, child.id], to: .inside(sibling.id)))
        XCTAssertEqual(page.scene.byID[child.id]?.layer.parentID, group.id)
        XCTAssertEqual(page.scene.byID[group.id]?.layer.parentID, sibling.id)
        XCTAssertEqual(page.scene.byID[child.id]?.rect, original)
        XCTAssertTrue(page.moveLayers([child.id], to: .above(section.id)))
        XCTAssertEqual(page.scene.children[nil]?.map(\.id), [section.id, child.id, sibling.id])
        XCTAssertTrue(page.moveLayers([child.id], to: .below(section.id)))
        XCTAssertEqual(page.scene.children[nil]?.first?.id, child.id)
        XCTAssertTrue(page.moveLayers([group.id], to: .page))
        XCTAssertNil(page.scene.byID[group.id]?.layer.parentID)
        XCTAssertEqual(page.scene.byID[child.id]?.rect, original)
    }

    func testResizeFromEdgeSnapsToSiblingCenterAndLeavesOtherEdgesInPlace() {
        let rect = CGRect(x: 12, y: 22, width: 80, height: 40)
        let sibling = CGRect(x: 105, y: 90, width: 30, height: 20)
        let result = ResizeHandle.right.resolve(rect, delta: CGPoint(x: 27, y: 48),
            targets: [sibling], scale: 2, proportional: false, fromCenter: false)
        XCTAssertEqual(result.rect, CGRect(x: 12, y: 22, width: 108, height: 40))
        XCTAssertEqual(result.guides.first?.minX, 120)
        let free = ResizeHandle.right.resolve(rect, delta: CGPoint(x: 27, y: 48),
            targets: [], scale: 2, proportional: false, fromCenter: false)
        XCTAssertEqual(free.rect.maxX, 119)
    }

    func testCenteredProportionalResizeKeepsCenterAndShowsOnlyReachedGuides() {
        let rect = CGRect(x: 10, y: 20, width: 80, height: 40)
        let target = CGRect(x: 112, y: 75, width: 30, height: 20)
        let result = ResizeHandle.bottomRight.resolve(rect, delta: CGPoint(x: 20, y: 13),
            targets: [target], scale: 1, proportional: true, fromCenter: true)
        XCTAssertEqual(result.rect.midX, rect.midX)
        XCTAssertEqual(result.rect.midY, rect.midY)
        XCTAssertEqual(result.rect.width / result.rect.height, 2)
        XCTAssertEqual(result.rect.maxX, 112)
        XCTAssertEqual(result.guides.count, 1)
    }

    func testTrackingLineHeightAndAlignmentSurviveSaveAndExport() throws {
        var layer = Layer(kind: .text, name: "Heading", x: 0, y: 0, width: 220, height: 140,
                          text: "A title\nTwo lines", fontSize: 20)
        layer.typeSettings = TypeSettings(tracking: 2, lineHeight: 36, alignment: .right)
        var document = Design()
        document.boards[0].layers = [layer]
        let saved = try Design.decode(document.encoded())
        XCTAssertEqual(saved.boards[0].layers.first?.typography, layer.typography)
        let xml = try XMLDocument(data: SVGExport.data(for: saved.boards[0]), options: [])
        let lines = try xml.nodes(forXPath: "//*[local-name()='text']")
        XCTAssertEqual(lines.count, 2)
        let first = try XCTUnwrap(lines.first as? XMLElement)
        let second = try XCTUnwrap(lines.last as? XMLElement)
        func attr(_ item: XMLElement, _ name: String) throws -> Double {
            try XCTUnwrap(Double(item.attribute(forName: name)?.stringValue ?? ""))
        }
        XCTAssertEqual(try attr(first, "letter-spacing"), 2)
        XCTAssertGreaterThan(try attr(first, "x"), 50)
        XCTAssertEqual(try attr(second, "y") - attr(first, "y"), 36, accuracy: 0.5)
    }
}

extension EditorInteractionTests {
    func testEqualGapSnapOnEitherSideAndBetweenNeighbors() throws {
        for axis in SpacingAxis.allCases {
            func r(_ x: CGFloat, _ w: CGFloat, _ y: CGFloat = 0) -> CGRect {
                axis.project(CGRect(x: x, y: y, width: w, height: 40))
            }
            let neighbors = [r(0, 40), r(65, 30), r(130, 25, 70)]
            let after = try XCTUnwrap(axis.snap(moving: r(123, 50), siblings: neighbors, tolerance: 5))
            XCTAssertEqual(after.delta, -3)
            XCTAssertEqual(after.guides.map(\.gap), [25, 25])
            XCTAssertEqual(axis.snap(moving: r(-57, 30), siblings: neighbors, tolerance: 5)?.delta, 2)
            let centered = try XCTUnwrap(axis.snap(moving: r(42, 20), siblings: [r(0, 25), r(75, 35)], tolerance: 5))
            XCTAssertEqual(centered.delta, -2)
            XCTAssertEqual(centered.guides.map(\.gap), [15, 15])
            XCTAssertNil(axis.snap(moving: r(126, 50), siblings: neighbors, tolerance: 5))
            XCTAssertNil(axis.snap(moving: r(123, 50, 100), siblings: neighbors, tolerance: 5))
        }
    }

    func testMixedSpacingReflowsRowsFromTheirFirstEdge() throws {
        func box(_ x: Double, _ y: Double, _ w: Double) -> Layer {
            Layer(kind: .rectangle, name: "Box", x: x, y: y, width: w, height: 40)
        }
        var board = Artboard(layers: [box(12, 5, 15), box(37, 5, 25), box(80, 5, 20),
                                     box(16, 65, 15), box(77, 65, 20)])
        let layout = SelectionSpacing.controls(for: board.layers)
        let rows = try XCTUnwrap(layout.first { $0.axis == .horizontal })
        XCTAssertEqual(rows.gaps, [10, 18, 46])
        rows.apply(8, to: &board)
        XCTAssertEqual(board.layers.map(\.x), [12, 35, 68, 16, 39])
        XCTAssertEqual(board.layers.map(\.y), [5, 5, 5, 65, 65])
        XCTAssertEqual(SelectionSpacing(board.layers, axis: .horizontal).gaps, [8, 8, 8])
        let pair = SelectionSpacing.controls(for: Array(board.layers.prefix(2)))
        XCTAssertEqual(pair.map(\.axis), [.horizontal])
    }

    @MainActor func testCanvasMoveCommitsEqualGapAndControlBypassesSnap() throws {
        for bypass in [false, true] {
            let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
            let window = NSWindow(contentRect: canvas.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = canvas
            canvas.needsFit = false
            canvas.board.layers = [-140, -70, 65].map { x in
                Layer(kind: .rectangle, name: "Tile", x: Double(x), y: 0, width: 50, height: 40)
            }
            var saved: Artboard?
            canvas.commit = { saved = $0 }
            func mouse(_ type: NSEvent.EventType, _ x: Double) throws -> NSEvent {
                let at = canvas.convert(CGPoint(x: 300 + x, y: 210), to: nil)
                return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: bypass ? [.control] : [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
            }
            canvas.mouseDown(with: try mouse(.leftMouseDown, 90))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, 28))
            canvas.mouseUp(with: try mouse(.leftMouseUp, 28))
            XCTAssertEqual(saved?.layers.last?.x, bypass ? 3 : 0)
        }
    }
}

extension EditorInteractionTests {
    @MainActor func testPaintRowSelectionAndDragAcrossTwoFills() async throws {
        var layer = Layer(kind: .rectangle, name: "Sample", x: 0, y: 0, width: 40, height: 40)
        let paints = [LayerPaint("100001"), LayerPaint("200002"), LayerPaint("300003")]
        layer.setFills(paints)
        var edits = [[LayerPaint]]()
        let inspector = NSHostingView(rootView: FillStackInspector(layer: layer, rows: .constant(nil)) { edits.append($0) }
            .frame(width: 250).padding(15))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: inspector.fittingSize),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = inspector
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(120))

        func field(_ title: String, in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.stringValue == title { return field }
            return view.subviews.lazy.compactMap { field(title, in: $0) }.first
        }
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 0))
        }
        let top = try XCTUnwrap(field("300003", in: inspector))
        let bottom = try XCTUnwrap(field("100001", in: inspector))
        let labelPoint = top.convert(CGPoint(x: top.bounds.midX, y: top.bounds.midY), to: nil)
        window.makeFirstResponder(nil)
        NSApp.postEvent(try event(.leftMouseDown, at: labelPoint), atStart: false)
        NSApp.postEvent(try event(.leftMouseUp, at: labelPoint), atStart: false)
        try await Task.sleep(for: .milliseconds(80))
        let editor = try XCTUnwrap(top.currentEditor())
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 6))
        editor.insertText("#abc")
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(edits.last?[2].stops[0].hex, "AABBCC")
        edits.removeAll()

        // The grip sits in the inspector margin, left of the aligned paint field.
        let handle = CGPoint(x: inspector.convert(CGPoint(x: 9, y: 0), to: nil).x, y: labelPoint.y)
        let destination = CGPoint(x: handle.x, y: bottom.convert(CGPoint(x: 0, y: bottom.bounds.midY), to: nil).y)
        let receiver = try XCTUnwrap(inspector.hitTest(inspector.superview?.convert(handle, from: nil) ?? handle))
        XCTAssertTrue(receiver.convert(receiver.bounds, to: nil).contains(handle))
        receiver.mouseDown(with: try event(.leftMouseDown, at: handle))
        receiver.mouseDragged(with: try event(.leftMouseDragged, at: destination))
        receiver.mouseUp(with: try event(.leftMouseUp, at: destination))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(edits, [[paints[2], paints[0], paints[1]]])
    }
}

extension EditorInteractionTests {
    @MainActor func testCanvasPicksTheHoveredLevelAndMarqueesInsideScreen() throws {
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        canvas.needsFit = false
        let screen = Layer(kind: .frame, name: "Phone", x: 0, y: 0, width: 220, height: 180)
        let card = Layer(kind: .frame, name: "Card", x: 30, y: 30, width: 130, height: 100, parentID: screen.id, isGroup: true)
        let control = Layer(kind: .frame, name: "Control", x: 10, y: 10, width: 100, height: 70, parentID: card.id)
        let a = Layer(kind: .ellipse, name: "A", x: 5, y: 10, width: 36, height: 36, parentID: control.id)
        let b = Layer(kind: .rectangle, name: "B", x: 58, y: 10, width: 32, height: 36, parentID: control.id)
        canvas.board.layers = [screen, card, control, a, b]
        var hovered: UUID?
        canvas.hoverChanged = { hovered = $0 }
        var commits = 0
        canvas.commit = { _ in commits += 1 }
        func event(_ type: NSEvent.EventType, _ x: Int, _ y: Int, count: Int = 1, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            let point = canvas.convert(CGPoint(x: 300+x, y: 190+y), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 0))
        }
        func click(_ x: Int, _ y: Int, count: Int = 1, flags: NSEvent.ModifierFlags = []) throws {
            canvas.mouseDown(with: try event(.leftMouseDown, x, y, count: count, flags: flags))
            canvas.mouseUp(with: try event(.leftMouseUp, x, y, count: count, flags: flags))
        }

        canvas.mouseMoved(with: try event(.mouseMoved, 63, 68))
        XCTAssertEqual(hovered, card.id)
        try click(63, 68)
        XCTAssertEqual(canvas.selection, [card.id])
        try click(63, 68, count: 2)
        XCTAssertEqual(canvas.selection, [control.id])
        try click(63, 68, count: 2)
        XCTAssertEqual(canvas.selection, [a.id])
        canvas.mouseMoved(with: try event(.mouseMoved, 110, 68))
        XCTAssertEqual(hovered, b.id)
        try click(110, 68, flags: .shift)
        XCTAssertEqual(canvas.selection, [a.id, b.id])
        // Click the body outside the new smart-selection center handle.
        canvas.mouseDown(with: try event(.leftMouseDown, 55, 60))
        canvas.mouseDragged(with: try event(.leftMouseDragged, 56, 61))
        canvas.mouseUp(with: try event(.leftMouseUp, 56, 61))
        XCTAssertEqual(canvas.selection, [a.id])
        XCTAssertEqual(commits, 0)
        try click(200, 145)
        XCTAssertTrue(canvas.selection.isEmpty)
        canvas.mouseMoved(with: try event(.mouseMoved, 63, 68, flags: .command))
        XCTAssertEqual(hovered, a.id)
        try click(63, 68, flags: .command)
        XCTAssertEqual(canvas.selection, [a.id])

        try click(200, 145)
        canvas.mouseDown(with: try event(.leftMouseDown, 20, 20))
        canvas.mouseDragged(with: try event(.leftMouseDragged, 82, 90))
        canvas.mouseUp(with: try event(.leftMouseUp, 82, 90))
        XCTAssertEqual(canvas.selection, [card.id])
        try click(200, 145)
        canvas.mouseDown(with: try event(.leftMouseDown, 20, 20, flags: .command))
        canvas.mouseDragged(with: try event(.leftMouseDragged, 82, 90, flags: .command))
        canvas.mouseUp(with: try event(.leftMouseUp, 82, 90, flags: .command))
        XCTAssertEqual(canvas.selection, [a.id])
        XCTAssertEqual(commits, 0)
        let menu = try XCTUnwrap(canvas.menu(for: event(.rightMouseDown, 63, 68)))
        let submenu = try XCTUnwrap(menu.item(withTitle: "Select layer")?.submenu)
        XCTAssertEqual(submenu.items.map(\.title), ["Phone", "Card", "Control", "A"])
    }
}

extension EditorInteractionTests {
    @MainActor func testEditRibbonAnchorAndHandleAfterCreation() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Welcome to CreativeRoom", withExtension: "creativeroom", subdirectory: "Starter Designs"))
        let page = try XCTUnwrap(Design.decode(Data(contentsOf: url)).boards.first)
        let ribbon = try XCTUnwrap(page.layers.first { $0.name == "Ribbon curve" })
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        canvas.needsFit = false
        canvas.board = page
        canvas.selection = [ribbon.id]
        var commits = 0
        canvas.commit = { canvas.board = $0; commits += 1 }
        func key(_ code: UInt16) throws {
            canvas.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
        }
        func drag(_ point: CGPoint, dx: CGFloat, dy: CGFloat) throws {
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                let x = point.x+300+(type == .leftMouseDown ? 0 : dx)
                let y = point.y+190+(type == .leftMouseDown ? 0 : dy)
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
                switch type {
                case .leftMouseDown: canvas.mouseDown(with: event)
                case .leftMouseDragged: canvas.mouseDragged(with: event)
                default: canvas.mouseUp(with: event)
                }
            }
        }
        func vertices() throws -> [EditableVector.Vertex] {
            let item = try XCTUnwrap(canvas.board.scene.byID[ribbon.id])
            return try XCTUnwrap(EditableVector(item)).contours[0].vertices
        }
        let before = try vertices()
        XCTAssertEqual(before.count, 6)
        try key(36)
        let firstHandle = try XCTUnwrap(before[0].outgoing)
        let editor = try XCTUnwrap(EditableVector(try XCTUnwrap(page.scene.byID[ribbon.id])))
        XCTAssertTrue(editor.markers(selected: []).allSatisfy { $0.part == .anchor })
        XCTAssertTrue(editor.markers(selected: [.init(contour: 0, vertex: 0)]).contains { $0.point == firstHandle })
        try drag(before[0].point, dx: 0, dy: 0)
        try drag(firstHandle, dx: -4, dy: 8)
        let direct = try vertices()
        XCTAssertEqual(try XCTUnwrap(direct[0].outgoing).y, firstHandle.y+8, accuracy: 0.0001)
        XCTAssertEqual(direct[0].point.y, before[0].point.y, accuracy: 0.0001)
        try drag(before[2].point, dx: 12, dy: -7)
        let moved = try vertices()
        XCTAssertEqual(moved[2].point.x, before[2].point.x+12, accuracy: 0.0001)
        XCTAssertEqual(moved[2].point.y, before[2].point.y-7, accuracy: 0.0001)
        let handle = try XCTUnwrap(moved[2].outgoing)
        try drag(handle, dx: 4, dy: 20)
        let bent = try vertices()
        XCTAssertEqual(try XCTUnwrap(bent[2].outgoing).y, handle.y+20, accuracy: 0.0001)
        XCTAssertEqual(bent[2].point.y, moved[2].point.y, accuracy: 0.0001)
        XCTAssertEqual(bent[3].point.x, before[3].point.x, accuracy: 0.0001)
        try key(53)
        XCTAssertEqual(canvas.selection, [ribbon.id])
        XCTAssertEqual(commits, 3)
    }
}

extension EditorInteractionTests {
    @MainActor func testContextToolsEditSelectedVectorAndCommitOncePerGesture() throws {
        let layer = Layer(kind:.line, name:"Line", x:0, y:0, width:100, height:1, strokeWidth:2)
        let canvas = DrawingView(frame:CGRect(x:0,y:0,width:600,height:400))
        let window = NSWindow(contentRect:canvas.bounds,styleMask:[.borderless],backing:.buffered,defer:false)
        window.contentView = canvas
        canvas.needsFit = false
        canvas.board = Artboard(layers:[layer]); canvas.selection = [layer.id]
        var commits = 0
        canvas.commit = { canvas.board = $0; commits += 1 }
        func key(_ value: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) throws {
            canvas.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                timestamp:0,windowNumber:window.windowNumber,context:nil,characters:value,charactersIgnoringModifiers:value,
                isARepeat:false,keyCode:code)))
        }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
            let location = canvas.convert(CGPoint(x:x+300,y:y+190), to:nil)
            let e = try XCTUnwrap(NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,
                                                    context:nil,eventNumber:1,clickCount:1,pressure:0))
            switch type {
            case .leftMouseDown: canvas.mouseDown(with:e)
            case .leftMouseDragged: canvas.mouseDragged(with:e)
            default: canvas.mouseUp(with:e)
            }
        }
        func current() throws -> EditableVector {
            try XCTUnwrap(EditableVector(try XCTUnwrap(canvas.board.scene.byID[layer.id])))
        }
        try key("\r", code:36)
        try key("b")
        try mouse(.leftMouseDown,50,0); try mouse(.leftMouseDragged,50,10); try mouse(.leftMouseDragged,50,20); try mouse(.leftMouseUp,50,20)
        XCTAssertEqual(commits,1)
        XCTAssertEqual(try current().cubic(.init(contour:0,vertex:0)).point(0.5).y,20,accuracy:0.2)
        try key("x")
        try mouse(.leftMouseDown,50,20); try mouse(.leftMouseUp,50,20)
        XCTAssertEqual(try current().contours.count,2)
        try key("q")
        try mouse(.leftMouseDown,-4,-4); try mouse(.leftMouseDragged,4,-4); try mouse(.leftMouseDragged,4,4)
        try mouse(.leftMouseDragged,-4,4); try mouse(.leftMouseUp,-4,-4)
        try key("",code:124)
        XCTAssertEqual(try current().contours[0].vertices[0].point.x,1,accuracy:0.01)
        try key("e",flags:.shift)
        try mouse(.leftMouseDown,50,20); try mouse(.leftMouseUp,50,20)
        XCTAssertNil(try current().nearestSegment(to:CGPoint(x:50,y:20), within:5))
        XCTAssertEqual(commits,4)
        try key("",code:53)
        XCTAssertEqual(canvas.selection,[layer.id])
    }
}

extension EditorInteractionTests {
    @MainActor func testShapeBuilderExtractsOverlapAndPaintChangesOnlyResult() throws {
        let a = Layer(kind:.rectangle,name:"Left",x:0,y:0,width:60,height:50)
        let b = Layer(kind:.rectangle,name:"Right",x:40,y:0,width:60,height:50)
        let canvas = DrawingView(frame:CGRect(x:0,y:0,width:600,height:400))
        let window = NSWindow(contentRect:canvas.bounds,styleMask:[.borderless],backing:.buffered,defer:false)
        window.contentView = canvas
        canvas.board = Artboard(layers:[a,b]); canvas.needsFit = false; canvas.selection = [a.id,b.id]
        canvas.commit = { canvas.board = $0 }
        func enter() throws {
            canvas.keyDown(with:try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                windowNumber:window.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)))
        }
        func click(_ point: CGPoint) throws {
            for type: NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
                let at = canvas.convert(CGPoint(x:point.x+300,y:point.y+190),to:nil)
                let e = try XCTUnwrap(NSEvent.mouseEvent(with:type,location:at,modifierFlags:[],timestamp:0,
                    windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:0))
                if type == .leftMouseDown { canvas.mouseDown(with:e) } else { canvas.mouseUp(with:e) }
            }
        }
        try enter()
        canvas.vectorTools.choose(.builder)
        let middle = CGPoint(x:50,y:25)
        try click(middle)
        XCTAssertEqual(canvas.board.layers.count,3)
        let result = try XCTUnwrap(canvas.selection.first)
        for l in canvas.board.layers { XCTAssertEqual(l.contains(middle,tolerance:0), l.id == result) }
        try enter()
        canvas.vectorTools.choose(.paint)
        canvas.vectorTools.paint = LayerPaint("FF0088")
        try click(middle)
        let painted = try XCTUnwrap(canvas.board.layers.first { $0.id == result })
        XCTAssertEqual(painted.fill,"FF0088")
        try click(middle)
        XCTAssertEqual(canvas.board.layers.first { $0.id == result }?.noFill,true)
    }
}

extension EditorInteractionTests {
    @MainActor func testCanvasRepeatedFramePasteAndChangingTarget() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        canvas.needsFit = false
        let source = Layer(kind: .frame, name: "Source", x: -240, y: 0, width: 180, height: 160)
        let card = Layer(kind: .frame, name: "Card", x: 16, y: 30, width: 60, height: 50, parentID: source.id)
        let label = Layer(kind: .text, name: "Label", x: 3, y: 4, width: 40, height: 20, parentID: card.id)
        let target = Layer(kind: .frame, name: "Target", x: 50, y: 0, width: 180, height: 160)
        canvas.board = Artboard(layers: [source, card, label, target])
        var commits = 0
        canvas.commit = { [weak canvas] in canvas?.board = $0; commits += 1 }
        XCTAssertTrue(DrawingView.copyLayers([card.id, label.id], from: canvas.board.scene, page: canvas.board.id,
                                             session: canvas.documentSession, to: pb))
        canvas.selection = [target.id]
        for _ in 1...2 {
            canvas.pasteLayers(.normal, from: pb)
            let copied = try XCTUnwrap(canvas.board.scene.byID[try XCTUnwrap(canvas.selection.first)]?.layer)
            XCTAssertEqual(copied.parentID, target.id)
            XCTAssertEqual(copied.rect, card.rect)
            XCTAssertEqual(canvas.board.scene.children[copied.id]?.first?.rect, label.rect)
        }
        XCTAssertEqual(canvas.board.scene.children[target.id]?.count, 2)
        canvas.selection = [source.id]
        canvas.pasteLayers(.normal, from: pb)
        XCTAssertEqual(canvas.board.scene.children[source.id]?.count, 2)
        XCTAssertEqual(commits, 3)
    }
}
