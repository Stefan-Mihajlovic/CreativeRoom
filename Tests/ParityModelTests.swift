import XCTest
import AppKit
@testable import CreativeRoom

final class ParityModelTests: XCTestCase {
    func testAliasesModesAndBindingsRoundTripAndCycleIsAtomic() throws {
        let collection = VariableCollection(name:"Theme")
        var source = DesignVariable(name:"Spacing",value:.number(12),collectionID:collection.id)
        source.modeValues = [collection.modes[1].id:.number(24)]
        var alias = DesignVariable(name:"Card spacing",value:.number(12),aliasID:source.id)
        var layer = Layer(kind:.rectangle,name:"Box",x:0,y:0,width:12,height:20)
        layer.numberVariables = ["width":alias.id]
        var design = Design(); design.boards = [Artboard(layers:[layer])]
        design.variableCollections = [collection]; design.variables = [source,alias]
        try design.resolveVariableBindings()
        XCTAssertEqual(design.boards[0].layers[0].width,12)
        try design.setVariableMode(collection.modes[1].id,collection:collection.id)
        XCTAssertEqual(design.boards[0].layers[0].width,24)
        XCTAssertEqual(try Design.decode(design.encoded()).variables,design.variables)
        let original = design
        alias.aliasID = alias.id
        XCTAssertThrowsError(try design.updateVariable(alias))
        XCTAssertEqual(design.boards,original.boards)
        XCTAssertEqual(design.variables,original.variables)
        try design.updateVariable(source,remove:true)
        XCTAssertEqual(try design.resolvedVariable(alias.id).value,.number(24))
        XCTAssertEqual(design.boards[0].layers[0].width,24)
    }
    func testVariableValidationRejectsBadModesAndTiming() {
        var design = Design()
        design.variables = [DesignVariable(name:"Bad duration",value:.timing(.infinity))]
        XCTAssertFalse(design.hasReadableStructure)
        design.variables = []
        design.variableCollections = [VariableCollection(name:"Empty",modes:[])]
        XCTAssertFalse(design.hasReadableStructure)
    }
    func testBooleanKeepsOperandsAndUpdatesHoleAfterMovement() throws {
        let a = Layer(kind:.rectangle,name:"Outer",x:0,y:0,width:100,height:100)
        let b = Layer(kind:.ellipse,name:"Hole",x:20,y:20,width:60,height:60)
        var page = Artboard(layers:[a,b])
        let group = try PathOperation.subtract.applyLive(to:&page,selection:[a.id,b.id])
        XCTAssertEqual(page.layers.count,3)
        let resolved = try XCTUnwrap(page.scene.byID[group])
        XCTAssertFalse(page.scene.isCanvasContainer(resolved))
        XCTAssertTrue(resolved.pathInPage().contains(CGPoint(x:5,y:5)))
        XCTAssertFalse(resolved.pathInPage().contains(CGPoint(x:50,y:50)))
        XCTAssertNil(page.scene.hit(at:CGPoint(x:50,y:50),tolerance:0))
        let hole = try XCTUnwrap(page.layers.firstIndex(where:{ $0.id == b.id }))
        page.layers[hole].x = 60
        XCTAssertTrue(try XCTUnwrap(page.scene.byID[group]).pathInPage().contains(CGPoint(x:25,y:50)))
        let svg = String(decoding:try SVGExport.data(for:page),as:UTF8.self)
        XCTAssertTrue(svg.contains("<path")); XCTAssertFalse(svg.contains("data:image/png"))
    }
    func testVectorMaskClipsHitTestingAndExportsAsClipPath() throws {
        var root = Layer(kind:.frame,name:"Mask",x:0,y:0,width:100,height:100)
        root.maskMode = .vector; root.frameFill = false
        let mask = Layer(kind:.ellipse,name:"Mask shape",x:25,y:25,width:50,height:50,parentID:root.id)
        let image = Layer(kind:.rectangle,name:"Content",x:0,y:0,width:100,height:100,parentID:root.id)
        let page = Artboard(layers:[root,mask,image])
        XCTAssertFalse(try XCTUnwrap(page.scene.byID[image.id]).hits(CGPoint(x:5,y:5),tolerance:0))
        XCTAssertTrue(try XCTUnwrap(page.scene.byID[image.id]).hits(CGPoint(x:50,y:50),tolerance:0))
        let svg = String(decoding:try SVGExport.data(for:page),as:UTF8.self)
        XCTAssertTrue(svg.contains("clipPath")); XCTAssertFalse(svg.contains("data:image/png"))
    }
    func testRichTextPreservesUnicodeFormattingAndSVGText() throws {
        var text = Layer(kind:.text,name:"Label",x:0,y:0,width:200,height:40)
        let attributed = NSMutableAttributedString(string:"Hi 👋 world",attributes:[.font:NSFont.systemFont(ofSize:14),.foregroundColor:NSColor.red])
        attributed.addAttributes([.font:NSFont.boldSystemFont(ofSize:22),.underlineStyle:1],range:NSRange(location:6,length:5))
        text.readRichText(attributed)
        XCTAssertEqual(text.attributedText.string,"Hi 👋 world")
        XCTAssertEqual((text.attributedText.attribute(.font,at:7,effectiveRange:nil) as? NSFont)?.pointSize,22)
        var design = Design(); design.boards = [Artboard(layers:[text])]
        let decoded = try Design.decode(design.encoded())
        XCTAssertEqual(decoded.boards[0].layers[0].textRuns,text.textRuns)
        let svg = String(decoding:try SVGExport.data(for:design.boards[0]),as:UTF8.self)
        XCTAssertTrue(svg.contains("tspan")); XCTAssertTrue(svg.contains("world")); XCTAssertFalse(svg.contains("data:image/png"))
    }
    func testSmartDeleteAndDuplicateReflowRegularRow() throws {
        let layers = (0..<3).map { Layer(kind:.rectangle,name:"\($0)",x:Double($0)*40,y:0,width:20,height:20) }
        var page = Artboard(layers:layers)
        let smart = try XCTUnwrap(SmartSelection(Set(layers.map(\.id)),scene:page.scene))
        let selection = smart.editing([layers[1].id],duplicate:true,in:&page)
        let copies = selection.subtracting(layers.map(\.id))
        XCTAssertEqual(page.layers.filter { copies.contains($0.id) }.first?.x,80)
        XCTAssertEqual(page.layers.first { $0.id == layers[2].id }?.x,120)
        _ = try XCTUnwrap(SmartSelection(selection,scene:page.scene)).editing(copies,duplicate:false,in:&page)
        XCTAssertEqual(page.layers,layers)
    }
    func testStyleUpdatesPropagateAndDetachKeepsAppearance() {
        var layer = Layer(kind:.rectangle,name:"One",x:0,y:0,width:20,height:20)
        var style = DesignStyle(name:"Brand",kind:.fill,source:layer)
        style.apply(to:&layer)
        var design = Design(); design.boards = [Artboard(layers:[layer])]; design.styles = [style]
        style.source.setFills([LayerPaint("F00000")]); design.updateStyle(style)
        XCTAssertEqual(design.boards[0].layers[0].fillStack.first?.stops.first?.hex,"F00000")
        design.removeStyle(style)
        XCTAssertTrue(design.boards[0].layers[0].styleBindings?.isEmpty == true)
        XCTAssertEqual(design.boards[0].layers[0].fillStack.first?.stops.first?.hex,"F00000")
    }
    func testNestedInstanceSwapRefreshesChildrenAndKeepsExposedText() throws {
        var a = Layer(kind:.frame,name:"A",x:0,y:0,width:100,height:80)
        a.component = ComponentDefinition(name:"A")
        let textA = Layer(kind:.text,name:"Label A",x:0,y:0,width:90,height:20,text:"First",parentID:a.id)
        var b = Layer(kind:.frame,name:"B",x:150,y:0,width:100,height:80)
        b.component = ComponentDefinition(name:"B")
        let textB = Layer(kind:.text,name:"Label B",x:0,y:0,width:90,height:20,text:"Second",parentID:b.id)
        var outer = Layer(kind:.frame,name:"Outer",x:0,y:150,width:200,height:100)
        outer.component = ComponentDefinition(name:"Outer")
        var inner = Layer(kind:.frame,name:"Nested",x:10,y:10,width:100,height:80,parentID:outer.id)
        inner.instanceOf = a.component!.id
        let property = ComponentProperty(name:"Content",kind:.swap,target:inner.id)
        outer.component?.exposed = [property]
        var design = Design(); design.boards = [Artboard(layers:[a,textA,b,textB,outer,inner])]
        design.syncInstances()
        let instance = try XCTUnwrap(design.insertInstance(of:outer.component!.id,on:design.boards[0].id))
        let i = try XCTUnwrap(design.boards[0].layers.firstIndex(where:{ $0.id == instance }))
        design.boards[0].layers[i].componentValues = [property.id:.component(b.component!.id)]
        design.syncInstances()
        let branch = design.boards[0].scene.subtree([instance])
        XCTAssertTrue(branch.contains { $0.layer.text == "Second" })
        XCTAssertFalse(branch.contains { $0.layer.text == "First" })
        let originalIDs = branch.map(\.id)
        design.syncInstances()
        XCTAssertEqual(design.boards[0].scene.subtree([instance]).map(\.id),originalIDs)
        XCTAssertTrue(design.hasReadableStructure)
    }
    func testHistoryRoundTripAndDuplicateLayerIDsAcrossPages() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let archive = VersionArchive(document:UUID(),root:root)
        let layer = Layer(kind:.rectangle,name:"A",x:0,y:0,width:20,height:20)
        var design = Design(); design.boards = [Artboard(layers:[layer]),Artboard(layers:[layer])]
        try archive.save(design,name:"Before")
        XCTAssertEqual(try archive.list().first?.design.boards,design.boards)
        var changed = design; changed.boards[1].layers[0].x = 50
        XCTAssertTrue(VersionArchive.difference(design,changed).contains("1 changed"))
    }
    @MainActor func testPrototypeVariablesRemainLocalAndScrollTargetsMoveIntoView() throws {
        let variable = DesignVariable(name:"Greeting",value:.string("Hello"))
        let frame = Layer(kind:.frame,name:"Screen",x:0,y:0,width:200,height:200)
        var text = Layer(kind:.text,name:"Text",x:10,y:400,width:150,height:30,text:"Hello",parentID:frame.id)
        text.textVariable = variable.id
        var design = Design(); design.boards = [Artboard(layers:[frame,text])]; design.variables = [variable]
        let player = PrototypePlayer()
        player.present(design.boards[0],frame:frame.id,device:.bare,bars:false,pages:design.boards,design:design)
        defer { player.close() }
        var rule = PrototypeInteraction(action:.setVariable)
        rule.variableID = variable.id; rule.stateValue = "Changed"
        player.activate(rule)
        XCTAssertEqual(player.board.layers[1].text,"Changed")
        XCTAssertEqual(design.boards[0].layers[1].text,"Hello")
        rule = PrototypeInteraction(action:.scrollTo,destination:text.id)
        player.activate(rule)
        XCTAssertLessThan(player.board.layers[1].y,200)
        XCTAssertEqual(player.page(containing:frame.id)?.layers[1].y,400)
    }
    func testGuideSnappingResizesOnlyTheMatchingAxis() {
        let box = CGRect(x:0,y:0,width:20,height:20)
        let guide = CanvasGuide(horizontal:false,position:50)
        let result = ResizeHandle.bottomRight.resolve(box,delta:CGPoint(x:28,y:12),targets:[],scale:1,proportional:false,fromCenter:false,canvasGuides:[guide])
        XCTAssertEqual(result.rect.width,50)
        XCTAssertEqual(result.rect.height,32)
    }
    func testSmartMarkedResizeReflowsAndMultipleMarkedItemsMoveTogether() throws {
        let layers = (0..<4).map { Layer(kind:.rectangle,name:"\($0)",x:Double($0)*40,y:0,width:20,height:20) }
        let page = Artboard(layers:layers)
        let smart = try XCTUnwrap(SmartSelection(Set(layers.map(\.id)),scene:page.scene))
        let moved = smart.reordered(layers[0].id,toward:CGPoint(x:130,y:10),in:page,marked:[layers[0].id,layers[1].id])
        XCTAssertEqual(moved.layers.map(\.x),[80,120,0,40])
        var resized = page
        resized.layers[1].width = 50
        smart.reflow(&resized)
        XCTAssertEqual(resized.layers.map(\.x),[0,40,110,150])
    }
    func testAlphaMaskCompositesOpacityInRenderer() throws {
        var root = Layer(kind:.frame,name:"Mask",x:0,y:0,width:100,height:100)
        root.frameFill = false; root.maskMode = .alpha; root.clipsContent = true
        let mask = Layer(kind:.rectangle,name:"Mask alpha",x:0,y:0,width:50,height:100,fill:"FFFFFF",opacity:0.5,parentID:root.id)
        let content = Layer(kind:.rectangle,name:"Red",x:0,y:0,width:100,height:100,fill:"FF0000",parentID:root.id)
        let page = Artboard(width:100,height:100,background:"FFFFFF",transparent:true,layers:[root,mask,content])
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data:BoardRenderer.png(page)))
        let left = try XCTUnwrap(bitmap.colorAt(x:25,y:50)?.usingColorSpace(.deviceRGB))
        let right = try XCTUnwrap(bitmap.colorAt(x:75,y:50)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(left.redComponent,0.95)
        XCTAssertEqual(left.alphaComponent,0.5,accuracy:0.02)
        XCTAssertEqual(right.alphaComponent,0,accuracy:0.02)
    }
    @MainActor func testNewDocumentPropertiesParticipateInUndoRedo() throws {
        let document = RoomDocument()
        document.undoManager = UndoManager()
        let original = document.design
        var changed = original
        changed.variableCollections = [VariableCollection(name:"Theme")]
        changed.boards[0].guides = [CanvasGuide(horizontal:true,position:80)]
        changed.styles = [DesignStyle(name:"Brand",kind:.fill,source:Layer(kind:.rectangle,name:"Color",x:0,y:0,width:20,height:20))]
        document.undoManager?.beginUndoGrouping(); document.replace(with:changed); document.undoManager?.endUndoGrouping()
        document.undoManager?.undo(); XCTAssertEqual(document.design,original)
        document.undoManager?.redo(); XCTAssertEqual(document.design,changed)
    }

}
