import XCTest
import CoreImage
@testable import CreativeRoom

final class AppearanceTests: XCTestCase {
    @MainActor func testCanvasDotsAdaptToThemeAndCustomBackgroundWithoutZooming() throws {
        let canvas = DrawingView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        canvas.board = Design().boards[0]
        canvas.needsFit = false
        let cg = try XCTUnwrap(CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        cg.translateBy(x: 0, y: 128); cg.scaleBy(x: 2, y: -2)
        func range() throws -> (min: CGFloat, max: CGFloat) {
            canvas.draw(canvas.bounds)
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(cg.makeImage()))
            var values: [CGFloat] = []
            var pixel = [Int](repeating: 0, count: bitmap.samplesPerPixel)
            for y in 8..<120 {
                for x in 8..<120 {
                    bitmap.getPixel(&pixel, atX: x, y: y)
                    values.append(CGFloat(pixel[0]) / 255)
                }
            }
            return (values.min()!, values.max()!)
        }
        canvas.appearance = NSAppearance(named: .aqua)
        let light = try range()
        XCTAssertGreaterThan(light.max, 0.95)
        XCTAssertLessThan(light.min, light.max - 0.10)
        canvas.appearance = NSAppearance(named: .darkAqua)
        let dark = try range()
        let expectedDark = try XCTUnwrap(NSColor(hex: "29282C").usingColorSpace(.sRGB)).redComponent
        XCTAssertEqual(dark.min, expectedDark, accuracy: 0.015)
        XCTAssertGreaterThan(dark.max, dark.min + 0.08)
        canvas.board.background = "FFFFFF"
        canvas.board.customCanvasBackground = true
        let customLight = try range()
        XCTAssertGreaterThan(customLight.max, 0.99)
        XCTAssertLessThan(customLight.min, customLight.max - 0.10)
        canvas.board.background = "000000"
        let customDark = try range()
        XCTAssertLessThan(customDark.min, 0.01)
        XCTAssertGreaterThan(customDark.max, 0.10)
    }

