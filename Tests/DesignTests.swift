import XCTest
@testable import CreativeRoom

final class DesignTests: XCTestCase {
    func testCanvasThemeDefaultAndCustomColorsSurviveReopening() throws {
        var design = Design()
        let legacy = try Design.decode(design.encoded()).boards[0]
        XCTAssertNil(legacy.customCanvasBackground)
        XCTAssertEqual(legacy.canvasBackground(dark: false), "F7F7F9")
        XCTAssertEqual(legacy.canvasBackground(dark: true), "29282C")
        XCTAssertEqual(legacy.background, "29282C")
        for (theme, hex) in [(StudioTheme.catppuccin, "1E1E2E"), (.nord, "2E3440"), (.rosePine, "191724"), (.optiFlowz, "000000")] {
            XCTAssertEqual(legacy.canvasBackground(dark: true, theme: theme), hex)
        }

        for hex in ["E6DCFA", "FFFFFF", "29282C"] {
            design.boards[0].background = hex
            design.boards[0].customCanvasBackground = true
            let reopened = try Design.decode(design.encoded()).boards[0]
            XCTAssertEqual(reopened.canvasBackground(dark: false), hex)
            XCTAssertEqual(reopened.canvasBackground(dark: true), hex)
            for theme in StudioTheme.allCases {
                XCTAssertEqual(reopened.canvasBackground(dark: true, theme: theme), hex)
                XCTAssertEqual(reopened.canvasBackground(dark: false, theme: theme), hex)
            }
        }
        design.boards[0].background = "E6DCFA"
        design.boards[0].customCanvasBackground = nil
        let oldCustom = try Design.decode(design.encoded()).boards[0]
        XCTAssertEqual(oldCustom.canvasBackground(dark: false), "E6DCFA")
        XCTAssertEqual(oldCustom.canvasBackground(dark: true), "E6DCFA")
        for theme in StudioTheme.allCases {
            XCTAssertEqual(oldCustom.canvasBackground(dark: true, theme: theme), "E6DCFA")
        }
    }

    func testLocalDocumentRoundTrip() throws {
        var design = Design()
        var pencil = Layer(kind: .pencil, name: "Ink", x: -4, y: 5, width: 150, height: 30)
        pencil.points = [.zero, CGPoint(x: 0.4, y: 1), CGPoint(x: 1, y: 0)]
        pencil.locked = true
        design.boards[0].layers.append(pencil)
        design.boards.append(Artboard(name: "Second"))
        XCTAssertEqual(try Design.decode(design.encoded()), design)
    }

    func testStackLayoutRespondsToResizeAndVisibility() throws {
        var a = Artboard(layout: StackLayout(axis: .horizontal, gap: 12, padding: 20))
        a.layers = [Layer(kind: .rectangle, name: "A", x: 0, y: 0, width: 80, height: 20),
                    Layer(kind: .ellipse, name: "B", x: 0, y: 0, width: 40, height: 20)]
        a.reflow()
        XCTAssertEqual(a.layers.map(\.x), [20,112])
        a.layers[0].width = 100
        a.reflow()
        XCTAssertEqual(a.layers[1].x, 132)
        a.layers[0].visible = false
        a.reflow()
        XCTAssertEqual(a.layers[1].x, 20)
        var d = Design()
        d.boards = [a]
        XCTAssertEqual(try Design.decode(d.encoded()), d)
    }

