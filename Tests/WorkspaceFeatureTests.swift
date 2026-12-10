import SwiftUI
import XCTest
import PDFKit
@testable import CreativeRoom

final class WorkspaceFeatureTests: XCTestCase {
    @MainActor func testTabPreviewUsesCurrentPageAndDoesNotSwitchDocuments() async throws {
        let document = RoomDocument()
        var design = Design()
        let page = Artboard(name: "Preview page", width: 100, height: 100, background: "33AA66")
        design.boards.append(page)
        document.loadTemplate(design)
        document.viewport.record(DocumentViewport(page: page.id, selection: [], center: .zero, zoom: 1))
        XCTAssertEqual(DocumentTabThumbnail.page(in: document)?.id, page.id)
        XCTAssertNotNil(DocumentTabThumbnail.image(page, dark: false))
        let anchor = TabPreviewAnchor.Anchor(frame: CGRect(x: 0, y: 0, width: 200, height: 42))
        anchor.document = document
        anchor.title = "Preview test"
        // Command-line XCTest has no active app in some macOS login sessions.
        // Supply the hover-eligible window state while checking actual focus stays unchanged.
        final class HoverWindow: NSWindow { override var isKeyWindow: Bool { true } }
        let window = HoverWindow(contentRect: CGRect(x: 100, y: 100, width: 300, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = anchor
        window.makeKeyAndOrderFront(nil)
        let active = DocumentTabs.shared.active
        defer { anchor.dismiss(); window.orderOut(nil) }
        anchor.setHovered(true)
        anchor.setHovered(false)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(anchor.panel, "Moving past a tab must cancel its pending preview")
        let keyWindow = NSApp.keyWindow
        anchor.setHovered(true)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(anchor.panel?.isVisible == true)
        XCTAssertTrue(anchor.panel?.ignoresMouseEvents == true)
        XCTAssertTrue(NSApp.keyWindow === keyWindow)
        XCTAssertEqual(DocumentTabs.shared.active, active)
        anchor.setHovered(false)
        XCTAssertNil(anchor.panel)
    }

    func testDocumentChatCreatesSiblingFramesOnEmptyPageAndRejectsStaleChanges() throws {
        var document = Design()
        document.boards.append(Artboard(name: "Reference page"))
        let page = document.boards[0]
        let target = AssistantTarget(document: document, page: page)
        XCTAssertTrue(try target.context().contains("Reference page"))
        let edits = try AssistantEdits.decodeModelResponse("""
            {"summary":"Two frames","operations":[{"action":"create","id":"a","parent":"root","kind":"frame"},
            {"action":"create","id":"b","kind":"frame","x":180},{"action":"create","id":"c","parent":"b","kind":"rectangle"}]}
            """)
        let output = try edits.applied(to: page, target: target)
        XCTAssertEqual(output.layers.map(\.parentID), [nil, nil, output.layers[1].id])
        XCTAssertThrowsError(try edits.applied(to: output, target: target))
    }

    func testVariablePropagationIsAtomicAndSurvivesSaving() throws {
        var design = DesignWorkspace.slides.newDocument()
        design.boards.append(Artboard(layers: [Layer(kind: .rectangle, name: "Card", x: 0, y: 0, width: 120, height: 40)]))
        var width = DesignVariable(name: "Card width", value: .number(120))
        var color = DesignVariable(name: "Accent", value: .color("223344"))
        design.variables = [width, color]
        for i in design.boards.indices {
            var paint = LayerPaint("223344")
            paint.colorVariable = color.id
            design.boards[i].layers[0].setFills([paint])
            design.boards[i].layers[0].numberVariables = ["width": width.id]
        }
        width.value = .number(560)
        try design.updateVariable(width)
        color.value = .color("44AA22")
        try design.updateVariable(color)
        let restored = try Design.decode(design.encoded())
        XCTAssertEqual(restored.version, 17)
        XCTAssertEqual(restored.workspace, .slides)
        for page in restored.boards {
            XCTAssertEqual(page.layers[0].width, 560)
            XCTAssertEqual(page.layers[0].fillStack[0].stops[0].hex, "44AA22")
        }
        let before = design
        width.value = .number(-10)
        XCTAssertThrowsError(try design.updateVariable(width))
        XCTAssertEqual(design, before)
        try design.updateVariable(width, remove: true)
        XCTAssertNil(design.boards.last?.layers[0].numberVariables?["width"])
        XCTAssertEqual(design.boards.last?.layers[0].width, 560)
    }

    func testVectorSubtractionPreservesHolesAndParent() throws {
        let frame = Layer(kind: .frame, name: "Frame", x: 50, y: 70, width: 400, height: 300)
        let base = Layer(kind: .rectangle, name: "Back", x: 10, y: 20, width: 120, height: 90, parentID: frame.id)
        let cut = Layer(kind: .rectangle, name: "Front", x: 15, y: 25, width: 60, height: 40, parentID: frame.id)
        var page = Artboard(layers: [frame, base, cut])
        let id = try PathOperation.subtract.apply(to: &page, selection: [base.id, cut.id])
        let item = try XCTUnwrap(page.scene.byID[id])
        XCTAssertEqual(item.layer.kind, .pen)
        XCTAssertEqual(item.layer.parentID, frame.id)
        XCTAssertFalse(item.pathInPage().contains(CGPoint(x: 75, y: 105)))
        XCTAssertTrue(item.pathInPage().contains(CGPoint(x: 160, y: 160)))
    }
}

extension WorkspaceFeatureTests {
    func testCompatibleProviderCatalogAndChat() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LocalModelFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for provider in [ModelProvider.ollama, .lmStudio] {
            let models = try await provider.models(session: session)
            let model = try XCTUnwrap(models.first?.slug)
            let edit = try await provider.generate(model: model, context: "A blank page", history: [], prompt: "Review the file",
                                                  references: [.picture(Data([1,2,3]), mime: "image/png")], images: true, session: session)
            XCTAssertEqual(edit.summary, "Reviewed")
            XCTAssertTrue(edit.operations.isEmpty)
        }
    }
}

private final class LocalModelFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.host, "localhost")
        let response: String
        if url.path == "/v1/models" {
            response = #"{"data":[{"id":"local-vision"}]}"#
        } else {
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(url.path, "/v1/chat/completions")
            var data = request.httpBody ?? Data()
            if data.isEmpty, let body = request.httpBodyStream {
                body.open()
                defer { body.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while body.hasBytesAvailable {
                    let size = body.read(&buffer, maxLength: buffer.count)
                    if size <= 0 { break }
                    data.append(contentsOf: buffer.prefix(size))
                }
            }
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            XCTAssertEqual(payload?["model"] as? String, "local-vision")
            let messages = payload?["messages"] as? [[String: Any]]
            let content = messages?.last?["content"] as? [[String: Any]]
            let picture = content?.last?["image_url"] as? [String: String]
            XCTAssertEqual(picture?["url"], "data:image/png;base64,AQID")
            response = #"{"choices":[{"message":{"content":"{\"summary\":\"Reviewed\",\"operations\":[]}"}}]}"#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension WorkspaceFeatureTests {
    @MainActor func testSlideDocumentsKeepTheirNativeTypeThroughoutTheLibrary() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = ProjectLibrary(root: folder)
        let design = DesignWorkspace.slides.newDocument()
        let original = try library.createDesign("Deck", in: folder, design: design)
        XCTAssertEqual(original.pathExtension, "crslide")
        let copy = try library.duplicate(original, project: false)
        let renamed = try library.rename(copy, to: "Copy", project: false)
        XCTAssertEqual(renamed.pathExtension, "crslide")
        XCTAssertEqual(Set(try library.files(in: folder).map(\.lastPathComponent)), ["Deck.crslide", "Copy.crslide"])
        let doc = try RoomDocument(contentsOf: renamed, ofType: design.nativeType.identifier)
        defer { doc.close() }
        XCTAssertEqual(doc.design.boards[0].slides.count, 1)
        XCTAssertEqual(doc.writableTypes(for: .saveAsOperation), ["studio.creativeroom.slides"])
        let legacy = folder.appendingPathComponent("Legacy.creativeroom")
        try design.encoded().write(to: legacy)
        XCTAssertEqual(ProjectLibrary.workspace(of: legacy), .slides)
    }

    @MainActor func testPDFTextFillsStayInsideGlyphs() async throws {
        let frame = Layer(kind: .frame, name: "Slide", x: 0, y: 0, width: 280, height: 90, fill: "FFFFFF")
        var text = Layer(kind: .text, name: "Title", x: 10, y: 10, width: 260, height: 70)
        text.fontSize = 32
        text.text = "Čitljiv naslov"
        var paint = LayerPaint("8A1833")
        var deck = DesignWorkspace.slides.newDocument()
        deck.boards = []
        for kind in [PaintKind.solid, .linear] {
            var slide = frame
            slide.id = UUID()
            text.id = UUID()
            text.parentID = slide.id
            paint.kind = kind
            text.setFills([paint])
            deck.boards.append(Artboard(layers: [slide, text]))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        try await SlideExport.write(deck, format: .pdf, to: file)
        let pdf = try XCTUnwrap(PDFDocument(url: file))
        XCTAssertEqual(pdf.pageCount, 2)
        for index in 0..<pdf.pageCount {
            let page = try XCTUnwrap(pdf.page(at: index))
            if index == 0 { XCTAssertTrue(page.string?.contains(text.text) == true) }
            let thumb = page.thumbnail(of: frame.rect.size, for: .mediaBox)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(thumb.tiffRepresentation)))
            var letterPixels = 0
            var lastInkX = 0
            for y in (bitmap.pixelsHigh / 6)..<(bitmap.pixelsHigh * 5 / 6) {
                for x in (bitmap.pixelsWide / 20)..<(bitmap.pixelsWide * 19 / 20) {
                    let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    if color.greenComponent < 0.65 {
                        lastInkX = max(lastInkX, x)
                        letterPixels += 1
                    }
                }
            }
            XCTAssertGreaterThan(letterPixels, 100)
            XCTAssertLessThan(lastInkX, bitmap.pixelsWide * 3 / 4, "Trailing whitespace must stay unpainted")
        }
    }

    @MainActor func testSlideExportOrderAndPageContents() async throws {
        var design = DesignWorkspace.slides.newDocument()
        func slide(_ fill: String, hidden: Bool = false) -> Layer {
            Layer(kind: .frame, name: fill, x: 0, y: 0, width: 160, height: 90, fill: fill, visible: !hidden)
        }
        design.boards[0].layers = [slide("FF0000"), slide("555555", hidden: true), slide("00FF00")]
        design.boards.append(Artboard(layers: [slide("0000FF")]))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let converter = SlideExport.libreOffice()
        for format in SlideFormat.allCases where format != .ppt || converter != nil {
            let file = folder.appendingPathComponent("Deck-" + format.rawValue).appendingPathExtension(format.rawValue)
            try await SlideExport.write(design, format: format, to: file, converter: converter)
            XCTAssertGreaterThan(try Data(contentsOf: file).count, 500)
            let pdfURL: URL
            if format == .pdf { pdfURL = file }
            else if let converter {
                let office = Process()
                office.executableURL = converter
                office.arguments = ["-env:UserInstallation=" + folder.appendingPathComponent("office").absoluteString, "--headless",
                                    "--convert-to", "pdf", "--outdir", folder.path, file.path]
                try office.run()
                office.waitUntilExit()
                XCTAssertEqual(office.terminationStatus, 0)
                pdfURL = file.deletingPathExtension().appendingPathExtension("pdf")
            } else { continue }
            let pdf = try XCTUnwrap(PDFDocument(url: pdfURL))
            XCTAssertEqual(pdf.pageCount, 3, format.title)
            for index in 0..<3 {
                let page = try XCTUnwrap(pdf.page(at: index))
                let thumb = page.thumbnail(of: CGSize(width: 160, height: 90), for: .mediaBox)
                let image = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(thumb.tiffRepresentation)))
                let color = try XCTUnwrap(image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
                // PDFKit color-manages thumbnails for the display. Check the dominant channel.
                let channels = [color.redComponent, color.greenComponent, color.blueComponent]
                XCTAssertGreaterThan(channels[index], 0.85, format.title)
                for other in 0..<3 where other != index {
                    XCTAssertGreaterThan(channels[index] - channels[other], 0.35, format.title)
                }
            }
        }
    }
}

