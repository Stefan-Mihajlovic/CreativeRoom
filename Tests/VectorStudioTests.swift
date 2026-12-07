import XCTest
import UniformTypeIdentifiers
@testable import CreativeRoom

final class VectorStudioTests: XCTestCase {
    func testVectorNativeFormatAndLegacyFiles() throws {
        let design = DesignWorkspace.vector.newDocument()
        XCTAssertEqual(design.nativeType,.creativeVector)
        XCTAssertTrue(Design.readableContentTypes.contains(.creativeVector))
        XCTAssertTrue(ProjectLibrary.supports(URL(fileURLWithPath:"/tmp/test.crvector")))
        XCTAssertEqual(ProjectLibrary.workspace(of:URL(fileURLWithPath:"/tmp/test.crvector")),.vector)
        XCTAssertEqual(try Design.decode(JSONEncoder().encode(design)).workspace,.vector)
    }
    func testOffsetInsetAndOutsetGeometryWithoutChangingOriginal() throws {
        let layer = Layer(kind:.rectangle,name:"Square",x:10,y:10,width:100,height:100)
        let page = Artboard(layers:[layer])
        var options = VectorStudioOptions(); options.amount = 10
        let expanded = try VectorStudioOperation.offset.apply(to:page,selection:[layer.id],options:options)
        XCTAssertEqual(expanded.page.layers[0],layer)
        let result = try XCTUnwrap(expanded.page.scene.byID[expanded.selection.first!])
        XCTAssertEqual(result.pathInPage().bounds.minX,0,accuracy:0.1)
        XCTAssertEqual(result.pathInPage().bounds.width,120,accuracy:0.1)
        options.amount = -10
        let inset = try VectorStudioOperation.offset.apply(to:page,selection:[layer.id],options:options)
        XCTAssertEqual(inset.page.scene.byID[inset.selection.first!]!.pathInPage().bounds.width,80,accuracy:0.1)
        options.amount = -100
        XCTAssertThrowsError(try VectorStudioOperation.offset.apply(to:page,selection:[layer.id],options:options))
    }
    func testRepeatNestedArtworkRemapsChildrenAndPreservesParent() throws {
        let parent = Layer(kind:.frame,name:"Artboard",x:300,y:100,width:800,height:800)
        let group = Layer(kind:.frame,name:"Group",x:20,y:30,width:40,height:40,parentID:parent.id)
        let child = Layer(kind:.ellipse,name:"Dot",x:10,y:10,width:20,height:20,parentID:group.id)
        let page = Artboard(layers:[parent,group,child])
        var options = VectorStudioOptions(); options.count = 3; options.x = 100; options.y = 0
        let result = try VectorStudioOperation.linear.apply(to:page,selection:[group.id],options:options)
        XCTAssertEqual(result.selection.count,3)
        XCTAssertEqual(result.page.layers.count,7)
        let groups = result.page.layers.filter { result.selection.contains($0.id) }.sorted { $0.x < $1.x }
        XCTAssertEqual(groups.map(\.x),[20,120,220])
        XCTAssertTrue(groups.allSatisfy { $0.parentID == parent.id })
        for copy in groups { XCTAssertEqual(result.page.layers.filter { $0.parentID == copy.id }.count,1) }
    }
    func testDivideProducesSeparateNonoverlappingRegions() throws {
        let a = Layer(kind:.rectangle,name:"A",x:0,y:0,width:100,height:100)
        let b = Layer(kind:.rectangle,name:"B",x:50,y:0,width:100,height:100)
        let result = try VectorStudioOperation.divide.apply(to:Artboard(layers:[a,b]),selection:[a.id,b.id],options:.init())
        XCTAssertEqual(result.selection.count,3)
        XCTAssertEqual(result.page.layers.map { $0.path().bounds.width }.sorted(),[50,50,50])
    }
    func testBlendInterpolatesGeometryAndKeepsEndpoints() throws {
        let a = Layer(kind:.rectangle,name:"A",x:0,y:0,width:20,height:20,fill:"FF0000")
        let b = Layer(kind:.rectangle,name:"B",x:100,y:0,width:40,height:40,fill:"0000FF")
        var options = VectorStudioOptions(); options.count = 1
        let result = try VectorStudioOperation.blend.apply(to:Artboard(layers:[a,b]),selection:[a.id,b.id],options:options)
        let middle = result.page.layers.last!
        XCTAssertEqual(middle.path().bounds.minX,50,accuracy:0.01)
        XCTAssertEqual(middle.path().bounds.width,30,accuracy:0.01)
        XCTAssertEqual(result.page.layers.prefix(2),[a,b])
    }
    func testJoinAndReverseKeepCurveHandles() throws {
        let a = Layer(kind:.line,name:"A",x:0,y:0,width:40,height:1)
        let b = Layer(kind:.line,name:"B",x:60,y:0,width:40,height:1)
        let result = try VectorStudioOperation.join.apply(to:Artboard(layers:[a,b]),selection:[a.id,b.id],options:.init())
        XCTAssertEqual(result.page.layers.count,1)
        XCTAssertEqual(result.page.layers[0].contours?.count,1)
        let reversed = try VectorStudioOperation.reverse.apply(to:result.page,selection:result.selection,options:.init())
        XCTAssertEqual(reversed.page.layers[0].contours?.first?.start.x,1)
        var design = Design(); design.boards = [reversed.page]
        let data = try JSONEncoder().encode(design)
        XCTAssertNoThrow(try Design.decode(data))
    }
    func testSimplifyToleranceAndGuardedInputs() throws {
        let points = (0...100).map { CGPoint(x:Double($0),y:0) }
        XCTAssertEqual(VectorStudioOperation.simplified(points,tolerance:0.1,closed:false),[points.first!,points.last!])
        let square = Layer(kind:.rectangle,name:"A",x:0,y:0,width:100,height:100,locked:true)
        XCTAssertThrowsError(try VectorStudioOperation.smooth.apply(to:Artboard(layers:[square]),selection:[square.id],options:.init()))
        var options = VectorStudioOptions(); options.amount = .infinity
        XCTAssertThrowsError(try VectorStudioOperation.offset.apply(to:Artboard(layers:[square]),selection:[square.id],options:options))
    }
}

