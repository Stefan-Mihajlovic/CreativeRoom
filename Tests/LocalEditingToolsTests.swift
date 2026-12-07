import XCTest
import AppKit
@testable import CreativeRoom

final class LocalEditingToolsTests: XCTestCase {
    func testInspectorArithmeticAndRelativeDeltas() {
        XCTAssertEqual(InspectorArithmetic.value(" 640 − 2 × (12,5 + 3) "), 609)
        XCTAssertEqual(InspectorArithmetic.value("1280/3"), 1280.0/3)
        XCTAssertEqual(InspectorArithmetic.relativeDelta("+2"), 2)
        XCTAssertEqual(InspectorArithmetic.relativeDelta("-=1,5"), -1.5)
        XCTAssertNil(InspectorArithmetic.relativeDelta("-24"))
        for value in ["1/0","12 px + two","((2)","3 4",""] { XCTAssertNil(InspectorArithmetic.value(value)) }
    }

    @MainActor func testFindReplacePreservesRunsAndPasteDoesNotChangeContent() throws {
        var doc = DesignWorkspace.slides.newDocument()
        var text = doc.boards[0].layers[1]
        text.text = "🐱 old / OLD"
        text.fontName = "Helvetica"
        text.textRuns = [TextRun(location: 6, length: 3, fontName: "Helvetica-Bold", size: 26, color: "EE2244")]
        doc.boards[0].layers[1] = text
        let hits = doc.textMatches("old")
        XCTAssertEqual(hits.map(\.range.location), [3,9])
        doc.editDocumentText { _, layer in layer.replaceText("old", with: "newer") }
        text = doc.boards[0].layers[1]
        XCTAssertEqual(text.text, "🐱 newer / newer")
        XCTAssertEqual((text.attributedText.attribute(.foregroundColor, at: 8, effectiveRange: nil) as? NSColor)?.hex, "EE2244")
        var source = text
        source.typeSettings = TypeSettings(tracking: 2, lineHeightPercent: 135)
        source.fill = "FFFFFF"
        CopiedProperties.apply([.line, .spacing], from: source, to: &text)
        XCTAssertEqual(text.typography.lineHeightPercent, 135)
        XCTAssertEqual(text.typography.tracking, 2)
        XCTAssertEqual(text.text, "🐱 newer / newer")
        XCTAssertNotEqual(text.fill, source.fill)
        text.replaceFontFamily("Helvetica", with: "Times New Roman")
        XCTAssertTrue(text.usedFontFamilies.contains("Times New Roman"))
        let font = try XCTUnwrap(text.attributedText.attribute(.font, at: 8, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
    }

    @MainActor func testSlideNumbersReorderingSubsetNotesAndRestore() throws {
        var doc = DesignWorkspace.slides.newDocument()
        let first = doc.boards[0].slides[0].id, second = doc.boards[0].addSlide()
        var label = doc.boards[0].layers[1]
        label.id = UUID(); label.isSlideNumber = true
        doc.boards[0].layers.append(label)
        doc.boards[0].layers[0].speakerNotes = "Discuss the original diagram"
        doc.moveSlides([second], before: first, on: doc.boards[0].id)
        XCTAssertEqual(doc.boards[0].slides.map(\.id), [second,first])
        XCTAssertEqual(doc.boards[0].layers.first { $0.id == label.id }?.text, "02 / 02")
        let subset = doc.exportingSlides([first])
        XCTAssertEqual(subset.boards[0].layers.first { $0.id == label.id }?.text, "01 / 01")
        XCTAssertEqual(try Design.decode(subset.encoded()).boards[0].slides[0].speakerNotes, "Discuss the original diagram")
        let saved = doc.boards[0]
        let remove = Set(saved.scene.subtree([first]).map(\.id))
        doc.boards[0].layers.removeAll { remove.contains($0.id) }
        doc.boards[0].layers[0].name = "Keep this change"
        try doc.restoreLayer(first, from: saved)
        XCTAssertEqual(doc.boards[0].slides.first { $0.id == second }?.name, "Keep this change")
        XCTAssertEqual(doc.boards[0].layers.first { $0.id == label.id }?.text, "02 / 02")
        XCTAssertTrue(doc.hasReadableStructure)
    }

    func testCanvasLayoutHandlesRespectCoordinatesAndReflow() throws {
        var art = DesignWorkspace.slides.newDocument().boards[0]
        let id = art.layers[0].id
        art.layers[0].stack = StackLayout(gap: 16, padding: 20)
        art.reflow()
        let handles = CanvasStackSpacing.handles([id], scene: art.scene, scale: 0.55)
        let gap = try XCTUnwrap(handles.first { $0.property == .gap })
        let previous = art.layers[2].y
        gap.apply(dx: 0, dy: 7.2, to: &art)
        XCTAssertEqual(art.layers[0].stack?.gap, 23)
        XCTAssertEqual(art.layers[2].y, previous + 7)
        let bottom = try XCTUnwrap(handles.first { $0.property == .bottom })
        bottom.apply(dx: 0, dy: -10, to: &art)
        XCTAssertEqual(art.layers[0].stack?.bottom, 30)
    }

    @MainActor func testEditablePowerPointPackageContainsNativeTextAndShape() async throws {
        var doc = DesignWorkspace.slides.newDocument()
        doc.boards[0].layers[1].text = "Prvi & drugi\nČetvrti"
        doc.boards[0].layers.append(Layer(kind: .ellipse, name: "Diagram", x: 300, y: 310, width: 60, height: 40, fill: "4488CC", parentID: doc.boards[0].slides[0].id))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        defer { try? FileManager.default.removeItem(at: file) }
        try await SlideExport.write(doc, format: .pptx, to: file)
        let unzip = Process(), pipe = Pipe()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", file.path, "ppt/slides/slide1.xml"]
        unzip.standardOutput = pipe
        try unzip.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        unzip.waitUntilExit()
        let xml = try XMLDocument(data: data)
        XCTAssertTrue(xml.xmlString.contains("Prvi &amp; drugi"))
        XCTAssertTrue(xml.xmlString.contains("Četvrti"))
        XCTAssertTrue(xml.xmlString.contains("prst=\"ellipse\""))
        XCTAssertTrue(xml.xmlString.contains("txBox=\"1\""))
    }
}

extension LocalEditingToolsTests {
    @MainActor func testTightLeadingMovesWholeGlyphsCloserWithoutCuttingThem() throws {
        // Separate the two words horizontally so their ink can be measured independently.
        func ink(_ percent: Double?, _ size: Double) throws -> [ClosedRange<Int>] {
            var layer = Layer(kind: .text, name: "Naslov", x: 20, y: 80, width: 640, height: 190,
                              fill: "231B20", text: "Pgj\n                Pgj", fontSize: size, bold: true)
            layer.fontName = "HelveticaNeue-Bold"
            layer.textResizing = .fixed
            if let percent { layer.typeSettings = TypeSettings(lineHeightPercent: percent) }
            let art = Artboard(width: 700, height: 350, transparent: true, layers: [layer])
            let image = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(art)))
            let split = 20 + Int(size * 3)
            return try [0..<split, split..<700].map { xs in
                let ys = (0..<350).filter { y in xs.contains { x in (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 } }
                return try XCTUnwrap(ys.first)...XCTUnwrap(ys.last)
            }
        }
        for (size, percent) in [(78.0, 52.8), (32, 66.2)] {
            let auto = try ink(nil, size), tight = try ink(percent, size)
            for i in 0...1 { XCTAssertEqual(tight[i].count, auto[i].count, accuracy: 2) }
            let advance = abs(tight[0].lowerBound - tight[1].lowerBound)
            XCTAssertEqual(Double(advance), size * percent / 100, accuracy: 3)
        }
    }
}