extension WorkspaceFeatureTests {
    func testFillVariableRoundTripAndLegacyColorBinding() throws {
        var design = DesignWorkspace.slides.newDocument()
        var fill = LayerPaint("FF0000")
        fill.kind = .linear
        fill.angle = 75
        fill.stops[1].alpha = 0.25
        var token = DesignVariable(name: "Sunset", value: .fill(fill))
        try design.updateVariable(token)
        var row = LayerPaint("102030")
        row.hidden = true
        token.applyFill(to: &row)
        design.boards[0].layers[0].setFills([row])
        fill.kind = .pattern
        token.value = .fill(fill)
        try design.updateVariable(token)
        let reopened = try Design.decode(design.encoded())
        XCTAssertEqual(reopened.version, 18)
        let paint = try XCTUnwrap(reopened.boards.first?.layers.first?.paint)
        XCTAssertEqual(paint.colorVariable, token.id)
        XCTAssertEqual(paint.kind, .pattern)
        XCTAssertEqual(paint.stops.last?.alpha, 0.25)
        XCTAssertEqual(paint.hidden, true)
        try design.updateVariable(token, remove: true)
        XCTAssertNil(design.boards[0].layers[0].paint?.colorVariable)
        let old = DesignVariable(name: "Legacy", value: .color("123456"))
        XCTAssertEqual(old.fill?.stops.first?.hex, "123456")
    }

