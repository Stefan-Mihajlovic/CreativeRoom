import XCTest
@testable import CreativeRoom

final class PageSceneTests: XCTestCase {
    let frame = Layer(kind:.frame,name:"Card",x:-100,y:80,width:200,height:140,fill:"FFFFFF")

    private func nestedPage() -> Artboard {
        let button = Layer(kind:.frame,name:"Button",x:24,y:90,width:100,height:36,parentID:frame.id)
        let label = Layer(kind:.text,name:"Label",x:8,y:4,width:80,height:28,parentID:button.id)
        return Artboard(layers:[frame,button,label])
    }

    func testVersionOneMigrationKeepsAllArtboardsAndArtwork() throws {
        var old = Design()
        old.version = 1
        let art = Artboard(name:"Poster",width:144,height:88,background:"EE5522",
                          layers:[Layer(kind:.ellipse,name:"Dot",x:2,y:3,width:15,height:15)])
        old.boards = [art, Artboard(name:"Detail",layers:art.layers)]
        let migrated = try Design.decode(old.encoded())
        XCTAssertEqual(migrated.version,3)
        XCTAssertEqual(migrated.boards.count,1)
        let page = migrated.boards[0]
        let frames = try XCTUnwrap(page.scene.children[nil])
        XCTAssertEqual(frames.map(\.name), ["Poster","Detail"])
        XCTAssertEqual(frames[0].fill,"EE5522")
        XCTAssertEqual(frames[1].x,240)
        XCTAssertEqual(page.scene.children[frames[0].id]?.first?.rect,art.layers[0].rect)
        XCTAssertEqual(try Design.decode(migrated.encoded()), migrated)
    }

    func testReparentRetainsPageLocationAndRejectsCycle() throws {
        var page = nestedPage()
        let id = page.layers[2].id
        let before = try XCTUnwrap(page.scene.byID[id]?.rect)
        page.reparent([id],to:nil)
        XCTAssertEqual(page.scene.byID[id]?.rect,before)
        XCTAssertNil(page.layers[2].parentID)
        page.reparent([id],to:frame.id)
        XCTAssertEqual(page.scene.byID[id]?.rect,before)
        let safe = page
        page.reparent([frame.id],to:page.layers[1].id)
        XCTAssertEqual(safe,page)
    }

    func testCopyPasteAndDeleteRespectBranches() {
        var page = nestedPage()
        let original = page
        let source = page.scene.branchCopies([frame.id,page.layers[1].id])
        XCTAssertEqual(source.count,3)
        let ids = page.insertCopies(source,in:nil,offset:12)
        XCTAssertEqual(ids.count,1)
        XCTAssertEqual(page.layers.count,6)
        XCTAssertTrue(Artboard.validLayers(page.layers))
        XCTAssertEqual(page.scene.subtree(ids).count,3)
        page.removeBranches(ids)
        XCTAssertEqual(page,original)
        XCTAssertEqual(page.layers.count,3)
    }

    func testPinnedChildOfStretchingFrameAndSectionRoundTrip() throws {
        var page = nestedPage()
        page.layers[0].isSection = true
        page.layers[1].horizontalConstraint = .stretch
        page.layers[2].horizontalConstraint = .end
        page.layers[2].kind = .star
        page.layers[2].sides = 7
        let before = page
        page.layers[0].width += 100
        page.applyConstraints(from: before)
        XCTAssertEqual(page.layers[1].width, before.layers[1].width + 100)
        XCTAssertEqual(page.layers[2].x, before.layers[2].x + 100)
        XCTAssertEqual(page.layers[2].width, before.layers[2].width)
        var document = Design()
        document.boards = [page]
        XCTAssertEqual(try Design.decode(document.encoded()).boards, [page])
    }

