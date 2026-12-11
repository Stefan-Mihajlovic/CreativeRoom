import AVFoundation
import XCTest
@testable import CreativeRoom

// Use the same AAC settings as the microphone without requesting access to a device.
func sampleVoiceNote() throws -> VoiceNote {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    let file = try AVAudioFile(forWriting: url, settings: VoiceNote.settings)
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 12_000))
    buffer.frameLength = buffer.frameCapacity
    let channel = try XCTUnwrap(buffer.floatChannelData?[0])
    for i in 0..<Int(buffer.frameLength) { channel[i] = 0.1 * sin(Float(i) * 0.1) }
    try file.write(from: buffer)
    file.close()
    let audio = try Data(contentsOf: url)
    return try VoiceNote(audio: audio, duration: AVAudioPlayer(data: audio).duration)
}

final class PaintAndCommentTests:XCTestCase {
    func testVoiceOnlyCommentAndCaptionSurviveSaveAndLiveSnapshot() throws {
        var design = Design()
        var thread = CanvasThread(at: .zero, scene: design.boards[0].scene)
        let note = try sampleVoiceNote()
        XCTAssertTrue(thread.post("  ", voiceNote: note))
        XCTAssertTrue(thread.post("  More context  ", voiceNote: note))
        XCTAssertTrue(thread.post("Thank you"))
        thread.resolved = true
        XCTAssertFalse(thread.post("", voiceNote: note))
        _ = design.boards[0].saveComment(thread)
        let saved = try Design.decode(design.encoded())
        XCTAssertEqual(saved.version, 23)
        let joined = try LiveValue.tree(saved).design()
        let messages = try XCTUnwrap(joined.boards[0].comments?.first?.messages)
        XCTAssertEqual(messages.map(\.body), ["", "More context", "Thank you"])
        XCTAssertNil(messages[2].voiceNote)
        for message in messages.prefix(2) {
            let received = try XCTUnwrap(message.voiceNote)
            XCTAssertEqual(received.audio, note.audio)
            XCTAssertEqual(try received.player().duration, 0.5, accuracy: 0.1)
        }
    }

