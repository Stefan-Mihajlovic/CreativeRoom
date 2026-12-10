import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor final class DocumentImportActivity: ObservableObject {
    struct Job: Identifiable {
        let id = UUID()
        let filename: String
        var detail = "Preparing document…"
        var fraction: Double?
    }
    static let shared = DocumentImportActivity()
    @Published private(set) var jobs = [Job]()

    func begin(_ url: URL) -> UUID {
        let job = Job(filename: url.lastPathComponent)
        jobs.append(job)
        return job.id
    }

    func update(_ id: UUID, _ detail: String, fraction: Double? = nil) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].detail = detail
        jobs[index].fraction = fraction
    }

    func finish(_ id: UUID) { jobs.removeAll { $0.id == id } }
}

struct DocumentImportIndicator: View {
    @ObservedObject private var activity = DocumentImportActivity.shared

    var body: some View {
        if let job = activity.jobs.last {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Importing " + job.filename).lineLimit(1).truncationMode(.middle).font(.headline)
                    Text(job.detail).font(.caption).foregroundStyle(.secondary)
                    if let fraction = job.fraction { ProgressView(value: fraction).progressViewStyle(.linear) }
                }
            }
            .padding(14).frame(width: 350, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.22), radius: 8, y: 2)
            .padding(.top, 52).accessibilityElement(children: .combine)
            .allowsHitTesting(false)
        }
    }
}

enum CanvasDocumentImport {
    static let contentTypes = ["pdf", "doc", "docx", "ppt", "pptx"].compactMap { UTType(filenameExtension: $0) }

    static func supports(_ url: URL) -> Bool {
        guard url.isFileURL, let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return contentTypes.contains(type)
    }

    static func isPresentation(_ url: URL) -> Bool {
        ["ppt", "pptx"].contains(url.pathExtension.lowercased())
    }

    @MainActor static func layers(from url: URL, at origin: CGPoint = .zero) async throws -> [Layer] {
        guard supports(url) else { throw CocoaError(.fileReadUnsupportedScheme) }
        let converter = SlideExport.libreOffice()
        let word = FontLibrary.wordApp
        guard let script = Bundle.main.url(forResource: "import_document", withExtension: "py", subdirectory: "DocumentImporter") else {
            throw CocoaError(.fileNoSuchFile)
        }
        #if arch(arm64)
        let helperName = "document-import-arm64"
        #else
        let helperName = "document-import-x86_64"
        #endif
        let executable: URL
        let prefix: [String]
        if let helper = Bundle.main.url(forAuxiliaryExecutable: helperName) {
            executable = helper
            prefix = []
        } else {
            #if DEBUG
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            executable = support.appendingPathComponent("CreativeRoom/Converters/document-python/bin/python")
            guard FileManager.default.isExecutableFile(atPath: executable.path) else {
                throw AssistantError("The document importer is missing. Reinstall CreativeRoom or run Scripts/install-document-importer.sh for a development build.")
            }
            prefix = ["-B", script.path]
            #else
            throw AssistantError("The document importer is missing. Reinstall CreativeRoom to restore it.")
            #endif
        }
        let activity = DocumentImportActivity.shared
        let job = activity.begin(url)
        defer { activity.finish(job) }
        return try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temp) }
            let output = temp.appendingPathComponent("layers.json")
            let textLayout = temp.appendingPathComponent("text-layout.json")
            let task = Process(), progress = Pipe()
            let errorURL = temp.appendingPathComponent("conversion.log")
            _ = FileManager.default.createFile(atPath: errorURL.path, contents: nil)
            let errors = try FileHandle(forWritingTo: errorURL)
            defer { try? errors.close() }
            task.executableURL = executable
            task.arguments = prefix + [url.path, output.path, "--text-layout", textLayout.path, "--origin", String(Double(origin.x)), String(Double(origin.y))] +
                (converter.map { ["--engine", $0.path] } ?? []) + (word.map { ["--word-app", $0.path] } ?? [])
            task.standardInput = FileHandle.nullDevice
            task.standardError = errors
            task.standardOutput = progress
            try task.run()
            for try await line in progress.fileHandleForReading.bytes.lines {
                let fields = line.split(separator: "\t")
                if fields.count == 3, let page = Int(fields[1]), let count = Int(fields[2]), count > 0 {
                    await activity.update(job, "\(fields[0]) \(page) of \(count)", fraction: Double(page-1) / Double(count))
                } else if !line.isEmpty {
                    await activity.update(job, line)
                }
            }
            task.waitUntilExit()
            guard task.terminationStatus == 0 else {
                let detail = String(decoding: try Data(contentsOf: errorURL), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw AssistantError(detail.isEmpty ? "Could not read this document." : detail)
            }
            await activity.update(job, "Placing editable layers…")
            var layers = try JSONDecoder().decode([Layer].self, from: Data(contentsOf: output, options: .mappedIfSafe))
            let geometry = try JSONDecoder().decode([String: PDFLineLayout].self, from: Data(contentsOf: textLayout))
            if url.pathExtension.lowercased() == "pdf" {
                layers = PDFParagraphImport.place(layers, geometry: geometry)
            } else {
                for i in layers.indices {
                    geometry[layers[i].id.uuidString.lowercased()]?.place(&layers[i])
                }
            }
            for i in layers.indices {
                if layers[i].kind == .image { layers[i].migrateImageFill() }
            }
            guard Artboard.validLayers(layers) else { throw AssistantError("The imported document contains invalid geometry.") }
            return layers
        }.value
    }
}