    func testSmartTransitionMatchesNestedNamesAndFadesUnmatchedLayers() throws {
        let a = Layer(kind: .frame, name: "First", x: 0, y: 0, width: 300, height: 200)
        let b = Layer(kind: .frame, name: "Second", x: 0, y: 0, width: 300, height: 200)
        let old = Layer(kind: .rectangle, name: "Card", x: 20, y: 0, width: 60, height: 90, fill: "000000", parentID: a.id)
        let new = Layer(kind: .rectangle, name: "Card", x: 120, y: 20, width: 90, height: 100, fill: "FFFFFF", parentID: b.id)
        let before = Layer(kind: .text, name: "Old", x: 0, y: 10, width: 90, height: 12, parentID: a.id)
        let after = Layer(kind: .text, name: "New", x: 0, y: 10, width: 90, height: 12, parentID: b.id)
        let mid = SmartTransition(from: Artboard(layers: [a, old, before]), to: Artboard(layers: [b, new, after])).sample(0.5)
        let card = try XCTUnwrap(mid.layers.first { $0.id == new.id })
        XCTAssertEqual(card.x, 70); XCTAssertEqual(card.width, 75); XCTAssertEqual(card.fill, "808080")
        for name in ["Old", "New"] { XCTAssertEqual(mid.layers.first { $0.name == name }?.opacity, 0.5) }
        XCTAssertTrue(Artboard.validLayers(mid.layers))
    }