    func testImportedComponentAndInstanceKeepSeparateIdentityAndOverrides() throws {
        var document = Design()
        var source = nestedPage()
        let master = try XCTUnwrap(source.defineComponent([frame.id]))
        document.boards = [source]
        let definition = try XCTUnwrap(source.layers.first(where: { $0.id == master })?.component)
        let instance = try XCTUnwrap(document.insertInstance(of: definition.id, on: source.id))
        source = document.boards[0]
        let subtree = source.scene.subtree([instance])
        let label = try XCTUnwrap(subtree.first(where: { $0.layer.kind == .text }))
        let i = try XCTUnwrap(source.layers.firstIndex(where: { $0.id == label.id }))
        source.layers[i].text = "Override"
        source.layers[i].overrides = [.text]
        var destination = Artboard(layers: [])
        let imports = destination.insertCopies(source.scene.branchCopies([master, instance]), in: nil, offset: 0, importing: true)
        document.boards = [destination]
        document.syncInstances()
        let copied = document.boards[0]
        let key = try XCTUnwrap(copied.layers.compactMap(\.component).first?.id)
        XCTAssertNotEqual(key, definition.id)
        let placed = try XCTUnwrap(copied.layers.first(where: { $0.instanceOf == key }))
        XCTAssertTrue(imports.contains(placed.id))
        XCTAssertEqual(copied.scene.subtree([placed.id]).first(where: { $0.layer.kind == .text })?.layer.text, "Override")
    }

    func testPrototypeUsesFrameLocalCoordinatesAndFollowsVisibleLinkedBranch() throws {
        var page = nestedPage()
        var destination = frame
        destination.id = UUID()
        destination.name = "Renamed screen"
        destination.width = 874; destination.height = 402
        page.layers.append(destination)
        page.layers[1].prototypeTarget = destination.id
        let art = try XCTUnwrap(page.previewPage(frame.id))
        XCTAssertEqual(art.width, frame.width)
        XCTAssertEqual(art.layers.count, 3)
        XCTAssertEqual(art.layers.first?.x, 0)
        XCTAssertEqual(art.link(at: CGPoint(x: 39, y: 104)), destination.id)
        XCTAssertNil(art.link(at: CGPoint(x: 140, y: 30)))
        page.layers[1].visible = false
        XCTAssertNil(try XCTUnwrap(page.previewPage(frame.id)).link(at: CGPoint(x: 39, y: 104)))
        XCTAssertEqual(PreviewDevice.automatic.resolved(for: destination), .phone)
        XCTAssertEqual(PreviewDevice.tablet.resolved(for: destination), .tablet)
        XCTAssertEqual(PreviewDevice.automatic.resolved(for: frame), .mac)
    }

    func testPrototypeLinksAreRemappedWhenBothScreensArePasted() throws {
        var page = nestedPage()
        var destination = frame
        destination.id = UUID(); destination.x += 240
        page.layers.append(destination)
        page.layers[2].prototypeTarget = destination.id
        var design = Design()
        design.boards = [page]
        XCTAssertEqual(try Design.decode(design.encoded()).boards[0].layers[2].prototypeTarget, destination.id)
        var imported = Artboard()
        _ = imported.insertCopies(page.scene.branchCopies([frame.id, destination.id]), in: nil, offset: 0, importing: true)
        let target = try XCTUnwrap(imported.layers.first(where: { $0.kind == .text })?.prototypeTarget)
        XCTAssertNotEqual(target, destination.id)
        XCTAssertTrue(imported.screens.contains { $0.id == target })
    }

    func testWrapAndUngroupPreserveCoordinatesAndOrder() throws {
        var page = nestedPage()
        let child = page.layers[1]
        let location = page.scene.byID[child.id]?.rect
        let group = try XCTUnwrap(page.wrap([child.id],group:true))
        XCTAssertEqual(page.scene.byID[child.id]?.rect,location)
        XCTAssertEqual(page.scene.byID[group]?.layer.parentID,frame.id)
        XCTAssertEqual(page.ungroup(group),[child.id])
        XCTAssertEqual(page.scene.byID[child.id]?.rect,location)
        XCTAssertEqual(page.layers[1].id,child.id)
    }

    func testClippingAndInheritedLockForSelection() {
        var page = nestedPage()
        page.layers[1].x = 190
        let outside = CGPoint(x:120,y:180)
        XCTAssertNil(page.scene.hit(at:outside,tolerance:1))
        page.layers[0].clipsContent = false
        XCTAssertNotNil(page.scene.hit(at:outside,tolerance:1))
        page.layers[0].locked = true
        XCTAssertNil(page.scene.hit(at:outside,tolerance:1))
    }