    func testVoiceNoteBoundsAndLegacyComments() throws {
        var design = Design()
        var thread = CanvasThread(at: .zero, scene: design.boards[0].scene)
        XCTAssertFalse(thread.post(" "))
        XCTAssertTrue(thread.post("Plain text"))
        _ = design.boards[0].saveComment(thread)
        let data = try design.encoded()
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("voiceNote"))
        XCTAssertEqual(try Design.decode(data).version, 7)
        for invalid in [VoiceNote(audio: Data(), duration: 1),
                        VoiceNote(audio: Data([1]), duration: .infinity),
                        VoiceNote(audio: Data([1]), duration: -1),
                        VoiceNote(audio: Data([1]), duration: 200),
                        VoiceNote(audio: Data(count: 2_097_153), duration: 100)] {
            XCTAssertFalse(thread.post("Caption", voiceNote: invalid))
            design.boards[0].comments?[0].messages[0].voiceNote = invalid
            XCTAssertFalse(design.hasReadableStructure)
        }
    }

    func testInspectorSelectionCacheFollowsReorderAndInheritedLocks() {
        let frame = Layer(kind: .frame, name: "Frame", x: 0, y: 0, width: 100, height: 100)
        let child = Layer(kind: .rectangle, name: "Nested", x: 0, y: 0, width: 10, height: 10, parentID: frame.id)
        let other = Layer(kind: .ellipse, name: "Other", x: 20, y: 0, width: 10, height: 10)
        var page = Artboard(layers: [frame, child, other])
        let index = EditorSceneIndex()
        let ids: Set<UUID> = [other.id, child.id]
        XCTAssertEqual(index.inspectedLayers(page, selected: ids).editable.map(\.id), [child.id, other.id])

        page.layers[0].locked = true
        page.layers.swapAt(1, 2)
        let changed = index.inspectedLayers(page, selected: ids)
        XCTAssertEqual(changed.selected.map(\.id), [other.id, child.id])
        XCTAssertEqual(changed.editable.map(\.id), [other.id])
        XCTAssertTrue(index.inspectedLayers(page, selected: [child.id]).editable.isEmpty)

        page.layers.removeLast()
        XCTAssertTrue(index.inspectedLayers(page, selected: [child.id]).selected.isEmpty)
    }

    func testSelectionPaletteEditsNestedVisibleMatchesAndSeparatesOpacity() throws {
        var frame = Layer(kind: .frame, name: "Frame", x: 0, y: 0, width: 200, height: 200, fill: "FFFFFF")
        var group = frame
        group.id = UUID(); group.parentID = frame.id; group.isGroup = true; group.frameFill = false
        var child = Layer(kind: .rectangle, name: "Child", x: 0, y: 0, width: 30, height: 30, parentID: group.id)
        var blue = LayerPaint("447DF8")
        blue.stops[0].alpha = 0.5
        var hidden = blue
        hidden.hidden = true
        child.setFills([blue, hidden])
        frame.setStrokes([LayerStroke(paint: LayerPaint("447DF8"))])
        var sibling = child
        sibling.id = UUID(); sibling.parentID = nil
        var half = LayerPaint("447DF8"); half.opacity = 0.5
        sibling.setStrokes([LayerStroke(paint: half)])
        var locked = child
        locked.id = UUID(); locked.locked = true
        var outside = child
        outside.id = UUID(); outside.parentID = nil
        var page = Artboard(layers: [frame, group, child, sibling, locked, outside])
        let one = SelectionColor.rows(in: page.scene, selection: [frame.id])
        XCTAssertEqual(one.count, 3)
        let rows = SelectionColor.rows(in: page.scene, selection: [frame.id, group.id, sibling.id])
        let row = try XCTUnwrap(rows.first { $0.paint.opacity == 0.5 })
        XCTAssertEqual(Set(row.editable.keys), [child.id, sibling.id])
        row.replace(with: LayerPaint("FF0000"), in: &page)
        XCTAssertEqual(page.layers[2].fill, "FF0000")
        XCTAssertEqual(page.layers[2].fillStack[1], hidden)
        XCTAssertEqual(page.layers[3].strokeStack[0].paint.stops[0].hex, "FF0000")
        XCTAssertEqual(page.layers[0], frame)
        XCTAssertEqual(page.layers[4], locked)
        XCTAssertEqual(page.layers[5], outside)
    }

    @MainActor func testOpenCommentReceivesDocumentRepliesAndRemoteResolution() throws {
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        window.orderFront(nil)
        defer { canvas.closeThread(); window.orderOut(nil) }
        var page = Artboard()
        var thread = CanvasThread(at: .zero, scene: page.scene)
        XCTAssertTrue(thread.post("Review"))
        _ = page.saveComment(thread)
        canvas.updateDocumentBoard(page)
        canvas.revealThread(thread.id)
        let open = try XCTUnwrap(canvas.openComment)
        XCTAssertTrue(thread.post("Remote reply"))
        _ = page.saveComment(thread)
        canvas.updateDocumentBoard(page)
        XCTAssertTrue(open === canvas.openComment)
        XCTAssertEqual(open.thread.messages.map(\.body), ["Review", "Remote reply"])
        thread.resolved = true
        _ = page.saveComment(thread)
        canvas.updateDocumentBoard(page)
        XCTAssertTrue(open.thread.resolved)
        page.comments = []
        canvas.updateDocumentBoard(page)
        XCTAssertNil(canvas.openComment)
    }

    func testRemoveBottomAndLastFillRoundTrip() throws {
        for kind:ShapeKind in [.rectangle,.text,.frame,.pencil] {
            var l = Layer(kind:kind,name:"Unpainted",x:4,y:4,width:60,height:50,strokeWidth:kind == .pencil ? 5 : 0)
            let original = l.fillStack
            XCTAssertEqual(original.count,1)
            l.setFills(original + [LayerPaint("FF0000")])
            l.setFills(Array(l.fillStack.dropFirst()))
            XCTAssertEqual(l.fillStack.first?.stops.first?.hex,"FF0000")
            l.setFills([]); var d = Design(); d.boards = [Artboard(width:80,height:60,transparent:true,layers:[l])]
            let saved = try Design.decode(d.encoded())
            XCTAssertEqual(saved.version,7); XCTAssertTrue(saved.boards[0].layers[0].fillStack.isEmpty)
            let png = try XCTUnwrap(NSBitmapImageRep(data:BoardRenderer.png(saved.boards[0])))
            XCTAssertEqual(png.colorAt(x:12,y:12)?.alphaComponent,0)
            let xml = try XMLDocument(data:SVGExport.data(for:saved.boards[0]))
            XCTAssertTrue(try xml.nodes(forXPath:"//*[@fill='none']").count > 0)
            l.setFills(original); XCTAssertEqual(l.fillStack,original)
        }
    }

    func testLegacyFrameVisibilityMovesToIndividualPaints() throws {
        var frame = Layer(kind:.frame,name:"Screen",x:0,y:0,width:24,height:24)
        frame.setFills([LayerPaint("123456"),LayerPaint("FEDCBA")])
        frame.frameFill = false
        var paints = frame.fillStack
        XCTAssertTrue(paints.allSatisfy { $0.hidden == true })
        paints[0].hidden = nil
        frame.setFills(paints)
        var design = Design(); design.boards[0].layers = [frame]
        let saved = try Design.decode(design.encoded()).boards[0].layers[0]
        XCTAssertNil(saved.frameFill)
        XCTAssertEqual(saved.fillStack,paints)
    }
    func testFrameStrokeStackPNGAndSVG() throws {
        var l = Layer(kind:.frame,name:"Card",x:10,y:10,width:40,height:40)
        l.setFills([])
        var inside = LayerStroke(paint:LayerPaint("FF0000"),width:4)
        inside.sides = StrokeSides(0); inside.sides?.top = 5
        let outside = LayerStroke(paint:LayerPaint("0000FF"),width:3,position:.outside)
        l.setStrokes([inside,outside])
        var d = Design(); d.boards = [Artboard(width:64,height:64,transparent:true,layers:[l])]
        let page = try Design.decode(d.encoded()).boards[0]
        XCTAssertEqual(page.layers[0].strokes,[inside,outside])
        let png = try XCTUnwrap(NSBitmapImageRep(data:BoardRenderer.png(page)))
        XCTAssertGreaterThan(try XCTUnwrap(png.colorAt(x:26,y:12)?.usingColorSpace(.sRGB)).redComponent,0.9)
        XCTAssertGreaterThan(try XCTUnwrap(png.colorAt(x:8,y:25)?.usingColorSpace(.sRGB)).blueComponent,0.9)
        XCTAssertEqual(png.colorAt(x:12,y:26)?.alphaComponent,0)
        XCTAssertEqual(png.colorAt(x:25,y:26)?.alphaComponent,0)
        let xml = try XMLDocument(data:SVGExport.data(for:page))
        XCTAssertEqual(try xml.nodes(forXPath:"//*[local-name()='path']").count,2)
        l.setStrokes([]); XCTAssertTrue(l.strokeStack.isEmpty)
    }

    func testHiddenFillsRoundTripWithoutChangingStackOrOpacity() throws {
        var l = Layer(kind:.rectangle,name:"Sample",x:0,y:0,width:40,height:40)
        var base = LayerPaint("FF0000"), overlay = LayerPaint("0000FF")
        overlay.opacity = 0.4; overlay.hidden = true
        l.setFills([base,overlay])
        var design = Design(); design.boards = [Artboard(width:40,height:40,transparent:true,layers:[l])]
        let saved = try Design.decode(design.encoded()).boards[0]
        XCTAssertEqual(saved.layers.first?.fillStack,[base,overlay])
        func pixel(_ page:Artboard) throws -> NSColor {
            let png = try XCTUnwrap(NSBitmapImageRep(data:BoardRenderer.png(page)))
            return try XCTUnwrap(png.colorAt(x:20,y:20)?.usingColorSpace(.sRGB))
        }
        XCTAssertGreaterThan(try pixel(saved).redComponent,0.99)
        base.hidden = true; overlay.hidden = nil; l.setFills([base,overlay])
        var page = saved; page.layers = [l]
        XCTAssertEqual(try pixel(page).alphaComponent,0.4,accuracy:0.01)
        let svg = String(decoding:try SVGExport.data(for:page),as:UTF8.self)
        XCTAssertFalse(svg.contains("#FF0000")); XCTAssertTrue(svg.contains("#0000FF"))
        overlay.hidden = true
        for kind:ShapeKind in [.rectangle,.frame,.text] {
            l.kind = kind; l.setFills([base,overlay]); page.layers = [l]
            XCTAssertFalse(l.hasVisibleFill)
            XCTAssertEqual(try pixel(page).alphaComponent,0)
            XCTAssertTrue(String(decoding:try SVGExport.data(for:page),as:UTF8.self).contains("fill=\"none\""))
        }
    }
    func testDashAndArrowGeometry() {
        let l = Layer(kind:.line,name:"Line",x:5,y:10,width:50,height:1)
        let s = LayerStroke(width:4,position:.center,pattern:.dashed,dash:6,gap:6,end:.triangle)
        let ink = l.strokeOutline(s)
        XCTAssertTrue(ink.contains(CGPoint(x:7,y:10)))
        XCTAssertFalse(ink.contains(CGPoint(x:14,y:10)))
        XCTAssertTrue(ink.contains(CGPoint(x:46,y:13)))
    }

    func testCommentNumbersRestartAndColorsDistinguishOpenPins() throws {
        var design = Design()
        var page = design.boards[0]
        var first = CanvasThread(at: .zero, scene: page.scene)
        XCTAssertTrue(first.post("First"))
        XCTAssertTrue(page.saveComment(first))
        first.resolved = true
        XCTAssertFalse(page.saveComment(first))
        XCTAssertTrue(CommentMarker.list(page.comments ?? []).isEmpty)

        for n in 1...CommentColor.allCases.count {
            var next = CanvasThread(at: .zero, scene: page.scene)
            XCTAssertTrue(next.post("Thread \(n)"))
            XCTAssertTrue(page.saveComment(next))
            let open = CommentMarker.list(page.comments ?? [])
            XCTAssertEqual(open.compactMap(\.number), Array(1...n))
            XCTAssertEqual(Set(open.map(\.color)).count, n)
        }
        design.boards[0] = page
        let saved = try Design.decode(design.encoded()).boards[0]
        XCTAssertEqual(saved.comments, page.comments)
        var removed = try XCTUnwrap(page.comments?[2])
        removed.resolved = true
        _ = page.saveComment(removed)
        first.resolved = false
        _ = page.saveComment(first)
        let reopened = CommentMarker.list(page.comments ?? [])
        XCTAssertEqual(reopened.first?.id, first.id)
        XCTAssertEqual(reopened.compactMap(\.number), Array(1...CommentColor.allCases.count))
        XCTAssertEqual(Set(reopened.map(\.color)).count, reopened.count)
    }

    func testCommentsFollowFrameAndDoNotExport() throws {
        var frame = Layer(kind:.frame,name:"Phone",x:-100,y:20,width:100,height:200)
        var d = Design(); d.boards[0].layers = [frame]
        var thread = CanvasThread(at:CGPoint(x:-98,y:30),size:CGSize(width:24,height:60),scene:d.boards[0].scene)
        XCTAssertEqual(thread.anchor,frame.id)
        XCTAssertFalse(thread.post("   ")); XCTAssertTrue(thread.post("Move button")); XCTAssertTrue(thread.post("Done")); thread.resolved = true
        XCTAssertFalse(thread.post("Not allowed"))
        d.boards[0].comments = [thread]; frame.x += 50; d.boards[0].layers = [frame]
        let page = try Design.decode(d.encoded()).boards[0]
        XCTAssertEqual(page.comments,[thread])
        XCTAssertEqual(thread.location(in:page.scene),CGPoint(x:-48,y:30))
        XCTAssertFalse(String(decoding:try SVGExport.data(for:page),as:UTF8.self).contains("Move button"))
    }
}

