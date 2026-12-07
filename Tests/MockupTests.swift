import XCTest
import AppKit
import SceneKit
import ImageIO
@testable import CreativeRoom

final class MockupTests: XCTestCase {
    @MainActor func testCustomPaintPreservesImportedGeometryAndPhysicalMaterials() throws {
        let artwork = NSImage(size:CGSize(width:128,height:128))
        artwork.lockFocus()
        NSColor(hex:"FF3355").setFill(); NSRect(x:0,y:0,width:128,height:128).fill()
        NSColor(hex:"22CCDD").setFill(); NSRect(x:0,y:64,width:128,height:64).fill()
        artwork.unlockFocus()
        let image = LayerPaint(image:try XCTUnwrap(NSBitmapImageRep(data:artwork.tiffRepresentation!)?.representation(using:.png,properties:[:])))
        // The upper cyan half must remain above the red half on the housing.
        var upright = MockupRecipe(); upright.device = .iPadMini6; upright.aspect = .square; upright.yaw = 180; upright.devicePaint = image
        let rendered = try XCTUnwrap(NSBitmapImageRep(data:MockupScene(upright,textureLimit:256).png(longEdge:512)))
        let top = try XCTUnwrap(rendered.colorAt(x:256,y:150)?.usingColorSpace(.sRGB))
        let bottom = try XCTUnwrap(rendered.colorAt(x:256,y:350)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(top.greenComponent,top.redComponent*1.5)
        XCTAssertGreaterThan(bottom.redComponent,bottom.greenComponent*1.5)
        var gradient = LayerPaint("FF3355"); gradient.kind = .linear; gradient.angle = 90; gradient.stops[1].hex = "22CCDD"
        func meshes(_ scene:MockupScene) -> [SCNNode] {
            var nodes: [SCNNode] = []
            scene.devices[0].enumerateChildNodes { node,_ in if node.geometry != nil { nodes.append(node) } }
            return nodes
        }
        for device in MockupDevice.allCases {
            var recipe = MockupRecipe(); recipe.device = device; recipe.finish = device.defaultFinish
            recipe.arrangement = .showcase; recipe.pitch = -10; recipe.yaw = 20
            let stock = MockupScene(recipe,textureLimit:256)
            let originals = meshes(stock)
            for paint in [LayerPaint("FF3355"),gradient,image] {
                recipe.devicePaint = paint
                let custom = MockupScene(recipe,textureLimit:256)
                XCTAssertFalse(custom.modelLoadFailed,device.rawValue)
                let nodes = meshes(custom)
                XCTAssertEqual(nodes.count,originals.count)
                for (node,original) in zip(nodes,originals) {
                    let geometry = try XCTUnwrap(node.geometry), reference = try XCTUnwrap(original.geometry)
                    XCTAssertEqual(geometry.sources.count,reference.sources.count,device.rawValue)
                    for (source,old) in zip(geometry.sources,reference.sources) {
                        XCTAssertEqual(source.semantic,old.semantic)
                        XCTAssertEqual(source.data,old.data,"\(device.rawValue) changed imported vertex attributes")
                    }
                    for (material,old) in zip(geometry.materials,reference.materials) {
                        XCTAssertEqual(material.writesToDepthBuffer,old.writesToDepthBuffer,"\(device.rawValue) \(material.name ?? "")")
                        XCTAssertEqual(material.transparency,old.transparency)
                        XCTAssertEqual(material.normal.mappingChannel,old.normal.mappingChannel)
                    }
                }
                try custom.png(longEdge:512).write(to:URL(fileURLWithPath:"/tmp/CR-coating-\(device.assetName)-\(paint.kind.rawValue).png"))
            }
        }
    }
    @MainActor func testCustomFinishesMatchStockSurfaceCoverage() throws {
        func pixels(_ data:Data) throws -> [UInt8] {
            let image = try XCTUnwrap(NSBitmapImageRep(data:data)?.cgImage)
            var bytes = [UInt8](repeating:0,count:image.width*image.height*4)
            bytes.withUnsafeMutableBytes { storage in
                let context = CGContext(data:storage.baseAddress,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
            }
            return bytes
        }
        for device in MockupDevice.allCases {
            var recipe = MockupRecipe(); recipe.device = device; recipe.finish = device.defaultFinish
            recipe.arrangement = .showcase; recipe.pitch = -10; recipe.yaw = 20
            let reference = try pixels(MockupScene(recipe,textureLimit:256).png(longEdge:512))
            for (kind,transparent) in [(PaintKind.solid,false),(.linear,false),(.solid,true),(.linear,true)] {
                var paint = LayerPaint(recipe.finish.hex); paint.kind = kind
                paint.stops[1].hex = recipe.finish.hex
                if transparent { paint.stops[0].hex = "FF3355"; paint.opacity = 0 }
                recipe.devicePaint = paint
                let scene = MockupScene(recipe,textureLimit:256)
                XCTAssertFalse(scene.modelLoadFailed,device.rawValue)
                let data = try scene.png(longEdge:512)
                try data.write(to:URL(fileURLWithPath:"/tmp/CR-custom-\(device.assetName)-\(kind.rawValue).png"))
                let actual = try pixels(data)
                let error = zip(reference,actual).reduce(0.0) { $0 + abs(Double($1.0)-Double($1.1)) } / Double(reference.count) / 255
                print("Custom finish parity \(device.rawValue) \(kind.rawValue): \(error)")
                XCTAssertLessThan(error,0.001,"\(device.rawValue) \(kind.rawValue) changed surface coverage/shading")
            }
        }
    }
    func testRecipeAndEmbeddedScreensSurviveDocumentRoundTrip() throws {
        var recipe = MockupRecipe()
        recipe.device = .iPhone16ProMax; recipe.arrangement = .duo
        recipe.setScreen(Data([1,2,3]),source:UUID(),at:0)
        recipe.setScreen(Data([4,5,6]),source:nil,at:1)
        recipe.yaw = 53; recipe.transparent = true; recipe.aspect = .wide
        var design = Design()
        let (page,id) = recipe.placing(png:Data([7,8]),in:design.boards[0],replacing:nil,beside:CGRect(x:100,y:200,width:400,height:800))
        design.boards[0] = page
        let reopened = try Design.decode(design.encoded())
        let layer = try XCTUnwrap(reopened.boards[0].layers.first(where:{$0.id == id}))
        XCTAssertEqual(layer.mockup,recipe)
        XCTAssertEqual(layer.x,580); XCTAssertEqual(layer.y,200)
        XCTAssertEqual(layer.width/layer.height,16/9,accuracy:0.002)
    }
    @MainActor func testUpdatingMockupIsOneUndoableEditAndKeepsPlacement() throws {
        let document = RoomDocument()
        var recipe = MockupRecipe()
        let (page,id) = recipe.placing(png:Data([1]),in:document.design.boards[0],replacing:nil,beside:nil)
        var before = document.design; before.boards[0] = page
        let index = try XCTUnwrap(before.boards[0].layers.firstIndex(where:{$0.id == id}))
        before.boards[0].layers[index].setAngle(23)
        before.boards[0].layers[index].x = 312
        document.loadTemplate(before)
        recipe.yaw = 70
        let (changed,changedID) = recipe.placing(png:Data([2]),in:before.boards[0],replacing:id,beside:nil)
        XCTAssertEqual(changedID,id); XCTAssertEqual(changed.layers[index].x,312)
        XCTAssertEqual(changed.layers[index].angle,23)
        var after = before; after.boards[0] = changed
        document.replace(with:after)
        document.undoManager?.undo(); XCTAssertEqual(document.design,before)
        document.undoManager?.redo(); XCTAssertEqual(document.design,after)
    }
    @MainActor func testFrameCaptureIncludesChildrenAndExcludesNeighbor() throws {
        var page = Artboard(name:"Screens",width:600,height:600,background:"FFFFFF",layers:[])
        let frame = Layer(kind:.frame,name:"Screen",x:100,y:80,width:120,height:240,fill:"FF0000")
        let child = Layer(kind:.rectangle,name:"Child",x:0,y:0,width:120,height:120,fill:"0000FF",parentID:frame.id)
        let other = Layer(kind:.rectangle,name:"Neighbor",x:300,y:80,width:120,height:240,fill:"00FF00")
        page.layers = [frame,child,other]
        let data = try MockupRecipe.capture(frame,in:page)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data:data))
        XCTAssertEqual(bitmap.pixelsWide,480); XCTAssertEqual(bitmap.pixelsHigh,960)
        let top = try XCTUnwrap(bitmap.colorAt(x:240,y:100)?.usingColorSpace(.deviceRGB))
        let bottom = try XCTUnwrap(bitmap.colorAt(x:240,y:850)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(top.blueComponent,0.9)
        XCTAssertGreaterThan(bottom.redComponent,0.9)
    }
    @MainActor func testRenderUsesScreenAndProducesTransparentCorners() throws {
        let source = NSImage(size:NSSize(width:200,height:400))
        source.lockFocus(); NSColor.red.setFill(); NSRect(x:0,y:0,width:200,height:400).fill(); source.unlockFocus()
        var recipe = MockupRecipe(); recipe.pitch = 0; recipe.yaw = 0; recipe.roll = 0
        recipe.aspect = .square; recipe.transparent = true; recipe.glare = 0
        recipe.screens = [try XCTUnwrap(NSBitmapImageRep(data:source.tiffRepresentation!)?.representation(using:.png,properties:[:]))]
        let studio = MockupScene(recipe,textureLimit:512)
        let bytes = try studio.png(longEdge:512)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data:bytes))
        XCTAssertEqual(bitmap.pixelsWide,512); XCTAssertEqual(bitmap.pixelsHigh,512)
        let center = try XCTUnwrap(bitmap.colorAt(x:256,y:256)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(center.redComponent,0.85)
        XCTAssertLessThan(center.blueComponent,0.1)
        XCTAssertLessThan(try XCTUnwrap(bitmap.colorAt(x:0,y:0)).alphaComponent,0.02)
        try bytes.write(to:URL(fileURLWithPath:"/tmp/CreativeRoom-mockup-alpha.png"))
    }
    @MainActor func testEveryDeviceAndPresetBuildsAndRenders() throws {
        for device in MockupDevice.allCases {
            var recipe = MockupRecipe(); recipe.device = device
            let scene = MockupScene(recipe,textureLimit:512)
            XCTAssertEqual(scene.devices.count,1)
            let bytes = try scene.png(longEdge:512)
            XCTAssertGreaterThan(bytes.count,2000)
            try bytes.write(to:URL(fileURLWithPath:"/tmp/CreativeRoom-mockup-\(device.rawValue.replacingOccurrences(of:" ",with:"-")).png"))
        }
        for preset in MockupPreset.all {
            var recipe = MockupRecipe(); recipe.use(preset)
            let scene = MockupScene(recipe,textureLimit:512)
            XCTAssertEqual(scene.devices.count,recipe.screenCount)
            XCTAssertGreaterThan(try scene.png(longEdge:256).count,1000)
            if [.gallery,.terrace,.orbit].contains(preset.arrangement) {
                try scene.png(longEdge:1024).write(to:URL(fileURLWithPath:"/tmp/CR-scene-\(preset.id).png"))
            }
        }
    }
}

