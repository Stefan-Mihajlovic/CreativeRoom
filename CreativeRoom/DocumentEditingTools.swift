import SwiftUI

enum DocumentTool: String, Identifiable {
    case find = "Find and replace", fonts = "Replace fonts", rename = "Rename selected layers"
    case paste = "Paste selected properties", slides = "Slide overview"
    var id: Self { self }
}

struct DocumentTextMatch: Identifiable {
    let page: UUID
    let layer: UUID
    let range: NSRange
    let title: String
    let excerpt: String
    var id: String { "\(page)/\(layer)/\(range.location)" }
}

extension Design {
    func textMatches(_ query: String) -> [DocumentTextMatch] {
        guard !query.isEmpty else { return [] }
        return boards.flatMap { board in
            board.layers.flatMap { layer -> [DocumentTextMatch] in
                guard layer.kind == .text else { return [] }
                let string = layer.text as NSString
                return layer.matchRanges(query).map { range in
                    let start = max(0, range.location - 24), end = min(string.length, NSMaxRange(range) + 32)
                    let excerpt = string.substring(with: string.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end-start)))
                    return DocumentTextMatch(page: board.id, layer: layer.id, range: range,
                                             title: board.name + " · " + layer.name, excerpt: excerpt)
                }
            }
        }
    }

    mutating func editDocumentText(_ edit: (UUID, inout Layer) -> Void) {
        for p in boards.indices {
            let original = boards[p], scene = original.scene
            var page = original
            for i in page.layers.indices where page.layers[i].kind == .text && scene.byID[page.layers[i].id]?.locked == false {
                edit(page.id, &page.layers[i])
            }
            if page != original {
                page.noteOverrides(from: original)
                page.reflow()
                boards[p] = page
            }
        }
        syncInstances()
    }
}

extension Layer {
    func matchRanges(_ query: String) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        let value = text as NSString
        var start = 0, result: [NSRange] = []
        while start < value.length {
            let match = value.range(of: query, options: [.caseInsensitive], range: NSRange(location: start, length: value.length-start))
            guard match.location != NSNotFound, match.length > 0 else { break }
            result.append(match)
            start = NSMaxRange(match)
        }
        return result
    }

    mutating func replaceText(_ query: String, with replacement: String, only range: NSRange? = nil) {
        let matches = matchRanges(query).filter { range == nil || range == $0 }
        guard !matches.isEmpty else { return }
        let result = NSMutableAttributedString(attributedString: attributedText)
        for match in matches.reversed() { result.replaceCharacters(in: match, with: replacement) }
        if textRuns == nil { text = result.string } else { readRichText(result) }
        textVariable = nil
        fitEditedText()
    }

    var usedFontFamilies: Set<String> {
        var names: Set<String> = [font.familyName ?? font.fontName]
        for run in textRuns ?? [] { names.insert(run.font.familyName ?? run.fontName) }
        return names
    }

    mutating func replaceFontFamily(_ old: String, with family: String) {
        func replacement(_ face: NSFont) -> NSFont? {
            guard (face.familyName ?? face.fontName) == old else { return nil }
            let converted = NSFontManager.shared.convert(face, toFamily: family)
            if converted.familyName == family { return converted }
            let manager = NSFontManager.shared
            return manager.font(withFamily: family, traits: manager.traits(of: face), weight: manager.weight(of: face), size: face.pointSize)
                ?? manager.font(withFamily: family, traits: [], weight: manager.weight(of: face), size: face.pointSize)
        }
        if let base = replacement(font) {
            fontName = base.fontName
            bold = NSFontManager.shared.traits(of: base).contains(.boldFontMask)
            typeSettings?.weight = nil
        }
        if var runs = textRuns {
            for i in runs.indices {
                if let face = replacement(runs[i].font) {
                    runs[i].fontName = face.fontName
                    runs[i].systemBold = nil
                    runs[i].weight = nil
                }
            }
            textRuns = runs
        }
        fitEditedText()
    }
}