    @MainActor func testPresentationUsesSeparateScreensAndOnePlaybackSession() async throws {
        let speaker = try XCTUnwrap(NSApp.keyWindow?.screen ?? NSScreen.main)
        XCTAssertNil(PrototypePlayer.audienceScreen(in: [speaker], speaker: speaker, preferred: nil))
        guard let external = PrototypePlayer.audienceScreen(in: NSScreen.screens, speaker: speaker, preferred: nil) else {
            throw XCTSkip("Presentation window placement requires two independent displays.")
        }

        var first = Layer(kind: .frame, name: "Opening", x: 0, y: 0, width: 1280, height: 720)
        first.speakerNotes = "Opening remarks for the presenter."
        var second = Layer(kind: .frame, name: "Closing", x: 0, y: 800, width: 1280, height: 720)
        second.speakerNotes = "Closing remarks for the presenter."
        let board = Artboard(layers: [first, second])
        let player = PrototypePlayer()
        player.present(board, frame: first.id, device: .bare, bars: false, slideshow: true, presenter: true)
        defer { player.close() }
        let windows = NSApp.windows.filter { $0.delegate === player }
        let audience = try XCTUnwrap(windows.first { $0.title == "CreativeRoom Slides" })
        let console = try XCTUnwrap(windows.first { $0.title == "Presenter Display" })
        XCTAssertEqual(console.screen, speaker)
        XCTAssertEqual(audience.screen, external)
        XCTAssertEqual(audience.frame, external.frame)
        XCTAssertFalse(audience.styleMask.contains(.titled))
        func drawing(in view: NSView?) -> PrototypeSurface.Drawing? {
            if let view = view as? PrototypeSurface.Drawing { return view }
            return view?.subviews.lazy.compactMap { drawing(in: $0) }.first
        }
        func assertSlide(_ id: UUID) async throws {
            try await Task.sleep(for: .milliseconds(150))
            for window in [audience, console] {
                window.contentView?.layoutSubtreeIfNeeded()
                let surface = try XCTUnwrap(drawing(in: window.contentView))
                XCTAssertEqual(surface.art.layers.first?.id, id)
                XCTAssertEqual(surface.playMovies, window === audience)
            }
        }
        func sendKey(_ code: UInt16, to window: NSWindow) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
            NSApp.sendEvent(event)
        }
        try await assertSlide(first.id)
        try sendKey(124, to: console)
        try await assertSlide(second.id)
        try sendKey(123, to: audience)
        try await assertSlide(first.id)
        player.configureWindows(on: [speaker])
        XCTAssertFalse(console.isVisible)
        XCTAssertFalse(audience.isVisible)
        let single = try XCTUnwrap(NSApp.windows.first { $0.delegate === player })
        XCTAssertTrue(single.styleMask.contains(.titled))
        XCTAssertTrue(player.showsNotes)
        XCTAssertEqual(player.frameID, first.id)
        single.close()
        XCTAssertFalse(player.presenting)
    }

    @MainActor func testPrototypeDragCanCancelOrNavigateOnRelease() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        var start = Layer(kind: .frame, name: "Start", x: 0, y: 0, width: 240, height: 160)
        let end = Layer(kind: .frame, name: "End", x: 300, y: 0, width: 240, height: 160)
        let motion = PrototypeMotion(animation: .push, easing: .linear, direction: .right)
        start.interactions = [PrototypeInteraction(trigger: .drag, destination: end.id, motion: motion)]
        let board = Artboard(layers: [start, end])
        let player = PrototypePlayer()
        player.present(board, frame: start.id, device: .bare, bars: false)
        defer { player.close() }
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == "Prototype" && $0.delegate === player })
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        func screen(in view: NSView) -> PrototypeSurface.Drawing? {
            if let surface = view as? PrototypeSurface.Drawing { return surface }
            return view.subviews.lazy.compactMap { screen(in: $0) }.first
        }
        let surface = try XCTUnwrap(screen(in: content))
        func event(_ type: NSEvent.EventType, at fraction: CGFloat) throws -> NSEvent {
            let point = NSPoint(x: surface.bounds.width * fraction, y: surface.bounds.midY)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        for (offset, expected) in [(0.2, start.id), (0.8, end.id)] {
            surface.mouseDown(with: try event(.leftMouseDown, at: 0.1))
            surface.mouseDragged(with: try event(.leftMouseDragged, at: offset))
            XCTAssertEqual(player.frameID, start.id)
            surface.mouseUp(with: try event(.leftMouseUp, at: offset))
            XCTAssertEqual(player.frameID, expected)
        }
        XCTAssertEqual(player.history, [start.id])
    }

    @MainActor func testPrototypeTransitionsAcrossPagesAndOverlayHistory() throws {
        var design = Design()
        var a = Layer(kind: .frame, name: "A", x: 0, y: 0, width: 200, height: 150)
        let b = Layer(kind: .frame, name: "B", x: 300, y: 0, width: 200, height: 150)
        let c = Layer(kind: .frame, name: "Overlay", x: 0, y: 250, width: 80, height: 80)
        let motion = PrototypeMotion(animation: .push, easing: .linear, duration: 150, direction: .up)
        a.interactions = [PrototypeInteraction(destination: b.id, motion: motion)]
        design.boards = [Artboard(layers: [a]), Artboard(layers: [b,c])]
        let saved = try Design.decode(design.encoded())
        let rule = try XCTUnwrap(saved.boards[0].previewPage(a.id)?.interactions(at: CGPoint(x: 50, y: 50), in: saved.boards[0].scene).first)
        let player = PrototypePlayer()
        player.present(saved.boards[0], frame: a.id, device: .bare, bars: false, pages: saved.boards)
        defer { player.close() }
        player.activate(rule)
        XCTAssertEqual(player.frameID, b.id); XCTAssertEqual(player.board.id, saved.boards[1].id)
        XCTAssertEqual(player.outgoing?.layers.first?.id, a.id)
        XCTAssertEqual(player.motion, motion)
        player.activate(PrototypeInteraction(action: .overlay, destination: c.id))
        XCTAssertEqual(player.activeScreen, c.id)
        player.activate(PrototypeInteraction(action: .close))
        XCTAssertEqual(player.activeScreen, b.id)
        player.back(); XCTAssertEqual(player.frameID, a.id)
        XCTAssertEqual(motion.placement(0.4).old, 0.4)
        XCTAssertEqual(motion.placement(0.4).new, -0.6)
    }
}