extension VectorStudioTests {
    func testCompoundPathKeepsHoleAfterSaveAndExport() throws {
        let outer = Layer(kind:.rectangle,name:"Outer",x:0,y:0,width:100,height:100)
        let inner = Layer(kind:.rectangle,name:"Inner",x:25,y:25,width:50,height:50)
        let result = try VectorStudioOperation.compound.apply(to:Artboard(layers:[outer,inner]),selection:[outer.id,inner.id],options:.init())
        let path = result.page.layers[0].path().cgPath
        XCTAssertTrue(path.contains(CGPoint(x:10,y:10)))
        XCTAssertFalse(path.contains(CGPoint(x:50,y:50)))
        var design = DesignWorkspace.vector.newDocument(); design.boards = [result.page]
        let reopened = try Design.decode(design.encoded())
        XCTAssertFalse(reopened.boards[0].layers[0].path().cgPath.contains(CGPoint(x:50,y:50)))
        XCTAssertNoThrow(try SVGExport.data(for:reopened.boards[0]))
    }
    func testTypeAlongPathRespectsRotatedParentAndKeepsSource() throws {
        var parent = Layer(kind:.frame,name:"Artboard",x:300,y:200,width:500,height:500)
        parent.rotation = 25
        var text = Layer(kind:.text,name:"Title",x:10,y:20,width:150,height:50,parentID:parent.id)
        text.text = "Hello"; text.fontSize = 24
        let line = Layer(kind:.line,name:"Baseline",x:30,y:150,width:400,height:1,parentID:parent.id)
        let page = Artboard(layers:[parent,text,line])
        var options = VectorStudioOptions(); options.amount = 0
        let result = try VectorStudioOperation.typeOnPath.apply(to:page,selection:[text.id,line.id],options:options)
        XCTAssertEqual(Array(result.page.layers.prefix(3)),page.layers)
        let outlined = try XCTUnwrap(result.page.layers.last)
        XCTAssertEqual(outlined.parentID,parent.id)
        XCTAssertEqual(outlined.kind,.pen)
        XCTAssertGreaterThan(outlined.contours?.count ?? 0,4)
        // Transform the output back into the artboard. Glyphs should sit on its baseline.
        let placed = try XCTUnwrap(result.page.scene.byID[outlined.id])
        var inverse = placed.parentToPage.inverted()
        let bounds = placed.pathInPage().cgPath.copy(using:&inverse)!.boundingBoxOfPath
        XCTAssertGreaterThan(bounds.minX,29)
        XCTAssertLessThan(bounds.minX,40)
        XCTAssertGreaterThan(bounds.minY,115)
        XCTAssertLessThan(bounds.maxY,155)
        var longText = text; longText.text = String(repeating:"Hello ",count:30)
        XCTAssertThrowsError(try VectorStudioOperation.typeOnPath.apply(to:Artboard(layers:[parent,longText,line]),selection:[text.id,line.id],options:options))
    }
    func testArcLengthSamplerNeverBridgesSeparateContours() {
        let path = CGMutablePath(); path.move(to:.zero); path.addLine(to:CGPoint(x:100,y:0)); path.addLine(to:CGPoint(x:100,y:100))
        let sampler = VectorPathSampler(path)!
        XCTAssertEqual(sampler.length,200,accuracy:0.001)
        XCTAssertEqual(sampler.frame(at:150).point,CGPoint(x:100,y:50))
        XCTAssertEqual(sampler.frame(at:150).tangent,CGPoint(x:0,y:1))
        path.move(to:CGPoint(x:300,y:0)); path.addLine(to:CGPoint(x:400,y:0))
        XCTAssertNil(VectorPathSampler(path))
    }
    func testTraceCreatesEditableContoursAndPreservesRaster() throws {
        let dark = Layer(kind:.rectangle,name:"Ink",x:32,y:32,width:64,height:64,fill:"000000")
        let fixture = try BoardRenderer.png(Artboard(width:128,height:128,background:"FFFFFF",layers:[dark]))
        var image = Layer(kind:.image,name:"Raster",x:200,y:100,width:128,height:128)
        image.imageData = fixture
        var options = VectorStudioOptions(); options.amount = 1
        let result = try VectorStudioOperation.trace.apply(to:Artboard(layers:[image]),selection:[image.id],options:options)
        XCTAssertEqual(result.page.layers.first,image)
        let traced = result.page.layers.last!
        XCTAssertEqual(traced.kind,.pen)
        XCTAssertFalse(traced.contours?.isEmpty ?? true)
        XCTAssertTrue(traced.path().cgPath.contains(CGPoint(x:264,y:164)))
        XCTAssertFalse(traced.path().cgPath.contains(CGPoint(x:205,y:105)))
    }
    @MainActor func testVectorOperationUndoRedoAndNativeFileRoundTrip() throws {
        let doc = RoomDocument(); doc.undoManager = UndoManager()
        var original = DesignWorkspace.vector.newDocument()
        let shape = Layer(kind:.rectangle,name:"Tile",x:30,y:40,width:50,height:50)
        original.boards[0].layers = [shape]; doc.replace(with:original)
        doc.undoManager?.removeAllActions()
        var changed = original
        changed.boards[0] = try VectorStudioOperation.grid.apply(to:original.boards[0],selection:[shape.id],options:.init()).page
        doc.undoManager?.beginUndoGrouping(); doc.replace(with:changed); doc.undoManager?.endUndoGrouping()
        doc.undoManager?.undo(); XCTAssertEqual(doc.design,original)
        doc.undoManager?.redo(); XCTAssertEqual(doc.design,changed)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".crvector")
        defer { try? FileManager.default.removeItem(at:url) }
        try doc.data(ofType:UTType.creativeVector.identifier).write(to:url)
        let reopened = RoomDocument(); try reopened.read(from:url,ofType:UTType.creativeVector.identifier)
        XCTAssertEqual(reopened.design.workspace,.vector)
        XCTAssertEqual(reopened.design.boards[0],changed.boards[0])
    }
}
