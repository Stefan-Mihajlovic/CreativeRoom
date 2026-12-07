import SwiftUI

struct FramePreset: Identifiable {
    let name: String
    let width: Int
    let height: Int
    var id: String { name }
    var dimensions: String { "\(width) × \(height)" }

    init(_ name: String, _ width: Int, _ height: Int) {
        self.name = name
        self.width = width
        self.height = height
    }

    static let categories: [(name: String, presets: [FramePreset])] = [
        ("Phone", [
            .init("iPhone SE", 375, 667), .init("iPhone 13 mini", 375, 812),
            .init("iPhone 14", 390, 844), .init("iPhone 15 / 16", 393, 852),
            .init("iPhone 15 / 16 Plus", 430, 932), .init("iPhone 16 Pro / 17", 402, 874),
            .init("iPhone 16 / 17 Pro Max", 440, 956), .init("iPhone Air", 420, 912),
            .init("Android compact", 360, 800), .init("Android large", 412, 915)
        ]),
        ("Tablet", [
            .init("iPad mini", 744, 1133), .init("iPad / iPad Air 11″", 820, 1180),
            .init("iPad Pro 11″ (M4)", 834, 1210), .init("iPad Air 13″", 1024, 1366),
            .init("iPad Pro 13″ (M4)", 1032, 1376), .init("Android tablet", 800, 1280)
        ]),
        ("Desktop", [
            .init("MacBook Air 13″ (M2)", 1470, 956), .init("MacBook Air 15″", 1710, 1107),
            .init("MacBook Pro 14″", 1512, 982), .init("MacBook Pro 16″", 1728, 1117),
            .init("Desktop", 1440, 1024), .init("Full HD", 1920, 1080), .init("4K UHD", 3840, 2160)
        ]),
        ("Aspect ratios", [
            .init("16:9", 1920, 1080), .init("9:16", 1080, 1920), .init("16:10", 1440, 900),
            .init("4:3", 1024, 768), .init("3:2", 1440, 960), .init("1:1", 1080, 1080),
            .init("4:5", 1080, 1350), .init("21:9", 2520, 1080)
        ]),
        ("Watch", [.init("Apple Watch 41 mm", 176, 215), .init("Apple Watch 45 mm", 198, 242),
                   .init("Apple Watch Ultra", 205, 251)]),
        ("Print & social", [.init("A4 · 72 dpi", 595, 842), .init("US Letter · 72 dpi", 612, 792),
                            .init("Social post", 1080, 1080), .init("Story", 1080, 1920),
                            .init("Video thumbnail", 1280, 720)])
    ]
}

struct FramePresetBrowser: View {
    var apply: (FramePreset) -> Void
    @State private var query = ""
    @State private var expanded: Set<String> = ["Phone"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Frame presets").font(.headline)
            TextField("Search sizes", text: $query)
            ForEach(FramePreset.categories, id: \.name) { category in
                let matches = category.presets.filter { preset in
                    query.isEmpty || category.name.localizedCaseInsensitiveContains(query) ||
                    preset.name.localizedCaseInsensitiveContains(query) || preset.dimensions.contains(query)
                }
                if !matches.isEmpty {
                    DisclosureGroup(isExpanded: Binding(get: { !query.isEmpty || expanded.contains(category.name) },
                        set: { expand in
                            if expand { expanded.insert(category.name) } else { expanded.remove(category.name) }
                        })) {
                        ForEach(matches) { preset in
                            Button { apply(preset) } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(preset.name)
                                    Text(preset.dimensions).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    } label: { Text(category.name).fontWeight(.medium) }
                }
            }
        }
    }
}