    func testFrameExportAndCoordinatesInAllRenderingPaths() throws {
        var page = nestedPage()
        page.layers[1].fill = "FF0000"
        let export = try page.exportArea(selection:[frame.id])
        XCTAssertEqual(export.rect.size,frame.rect.size)
        XCTAssertEqual(export.layers[0].rect.origin,.zero)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data:BoardRenderer.png(export)))
        var pixel = [Int](repeating:0,count:bitmap.samplesPerPixel)
        bitmap.getPixel(&pixel,atX:26,y:92)
        XCTAssertEqual(Array(pixel.prefix(3)),[255,0,0])
        let xml = try XMLDocument(data:SVGExport.data(for:export))
        XCTAssertTrue(xml.xmlString.contains("overflow=\"hidden\""))
        XCTAssertTrue(xml.xmlString.contains("Button"))
    }

    func testNestedStackLayoutUsesParentLocalCoordinates() {
        var page = nestedPage()
        page.layers[0].stack = StackLayout(axis:.horizontal,gap:6,padding:10)
        page.reflow()
        XCTAssertEqual(page.layers[1].rect.origin,CGPoint(x:10,y:10))
        XCTAssertEqual(page.scene.byID[page.layers[2].id]?.rect.origin,CGPoint(x:-82,y:94))
    }

    func testBezierStrokeAndSVGUseControlPoints() throws {
        let path = Layer(kind:.pen,name:"Curve",x:0,y:0,width:100,height:100,strokeWidth:3,
                         nodes:[PenNode(point:.zero,handle:CGSize(width:0.25,height:0.4)),
                                PenNode(point:CGPoint(x:1,y:1))])
        XCTAssertEqual(path.path().elementCount,2)
        let svg = try SVGExport.data(for:Artboard(layers:[path]))
        XCTAssertTrue(String(decoding:svg,as:UTF8.self).contains("C 25.0 40.0"))
    }
}

extension PageSceneTests {
    func testEmptySpaceBetweenGroupMembersPicksArtworkBehindThem() throws {
        let ribbon = Layer(kind: .rectangle, name: "Ribbon", x: 0, y: 0, width: 160, height: 24)
        let group = Layer(kind: .frame, name: "Handles", x: 0, y: 0, width: 160, height: 24, frameFill: false, isGroup: true)
        let handles = [0.0, 144.0].map { Layer(kind: .ellipse, name: "Handle", x: $0, y: 0, width: 16, height: 16, parentID: group.id) }
        let scene = Artboard(layers: [ribbon, group] + handles).scene
        let gap = CGPoint(x: 80, y: 10)
        XCTAssertEqual(scene.hit(at: gap, tolerance: 2)?.id, ribbon.id)
        XCTAssertEqual(scene.layersUnderPointer(at: gap, tolerance: 2, title: nil).map(\.id), [ribbon.id])
        XCTAssertEqual(scene.marquee(in: CGRect(x: 50, y: 4, width: 16, height: 16), selection: [], deep: false), [ribbon.id])
        let handle = try XCTUnwrap(scene.hit(at: CGPoint(x: 8, y: 8), tolerance: 2))
        XCTAssertEqual(scene.pick(handle, selection: [], open: [], deep: false).id, group.id)
    }

    func testMatchingLayersFollowNestedNamesDuplicateOrderAndSection() {
        var layers: [Layer] = []
        func screen(_ name: String, parent: UUID? = nil) -> [UUID] {
            let screen = Layer(kind: .frame, name: name, x: 0, y: 0, width: 300, height: 600, parentID: parent)
            let group = Layer(kind: .frame, name: "Toolbar", x: 0, y: 0, width: 300, height: 44, parentID: screen.id)
            let icons = (0...1).map { i in Layer(kind: .ellipse, name: "Icon", x: Double(i)*40, y: 0, width: 20, height: 20, parentID: group.id) }
            layers += [screen, group] + icons
            return icons.map(\.id)
        }
        let source = screen("Library"), peer = screen("Settings")
        let section = Layer(kind: .frame, name: "Archive", x: 0, y: 0, width: 500, height: 800, isSection: true)
        layers.append(section)
        _ = screen("Library", parent: section.id)
        XCTAssertEqual(Artboard(layers: layers).scene.matchingLayers(for: source[1]), [peer[1]])
    }
}

