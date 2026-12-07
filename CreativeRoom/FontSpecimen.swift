import SwiftUI
import CoreText

/// Fetch only the glyphs needed for the family label. Full faces are fetched on selection.
private actor SpecimenCache {
    static let shared = SpecimenCache()
    private let cache = NSCache<NSString, NSFont>()
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "CreativeRoom/FontSpecimens")
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    func font(for family: GoogleFamily) async throws -> NSFont {
        let key = family.id as NSString
        if let existing = cache.object(forKey: key) { return existing }
        let file = directory.appending(path: family.id.replacingOccurrences(of: "/", with: "-"))
        func face(_ data: Data) -> NSFont? {
            guard let source = CGDataProvider(data: data as CFData), let font = CGFont(source) else { return nil }
            return CTFontCreateWithGraphicsFont(font, 17, nil, nil) as NSFont
        }
        if let data = try? Data(contentsOf: file), let font = face(data) {
            cache.setObject(font, forKey: key)
            return font
        }
        var request = URLComponents(string: "https://fonts.googleapis.com/css2")!
        request.queryItems = [URLQueryItem(name: "family", value: family.name), URLQueryItem(name: "text", value: family.name)]
        let (css, _) = try await session.data(from: request.url!)
        let style = String(decoding: css, as: UTF8.self)
        guard let start = style.range(of: "url("), let end = style[start.upperBound...].firstIndex(of: ")"),
              let url = URL(string: String(style[start.upperBound..<end])), url.scheme == "https",
              url.host == "fonts.gstatic.com" else { throw URLError(.badServerResponse) }
        let (data, _) = try await session.data(from: url)
        guard let font = face(data) else { throw URLError(.cannotDecodeContentData) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        cache.countLimit = 250
        cache.setObject(font, forKey: key)
        return font
    }
}

struct FontSpecimen: View {
    let family: GoogleFamily
    @State private var font: NSFont?
    var body: some View {
        Group {
            if let font {
                let label = NSAttributedString(string: family.name, attributes: [.font: font, .foregroundColor: NSColor.black])
                let size = label.size()
                let image = NSImage(size: CGSize(width: ceil(size.width) + 2, height: ceil(size.height) + 2),
                                    flipped: true) { _ in label.draw(at: CGPoint(x: 1, y: 1)); return true }
                Image(nsImage: image).renderingMode(.template).accessibilityLabel(family.name)
            } else { Text(family.name) }
        }.frame(minHeight: 23).task(id: family.id) {
            if let local = NSFontManager.shared.font(withFamily: family.name, traits: [], weight: 5, size: 17) {
                font = local
            } else {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                font = try? await SpecimenCache.shared.font(for: family)
            }
        }
    }
}