enum PasteAttribute: String, CaseIterable, Identifiable {
    case face = "Typeface", size = "Font size", line = "Line height", spacing = "Letter spacing"
    case fill = "Fills", stroke = "Strokes", effects = "Effects", opacity = "Opacity", corners = "Corner radius"
    var id: Self { self }
    func supports(_ layer: Layer) -> Bool {
        switch self {
        case .face, .size, .line, .spacing: layer.kind == .text
        case .fill: layer.supportsFillInspector
        case .corners: layer.supportsCornerRadius
        default: true
        }
    }
}

struct CopiedProperties {
    static let type = NSPasteboard.PasteboardType("studio.creativeroom.layer-properties")
    static func copy(_ layer: Layer) {
        // Carry appearance only. A copied video or image layer can own substantial unrelated media.
        var sample = Layer(kind: layer.kind, name: layer.name, x: 0, y: 0, width: 1, height: 1)
        sample.fontName = layer.fontName; sample.bold = layer.bold; sample.fontSize = layer.fontSize
        sample.typeSettings = layer.typeSettings; sample.textRuns = nil
        sample.setFills(layer.fillStack); sample.setStrokes(layer.strokeStack)
        sample.effects = layer.effects; sample.opacity = layer.opacity
        sample.corner = layer.corner; sample.cornerRadii = layer.cornerRadii
        guard let data = try? PropertyListEncoder().encode(sample) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: type)
    }
    static func read() -> Layer? {
        NSPasteboard.general.data(forType: type).flatMap { try? PropertyListDecoder().decode(Layer.self, from: $0) }
    }
    static func apply(_ keys: Set<PasteAttribute>, from source: Layer, to layer: inout Layer) {
        let previous = layer
        var style = layer.typography
        for key in keys where key.supports(source) && key.supports(layer) {
            switch key {
            case .face: layer.fontName = source.fontName; layer.bold = source.bold; style.weight = source.typography.weight
            case .size: layer.fontSize = source.fontSize
            case .line: style.lineHeight = source.typography.lineHeight; style.lineHeightPercent = source.typography.lineHeightPercent
            case .spacing: style.tracking = source.typography.tracking
            case .fill: layer.setFills(source.fillStack)
            case .stroke: layer.setStrokes(source.strokeStack)
            case .effects: layer.setInspectorEffects(source.effects ?? [])
            case .opacity: layer.opacity = source.opacity
            case .corners: layer.corner = source.corner; layer.cornerRadii = source.cornerRadii
            }
        }
        if style != layer.typography { layer.typeSettings = style }
        layer.reconcileTextStyle(afterEditing: previous)
    }
}

struct PastePropertiesSheet: View {
    let source: Layer
    let targets: [Layer]
    let apply: (Set<PasteAttribute>) -> Void
    @State private var checked: Set<PasteAttribute> = []
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste properties from " + source.name).font(.headline)
            ForEach(PasteAttribute.allCases.filter { key in key.supports(source) && targets.contains(where: key.supports) }) { key in
                Toggle(key.rawValue, isOn: Binding(get: { checked.contains(key) }, set: { if $0 { checked.insert(key) } else { checked.remove(key) } }))
            }
            HStack { Button("Cancel") { dismiss() }; Spacer(); Button("Apply") { apply(checked); dismiss() }.disabled(checked.isEmpty).keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width: 320)
    }
}

