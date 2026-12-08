import XCTest
import AppKit
import Metal
@testable import CreativeRoom

final class CanvasMetalSceneTests: XCTestCase {
    @MainActor private func prepare(_ page: Artboard, zoom: CGFloat = 1, size: CGSize = CGSize(width: 320, height: 240)) async throws -> CanvasGPUView {
        let gpu = try XCTUnwrap(CanvasGPUView(canvasFrame: CGRect(origin: .zero, size: size)))
        _ = gpu.update(board: page, graph: page.scene, revision: 1, excluding: nil, background: "FFFFFF",
                       origin: .zero, scale: zoom, backingScale: 2, appearance: NSAppearance(named: .aqua)!)
        for _ in 0..<400 {
            if gpu.current != nil { return gpu }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Scene preparation timed out"); return gpu
    }
    private func pixels(_ image: CGImage) throws -> [UInt8] {
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
    }
    @MainActor func testWholeSceneSurvivesImmediateDistantPansAndZooms() async throws {
        let page = Artboard(transparent: true, layers: [
            Layer(kind: .rectangle, name: "Near", x: 0, y: 0, width: 80, height: 80, fill: "FF0000"),
            Layer(kind: .ellipse, name: "Far", x: 100000, y: -50000, width: 80, height: 80, fill: "0000FF")])
        let gpu = try await prepare(page)
        let count = gpu.preparedSurfaceCount
        for zoom: CGFloat in [0.025, 0.5, 1, 4, 12] {
            let origin = CGPoint(x: 160.5 - 100040 * zoom, y: 120.5 + 49960 * zoom)
            XCTAssertTrue(gpu.update(board: page, graph: page.scene, revision: 1, excluding: nil, background: "FFFFFF",
                                    origin: origin, scale: zoom, backingScale: 2, appearance: NSAppearance(named: .aqua)!))
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(gpu.readback(size: CGSize(width: 320, height: 240), origin: origin, scale: zoom)))
            let center = try XCTUnwrap(bitmap.colorAt(x: 160, y: 120))
            XCTAssertGreaterThan(center.blueComponent, 0.9)
            XCTAssertGreaterThan(center.alphaComponent, 0.9)
        }
        XCTAssertEqual(gpu.preparedSurfaceCount, count, "Camera changes must never wait for another viewport")
        XCTAssertEqual(gpu.current?.rasterCount, 0)
    }
    @MainActor func testDrawingDuringSceneReplacementKeepsLastPresentedRevision() async throws {
        var board = Artboard(layers: [Layer(kind: .rectangle, name: "Card", x: 0, y: 0, width: 60, height: 60)])
        let gpu = try await prepare(board)
        let window = NSWindow(contentRect: gpu.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = gpu
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        gpu.draw()
        XCTAssertEqual(gpu.presentedRevision, 1)
        board.layers[0].width = 100
        XCTAssertFalse(gpu.update(board: board, graph: board.scene, revision: 2, excluding: nil, background: "FFFFFF",
                                  origin: .zero, scale: 1, backingScale: 2, appearance: NSAppearance(named: .aqua)!))
        gpu.draw()
        XCTAssertEqual(gpu.presentedRevision, 1)
        for _ in 0..<100 where gpu.current?.revision != 2 { try await Task.sleep(for: .milliseconds(20)) }
        gpu.draw()
        XCTAssertEqual(gpu.presentedRevision, 2)
    }

    @MainActor func testVectorTextGradientsAndClipsMatchReferenceAtMultipleZooms() async throws {
        var frame = Layer(kind: .frame, name: "Clipped", x: 15, y: 12, width: 280, height: 210, fill: "FAFAFA")
        frame.corner = 18
        var ellipse = Layer(kind: .ellipse, name: "Gradient", x: -15, y: 15, width: 180, height: 110)
        ellipse.parentID = frame.id
        var gradient = LayerPaint("F02040"); gradient.kind = .linear; gradient.angle = 28
        gradient.stops = [ColorStop(hex: "F02040", position: 0), ColorStop(hex: "20D080", position: 0.4), ColorStop(hex: "6040F0", position: 1)]
        ellipse.setFills([gradient])
        var text = Layer(kind: .text, name: "Type", x: 20, y: 125, width: 255, height: 70, fill: "112244", text: "Sharp Bézier\nOffice 808", fontSize: 23)
        text.parentID = frame.id
        var stroke = LayerStroke(); stroke.width = 2; stroke.position = .inside; stroke.paint = LayerPaint("FFFFFF")
        ellipse.setStrokes([stroke])
        let page = Artboard(width: 320, height: 240, transparent: true, layers: [frame, ellipse, text])
        let gpu = try await prepare(page)
        XCTAssertEqual(gpu.current?.rasterCount, 0)
        XCTAssertGreaterThan(gpu.current?.vectorCount ?? 0, 3)
        for zoom: CGFloat in [1, 4, 12] {
            let glyphBounds = text.textOutline().boundingBoxOfPath.offsetBy(dx: frame.x, dy: frame.y)
            let area = CGRect(x: glyphBounds.minX, y: glyphBounds.minY, width: 160 / zoom, height: 90 / zoom)
            let size = CGSize(width: 320, height: 180), scale = zoom * 2
            let actual = try XCTUnwrap(gpu.readback(size: size, origin: CGPoint(x: -area.minX * scale, y: -area.minY * scale), scale: scale))
            let reference = try XCTUnwrap(CanvasGPUView.raster(board: page, graph: page.scene, excluding: nil,
                background: "FFFFFF", area: CGRect(origin: area.origin, size: CGSize(width: 320 / scale, height: 180 / scale)), density: scale,
                appearance: NSAppearance(named: .aqua)!))
            let a = try pixels(actual), b = try pixels(reference)
            XCTAssertGreaterThan(stride(from: 0, to: b.count, by: 4).filter { b[$0] < 80 && b[$0+3] > 100 }.count, 100,
                                 "The comparison crop must actually contain glyph ink")
            let mean = zip(a, b).reduce(0.0) { $0 + Double(abs(Int($1.0) - Int($1.1))) } / Double(a.count * 255)
            print("METAL_VECTOR_PARITY zoom=\(zoom) mean=\(mean)")
            XCTAssertLessThan(mean, 0.035, "Text baselines, clipping and paint must agree at \(zoom)x")
            if zoom == 4 {
                try NSBitmapImageRep(cgImage: actual).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/cr-metal-text.png"))
                try NSBitmapImageRep(cgImage: reference).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/cr-reference-text.png"))
            }
        }
    }
    @MainActor func testTightLineHeightKeepsInkAboveFirstLineFragment() async throws {
        var title = Layer(kind: .text, name: "Naslov", x: 30, y: 20, width: 640, height: 190,
                          text: "Prvi radni dan\nu State Farmu", fontSize: 78, bold: true)
        title.fontName = "HelveticaNeue-Bold"
        title.setFills([LayerPaint("231B20")])
        title.setLineHeight(from: "52,8%")
        let size = CGSize(width: 700, height: 240)
        let page = Artboard(width: size.width, height: size.height, transparent: true, layers: [title])
        let gpu = try await prepare(page, size: size)
        let image = try XCTUnwrap(gpu.readback(size: size, origin: .zero, scale: 1))
        let bitmap = NSBitmapImageRep(cgImage: image)
        let firstInk = Int(title.textOutline().boundingBoxOfPath.minY.rounded(.down))
        let lineTop = Int(title.textDrawingRect.minY)
        XCTAssertLessThan(firstInk + 4, lineTop)
        let darkPixels = (firstInk..<lineTop).reduce(0) { count, y in
            count + (30..<620).filter { x in
                guard let color = bitmap.colorAt(x: x, y: y) else { return false }
                return color.alphaComponent > 0.8 && color.redComponent < 0.3
            }.count
        }
        XCTAssertGreaterThan(darkPixels, 200)
    }

    @MainActor func testFractionalImageBoundaryDoesNotDrawItsMipAverageOverTransparentPixels() async throws {
        let source = Artboard(width: 160, height: 80, transparent: true, layers: [
            Layer(kind: .rectangle, name: "Inset", x: 12, y: 10, width: 136, height: 60, fill: "FFFFFF")])
        var image = Layer(kind: .image, name: "Transparent margins", x: 20, y: 10608, width: 160, height: 80)
        image.setFills([LayerPaint(image: try BoardRenderer.png(source), stretch: true)])
        let page = Artboard(transparent: true, layers: [image])
        let gpu = try await prepare(page)
        for phase: CGFloat in [0.15, 0.45, 0.75] {
            let origin = CGPoint(x: 8 + phase, y: 8 - image.y * 1.45 + phase)
            let rendered = try XCTUnwrap(gpu.readback(size: CGSize(width: 300, height: 150), origin: origin, scale: 1.45))
            let bitmap = NSBitmapImageRep(cgImage: rendered)
            for x in [37, 38, 267, 268, 269] {
                XCTAssertLessThan(try XCTUnwrap(bitmap.colorAt(x: x, y: 46)).alphaComponent, 0.02)
            }
            XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: 100, y: 46)).alphaComponent, 0.95)
        }
    }

    @MainActor func testNativeImageTextureAndEffectGroupKeepCompleteCoverage() async throws {
        let source = Artboard(width: 80, height: 80, background: "FFFFFF", layers: [
            Layer(kind: .rectangle, name: "Red", x: 0, y: 0, width: 40, height: 40, fill: "FF0000"),
            Layer(kind: .rectangle, name: "Blue", x: 40, y: 40, width: 40, height: 40, fill: "0000FF")])
        let data = try BoardRenderer.png(source)
        var photo = Layer(kind: .image, name: "Image", x: 20000, y: 0, width: 80, height: 80)
        photo.setFills([LayerPaint(image: data, stretch: true)])
        var frame = Layer(kind: .frame, name: "Alpha group", x: 0, y: 0, width: 80, height: 80, fill: "FF0000")
        frame.opacity = 0.5
        var child = Layer(kind: .rectangle, name: "Overlap", x: 40, y: 40, width: 40, height: 40, fill: "0000FF")
        child.parentID = frame.id
        let page = Artboard(width: 320, height: 240, transparent: true, layers: [frame, child, photo])
        let gpu = try await prepare(page)
        XCTAssertEqual(gpu.current?.rasterCount, 1)
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(gpu.readback(size: CGSize(width: 80, height: 80), origin: CGPoint(x: -20000, y: 0), scale: 1)))
        XCTAssertGreaterThan(try XCTUnwrap(image.colorAt(x: 10, y: 10)).redComponent, 0.99)
        XCTAssertGreaterThan(try XCTUnwrap(image.colorAt(x: 70, y: 70)).blueComponent, 0.99)
        let group = NSBitmapImageRep(cgImage: try XCTUnwrap(gpu.readback(size: CGSize(width: 80, height: 80), origin: .zero, scale: 1)))
        XCTAssertEqual(try XCTUnwrap(group.colorAt(x: 60, y: 60)).alphaComponent, 0.5, accuracy: 0.01)
        XCTAssertGreaterThan(try XCTUnwrap(group.colorAt(x: 60, y: 60)).blueComponent, 0.99)
    }
    @MainActor func testPaintsRotatedClippingAndRichTextPreserveAppearance() async throws {
        var frame = Layer(kind: .frame, name: "Clip", x: 35, y: 30, width: 230, height: 160, fill: "EEEEEE")
        frame.corner = 20; frame.setAngle(13)
        var layers = [frame]
        for (index, kind) in [PaintKind.linear, .radial, .angular, .diamond, .pattern].enumerated() {
            var layer = Layer(kind: .ellipse, name: kind.rawValue, x: Double(index % 3) * 80 - 10,
                              y: Double(index / 3) * 90 - 10, width: 90, height: 90)
            layer.parentID = frame.id
            var paint = LayerPaint("F04040"); paint.kind = kind; paint.angle = 30; paint.radialAspect = 0.7
            paint.stops = [ColorStop(hex: "F04040", position: 0), ColorStop(hex: "2050D0", position: 1)]
            paint.tile = .stripes; layer.setFills([paint]); layers.append(layer)
        }
        var text = Layer(kind: .text, name: "Rich", x: 10, y: 200, width: 300, height: 35, fill: "FF0000", text: "Red Blue", fontSize: 22)
        text.textRuns = [TextRun(location: 4, length: 4, fontName: text.font.fontName, size: 22, color: "0000FF")]
        layers.append(text)
        let page = Artboard(width: 320, height: 240, transparent: true, layers: layers)
        let gpu = try await prepare(page)
        XCTAssertEqual(gpu.current?.rasterCount, 0)
        let actual = try XCTUnwrap(gpu.readback(size: CGSize(width: 640, height: 480), origin: .zero, scale: 2))
        let reference = try XCTUnwrap(CanvasGPUView.raster(board: page, graph: page.scene, excluding: nil,
            background: "FFFFFF", area: page.rect, density: 2, appearance: NSAppearance(named: .aqua)!))
        let a = try pixels(actual), b = try pixels(reference)
        let mean = zip(a, b).reduce(0.0) { $0 + Double(abs(Int($1.0) - Int($1.1))) } / Double(a.count * 255)
        print("METAL_PAINT_PARITY mean=\(mean)")
        XCTAssertLessThan(mean, 0.02)
        try NSBitmapImageRep(cgImage: actual).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/cr-metal-paints.png"))
        try NSBitmapImageRep(cgImage: reference).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/cr-reference-paints.png"))
    }
    @MainActor func testPackagedDeviceModelsLoadWithoutFallback() throws {
        for device in MockupDevice.allCases {
            var recipe = MockupRecipe(); recipe.device = device
            let url = try MockupModelStore.url(for: device.assetName)
            XCTAssertEqual(url.pathExtension, "usdz")
            let scene = MockupScene(recipe, textureLimit: 256)
            XCTAssertFalse(scene.modelLoadFailed, device.rawValue)
        }
    }
    func testPackedModelRoundTripAndCacheReuse() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = Data((0..<100000).map { UInt8($0 % 251) })
        let packed = folder.appendingPathComponent("test.usdz.lzfse")
        try (original as NSData).compressed(using: .lzfse).write(to: packed)
        let url = try MockupModelStore.unpack(packed, cache: folder.appendingPathComponent("cache"))
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try MockupModelStore.unpack(packed, cache: folder.appendingPathComponent("cache")), url)
    }
}