    func testBundledExampleOpens() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Phase Study", withExtension: "creativeroom"))
        let design = try Design.decode(Data(contentsOf: url))
        XCTAssertGreaterThan(design.boards[0].layers.count, 10)
    }

    func testUnsupportedAndInvalidDocumentsAreRejected() throws {
        var d = Design()
        d.version = 99
        XCTAssertThrowsError(try Design.decode(JSONEncoder().encode(d)))
        XCTAssertThrowsError(try d.encoded())
        d.version = 1
        d.boards[0].width = -1
        XCTAssertThrowsError(try Design.decode(JSONEncoder().encode(d)))
        XCTAssertThrowsError(try d.encoded())
        d.boards = []
        XCTAssertThrowsError(try Design.decode(JSONEncoder().encode(d)))
        XCTAssertThrowsError(try d.encoded())
    }

    func testHitTestingUsesVisibleEditableGeometry() {
        var layer = Layer(kind: .ellipse, name: "Circle", x: 10, y: 10, width: 80, height: 80)
        XCTAssertFalse(layer.contains(CGPoint(x: 11,y: 11), tolerance: 4))
        XCTAssertTrue(layer.contains(CGPoint(x: 50,y: 50), tolerance: 4))
        layer.locked = true
        XCTAssertFalse(layer.contains(CGPoint(x: 50,y: 50), tolerance: 4))
        layer.locked = false
        layer.visible = false
        XCTAssertFalse(layer.contains(CGPoint(x: 50,y: 50), tolerance: 4))
    }

    func testSVGKeepsEditableTextAndEscapesLayerNames() throws {
        var board = Artboard()
        board.layers = [Layer(kind: .text, name: "Words <&>", x: 20, y: 20, width: 200, height: 90,
                              fill: "AA11BB", text: "A & B", fontSize: 24)]
        let xml = try XMLDocument(data: SVGExport.data(for: board))
        let root = try XCTUnwrap(xml.rootElement())
        let group = try XCTUnwrap(root.elements(forName: "g").first)
        XCTAssertEqual(group.elements(forName: "title").first?.stringValue, "Words <&>")
        let clip = try XCTUnwrap(group.elements(forName: "svg").first)
        XCTAssertEqual(clip.elements(forName: "text").first?.stringValue, "A & B")
    }

    func testVerticalTextAlignmentPositionsRenderedLinesInFixedBox() throws {
        let legacy = try JSONDecoder().decode(TypeSettings.self, from: Data(#"{"tracking":0,"lineHeight":0,"alignment":"left"}"#.utf8))
        XCTAssertEqual(legacy.resolvedVerticalAlignment, .center)
        var layer = Layer(kind: .text, name: "Label", x: 10, y: 10, width: 140, height: 100,
                          fill: "000000", text: "Title\nBody", fontSize: 18)
        layer.textResizing = .fixed
        func inkBounds(_ alignment: VerticalTextAlignment?) throws -> ClosedRange<Int> {
            layer.typeSettings = TypeSettings(verticalAlignment: alignment)
            let board = Artboard(width: 160, height: 120, background: "FFFFFF", layers: [layer])
            let image = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(board)))
            var pixel = [Int](repeating: 0, count: image.samplesPerPixel)
            let rows = (0..<image.pixelsHigh).filter { y in
                (0..<image.pixelsWide).contains { x in
                    image.getPixel(&pixel, atX: x, y: y)
                    return pixel[0] < 100
                }
            }
            return try XCTUnwrap(rows.first)...XCTUnwrap(rows.last)
        }
        let top = try inkBounds(.top), center = try inkBounds(nil), bottom = try inkBounds(.bottom)
        XCTAssertEqual(try inkBounds(.center), center)
        XCTAssertGreaterThan(center.lowerBound - top.lowerBound, 20)
        XCTAssertEqual(Double(bottom.lowerBound - center.lowerBound), Double(center.lowerBound - top.lowerBound), accuracy: 1)
        XCTAssertEqual(Double(center.lowerBound + center.upperBound) / 2, layer.rect.midY, accuracy: 3)
    }

    func testPNGResolutionOrientationAndHiddenLayers() throws {
        var board = Artboard(width: 40, height: 30, background: "FFFFFF")
        board.layers = [Layer(kind: .rectangle, name: "Top", x: 0, y: 0, width: 40, height: 10, fill: "FF0000"),
                        Layer(kind: .rectangle, name: "Hidden", x: 0, y: 0, width: 40, height: 30, fill: "000000", visible: false)]
        let image = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(board)))
        XCTAssertEqual(image.pixelsWide, 40)
        XCTAssertEqual(image.pixelsHigh, 30)
        // Read the encoded sRGB samples. colorAt returns a calibrated NSColor.
        var pixel = [Int](repeating: 0, count: image.samplesPerPixel)
        image.getPixel(&pixel, atX: 5, y: 2)
        XCTAssertEqual(Array(pixel.prefix(3)), [255, 0, 0])
        image.getPixel(&pixel, atX: 5, y: 26)
        XCTAssertEqual(Array(pixel.prefix(3)), [255, 255, 255])
    }
}