extension WorkspaceFeatureTests {
    func testSlideBuildTimingAndStringBindingSurviveRoundTrip() throws {
        var design = DesignWorkspace.slides.newDocument()
        let token = DesignVariable(name: "Product", value: .string("CreativeRoom"))
        try design.updateVariable(token)
        var title = design.boards[0].layers[1]
        title.textVariable = token.id
        title.text = token.display
        title.slideEffects = [SlideEffect(kind: .fadeIn, start: .after, order: 1, duration: 400),
                             SlideEffect(kind: .fadeOut, start: .click, order: 2, duration: 200, delay: 100)]
        design.boards[0].layers[1] = title
        design.boards[0].layers[0].slideTransition = SlideTransition(kind: .push)
        var updated = token
        updated.value = .string("New title")
        try design.updateVariable(updated)
        let saved = try Design.decode(design.encoded())
        XCTAssertEqual(saved.version, 19)
        XCTAssertEqual(saved.boards[0].layers[1].text, "New title")
        let art = try XCTUnwrap(saved.boards[0].previewPage(saved.boards[0].layers[0].id))
        let timeline = SlideTimeline(art)
        func alpha(_ group: Int, _ ms: Double) -> Double? {
            timeline.sample(group: group, elapsed: ms).layers.first { $0.id == title.id }?.opacity
        }
        XCTAssertEqual(alpha(0, 0), 0)
        XCTAssertEqual(alpha(0, 200), 0.5)
        XCTAssertEqual(alpha(1, 0), 1)
        XCTAssertEqual(alpha(1, 200), 0.5)
        XCTAssertEqual(alpha(1, 300), 0)
        XCTAssertEqual(timeline.sample(group: 1, elapsed: 300).scene.byID[title.id]?.visible, false)
        try design.updateVariable(updated, remove: true)
        XCTAssertNil(design.boards[0].layers[1].textVariable)
        XCTAssertEqual(design.boards[0].layers[1].text, "New title")
    }