extension MockupTests {
    @MainActor func testExportCarriesModelCreditAndScreensStayIndependent() throws {
        func screen(_ color: NSColor) throws -> Data {
            let image = NSImage(size:NSSize(width:100,height:200))
            image.lockFocus(); color.setFill(); NSRect(x:0,y:0,width:100,height:200).fill(); image.unlockFocus()
            return try XCTUnwrap(NSBitmapImageRep(data:image.tiffRepresentation!)?.representation(using:.png,properties:[:]))
        }
        var recipe = MockupRecipe(); recipe.pitch = 0; recipe.yaw = 0; recipe.roll = 0; recipe.glare = 0
        recipe.screens = [try screen(.red)]
        let first = MockupScene(recipe,textureLimit:256)
        recipe.screens = [try screen(.green)]
        let second = MockupScene(recipe,textureLimit:256)
        let redPNG = try first.png(longEdge:256), greenPNG = try second.png(longEdge:256)
        let red = try XCTUnwrap(NSBitmapImageRep(data:redPNG)?.colorAt(x:128,y:128)?.usingColorSpace(.deviceRGB))
        let green = try XCTUnwrap(NSBitmapImageRep(data:greenPNG)?.colorAt(x:128,y:128)?.usingColorSpace(.deviceRGB))
        // Wide-gamut primaries gain small secondary components during PNG color conversion.
        XCTAssertGreaterThan(red.redComponent,0.85); XCTAssertLessThan(red.greenComponent,0.2)
        XCTAssertGreaterThan(green.greenComponent,0.85); XCTAssertLessThan(green.redComponent,0.2)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(redPNG as CFData,nil))
        let metadata = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [String:Any])
        let png = try XCTUnwrap(metadata[kCGImagePropertyPNGDictionary as String] as? [String:Any])
        XCTAssertEqual(png[kCGImagePropertyPNGDescription as String] as? String,recipe.device.credit)
    }
    @MainActor func testSixKExportHasRequestedDimensions() throws {
        var recipe = MockupRecipe(); recipe.aspect = .wide; recipe.transparent = true
        let data = try MockupScene(recipe,textureLimit:2048).png(longEdge:6144)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data:data))
        XCTAssertEqual(bitmap.pixelsWide,6144); XCTAssertEqual(bitmap.pixelsHigh,3456)
        XCTAssertLessThan(try XCTUnwrap(bitmap.colorAt(x:0,y:0)).alphaComponent,0.02)
    }
    @MainActor func testEveryPresetRendersArtworkNotOnlyBackground() throws {
        let source = NSImage(size:NSSize(width:100,height:200))
        source.lockFocus(); NSColor.red.setFill(); NSRect(x:0,y:0,width:100,height:200).fill(); source.unlockFocus()
        let red = try XCTUnwrap(NSBitmapImageRep(data:source.tiffRepresentation!)?.representation(using:.png,properties:[:]))
        for preset in MockupPreset.all {
            var recipe = MockupRecipe(); recipe.use(preset); recipe.screens = [red]; recipe.glare = 0
            let image = try XCTUnwrap(NSBitmapImageRep(data:MockupScene(recipe,textureLimit:256).png(longEdge:256)))
            var redSamples = 0
            for y in stride(from:0,to:256,by:4) { for x in stride(from:0,to:256,by:4) {
                if let c = image.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB), c.redComponent > 0.8 && c.greenComponent < 0.2 { redSamples += 1 }
            } }
            XCTAssertGreaterThan(redSamples,100,preset.name)
        }
    }
    func testChangingAspectUpdatesImageFillWithoutLosingRecipe() throws {
        var recipe = MockupRecipe()
        let (page,id) = recipe.placing(png:Data([1]),in:Design().boards[0],replacing:nil,beside:nil)
        recipe.aspect = .wide
        let (updated,_) = recipe.placing(png:Data([2]),in:page,replacing:id,beside:nil)
        let layer = try XCTUnwrap(updated.layers.first(where:{$0.id == id}))
        XCTAssertEqual(layer.width/layer.height,16/9,accuracy:0.0001)
        XCTAssertEqual(layer.paint?.imageData,Data([2]))
        XCTAssertEqual(layer.mockup,recipe)
        XCTAssertNil(layer.imageData)
    }
}