extension PageSceneTests {
    func testBendingSavedPenCornerSurvivesInstanceSyncAndReopen() throws {
        let pen = Layer(kind: .pen, name: "Triangle", x: 0, y: 0, width: 50, height: 40,
                        nodes: [.init(point: .zero), .init(point: CGPoint(x: 1, y: 0)), .init(point: CGPoint(x: 0.5, y: 1))], closedPath: true)
        var page = Artboard(layers: [pen])
        _ = try XCTUnwrap(page.defineComponent([pen.id]))
        var document = Design()
        document.boards = [page]
        let master = try XCTUnwrap(page.layers.compactMap(\.component).first)
        let instance = try XCTUnwrap(document.insertInstance(of: master.id, on: page.id))
        let previous = document.boards[0]
        let child = try XCTUnwrap(previous.scene.subtree([instance]).first { $0.layer.kind == .pen })
        var vector = try XCTUnwrap(EditableVector(child))
        let anchor = try XCTUnwrap(vector.markers.first)
        vector.drag(anchor, dx: 5, dy: 8, option: true)
        let i = try XCTUnwrap(previous.layers.firstIndex { $0.id == child.id })
        vector.write(to: &document.boards[0].layers[i])
        document.boards[0].noteOverrides(from: previous)
        document.syncInstances()
        let saved = try Design.decode(document.encoded())
        let edited = try XCTUnwrap(saved.boards[0].scene.byID[child.id])
        let contour = try XCTUnwrap(EditableVector(edited)?.contours.first)
        XCTAssertTrue(contour.closed)
        XCTAssertEqual(contour.vertices.count, 3)
        XCTAssertEqual(try XCTUnwrap(contour.vertices[0].incoming).y, anchor.point.y-8, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(contour.vertices[0].outgoing).y, anchor.point.y+8, accuracy: 0.0001)
    }
}

extension PageSceneTests {
    func testEditingLineSegmentsPreservesCurveAcrossCutAndErasesOnlyBrushArea() throws {
        let layer = Layer(kind: .line, name: "Line", x: 10, y: 20, width: 100, height: 1, strokeWidth: 4)
        let original = try XCTUnwrap(EditableVector(try XCTUnwrap(Artboard(layers:[layer]).scene.byID[layer.id])))
        let hit = try XCTUnwrap(original.nearestSegment(to: CGPoint(x:60,y:20), within:3))
        var bent = original
        bent.bend(hit, dx: 0, dy: 20)
        let curve = bent.cubic(hit.index)
        XCTAssertEqual(curve.point(hit.t).y, 40, accuracy: 0.01)
        bent.cut(at: hit)
        XCTAssertEqual(bent.contours.count, 2)
        for n in 0...16 {
            let t = CGFloat(n)/16
            let expected = curve.point(t)
            let c = t > hit.t ? 1 : 0
            let actual = bent.cubic(.init(contour:c,vertex:0)).point(c == 0 ? t/hit.t : (t-hit.t)/(1-hit.t))
            XCTAssertEqual(actual.x, expected.x, accuracy: 0.0001)
            XCTAssertEqual(actual.y, expected.y, accuracy: 0.0001)
        }
        var erased = original
        erased.erase(from: CGPoint(x:60,y:0), to: CGPoint(x:60,y:40), radius: 5)
        XCTAssertEqual(erased.contours.count, 2)
        XCTAssertEqual(try XCTUnwrap(erased.contours[0].vertices.last).point.x, 55, accuracy: 0.2)
        XCTAssertEqual(try XCTUnwrap(erased.contours[1].vertices.first).point.x, 65, accuracy: 0.2)
        var sliced = original
        sliced.slice(from: CGPoint(x:50,y:0), to: CGPoint(x:50,y:40), tolerance: 0.1)
        XCTAssertEqual(sliced.contours.count, 2)
    }

    func testCompoundRegionPaintRoundingAndErasePersist() throws {
        let rect = Layer(kind: .rectangle, name: "Box", x: 0, y: 0, width: 100, height: 100)
        var vector = try XCTUnwrap(EditableVector(try XCTUnwrap(Artboard(layers:[rect]).scene.byID[rect.id])))
        vector.contours[0].regionPaint = LayerPaint("00AA22")
        vector.contours[0].vertices[0].radius = 12
        var saved = rect
        vector.write(to: &saved)
        XCTAssertEqual(saved.vectorFillPaths?.first?.paint?.stops.first?.hex, "00AA22")
        XCTAssertEqual(saved.contours?.first?.radii?.first, 12)
        let corner = vector.contours[0].vertices[0].point
        XCTAssertFalse(saved.path().contains(CGPoint(x: corner.x == 0 ? 1 : 99, y: corner.y == 0 ? 1 : 99)))
        vector.erase(from: CGPoint(x:50,y:50), to: CGPoint(x:50,y:50), radius: 8, inheritedFill: true)
        vector.write(to: &saved)
        XCTAssertEqual(saved.vectorFillPaths?.count, 1)
        XCTAssertFalse(saved.contains(CGPoint(x:50,y:50), tolerance: 1))
        XCTAssertTrue(saved.contains(CGPoint(x:70,y:50), tolerance: 1))
    }
}

