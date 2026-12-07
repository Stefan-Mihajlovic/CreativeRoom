import XCTest
import AppKit
import CoreImage
@testable import CreativeRoom

final class MediaWorkspaceTests: XCTestCase {
    func testLaptopAndRotatedPhoneLetterboxPortraitArt() {
        let frame = Layer(kind:.frame,name:"iPhone 16 Pro / 17",x:0,y:0,width:402,height:874)
        let phone = DeviceGeometry(device:.phone,frame:frame,rotated:false)
        XCTAssertEqual(phone.fit(frame.rect.size),phone.screen)
        for device in [PreviewDevice.mac,.phone,.tablet] {
            let geometry = DeviceGeometry(device:device,frame:frame,rotated:true)
            let art = geometry.fit(frame.rect.size)
            XCTAssertGreaterThan(geometry.screen.width,geometry.screen.height)
            XCTAssertEqual(art.height,geometry.screen.height,accuracy:0.001)
            XCTAssertLessThan(art.width,geometry.screen.width)
            XCTAssertEqual(art.width/art.height,frame.width/frame.height,accuracy:0.00001)
        }
    }

    @MainActor func testEmbeddedMoviePlaysAfterSourceIsRemoved() async throws {
        let fixture = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"TwoColors",withExtension:"mp4"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mp4")
        try FileManager.default.copyItem(at:fixture,to:url)
        var layer = try await MediaImport.layer(url)
        try FileManager.default.removeItem(at:url)
        XCTAssertEqual(layer.kind,.video)
        XCTAssertEqual(layer.width,96)
        XCTAssertNotNil(layer.imageData)
        layer.videoPlaying = true; layer.videoLoop = false
        var document = Design()
        document.boards[0].layers.append(layer)
        let reopened = try Design.decode(document.encoded())
        XCTAssertEqual(reopened.version,6)
        let video = try XCTUnwrap(reopened.boards[0].layers.first)
        XCTAssertEqual(video,layer)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:120,height:90),styleMask:[.titled],backing:.buffered,defer:false)
        let view = NSView(frame:window.frame); window.contentView = view
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        let playback = MoviePlayback()
        var red = false, blue = false
        for _ in 0..<150 {
            playback.begin(view)
            if let image = playback.frame(video), let data = image.tiffRepresentation,
               let pixel = NSBitmapImageRep(data:data)?.colorAt(x:5,y:5)?.usingColorSpace(.deviceRGB) {
                red = red || pixel.redComponent > pixel.blueComponent + 0.4
                blue = blue || pixel.blueComponent > pixel.redComponent + 0.4
            }
            playback.end()
            if red && blue { break }
            try await Task.sleep(for:.milliseconds(40))
        }
        XCTAssertTrue(red && blue,"Playback must decode visibly different frames without the source file.")
        var paused = video; paused.videoPlaying = false
        playback.begin(view); XCTAssertNotNil(playback.frame(paused)); playback.end()
    }
}

extension MediaWorkspaceTests {
    func testColorCutoutPreservesSubjectTransparencyAndDimensions() throws {
        let white: [UInt8] = [255,255,255,255]
        let pixels = Data(white + [128,0,0,128] + white + white + white + white)
        let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let fixture = CIImage(bitmapData:pixels, bytesPerRow:12, size:CGSize(width:3,height:2), format:.RGBA8, colorSpace:rgb)
        let source = try XCTUnwrap(CIContext().pngRepresentation(of:fixture,format:.RGBA8,colorSpace:rgb))
        let cutout = try ImageBackground.remove(from:source, using:.color(0xFFFFFF, 0.08))
        let result = try XCTUnwrap(NSBitmapImageRep(data:cutout))
        XCTAssertEqual(result.pixelsWide,3); XCTAssertEqual(result.pixelsHigh,2)
        XCTAssertEqual(result.colorAt(x:0,y:0)?.alphaComponent,0)
        XCTAssertEqual(try XCTUnwrap(result.colorAt(x:1,y:0)).alphaComponent,0.5,accuracy:0.01)
        XCTAssertEqual(result.colorAt(x:1,y:1)?.alphaComponent,0)
        for kind: ShapeKind in [.image,.video] {
            var layer = Layer(kind:kind,name:"Media",x:0,y:0,width:48,height:48)
            layer.imageData = source; layer.corner = 24
            let art = Artboard(width:48,height:48,transparent:true,layers:[layer])
            let rounded = try XCTUnwrap(NSBitmapImageRep(data:BoardRenderer.png(art)))
            XCTAssertEqual(rounded.colorAt(x:0,y:0)?.alphaComponent,0)
            XCTAssertGreaterThan(try XCTUnwrap(rounded.colorAt(x:25,y:25)).alphaComponent,0.4)
            let svg = try SVGExport.data(for:art)
            XCTAssertTrue(String(decoding:svg,as:UTF8.self).contains("url(#media-clip-"))
        }
    }