extension MockupTests {
    @MainActor func testDetailedAssetsHaveRealMeshesAndCorrectScreenOrientation() throws {
        let source = NSImage(size:NSSize(width:200,height:400))
        source.lockFocus()
        for (rect,color) in [(NSRect(x:0,y:200,width:100,height:200),NSColor.red),
                             (NSRect(x:100,y:200,width:100,height:200),NSColor.green),
                             (NSRect(x:0,y:0,width:100,height:200),NSColor.blue),
                             (NSRect(x:100,y:0,width:100,height:200),NSColor.yellow)] {
            color.setFill(); rect.fill()
        }
        source.unlockFocus()
        let data = try XCTUnwrap(NSBitmapImageRep(data:source.tiffRepresentation!)?.representation(using:.png,properties:[:]))
        for device in MockupDevice.allCases {
            var recipe = MockupRecipe(); recipe.device = device
            recipe.pitch = 0; recipe.yaw = 0; recipe.roll = 0; recipe.glare = 0; recipe.transparent = true
            recipe.screens = [data]
            let scene = MockupScene(recipe,textureLimit:512)
            XCTAssertFalse(scene.modelLoadFailed)
            var vertices = 0, screens = 0
            scene.devices[0].enumerateChildNodes { node,_ in
                vertices += node.geometry?.sources(for:.vertex).first?.vectorCount ?? 0
                screens += node.geometry?.materials.filter { $0.name?.hasPrefix("CRScreenSlot-") == true }.count ?? 0
            }
            XCTAssertGreaterThan(vertices,1000,device.rawValue)
            XCTAssertEqual(screens,recipe.screensPerDevice)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data:scene.png(longEdge:512)))
            // Locate color quadrants rather than sampling fixed canvas coordinates:
            // desktop stands and wide folding displays move the screen within the frame.
            var groups = [[CGPoint](),[CGPoint](),[CGPoint]()]
            for y in stride(from:0,to:512,by:3) { for x in stride(from:0,to:512,by:3) {
                guard let c = bitmap.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.9 else { continue }
                if c.redComponent > 0.85 && c.greenComponent < 0.2 && c.blueComponent < 0.2 { groups[0].append(CGPoint(x:x,y:y)) }
                if c.greenComponent > 0.85 && c.redComponent < 0.2 && c.blueComponent < 0.2 { groups[1].append(CGPoint(x:x,y:y)) }
                if c.blueComponent > 0.85 && c.redComponent < 0.2 && c.greenComponent < 0.2 { groups[2].append(CGPoint(x:x,y:y)) }
            } }
            for group in groups { XCTAssertGreaterThan(group.count,50,device.rawValue) }
            if groups.allSatisfy({ !$0.isEmpty }) {
                let centers = groups.map { points in CGPoint(x:points.map(\.x).reduce(0,+)/CGFloat(points.count),y:points.map(\.y).reduce(0,+)/CGFloat(points.count)) }
                XCTAssertLessThan(centers[0].x,centers[1].x,device.rawValue)
                XCTAssertLessThan(centers[0].y,centers[2].y,device.rawValue)
            }
            try scene.png(longEdge:1024).write(to:URL(fileURLWithPath:"/tmp/CreativeRoom-front-\(device.assetName).png"))
            recipe.yaw = 160
            let back = try MockupScene(recipe,textureLimit:512).png(longEdge:1024)
            try back.write(to:URL(fileURLWithPath:"/tmp/CreativeRoom-detailed-back-\(device.assetName).png"))
            let rear = try XCTUnwrap(NSBitmapImageRep(data:back))
            XCTAssertGreaterThan(try XCTUnwrap(rear.colorAt(x:512,y:512)).alphaComponent,0.95,device.rawValue)
        }
    }
    func testOldPlaceholderIdentifiersDecodeWithoutAppearingInCatalog() throws {
        let old = Data("\"MacBook Pro\"".utf8)
        let device = try JSONDecoder().decode(MockupDevice.self,from:old)
        XCTAssertFalse(device.isDetailed)
        XCTAssertEqual(device.detailedDevice,.iPhone17Pro)
        XCTAssertTrue(MockupDevice.allCases.allSatisfy(\.isDetailed))
    }
}


