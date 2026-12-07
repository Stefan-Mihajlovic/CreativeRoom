import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct DesignChatAttachment: Identifiable {
    enum Kind: String, Codable { case image, pdf, text }
    struct Preview: Identifiable, Codable {
        let id: UUID
        let name: String
        let kind: Kind
        let image: CGImage?
        private let thumbnailPNG: Data?
        private enum CodingKeys: String, CodingKey { case id, name, kind, thumbnailPNG }

        init(name: String, kind: Kind, image: CGImage?) {
            id = UUID(); self.name = name; self.kind = kind; self.image = image
            thumbnailPNG = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(UUID.self, forKey: .id)
            name = try values.decode(String.self, forKey: .name)
            kind = try values.decode(Kind.self, forKey: .kind)
            thumbnailPNG = try values.decodeIfPresent(Data.self, forKey: .thumbnailPNG)
            image = thumbnailPNG.flatMap { DesignChatAttachment.thumbnail($0, maxPixels: 512) }
        }
    }

    let preview: Preview
    var id: UUID { preview.id }
    var name: String { preview.name }
    var kind: Kind { preview.kind }
    let data: Data

    init(name: String, kind: Kind, data: Data) {
        self.data = data
        preview = Preview(name: name, kind: kind, image: kind == .image && data.count <= Self.byteLimit
                          ? Self.thumbnail(data, maxPixels: 512) : nil)
    }

    private static func thumbnail(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ] as CFDictionary)
    }

    static let byteLimit = 20 * 1024 * 1024
    static let allowedTypes: [UTType] = [.image, .pdf, .plainText, UTType(filenameExtension: "md") ?? .plainText]
    static let pasteTypes: [NSPasteboard.PasteboardType] = [.fileURL, .pdf, .png, .tiff, .init(UTType.jpeg.identifier)]

    static func file(_ url: URL) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= byteLimit else {
            throw AssistantError("Choose a file of 20 MB or less.")
        }
        let type = info.contentType ?? UTType(filenameExtension: url.pathExtension)
        let kind: Kind
        if type?.conforms(to: .image) == true { kind = .image }
        else if type?.conforms(to: .pdf) == true { kind = .pdf }
        else if type?.conforms(to: .plainText) == true || url.pathExtension.lowercased() == "md" { kind = .text }
        else { throw AssistantError("Choose an image, PDF, or plain text document.") }
        return Self(name: url.lastPathComponent, kind: kind, data: try Data(contentsOf: url))
    }

    static func paste(from board: NSPasteboard) throws -> [Self]? {
        let files = MediaImport.fileURLs(on: board)
        if !files.isEmpty { return try readFiles(files) }
        guard let type = board.availableType(from: Array(pasteTypes.dropFirst())),
              let data = board.data(forType: type) else { return nil }
        let pdf = type == .pdf
        return [Self(name: pdf ? "Pasted PDF" : "Pasted image", kind: pdf ? .pdf : .image, data: data)]
    }

    static func readFiles(_ urls: [URL]) throws -> [Self] {
        var files: [Self] = []
        for url in urls {
            files.append(try file(url))
            try validate(files)
        }
        return files
    }

    static func validate(_ attachments: [Self]) throws {
        guard attachments.count <= 8, attachments.reduce(0, { $0 + $1.data.count }) <= byteLimit else {
            throw AssistantError("Attach up to 8 files totaling 20 MB per message.")
        }
    }

    enum Part {
        case text(String)
        case picture(Data, mime: String)
    }

    // Both text and the rendered pages matter for design PDFs, including scanned references.
    static func parts(_ attachments: [Self]) throws -> [Part] {
        try validate(attachments)
        var result: [Part] = []
        var pages = 0
        for attachment in attachments {
            try Task.checkCancellation()
            result.append(.text("Attachment: " + attachment.name))
            switch attachment.kind {
            case .image:
                guard let image = thumbnail(attachment.data, maxPixels: 2048),
                      let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    throw AssistantError("Couldn’t open " + attachment.name + " as an image.")
                }
                result.append(.picture(bytes, mime: "image/png"))
            case .text:
                guard attachment.data.count <= 128_000, let string = String(data: attachment.data, encoding: .utf8) else {
                    throw AssistantError("Choose a UTF-8 text document smaller than 128 KB.")
                }
                result.append(.text(string))
            case .pdf:
                guard let document = PDFDocument(data: attachment.data), !document.isLocked, document.pageCount > 0 else {
                    throw AssistantError("Couldn’t open " + attachment.name + ". Check that the PDF is unlocked.")
                }
                pages += document.pageCount
                guard pages <= 20 else { throw AssistantError("Attach up to 20 PDF pages per message.") }
                for i in 0..<document.pageCount {
                    try Task.checkCancellation()
                    let parts: [Part] = try autoreleasepool {
                        guard let page = document.page(at: i) else { throw CocoaError(.fileReadCorruptFile) }
                        let size = page.bounds(for: .cropBox).size
                        guard size.width > 0, size.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
                        let scale = 1500 / max(size.width, size.height)
                        let thumbnail = page.thumbnail(of: CGSize(width: size.width * scale, height: size.height * scale), for: .cropBox)
                        guard let cg = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil),
                              let bytes = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
                            throw AssistantError("Couldn’t render page " + String(i + 1) + " of " + attachment.name)
                        }
                        return [.text("Page " + String(i + 1) + "\n" + String((page.string ?? "").prefix(8000))), .picture(bytes, mime: "image/jpeg")]
                    }
                    result.append(contentsOf: parts)
                }
            }
        }
        return result
    }
}