    func testRefinementRemovesWhiteFringeAndKeepsSubpixelCoverage() throws {
        let linear = try XCTUnwrap(CGColorSpace(name: CGColorSpace.linearSRGB))
        var pixels = Data()
        var matte = Data()
        for _ in 0..<16 {
            for x in 0..<96 {
                // Dark object over white, with one half-covered pixel and a
                // soft segmentation that spills across two white pixels.
                let value: UInt8 = x < 48 ? 255 : x == 48 ? 140 : 25
                pixels.append(contentsOf: [value, value, value, 255])
                let confidence: UInt8 = x < 46 ? 0 : x == 46 ? 40 : x == 47 ? 100 : x == 48 ? 160 : 255
                matte.append(confidence)
            }
        }
        let size = CGSize(width: 96, height: 16)
        let source = CIImage(bitmapData: pixels, bytesPerRow: 384, size: size, format: .RGBA8, colorSpace: linear)
        let mask = CIImage(bitmapData: matte, bytesPerRow: 96, size: size, format: .L8, colorSpace: linear)
        let result = try ImageBackground.refine(image: source, mask: mask)
        var row = [UInt8](repeating: 0, count: 384)
        CIContext().render(result, toBitmap: &row, rowBytes: 384, bounds: CGRect(x: 0, y: 8, width: 96, height: 1),
                           format: .RGBA8, colorSpace: linear)
        XCTAssertLessThan(row[47 * 4 + 3], 12)
        XCTAssertEqual(Int(row[48 * 4 + 3]), 128, accuracy: 12)
        XCTAssertLessThan(row[48 * 4], 24, "Premultiplied edge should contain the subject color at half coverage.")
        XCTAssertEqual(row[75 * 4 + 3], 255)
        XCTAssertEqual(Int(row[75 * 4]), 25, accuracy: 1)
    }

    func testVisionCutoutKeepsPhotoCanvasAndExtractsSubject() throws {
        let url = URL(fileURLWithPath:"/Library/User Pictures/Animals/Parrot.heic")
        guard FileManager.default.fileExists(atPath:url.path) else { throw XCTSkip("System example photo unavailable.") }
        let source = try Data(contentsOf:url)
        let cutout = try ImageBackground.remove(from:source, using:.automatic)
        let result = try XCTUnwrap(NSBitmapImageRep(data:cutout))
        let original = try XCTUnwrap(NSBitmapImageRep(data:source))
        XCTAssertEqual(result.pixelsWide,original.pixelsWide)
        XCTAssertEqual(result.pixelsHigh,original.pixelsHigh)
        var transparent = false, opaque = false
        for y in stride(from:0,to:result.pixelsHigh,by:5) {
            for x in stride(from:0,to:result.pixelsWide,by:5) {
                let alpha = try XCTUnwrap(result.colorAt(x:x,y:y)).alphaComponent
                transparent = transparent || alpha < 0.02
                opaque = opaque || alpha > 0.98
            }
        }
        XCTAssertTrue(transparent && opaque)
    }
}

extension MediaWorkspaceTests {
    func testStarterProjectsAreEditableAndInstalledOnlyOnce() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ProjectLibrary(root: root)
        let folder = try library.createProject("Getting Started")
        let original = try library.createDesign("Mobile UI Kit", in: folder)
        let originalBytes = try Data(contentsOf: original)
        try library.installStarterDesigns()
        XCTAssertEqual(try library.folders().count, 1)
        XCTAssertEqual(try library.files(in: folder).count, 2)
        XCTAssertEqual(try Data(contentsOf: original), originalBytes)

        let welcome = folder.appendingPathComponent("Welcome to CreativeRoom.creativeroom")
        let playground = try Design.decode(Data(contentsOf: welcome))
        XCTAssertTrue(playground.boards[0].layers.contains { $0.kind == .pen && !$0.locked })
        try FileManager.default.removeItem(at: welcome)
        try library.installStarterDesigns()
        XCTAssertEqual(try library.files(in: folder).map(\.lastPathComponent), [original.lastPathComponent])
    }

    func testOptionalKitComponentsCanBeCopied() throws {
        let kit = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Mobile UI Kit", withExtension: "creativeroom"))
        let design = try Design.decode(Data(contentsOf: kit))
        XCTAssertEqual(design.boards.map(\.name), ["iOS Components", "Android Components"])
        for page in design.boards {
            let master = try XCTUnwrap(page.layers.first { $0.component != nil && $0.name == "Filled button" })
            let copies = page.scene.branchCopies([master.id])
            var target = Artboard()
            let ids = target.insertCopies(copies, in: nil, offset: 0, importing: true)
            let pasted = try XCTUnwrap(target.layers.first { ids.contains($0.id) })
            XCTAssertNotNil(pasted.component)
            XCTAssertNotEqual(pasted.component?.id, master.component?.id)
            XCTAssertTrue(target.layers.contains { $0.parentID == pasted.id && $0.kind == .text })
        }
    }

}