extension MockupTests {
    @MainActor func testAuthenticFinishesCoverWholeHousingAndRender() throws {
        for device in MockupDevice.allCases {
            var recipe = MockupRecipe(); recipe.device = device; recipe.backdrop = .pearl
            recipe.yaw = 150; recipe.pitch = -10; recipe.roll = 0; recipe.glare = 0
            for finish in device.finishes {
                recipe.finish = finish
                let scene = MockupScene(recipe,textureLimit:256)
                XCTAssertFalse(scene.modelLoadFailed)
                var changed = 0
                scene.devices[0].enumerateChildNodes { node,_ in
                    for material in node.geometry?.materials ?? [] {
                        if finish != .original, MockupScene.finishRole(material.name ?? "",device:device) != nil {
                            XCTAssertTrue(material.diffuse.contents is NSColor, "\(device.rawValue) node=\(node.name ?? "") \(material.name ?? "") type=\(String(describing:material.diffuse.contents.map { type(of:$0) }))")
                            XCTAssertNil(material.shaderModifiers)
                            changed += 1
                        }
                    }
                }
                if finish != .original { XCTAssertGreaterThan(changed,0,device.rawValue) }
                let bytes = try scene.png(longEdge:512)
                try bytes.write(to:URL(fileURLWithPath:"/tmp/CR-finish-\(device.assetName)-\(finish.rawValue).png"))
            }
            recipe.yaw = -20; recipe.pitch = device.isLaptop ? 12 : -8; recipe.roll = -5
            recipe.finish = device == .macBookPro16 ? .spaceBlack : .original
            try MockupScene(recipe).png(longEdge:1024).write(to:URL(fileURLWithPath:"/tmp/CR-hero-\(device.assetName).png"))
        }
    }
    func testRenderingSettingsRoundTripAndLegacyDefaults() throws {
        var recipe = MockupRecipe()
        let original = try JSONEncoder().encode(recipe)
        XCTAssertNil(try JSONDecoder().decode(MockupRecipe.self,from:original).renderSettings)
        recipe.rendering.exposure = 0.4; recipe.rendering.perspective = true; recipe.rendering.key = 1.2
        XCTAssertEqual(try JSONDecoder().decode(MockupRecipe.self,from:JSONEncoder().encode(recipe)),recipe)
        XCTAssertEqual(MockupDevice.iPhone17ProMax.finishes,[.silver,.cosmicOrange,.deepBlue])
    }
}