extension PageSceneTests {
    func testVariableStrokeWidthSurvivesReopen() throws {
        var line = Layer(kind:.line,name:"Line",x:0,y:0,width:100,height:1,strokeWidth:2)
        var stroke = try XCTUnwrap(line.strokeStack.first)
        stroke.widthPoints = [.init(position:0.5,width:28)]
        line.setStrokes([stroke])
        var doc = Design()
        doc.boards = [Artboard(layers:[line])]
        let saved = try Design.decode(doc.encoded())
        let item = try XCTUnwrap(saved.boards.first?.layers.first)
        let paint = try XCTUnwrap(item.strokeStack.first)
        XCTAssertEqual(paint.width(at:0.5),28)
        XCTAssertTrue(item.strokeOutline(paint).contains(CGPoint(x:50,y:12)))
        XCTAssertFalse(item.strokeOutline(paint).contains(CGPoint(x:10,y:12)))
        XCTAssertEqual(saved.version,16)
    }
}

extension PageSceneTests {
    private var pasteViewport: CGRect { CGRect(x: -400, y: -400, width: 1600, height: 1200) }

    @MainActor func testClipboardPlacementSurvivesCrossDocumentAndIndependentAxisFallback() throws {
        let sourceFrame = Layer(kind: .frame, name: "Original", x: 1700, y: -400, width: 350, height: 300)
        let star = Layer(kind: .star, name: "Star", x: 24, y: 213, width: 16, height: 24, parentID: sourceFrame.id)
        let original = Artboard(layers: [sourceFrame, star])
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let session = UUID()
        XCTAssertTrue(DrawingView.copyLayers([star.id], from: original.scene, page: original.id, session: session, to: pb))
        let clipboard = try XCTUnwrap(DrawingView.layerClipboard(session: UUID(), from: pb))
        XCTAssertTrue(clipboard.foreign)
        for (width, height, x, y) in [(400,300,24,213), (200,100,24,38), (32,100,8,38), (32,300,8,213)] {
            let destination = Layer(kind: .frame, name: "Destination", x: -50, y: 80, width: Double(width), height: Double(height))
            var page = Artboard(layers: [destination])
            let ids = page.pasteLayers(clipboard.layers, source: clipboard.source, importing: true, selection: [destination.id],
                                       viewport: pasteViewport, mode: .normal)
            let pasted = try XCTUnwrap(page.layers.first { ids.contains($0.id) })
            XCTAssertEqual(pasted.parentID, destination.id)
            XCTAssertEqual(pasted.rect.origin, CGPoint(x: x, y: y))
        }
    }

    func testClippedOverflowAndRotatedNestedFrameKeepLocalPose() throws {
        var source = frame
        source.setAngle(37)
        let icon = Layer(kind: .ellipse, name: "Overflow", x: -32, y: 12, width: 20, height: 16,
                         rotation: 12, parentID: source.id)
        var destination = Layer(kind: .frame, name: "Nested", x: 150, y: 48, width: 100, height: 100, parentID: source.id)
        destination.setAngle(-61)
        for clipped in [false, true] {
            destination.clipsContent = clipped
            var page = Artboard(layers: [source, icon, destination])
            let graph = page.scene
            let ids = page.pasteLayers(graph.branchCopies([icon.id]), source: .init(scene: graph, selection: [icon.id], page: page.id),
                                       importing: false, selection: [destination.id], viewport: pasteViewport, mode: .normal)
            let pasted = try XCTUnwrap(page.layers.first { ids.contains($0.id) })
            XCTAssertEqual(pasted.x, icon.x, accuracy: 0.000001)
            XCTAssertEqual(pasted.y, icon.y, accuracy: 0.000001)
            XCTAssertEqual(pasted.angle, icon.angle, accuracy: 0.000001)
        }
    }

