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

    static let byteLimit = 100 * 1024 * 1024
    // Text files can carry arbitrary extensions (source code, configuration, logs).
    static let allowedTypes: [UTType] = [.data]
    private static let documentTypes: [String: NSAttributedString.DocumentType] = [
        "rtf": .rtf, "docx": .officeOpenXML, "odt": .openDocument, "doc": .docFormat
    ]

    private static func decodeText(_ data: Data) -> String? {
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard let string = String(data: data, encoding: utf16 ? .utf16 : .utf8),
              !string.unicodeScalars.contains(where: { $0.value < 32 && !(9...13).contains($0.value) }) else { return nil }
        return string
    }
    static let pasteTypes: [NSPasteboard.PasteboardType] = [.fileURL, .pdf, .png, .tiff, .init(UTType.jpeg.identifier)]

    static func file(_ url: URL) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= byteLimit else {
            throw AssistantError("Choose a regular file of 100 MiB or less.")
        }
        let type = info.contentType ?? UTType(filenameExtension: url.pathExtension)
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let kind: Kind
        if type?.conforms(to: .pdf) == true { kind = .pdf }
        else if url.pathExtension.lowercased() == "svg" { kind = .text }
        else if type?.conforms(to: .image) == true { kind = .image }
        else if documentTypes[url.pathExtension.lowercased()] != nil || decodeText(data) != nil { kind = .text }
        else { throw AssistantError("Couldn’t read " + url.lastPathComponent + ". Attach an image, PDF, Word, OpenDocument, RTF, or a text-based file.") }
        return Self(name: url.lastPathComponent, kind: kind, data: data)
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
        guard attachments.reduce(0, { $0 + $1.data.count }) <= byteLimit else {
            throw AssistantError("Attachments can total up to 100 MiB per message.")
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
        var payloadBytes = 0
        func append(_ part: Part) throws {
            switch part {
            case .picture(let data, _): payloadBytes += data.count
            case .text(let string): payloadBytes += string.utf8.count
            }
            guard payloadBytes <= byteLimit else {
                throw AssistantError("The prepared references exceed 100 MiB. Send the documents in separate messages.")
            }
            result.append(part)
        }
        for attachment in attachments {
            try Task.checkCancellation()
            try append(.text("Attachment: " + attachment.name))
            switch attachment.kind {
            case .image:
                guard let image = thumbnail(attachment.data, maxPixels: 2048),
                      let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    throw AssistantError("Couldn’t open " + attachment.name + " as an image.")
                }
                try append(.picture(bytes, mime: "image/png"))
            case .text:
                let ext = (attachment.name as NSString).pathExtension.lowercased()
                let string: String?
                if let type = documentTypes[ext] {
                    string = try NSAttributedString(data: attachment.data, options: [.documentType: type], documentAttributes: nil).string
                } else {
                    string = decodeText(attachment.data)
                }
                guard let string else { throw AssistantError("Couldn’t decode the text in " + attachment.name) }
                try append(.text(string))
            case .pdf:
                guard let document = PDFDocument(data: attachment.data), !document.isLocked, document.pageCount > 0 else {
                    throw AssistantError("Couldn’t open " + attachment.name + ". Check that the PDF is unlocked.")
                }
                let longestSide = max(512, min(1500, sqrt(48_000_000 / Double(document.pageCount))))
                for i in 0..<document.pageCount {
                    try Task.checkCancellation()
                    let parts: [Part] = try autoreleasepool {
                        guard let page = document.page(at: i) else { throw CocoaError(.fileReadCorruptFile) }
                        let size = page.bounds(for: .cropBox).size
                        guard size.width > 0, size.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
                        let scale = longestSide / max(size.width, size.height)
                        let thumbnail = page.thumbnail(of: CGSize(width: size.width * scale, height: size.height * scale), for: .cropBox)
                        guard let cg = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil),
                              let bytes = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
                            throw AssistantError("Couldn’t render page " + String(i + 1) + " of " + attachment.name)
                        }
                        return [.text("Page " + String(i + 1) + "\n" + (page.string ?? "")), .picture(bytes, mime: "image/jpeg")]
                    }
                    for part in parts { try append(part) }
                }
            }
        }
        return result
    }
}