extension MockupTests {
    @MainActor func testSilverRecolorsRearPanelWithoutOrangeResidue() throws {
        var recipe = MockupRecipe(); recipe.device = .iPhone17ProMax
        recipe.pitch = 0; recipe.yaw = 180; recipe.roll = 0; recipe.glare = 0
        recipe.finish = .silver
        let silver = try XCTUnwrap(NSBitmapImageRep(data:MockupScene(recipe).png(longEdge:512))?.colorAt(x:256,y:300)?.usingColorSpace(.sRGB))
        XCTAssertLessThan(abs(silver.redComponent-silver.greenComponent),0.08)
        XCTAssertLessThan(abs(silver.greenComponent-silver.blueComponent),0.08)
        recipe.finish = .cosmicOrange
        let orange = try XCTUnwrap(NSBitmapImageRep(data:MockupScene(recipe).png(longEdge:512))?.colorAt(x:256,y:300)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(orange.redComponent,orange.greenComponent*1.2)
        XCTAssertGreaterThan(orange.greenComponent,orange.blueComponent*1.2)
    }
}


extension MockupTests {
    @MainActor func testLaptopStackKeepsDevicesPhysicallySeparated() throws {
        for device in [MockupDevice.macBookPro13,.macBookPro16] {
            var recipe = MockupRecipe(); recipe.device = device
            recipe.use(try XCTUnwrap(MockupPreset.all.first { $0.id == "stacked" }))
            recipe.finish = .silver
            let scene = MockupScene(recipe)
            XCTAssertEqual(scene.devices.count,2)
            func depth(_ node:SCNNode) -> ClosedRange<CGFloat> {
                let (lo,hi) = node.boundingBox
                let z = [lo.x,hi.x].flatMap { x in [lo.y,hi.y].flatMap { y in [lo.z,hi.z].map {
                    node.convertPosition(SCNVector3(x,y,$0),to:scene.rig).z
                } } }
                return z.min()!...z.max()!
            }
            XCTAssertLessThan(depth(scene.devices[1]).upperBound,depth(scene.devices[0]).lowerBound)
            try scene.png(longEdge:1024).write(to:URL(fileURLWithPath:"/tmp/CR-stack-\(device.assetName).png"))
        }
    }
}

extension MockupTests {
    @MainActor func testPhotoScenesReplaceScreenAndKeepSurroundings() throws {
        let source = NSImage(size:CGSize(width:200,height:400))
        source.lockFocus(); NSColor.red.setFill(); NSRect(x:0,y:0,width:200,height:400).fill(); source.unlockFocus()
        let red = try XCTUnwrap(NSBitmapImageRep(data:source.tiffRepresentation!)?.representation(using:.png,properties:[:]))
        for photo in MockupPhotoScene.allCases + [.handheld,.travertine] {
            var recipe = MockupRecipe(); recipe.photoScene = photo; recipe.screens = [red]; recipe.aspect = photo.defaultAspect
            XCTAssertEqual(try JSONDecoder().decode(MockupRecipe.self,from:JSONEncoder().encode(recipe)),recipe)
            let bytes = try MockupScene(recipe).png(longEdge:1024)
            try bytes.write(to:URL(fileURLWithPath:"/tmp/CR-photo-\(photo.rawValue).png"))
            let image = try XCTUnwrap(NSBitmapImageRep(data:bytes))
            let point = photo.corners.reduce(CGPoint.zero) { CGPoint(x:$0.x+$1.x/4,y:$0.y+$1.y/4) }
            let scale = max(CGFloat(image.pixelsWide)/photo.imageSize.width,CGFloat(image.pixelsHigh)/photo.imageSize.height)
            let center = try XCTUnwrap(image.colorAt(x:Int(point.x*scale-(photo.imageSize.width*scale-CGFloat(image.pixelsWide))/2),y:Int(point.y*scale-(photo.imageSize.height*scale-CGFloat(image.pixelsHigh))/2))?.usingColorSpace(.deviceRGB))
            XCTAssertGreaterThan(center.redComponent,0.85)
            XCTAssertLessThan(center.greenComponent,0.2)
            XCTAssertGreaterThan(try XCTUnwrap(image.colorAt(x:10,y:10)).alphaComponent,0.99)
            var greenPixels = 0
            for y in stride(from:0,to:image.pixelsHigh,by:4) { for x in stride(from:0,to:image.pixelsWide,by:4) {
                let c = image.colorAt(x:x,y:y)!.usingColorSpace(.deviceRGB)!
                if c.greenComponent > 0.7 && c.redComponent < 0.2 && c.blueComponent < 0.2 { greenPixels += 1 }
            } }
            XCTAssertLessThan(greenPixels,10,"Chroma key leaked into \(photo.title)")
            recipe.screens = []
            try MockupScene(recipe).png(longEdge:1024).write(to:URL(fileURLWithPath:"/tmp/CR-photo-preview-\(photo.rawValue).png"))
        }
    }
    @MainActor func testScreenReflectionRespondsToEnvironmentRotation() throws {
        var recipe = MockupRecipe(); recipe.pitch = 0; recipe.yaw = 25; recipe.roll = 0; recipe.glare = 0.5
        let first = try MockupScene(recipe).png(longEdge:256)
        recipe.rendering.environmentRotation += 100
        let second = try MockupScene(recipe).png(longEdge:256)
        let a = try XCTUnwrap(NSBitmapImageRep(data:first)), b = try XCTUnwrap(NSBitmapImageRep(data:second))
        var difference:CGFloat = 0
        for y in stride(from:80,to:180,by:5) { for x in stride(from:110,to:145,by:5) {
            let c = a.colorAt(x:x,y:y)!.usingColorSpace(.deviceRGB)!, d = b.colorAt(x:x,y:y)!.usingColorSpace(.deviceRGB)!
            difference += abs(c.redComponent-d.redComponent)+abs(c.greenComponent-d.greenComponent)+abs(c.blueComponent-d.blueComponent)
        } }
        XCTAssertGreaterThan(difference,0.5)
        try first.write(to:URL(fileURLWithPath:"/tmp/CR-reflection-a.png"))
        try second.write(to:URL(fileURLWithPath:"/tmp/CR-reflection-b.png"))
    }
}

extension MockupTests {
    @MainActor func testDuoInnerAndOuterScreensAreIndependent() throws {
        func solid(_ color:NSColor) throws -> Data {
            let image = NSImage(size:CGSize(width:160,height:240))
            image.lockFocus();color.setFill();CGRect(x:0,y:0,width:160,height:240).fill();image.unlockFocus()
            return try XCTUnwrap(NSBitmapImageRep(data:image.tiffRepresentation!)?.representation(using:.png,properties:[:]))
        }
        var recipe = MockupRecipe();recipe.device = .iPhoneDuo
        XCTAssertEqual(recipe.screenCount,2);XCTAssertEqual(recipe.deviceCount,1)
        XCTAssertEqual(recipe.screenName(0),"Inner screen");XCTAssertEqual(recipe.screenName(1),"Outer screen")
        recipe.setScreen(try solid(.red),source:nil,at:0)
        XCTAssertNil(recipe.screen(1))
        recipe.setScreen(try solid(.blue),source:nil,at:1)
        XCTAssertEqual(try JSONDecoder().decode(MockupRecipe.self,from:JSONEncoder().encode(recipe)),recipe)
        recipe.pitch = 0;recipe.roll = 0
        for (angle,channel) in [(0.0,0),(180.0,2)] {
            recipe.yaw = angle
            let scene = MockupScene(recipe,textureLimit:256)
            XCTAssertEqual(scene.devices.count,1)
            let bytes = try scene.png(longEdge:512)
            try bytes.write(to:URL(fileURLWithPath:"/tmp/CR-duo-\(channel).png"))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data:bytes))
            var samples = 0
            for y in stride(from:0,to:512,by:4) { for x in stride(from:0,to:512,by:4) {
                guard let c = bitmap.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB) else { continue }
                if channel == 0 && c.redComponent > 0.8 && c.blueComponent < 0.2 {samples += 1}
                if channel == 2 && c.blueComponent > 0.8 && c.redComponent < 0.2 {samples += 1}
            } }
            XCTAssertGreaterThan(samples,500)
        }
        recipe.arrangement = .duo
        XCTAssertEqual(recipe.deviceCount,2);XCTAssertEqual(recipe.screenCount,4)
        XCTAssertNil(recipe.screen(2));XCTAssertNil(recipe.screen(3))
    }
    @MainActor func testInteractiveLightingAndOrbitReuseResidentScene() {
        let state = MockupStudioState(recipe:MockupRecipe())
        XCTAssertEqual(state.recipe.glare,0)
        let scene = state.studio, geometry = scene.devices.first?.childNodes.first?.geometry
        let extent = scene.camera.camera!.orthographicScale
        let start = CFAbsoluteTimeGetCurrent()
        for i in 0..<240 {
            state.recipe.yaw = Double(i)-120
            state.recipe.rendering.key = Double(i%100)/100
            state.recipe.rendering.exposure = Double(i%10)/10
            state.recipe.glare = i%2 == 0 ? 0 : 0.2
            state.update()
            XCTAssertTrue(state.studio === scene)
            XCTAssertTrue(scene.devices.first?.childNodes.first?.geometry === geometry)
            XCTAssertEqual(scene.camera.camera!.orthographicScale,extent)
        }
        let elapsed = CFAbsoluteTimeGetCurrent()-start
        print("MOCKUP interactive updates: 240 in \(elapsed)s")
        XCTAssertLessThan(elapsed,1.0)
    }
}