    func testMultiPasteCyclesSourceFramesAndKeepsSurplusTogether() throws {
        let a = frame
        let b = Layer(kind: .frame, name: "B", x: 240, y: 120, width: 200, height: 140)
        let red = Layer(kind: .rectangle, name: "Red", x: 14, y: 18, width: 8, height: 8, parentID: a.id)
        let yellow = Layer(kind: .rectangle, name: "Yellow", x: 30, y: 18, width: 8, height: 8, parentID: a.id)
        let blue = Layer(kind: .rectangle, name: "Blue", x: 19, y: 22, width: 8, height: 8, parentID: b.id)
        let original = Artboard(layers: [a, red, yellow, b, blue])
        let roots: Set<UUID> = [red.id, yellow.id, blue.id]
        let source = LayerPasteSource(scene: original.scene, selection: roots, page: original.id)
        for count in [1, 2, 3, 4] {
            let frames = (0..<count).map { i in Layer(kind: .frame, name: "Slide", x: Double(210*i), y: 0, width: 200, height: 140) }
            var page = Artboard(layers: frames)
            _ = page.pasteLayers(original.scene.branchCopies(roots), source: source, importing: true,
                                 selection: Set(frames.map(\.id)), viewport: pasteViewport, mode: .normal)
            for (index, target) in frames.enumerated() {
                let children = page.scene.children[target.id] ?? []
                XCTAssertEqual(children.map(\.name), count == 1 ? ["Red","Yellow","Blue"] : (index.isMultiple(of: 2) ? ["Red","Yellow"] : ["Blue"]))
                if children.count >= 2 { XCTAssertEqual(children[1].x - children[0].x, 16) }
            }
            XCTAssertTrue(Artboard.validLayers(page.layers))
        }
    }

    func testCursorOverSelectionAndAutoLayoutChooseDifferentParents() throws {
        var stack = frame
        stack.stack = StackLayout(axis: .horizontal, gap: 8, padding: 10)
        let anchor = Layer(kind: .rectangle, name: "Anchor", x: 10, y: 10, width: 25, height: 20, parentID: stack.id)
        let next = Layer(kind: .rectangle, name: "Next", x: 43, y: 10, width: 25, height: 20, parentID: stack.id)
        let icon = Layer(kind: .ellipse, name: "Copy", x: 500, y: 8, width: 10, height: 10)
        var page = Artboard(layers: [stack, anchor, next])
        func paste(_ mode: LayerPasteMode, _ selection: Set<UUID>) throws -> Layer {
            let ids = page.pasteLayers([icon], source: nil, importing: true, selection: selection, viewport: pasteViewport, mode: mode)
            return try XCTUnwrap(page.layers.first { ids.contains($0.id) })
        }
        let child = try paste(.normal, [anchor.id])
        XCTAssertEqual(page.scene.children[stack.id]?.map(\.id), [anchor.id, child.id, next.id])
        XCTAssertEqual(child.x, 43)
        let p = CGPoint(x: -50, y: 100)
        let cursor = try paste(.here(p), [stack.id])
        XCTAssertNil(cursor.parentID)
        XCTAssertEqual(cursor.rect.origin, p)
        let over = try paste(.overSelection, [stack.id])
        XCTAssertNil(over.parentID)
        XCTAssertEqual(over.rect.origin, stack.rect.origin)
    }

    func testDeselectPasteUsesOriginalParentWhileVisibleAndViewportWhenFar() throws {
        let original = nestedPage(), label = original.layers[2]
        let graph = original.scene
        let source = LayerPasteSource(scene: graph, selection: [label.id], page: original.id)
        for selected in [Set<UUID>(), Set([frame.id])] {
            var page = original
            let farView = CGRect(x: 10000, y: 9000, width: 500, height: 400)
            let ids = page.pasteLayers(graph.branchCopies([label.id]), source: source, importing: false,
                                       selection: selected, viewport: farView, mode: .normal)
            let pasted = try XCTUnwrap(page.layers.first { ids.contains($0.id) })
            XCTAssertNil(pasted.parentID)
            XCTAssertEqual(pasted.rect.midX, farView.midX)
            XCTAssertEqual(pasted.rect.midY, farView.midY)
        }
        var page = original
        let ids = page.pasteLayers(graph.branchCopies([label.id]), source: source, importing: false,
                                   selection: [], viewport: pasteViewport, mode: .normal)
        let pasted = try XCTUnwrap(page.layers.first { ids.contains($0.id) })
        XCTAssertEqual(pasted.parentID, label.parentID)
        XCTAssertEqual(pasted.rect, label.rect)
    }
}
