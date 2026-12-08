import AppKit
import CoreText

struct GoogleFamily: Decodable, Identifiable {
    let name: String
    let folder: String
    let files: [String]
    let license: String
    var id: String { folder }

    static let catalog: [GoogleFamily] = {
        guard let url = Bundle.main.url(forResource: "GoogleFonts", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([GoogleFamily].self, from: data)) ?? []
    }()

    func style(for file: String) -> String {
        let stem = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
        let base = String(stem.prefix { $0 != "[" })
        let suffix = base.split(separator: "-", maxSplits: 1).dropFirst().first.map(String.init)
        return (suffix ?? "Regular") + (stem.contains("[") ? " · Variable" : "")
    }
    var defaultFile: String {
        files.first { style(for: $0).hasPrefix("Regular") } ?? files[0]
    }
}

enum FontLibrary {
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "CreativeRoom/Fonts")
    // File names and licenses refer to the same Google Fonts tree as the bundled catalog.
    private static let upstream = URL(string: "https://raw.githubusercontent.com/google/fonts/86aced91de05cd4f96a06838124cca45be337b2b")!

    @MainActor static var wordApp: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.Word") }

    @MainActor static func restore() {
        if let directory = wordApp?.appendingPathComponent("Contents/Resources/DFonts"),
           let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let fonts = files.filter { ["ttf", "ttc", "otf"].contains($0.pathExtension.lowercased()) }
            CTFontManagerRegisterFontURLs(fonts as CFArray, .process, true, nil)
        }
        // Use the same metric-compatible Office faces when reopening imported slides.
        if let engine = SlideExport.libreOffice()?.resolvingSymlinksInPath() {
            let fonts = engine.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/fonts/truetype")
            let faces = (try? FileManager.default.contentsOfDirectory(at: fonts, includingPropertiesForKeys: nil)) ?? []
            for file in faces where ["Carlito", "Caladea", "Liberation"].contains(where: file.lastPathComponent.hasPrefix)
                && file.pathExtension.lowercased() == "ttf" {
                CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
            }
        }
        if let roboto = Bundle.main.url(forResource: "Roboto", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(roboto as CFURL, .process, nil)
        }
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                         options: .skipsHiddenFiles) else { return }
        for case let file as URL in files where ["ttf","otf"].contains(file.pathExtension.lowercased()) {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
    }

    static func face(_ family: GoogleFamily, file: String) async throws -> NSFont {
        let directory = folder.appending(path: family.folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func local(_ name: String) async throws -> URL {
            let dest = directory.appending(path: name)
            if FileManager.default.fileExists(atPath: dest.path) { return dest }
            let remote = upstream.appending(path: family.folder).appendingPathComponent(name)
            let (data, response) = try await URLSession.shared.data(from: remote)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else {
                throw URLError(.badServerResponse)
            }
            try Task.checkCancellation()
            try data.write(to: dest, options: .atomic)
            return dest
        }
        _ = try await local(family.license)
        let url = try await local(file)
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first else {
            try? FileManager.default.removeItem(at: url)
            throw CocoaError(.fileReadCorruptFile)
        }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        let preferredStyle = file.localizedCaseInsensitiveContains("italic") ? "Italic" : "Regular"
        let descriptor = descriptors.first { item in
            let style = CTFontDescriptorCopyAttribute(item, kCTFontStyleNameAttribute) as? String
            return style?.caseInsensitiveCompare(preferredStyle) == .orderedSame
        } ?? first
        let name = CTFontCopyPostScriptName(CTFontCreateWithFontDescriptor(descriptor, 20, nil)) as String
        guard let font = NSFont(name: name, size: 20) else { throw CocoaError(.fileReadUnknown) }
        return font
    }
}