    @MainActor func testImageAdjustmentsPreserveSourceAndMatchSVG() throws {
        let rect = Layer(kind: .rectangle, name: "Source", x: 0, y: 0, width: 20, height: 20, fill: "68799C")
        let data = try BoardRenderer.png(Artboard(width: 20, height: 20, layers: [rect]))
        var fill = LayerPaint(image: data)
        func channels(_ image: NSImage?) throws -> [CGFloat] {
            let bitmap = try NSBitmapImageRep(data: XCTUnwrap(image?.tiffRepresentation))
            let color = try XCTUnwrap(bitmap?.colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB))
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }
        let neutral = try channels(fill.renderedImage)
        for (_, key) in ImageAdjustments.controls {
            var adjust = ImageAdjustments()
            adjust[keyPath: key] = 0.8
            fill.adjustments = adjust
            let changed = try channels(fill.renderedImage)
            XCTAssertNotEqual(changed, neutral, "\(key)")
            XCTAssertEqual(fill.imageData, data)
        }
        var object = rect
        object.setFills([fill])
        let page = Artboard(width: 20, height: 20, layers: [object])
        let svg = String(decoding: try SVGExport.data(for: page), as: UTF8.self)
        let encoded = try XCTUnwrap(svg.components(separatedBy: "base64,").last?.components(separatedBy: "\"").first)
        let embedded = try channels(NSImage(data: XCTUnwrap(Data(base64Encoded: encoded))))
        XCTAssertEqual(embedded, try channels(fill.renderedImage))
        fill.adjustments = nil
        XCTAssertEqual(try channels(fill.renderedImage), neutral)
    }

    func testSlidesAppendBelowDeckAndContinueSelectedName() throws {
        var page = DesignWorkspace.slides.newDocument().boards[0]
        let first = try XCTUnwrap(page.slides.first)
        page.addSlide()
        XCTAssertEqual(page.slides.map(\.name), ["Slide 1", "Slide 2"])
        page.layers[0].name = "fdfg 3"
        page.layers[0].x = 50
        page.layers[0].height = 990
        page.addSlide(following: first.id)
        let slide = try XCTUnwrap(page.slides.last)
        XCTAssertEqual(slide.name, "fdfg 4")
        XCTAssertEqual(slide.x, 50)
        XCTAssertGreaterThan(slide.y, page.slides.dropLast().map { $0.rect.maxY }.max()!)
        page.addSlide(following: first.id)
        XCTAssertEqual(page.slides.last?.name, "fdfg 5")
    }

    @MainActor func testAnimatedDeckOfficeRoundTripAndStaticPDF() async throws {
        var design = DesignWorkspace.slides.newDocument()
        design.boards[0].addSlide()
        design.boards[0].layers[1].slideEffects = [SlideEffect(kind: .fadeIn), SlideEffect(kind: .fadeOut, order: 2)]
        design.boards[0].layers[3].slideTransition = SlideTransition(kind: .push, direction: .right, duration: 800)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func xml(_ file: URL, _ path: String) throws -> String {
            let p = Process(), output = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); p.arguments = ["-p", file.path, path]
            p.standardOutput = output; try p.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit(); XCTAssertEqual(p.terminationStatus, 0)
            _ = try XMLDocument(data: data)
            return String(decoding: data, as: UTF8.self)
        }
        let office = SlideExport.libreOffice()
        for format in SlideFormat.allCases where format != .ppt || office != nil {
            let file = folder.appendingPathComponent(format.rawValue + "." + format.rawValue)
            try await SlideExport.write(design, format: format, to: file, converter: office)
            if format == .pdf {
                XCTAssertEqual(PDFDocument(url: file)?.pageCount, 2); continue
            }
            if format == .pptx {
                XCTAssertTrue(try xml(file, "ppt/slides/slide1.xml").contains("p:animEffect"))
                XCTAssertTrue(try xml(file, "ppt/slides/slide2.xml").contains("<p:push"))
            } else if format == .odp {
                XCTAssertTrue(try xml(file, "content.xml").contains("anim:transitionFilter"))
            }
            if let office {
                let out = folder.appendingPathComponent("read-back")
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                let to = format == .odp ? "pptx" : "odp"
                let p = Process()
                p.executableURL = office
                p.arguments = ["-env:UserInstallation=" + folder.appendingPathComponent("office").absoluteString,
                               "--headless", "--convert-to", to, "--outdir", out.path, file.path]
                try p.run(); p.waitUntilExit(); XCTAssertEqual(p.terminationStatus, 0)
                let loaded = out.appendingPathComponent(format.rawValue + "." + to)
                let parsed = try xml(loaded, to == "odp" ? "content.xml" : "ppt/slides/slide1.xml")
                XCTAssertTrue(parsed.contains(to == "odp" ? "anim:transitionFilter" : "p:animEffect"), format.title)
                if to == "odp" {
                    XCTAssertTrue(parsed.contains("smil:mode=\"out\""), format.title)
                } else {
                    XCTAssertTrue(try xml(loaded, "ppt/slides/slide2.xml").contains("p:push"))
                }
            }
        }
    }
}