/// Transient metrics from a PDF display list (also used for paginated Word documents).
/// Convert them once to ordinary editable text, tracking and layer geometry.
struct PDFLineLayout: Decodable {
    struct Position: Decodable { let offset: Int; let x: Double }
    let x, y, stroke: Double
    let positions: [Position]

    func place(_ layer: inout Layer) {
        var settings = layer.typography
        settings.verticalAlignment = .top
        layer.typeSettings = settings
        // Keep the source face for styled spans even when this Mac substitutes a font.
        let sourceFace = layer.fontName ?? layer.font.fontName
        let italic = sourceFace.localizedCaseInsensitiveContains("italic") || sourceFace.localizedCaseInsensitiveContains("oblique")
        let baseRun = TextRun(location: 0, length: layer.text.utf16.count, fontName: sourceFace,
                              size: layer.fontSize, color: layer.fill, systemBold: layer.bold, italic: italic)
        if NSFont(name: sourceFace, size: layer.fontSize) == nil { layer.textRuns = [baseRun] }
        let text = layer.attributedText
        let glyphs = GlyphLayout(text, width: .greatestFiniteMagnitude)
        guard glyphs.range.length > 0 else { return }
        let layout = glyphs.layout
        let length = text.length
        var tracking = [Double](repeating: 0, count: length)
        var previous: (offset: Int, source: Double, native: Double)?
        for pos in positions where (0..<length).contains(pos.offset) {
            let glyph = layout.glyphIndexForCharacter(at: pos.offset)
            guard NSLocationInRange(glyph, glyphs.range), layout.characterIndexForGlyph(at: glyph) == pos.offset else { continue }
            let native = layout.location(forGlyphAt: glyph).x
            // PDF ligatures can map several Unicode characters to the same glyph origin.
            if let prior = previous, abs(pos.x - prior.source) < 0.001 { continue }
            if let prior = previous, pos.offset > prior.offset, pos.x > prior.source, native >= prior.native {
                let adjustment = (pos.x - prior.source) - (native - prior.native)
                // Put the advance on the entire composed character, including surrogate pairs.
                let range = (layer.text as NSString).rangeOfComposedCharacterSequence(at: prior.offset)
                if abs(adjustment) > 0.025 && abs(adjustment) < max(layer.width, layer.fontSize) {
                    for index in range.location..<NSMaxRange(range) { tracking[index] = adjustment }
                }
            }
            previous = (pos.offset, pos.x, native)
        }
        if stroke != 0 || tracking.contains(where: { $0 != 0 }) {
            var runs: [TextRun] = []
            var start = 0
            for end in 1...length where end == length || tracking[end] != tracking[start] {
                var run = baseRun
                run.location = start
                run.length = end - start
                run.tracking = tracking[start]
                run.strokePercent = stroke == 0 ? nil : stroke
                runs.append(run)
                start = end
            }
            layer.textRuns = runs
        }
        layer.fitEditedText()
        let first = glyphs.range.location
        let baseline = layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil).minY + layout.location(forGlyphAt: first).y
        let angle = -layer.angle * .pi / 180
        let dx = layer.width / 2, dy = layer.height / 2 - baseline
        layer.x = x + dx * cos(angle) - dy * sin(angle) - layer.width / 2
        layer.y = y + dx * sin(angle) + dy * cos(angle) - layer.height / 2
    }
}