    func testRoundedFrameClipsFillAndOptionallyChildren() throws {
        var frame = Layer(kind: .frame, name: "Card", x: 5, y: 5, width: 40, height: 40, fill: "DD0000")
        frame.corner = 16
        let child = Layer(kind: .rectangle, name: "Corner", x: 0, y: 0, width: 8, height: 8, parentID: frame.id)
        for clipped in [true, false] {
            frame.clipsContent = clipped
            let board = Artboard(width: 50, height: 50, transparent: true, layers: [frame, child])
            let png = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(board)))
            XCTAssertEqual(png.colorAt(x: 6, y: 6)?.alphaComponent, clipped ? 0 : 1)
            XCTAssertEqual(png.colorAt(x: 43, y: 6)?.alphaComponent, 0)
            XCTAssertEqual(png.colorAt(x: 25, y: 25)?.alphaComponent, 1)
            XCTAssertEqual(board.scene.hit(at: CGPoint(x: 6, y: 6), tolerance: 0)?.id, clipped ? nil : child.id)
            let svg = try XMLDocument(data: SVGExport.data(for: board))
            XCTAssertEqual(try svg.nodes(forXPath: "//*[local-name()='svg']/*[local-name()='rect' and number(@rx)=16]").count, 1)
            XCTAssertEqual(try svg.nodes(forXPath: "//*[@clip-path]").count, clipped ? 1 : 0)
        }
    }

    func testIndependentCornersSurviveSavingAndClipChildrenAtCorrectPageCoordinates() throws {
        var frame = Layer(kind: .frame, name: "Card", x: 7, y: 9, width: 40, height: 30)
        frame.cornerRadii = CornerRadii(topLeft: 0, topRight: 16, bottomRight: 0, bottomLeft: 9)
        let child = Layer(kind: .rectangle, name: "Photo", x: 0, y: 0, width: 40, height: 30, parentID: frame.id)
        var design = Design()
        design.boards = [Artboard(width: 64, height: 54, transparent: true, layers: [frame, child])]
        let board = try Design.decode(design.encoded()).boards[0]
        XCTAssertEqual(board.layers.first?.cornerRadii, frame.cornerRadii)
        let png = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(board)))
        for (x, y, inside) in [(8, 10, true), (45, 10, false), (45, 37, true), (8, 37, false)] {
            XCTAssertEqual(png.colorAt(x: x, y: y)?.alphaComponent, inside ? 1 : 0)
            XCTAssertEqual(board.scene.hit(at: CGPoint(x: x, y: y), tolerance: 0)?.id, inside ? child.id : nil)
        }
        let svg = try XMLDocument(data: SVGExport.data(for: board))
        let clip = try XCTUnwrap(svg.nodes(forXPath: "//*[local-name()='clipPath']/*[local-name()='path']/@d").first?.stringValue)
        XCTAssertEqual(try svg.nodes(forXPath: "//*[local-name()='svg']/*[local-name()='path']/@d").first?.stringValue, clip)
        XCTAssertTrue(DevInspector.css(frame).contains("border-radius: 0px 16px 0px 9px"))
        let html = try FigmaClipboard.html(for: [frame])
        let copied = try FigmaClipboard.layers(from: FigmaKiwi.decode(XCTUnwrap(FigmaClipboard.archive(in: html))))
        XCTAssertEqual(copied.first?.cornerRadii, frame.cornerRadii)
    }

    func testEditingOneCornerPreservesTheOthersAndUniformEditRelinksThem() {
        var layer = Layer(kind: .rectangle, name: "Button", x: 0, y: 0, width: 40, height: 20)
        layer.corner = 8
        layer.numberVariables = ["radius": UUID(), "width": UUID()]
        NumberProperty.topRightRadius.write(30, to: &layer)
        XCTAssertEqual(layer.resolvedCorners.clockwise, [8, 30, 8, 8])
        XCTAssertNil(layer.numberVariables?["radius"])
        let bounds = layer.path().cgPath.boundingBoxOfPath
        XCTAssertEqual(bounds.minX, layer.rect.minX, accuracy: 1e-8)
        XCTAssertEqual(bounds.minY, layer.rect.minY, accuracy: 1e-8)
        XCTAssertEqual(bounds.maxX, layer.rect.maxX, accuracy: 1e-8)
        XCTAssertEqual(bounds.maxY, layer.rect.maxY, accuracy: 1e-8)
        layer.numberVariables?["topRightRadius"] = UUID()
        NumberProperty.radius.write(12, to: &layer)
        XCTAssertNil(layer.cornerRadii)
        XCTAssertNil(layer.numberVariables?["topRightRadius"])
        XCTAssertNotNil(layer.numberVariables?["width"])
        XCTAssertEqual(layer.resolvedCorners.clockwise, [12, 12, 12, 12])
    }

    func testLinearFillRoundTripAndEditableSVG() throws {
        var shape = Layer(kind: .rectangle, name: "Gradient", x: 0, y: 0, width: 80, height: 20)
        var paint = LayerPaint("FF0000")
        paint.kind = .linear
        paint.stops[1].hex = "0000FF"
        shape.paint = paint
        var design = Design()
        design.boards[0].layers = [shape]
        let saved = try Design.decode(design.encoded())
        XCTAssertEqual(saved.version, 4)
        XCTAssertEqual(saved.boards[0].layers[0].paint, paint)
        let art = try saved.boards[0].exportArea(selection: [shape.id])
        let svg = try XMLDocument(data: SVGExport.data(for: art))
        XCTAssertEqual(try svg.nodes(forXPath: "//*[local-name()='linearGradient']/*[local-name()='stop']").count, 2)
        let png = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(art)))
        let left = try XCTUnwrap(png.colorAt(x: 2, y: 10)?.usingColorSpace(.sRGB))
        let right = try XCTUnwrap(png.colorAt(x: 77, y: 10)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(left.redComponent, 0.85)
        XCTAssertGreaterThan(right.blueComponent, 0.85)
    }

    func testButtonLabelsKeepGlyphEdgesAtFractionalZoomWithSurfaceEffects() throws {
        var button = Layer(kind: .frame, name: "Button", x: 10.25, y: 11.75, width: 120, height: 38, fill: "FFFFFF")
        var label = Layer(kind: .text, name: "Label", x: 12, y: 8, width: 94, height: 23, fill: "151515", parentID: button.id)
        label.text = "Continue"
        label.fontSize = 14
        func glyphPixels(_ effect: EffectKind?) throws -> [Int] {
            button.effects = effect.map { [LayerEffect(kind: $0)] }
            let board = Artboard(width: 145, height: 64, layers: [button, label])
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(board, scale: 1.2)))
            var samples: [Int] = []
            var rgba = [Int](repeating: 0, count: bitmap.samplesPerPixel)
            for y in 21..<47 {
                for x in 23..<110 {
                    bitmap.getPixel(&rgba, atX: x, y: y)
                    samples.append(rgba[0])
                }
            }
            return samples
        }
        let reference = try glyphPixels(nil)
        XCTAssertTrue(reference.contains { $0 < 80 })
        for effect in [EffectKind.drop, .glass, .background] {
            let pixels = try glyphPixels(effect)
            XCTAssertLessThanOrEqual(zip(reference, pixels).map { abs($0 - $1) }.max() ?? 0, 2, effect.rawValue)
        }
    }

    func testShadowExtendsBeyondShapeWithCorrectOffset() throws {
        var shape = Layer(kind: .rectangle, name: "Tile", x: 10, y: 10, width: 20, height: 20, fill: "FF0000")
        var shadow = LayerEffect(kind: .drop)
        shadow.x = 8; shadow.y = 6; shadow.radius = 0; shadow.opacity = 1; shadow.hex = "0000FF"
        shape.effects = [shadow]
        let art = Artboard(width: 50, height: 50, transparent: true, layers: [shape])
        let png = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(art)))
        let side = try XCTUnwrap(png.colorAt(x: 33, y: 32)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(side.blueComponent, 0.95)
        XCTAssertGreaterThan(side.alphaComponent, 0.95)
        XCTAssertGreaterThan(try XCTUnwrap(png.colorAt(x: 16, y: 14)?.usingColorSpace(.sRGB)).redComponent, 0.95)
        XCTAssertEqual(png.colorAt(x: 33, y: 12)?.alphaComponent, 0)
    }

    private func patternSample(_ effects: [LayerEffect], x: Double = 20) throws -> NSBitmapImageRep {
        var tile = Layer(kind: .rectangle, name: "Ink", x: x, y: 12, width: 34, height: 68, fill: "FFFFFF")
        tile.effects = effects
        let art = Artboard(width: 110, height: 96, transparent: true, layers: [tile])
        return try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(art)))
    }

    func testNoiseAboveBlurGrainsTheHaloWithoutChangingItsAlpha() throws {
        let grain = LayerEffect(kind: .grain, opacity: 1, scale: 1, noiseMode: .mono, noiseDensity: 0.8)
        let blur = LayerEffect(kind: .blur, radius: 12)
        let original = try patternSample([blur]), atop = try patternSample([blur, grain]), below = try patternSample([grain, blur])
        func contrast(_ image: NSBitmapImageRep) throws -> CGFloat {
            let column = try (24..<69).map { y in
                let c = try XCTUnwrap(image.colorAt(x: 57, y: y)?.usingColorSpace(.sRGB))
                XCTAssertEqual(c.alphaComponent, try XCTUnwrap(original.colorAt(x: 57,y: y)).alphaComponent, accuracy: 0.008)
                return c.redComponent
            }
            return column.max()! - column.min()!
        }
        XCTAssertGreaterThan(try contrast(atop), 0.40)
        XCTAssertLessThan(try contrast(below), 0.20)
        XCTAssertEqual(atop.colorAt(x: 98, y: 48)?.alphaComponent, 0)
    }

    func testTextureClipsAtCurrentEdgeAndCastsDistressedShadow() throws {
        var texture = LayerEffect(kind: .texture, radius: 9, scale: 2, scaleY: 3)
        let rough = try patternSample([texture])
        texture.clipToShape = true
        let clipped = try patternSample([texture])
        let shadow = LayerEffect(kind: .drop, radius: 0, x: 44, y: 0, opacity: 1)
        let cast = try patternSample([texture, shadow])
        let ys = 22..<72
        func alpha(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) -> CGFloat { image.colorAt(x: x, y: y)!.alphaComponent }
        XCTAssertTrue(ys.contains { alpha(rough, 55, $0) > 0.4 })
        XCTAssertTrue(ys.allSatisfy { alpha(clipped, 55, $0) == 0 })
        XCTAssertTrue(ys.contains { alpha(clipped, 52, $0) < 0.7 })
        for y in ys { XCTAssertEqual(alpha(cast, 96, y), alpha(clipped, 52, y), accuracy: 0.02) }
    }

    func testNoiseSettingsRoundTripAndPatternMovesWithLayer() throws {
        let noise = LayerEffect(kind: .grain, opacity: 0.9, scale: 2, noiseMode: .duo, noiseDensity: 0.75,
                                secondHex: "FF0000", secondOpacity: 0.8, scaleY: 1)
        let copy = try JSONDecoder().decode(LayerEffect.self, from: JSONEncoder().encode(noise))
        XCTAssertEqual(noise, copy)
        let first = try patternSample([noise]), moved = try patternSample([copy], x: 29)
        var hasColor = false
        for y in 21..<70 {
            let a = try XCTUnwrap(first.colorAt(x: 31,y: y)?.usingColorSpace(.sRGB))
            let b = try XCTUnwrap(moved.colorAt(x: 40,y: y)?.usingColorSpace(.sRGB))
            XCTAssertEqual(a.redComponent, b.redComponent, accuracy: 0.005)
            XCTAssertEqual(a.greenComponent, b.greenComponent, accuracy: 0.005)
            if a.redComponent - a.greenComponent > 0.08 { hasColor = true }
        }
        XCTAssertTrue(hasColor)
    }

    func testNativeShaderAppearanceModesAndIntensity() throws {
        let context = CIContext(options: [.cacheIntermediates:false]), rect = ShaderSwatches.bounds
        let input = ShaderSwatches.sample
        func bytes(_ image: CIImage) -> Data {
            var data = Data(count:Int(rect.width*rect.height)*4)
            data.withUnsafeMutableBytes { ptr in
                context.render(image,toBitmap:ptr.baseAddress!,rowBytes:Int(rect.width)*4,bounds:rect,format:.RGBA8,
                               colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!)
            }
            return data
        }
        let original = bytes(input)
        var looks = Set<Data>()
        for preset in ShaderPreset.allCases {
            var settings = ShaderSettings(preset)
            func render() -> Data {
                bytes(ShaderRenderer.render(settings,on:input,extent:rect,layer:rect,density:1))
            }
            let pixels = render()
            XCTAssertGreaterThan(zip(original,pixels).filter { abs(Int($0)-Int($1)) > 8 }.count,60,preset.rawValue)
            XCTAssertTrue(looks.insert(pixels).inserted,preset.rawValue)
            XCTAssertTrue(stride(from:3,to:pixels.count,by:4).contains { pixels[$0] > 180 },preset.rawValue)
            func checkControl(_ key: WritableKeyPath<ShaderSettings, Double>, _ value: Double,
                              file: StaticString = #filePath, line: UInt = #line) {
                let saved = settings[keyPath: key]
                settings[keyPath: key] = value
                XCTAssertNotEqual(render(), pixels, "\(preset.rawValue) / \(key)", file: file, line: line)
                settings[keyPath: key] = saved
            }
            checkControl(\.mix, 0.4)
            if preset.sizeLabel != nil { checkControl(\.size, 18) }
            if preset.detailLabel != nil { checkControl(\.detail, 0.2) }
            if settings.usesAngle { checkControl(\.angle, 70) }
            if preset.centerControl {
                checkControl(\.centerX, 0.3)
                checkControl(\.centerY, 0.7)
            }
            if preset == .adjust {
                checkControl(\.exposure, 1)
                checkControl(\.saturation, 0)
            }
            var variations = Set([pixels])
            for mode in preset.modes.indices.dropFirst() {
                settings.mode = mode
                let varied = render()
                XCTAssertNotEqual(varied,original,preset.modes[mode])
                XCTAssertTrue(variations.insert(varied).inserted,preset.rawValue + ": " + preset.modes[mode])
            }
            settings.mix = 0
            XCTAssertEqual(render(),original,preset.rawValue)
        }
    }

    func testEveryNativeShaderSurvivesDocumentRoundTripAndChangesPNGExport() throws {
        let bounds = ShaderSwatches.bounds
        let fixture = try XCTUnwrap(CIContext().createCGImage(ShaderSwatches.sample, from: bounds))
        var layer = Layer(kind: .image, name: "Shader sample", x: 0, y: 0,
                          width: bounds.width, height: bounds.height)
        layer.imageData = try XCTUnwrap(NSBitmapImageRep(cgImage: fixture).representation(using: .png, properties: [:]))
        var design = Design()
        design.boards = [Artboard(width: bounds.width, height: bounds.height, transparent: true, layers: [layer])]
        let unfiltered = try BoardRenderer.png(design.boards[0])
        var exports = Set<Data>()
        for preset in ShaderPreset.allCases {
            let effect = LayerEffect(kind: .shader, shader: ShaderSettings(preset))
            design.boards[0].layers[0].effects = [effect]
            let reopened = try Design.decode(design.encoded()).boards[0]
            XCTAssertEqual(reopened.layers[0].effects, [effect], preset.rawValue)
            let png = try BoardRenderer.png(reopened)
            XCTAssertNotEqual(png, unfiltered, preset.rawValue)
            XCTAssertTrue(exports.insert(png).inserted, preset.rawValue)
        }
    }

    func testShaderStackRoundTripsAndExportRespectsOrderAndVisibility() throws {
        let ink = LayerEffect(kind:.shader,shader:ShaderSettings(.gradient))
        var halftone = ShaderSettings(.halftone)
        halftone.parameters = ["clipToAlpha": .flag(true)]
        let printDots = LayerEffect(kind:.shader,shader:halftone)
        var subject = Layer(kind:.ellipse,name:"Dot",x:8,y:8,width:64,height:64,fill:"FF6622")
        func export(_ stack: [LayerEffect]) throws -> Data {
            subject.effects = stack
            var design = Design()
            design.boards = [Artboard(width:80,height:80,transparent:true,layers:[subject])]
            let saved = try Design.decode(design.encoded())
            XCTAssertEqual(saved.version, stack.contains { $0.shader?.parameters != nil } ? 13 : 12)
            XCTAssertEqual(saved.boards[0].layers[0].effects,stack)
            return try BoardRenderer.png(saved.boards[0])
        }
        XCTAssertNotEqual(try export([ink,printDots]),try export([printDots,ink]))
        var off = printDots; off.enabled = false
        XCTAssertEqual(try export([ink,off]),try export([ink]))
    }

    func testLargeBlursSurviveSaveAndAffectDistantPixels() throws {
        let edge = Layer(kind: .rectangle, name: "Light", x: -1900, y: -2000, width: 2000, height: 4000, fill: "FFFFFF")
        for kind in [EffectKind.blur, .background] {
            var subject = edge
            var layers = [Layer]()
            if kind == .background {
                layers.append(edge)
                subject = Layer(kind: .rectangle, name: "Lens", x: 350, y: 0, width: 100, height: 64)
                subject.setFills([])
            }
            subject.effects = [LayerEffect(kind: kind, radius: 2000)]
            layers.append(subject)
            var design = Design()
            design.boards = [Artboard(width: 450, height: 64, background: "000000", layers: layers)]
            let board = try XCTUnwrap(Design.decode(design.encoded()).boards.first)
            XCTAssertEqual(board.layers.last?.effects?.first?.radius, 2000)
            let image = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(board)))
            let sample = try XCTUnwrap(image.colorAt(x: 400, y: 32)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(sample.redComponent, 0.1, "A blur clamped to 100 cannot reach this pixel: \(kind)")
            if kind == .background {
                XCTAssertLessThan(try XCTUnwrap(image.colorAt(x: 300, y: 32)).redComponent, 0.01)
            }
        }
    }

    func testBackdropBlurSamplesEarlierSiblingAndStaysInsideShape() throws {
        let white = Layer(kind: .rectangle, name: "Light", x: 0, y: 0, width: 40, height: 40, fill: "FFFFFF")
        let black = Layer(kind: .rectangle, name: "Dark", x: 40, y: 0, width: 40, height: 40, fill: "000000")
        var lens = Layer(kind: .rectangle, name: "Lens", x: 14, y: 9, width: 48, height: 23)
        var transparent = LayerPaint("FFFFFF"); transparent.stops[0].alpha = 0
        lens.paint = transparent; lens.effects = [LayerEffect(kind: .background, radius: 8)]
        let art = Artboard(width: 80, height: 40, layers: [white, black, lens])
        let png = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(art)))
        let sample = try XCTUnwrap(png.colorAt(x: 41, y: 18)?.usingColorSpace(.sRGB)).redComponent
        XCTAssertGreaterThan(sample, 0.1)
        XCTAssertLessThan(sample, 0.95)
        XCTAssertLessThan(try XCTUnwrap(png.colorAt(x: 41, y: 3)?.usingColorSpace(.sRGB)).redComponent, 0.01)
    }

    func testBackdropOnNestedTintedEllipseBlursOnlyTheContentUnderIt() throws {
        let frame = Layer(kind: .frame, name: "Card", x: 8, y: 9, width: 80, height: 40, fill: "FFFFFF")
        let stripe = Layer(kind: .rectangle, name: "Edge", x: 40, y: 0, width: 40, height: 40, fill: "000000", parentID: frame.id)
        func sample(_ kind: EffectKind?, opacity: Double) throws -> [CGFloat] {
            var lens = Layer(kind: .ellipse, name: "Lens", x: 13, y: 6, width: 54, height: 28, fill: "8058F5", parentID: frame.id)
            if let kind { lens.effects = [LayerEffect(kind: kind, radius: 12)] }
            lens.opacity = opacity
            let page = Artboard(width: 96, height: 60, layers: [frame, stripe, lens])
            let image = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(page)))
            return try [(47,29), (48,29), (32,29), (64,29), (47,11), (48,11)].map { x,y in
                try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).redComponent
            }
        }
        let plain = try sample(nil, opacity: 0.8), blur = try sample(.background, opacity: 0.8)
        XCTAssertLessThan(abs(blur[0]-blur[1]), abs(plain[0]-plain[1])*0.65)
        XCTAssertGreaterThan(blur[4]-blur[5], 0.95)
        let glass = try sample(.glass, opacity: 1)
        XCTAssertEqual(glass[2], glass[3], accuracy: 0.01, "Opaque paint covers the refracted backdrop")
        XCTAssertGreaterThan(glass[4]-glass[5], 0.95)
    }

    // Export of the native controls in the CreativeRoom – Glass calibration Figma file.
    // Each tile is 256 × 180, with the same 192 × 132 rounded rectangle at (32, 24).
    func testGlassAgainstFigmaReference() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "GlassCalibration", withExtension: "png"))
        let atlas = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)))
        var ramp = [Layer]()
        for x in 0..<256 {
            let gray = String(format: "%02X", x)
            ramp.append(Layer(kind: .rectangle, name: "Ramp", x: Double(x), y: 0, width: 1, height: 180, fill: String(repeating: gray, count: 3)))
        }
        let white = Layer(kind: .rectangle, name: "Step", x: 128, y: 0, width: 128, height: 180, fill: "FFFFFF")
        let samples: [(tile: Int, depth: Double, refraction: Double, dispersion: Double, intensity: Double, angle: Double, frost: Double)] = [
            (1,10,100,0,0,-45,0), (2,25,100,0,0,-45,0), (3,50,100,0,0,-45,0), (4,25,50,0,0,-45,0),
            (5,25,100,100,0,-45,0), (6,25,0,0,100,0,0), (7,25,0,0,100,-45,0), (8,25,0,0,100,90,0),
            (10,25,0,0,0,-45,8), (11,25,0,0,0,-45,24)
        ]
        for sample in samples {
            var layer = Layer(kind: .rectangle, name: "Lens", x: 32, y: 24, width: 192, height: 132)
            layer.corner = 32
            layer.setFills([])
            let optics = GlassOptics(angle: sample.angle, intensity: sample.intensity, refraction: sample.refraction,
                                     depth: sample.depth, dispersion: sample.dispersion, frost: sample.frost)
            layer.effects = [LayerEffect(kind: .glass, optics: optics)]
            let background = sample.tile <= 5 ? ramp : (sample.frost > 0 ? [white] : [])
            let data = try BoardRenderer.png(Artboard(width: 256, height: 180, background: "000000", layers: background + [layer]))
            let rendered = try XCTUnwrap(NSBitmapImageRep(data: data))
            let dx = sample.tile % 3 * 256, dy = sample.tile / 3 * 180
            var errors = [Double]()
            // Both axes and the first pixels inside the edge, where the signal is strongest.
            let points = (30...225).map { ($0,90) } + (22...157).map { (128,$0) }
            for (x,y) in points {
                let a = try XCTUnwrap(rendered.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let b = try XCTUnwrap(atlas.colorAt(x: dx+x, y: dy+y)?.usingColorSpace(.sRGB))
                for pair in [(a.redComponent,b.redComponent), (a.greenComponent,b.greenComponent), (a.blueComponent,b.blueComponent)] {
                    errors.append(abs(pair.0 - pair.1) * 255)
                }
            }
            XCTAssertLessThan(errors.reduce(0, +) / Double(errors.count), 3, "Reference tile \(sample.tile)")
            XCTAssertLessThan(errors.max() ?? 255, 12, "Reference tile \(sample.tile)")
        }
    }

    func testDeepGlassOverCrossedStripes() throws {
        var layers = (0..<16).map { i in Layer(kind: .rectangle, name: "Stripe", x: Double(8+i*24), y: 0,
                                                width: 9, height: 360, fill: i.isMultiple(of: 2) ? "28B8AF" : "AF8EFB") }
        layers += (0..<7).map { i in Layer(kind: .rectangle, name: "Line", x: 0, y: Double(15+i*48), width: 384, height: 5, fill: "F1F2F6") }
        var lens = Layer(kind: .rectangle, name: "Glass", x: 34, y: 25, width: 315, height: 309)
        lens.corner = 154.5
        lens.setFills([])
        lens.effects = [LayerEffect(kind: .glass, optics: GlassOptics(angle: -25, intensity: 100, refraction: 100,
                                                                      depth: 100, dispersion: 100, frost: 18, splay: 100))]
        for fixture in ["GlassLens", "GlassTinted"] {
            if fixture == "GlassTinted" {
                var purple = LayerPaint("8058F5"), white = LayerPaint("FFFFFF")
                purple.stops[0].alpha = 0.6127417127071824
                white.opacity = 0.5
                lens.setFills([purple, white])
                lens.effects?[0].tintOpacity = 0.32
                lens.migrateGlassTint()
            }
            let data = try BoardRenderer.png(Artboard(width: 384, height: 360, background: "24253D", layers: layers + [lens]))
            let rendered = try XCTUnwrap(NSBitmapImageRep(data: data))
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: fixture, withExtension: "png"))
            let reference = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)))
            var delta = 0.0, count = 0
            let outline = lens.path()
            for y in stride(from: 26, to: 334, by: 3) {
                for x in stride(from: 34, to: 349, by: 3) where outline.contains(CGPoint(x: x, y: y)) {
                    let a = try XCTUnwrap(rendered.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    let b = try XCTUnwrap(reference.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    delta += abs(a.redComponent-b.redComponent) + abs(a.greenComponent-b.greenComponent) + abs(a.blueComponent-b.blueComponent)
                    count += 3
                }
            }
            XCTAssertLessThan(delta * 255 / Double(count), 5)
        }
    }

    func testGlassFillIsEditableAndLegacyTintMigratesOnce() throws {
        var lens = Layer(kind: .rectangle, name: "Glass", x: 0, y: 0, width: 100, height: 60)
        let effect = LayerEffect(kind: .glass, optics: GlassOptics())
        lens.setInspectorEffects([effect])
        XCTAssertEqual(lens.fillStack.first?.opacity, 0.2)
        var edited = lens.fillStack
        edited[0].opacity = 0.7
        lens.setFills(edited)
        lens.setInspectorEffects([effect, LayerEffect(kind: .drop)])
        XCTAssertEqual(lens.fillStack.first?.opacity, 0.7)

        lens.setFills([LayerPaint("8058F5")])
        lens.effects = [LayerEffect(kind: .glass, tintOpacity: 0.32)]
        var legacy = Design()
        legacy.boards = [Artboard(layers: [lens])]
        legacy.version = 12
        let loaded = try Design.decode(JSONEncoder().encode(legacy))
        XCTAssertEqual(loaded.boards[0].layers[0].fillStack.first?.opacity, 0.32)
        let saved = try Design.decode(loaded.encoded())
        XCTAssertEqual(saved.version, 14)
        XCTAssertEqual(saved.boards[0].layers[0].fillStack, loaded.boards[0].layers[0].fillStack)
    }

    func testGlassBendsDetailAlongStraightSidesAndSeparatesChannelsOnlyAtTheBevel() throws {
        let stripes = (0..<40).map { i in
            Layer(kind: .rectangle, name: "Stripe", x: 0, y: Double(i*3), width: 230, height: 3,
                  fill: i.isMultiple(of: 2) ? "FFFFFF" : "171717")
        }
        var lens = Layer(kind: .rectangle, name: "Capsule", x: 12, y: 16, width: 206, height: 86)
        lens.corner = 43
        lens.setFills([])
        func image(_ optics: GlassOptics?) throws -> NSBitmapImageRep {
            lens.effects = optics.map { [LayerEffect(kind: .glass, tintOpacity: 0, optics: $0)] }
            let board = Artboard(width: 230, height: 120, layers: stripes + (optics == nil ? [] : [lens]))
            return try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(board)))
        }
        let plain = try image(nil)
        var g = GlassOptics(intensity: 0, refraction: 90, depth: 70, dispersion: 0, frost: 0)
        let neutral = try image(g)
        g.dispersion = 100
        let spectral = try image(g)
        func rgb(_ im: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> NSColor {
            try XCTUnwrap(im.colorAt(x:x,y:y)?.usingColorSpace(.sRGB))
        }
        var bent = 0.0, fringe = 0.0
        for y in 18..<40 {
            let a = try rgb(plain,73,y), b = try rgb(neutral,73,y), c = try rgb(spectral,73,y)
            bent = max(bent, abs(a.redComponent-b.redComponent))
            fringe = max(fringe, max(c.redComponent,c.greenComponent,c.blueComponent)-min(c.redComponent,c.greenComponent,c.blueComponent))
            XCTAssertEqual(b.redComponent,b.blueComponent,accuracy:0.015)
        }
        XCTAssertGreaterThan(bent, 0.35)
        XCTAssertGreaterThan(fringe, 0.20)
        for (x,y) in [(13,17),(73,58),(123,60),(73,107)] {
            XCTAssertEqual(try rgb(spectral,x,y).redComponent, try rgb(plain,x,y).redComponent, accuracy:0.02)
        }
        XCTAssertEqual(try JSONDecoder().decode(LayerEffect.self, from: JSONEncoder().encode(lens.effects!.first!)).optics,g)
    }

    func testExtendedGlassOnLargeLensSurvivesReopenAndBendsBeyondOldMaximum() throws {
        let stripe = Layer(kind: .rectangle, name: "Backdrop", x: 160, y: 0, width: 150, height: 360, fill: "FFFFFF")
        var lens = Layer(kind: .ellipse, name: "Lens", x: 34, y: 25, width: 310, height: 310)
        lens.setFills([])
        func document(_ optics: GlassOptics) throws -> Design {
            lens.effects = [LayerEffect(kind: .glass, optics: optics)]
            var design = Design()
            design.boards = [Artboard(width: 384, height: 360, background: "000000", layers: [stripe, lens])]
            return try Design.decode(design.encoded())
        }
        func red(_ design: Design) throws -> CGFloat {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(design.boards[0])))
            return try XCTUnwrap(bitmap.colorAt(x: 60, y: 180)?.usingColorSpace(.sRGB)).redComponent
        }
        var optics = GlassOptics(intensity: 0, refraction: 100, depth: 100, dispersion: 0, frost: 0)
        let previous = try document(optics)
        XCTAssertEqual(previous.version, 14)
        optics.depth = 280
        let deeper = try document(optics)
        XCTAssertEqual(deeper.version, 15)
        XCTAssertGreaterThan(try red(deeper), try red(previous) + 0.8)
        let maximum = GlassOptics(intensity: 400, refraction: 400, depth: 2000, dispersion: 400, frost: 2000, splay: 400)
        XCTAssertEqual(try document(maximum).boards[0].layers[1].effects?.first?.optics, maximum)
    }

    func testGlassLightRotatesAroundTheContourWithoutChangingTheCenter() throws {
        let size = CGSize(width: 200, height: 160)
        func render(_ angle: Double) throws -> NSBitmapImageRep {
            var lens = Layer(kind: .ellipse, name: "Lens", x: 40, y: 20, width: 120, height: 120)
            lens.noFill = true
            lens.effects = [LayerEffect(kind:.glass, optics: GlassOptics(angle:angle, intensity:100, frost:0))]
            return try XCTUnwrap(NSBitmapImageRep(data: BoardRenderer.png(Artboard(width:size.width, height:size.height,
                                                                                   background:"171526", layers:[lens]))))
        }
        let up = try render(0), down = try render(180)
        func light(_ image: NSBitmapImageRep, _ y: Int) throws -> CGFloat {
            try XCTUnwrap(image.colorAt(x:100,y:y)?.usingColorSpace(.sRGB)).redComponent
        }
        XCTAssertGreaterThan(try light(up,20), try light(down,20) + 0.06)
        XCTAssertGreaterThan(try light(down,139), try light(up,139) + 0.06)
        XCTAssertEqual(try light(up,80),try light(down,80),accuracy:0.01)
    }

    func testNestedSelectionSnapsToActualParentAndSiblingsInPageCoordinates() {
        let frame = Layer(kind: .frame, name: "Phone", x: 200, y: -90, width: 390, height: 840)
        let group = Layer(kind: .frame, name: "Button", x: 40, y: 30, width: 140, height: 50, parentID: frame.id)
        let label = Layer(kind: .text, name: "Play", x: 10, y: 5, width: 30, height: 25, parentID: group.id)
        let sibling = Layer(kind: .ellipse, name: "Dot", x: 92, y: 12, width: 10, height: 10, parentID: group.id)
        let graph = Artboard(layers: [frame,group,label,sibling]).scene
        XCTAssertEqual(graph.snapTargets(for: [label.id], parent: group.id),
            [CGRect(x: 240,y: -60,width: 140,height: 50), CGRect(x: 332,y: -48,width: 10,height: 10)])
    }

    func testProjectRenameAndDuplicatePreserveDesignAndRejectCollisions() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ProjectLibrary(root: root)
        let folder = try library.createProject("Icons")
        let file = try library.createDesign("Play", in: folder)
        let data = try Data(contentsOf: file)
        _ = try library.createDesign("Pause", in: folder)
        XCTAssertThrowsError(try library.rename(file, to: "Pause", project: false))
        let renamed = try library.rename(file, to: "Playback", project: false)
        XCTAssertEqual(try Data(contentsOf: renamed), data)
        let copy = try library.duplicate(folder, project: true)
        XCTAssertEqual(try Data(contentsOf: copy.appending(path: "Playback.creativeroom")), data)
    }
}