extension WorkspaceFeatureTests {
    func testAssistantSlideTransitionsAndDirectionalBuildsRoundTrip() throws {
        var deck = DesignWorkspace.slides.newDocument()
        let destination = deck.boards[0].addSlide()
        let page = deck.boards[0]
        let target = AssistantTarget(document: deck, page: page)
        func edit(_ id: UUID, duration: Int = 650) throws -> Artboard {
            let edits = try AssistantEdits.decodeModelResponse("""
            {"summary":"Animate on arrival","operations":[{"action":"update","id":"\(id.uuidString)","slideTransition":{"kind":"Smart animate","duration":\(duration)}}]}
            """)
            return try edits.applied(to: page, target: target)
        }
        deck.boards[0] = try edit(destination)
        XCTAssertEqual(deck.boards[0].slides.last?.slideTransition?.motion.animation, .smart)
        XCTAssertThrowsError(try edit(page.layers[1].id))
        XCTAssertThrowsError(try edit(destination, duration: -10))
        let child = page.layers[1]
        var effect = SlideEffect(kind: .flyIn, duration: 600, direction: .up)
        deck.boards[0].layers[1].slideEffects = [effect]
        let saved = try Design.decode(deck.encoded())
        XCTAssertEqual(saved.version, 20)
        let art = try XCTUnwrap(saved.boards[0].previewPage(page.slides[0].id))
        let half = try XCTUnwrap(SlideTimeline(art).sample(group: 1, elapsed: 300).scene.byID[child.id])
        XCTAssertEqual(half.layer.y, child.y - art.height / 2)
        XCTAssertEqual(half.layer.x, child.x)
        XCTAssertEqual(effect.motionPath, "M 0 -1 L 0 0")
        effect.kind = .flyOut
        XCTAssertEqual(effect.motionPath, "M 0 0 L 0 -1")
    }

    func testLastConversationSurvivesReopenClearAndAccountSwitch() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let doc = UUID(), page = DesignWorkspace.slides.newDocument().boards[0]
        let base = doc.uuidString + "/"
        let file = base + "file/document/codex/test"
        let layer = base + page.id.uuidString + "/" + page.layers[1].id.uuidString + "/codex/test"
        let state = DesignChatState(directory: folder)
        state.append(.user, "Document", in: file)
        state.append(.assistant, "Title", in: layer)
        let reopened = DesignChatState(directory: folder)
        func latest(_ account: String) -> String? {
            reopened.latest(document: doc, boards: [page], provider: "codex", account: account)
        }
        XCTAssertEqual(latest("test"), layer)
        XCTAssertNil(latest("another"))
        reopened.clear(layer)
        XCTAssertEqual(latest("test"), file)
        reopened.clear(file)
        XCTAssertNil(latest("test"))
    }

    @MainActor func testSlideMorphExportHasMatchedPicturesAtDifferentCoordinates() async throws {
        var deck = DesignWorkspace.slides.newDocument()
        deck.boards[0].addSlide()
        deck.boards[0].layers[3].slideTransition = SlideTransition(kind: .smart)
        deck.boards[0].layers[4].x += 125
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func render(_ i: Int) throws -> ExportedSlide {
            let slide = deck.boards[0].slides[i]
            let art = try deck.boards[0].exportArea(selection: [slide.id])
            return try ExportedSlide(art: art, slide: slide, number: i + 1, images: folder, morphObjects: true)
        }
        let first = try render(0), second = try render(1)
        XCTAssertEqual(first.pictures.map(\.morphName), second.pictures.map(\.morphName))
        XCTAssertGreaterThan(try XCTUnwrap(second.pictures[1].bounds?.minX), try XCTUnwrap(first.pictures[1].bounds?.minX))
        XCTAssertTrue(second.pptTransition.contains("p159:morph"))
        XCTAssertTrue(second.pptTransition.contains("<mc:Fallback>"))
        let file = folder.appendingPathComponent("Morph.pptx")
        try await SlideExport.write(deck, format: .pptx, to: file)
        let unpack = Process()
        unpack.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unpack.arguments = ["-q", file.path, "-d", folder.path]
        try unpack.run()
        unpack.waitUntilExit()
        XCTAssertEqual(unpack.terminationStatus, 0)
        let slide = try XMLDocument(contentsOf: folder.appendingPathComponent("ppt/slides/slide2.xml"))
        XCTAssertTrue(slide.xmlString.contains(try XCTUnwrap(first.pictures[1].morphName)))
        XCTAssertTrue(slide.xmlString.contains("p159:morph"))
    }
}