extension PaintAndCommentTests {
    private func stripedImage() throws -> Data {
        let blue = Layer(kind: .rectangle, name: "Top", x: 0, y: 0, width: 40, height: 5, fill: "0000FF")
        return try BoardRenderer.png(Artboard(width: 40, height: 10, background: "FF0000", layers: [blue]))
    }

    func testImageImportMigrationAndStackedPaintExport() async throws {
        let source = try stripedImage()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try source.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let imported = try await MediaImport.layer(url)
        XCTAssertTrue(imported.supportsFillInspector)
        XCTAssertEqual(imported.fillStack.count, 1)
        XCTAssertEqual(imported.paint?.kind, .image)
        XCTAssertEqual(imported.paint?.imageData, source)
        XCTAssertNil(imported.imageData)

        var legacy = Layer(kind: .image, name: "Cutout", x: 0, y: 0, width: 20, height: 30,
                           originalImageData: source, imageData: source)
        legacy.overrides = [.imageData]
        var design = Design()
        design.boards = [Artboard(width: 20, height: 30, transparent: true, layers: [legacy])]
        let oldPNG = try BoardRenderer.png(design.boards[0])
        design = try Design.decode(design.encoded())
        var layer = design.boards[0].layers[0]
        XCTAssertEqual(layer.paint?.originalImageData, source)
        XCTAssertEqual(layer.overrides, [.fill])
        XCTAssertNil(layer.imageData)
        let image = try XCTUnwrap(layer.paint)
        XCTAssertEqual(image.stretchImage, true)
        let legacyPixels = try XCTUnwrap(NSBitmapImageRep(data: oldPNG))
        func pixel(_ y: Int) throws -> NSColor {
            let bytes = try BoardRenderer.png(design.boards[0])
            return try XCTUnwrap(NSBitmapImageRep(data: bytes)?.colorAt(x: 10, y: y)?.usingColorSpace(.sRGB))
        }
        for y in [2, 25] {
            XCTAssertEqual(try pixel(y).hex, legacyPixels.colorAt(x: 10, y: y)?.hex)
        }
        var overlay = LayerPaint("000000")
        overlay.opacity = 0.5
        layer.setFills([image, overlay])
        design.boards[0].layers[0] = layer
        let shadedBlue = try pixel(2).blueComponent
        XCTAssertGreaterThan(shadedBlue, 0.35)
        XCTAssertLessThan(shadedBlue, 0.65)
        layer.setFills([overlay, image])
        design.boards[0].layers[0] = layer
        XCTAssertGreaterThan(try pixel(2).blueComponent, 0.98)
        let reopened = try Design.decode(design.encoded())
        XCTAssertEqual(reopened.version, 8)
        XCTAssertEqual(reopened.boards, design.boards)
        let svg = try XMLDocument(data: SVGExport.data(for: reopened.boards[0]))
        XCTAssertEqual(try svg.nodes(forXPath: "//*[local-name()='pattern']/*[local-name()='image']").count, 1)
        layer.setFills([])
        design.boards[0].layers[0] = layer
        XCTAssertEqual(try pixel(2).alphaComponent, 0)
    }

