import SwiftUI
import CoreText

enum TextResizing: String, CaseIterable {
    case autoWidth = "Auto width", autoHeight = "Auto height", fixed = "Fixed size"
}

struct TypeSettings: Codable, Equatable {
    var tracking = 0.0
    var lineHeight = 0.0
    var lineHeightPercent: Double?
    var alignment: TextAlignmentChoice = .left
    var weight: Double?
    var verticalAlignment: VerticalTextAlignment?
    var resolvedVerticalAlignment: VerticalTextAlignment { verticalAlignment ?? .center }
}

enum VerticalTextAlignment: String, Codable, CaseIterable {
    case top, center, bottom

    var symbol: String {
        switch self {
        case .top: "align.vertical.top"
        case .center: "align.vertical.center"
        case .bottom: "align.vertical.bottom"
        }
    }

    func offset(for space: CGFloat) -> CGFloat {
        switch self {
        case .top: 0
        case .center: space / 2
        case .bottom: space
        }
    }
}

enum TextAlignmentChoice: String, Codable, CaseIterable {
    case left, center, right, justified
    var paragraph: NSTextAlignment {
        switch self {
        case .left: .left
        case .center: .center
        case .right: .right
        case .justified: .justified
        }
    }
}

extension Layer {
    var typography: TypeSettings { typeSettings ?? TypeSettings() }

    var resolvedLineHeight: Double {
        if let percent = typography.lineHeightPercent { return min(8192, fontSize * percent / 100) }
        return typography.lineHeight
    }

    var lineHeightForDragging: Double {
        if let percent = typography.lineHeightPercent { return percent }
        let height = typography.lineHeight > 0 ? typography.lineHeight : NSLayoutManager().defaultLineHeight(for: font)
        return height / fontSize * 100
    }

    var lineHeightLabel: String {
        let format = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.fractionLength(0...2))
        if let percent = typography.lineHeightPercent { return percent.formatted(format) + "%" }
        return typography.lineHeight == 0 ? "Auto" : typography.lineHeight.formatted(format)
    }

    mutating func setLineHeight(from input: String) {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var settings = typography
        if raw.isEmpty || raw.lowercased() == "auto" {
            settings.lineHeight = 0
            settings.lineHeightPercent = nil
        } else {
            let percent = raw.hasSuffix("%")
            let number = (percent ? String(raw.dropLast()) : raw).trimmingCharacters(in: .whitespaces)
            guard let value = Double(number.replacingOccurrences(of: ",", with: ".")), value.isFinite else { return }
            if percent {
                let bounded = min(819200 / fontSize, max(0.1, value))
                settings.lineHeightPercent = bounded
                settings.lineHeight = fontSize * bounded / 100
            } else {
                settings.lineHeightPercent = nil
                settings.lineHeight = min(8192, max(0, value))
            }
        }
        typeSettings = settings
    }

    func textAttributes(scale: CGFloat = 1) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.alignment = typography.alignment.paragraph
        style.minimumLineHeight = resolvedLineHeight * scale
        style.maximumLineHeight = resolvedLineHeight * scale
        let scaledFont = scale == 1 ? font : NSFont(descriptor: font.fontDescriptor, size: fontSize * scale) ?? font
        return [.font: scaledFont, .foregroundColor: NSColor(hex: fill), .kern: typography.tracking * scale,
                .paragraphStyle: style]
    }
}

struct TypefaceInspector: View {
    let layer: Layer
    var charactersOnly = false
    let apply: ((inout Layer) -> Void) -> Void
    @State private var browsing = false

    private func set<T>(_ key: WritableKeyPath<TypeSettings, T>, _ value: T) {
        apply { layer in
            var settings = layer.typography
            settings[keyPath: key] = value
            layer.typeSettings = settings
        }
    }

    private var faces: [(name: String, style: String)] {
        guard let family = layer.font.familyName, layer.fontName != nil else { return [] }
        return (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).compactMap { member in
            guard member.count >= 2, let name = member[0] as? String, let style = member[1] as? String else { return nil }
            return (name, style)
        }
    }

    private var weightRange: ClosedRange<Double>? {
        guard layer.fontName != nil, let axes = CTFontCopyVariationAxes(layer.font as CTFont) as? [[CFString:Any]] else { return nil }
        for axis in axes where axis[kCTFontVariationAxisIdentifierKey] as? Int == 0x77676874 {
            if let min = axis[kCTFontVariationAxisMinimumValueKey] as? Double,
               let max = axis[kCTFontVariationAxisMaximumValueKey] as? Double, min < max { return min...max }
        }
        return nil
    }