extension WorkspaceFeatureTests {
    @MainActor func testDraggingActiveEditorTabReordersWithoutMovingWindow() async throws {
        let tabs = DocumentTabs.shared
        let previousWindow = tabs.workspaceWindow
        let previousOpen = tabs.openLibrary
        let previousActive = tabs.active
        let window = previousWindow ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        let wasVisible = window.isVisible
        if previousWindow == nil { window.contentView = NSHostingView(rootView: ProjectsTab()) }
        window.makeKeyAndOrderFront(nil)
        let a = RoomDocument(), b = RoomDocument()
        defer {
            a.close(); b.close()
            if !wasVisible { window.orderOut(nil) }
            if previousWindow == nil { window.contentView = nil }
            tabs.workspaceWindow = previousWindow
            tabs.openLibrary = previousOpen
            if let previousActive { tabs.select(previousActive) } else { tabs.showHome() }
        }
        tabs.present(a)
        tabs.present(b)
        try await Task.sleep(for: .milliseconds(180))
        window.contentView?.layoutSubtreeIfNeeded()
        func center(of id: UUID) throws -> NSPoint {
            let marker = try XCTUnwrap(TabTitleRegion.Marker.visibleCandidates.allObjects.first {
                $0.window === window && !$0.isHiddenOrHasHiddenAncestor && $0.tab == id
            })
            let box = marker.bounds.intersection(marker.visibleRect)
            XCTAssertFalse(box.isEmpty)
            return marker.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
        }
        let from = try center(of: b.session), to = try center(of: a.session)
        let origin = window.frame.origin
        func send(_ type: NSEvent.EventType, at point: NSPoint) throws {
            NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)))
        }
        func drag(from start: NSPoint, to end: NSPoint) throws {
            try send(.leftMouseDown, at: start); try send(.leftMouseDragged, at: end); try send(.leftMouseUp, at: end)
        }
        // Inspect the displayed tabs *before* mouse-up: the held tab tracks the
        // pointer even within its own slot, and the neighbour makes room on crossing.
        try send(.leftMouseDown, at: from)
        let partial = NSPoint(x: from.x-13, y: from.y)
        try send(.leftMouseDragged, at: partial)
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(try center(of: b.session).x, partial.x, accuracy: 1)
        XCTAssertEqual(try center(of: a.session).x, to.x, accuracy: 1)
        try send(.leftMouseDragged, at: to)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertGreaterThan(try center(of: a.session).x, to.x+20)
        XCTAssertEqual(tabs.items.suffix(2).map(\.id), [a.session, b.session])
        NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: to, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53)))
        try send(.leftMouseUp, at: to)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(try center(of: b.session).x, from.x, accuracy: 1)
        XCTAssertEqual(try center(of: a.session).x, to.x, accuracy: 1)
        try drag(from: from, to: to)
        XCTAssertEqual(tabs.items.suffix(2).map(\.id), [b.session, a.session])
        XCTAssertEqual(tabs.active, b.session)
        XCTAssertEqual(window.frame.origin, origin)

        try await Task.sleep(for: .milliseconds(220))
        XCTAssertLessThan(try center(of: b.session).x, try center(of: a.session).x)

        func blankStrip(in view: NSView) -> WindowHeaderDrag.Handle? {
            guard !view.isHiddenOrHasHiddenAncestor else { return nil }
            if let handle = view as? WindowHeaderDrag.Handle { return handle }
            return view.subviews.lazy.compactMap(blankStrip).first
        }
        let strip = try XCTUnwrap(window.contentView.flatMap(blankStrip))
        let start = strip.convert(NSPoint(x: strip.bounds.midX, y: strip.bounds.midY), to: nil)
        defer { window.setFrameOrigin(origin) }
        try drag(from: start, to: NSPoint(x: start.x+18, y: start.y-24))
        XCTAssertEqual(window.frame.origin, NSPoint(x: origin.x+18, y: origin.y-24))
        XCTAssertEqual(tabs.items.suffix(2).map(\.id), [b.session, a.session])

    }

    @MainActor func testReorderingTabsKeepsActiveDocumentAndChangesKeyboardOrder() {
        let tabs = DocumentTabs.shared
        let a = RoomDocument(), b = RoomDocument(), c = RoomDocument()
        defer { c.close(); b.close(); a.close() }
        for doc in [a, b, c] { tabs.present(doc) }
        tabs.select(a.session)
        XCTAssertTrue(tabs.move(c.session, to: a.session))
        XCTAssertEqual(tabs.items.suffix(3).map(\.id), [c.session, a.session, b.session])
        XCTAssertEqual(tabs.active, a.session)
        tabs.cycle(-1)
        XCTAssertEqual(tabs.active, c.session)
        tabs.showHome()
        XCTAssertTrue(tabs.move(c.session, to: b.session))
        XCTAssertTrue(tabs.homeActive)
    }
}