extension MediaWorkspaceTests {
    @MainActor func testCanvasTitleContrastUsesDisplayedColor() {
        XCTAssertTrue(DrawingView.prefersDarkInk(on: NSColor(hex: "E9DFFF")))
        XCTAssertTrue(DrawingView.prefersDarkInk(on: .green))
        XCTAssertFalse(DrawingView.prefersDarkInk(on: NSColor(hex: "29282C")))
        XCTAssertFalse(DrawingView.prefersDarkInk(on: .blue))

        // The page gray that made the outlined title hard to read.
        let gray = NSColor(hex: "797681")
        let normal = DrawingView.titleStyle(on: gray, active: false)
        let selected = DrawingView.titleStyle(on: gray, active: true)
        XCTAssertEqual(normal.weight, .semibold)
        XCTAssertEqual(normal.ink.hex, "060409")
        XCTAssertEqual(selected.ink.hex, "0C0021")
    }

    func testNavigationComponentsResizeAfterCrossDocumentPaste() throws {
        let kit = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Mobile UI Kit", withExtension: "creativeroom"))
        let design = try Design.decode(Data(contentsOf: kit))
        for (index, page) in design.boards.enumerated() {
            let name = index == 0 ? "Tab bar" : "Navigation bar"
            let master = try XCTUnwrap(page.layers.first { $0.component != nil && $0.name == name })
            var target = Artboard()
            let ids = target.insertCopies(page.scene.branchCopies([master.id]), in: nil, offset: 0, importing: true)
            let root = try XCTUnwrap(target.layers.firstIndex { ids.contains($0.id) })
            XCTAssertEqual(target.layers[root].stack?.axis, .horizontal)
            XCTAssertEqual(target.layers[root].effects?.contains(where: { $0.kind == .glass }) == true, index == 0)
            target.layers[root].width = 512
            target.reflow()
            let cells = target.layers.filter { $0.parentID == target.layers[root].id }
            XCTAssertEqual(cells.count, 3)
            XCTAssertTrue(cells.allSatisfy { $0.widthMode == .fill && $0.stack?.axis == .vertical })
            XCTAssertEqual(cells[0].width, cells[2].width, accuracy: 0.01)
            XCTAssertEqual(cells[2].x + cells[2].width, 512 - (target.layers[root].stack?.padding ?? 0), accuracy: 0.01)
        }
    }

    func testPreviousEditionsAreArchivedIntactAndReplacedOnce() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ProjectLibrary(root: root), folder = try library.createProject("Getting Started")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".starter-designs-v1"), withIntermediateDirectories: false)
        let original = folder.appendingPathComponent("Welcome to CreativeRoom.creativeroom")
        var old = Design()
        old.boards[0].id = UUID(uuidString: "5F32E2BE-B1D9-4B62-AC08-386C44B932D7")!
        old.boards[0].name = "My edits"
        let bytes = try old.encoded()
        try bytes.write(to: original)
        let kit = folder.appendingPathComponent("Mobile UI Kit (0.1.2).creativeroom")
        old.boards[0].id = UUID(uuidString: "9376FA81-E7C4-45A3-BA96-9BEB2D8D836F")!
        let kitBytes = try old.encoded()
        try kitBytes.write(to: kit)
        try library.installStarterDesigns()
        try library.installStarterDesigns()
        let archive = folder.appendingPathComponent("Previous editions")
        XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent(original.lastPathComponent)), bytes)
        XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent(kit.lastPathComponent)), kitBytes)
        XCTAssertEqual(try library.files(in: folder).map(\.lastPathComponent), [original.lastPathComponent])
        XCTAssertEqual(try Design.decode(Data(contentsOf: original)).boards.first?.name, "Paper Studio")
    }

    func testUpgradeHonorsDeletedWelcomeAndSkipsPendingKit() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let inbox = root.appendingPathComponent(".starter-designs-v1")
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let kit = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Mobile UI Kit", withExtension: "creativeroom"))
        try fm.copyItem(at: kit, to: inbox.appendingPathComponent(kit.lastPathComponent))
        let library = ProjectLibrary(root: root)
        try library.installStarterDesigns()
        XCTAssertTrue(try library.folders().isEmpty)
        XCTAssertTrue(try library.files(in: inbox).isEmpty)
    }
}