struct DocumentTextSheet: View {
    @Binding var design: Design
    let tool: DocumentTool
    let reveal: (UUID, UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var replacement = ""
    @State private var selected: String?
    @State private var selectedFamily: String?
    private var oldFamily: String { selectedFamily ?? "" }
    @State private var newFamily = ""
    private let families = NSFontManager.shared.availableFontFamilies.sorted()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text(tool.rawValue).font(.title2.bold()); Spacer(); Button("Done") { dismiss() } }
            if tool == .find { findPanel } else { fontPanel }
        }.padding(20).frame(width: 590, height: 450)
    }
    private var findPanel: some View {
        let matches = design.textMatches(query)
        let current = matches.first { $0.id == selected }
        return VStack(alignment: .leading) {
            TextField("Find text", text: $query)
            TextField("Replace with", text: $replacement)
            List(matches, selection: $selected) { item in
                VStack(alignment: .leading) { Text(item.title).font(.caption).foregroundStyle(.secondary); Text(item.excerpt).lineLimit(1) }.tag(item.id)
            }
            HStack {
                Text("\(matches.count) matches").foregroundStyle(.secondary)
                Spacer()
                Button("Show on canvas") { if let current { dismiss(); reveal(current.page, current.layer) } }.disabled(current == nil)
                Button("Replace") { if let current { replace(current) } }.disabled(current == nil)
                Button("Replace all") { replace(nil) }.disabled(matches.isEmpty)
            }
        }
    }
    private func replace(_ match: DocumentTextMatch?) {
        var next = design
        next.editDocumentText { page, layer in
            if let match, match.page != page || match.layer != layer.id { return }
            layer.replaceText(query, with: replacement, only: match?.range)
        }
        design = next
    }
    private var fontPanel: some View {
        let usage = design.boards.flatMap { p in
            let graph = p.scene
            let slideNames = Dictionary(uniqueKeysWithValues: p.slides.map { ($0.id, $0.name) })
            return p.layers.filter { $0.kind == .text }.flatMap { l in
                let slide = graph.ancestors(of: l.id).compactMap { slideNames[$0] }.first
                let location = slide.map { p.name + " · " + $0 } ?? p.name
                return l.usedFontFamilies.map { ($0, location) }
            }
        }
        let grouped = Dictionary(grouping: usage, by: { $0.0 })
        return VStack(alignment: .leading) {
            List(grouped.keys.sorted(), id: \.self, selection: $selectedFamily) { family in
                VStack(alignment: .leading) { Text(family); Text(Set((grouped[family] ?? []).map { $0.1 }).sorted().joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }.tag(family)
            }
            Picker("Replace with", selection: $newFamily) { Text("Choose a family").tag(""); ForEach(families, id: \.self) { Text($0).tag($0) } }
            Button("Replace throughout document") {
                var next = design
                next.editDocumentText { _, layer in if layer.usedFontFamilies.contains(oldFamily) { layer.replaceFontFamily(oldFamily, with: newFamily) } }
                design = next
            }.disabled(grouped[oldFamily] == nil || newFamily.isEmpty || oldFamily == newFamily)
        }
    }
}

struct BatchRenameSheet: View {
    let layers: [Layer]
    let apply: ([UUID: String]) -> Void
    @State private var order: [UUID] = []
    @State private var selection: UUID?
    @State private var pattern = "{name} / {01}"
    @Environment(\.dismiss) private var dismiss
    private var names: [UUID: String] {
        let originals = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0.name) })
        return Dictionary(uniqueKeysWithValues: order.enumerated().map { i, id in
            let number = String(i+1)
            let name = pattern.replacingOccurrences(of: "{01}", with: String(format: "%02d", i+1))
                .replacingOccurrences(of: "{1}", with: number).replacingOccurrences(of: "{name}", with: originals[id] ?? "")
            return (id, name)
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename selected layers").font(.title2.bold())
            TextField("Name pattern", text: $pattern)
            Text("{name} keeps the original name. {01} and {1} insert a sequence number.").font(.caption)
            let preview = names
            List(order, id: \.self, selection: $selection) { id in
                HStack { Text(layers.first { $0.id == id }?.name ?? ""); Spacer(); Text(preview[id] ?? "").foregroundStyle(.secondary) }.tag(id)
            }
            HStack {
                Button("Earlier") { move(-1) }.disabled(selection == nil || selection == order.first)
                Button("Later") { move(1) }.disabled(selection == nil || selection == order.last)
                Spacer(); Button("Cancel") { dismiss() }
                Button("Rename") { apply(names); dismiss() }.disabled(pattern.trimmingCharacters(in: .whitespaces).isEmpty).keyboardShortcut(.defaultAction)
            }
        }.onAppear { order = layers.map(\.id) }.padding(20).frame(width: 520, height: 400)
    }
    private func move(_ step: Int) {
        guard let selection, let i = order.firstIndex(of: selection), order.indices.contains(i+step) else { return }
        order.swapAt(i,i+step)
    }
}