    func testPaintPasteboardCarriesImageAndStrokePaintAcrossLayers() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let image = LayerPaint(image: try stripedImage())
        CopiedPaint(paint: image, source: .fill).write(to: board)
        let copied = try XCTUnwrap(CopiedPaint.read(from: board))
        var shape = Layer(kind: .ellipse, name: "Target", x: 0, y: 0, width: 20, height: 20)
        copied.append(to: &shape)
        XCTAssertEqual(shape.fillStack.last, image)
        let rendered = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(
            Artboard(width: 20, height: 20, transparent: true, layers: [shape]))))
        XCTAssertEqual(rendered.colorAt(x: 0, y: 0)?.alphaComponent, 0)
        let original = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.imageData)))
        XCTAssertEqual(rendered.colorAt(x: 10, y: 5)?.hex, original.colorAt(x: 20, y: 2)?.hex)
        XCTAssertEqual(rendered.colorAt(x: 10, y: 15)?.hex, original.colorAt(x: 20, y: 7)?.hex)

        var stroke = LayerStroke(width: 7, position: .outside, pattern: .dashed)
        stroke.paint = copied.forRow(.stroke)
        CopiedPaint(paint: stroke.paint, source: .stroke).write(to: board)
        let strokePaint = try XCTUnwrap(CopiedPaint.read(from: board))
        XCTAssertEqual(strokePaint.forRow(.fill), image)
        strokePaint.append(to: &shape)
        XCTAssertEqual(shape.strokeStack.first?.paint, image)
        XCTAssertEqual(shape.fillStack.count, 2)
        let previous = shape
        shape.setFills(Array(repeating: image, count: 16))
        copied.append(to: &shape)
        XCTAssertEqual(shape.fillStack.count, 16)
        XCTAssertEqual(shape.strokeStack, previous.strokeStack)
    }
}