    private var currentWeight: Double {
        if let explicit = layer.typography.weight { return explicit }
        let key = NSNumber(value: 0x77676874)
        if let variations = CTFontCopyVariation(layer.font as CTFont) as? [NSNumber: Double],
           let value = variations[key] { return value }
        let axes = CTFontCopyVariationAxes(layer.font as CTFont) as? [[CFString: Any]]
        let weight = axes?.first { $0[kCTFontVariationAxisIdentifierKey] as? NSNumber == key }
        return weight?[kCTFontVariationAxisDefaultValueKey] as? Double ?? 400
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Typography").font(.headline)
            Button { browsing = true } label: {
                HStack { Text(layer.fontName == nil ? "System" : layer.font.familyName ?? layer.fontName ?? "System")
                    Spacer(); Image(systemName: "chevron.up.chevron.down").font(.caption) }
            }.popover(isPresented: $browsing) {
                FontBrowser(current: layer) { selection in
                    apply { layer in
                        layer.fontName = selection
                        layer.bold = false
                        layer.typeSettings?.weight = nil
                    }
                    browsing = false
                }
            }.accessibilityLabel("Browse typefaces")
            let styles = faces
            if !styles.isEmpty {
                fieldCaption("Style")
                Picker("Style", selection: Binding(get: { layer.font.fontName }, set: { newName in
                    apply { $0.fontName = newName; $0.bold = false; $0.typeSettings?.weight = nil }
                })) {
                    if !styles.contains(where: { $0.name == layer.font.fontName }) {
                        Text(layer.font.displayName ?? "Regular").tag(layer.font.fontName)
                    }
                    ForEach(styles, id: \.name) { face in Text(face.style).tag(face.name) }
                }.labelsHidden()
            } else {
                Toggle("Bold", isOn: Binding(get: { layer.bold }, set: { value in apply { $0.bold = value } }))
            }
            if let range = weightRange {
                metric("Weight", value: currentWeight, range: range) {
                    set(\.weight, $0)
                }
            }
            metric("Size", value: layer.fontSize, range: 1...2048) { value in apply { $0.fontSize = value } }
            metric("Letter spacing", value: layer.typography.tracking, range: -100...1000) { set(\.tracking, $0) }
            if !charactersOnly {
                StringField(label: "Line height", value: layer.lineHeightLabel, scrubValue: layer.lineHeightForDragging,
                            scrubRange: 0.1...max(0.1, 819200 / layer.fontSize), scrubStep: 0.1, scrubSuffix: "%") { raw in
                    apply { $0.setLineHeight(from: raw) }
                }
                .modifier(VariableAccessory(number: .lineHeight))
                HStack(spacing: 8) {
                    Picker("Alignment", selection: Binding(get: { layer.typography.alignment }, set: { set(\.alignment, $0) })) {
                        ForEach(TextAlignmentChoice.allCases, id: \.self) { item in
                            Image(systemName: item == .justified ? "text.justify" : "text.align" + item.rawValue)
                                .accessibilityLabel(item.rawValue.capitalized).tag(item)
                        }
                    }.pickerStyle(.segmented).labelsHidden()
                    Picker("Vertical alignment", selection: Binding(get: { layer.typography.resolvedVerticalAlignment },
                                                                    set: { set(\.verticalAlignment, $0) })) {
                        ForEach(VerticalTextAlignment.allCases, id: \.self) { item in
                            Image(systemName: item.symbol).accessibilityLabel(item.rawValue.capitalized)
                                .help("Align text " + item.rawValue).tag(item)
                        }
                    }.pickerStyle(.segmented).labelsHidden()
                }
                Picker("Resizing", selection: Binding(get: { layer.textResizing }, set: { mode in
                    apply { $0.textResizing = mode; $0.fitEditedText() }
                })) {
                    ForEach(TextResizing.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
        }
    }

    private func metric(_ title: String, value: Double, range: ClosedRange<Double>, change: @escaping (Double) -> Void) -> some View {
        StringField(label: title, value: value.formatted(.number.grouping(.never).precision(.fractionLength(0...2))),scrubValue:value, scrubRange:range) { input in
            if let number = try? Double(input, format: .number), number.isFinite {
                change(min(range.upperBound, max(range.lowerBound, number)))
            }
        }.modifier(VariableAccessory(number: title == "Size" ? .fontSize : title == "Letter spacing" ? .tracking : nil))
    }
}

private struct FontBrowser: View {
    let current: Layer
    let choose: (String?) -> Void
    @State private var google = false
    @State private var query = ""
    @State private var selected: GoogleFamily?
    @State private var file = ""
    @State private var preview: NSFont?
    @State private var problem: String?
    @State private var retry = 0
    private let localFamilies = NSFontManager.shared.availableFontFamilies.sorted()
    private var requestID: String { "\(google)-\(selected?.id ?? "")-\(file)-\(retry)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Source", selection: $google) {
                Text("Local fonts").tag(false)
                Text("Google Fonts").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            TextField("Search font families", text: $query)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if google {
                        ForEach(GoogleFamily.catalog.filter { matches($0.name) }) { family in
                            Button { selected = family; file = family.defaultFile; preview = nil; problem = nil } label: {
                                HStack { FontSpecimen(family: family); Spacer()
                                    if selected?.id == family.id { Image(systemName: "checkmark") } }
                                .padding(4).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    } else {
                        if matches("System") { Button("System") { choose(nil) }.buttonStyle(.plain).padding(4) }
                        ForEach(localFamilies.filter(matches), id: \.self) { family in
                            Button { choose(family) } label: {
                                Text(family).font(.custom(family, size: 16)).frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(4).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.frame(height: 205)
            if google, let selected {
                Divider()
                Text(selected.name).font(.headline)
                fieldCaption("Style")
                Picker("Style", selection: $file) {
                    ForEach(selected.files, id: \.self) { name in Text(selected.style(for: name)).tag(name) }
                }
                if let problem {
                    Text(problem).font(.caption).foregroundStyle(.secondary)
                    Button("Retry") { retry += 1 }
                } else if let preview {
                    Text(current.text.isEmpty ? selected.name : current.text).font(Font(preview)).lineLimit(2)
                    Button("Apply font") { choose(preview.fontName) }.buttonStyle(.borderedProminent)
                } else { ProgressView("Loading preview…").controlSize(.small) }
            }
        }.padding(14).frame(width: 310)
        .task(id: requestID) {
            preview = nil
            problem = nil
            guard google, let selected, selected.files.contains(file) else { return }
            do {
                let font = try await FontLibrary.face(selected, file: file)
                try Task.checkCancellation()
                preview = font
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func matches(_ family: String) -> Bool { query.isEmpty || family.localizedCaseInsensitiveContains(query) }
}
