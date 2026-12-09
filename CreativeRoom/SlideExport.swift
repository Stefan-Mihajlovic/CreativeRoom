import AppKit
import PDFKit
import UniformTypeIdentifiers

enum SlideFormat: String, CaseIterable {
    case pptx, ppt, odp, pdf

    var title: String {
        switch self {
        case .pptx: "PowerPoint (.pptx)"
        case .ppt: "PowerPoint 97–2003 (.ppt)"
        case .odp: "OpenDocument (.odp)"
        case .pdf: "PDF (.pdf)"
        }
    }
}

enum SlideExport {
    private static let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let package = "http://schemas.openxmlformats.org/package/2006"
    private static let ppt = "http://schemas.openxmlformats.org/presentationml/2006/main"
    private static let drawing = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let odp = "application/vnd.oasis.opendocument.presentation"

    // AppKit drawing and custom effects use the editor's graphics context on the main thread.
    // Only the rendered images and dimensions cross into the packaging task.
    @MainActor static func write(_ design: Design, format: SlideFormat, to destination: URL, converter: URL? = nil) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let pdf = PDFDocument()
        var rendered: [ExportedSlide] = []
        let images = temp.appendingPathComponent("images")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        let slides = design.boards.flatMap { $0.slides.filter(\.visible) }
        var morphSlides = Set<UUID>()
        if format == .pptx {
            for i in slides.indices where slides[i].slideTransition?.kind == .smart {
                morphSlides.insert(slides[i].id)
                if i > 0 { morphSlides.insert(slides[i - 1].id) }
            }
        }
        for board in design.boards {
            for slide in board.slides where slide.visible {
                try autoreleasepool {
                    let art = try board.exportArea(selection: [slide.id])
                    if format == .pdf {
                        let view = PrintView(frame: art.rect)
                        view.board = art
                        guard let page = PDFDocument(data: view.dataWithPDF(inside: art.rect))?.page(at: 0) else {
                            throw AssistantError("Could not render " + slide.name + ".")
                        }
                        pdf.insert(page, at: pdf.pageCount)
                    } else {
                        rendered.append(try ExportedSlide(art: art, slide: slide, number: rendered.count + 1, images: images, morphObjects: morphSlides.contains(slide.id), editable: format == .pptx || format == .ppt))
                    }
                }
                await Task.yield()
            }
        }
        if format == .pdf {
            guard pdf.pageCount > 0 else { throw AssistantError("There are no visible slides to export.") }
            guard let data = pdf.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: destination, options: .atomic)
            return
        }
        let pages = rendered
        guard let size = pages.first?.size else { throw AssistantError("There are no visible slides to export.") }
        try await Task.detached(priority: .userInitiated) {
            let folder = temp.appendingPathComponent("package")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let archive = temp.appendingPathComponent(format == .odp ? "Deck.odp" : "Deck.pptx")
            switch format {
            case .odp:
                try makeODP(pages, size: size, folder: folder, images: images)
                try run("/usr/bin/zip", ["-X", "-q", "-0", archive.path, "mimetype"], in: folder)
                try run("/usr/bin/zip", ["-X", "-q", "-r", archive.path, "META-INF", "Pictures", "styles.xml", "content.xml"], in: folder)
            case .pptx, .ppt:
                try makePPTX(pages, size: size, folder: folder, images: images)
                try run("/usr/bin/zip", ["-X", "-q", "-r", archive.path, "."], in: folder)
            case .pdf: return
            }
            var output = archive
            if format == .ppt {
                guard let converter else { throw AssistantError("Install LibreOffice to export PowerPoint 97–2003 files.") }
                let profile = temp.appendingPathComponent("office-profile")
                try run(converter.path, ["-env:UserInstallation=" + profile.absoluteString, "--headless", "--convert-to", "ppt:MS PowerPoint 97", "--outdir", temp.path, archive.path], in: temp)
                output = temp.appendingPathComponent("Deck.ppt")
                let magic = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
                guard let stream = try? FileHandle(forReadingFrom: output) else { throw AssistantError("LibreOffice did not produce a PowerPoint file.") }
                defer { try? stream.close() }
                guard try stream.read(upToCount: 8) == magic else { throw AssistantError("The PowerPoint conversion failed.") }
            }
            try Data(contentsOf: output, options: .mappedIfSafe).write(to: destination, options: .atomic)
        }.value
    }

    @MainActor static func libreOffice() -> URL? {
        let bundle = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.libreoffice.script")
        let privateEngine = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CreativeRoom/Converters/LibreOfficeDev.app/Contents/MacOS/soffice")
        let candidates: [String?] = [bundle?.appendingPathComponent("Contents/MacOS/soffice").path, privateEngine?.path,
                          "/Applications/LibreOffice.app/Contents/MacOS/soffice", "/opt/homebrew/bin/soffice", "/usr/local/bin/soffice"]
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        return (candidates.compactMap { $0 } + path.split(separator: ":").map { String($0) + "/soffice" })
            .first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }

    private static func run(_ executable: String, _ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AssistantError("Could not complete the slide export with " + process.executableURL!.lastPathComponent + ".") }
    }

    private static func put(_ value: String, at path: String, in folder: URL) throws {
        let file = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: file)
    }

    // Office presentations share a page size. Center other aspect ratios without cropping.
    private static func fit(_ image: CGSize, in page: CGSize) -> CGRect {
        let scale = min(page.width / image.width, page.height / image.height)
        let width = image.width * scale, height = image.height * scale
        return CGRect(x: (page.width - width) / 2, y: (page.height - height) / 2, width: width, height: height)
    }

    private static func makeODP(_ pages: [ExportedSlide], size: CGSize, folder: URL, images: URL) throws {
        let ns = "urn:oasis:names:tc:opendocument:xmlns:"
        let namespaces = """
        xmlns:office="\(ns)office:1.0" xmlns:draw="\(ns)drawing:1.0" xmlns:svg="\(ns)svg-compatible:1.0" xmlns:style="\(ns)style:1.0" xmlns:fo="\(ns)xsl-fo-compatible:1.0" xmlns:xlink="http://www.w3.org/1999/xlink" xmlns:presentation="\(ns)presentation:1.0" xmlns:anim="\(ns)animation:1.0" xmlns:smil="\(ns)smil-compatible:1.0" office:version="1.3"
        """
        // Scale the longest page dimension to a conventional presentation size.
        func length(_ value: CGFloat) -> String { String(Double(value * 33.867 / max(size.width, size.height))) + "cm" }
        let styles = """
        <office:document-styles \(namespaces)><office:styles/><office:automatic-styles><style:page-layout style:name="Layout"><style:page-layout-properties fo:page-width="\(length(size.width))" fo:page-height="\(length(size.height))" style:print-orientation="\(size.width >= size.height ? "landscape" : "portrait")"/></style:page-layout></office:automatic-styles><office:master-styles><style:master-page style:name="Default" style:page-layout-name="Layout"/></office:master-styles></office:document-styles>
        """
        try put(odp, at: "mimetype", in: folder)
        try put(styles, at: "styles.xml", in: folder)
        try FileManager.default.moveItem(at: images, to: folder.appendingPathComponent("Pictures"))
        func entry(_ path: String, _ type: String) -> String {
            #"<manifest:file-entry manifest:full-path="\#(path)" manifest:media-type="\#(type)"/>"#
        }
        var manifest = entry("/", odp) + entry("content.xml", "text/xml") + entry("styles.xml", "text/xml")
        var slides = ""
        for (index, page) in pages.enumerated() {
            let number = index + 1, rect = fit(page.size, in: size)
            slides += #"<draw:page draw:name="Slide \#(number)" xml:id="page\#(number)" draw:master-page-name="Default">"#
            for (i, picture) in page.pictures.enumerated() {
                let path = "Pictures/" + picture.file
                slides += """
                <draw:frame draw:name="Artwork \(i+1)" xml:id="p\(number)s\(i+2)" draw:id="p\(number)s\(i+2)" svg:x="\(length(rect.minX))" svg:y="\(length(rect.minY))" svg:width="\(length(rect.width))" svg:height="\(length(rect.height))"><draw:image xlink:href="\(path)" xlink:type="simple" xlink:show="embed" xlink:actuate="onLoad"/></draw:frame>
                """
                manifest += entry(path, "image/png")
            }
            slides += page.odpTiming(page: number) + "</draw:page>"
        }
        try put("<office:document-content \(namespaces)><office:body><office:presentation>\(slides)</office:presentation></office:body></office:document-content>", at: "content.xml", in: folder)
        try put("<manifest:manifest xmlns:manifest=\"\(ns)manifest:1.0\" manifest:version=\"1.3\">\(manifest)</manifest:manifest>", at: "META-INF/manifest.xml", in: folder)
    }

    // Notes pages inherit their placeholder positions from a single, printable notes master.
    private static func notesPage(text: String?, slideSize: CGSize) -> String {
        let master = text == nil
        func placeholder(_ id: Int, type: String, name: String, rect: CGRect, body: String = "") -> String {
            let index = type == "body" ? #" idx="1""# : ""
            let shape = master ? """
            <a:xfrm><a:off x="\(Int(rect.minX))" y="\(Int(rect.minY))"/><a:ext cx="\(Int(rect.width))" cy="\(Int(rect.height))"/></a:xfrm>
            <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
            """ : ""
            return """
            <p:sp><p:nvSpPr><p:cNvPr id="\(id)" name="\(name)"/><p:cNvSpPr/><p:nvPr><p:ph type="\(type)"\(index)/></p:nvPr></p:nvSpPr><p:spPr>\(shape)</p:spPr>\(body)</p:sp>
            """
        }
        let normalized = (text ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let paragraphs = normalized.components(separatedBy: "\n").map { line in
            line.isEmpty ? "<a:p/>" : #"<a:p><a:r><a:t>\#(PowerPointShape.escaped(line))</a:t></a:r></a:p>"#
        }.joined()
        let previewRect = fit(slideSize, in: CGSize(width: 5_943_600, height: 3_657_600)).offsetBy(dx: 457_200, dy: 457_200)
        let preview = placeholder(2, type: "sldImg", name: "Slide Image", rect: previewRect)
        let notes = placeholder(3, type: "body", name: "Notes", rect: CGRect(x: 457_200, y: 4_572_000, width: 5_943_600, height: 4_114_800),
                                body: "<p:txBody><a:bodyPr/><a:lstStyle/>\(paragraphs)</p:txBody>")
        let root = master ? "notesMaster" : "notes"
        let colors = master
            ? #"<p:clrMap accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" bg1="lt1" bg2="lt2" folHlink="folHlink" hlink="hlink" tx1="dk1" tx2="dk2"/>"#
            : "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>"
        return """
        <p:\(root) xmlns:p="\(ppt)" xmlns:a="\(drawing)"><p:cSld><p:spTree>
        <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>
        \(preview)\(notes)</p:spTree></p:cSld>\(colors)</p:\(root)>
        """
    }

    private static func makePPTX(_ pages: [ExportedSlide], size: CGSize, folder: URL, images: URL) throws {
        // The bundled blank master supplies the theme, layout and their static relationships.
        guard let master = Bundle.main.url(forResource: "PresentationMaster", withExtension: "zip") else { throw CocoaError(.fileNoSuchFile) }
        try run("/usr/bin/unzip", ["-q", master.path, "-d", folder.path], in: folder)
        try FileManager.default.moveItem(at: images, to: folder.appendingPathComponent("ppt/media"))
        func relationship(_ id: String, _ type: String, _ target: String) -> String {
            #"<Relationship Id="\#(id)" Type="\#(rel)/\#(type)" Target="\#(target)"/>"#
        }
        func relationships(_ entries: String) -> String { "<Relationships xmlns=\"\(package)/relationships\">\(entries)</Relationships>" }
        func override(_ part: String, _ type: String) -> String {
            #"<Override PartName="/ppt/\#(part)" ContentType="application/vnd.openxmlformats-officedocument.\#(type)+xml"/>"#
        }
        // Use EMUs, setting the longest edge to 13 1/3 inches.
        func emu(_ value: CGFloat) -> Int { Int((value * 12_192_000 / max(size.width, size.height)).rounded()) }
        var ids = "", links = relationship("master", "slideMaster", "slideMasters/slideMaster1.xml")
        var types = override("theme/theme1.xml", "theme") + override("presentation.xml", "presentationml.presentation.main")
            + override("slideLayouts/slideLayout1.xml", "presentationml.slideLayout") + override("slideMasters/slideMaster1.xml", "presentationml.slideMaster")
        var notesMasterID = ""
        if pages.contains(where: { $0.speakerNotes?.isEmpty == false }) {
            let path = "notesMasters/notesMaster1.xml"
            notesMasterID = #"<p:notesMasterIdLst><p:notesMasterId r:id="notesMaster"/></p:notesMasterIdLst>"#
            links += relationship("notesMaster", "notesMaster", path)
            // PowerPoint repairs a package if the notes master shares the slide master's theme part.
            try FileManager.default.copyItem(at: folder.appendingPathComponent("ppt/theme/theme1.xml"),
                                             to: folder.appendingPathComponent("ppt/theme/theme2.xml"))
            types += override(path, "presentationml.notesMaster") + override("theme/theme2.xml", "theme")
            try put(notesPage(text: nil, slideSize: size), at: "ppt/" + path, in: folder)
            try put(relationships(relationship("theme", "theme", "../theme/theme2.xml")),
                    at: "ppt/notesMasters/_rels/notesMaster1.xml.rels", in: folder)
        }
        for (index, page) in pages.enumerated() {
            let number = index + 1, rect = fit(page.size, in: size)
            let filename = "slide\(number).xml"
            ids += #"<p:sldId id="\#(256 + index)" r:id="slide\#(number)"/>"#
            links += relationship("slide\(number)", "slide", "slides/" + filename)
            types += override("slides/" + filename, "presentationml.slide")
            var slideRels = relationship("layout", "slideLayout", "../slideLayouts/slideLayout1.xml")
            if let notes = page.speakerNotes, !notes.isEmpty {
                let notesName = "notesSlide\(number).xml"
                let path = "notesSlides/" + notesName
                slideRels += relationship("notes", "notesSlide", "../" + path)
                types += override(path, "presentationml.notesSlide")
                try put(notesPage(text: notes, slideSize: size), at: "ppt/" + path, in: folder)
                let notesRels = relationship("slide", "slide", "../slides/" + filename)
                    + relationship("master", "notesMaster", "../notesMasters/notesMaster1.xml")
                try put(relationships(notesRels), at: "ppt/notesSlides/_rels/" + notesName + ".rels", in: folder)
            }
            var pictures = ""
            for (i, picture) in page.pictures.enumerated() {
                let scale = rect.width / page.size.width
                let pictureRect = picture.bounds.map {
                    CGRect(x: rect.minX + $0.minX * scale, y: rect.minY + $0.minY * scale, width: $0.width * scale, height: $0.height * scale)
                } ?? rect
                let name = PowerPointShape.escaped(picture.morphName ?? picture.layerName ?? "Artwork " + String(i + 1))
                if let layer = picture.native {
                    pictures += PowerPointShape.xml(layer, id: i + 2, name: picture.morphName ?? layer.name,
                                                    box: pictureRect, emu: emu, points: scale * 960 / max(size.width, size.height), placement: picture.placement)
                    continue
                }
                let rid = "artwork" + String(i+1)
                slideRels += relationship(rid, "image", "../media/" + picture.file)
                let geometry = picture.placement?.geometry ?? #"<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>"#
                pictures += """
                <p:pic><p:nvPicPr><p:cNvPr id="\(i+2)" name="\(name)"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>
                <p:blipFill><a:blip r:embed="\(rid)">\(picture.imageAlpha)</a:blip>\(picture.crop)<a:stretch><a:fillRect/></a:stretch></p:blipFill>
                <p:spPr><a:xfrm\(picture.placement?.transform ?? "")><a:off x="\(emu(pictureRect.minX))" y="\(emu(pictureRect.minY))"/><a:ext cx="\(emu(pictureRect.width))" cy="\(emu(pictureRect.height))"/></a:xfrm>\(geometry)</p:spPr></p:pic>
                """
            }
            let xml = """
            <p:sld xmlns:p="\(ppt)" xmlns:a="\(drawing)" xmlns:r="\(rel)" xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main" xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" mc:Ignorable="p14"><p:cSld><p:spTree>
            <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>
            \(pictures)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>\(page.pptTransition)\(page.pptTiming)</p:sld>
            """
            try put(xml, at: "ppt/slides/" + filename, in: folder)
            try put(relationships(slideRels), at: "ppt/slides/_rels/" + filename + ".rels", in: folder)
        }
        try put(relationships(relationship("office", "officeDocument", "ppt/presentation.xml")), at: "_rels/.rels", in: folder)
        try put(relationships(links), at: "ppt/_rels/presentation.xml.rels", in: folder)
        try put("""
        <p:presentation xmlns:p="\(ppt)" xmlns:r="\(rel)"><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="master"/></p:sldMasterIdLst>\(notesMasterID)<p:sldIdLst>\(ids)</p:sldIdLst><p:sldSz cx="\(emu(size.width))" cy="\(emu(size.height))"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>
        """, at: "ppt/presentation.xml", in: folder)
        try put("""
        <Types xmlns="\(package)/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/>\(types)</Types>
        """, at: "[Content_Types].xml", in: folder)
    }
}
