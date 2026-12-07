import AppKit
import MetalKit

/// Camera-independent artwork retained on the GPU. Moving beyond an old viewport
/// can no longer expose an unprepared strip: every published scene is complete.
final class CanvasGPUView: MTKView, MTKViewDelegate {
    private let commands: MTLCommandQueue
    private let painter: CanvasMetalPainter
    private let worker: OperationQueue = {
        let queue = OperationQueue(); queue.name = "studio.creativeroom.canvas.prepare"
        queue.maxConcurrentOperationCount = 1; queue.qualityOfService = .userInitiated
        return queue
    }()
    let memoryBudget: Int
    private(set) var current: CanvasMetalScene?
    private var pending: (id: UUID, revision: UInt64)?
    private var revision: UInt64 = 0
    private var failedRevision: UInt64?
    private var cameraOrigin = CGPoint.zero
    private var cameraScale: CGFloat = 1
    private(set) var preparedSurfaceCount = 0
    private(set) var preparedOffMainThread = false
    var ready: (() -> Void)?
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init?(canvasFrame: CGRect) {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue(),
              let painter = CanvasMetalPainter(device: device) else { return nil }
        self.commands = commands; self.painter = painter
        memoryBudget = Int(min(512 * 1024 * 1024, ProcessInfo.processInfo.physicalMemory / 32,
                               max(128 * 1024 * 1024, device.recommendedMaxWorkingSetSize / 16)))
        super.init(frame: canvasFrame, device: device)
        colorPixelFormat = .bgra8Unorm; depthStencilPixelFormat = .stencil8
        sampleCount = painter.samples; framebufferOnly = true
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        isPaused = true; enableSetNeedsDisplay = true; autoResizeDrawable = true
        (layer as? CAMetalLayer)?.isOpaque = false
        presentsWithTransaction = true
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        delegate = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(board: Artboard, graph: PageScene, revision: UInt64, excluding: UUID?, background: String,
                origin: CGPoint, scale: CGFloat, backingScale: CGFloat, appearance: NSAppearance) -> Bool {
        guard bounds.width > 0, bounds.height > 0, scale.isFinite, scale > 0, backingScale > 0,
              let device else { return false }
        let changed = self.revision != revision || cameraOrigin != origin || cameraScale != scale || isHidden
        self.revision = revision; cameraOrigin = origin; cameraScale = scale
        if changed { needsDisplay = true }
        let density = scale * backingScale * 2
        // Paths, glyphs and image textures are independent of the viewport. Only
        // effect rasters need refinement; retain their complete old scene meanwhile.
        if let current, current.revision == revision,
           current.rasterCount == 0 || current.density >= density * 0.8 { return true }
        if failedRevision == revision { return false }
        if pending?.revision != revision {
            let id = UUID(); pending = (id, revision)
            worker.cancelAllOperations()
            let operation = BlockOperation(), budget = memoryBudget
            operation.addExecutionBlock { [weak self, weak operation] in
                guard operation?.isCancelled == false else { return }
                let offMain = !Thread.isMainThread
                let scene = autoreleasepool {
                    CanvasMetalScene.prepare(board: board, graph: graph, revision: revision, excluding: excluding,
                        background: background, density: density, appearance: appearance, device: device, budget: budget,
                        cancelled: { operation?.isCancelled != false })
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.pending?.id == id, self.revision == revision else { return }
                    self.pending = nil
                    if let scene {
                        self.current = scene; self.preparedSurfaceCount += 1; self.preparedOffMainThread = offMain
                        self.failedRevision = nil
                    } else { self.failedRevision = revision }
                    self.ready?(); self.needsDisplay = true
                }
            }
            worker.addOperation(operation)
        }
        return current?.revision == revision
    }

    /// Full-quality preparation shared with regression tests. It never touches views.
    static func raster(board: Artboard, graph: PageScene, excluding: UUID?, background: String,
                       area: CGRect, density: CGFloat, appearance: NSAppearance) -> CGImage? {
        let w = max(1, Int(ceil(area.width * density))), h = max(1, Int(ceil(area.height * density)))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        appearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            context.translateBy(x: 0, y: CGFloat(h)); context.scaleBy(x: density, y: -density)
            context.translateBy(x: -area.minX, y: -area.minY)
            context.interpolationQuality = .high
            BoardRenderer.drawLayers(board.layers, excluding: excluding, background: background, children: graph.children)
        }
        return context.makeImage()
    }


    private(set) var presentedRevision: UInt64?

    func suspend() {
        worker.cancelAllOperations(); pending = nil; isHidden = true; presentedRevision = nil
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsDisplay = true }
    func draw(in view: MTKView) {
        guard let current, current.revision == revision,
              let drawable = currentDrawable, let pass = currentRenderPassDescriptor,
              let command = commands.makeCommandBuffer() else { return }
        pass.stencilAttachment.loadAction = .clear; pass.stencilAttachment.clearStencil = 0
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        painter.encode(current, into: encoder, size: bounds.size, origin: cameraOrigin, scale: cameraScale)
        encoder.endEncoding()
        command.commit()
        command.waitUntilScheduled()
        drawable.present()
        presentedRevision = revision
    }
    /// Offscreen render uses the identical MSAA/stencil pipeline as the live canvas.
    func readback(size: CGSize, origin: CGPoint, scale: CGFloat) -> CGImage? {
        guard let device, let current else { return nil }
        let width = Int(size.width), height = Int(size.height)
        func texture(_ format: MTLPixelFormat, samples: Int, readable: Bool) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.sampleCount = samples
            descriptor.textureType = samples > 1 ? .type2DMultisample : .type2D
            descriptor.usage = [.renderTarget]
            descriptor.storageMode = readable ? (device.hasUnifiedMemory ? .shared : .managed) : .private
            return device.makeTexture(descriptor: descriptor)
        }
        guard let output = texture(.bgra8Unorm, samples: 1, readable: true),
              let stencil = texture(.stencil8, samples: painter.samples, readable: false),
              let command = commands.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        if painter.samples > 1 {
            guard let multisample = texture(.bgra8Unorm, samples: painter.samples, readable: false) else { return nil }
            pass.colorAttachments[0].texture = multisample; pass.colorAttachments[0].resolveTexture = output
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else { pass.colorAttachments[0].texture = output; pass.colorAttachments[0].storeAction = .store }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.stencilAttachment.texture = stencil; pass.stencilAttachment.loadAction = .clear
        pass.stencilAttachment.storeAction = .dontCare; pass.stencilAttachment.clearStencil = 0
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        painter.encode(current, into: encoder, size: size, origin: origin, scale: scale)
        encoder.endEncoding()
        if !device.hasUnifiedMemory, let blit = command.makeBlitCommandEncoder() { blit.synchronize(resource: output); blit.endEncoding() }
        command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        output.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
