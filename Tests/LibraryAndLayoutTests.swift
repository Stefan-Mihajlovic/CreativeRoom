import XCTest
@testable import CreativeRoom

final class LibraryAndLayoutTests: XCTestCase {
    func testProjectsPersistAndNamesCannotOverwriteOrEscape() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:base) }
        let library = ProjectLibrary(root:base)
        let folder = try library.createProject("Identity")
        let file = try library.createDesign("Button",in:folder)
        let before = try Data(contentsOf:file)
        XCTAssertThrowsError(try library.createDesign("Button",in:folder))
        XCTAssertThrowsError(try library.createProject("Identity"))
        XCTAssertThrowsError(try library.createProject("../outside"))
        XCTAssertEqual(try Data(contentsOf:file),before)
        XCTAssertEqual(try ProjectLibrary(root:base).files(in:folder).map { $0.resolvingSymlinksInPath() },[file.resolvingSymlinksInPath()])
        XCTAssertEqual(try Design.decode(before).boards.count,1)
    }

    func testTemplateCreatesIndependentDraftsIncludingCurrentEdits() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ProjectLibrary(root: root)
        let project = try library.createProject("Originals")
        let source = try library.createDesign("Poster", in: project)
        let original = try Data(contentsOf: source)
        var edited = try Design.decode(original)
        edited.boards[0].name = "New layout"

        let first = try library.makeDesign(fromTemplate: source)
        let second = try library.makeDesign(fromTemplate: source, currentDesign: edited)
        XCTAssertEqual(first.deletingLastPathComponent().lastPathComponent, "Drafts")
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: first), original)
        XCTAssertEqual(try Design.decode(Data(contentsOf: second)), edited)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testInstancesAcrossPagesFollowMasterAndPreserveOverrideWhenSwitchingVariant() throws {
        var doc = Design()
        let frame = Layer(kind:.frame,name:"Button",x:10,y:16,width:120,height:40)
        let text = Layer(kind:.text,name:"Label",x:8,y:6,width:90,height:26,text:"Buy",parentID:frame.id)
        doc.boards[0].layers = [frame,text]
        _ = try XCTUnwrap(doc.boards[0].defineComponent([frame.id]))
        let def = try XCTUnwrap(doc.mainComponents.first?.component)
        doc.boards.append(Artboard(name:"Checkout"))
        let instance = try XCTUnwrap(doc.insertInstance(of:def.id,on:doc.boards[1].id))
        let original = doc.boards[1]
        let label = try XCTUnwrap(original.layers.firstIndex { $0.parentID == instance })
        let labelID = original.layers[label].id
        doc.boards[1].layers[label].text = "Pay now"
        doc.boards[1].noteOverrides(from:original)
        doc.boards[0].layers[1].fill = "FFC400"
        doc.syncInstances()
        XCTAssertEqual(doc.boards[1].scene.byID[labelID]?.layer.text,"Pay now")
        XCTAssertEqual(doc.boards[1].scene.byID[labelID]?.layer.fill,"FFC400")
        let variant = try XCTUnwrap(doc.boards[0].addVariant(to:frame.id))
        let source = try XCTUnwrap(doc.boards[0].scene.byID[variant]?.layer)
        let index = try XCTUnwrap(doc.boards[1].layers.firstIndex { $0.id == instance })
        doc.boards[1].layers[index].instanceOf = source.component?.id
        doc.syncInstances()
        XCTAssertEqual(doc.boards[1].scene.byID[labelID]?.layer.text,"Pay now")
        let decoded = try Design.decode(doc.encoded())
        XCTAssertEqual(decoded.boards,doc.boards)
        XCTAssertEqual(decoded.version,21)
        doc.boards[1].detach(instance)
        doc.boards[0].layers.removeAll()
        doc.syncInstances()
        XCTAssertNil(doc.boards[1].scene.byID[instance]?.layer.instanceOf)
        XCTAssertEqual(doc.boards[1].scene.byID[labelID]?.layer.text,"Pay now")
    }

    func testGridUsesIndependentGapsExplicitTracksSpansAndFourInsets() throws {
        var layout = StackLayout(axis:.grid,gap:10,padding:0,top:8,right:12,bottom:14,left:20,crossGap:6,columns:3,rows:2)
        layout.columnTracks = [0:GridTrack(mode:.fixed,size:50)]
        let frame = Layer(kind:.frame,name:"Grid",x:0,y:0,width:302,height:128,stack:layout)
        let a = Layer(kind:.rectangle,name:"A",x:0,y:0,width:10,height:10,parentID:frame.id,widthMode:.fill,heightMode:.fill,columnSpan:2)
        let b = Layer(kind:.rectangle,name:"B",x:0,y:0,width:10,height:10,parentID:frame.id,widthMode:.fill,heightMode:.fill,rowSpan:2)
        let c = Layer(kind:.rectangle,name:"C",x:0,y:0,width:10,height:10,parentID:frame.id,widthMode:.fill,heightMode:.fill)
        var page = Artboard(layers:[frame,a,b,c])
        page.reflow()
        XCTAssertEqual(page.layers[1].rect,CGRect(x:20,y:8,width:160,height:50))
        XCTAssertEqual(page.layers[2].rect,CGRect(x:190,y:8,width:100,height:106))
        XCTAssertEqual(page.layers[3].rect,CGRect(x:20,y:64,width:50,height:50))
    }

    func testWrapHugAndOutOfFlowChildren() {
        let stack = StackLayout(axis:.horizontal,gap:10,padding:5,crossGap:4,wrap:true)
        let frame = Layer(kind:.frame,name:"Tags",x:0,y:0,width:110,height:1,stack:stack,heightMode:.hug)
        let a = Layer(kind:.rectangle,name:"A",x:0,y:0,width:60,height:20,parentID:frame.id)
        var b = a; b.id = UUID()
        var overlay = b; overlay.id = UUID(); overlay.absolutePosition = true; overlay.x = 99
        var page = Artboard(layers:[frame,a,b,overlay])
        page.reflow()
        XCTAssertEqual(page.layers[0].height,54)
        XCTAssertEqual(page.layers[2].y,29)
        XCTAssertEqual(page.layers[3].x,99)
        page.layers[0].width = 150
        page.reflow()
        XCTAssertEqual(page.layers[0].height,30)
        XCTAssertEqual(page.layers[2].x,75)
    }

    func testExplicitGridCellIsReservedBeforeAutoPlacement() {
        let frame = Layer(kind:.frame,name:"Grid",x:0,y:0,width:100,height:100,
                          stack:StackLayout(axis:.grid,gap:0,padding:0,columns:2,rows:2))
        let automatic = Layer(kind:.rectangle,name:"Automatic",x:0,y:0,width:10,height:10,parentID:frame.id)
        var pinned = automatic; pinned.id = UUID(); pinned.gridRow = 1; pinned.gridColumn = 1
        var page = Artboard(layers:[automatic,frame,pinned])
        page.reflow()
        XCTAssertEqual(page.layers[0].rect.origin,CGPoint(x:50,y:0))
        XCTAssertEqual(page.layers[2].rect.origin,.zero)
    }

    func testLimitedFillRedistributesToSibling() {
        let parent = Layer(kind:.frame,name:"Row",x:0,y:0,width:200,height:50,stack:StackLayout(axis:.horizontal,gap:0,padding:0))
        let a = Layer(kind:.rectangle,name:"A",x:0,y:0,width:10,height:10,parentID:parent.id,widthMode:.fill,maxWidth:40)
        var b = a; b.id = UUID(); b.maxWidth = nil
        var page = Artboard(layers:[parent,a,b])
        page.reflow()
        XCTAssertEqual(page.layers[1].width,40)
        XCTAssertEqual(page.layers[2].rect,CGRect(x:40,y:0,width:160,height:10))
    }
}
