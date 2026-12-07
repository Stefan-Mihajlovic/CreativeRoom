import XCTest
@testable import CreativeRoom

final class SelectionToolsTests: XCTestCase {
    func testLockedLayerInContextMenuButNotPointerHit() {
        let layer = Layer(kind:.rectangle,name:"Locked",x:0,y:0,width:100,height:100,locked:true)
        let scene = Artboard(layers:[layer]).scene
        XCTAssertNil(scene.hit(at:CGPoint(x:50,y:50),tolerance:0))
        XCTAssertEqual(scene.layersUnderPointer(at:CGPoint(x:50,y:50),tolerance:0,title:nil).map(\.id),[layer.id])
    }
    func testScaleTransformsNestedContentAndAppearanceOnce() {
        let root = Layer(kind:.frame,name:"Frame",x:100,y:50,width:200,height:100)
        let child = Layer(kind:.text,name:"Text",x:20,y:10,width:100,height:20,fontSize:12,parentID:root.id)
        var page = Artboard(layers:[root,child])
        page.resizeSelection([root.id,child.id],from:root.rect,to:CGRect(x:100,y:50,width:400,height:200),scaleContents:true)
        XCTAssertEqual(page.layers[0].x,100)
        XCTAssertEqual(page.layers[1].x,40)
        XCTAssertEqual(page.layers[1].fontSize,24)
        XCTAssertEqual(page.layers[1].width,200)
    }
    func testResizeMultipleRootsKeepsProportionsAndGap() {
        let a = Layer(kind:.rectangle,name:"A",x:0,y:0,width:20,height:20)
        let b = Layer(kind:.rectangle,name:"B",x:40,y:0,width:20,height:20)
        var page = Artboard(layers:[a,b])
        page.resizeSelection([a.id,b.id],from:CGRect(x:0,y:0,width:60,height:20),to:CGRect(x:0,y:0,width:120,height:40),scaleContents:false)
        XCTAssertEqual(page.layers[1].x,80)
        XCTAssertEqual(page.layers[0].width,40)
    }
    func testSmartReorderKeepsHierarchyOrder() throws {
        let layers = (0..<3).map { Layer(kind:.rectangle,name:"\($0)",x:Double($0)*40,y:0,width:20,height:20) }
        let page = Artboard(layers:layers)
        let smart = try XCTUnwrap(SmartSelection(Set(layers.map(\.id)),scene:page.scene))
        let result = smart.reordered(layers[0].id,toward:CGPoint(x:90,y:10),in:page)
        XCTAssertEqual(result.layers.map(\.id),layers.map(\.id))
        XCTAssertEqual(result.layers.map(\.x),[80,0,40])
    }
    func testSelectSameFillIgnoresStopIdentityAndLockedLayers() {
        let a = Layer(kind:.rectangle,name:"A",x:0,y:0,width:20,height:20,fill:"AABBCC")
        var b = a; b.id = UUID()
        var locked = b; locked.id = UUID(); locked.locked = true
        let scene = Artboard(layers:[a,b,locked]).scene
        XCTAssertEqual(scene.selectingSame(.fill,as:[a.id]),[a.id,b.id])
        XCTAssertEqual(scene.invertedSelection([a.id]),[b.id])
    }
    func testMeasurementFacingEdgesAndContainedMargins() {
        let a = CGRect(x:0,y:0,width:20,height:20)
        let b = CGRect(x:50,y:0,width:20,height:20)
        XCTAssertEqual(SelectionMeasurement.guides(from:a,to:b).map(\.gap),[30])
        XCTAssertEqual(SelectionMeasurement.guides(from:CGRect(x:10,y:10,width:10,height:10),to:CGRect(x:0,y:0,width:40,height:40)).map(\.gap),[10,20,10,20])
    }
}