extension PaintAndCommentTests {
    func testShiftRangeCopiesInPaintOrderAndPastesAtomically() throws {
        let fills = ["FF0000", "0000FF", "00FF00", "FFFFFF"].map(LayerPaint.init)
        var source = Layer(kind: .rectangle, name: "Source", x: 0, y: 0, width: 40, height: 40)
        source.setFills(fills)
        let first = PaintRows(layer: source.id, source: .fill, index: 3)
        let range = PaintRows.selecting(1, layer: source.id, source: .fill, extending: true, previous: first)
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        try XCTUnwrap(CopiedPaint(paints: range.indices.map { fills[$0] }, source: .fill)).write(to: pb)
        let copy = try XCTUnwrap(CopiedPaint.read(from: pb))
        var target = source
        target.setFills([fills[0]])
        copy.append(to: &target)
        XCTAssertEqual(target.fillStack, fills)
        XCTAssertEqual(copy.replacing(IndexSet([0, 1]), in: [fills[0], fills[1]]), Array(fills[1...3]))
        target.setFills(Array(repeating: fills[0], count: 14))
        copy.append(to: &target)
        XCTAssertEqual(target.fillStack.count, 14)
    }

    func testCanvasStopsRemainDistinctAndDraggingOneKeepsAxisFixed() throws {
        var layer = Layer(kind: .rectangle, name: "Gradient", x: 10, y: 20, width: 200, height: 70)
        var paint = LayerPaint("FFFFFF")
        paint.kind = .linear
        paint.angle = 37
        paint.stops[0].position = 0.2
        let middle = ColorStop(hex: "FF0000", position: 0.5)
        paint.stops += [middle, ColorStop(hex: "0000FF", position: 0.5)]
        layer.setFills([paint])
        var board = Artboard(layers: [layer])
        let rows = PaintRows(layer: layer.id, source: .fill, index: 0)
        let gradient = try XCTUnwrap(CanvasGradient(rows, selection: [layer.id], scene: board.scene))
        let scale = 0.46
        let markers = gradient.markers(scale: scale)
        XCTAssertEqual(markers.compactMap(\.color).count, 4)
        for m in markers { XCTAssertEqual(gradient.hit(m.center, scale: scale), m.target) }
        let a = gradient.position(.start), b = gradient.position(.end)
        gradient.applying(.stop(middle.id), delta: CGPoint(x: (b.x-a.x)/4, y: (b.y-a.y)/4), to: &board)
        var expected = paint
        expected.stops[2].position = 0.75
        XCTAssertEqual(board.layers[0].fillStack, [expected])
    }

