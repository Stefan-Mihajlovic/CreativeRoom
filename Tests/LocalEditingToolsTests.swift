import XCTest
import PDFKit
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

    @MainActor func testPowerPointExportsEditableNotesWithTheirVisibleSlide() async throws {
        var design = DesignWorkspace.slides.newDocument()
        func frame(_ notes: String?, visible: Bool = true) -> Layer {
            var layer = Layer(kind: .frame, name: "Slide", x: 0, y: 0, width: 160, height: 90, fill: "FFFFFF", visible: visible)
            layer.speakerNotes = notes
            return layer
        }
        let lines = ["  Čuvaj <tekst> & razmake  ", "", "Đak 📝", ""]
        design.boards[0].layers = [frame(lines.joined(separator: "\r\n")), frame("Hidden notes", visible: false), frame(nil)]
        design.boards.append(Artboard(layers: [frame("Treći slajd")]))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("SpeakerNotes.pptx")
        try await SlideExport.write(design, format: .pptx, to: file)
        let attachment = XCTAttachment(contentsOfFile: file)
        attachment.name = file.lastPathComponent
        attachment.lifetime = .keepAlways
        add(attachment)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", file.path, "-d", folder.path]
        try unzip.run()
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)

        func document(_ path: String) throws -> XMLDocument {
            try XMLDocument(contentsOf: folder.appendingPathComponent("ppt/" + path))
        }
        let themeQuery = "//*[substring-after(@Type,'relationships/')='theme']/@Target"
        let slideTheme = try XCTUnwrap(document("slideMasters/_rels/slideMaster1.xml.rels").nodes(forXPath: themeQuery).first?.stringValue)
        let notesTheme = try XCTUnwrap(document("notesMasters/_rels/notesMaster1.xml.rels").nodes(forXPath: themeQuery).first?.stringValue)
        XCTAssertNotEqual(slideTheme, notesTheme)
        XCTAssertNoThrow(try document("notesMasters/" + notesTheme))
        for (number, expected) in [(1, lines), (3, ["Treći slajd"])] {
            let rels = try document("slides/_rels/slide\(number).xml.rels")
            let target = try XCTUnwrap(rels.nodes(forXPath: "//*[@Id='notes']/@Target").first?.stringValue)
            let notes = try document("slides/" + target)
            let paragraphs = try notes.nodes(forXPath: "//p:sp[p:nvSpPr/p:nvPr/p:ph[@type='body']]/p:txBody/a:p")
            XCTAssertEqual(paragraphs.map { $0.stringValue ?? "" }, expected)
            let backLink = try document("notesSlides/_rels/notesSlide\(number).xml.rels")
            XCTAssertEqual(try backLink.nodes(forXPath: "//*[@Id='slide']/@Target").first?.stringValue, "../slides/slide\(number).xml")
        }
        XCTAssertTrue(try document("slides/_rels/slide2.xml.rels").nodes(forXPath: "//*[@Id='notes']").isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("ppt/notesSlides/notesSlide2.xml").path))
    }

    @MainActor func testEditablePowerPointPackageContainsNativeTextAndShape() async throws {
        var doc = DesignWorkspace.slides.newDocument()
        doc.boards[0].layers[1].text = "Prvi & drugi\nČetvrti"
        doc.boards[0].layers.append(Layer(kind: .ellipse, name: "Diagram", x: 300, y: 310, width: 60, height: 40, fill: "4488CC", parentID: doc.boards[0].slides[0].id))
        // A wide photo cropped into a rotated square must retain both its original pixels and its display size.
        let pixels = try BoardRenderer.png(Artboard(width: 80, height: 40, background: "3377AA"))
        var photo = Layer(kind: .rectangle, name: "Photo & crop", x: 150, y: 100, width: 40, height: 40,
                          parentID: doc.boards[0].slides[0].id)
        photo.setFills([LayerPaint(image: pixels)])
        photo.rotation = 30
        doc.boards[0].layers.append(photo)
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
        let picture = try XCTUnwrap(xml.nodes(forXPath: "//p:pic").first as? XMLElement)
        XCTAssertEqual(try picture.nodes(forXPath: "p:nvPicPr/p:cNvPr/@name").first?.stringValue, "Photo & crop")
        let source = try XCTUnwrap(picture.nodes(forXPath: "p:blipFill/a:srcRect").first as? XMLElement)
        XCTAssertEqual(source.attribute(forName: "l")?.stringValue, "25000")
        XCTAssertEqual(source.attribute(forName: "r")?.stringValue, "25000")
        let transform = try XCTUnwrap(picture.nodes(forXPath: "p:spPr/a:xfrm").first as? XMLElement)
        XCTAssertEqual(abs(Int(transform.attribute(forName: "rot")?.stringValue ?? "") ?? 0), 1800000)
        let extent = try XCTUnwrap(transform.nodes(forXPath: "a:ext").first as? XMLElement)
        let side = String(Int((40 * 12192000 / doc.boards[0].slides[0].width).rounded()))
        XCTAssertEqual(extent.attribute(forName: "cx")?.stringValue, side)
        XCTAssertEqual(extent.attribute(forName: "cy")?.stringValue, side)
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

extension LocalEditingToolsTests {
    @MainActor func testPDFImportJoinsAdjacentTextAtItsBaselineWithoutCrossingColumns() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var box = CGRect(x: 0, y: 0, width: 350, height: 120)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let font = try XCTUnwrap(NSFont(name: "Helvetica", size: 18))
        func draw(_ string: String, x: CGFloat, y: CGFloat) -> CGFloat {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: font]))
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
            return CTLineGetTypographicBounds(line, nil, nil, nil)
        }
        let width = draw("Va", x: 15, y: 85)
        _ = draw("ša platforma", x: 15 + width, y: 85)
        _ = draw("Druga kolona", x: 200, y: 85)
        _ = draw("16", x: 15, y: 48)
        context.endPDFPage()
        context.closePDF()

        let layers = try await CanvasDocumentImport.layers(from: url)
        let lines = layers.filter { $0.kind == .text }
        XCTAssertEqual(lines.map { $0.text.trimmingCharacters(in: .whitespaces) }, ["Vaša platforma", "Druga kolona", "16"])
        for (line, baseline) in zip(lines, [35.0, 35.0, 72.0]) {
            XCTAssertEqual(line.textResizing, .autoWidth)
            let rect = line.textDrawingRect
            let glyphs = GlyphLayout(line.attributedText, width: rect.width)
            XCTAssertEqual(glyphs.layout.location(forGlyphAt: 0).y + rect.minY, baseline, accuracy: 0.1)
            XCTAssertEqual(glyphs.layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil),
                           glyphs.layout.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs.range)-1, effectiveRange: nil))
        }
        var narrow = try XCTUnwrap(lines.last)
        narrow.width = 5 // Older files stored the width of the ink alone.
        XCTAssertGreaterThanOrEqual(narrow.textDrawingRect.width, narrow.measuredTextSize.width)
    }

    @MainActor func testPDFImportBuildsAnEditableParagraphAcrossWrappedLinesAndEmphasis() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var page = CGRect(x: 0, y: 0, width: 420, height: 150)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &page, nil))
        context.beginPDFPage(nil)
        func write(_ string: String, x: CGFloat, y: CGFloat, bold: Bool = false) -> CGFloat {
            let face = NSFont(name: bold ? "Helvetica-Bold" : "Helvetica", size: 12)!
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
                .font: face, .foregroundColor: bold ? NSColor.red : NSColor.black
            ]))
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
            return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        }
        _ = write("Ovo je prva rečenica u pasusu.", x: 12, y: 120)
        let start = write("Ima ", x: 12, y: 103)
        let accent = write("67 hiljada", x: 12 + start, y: 103, bold: true)
        _ = write(" zaposlenih.", x: 12 + start + accent, y: 103)
        _ = write("Druga kolona", x: 300, y: 103)
        context.setFillColor(NSColor.gray.cgColor)
        context.fill(CGRect(x: 12, y: 89, width: 160, height: 1))
        _ = write("Drugi pasus.", x: 12, y: 86)
        context.endPDFPage()
        context.closePDF()

        let imported = try await CanvasDocumentImport.layers(from: url)
        let texts = imported.filter { $0.kind == .text }
        XCTAssertEqual(texts.count, 3)
        let paragraph = try XCTUnwrap(texts.first)
        XCTAssertEqual(paragraph.text.replacingOccurrences(of: "\n", with: " "),
                       "Ovo je prva rečenica u pasusu. Ima 67 hiljada zaposlenih.")
        XCTAssertEqual(paragraph.textResizing, .autoHeight)
        XCTAssertEqual(paragraph.resolvedLineHeight, 17, accuracy: 0.1)
        let range = (paragraph.text as NSString).range(of: "67 hiljada")
        let attributes = paragraph.attributedText.attributes(at: range.location, effectiveRange: nil)
        XCTAssertTrue(NSFontManager.shared.traits(of: try XCTUnwrap(attributes[.font] as? NSFont)).contains(.boldFontMask))
        XCTAssertEqual((attributes[.foregroundColor] as? NSColor)?.hex, "FF0000")
        XCTAssertEqual(texts.dropFirst().map { $0.text.trimmingCharacters(in: .whitespaces) }, ["Druga kolona", "Drugi pasus."])
    }

    @MainActor func testDocumentImportPreservesVisibleCropRotationAndFrameOrder() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Two pages.pdf")
        var box = CGRect(x: 0, y: 0, width: 120, height: 90)
        let raw = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: raw))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        // The second page contains ink only inside the offset crop box.
        for rect in [box, CGRect(x: 60, y: 40, width: 50, height: 35)] {
            context.beginPDFPage(nil)
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.fill(rect)
            context.endPDFPage()
        }
        context.closePDF()
        let pdf = try XCTUnwrap(PDFDocument(data: raw as Data))
        let second = try XCTUnwrap(pdf.page(at: 1))
        second.setBounds(CGRect(x: 60, y: 40, width: 50, height: 35), for: .cropBox)
        second.rotation = 90
        XCTAssertTrue(pdf.write(to: url))
        let layers = try await CanvasDocumentImport.layers(from: url, at: CGPoint(x: 24, y: 18))
        XCTAssertEqual(layers.count, 4)
        XCTAssertEqual(layers[0].rect, CGRect(x: 24, y: 18, width: 120, height: 90))
        XCTAssertEqual(layers[2].rect, CGRect(x: 24, y: 204, width: 35, height: 50))
        XCTAssertEqual(layers[1].parentID, layers[0].id)
        XCTAssertEqual(layers[3].parentID, layers[2].id)
        XCTAssertEqual(layers[3].kind, .rectangle)
        XCTAssertEqual(layers[3].fill, "FF0000")
        XCTAssertEqual(layers[3].rect, CGRect(x: 0, y: 0, width: 35, height: 50))
        var design = Design()
        design.boards[0].layers = layers
        XCTAssertEqual(try Design.decode(design.encoded()).boards[0].slides.map(\.name), ["Two pages · Page 1", "Two pages · Page 2"])
    }

    @MainActor func testPowerPointImportConvertsEachSlideToAFrame() async throws {
        guard SlideExport.libreOffice() != nil else { throw XCTSkip("Requires LibreOffice") }
        var deck = DesignWorkspace.slides.newDocument()
        let slide = deck.boards[0].addSlide()
        let index = try XCTUnwrap(deck.boards[0].layers.firstIndex { $0.id == slide })
        deck.boards[0].layers[index].speakerNotes = "Beleške za drugi slajd."
        deck.boards[0].layers[index].slideTransition = SlideTransition(kind: .push, direction: .right, duration: 760)
        let excluded = deck.boards[0].addSlide()
        let ids = Set(deck.boards[0].slides.map(\.id)).subtracting([excluded])
        deck = deck.exportingSlides(ids)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        defer { try? FileManager.default.removeItem(at: url) }
        try await SlideExport.write(deck, format: .pptx, to: url)
        let layers = try await CanvasDocumentImport.layers(from: url)
        let frames = layers.filter { $0.parentID == nil }
        XCTAssertEqual(frames.count, 2)
        XCTAssertTrue(frames.allSatisfy { $0.kind == .frame && abs($0.width / $0.height - 16.0 / 9.0) < 0.01 })
        XCTAssertTrue(layers.contains { $0.kind == .text && $0.text == "Slide title" })
        XCTAssertEqual(frames.last?.speakerNotes, "Beleške za drugi slajd.")
        XCTAssertEqual(frames.last?.slideTransition, SlideTransition(kind: .push, direction: .right, duration: 760))
        XCTAssertTrue(Artboard.validLayers(layers))
    }
}
