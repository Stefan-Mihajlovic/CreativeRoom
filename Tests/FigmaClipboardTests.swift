import AppKit
import XCTest
@testable import CreativeRoom

final class FigmaClipboardTests: XCTestCase {
    func testFinderFileWinsOverIconOnCanvasAndInChat() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 9, pixelsHigh: 3, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: url)
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setData(Data("Finder preview".utf8), forType: .tiff)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([item]))
        let layer = try XCTUnwrap(FigmaClipboard.read(from: board)?.first)
        XCTAssertEqual(layer.fillStack.first?.imageData, png)
        XCTAssertEqual(layer.width / layer.height, 3, accuracy: 0.001)
        XCTAssertEqual(layer.name, url.deletingPathExtension().lastPathComponent)
        let file = try XCTUnwrap(DesignChatAttachment.paste(from: board)?.first)
        XCTAssertEqual(file.data, png)
        XCTAssertEqual(file.name, url.lastPathComponent)
        try FileManager.default.removeItem(at: url)
        let historyURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: historyURL) }
        let chat = DesignChatState(directory: historyURL)
        chat.attachments["test"] = [file]
        chat.append(.user, "Use this image", in: "test", previews: [file.preview])
        chat.attachments["test"] = nil
        let reopened = DesignChatState(directory: historyURL)
        reopened.load("test")
        let thumbnail = try XCTUnwrap(reopened.threads["test"]?.first?.previews.first?.image)
        XCTAssertEqual(thumbnail.width, 9)
        XCTAssertEqual(thumbnail.height, 3)
        XCTAssertThrowsError(try FigmaClipboard.read(from: board))

        board.clearContents()
        board.setData(png, forType: .png)
        let pasted = try XCTUnwrap(DesignChatAttachment.paste(from: board))
        guard case .picture(let contents, _) = try DesignChatAttachment.parts(pasted).last else { return XCTFail("Missing image") }
        XCTAssertEqual(NSBitmapImageRep(data: contents)?.pixelsWide, 9)
        board.clearContents()
        board.setString("ordinary text", forType: .string)
        XCTAssertNil(try DesignChatAttachment.paste(from: board))
    }

    func testDesktopCopyImportsNestedVectorContoursAndFills() throws {
        // Copied in Figma Desktop from a synthetic SVG. Only the used schema fields and
        // the two shapes are kept. The message uses the desktop app's Zstandard framing.
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/FigmaShapes.bin")
        let layers = try FigmaClipboard.layers(from: FigmaKiwi.decode(Data(contentsOf:url)))
        XCTAssertEqual(layers.map(\.kind), [.frame,.pen,.pen])
        XCTAssertEqual(layers[2].parentID,layers[0].id)
        XCTAssertEqual(layers[2].rect,CGRect(x:18,y:18,width:24,height:24))
        XCTAssertEqual(layers[1].fill,"417EDF")
        XCTAssertEqual(layers[2].fill,"FFD348")
        XCTAssertEqual(layers[2].contours?.first?.closed,true)
        XCTAssertTrue(layers[2].contains(CGPoint(x:30,y:30), tolerance:0))
        XCTAssertFalse(layers[2].contains(CGPoint(x:18,y:18), tolerance:0))
    }

    func testFigmaArchivePreservesEditableTextAndLayerOrder() throws {
        let frame = Layer(kind:.frame,name:"Clipboard card",x:15,y:40,width:200,height:100,fill:"133050")
        var label = Layer(kind:.text,name:"Card label",x:5,y:8,width:120,height:30,fill:"FFFFFF",text:"Zdravo!",fontSize:18,parentID:frame.id)
        label.typeSettings = TypeSettings(verticalAlignment: .bottom)
        let ellipse = Layer(kind:.ellipse,name:"Dot",x:4,y:52,width:10,height:10,fill:"FF0000",parentID:frame.id)
        let html = try FigmaClipboard.html(for:[frame,label,ellipse])
        let layers = try FigmaClipboard.layers(from:FigmaKiwi.decode(XCTUnwrap(FigmaClipboard.archive(in:html))))
        XCTAssertEqual(layers.map(\.name),[frame.name,label.name,ellipse.name])
        XCTAssertEqual(layers[1].kind,.text)
        XCTAssertEqual(layers[1].parentID,layers[0].id)
        XCTAssertEqual(layers[1].typography.resolvedVerticalAlignment, .bottom)
        XCTAssertEqual(layers[1].text,label.text)
        XCTAssertEqual(layers[1].fontSize,label.fontSize)
        XCTAssertEqual(layers[0].fill,frame.fill)
        XCTAssertEqual(layers[1].rect,label.rect)
    }

    func testTruncatedAndUnrelatedClipboardFailWithoutInsertion() throws {
        XCTAssertThrowsError(try FigmaKiwi.decode(Data("fig-kiwi".utf8)))
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.setString("ordinary clipboard text",forType:.string)
        XCTAssertNil(try FigmaClipboard.read(from:pb))
    }
}