extension MockupTests {
    @MainActor func testThumbnailWorkYieldsToInputAndUsesCache() async {
        var recipe = MockupRecipe();recipe.device = .iPhoneDuo
        let state = MockupStudioState(recipe:recipe)
        var heartbeats = 0
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled { heartbeats += 1;try? await Task.sleep(for:.milliseconds(10)) }
        }
        await state.thumbnailsForDevice();heartbeat.cancel()
        XCTAssertEqual(state.thumbnails.count,MockupPreset.catalog(for:recipe.device).count)
        XCTAssertGreaterThan(heartbeats,5,"Thumbnail rendering must yield the main actor")
        let start = CFAbsoluteTimeGetCurrent()
        await state.thumbnailsForDevice()
        XCTAssertLessThan(CFAbsoluteTimeGetCurrent()-start,0.1)
        print("MOCKUP thumbnail main-actor heartbeats: \(heartbeats)")
    }
    @MainActor func testArchitecturalScenesRenderAndDuoLegacyMigration() throws {
        for preset in MockupPreset.all.filter({[.gallery,.terrace,.orbit,.desk,.window,.nocturne].contains($0.arrangement)}) {
            var recipe = MockupRecipe();recipe.use(preset)
            try MockupScene(recipe,textureLimit:1024).png(longEdge:1024).write(to:URL(fileURLWithPath:"/tmp/CR-studio-\(preset.id).png"))
        }
        var recipe = MockupRecipe();recipe.device = .iPhoneDuo;recipe.arrangement = .duo
        recipe.screenLayoutVersion = nil;recipe.screens = [Data([1]),Data([2])]
        XCTAssertEqual(recipe.screen(2),Data([2]));XCTAssertNil(recipe.screen(1))
        recipe.migrateScreenLayout()
        XCTAssertEqual(recipe.screen(2),Data([2]));XCTAssertNil(recipe.screen(1))
    }
}

