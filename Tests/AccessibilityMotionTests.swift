import AVFoundation
import XCTest
import CoreImage
@testable import CreativeRoom

final class AccessibilityMotionTests: XCTestCase {
    func testChecksNestedTextAgainstPaintedFrameAndDifferentThresholds() {
        XCTAssertEqual(AccessibilityAudit.contrast("FFFFFF","000000"),21,accuracy:0.001)
        let frame = Layer(kind:.frame,name:"Card",x:30,y:40,width:300,height:300,fill:"FFFFFF")
        var body = Layer(kind:.text,name:"Caption",x:20,y:20,width:140,height:22,fill:"888888",fontSize:11)
        body.parentID = frame.id
        var title = body
        title.id = UUID(); title.y = 70; title.fontSize = 24
        var hidden = title
        hidden.id = UUID(); hidden.visible = false
        let page = Artboard(layers:[frame,body,title,hidden])
        let audit = AccessibilityAudit(page:page,background:"000000")
        XCTAssertEqual(audit.scanned,2)
        XCTAssertEqual(audit.findings.map(\.id),[body.id])
        XCTAssertTrue(audit.findings[0].lowContrast)
        XCTAssertEqual(audit.findings[0].notes.count,2)
        var textured = frame
        var paint = LayerPaint("FFFFFF"); paint.kind = .linear; textured.paint = paint
        let manual = AccessibilityAudit(page:Artboard(layers:[textured,title]),background:"FFFFFF")
        XCTAssertEqual(manual.findings.count,1)
        XCTAssertFalse(manual.findings[0].lowContrast)
    }

    func testColorVisionPreviewPreservesDimensionsAndSimulatesRed() throws {
        let patch = CIImage(color:CIColor(red:1,green:0,blue:0)).cropped(to:CGRect(x:0,y:0,width:8,height:8))
        var colors = Set<String>()
        for mode in VisionPreview.allCases {
            let image = try XCTUnwrap(mode.image(patch))
            XCTAssertEqual(image.width,8)
            let pixel = try XCTUnwrap(NSBitmapImageRep(cgImage:image).colorAt(x:4,y:4))
            colors.insert(pixel.hex)
        }
        XCTAssertEqual(colors.count,4)
    }

    func testMiddleKeyAndIndependentCameraLens() {
        var recipe = MockupRecipe()
        recipe.rendering.perspective = true
        let scene = MockupScene(recipe,textureLimit:256)
        var motion = MockupMotion(.orbit,lens:70)
        motion.start.distance = 1; motion.end.distance = 1
        motion.end.lens = 110
        motion.middle = motion.camera(at:0.5)
        motion.middle?.tilt = -22
        XCTAssertEqual(motion.camera(at:0.5).tilt,-22)
        for step in 0...100 {
            XCTAssertTrue((-22...0).contains(motion.camera(at:Double(step)/100).tilt))
        }
        motion.apply(to:scene,recipe:recipe,at:0)
        let startZ = scene.camera.position.z
        motion.apply(to:scene,recipe:recipe,at:1)
        XCTAssertEqual(scene.camera.position.z,startZ,accuracy:0.0001)
        XCTAssertEqual(scene.camera.camera?.focalLength,110)
    }

    func testCameraPathAndMovie() async throws {
        var recipe = MockupRecipe()
        recipe.aspect = .wide
        var motion = MockupMotion(.push,lens:70)
        motion.duration = 3
        motion.start.turn = -27; motion.start.roll = -4
        motion.end.turn = 12
        XCTAssertEqual(motion.camera(at:0),motion.start)
        XCTAssertEqual(motion.camera(at:1).distance,motion.end.distance,accuracy:0.000001)
        XCTAssertEqual(motion.camera(at:0.5).distance,(motion.start.distance+motion.end.distance)/2,accuracy:0.000001)
        recipe.motion = motion
        XCTAssertEqual(try JSONDecoder().decode(MockupRecipe.self,from:JSONEncoder().encode(recipe)).motion,motion)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Camera-check-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at:url) }
        try await MockupMovie.write(recipe:recipe,motion:motion,to:url) { _ in }
        let asset = AVURLAsset(url:url)
        let tracks = try await asset.loadTracks(withMediaType:.video)
        let track = try XCTUnwrap(tracks.first)
        let rate = try await track.load(.nominalFrameRate)
        let duration = try await asset.load(.duration)
        let dimensions = try await track.load(.naturalSize)
        XCTAssertEqual(rate,60,accuracy:0.01)
        XCTAssertEqual(duration.seconds,3,accuracy:0.001)
        XCTAssertEqual(dimensions,CGSize(width:1920,height:1080))
        let generator = AVAssetImageGenerator(asset:asset)
        generator.requestedTimeToleranceAfter = .zero; generator.requestedTimeToleranceBefore = .zero
        func deviceArea(at frame: Int64) async throws -> Int {
            let (image,_) = try await generator.image(at:CMTime(value:frame,timescale:60))
            let pixels = NSBitmapImageRep(cgImage:image)
            // Violet screen inside the neutral studio backdrop.
            var area = 0
            for y in stride(from:0,to:pixels.pixelsHigh,by:8) {
                for x in stride(from:0,to:pixels.pixelsWide,by:8) {
                    if let c = pixels.colorAt(x:x,y:y)?.usingColorSpace(.sRGB), c.blueComponent-c.greenComponent > 0.10 { area += 1 }
                }
            }
            return area
        }
        let start = try await deviceArea(at:0), end = try await deviceArea(at:179)
        let attachment = XCTAttachment(contentsOfFile:url)
        attachment.name = "CreativeRoom - Camera push.mp4"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertGreaterThan(start,30)
        XCTAssertGreaterThan(Double(end),Double(start)*1.3)
    }
}
