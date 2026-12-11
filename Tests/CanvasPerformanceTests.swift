import XCTest
import SwiftUI
@testable import CreativeRoom

final class CanvasPerformanceTests: XCTestCase {
    static var enabled: Bool { ProcessInfo.processInfo.environment["ROOM_PERF"] == "1" }
    private func sixKImage() throws -> Data {
        let url = URL(fileURLWithPath:"/tmp/CR-six-k-perf.png")
        if !FileManager.default.fileExists(atPath:url.path) {
            var page = Artboard(name:"6K photo",width:6144,height:4608,background:"202023",layers:[])
            var layer = Layer(kind:.rectangle,name:"Image",x:0,y:0,width:6144,height:4608)
            var paint = LayerPaint("7955E5"); paint.kind = .linear
            paint.stops = [ColorStop(hex:"7955E5",position:0),ColorStop(hex:"D4F5C5",position:1)]
            layer.setFills([paint])
            page.layers = [layer]
            try BoardRenderer.png(page).write(to:url)
        }
        return try Data(contentsOf: url)
    }

    /// A 6K imported/photo fill at typical fit-to-window zoom, with real canvas drawing.
    @MainActor func testSixKImageDrawingTrace() throws {
        guard Self.enabled else { throw XCTSkip("Opt-in large-image benchmark") }
        let data = try sixKImage()
        let canvas = DrawingView(frame:CGRect(x:0,y:0,width:1000,height:750))
        canvas.needsFit = false; canvas.scale = 0.15
        var layer = Layer(kind:.image,name:"6K image",x:-3072,y:-2304,width:6144,height:4608)
        layer.setFills([LayerPaint(image:data,stretch:true)])
        canvas.board.layers = [layer]
        let cg = try XCTUnwrap(CGContext(data:nil,width:2000,height:1500,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext:cg,flipped:true)
        cg.translateBy(x:0,y:1500);cg.scaleBy(x:2,y:-2)
        for mode in ["pan","zoom"] {
            var times:[Double] = []
            for i in 0..<48 {
                autoreleasepool {
                    if mode == "pan" { cg.translateBy(x:1,y:0) }
                    else { canvas.scale = 0.12+Double(i)*0.001 }
                    let start = CACurrentMediaTime()
                    canvas.draw(canvas.bounds);cg.flush()
                    times.append((CACurrentMediaTime()-start)*1000)
                }
            }
            let warm = times.dropFirst(4).sorted()
            print("SIX_K_TRACE \(mode) median=\(warm[warm.count/2]) p95=\(warm[warm.count*95/100]) ms")
        }
    }
    @MainActor func testImageLevelsPreserveSourceAndReuseDecodedPixels() throws {
        let source = Artboard(name:"Source",width:6144,height:4608,background:"FFFFFF",layers:[
            Layer(kind:.rectangle,name:"Red",x:0,y:0,width:3072,height:4608,fill:"FF0000")])
        let data = try BoardRenderer.png(source)
        ImageRasterCache.clear()
        let preview = try XCTUnwrap(ImageRasterCache.image(data,pixels:1700))
        let bitmap = try XCTUnwrap(preview.cgImage(forProposedRect:nil,context:nil,hints:nil))
        XCTAssertEqual(bitmap.width,2048); XCTAssertEqual(bitmap.height,1536)
        XCTAssertEqual(preview.size,CGSize(width:6144,height:4608))
        XCTAssertTrue(preview === ImageRasterCache.image(data,pixels:1800))
        let full = try XCTUnwrap(ImageRasterCache.image(data))
        XCTAssertEqual(full.cgImage(forProposedRect:nil,context:nil,hints:nil)?.width,6144)
        XCTAssertTrue(full === ImageRasterCache.image(data))
        // Editing/exports retain original pixels, rather than serializing the preview.
        var layer = Layer(kind:.image,name:"Image",x:0,y:0,width:6144,height:4608)
        layer.setFills([LayerPaint(image:data,stretch:true)])
        let page = Artboard(name:"Export",width:6144,height:4608,background:"FFFFFF",layers:[layer])
        let exported = try XCTUnwrap(NSBitmapImageRep(data:BoardRenderer.png(page)))
        XCTAssertEqual(exported.pixelsWide,6144); XCTAssertEqual(exported.pixelsHigh,4608)
        XCTAssertGreaterThan(try XCTUnwrap(exported.colorAt(x:100,y:100)).redComponent,0.99)
        XCTAssertLessThan(try XCTUnwrap(exported.colorAt(x:100,y:100)).greenComponent,0.01)
        XCTAssertEqual(layer.paint?.imageData,data)
        var adjust = ImageAdjustments(); adjust.exposure = -0.2
        let smallAdjusted = try XCTUnwrap(adjust.render(data,original:preview))
        let largeAdjusted = try XCTUnwrap(adjust.render(data,original:full))
        XCTAssertEqual(smallAdjusted.cgImage(forProposedRect:nil,context:nil,hints:nil)?.width,2048)
        XCTAssertEqual(largeAdjusted.cgImage(forProposedRect:nil,context:nil,hints:nil)?.width,6144)
    }
    @MainActor func testGPUSurfacePreservesColorsAlphaAndInvalidatesEdits() async throws {
        let gpu = try XCTUnwrap(CanvasGPUView(canvasFrame: CGRect(x: 0, y: 0, width: 100, height: 100)))
        var bottom = Layer(kind: .rectangle, name: "Blue", x: 50, y: 50, width: 50, height: 50, fill: "0000FF")
        bottom.opacity = 0.5
        var page = Artboard(width: 100, height: 100, transparent: true, layers: [
            Layer(kind: .rectangle, name: "Red", x: 0, y: 0, width: 50, height: 50, fill: "FF0000"), bottom])
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        func update(_ revision: UInt64, _ origin: CGPoint = .zero, _ zoom: CGFloat = 1) -> Bool {
            gpu.update(board: page, graph: page.scene, revision: revision, excluding: nil, background: "FFFFFF",
                       origin: origin, scale: zoom, backingScale: 2, appearance: appearance)
        }
        func awaitSurface(_ revision: UInt64) async throws {
            for _ in 0..<200 {
                if gpu.current?.revision == revision { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("GPU surface did not finish")
        }
        XCTAssertFalse(update(1))
        try await awaitSurface(1)
        XCTAssertTrue(gpu.preparedOffMainThread)
        XCTAssertTrue(try XCTUnwrap(gpu.current).draws.allSatisfy { $0.mask == nil })
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(gpu.current).density, 4)
        let image = try XCTUnwrap(gpu.readback(size: CGSize(width: 200, height: 200), origin: .zero, scale: 2))
        let bitmap = NSBitmapImageRep(cgImage: image)
        let top = try XCTUnwrap(bitmap.colorAt(x: 25, y: 25)?.usingColorSpace(.sRGB))
        let lower = try XCTUnwrap(bitmap.colorAt(x: 150, y: 150)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(top.redComponent, 0.99); XCTAssertLessThan(top.blueComponent, 0.01)
        XCTAssertGreaterThan(lower.blueComponent, 0.99); XCTAssertEqual(lower.alphaComponent, 0.5, accuracy: 0.01)
        XCTAssertEqual(bitmap.colorAt(x: 150, y: 25)?.alphaComponent, 0)
        let count = gpu.preparedSurfaceCount
        for i in 0..<40 { XCTAssertTrue(update(1, CGPoint(x: i, y: i / 2), 1 + CGFloat(i) / 400)) }
        XCTAssertEqual(gpu.preparedSurfaceCount, count, "Camera movement must reuse the GPU surface")
        page.layers[0].fill = "00FF00"
        XCTAssertFalse(update(2), "An old document revision must never be reused after an edit")
        try await awaitSurface(2)
        let edited = NSBitmapImageRep(cgImage: try XCTUnwrap(gpu.readback(size: CGSize(width: 200, height: 200), origin: .zero, scale: 2)))
        let reference = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(page, scale: 2)))
        XCTAssertEqual(try XCTUnwrap(edited.colorAt(x: 25, y: 25)?.usingColorSpace(.sRGB)).greenComponent,
                       try XCTUnwrap(reference.colorAt(x: 25, y: 25)?.usingColorSpace(.sRGB)).greenComponent, accuracy: 0.005)
        // Rapid edits must coalesce without publishing stale work or stranding a decode group.
        for revision in UInt64(3)...5 { page.layers[0].fill = revision == 5 ? "0000FF" : "FF0000"; _ = update(revision) }
        try await awaitSurface(5)
        let latest = NSBitmapImageRep(cgImage: try XCTUnwrap(gpu.readback(size: CGSize(width: 200, height: 200), origin: .zero, scale: 2)))
        XCTAssertGreaterThan(try XCTUnwrap(latest.colorAt(x: 25, y: 25)?.usingColorSpace(.sRGB)).blueComponent, 0.99)
        gpu.suspend()
    }

    @MainActor func testGPUCanvasCameraTrace() async throws {
        guard Self.enabled else { throw XCTSkip("Opt-in GPU canvas benchmark") }
        let data = try sixKImage()
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 1000, height: 750))
        canvas.needsFit = false; canvas.scale = 0.15; canvas.wantsLayer = true
        var layer = Layer(kind: .image, name: "6K", x: -3072, y: -2304, width: 6144, height: 4608)
        layer.setFills([LayerPaint(image: data, stretch: true)]); canvas.board.layers = [layer]
        let window = NSWindow(contentRect: canvas.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas; window.makeKeyAndOrderFront(nil)
        defer { canvas.gpuCanvas?.suspend(); window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(100))
        for mode in ["CoreGraphics", "Metal"] {
            canvas.scale = 0.15
            if mode == "Metal" {
                canvas.enableGPUCanvas(); canvas.needsDisplay = true; canvas.displayIfNeeded()
                for _ in 0..<300 {
                    if canvas.gpuCanvas?.current != nil { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertNotNil(canvas.gpuCanvas?.current)
                canvas.needsDisplay = true; canvas.displayIfNeeded()
            }
            var times: [Double] = []
            let prepared = canvas.gpuCanvas?.preparedSurfaceCount
            for i in 0..<48 {
                canvas.scale = 0.15 + CGFloat(i) * 0.0003
                let start = CACurrentMediaTime()
                canvas.needsDisplay = true; canvas.displayIfNeeded()
                times.append((CACurrentMediaTime() - start) * 1000)
                try await Task.sleep(for: .milliseconds(8))
            }
            let sorted = times.dropFirst(4).sorted()
            print("GPU_CAMERA_TRACE \(mode) median=\(sorted[sorted.count/2]) p95=\(sorted[sorted.count*95/100]) ms")
            if mode == "Metal" { XCTAssertEqual(canvas.gpuCanvas?.preparedSurfaceCount, prepared) }
        }
    }

    @MainActor private final class Sweep: NSObject {
        let canvas: DrawingView
        var times: [CFTimeInterval] = []
        init(_ canvas: DrawingView) { self.canvas = canvas }
        @objc func step(_ link: CADisplayLink) {
            times.append(CACurrentMediaTime())
            canvas.scale = 1 + 0.20*sin(Double(times.count)*0.026)
            canvas.needsDisplay = true
            canvas.displayIfNeeded()
        }
    }
    @MainActor func testWindowRefreshDuringZoom() async throws {
        guard Self.enabled else { throw XCTSkip("Opt-in display link test") }
        let canvas = DrawingView(frame:CGRect(x:0,y:0,width:1000,height:680))
        canvas.needsFit = false
        var page = Artboard()
        for i in 0..<480 { page.layers.append(Layer(kind:i%5 == 0 ? .text : .rectangle,name:"Cell",x:Double((i%30)*36-540),y:Double((i/30)*45-360),width:30,height:30,fontSize:12)) }
        canvas.board = page; canvas.wantsLayer = true
        let window = NSWindow(contentRect:canvas.bounds,styleMask:[.titled],backing:.buffered,defer:false)
        window.contentView = canvas; window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        let sweep = Sweep(canvas), link = canvas.displayLink(target:sweep,selector:#selector(Sweep.step(_:)))
        let hz = Float(window.screen?.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum:min(hz,60),maximum:hz,preferred:hz)
        link.add(to:.main,forMode:.common)
        defer { link.invalidate() }
        try await Task.sleep(for:.seconds(2))
        let samples = sweep.times.dropFirst(10)
        let intervals = zip(samples,samples.dropFirst()).map { ($1-$0)*1000 }.sorted()
        let first = try XCTUnwrap(samples.first), last = try XCTUnwrap(samples.last)
        XCTAssertGreaterThan(intervals.count,5)
        print("CANVAS_WINDOW display=\(Int(hz)) Hz measured=\(Double(samples.count-1)/(last-first)) callbacks/s p95=\(intervals[intervals.count*95/100]) ms")
    }
    /// Time one input step plus synchronous layout and display in the full editor.
    @MainActor func testEditorScrollAndZoomTrace() async throws {
        guard Self.enabled else { throw XCTSkip("Opt-in editor interaction benchmark") }
        var design = Design()
        design.boards[0].layers = (0..<240).map { i in
            Layer(kind: i.isMultiple(of: 5) ? .text : .rectangle, name: "Item \(i)",
                  x: Double(i%20)*45, y: Double(i/20)*36, width: 40, height: 30)
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DocumentViewportStore(defaults: defaults)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store.attach(file)
        let host = NSHostingView(rootView: Editor(document: .constant(design), title: "Scrolling", viewport: store))
        let window = NSWindow(contentRect: CGRect(x: 40, y: 40, width: 1150, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(250))
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            (view as? T) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
        }
        let canvas = try XCTUnwrap(find(DrawingView.self, in: host))
        let layers = try XCTUnwrap(find(LayerRowPointer.Handle.self, in: host)?.enclosingScrollView)
        let initialZoom = canvas.scale
        for phase in ["layers", "zoom", "inspector"] {
            var scroll = layers
            if phase == "inspector" {
                let handle = try XCTUnwrap(find(LayerRowPointer.Handle.self, in: layers))
                handle.actions?.select([])
                try await Task.sleep(for: .milliseconds(150))
                func inspectorScroll(in view: NSView) -> NSScrollView? {
                    if let panel = view as? NSScrollView,
                       panel.convert(panel.bounds, to: host).midX > host.bounds.width * 0.75,
                       panel.contentView.documentRect.height > panel.contentView.bounds.height + 30 { return panel }
                    return view.subviews.lazy.compactMap { inspectorScroll(in: $0) }.first
                }
                scroll = try XCTUnwrap(inspectorScroll(in: host))
            }
            let clip = scroll.contentView
            let distance = min(CGFloat(810), clip.documentRect.height - clip.bounds.height)
            var samples: [Double] = []
            for i in 1...90 {
                let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                  wheel1: i <= 45 ? -1 : 1, wheel2: 0, wheel3: 0))
                wheel.flags = .maskCommand
                let event = try XCTUnwrap(NSEvent(cgEvent: wheel))
                let start = CACurrentMediaTime()
                if phase != "zoom" {
                    clip.scroll(to: CGPoint(x: 0, y: distance * CGFloat(i)/90))
                    scroll.reflectScrolledClipView(clip)
                } else {
                    canvas.scrollWheel(with: event)
                }
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                samples.append((CACurrentMediaTime()-start)*1000)
                if phase == "zoom", i == 45 { XCTAssertNotEqual(canvas.scale, initialZoom) }
                try await Task.sleep(for: .milliseconds(8))
            }
            if phase != "zoom" { XCTAssertGreaterThanOrEqual(clip.bounds.minY, distance - 1) }
            else { XCTAssertEqual(canvas.scale, initialZoom, accuracy: 0.001) }
            let sorted = samples.dropFirst(6).sorted()
            print("EDITOR_TRACE \(phase) median=\(sorted[sorted.count/2]) p95=\(sorted[sorted.count*95/100]) ms")
        }
    }

    @MainActor func testEditingBackdropInvalidatesCachedGlass() throws {
        let canvas = DrawingView(frame:CGRect(x:0,y:0,width:120,height:100))
        let back = Layer(kind:.rectangle,name:"Backdrop",x:-45,y:-30,width:90,height:60,fill:"FF0000")
        var glass = Layer(kind:.rectangle,name:"Glass",x:-25,y:-20,width:50,height:40,fill:"FFFFFF")
        glass.effects = [LayerEffect(kind:.glass, tintOpacity:0.05)]
        canvas.board.layers = [back,glass]
        let cg = try XCTUnwrap(CGContext(data:nil,width:120,height:100,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext:cg,flipped:true)
        cg.translateBy(x:0,y:100); cg.scaleBy(x:1,y:-1)
        func sample() throws -> NSColor {
            canvas.draw(canvas.bounds)
            let bitmap = NSBitmapImageRep(cgImage:try XCTUnwrap(cg.makeImage()))
            return try XCTUnwrap(bitmap.colorAt(x:60,y:48)?.usingColorSpace(.sRGB))
        }
        let cold = try sample(), warm = try sample()
        XCTAssertEqual(cold.redComponent,warm.redComponent,accuracy:0.01)
        XCTAssertGreaterThan(warm.redComponent,warm.blueComponent+0.4)
        canvas.board.layers[0].fill = "0000FF"
        let changed = try sample()
        XCTAssertGreaterThan(changed.blueComponent,changed.redComponent+0.4)
    }
    /// Opt-in: measures synchronous canvas drawing (not display/compositor FPS).
    @MainActor func testLargePageHitRegionsRespectPaintOrderZoomAndEdits() throws {
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        canvas.needsFit = false
        let bottom = Layer(kind: .rectangle, name: "Bottom", x: 0, y: 0, width: 80, height: 80)
        let top = Layer(kind: .ellipse, name: "Top", x: 0, y: 0, width: 80, height: 80)
        let distant = (0..<200).map { i in
            Layer(kind: .rectangle, name: "Tile", x: 1000 + Double(i), y: 0, width: 20, height: 20)
        }
        canvas.board.layers = [bottom, top] + distant
        var hovered: UUID?
        canvas.hoverChanged = { hovered = $0 }
        func move(_ x: CGFloat, _ y: CGFloat) throws {
            let point = canvas.convert(CGPoint(x: 300 + x * canvas.scale, y: 190 + y * canvas.scale), to: nil)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
            canvas.mouseMoved(with: event)
        }
        try move(40, 40)
        XCTAssertEqual(hovered, top.id)
        canvas.scale = 2
        try move(3, 3)
        XCTAssertEqual(hovered, bottom.id)
        canvas.board.layers = distant + [bottom, top]
        try move(40, 40)
        XCTAssertEqual(hovered, top.id)
        canvas.board.layers[201].x = 120
        try move(40, 40)
        XCTAssertEqual(hovered, bottom.id)
    }

    @MainActor func testCanvasDrawingTrace() throws {
        guard Self.enabled else {
            throw XCTSkip("Opt-in canvas drawing benchmark")
        }
        let canvas = DrawingView(frame:CGRect(x:0,y:0,width:1000,height:680))
        canvas.needsFit = false
        for i in 0..<480 { canvas.board.layers.append(Layer(kind:i % 5 == 0 ? .text : .rectangle,name:"Item \(i)",x:Double((i%30)*36-540),y:Double((i/30)*45-360),width:30,height:30,fontSize:12)) }
        let cg = try XCTUnwrap(CGContext(data:nil,width:2000,height:1360,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext:cg,flipped:true)
        cg.translateBy(x:0,y:1360); cg.scaleBy(x:2,y:-2)
        for mode in ["hover","pan","zoom"] {
            canvas.tool = .hand
            func mouse(_ type:NSEvent.EventType,_ x:Double) -> NSEvent {
                NSEvent.mouseEvent(with:type,location:CGPoint(x:x,y:100),modifierFlags:[],timestamp:0,windowNumber:0,context:nil,eventNumber:1,clickCount:1,pressure:0)!
            }
            if mode == "pan" { canvas.mouseDown(with:mouse(.leftMouseDown,100)) }
            var samples = [Double]()
            for i in 0..<48 {
                let r = mode == "hover" ? CGRect(x:Double(200+i),y:190,width:190,height:190) : canvas.bounds
                autoreleasepool {
                    let start = CACurrentMediaTime()
                    if mode == "pan" { canvas.mouseDragged(with:mouse(.leftMouseDragged,Double(100+i)*1.0)) }
                    if mode == "zoom" { canvas.scale = 1+Double(i)/140 }
                    cg.saveGState(); cg.clip(to:r); canvas.draw(r); cg.restoreGState(); cg.flush()
                    samples.append((CACurrentMediaTime()-start)*1000)
                }
            }
            if mode == "pan" { canvas.mouseUp(with:mouse(.leftMouseUp,147)) }
            samples.sort()
            print("CANVAS_TRACE \(mode) median=\(samples[24]) p95=\(samples[45]) ms")
        }
    }
}