extension MockupTests {
    @MainActor func testSelectedResolutionSurvivesPNGCanvasAndDocument() throws {
        for edge in [2048,4096,6144] {
            var recipe = MockupRecipe(); recipe.outputLongEdge = edge; recipe.aspect = .wide
            let bytes = try MockupScene(recipe,textureLimit:512).png(longEdge:recipe.exportLongEdge)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data:bytes))
            XCTAssertEqual(bitmap.pixelsWide,edge)
            let (page,id) = recipe.placing(png:bytes,in:Design().boards[0],replacing:nil,beside:nil)
            var design = Design(); design.boards[0] = page
            let restored = try Design.decode(design.encoded())
            let layer = try XCTUnwrap(restored.boards[0].layers.first(where:{$0.id == id}))
            XCTAssertEqual(layer.width,Double(bitmap.pixelsWide))
            XCTAssertEqual(layer.height,Double(bitmap.pixelsHigh))
            XCTAssertEqual(layer.mockup?.exportLongEdge,edge)
            let (updated,_) = recipe.placing(png:bytes,in:page,replacing:id,beside:nil)
            XCTAssertEqual(updated.layers.first(where:{$0.id == id})?.width,Double(edge))
            try bytes.write(to:URL(fileURLWithPath:"/tmp/CR-resolution-\(edge).png"))
        }
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(MockupRecipe())) as? [String:Any])
        json.removeValue(forKey:"outputLongEdge")
        XCTAssertEqual(try JSONDecoder().decode(MockupRecipe.self,from:JSONSerialization.data(withJSONObject:json)).exportLongEdge,2048)
    }
    @MainActor func testStockDefaultsAndRepairedDeviceSurfaces() throws {
        XCTAssertEqual(MockupRecipe().finish,.silver)
        XCTAssertEqual(MockupRecipe().presetID,"front")
        XCTAssertEqual(Array(MockupPreset.all.prefix(5).map(\.id)),["front","showcase","stacked","pair","wide"])
        for device in MockupDevice.allCases { XCTAssertNotEqual(device.defaultFinish,.original); XCTAssertTrue(device.finishes.contains(device.defaultFinish)) }
        for device in [MockupDevice.galaxyS26Ultra,.iPhone15Pro] {
            for finish in device.finishes.filter({$0 != .original}) {
                var recipe = MockupRecipe(); recipe.device = device; recipe.finish = finish; recipe.yaw = 160
                let scene = MockupScene(recipe,textureLimit:512)
                var checked = false
                scene.rig.enumerateChildNodes { node,_ in
                    for m in node.geometry?.materials ?? [] {
                        if device == .galaxyS26Ultra && m.name == "Material_181" {
                            XCTAssertEqual(m.transparency,0); checked = true
                        }
                        if device == .iPhone15Pro && node.name?.hasPrefix("cibcwsZWGgGfpme") == true && m.name == "ZQfGMLaFcpPaLMU" {
                            XCTAssertEqual(m.transparency,1)
                            XCTAssertEqual(m.diffuse.contents as? NSColor,NSColor(hex:finish.hex)); checked = true
                        }
                    }
                }
                XCTAssertTrue(checked,"Missing repaired surface for \(device)")
                try scene.png(longEdge:1024).write(to:URL(fileURLWithPath:"/tmp/CR-finish-\(device.assetName)-\(finish.rawValue).png"))
            }
        }
    }
}

extension MockupTests {
    @MainActor func testStudioPaintRecolorsEverySetInPlaceAndInExport() throws {
        func sample(_ scene: MockupScene) throws -> [UInt8] {
            let rep = try XCTUnwrap(NSBitmapImageRep(data:scene.png(longEdge:256)))
            let image = try XCTUnwrap(rep.cgImage)
            var pixels = [UInt8](repeating:0,count:48*36*4)
            pixels.withUnsafeMutableBytes { buffer in
                let context = CGContext(data:buffer.baseAddress,width:48,height:36,bitsPerComponent:8,bytesPerRow:48*4,
                    space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image,in:CGRect(x:0,y:0,width:48,height:36))
            }
            return pixels
        }
        for preset in MockupPreset.all where [.podium,.gallery,.terrace,.orbit,.desk,.window,.nocturne].contains(preset.arrangement) {
            var recipe = MockupRecipe()
            recipe.use(preset)
            let state = MockupStudioState(recipe:recipe)
            let original = state.studio
            let set = try XCTUnwrap(original.scene.rootNode.childNode(withName:"studio-set",recursively:false))
            func materialColors() -> [String] {
                var colors: [String] = []
                set.enumerateChildNodes { node,_ in
                    for material in node.geometry?.materials ?? [] {
                        colors += [material.diffuse,material.multiply].compactMap { ($0.contents as? NSColor)?.hex }
                    }
                }
                return colors
            }
            state.recipe.backdrop = .mint; state.update()
            let mint = try sample(original)
            let mintMaterials = materialColors()
            state.recipe.backdrop = .peach; state.update()
            let peach = try sample(original)
            XCTAssertNotEqual(mintMaterials,materialColors(),preset.id)
            XCTAssertGreaterThan(zip(mint,peach).filter { abs(Int($0)-Int($1)) > 8 }.count,250,preset.id)
            state.recipe.backgroundPaint = LayerPaint("106BA8"); state.update()
            let live = try sample(original)
            if preset.arrangement == .gallery {
                var paint = LayerPaint("274846")
                paint.kind = .linear; paint.angle = 30; paint.stops[1].hex = "C7E2B5"
                state.recipe.backgroundPaint = paint; state.update()
                let gradient = try sample(original)
                XCTAssertNotEqual(gradient,live)
                let attachment = XCTAttachment(data:try original.png(longEdge:1024),uniformTypeIdentifier:"public.png")
                attachment.name = "Atelier - custom sage gradient.png"
                attachment.lifetime = .keepAlways
                add(attachment)
                state.recipe.backgroundPaint = LayerPaint("106BA8"); state.update()
            }
            XCTAssertTrue(original === state.studio,preset.id)
            XCTAssertGreaterThan(zip(live,peach).filter { abs(Int($0)-Int($1)) > 25 }.count,400,preset.id)
            let rebuilt = try sample(MockupScene(state.recipe))
            let difference = zip(live,rebuilt).reduce(0) { $0+abs(Int($1.0)-Int($1.1)) }
            XCTAssertLessThan(Double(difference)/Double(live.count),1.5,preset.id)
        }
    }
}