    func testDraggingGradientOnNestedFrameUsesPageCoordinatesAndSurvivesExport() throws {
        let parent = Layer(kind: .frame, name: "Parent", x: 100, y: 170, width: 400, height: 400)
        var child = Layer(kind: .rectangle, name: "Gradient", x: 12, y: 32, width: 180, height: 72, parentID: parent.id)
        var paint = LayerPaint("FF0000")
        paint.kind = .linear
        child.setFills([paint])
        var page = Artboard(layers: [parent, child])
        let rows = PaintRows(layer: child.id, source: .fill, index: 0)
        func active() throws -> CanvasGradient { try XCTUnwrap(CanvasGradient(rows, selection: [child.id], scene: page.scene)) }
        let initial = try active()
        let start = initial.position(.start)
        let end = initial.position(.end)
        initial.applying(.axis(.end), delta: CGPoint(x: 21, y: -73), to: &page)
        let moved = try active()
        XCTAssertEqual(moved.position(.start).x, start.x, accuracy: 0.001)
        XCTAssertEqual(moved.position(.end).y, end.y - 73, accuracy: 0.001)
        XCTAssertEqual(moved.position(.end).x, end.x + 21, accuracy: 0.001)
        paint.kind = .radial
        page.layers[1].setFills([paint])
        try active().applying(.axis(.width), delta: CGPoint(x: 0, y: 36), to: &page)
        var design = Design(); design.boards = [page]
        let reopened = try Design.decode(design.encoded())
        XCTAssertEqual(reopened.version, 9)
        XCTAssertEqual(reopened.boards[0].layers[1].paint?.radialAspect, 2)
        let svg = try XMLDocument(data: SVGExport.data(for: page))
        XCTAssertEqual(try svg.nodes(forXPath: "//*[local-name()='radialGradient']/@gradientTransform").count, 1)
        let gradient = try active()
        XCTAssertEqual(gradient.hit(gradient.position(.width), scale: 0.28), .axis(.width))
    }
}