extension MockupTests {
    @MainActor func testEveryModelHasExclusiveRenderableEnvironments() throws {
        var ids = Set<String>()
        for device in MockupDevice.allCases {
            let catalog = MockupPreset.catalog(for:device)
            let sets = catalog.filter { $0.arrangement.hasSet }
            XCTAssertEqual(sets.count,device == .iPadMini6 ? 6 : 4)
            XCTAssertEqual(catalog.first?.id,"front")
            XCTAssertEqual(catalog.dropLast(sets.count).map(\.id),MockupPreset.all.filter { !$0.arrangement.hasSet }.map(\.id))
            XCTAssertEqual(catalog.suffix(sets.count).map(\.id),MockupSignatureSet.collection(for:device).map { $0.rawValue })
            for preset in sets {
                try autoreleasepool {
                    XCTAssertTrue(ids.insert(preset.id).inserted)
                    var recipe = MockupRecipe()
                    recipe.device = device; recipe.finish = device.defaultFinish; recipe.use(preset)
                    let restored = try JSONDecoder().decode(MockupRecipe.self,from:JSONEncoder().encode(recipe))
                    XCTAssertEqual(restored,recipe)
                    let scene = MockupScene(restored,textureLimit:768)
                    XCTAssertNotNil(scene.scene.rootNode.childNode(withName:preset.id,recursively:true))
                    let data = try scene.png(longEdge:1024)
                    let attachment = XCTAttachment(data:data,uniformTypeIdentifier:"public.png")
                    attachment.name = device.assetName + "-" + preset.id + ".png"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }
        }
        XCTAssertEqual(ids,Set(MockupSignatureSet.allCases.map(\.rawValue)))
    }
    @MainActor func testIPadFolioKeepsTheFullDisplayVisibleInWidescreen() throws {
        var recipe = MockupRecipe()
        recipe.device = .iPadMini6
        recipe.use(MockupSignatureSet.readingFolio.preset)
        recipe.aspect = .wide
        let artwork = NSImage(size:NSSize(width:32,height:32))
        artwork.lockFocus()
        NSColor.green.setFill(); NSRect(origin:.zero,size:artwork.size).fill()
        artwork.unlockFocus()
        recipe.setScreen(try XCTUnwrap(artwork.tiffRepresentation),source:nil,at:0)
        let studio = MockupScene(recipe,textureLimit:256)
        func visibleScreenPixels() throws -> Int {
            let image = try XCTUnwrap(NSBitmapImageRep(data:studio.png(longEdge:256)))
            var visible = 0
            for y in 0..<image.pixelsHigh {
                for x in 0..<image.pixelsWide {
                    if let color = image.colorAt(x:x,y:y)?.usingColorSpace(.sRGB),
                       color.greenComponent > 0.7, color.redComponent < 0.3, color.blueComponent < 0.3 { visible += 1 }
                }
            }
            return visible
        }
        let withFolio = try visibleScreenPixels()
        let set = try XCTUnwrap(studio.scene.rootNode.childNode(withName:"studio-set",recursively:false))
        set.isHidden = true
        let unobstructed = try visibleScreenPixels()
        XCTAssertGreaterThan(unobstructed,1000)
        XCTAssertGreaterThanOrEqual(withFolio,Int(Double(unobstructed)*0.995))
    }
    @MainActor func testDeviceFootprintsAndFramingAcrossStudioSets() throws {
        let hullFile = try XCTUnwrap(Bundle.main.url(forResource:"device-hulls",withExtension:"json",subdirectory:"MockupAssets"))
        let hulls = try JSONDecoder().decode([String:[[Float]]].self,from:Data(contentsOf:hullFile))
        let green = NSImage(size:NSSize(width:128,height:256))
        green.lockFocus()
        NSColor.green.setFill()
        NSRect(origin:.zero,size:green.size).fill()
        green.unlockFocus()
        let screen = try XCTUnwrap(NSBitmapImageRep(data:green.tiffRepresentation!)?.representation(using:.png,properties:[:]))
        for device in MockupDevice.allCases {
            let points = try XCTUnwrap(hulls[device.assetName]).map { SIMD3($0[0],$0[1],$0[2]) }
            let deck = try XCTUnwrap(points.map(\.y).min())
            let environments = MockupPreset.all + MockupSignatureSet.collection(for:device).map(\.preset)
            for preset in environments where preset.arrangement.hasSet {
                try autoreleasepool {
                    var recipe = MockupRecipe(); recipe.device = device; recipe.finish = device.defaultFinish
                    recipe.use(preset); recipe.aspect = .photoPortrait
                    recipe.setScreen(screen,source:nil,at:0)
                    let studio = MockupScene(recipe,textureLimit:256)
                    let title = device.assetName + " " + preset.id
                    let rendered = try studio.png(longEdge:256)
                    let image = try XCTUnwrap(NSBitmapImageRep(data:rendered))
                    var count = 0, clipped = false
                    for y in stride(from:0,to:image.pixelsHigh,by:3) {
                        for x in stride(from:0,to:image.pixelsWide,by:3) {
                            guard let c = image.colorAt(x:x,y:y)?.usingColorSpace(.sRGB),
                                  c.greenComponent > 0.65, c.redComponent < 0.35, c.blueComponent < 0.35 else { continue }
                            count += 1
                            clipped = clipped || min(x,y,image.pixelsWide-1-x,image.pixelsHigh-1-y) < 3
                        }
                    }
                    XCTAssertGreaterThan(count,50,title)
                    XCTAssertFalse(clipped,title)
                    for angle in [0.0,25.0] {
                        var posed = recipe; posed.roll += angle; posed.pitch += angle/2
                        studio.pose(posed)
                        let matrix = studio.rig.simdTransform
                        let lowest = points.map { (matrix * SIMD4($0,1)).y }.min()!
                        XCTAssertEqual(lowest,deck,accuracy:0.003,title)
                    }
                    if preset.arrangement == .desk && [.iPhone17Pro,.iPadMini6,.macBookPro16,.proDisplayXDR,.iPhoneDuo].contains(device) {
                        recipe.aspect = .landscape; recipe.screens = []
                        let data = try MockupScene(recipe,textureLimit:1024).png(longEdge:1024)
                        let attachment = XCTAttachment(data:data,uniformTypeIdentifier:"public.png")
                        attachment.name = device.assetName + ".png"; attachment.lifetime = .keepAlways; add(attachment)
                    }
                }
            }
        }
    }
}