extension PaintAndCommentTests {
    func testImageCropMovesPixelsWithoutMovingOrResizingLayer() throws {
        var layer = Layer(kind: .rectangle, name: "Crop", x: 0, y: 0, width: 40, height: 20)
        let paint = LayerPaint(image: try stripedImage())
        layer.setFills([paint])
        let page = Artboard(width: 40, height: 20, transparent: true, layers: [layer])
        let rows = PaintRows(layer: layer.id, source: .fill, index: 0)
        var session = try XCTUnwrap(ImageCropSession(rows, selection: [layer.id], page: page))
        XCTAssertEqual(session.initialBox, CGRect(x: -20, y: 0, width: 80, height: 20))
        XCTAssertEqual(session.applying(to: page), page)
        session.imageBox = CGRect(x: 4, y: 5, width: 32, height: 10)
        let cropped = session.applying(to: page)
        var design = Design(); design.boards = [cropped]
        let reopened = try Design.decode(design.encoded())
        XCTAssertEqual(reopened.version, 10)
        XCTAssertEqual(reopened.boards, [cropped])
        var reverted = cropped.layers[0]; reverted.setFills([paint])
        XCTAssertEqual(reverted, layer)
        let pixels = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(cropped)))
        XCTAssertEqual(pixels.colorAt(x: 20, y: 2)?.alphaComponent, 0)
        let source = try XCTUnwrap(NSBitmapImageRep(data: try stripedImage()))
        XCTAssertEqual(pixels.colorAt(x: 20, y: 7)?.hex, source.colorAt(x: 20, y: 2)?.hex)
        XCTAssertEqual(pixels.colorAt(x: 20, y: 13)?.hex, source.colorAt(x: 20, y: 8)?.hex)
        let xml = try XMLDocument(data: SVGExport.data(for: cropped))
        let image = try XCTUnwrap(try xml.nodes(forXPath: "//*[local-name()='pattern']/*[local-name()='image']").first as? XMLElement)
        for (name, value) in ["x": 4.0, "y": 5, "width": 32, "height": 10] {
            XCTAssertEqual(image.attribute(forName: name)?.stringValue.flatMap(Double.init), value)
        }
    }

    func testViewportRestorationIsScopedToFile() throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let a = URL(fileURLWithPath: "/tmp/A.creativeroom"), b = URL(fileURLWithPath: "/tmp/B.creativeroom")
        let view = DocumentViewport(page: UUID(), selection: [UUID()], center: CGPoint(x: -79, y: 510), zoom: 2.3)
        let first = DocumentViewportStore(defaults: defaults); first.attach(a); first.record(view)
        let second = DocumentViewportStore(defaults: defaults); second.attach(b)
        XCTAssertNil(second.current)
        let reopened = DocumentViewportStore(defaults: defaults); reopened.attach(a)
        XCTAssertEqual(reopened.current, view)
    }

    func testViewportStoresOnlyTheLastPositionOfAGesture() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = URL(fileURLWithPath: "/tmp/View.creativeroom")
        let store = DocumentViewportStore(defaults: defaults)
        store.attach(url)
        func saved() -> DocumentViewport? {
            let reader = DocumentViewportStore(defaults: defaults)
            reader.attach(url)
            return reader.current
        }
        var view = DocumentViewport(page: UUID(), selection: [], center: .zero, zoom: 1)
        store.record(view)
        for i in 1...20 {
            view.center.x = CGFloat(i)
            view.zoom += 0.01
            store.record(view, continuous: true)
        }
        XCTAssertEqual(saved()?.center, .zero)
        XCTAssertEqual(store.current, view)
        store.flush()
        XCTAssertEqual(saved(), view)
    }

    func testMovingLibraryDesignNeverOverwritesDestination() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ProjectLibrary(root: root)
        let a = try library.createProject("A"), b = try library.createProject("B")
        let original = try library.createDesign("Mockup", in: a)
        let copy = try library.createDesign("Mockup", in: b)
        let bytes = try Data(contentsOf: copy)
        XCTAssertThrowsError(try library.moveDesign(original, into: b))
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        let c = try library.createProject("C")
        let source = try Data(contentsOf: original)
        let moved = try library.moveDesign(original, into: c)
        XCTAssertEqual(try Data(contentsOf: moved), source)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
    }
}
