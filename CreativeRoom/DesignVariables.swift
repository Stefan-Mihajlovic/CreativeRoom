import SwiftUI

struct DesignVariable: Identifiable, Equatable, Codable {
    enum Value: Equatable, Codable { case color(String), fill(LayerPaint), number(Double), string(String), boolean(Bool), timing(Double), easing(PrototypeEasing) }
    var id = UUID()
    var name: String
    var value: Value
    var collectionID: UUID?
    var modeValues: [UUID:Value]?
    var aliasID: UUID?

    var display: String {
        switch value {
        case .color(let hex): "#" + hex
        case .fill(let paint): paint.kind == .solid ? "#" + (paint.stops.first?.hex ?? "") : paint.kind.rawValue
        case .string(let text): text
        case .number(let n): n.formatted(.number.grouping(.never))
        case .boolean(let value): value ? "True" : "False"
        case .timing(let ms): "\(ms) ms"
        case .easing(let easing): easing.rawValue
        }
    }
    var stringValue: String? { if case .string(let text) = value { text } else { nil } }
    var fill: LayerPaint? {
        switch value {
        case .color(let hex): LayerPaint(hex)
        case .fill(let paint): paint
        case .number, .string, .boolean, .timing, .easing: nil
        }
    }

    func applyFill(to paint: inout LayerPaint) {
        switch value {
        case .color(let hex):
            // Older documents bound only the solid colour, leaving row opacity local.
            if paint.kind != .solid {
                let original = paint
                paint = LayerPaint(hex)
                paint.hidden = original.hidden
                paint.opacity = original.opacity
                paint.numberVariables = original.numberVariables
            }
            if !paint.stops.isEmpty { paint.stops[0].hex = hex }
        case .fill(var fill):
            fill.hidden = paint.hidden
            fill.numberVariables = paint.numberVariables
            if paint.numberVariables?["Opacity"] != nil { fill.opacity = paint.opacity }
            paint = fill
        case .number, .string, .boolean, .timing, .easing: return
        }
        paint.colorVariable = id
    }
}

enum NumberProperty: String, CaseIterable {
    case x, y, width, height, radius, opacity, fontSize, tracking, lineHeight
    case topLeftRadius, topRightRadius, bottomRightRadius, bottomLeftRadius
    static let cornerFields: [NumberProperty] = [.topLeftRadius, .topRightRadius, .bottomRightRadius, .bottomLeftRadius]
    case gap, crossGap, padding, top, right, bottom, left, sides
    case minWidth, minHeight, maxWidth, maxHeight
    case columns, rows, gridColumn, gridRow, columnSpan, rowSpan

    var range: ClosedRange<Double> {
        switch self {
        case .x, .y: -100000...100000
        case .width, .height, .minWidth, .minHeight, .maxWidth, .maxHeight: 1...32768
        case .opacity: 0...100
        case .fontSize: 1...2048
        case .tracking: -100...1000
        case .sides: 3...32
        case .columns, .gridColumn, .columnSpan: 1...64
        case .rows, .gridRow, .rowSpan: 1...128
        default: 0...8192
        }
    }

    func read(_ layer: Layer) -> Double? {
        switch self {
        case .x: layer.x
        case .y: layer.y
        case .width: layer.width
        case .height: layer.height
        case .opacity: layer.opacity * 100
        case .radius: layer.resolvedCorners.uniform
        case .topLeftRadius: layer.resolvedCorners.topLeft
        case .topRightRadius: layer.resolvedCorners.topRight
        case .bottomRightRadius: layer.resolvedCorners.bottomRight
        case .bottomLeftRadius: layer.resolvedCorners.bottomLeft
        case .fontSize: layer.fontSize
        case .tracking: layer.typography.tracking
        case .lineHeight: layer.resolvedLineHeight
        case .sides: layer.sides.map(Double.init)
        case .columns: layer.stack?.columns.map(Double.init)
        case .rows: layer.stack?.rows.map(Double.init)
        case .gridColumn: layer.gridColumn.map(Double.init)
        case .gridRow: layer.gridRow.map(Double.init)
        case .columnSpan: layer.columnSpan.map(Double.init)
        case .rowSpan: layer.rowSpan.map(Double.init)
        case .gap: layer.stack?.gap
        case .crossGap: layer.stack?.crossGap ?? layer.stack?.gap
        case .padding: layer.stack?.padding
        case .left: layer.stack?.left ?? layer.stack?.padding
        case .right: layer.stack?.right ?? layer.stack?.padding
        case .top: layer.stack?.top ?? layer.stack?.padding
        case .bottom: layer.stack?.bottom ?? layer.stack?.padding
        case .minWidth: layer.minWidth
        case .minHeight: layer.minHeight
        case .maxWidth: layer.maxWidth
        case .maxHeight: layer.maxHeight
        }
    }

    func write(_ n: Double, to layer: inout Layer) {
        guard range.contains(n) else { return }
        switch self {
        case .x: layer.x = n
        case .y: layer.y = n
        case .width:
            layer.width = n; layer.widthMode = .fixed
            layer.resizeTextBox(widthChanged: true, heightChanged: false)
        case .height:
            layer.height = n; layer.heightMode = .fixed
            layer.resizeTextBox(widthChanged: false, heightChanged: true)
        case .opacity: layer.opacity = n / 100
        case .radius: layer.setAllCorners(n)
        case .topLeftRadius: layer.setCorner(\.topLeft, n)
        case .topRightRadius: layer.setCorner(\.topRight, n)
        case .bottomRightRadius: layer.setCorner(\.bottomRight, n)
        case .bottomLeftRadius: layer.setCorner(\.bottomLeft, n)
        case .sides: layer.sides = Int(n.rounded())
        case .fontSize: layer.fontSize = n; layer.textRuns = nil; layer.fitEditedText()
        case .tracking, .lineHeight:
            var type = layer.typography
            if self == .tracking {
                type.tracking = n
            } else {
                type.lineHeight = n
                type.lineHeightPercent = nil
            }
            layer.typeSettings = type; layer.fitEditedText()
        case .columns: layer.stack?.columns = Int(n.rounded())
        case .rows: layer.stack?.rows = Int(n.rounded())
        case .gridColumn: layer.gridColumn = Int(n.rounded())
        case .gridRow: layer.gridRow = Int(n.rounded())
        case .columnSpan: layer.columnSpan = Int(n.rounded())
        case .rowSpan: layer.rowSpan = Int(n.rounded())
        case .gap: layer.stack?.gap = n
        case .crossGap: layer.stack?.crossGap = n
        case .padding:
            layer.stack?.padding = n
            if layer.numberVariables?["top"] == nil { layer.stack?.top = nil }
            if layer.numberVariables?["bottom"] == nil { layer.stack?.bottom = nil }
            if layer.numberVariables?["left"] == nil { layer.stack?.left = nil }
            if layer.numberVariables?["right"] == nil { layer.stack?.right = nil }
        case .top: layer.stack?.top = n
        case .right: layer.stack?.right = n
        case .bottom: layer.stack?.bottom = n
        case .left: layer.stack?.left = n
        case .minWidth: layer.minWidth = n
        case .minHeight: layer.minHeight = n
        case .maxWidth: layer.maxWidth = n
        case .maxHeight: layer.maxHeight = n
        }
    }
}

extension Design {
    mutating func applyVariable(_ variable: DesignVariable, remove: Bool = false, force: Bool = false) throws {
        var list = variables ?? []
        let found = list.firstIndex { $0.id == variable.id }
        if remove { list.removeAll { $0.id == variable.id } }
        else if let found { list[found] = variable }
        else { list.append(variable) }
        var next = self
        next.variables = list.isEmpty ? nil : list
        if force || (found != nil && (remove || variables?[found!].value != variable.value)) {
            for page in next.boards.indices {
                let before = next.boards[page]
                for index in before.layers.indices {
                    var layer = before.layers[index]
                    if layer.visibilityVariable == variable.id {
                        if remove { layer.visibilityVariable = nil }
                        else if case .boolean(let value) = variable.value { layer.visible = value }
                    }
                    if var rules = layer.prototypeInteractions {
                        for i in rules.indices {
                            if rules[i].durationVariable == variable.id {
                                if remove { rules[i].durationVariable = nil }
                                else if case .timing(let value) = variable.value { rules[i].motion.duration = max(1,min(10000,Int(value))) }
                            }
                            if rules[i].easingVariable == variable.id {
                                if remove { rules[i].easingVariable = nil }
                                else if case .easing(let value) = variable.value { rules[i].motion.easing = value }
                            }
                        }
                        layer.prototypeInteractions = rules
                    }
                    if layer.textVariable == variable.id {
                        if remove { layer.textVariable = nil }
                        else if case .string(let value) = variable.value {
                            layer.text = value; layer.textRuns = nil
                            layer.fitEditedText()
                        }
                    }
                    for (key, id) in layer.numberVariables ?? [:] where id == variable.id {
                        if remove { layer.numberVariables?.removeValue(forKey: key) }
                        else if case .number(let n) = variable.value, let field = NumberProperty(rawValue: key) {
                            guard field.range.contains(n) else { throw AssistantError("Value is outside the range for " + field.rawValue + " on " + layer.name + ".") }
                            field.write(n, to: &layer)
                        }
                    }
                    func update(_ paint: inout LayerPaint) throws {
                        try paint.updateBindings(for: variable, removing: remove)
                        guard paint.colorVariable == variable.id else { return }
                        if remove { paint.colorVariable = nil }
                        else { variable.applyFill(to: &paint) }
                    }
                    if var paint = layer.paint {
                        try update(&paint)
                        if paint != layer.paint { layer.paint = paint; layer.fill = paint.stops[0].hex }
                    }
                    if var fills = layer.extraFills {
                        for i in fills.indices { try update(&fills[i]) }
                        if fills != layer.extraFills { layer.extraFills = fills }
                    }
                    if var strokes = layer.strokes {
                        for i in strokes.indices {
                            try strokes[i].updateBindings(for: variable, removing: remove)
                            try update(&strokes[i].paint)
                        }
                        if strokes != layer.strokes { layer.setStrokes(strokes) }
                    }
                    if var effects = layer.effects {
                        for i in effects.indices {
                            try effects[i].updateBindings(for: variable, removing: remove)
                            guard effects[i].kind.radiusRange.contains(effects[i].radius) else { throw AssistantError("Radius is too large for " + effects[i].kind.rawValue + ".") }
                        }
                        if effects != layer.effects { layer.effects = effects }
                    }
                    if layer != before.layers[index] { next.boards[page].layers[index] = layer }
                }
                if next.boards[page] != before {
                    next.boards[page].applyConstraints(from: before)
                    next.boards[page].noteOverrides(from: before)
                    next.boards[page].reflow()
                }
            }
            next.syncInstances()
        }
        self = next
    }
}

struct VariableContext {
    let variables: [DesignVariable]
    let manage: () -> Void
    let layer: Layer
    let bind: (NumberProperty, DesignVariable?) -> Void
}

extension EnvironmentValues {
    @Entry var designVariables: VariableContext? = nil
}

@Observable private final class VariableHover {
    var active = false
}

private struct VariableButton: View {
    let context: VariableContext
    let current: UUID?
    let hover: VariableHover
    let matches: (DesignVariable) -> Bool
    let select: (DesignVariable?) -> Void
    @State private var open = false

    var body: some View {
        let visible = hover.active || open || current != nil
        Button { open.toggle() } label: {
            Image(systemName: "hexagon").font(.caption.weight(.semibold))
                .foregroundStyle(current == nil ? Color.secondary : .purple).frame(width: 20, height: 22)
        }
        .buttonStyle(.plain)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityLabel("Bind variable")
        .help(context.variables.first(where: { $0.id == current })?.name ?? "Bind variable")
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Variables").font(.headline)
                if context.variables.filter(matches).isEmpty {
                    Text("No compatible variables yet").font(.callout).foregroundStyle(.secondary)
                } else { ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(context.variables.filter(matches)) { variable in
                            Button {
                                select(variable); open = false
                            } label: {
                                HStack {
                                    Text(variable.name); Spacer(); Text(variable.display).foregroundStyle(.secondary)
                                    if current == variable.id { Image(systemName: "checkmark") }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(height: min(170, CGFloat(context.variables.filter(matches).count) * 24)) }
                if current != nil { Button("Detach variable") { select(nil); open = false } }
                Button("Manage variables…") { open = false; context.manage() }
            }.padding(12).frame(width: 230)
        }
    }
}

struct VariableAccessory: ViewModifier {
    @Environment(\.designVariables) var context
    let number: NumberProperty?
    var paint: LayerPaint?
    var change: ((LayerPaint) -> Void)?
    @State private var hover = VariableHover()
    func body(content: Content) -> some View {
        if let context, let number {
            content.environment(\.inlineNumber, NumberVariableSlot(current: context.layer.numberVariables?[number.rawValue],
                                range: number.range, select: { context.bind(number, $0) }))
        } else if let context, let paint {
            HStack(spacing: 0) {
                content
                VariableButton(context: context, current: paint.colorVariable, hover: hover, matches: {
                    $0.fill != nil
                }) { selected in
                    var next = paint
                    next.colorVariable = selected?.id
                    selected?.applyFill(to: &next)
                    change?(next)
                }
            }.onHover { if !$0 || !InspectorScrollGate.scrolling { hover.active = $0 } }
        } else { content }
    }
}

private struct NumberVariableSlot {
    let current: UUID?
    let range: ClosedRange<Double>
    let select: (DesignVariable?) -> Void
}

private extension EnvironmentValues {
    @Entry var inlineNumber: NumberVariableSlot? = nil
}

struct InlineNumberVariable: ViewModifier {
    @Environment(\.inlineNumber) private var slot
    @Environment(\.designVariables) private var context
    @State private var hover = VariableHover()
    func body(content: Content) -> some View {
        if let slot, let context {
            HStack(spacing: 0) {
                content
                VariableButton(context: context, current: slot.current, hover: hover, matches: {
                    if case .number(let n) = $0.value { return slot.range.contains(n) }
                    return false
                }, select: slot.select)
            }.contentShape(Rectangle()).onHover { if !$0 || !InspectorScrollGate.scrolling { hover.active = $0 } }
        } else { content }
    }
}

struct TextVariableField: View {
    @Environment(\.designVariables) private var context
    @State private var hover = VariableHover()
    let layer: Layer
    let apply: (String, UUID?) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            fieldCaption("Text content")
            HStack {
                TextField("Text content", text: Binding(get: { layer.text }, set: { apply($0, nil) }), axis: .vertical)
                    .lineLimit(1...5).textFieldStyle(.plain)
                if let context {
                    VariableButton(context: context, current: layer.textVariable, hover: hover,
                                   matches: { $0.stringValue != nil }) { variable in
                        apply(variable?.stringValue ?? layer.text, variable?.id)
                    }
                }
            }.padding(6).background(.quaternary, in: RoundedRectangle(cornerRadius: 5)).onHover { if !$0 || !InspectorScrollGate.scrolling { hover.active = $0 } }
        }
    }
}

struct VariableLibrary: View {
    @Binding var design: Design
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var name = ""
    @State private var raw = ""
    private enum Kind: String, CaseIterable {
        case fill = "Fill", number = "Number", string = "String", boolean = "Boolean", timing = "Timing", easing = "Easing"
        var icon: String {
            switch self { case .fill: "paintpalette"; case .number: "number"; case .string: "textformat"; case .boolean: "switch.2"; case .timing: "timer"; case .easing: "waveform.path" }
        }
    }
    @State private var kind: Kind = .fill
    @State private var collection: UUID?
    @State private var alias: UUID?
    @State private var flag = false
    @State private var easing = PrototypeEasing.easeOut
    @State private var draftFill = LayerPaint("7954EB")
    @State private var error = ""

    private func edit(_ value: DesignVariable?) {
        selected = value?.id
        alias = value?.aliasID
        name = value?.name ?? ""
        raw = value?.display ?? ""
        if let value {
            switch value.value { case .fill, .color: kind = .fill; case .number: kind = .number; case .string: kind = .string; case .boolean(let b): kind = .boolean; flag = b; case .timing(let ms): kind = .timing; raw = String(ms); case .easing(let e): kind = .easing; easing = e }
        }
        draftFill = value?.fill ?? LayerPaint("7954EB")
        error = ""
    }
    private func save() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { error = "Enter a variable name."; return }
        let value: DesignVariable.Value
        if kind == .boolean { value = .boolean(flag) }
        else if kind == .easing { value = .easing(easing) }
        else if kind == .timing, let ms = Double(raw), ms.isFinite, (1...10000).contains(ms) { value = .timing(ms) }
        else if kind == .string { value = .string(raw) }
        else if kind == .fill, draftFill.isValid { value = .fill(draftFill) }
        else if kind == .number, let n = try? Double(raw, format: .number), n.isFinite { value = .number(n) }
        else { error = kind == .fill ? "Choose a valid fill." : "Enter a finite number."; return }
        var variable = design.variables?.first(where:{ $0.id == selected }) ?? DesignVariable(name:name,value:value)
        variable.name = name; variable.collectionID = collection; variable.aliasID = alias
        if let collection = collection.flatMap({ id in design.variableCollections?.first { $0.id == id } }),
           let mode = design.variableModes?[collection.id], mode != collection.modes.first?.id {
            var values = variable.modeValues ?? [:]; values[mode] = value; variable.modeValues = values
        } else { variable.value = value }
        do { try design.updateVariable(variable); edit(try design.resolvedVariable(variable.id)) }
        catch { self.error = error.localizedDescription }
    }
    @ViewBuilder private func sample(_ variable: DesignVariable) -> some View {
        if let paint = variable.fill {
            PaintChip(paint: paint)
        } else {
            Image(systemName: variable.stringValue == nil ? "number" : "textformat").foregroundStyle(.purple)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.purple.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "hexagon").foregroundStyle(.purple).font(.title2)
                Text("Design variables").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(18)
            Divider()
            CollectionControls(design:$design,collection:$collection).padding(12)
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Local variables").font(.headline)
                        Spacer()
                        Button { edit(nil) } label: { Image(systemName: "plus") }.buttonStyle(.plain).help("New variable")
                    }
                    if (design.variables ?? []).isEmpty {
                        Label("No variables yet", systemImage: "square.stack.3d.up")
                            .font(.callout).foregroundStyle(.secondary).padding(.top, 10)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 3) {
                                ForEach((design.variables ?? []).filter { $0.collectionID == collection }) { item in
                                    Button { edit((try? design.resolvedVariable(item.id)) ?? item) } label: {
                                        HStack(spacing: 8) {
                                            sample(item).frame(width: 25, height: 25)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.name).font(.callout.weight(.medium)).lineLimit(1)
                                                Text(item.display).font(.caption.monospaced()).lineLimit(1).foregroundStyle(.secondary)
                                            }
                                            Spacer(minLength: 0)
                                        }.padding(5).contentShape(Rectangle())
                                            .background(item.id == selected ? Color.purple.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }.padding(14).frame(width: 205, alignment: .leading)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    Text(selected == nil ? "New variable" : "Edit variable").font(.headline)
                    LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible()),GridItem(.flexible())],spacing:3) {
                        ForEach(Kind.allCases, id: \.self) { choice in
                            Button {
                                kind = choice; raw = ""; error = ""
                            } label: {
                                Label(choice.rawValue, systemImage: choice.icon)
                                    .labelStyle(.titleAndIcon).font(.callout)
                                    .frame(maxWidth: .infinity).padding(.vertical, 5)
                                    .background(kind == choice ? Color.purple.opacity(0.28) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            }.buttonStyle(.plain).accessibilityAddTraits(kind == choice ? .isSelected : [])
                        }
                    }.disabled(selected != nil).padding(2).background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 4) {
                        fieldCaption("Name")
                        TextField(kind == .fill ? "Brand purple" : kind == .number ? "Card spacing" : "Product name", text: $name)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        if kind == .boolean { Toggle("Value",isOn:$flag) }
                        else if kind == .easing { Picker("Curve",selection:$easing) { ForEach(PrototypeEasing.allCases,id:\.self) { Text($0.rawValue) } } }
                        else if kind == .fill {
                            PaintInspector(label: "Fill", paint: draftFill) { draftFill = $0 }
                        } else {
                            fieldCaption("Value")
                            TextField(kind == .number ? "24" : "Text value", text: $raw).onSubmit(save)
                        }
                    }
                    Picker("Alias",selection:$alias) {
                        Text("None").tag(nil as UUID?)
                        ForEach((design.variables ?? []).filter { $0.id != selected && $0.value.typeKey == kind.rawValue.lowercased() }) { Text($0.name).tag(Optional($0.id)) }
                    }
                    if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                    HStack {
                        if let item = design.variables?.first(where: { $0.id == selected }) {
                            Button {
                                do { try design.updateVariable(item, remove: true); edit(nil) }
                                catch { self.error = error.localizedDescription }
                            } label: { Image(systemName: "trash") }.help("Delete variable")
                        }
                        Spacer()
                        Button(selected == nil ? "Create variable" : "Save changes", action: save)
                            .buttonStyle(.borderedProminent).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (kind == .number && raw.isEmpty))
                    }
                }.textFieldStyle(.roundedBorder).padding(18).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 360, maxHeight: 400)
        }.tint(.purple).frame(width: 760)
            .onChange(of:collection) { _,_ in edit(nil) }
            .onChange(of:design.variableModes) { _,_ in
                if let selected, let variable = try? design.resolvedVariable(selected) { edit(variable) }
            }
    }
}

/// Numeric fields on a nested object keep their bindings when the user reorders the stack.
protocol VariableNumberOwner {
    var numberVariables: [String: UUID]? { get set }
    static var metrics: [String: VariableMetric<Self>] { get }
}

struct VariableMetric<Owner> {
    let path: WritableKeyPath<Owner, Double>
    let range: ClosedRange<Double>
    var scale = 1.0
    init(_ path: WritableKeyPath<Owner, Double>, _ range: ClosedRange<Double>, scale: Double = 1) {
        self.path = path; self.range = range; self.scale = scale
    }
}

extension VariableNumberOwner {
    mutating func setNumberVariable(_ key: String, _ variable: DesignVariable?) {
        var bindings = numberVariables ?? [:]
        bindings[key] = variable?.id
        numberVariables = bindings.isEmpty ? nil : bindings
        if case .number(let n) = variable?.value, let metric = Self.metrics[key] {
            self[keyPath: metric.path] = n / metric.scale
        }
    }

    mutating func updateBindings(for variable: DesignVariable, removing: Bool) throws {
        for (key, id) in numberVariables ?? [:] where id == variable.id {
            if !removing, let metric = Self.metrics[key], case .number(let n) = variable.value, !metric.range.contains(n) {
                throw AssistantError("The value is outside the range for " + key + ".")
            }
            setNumberVariable(key, removing ? nil : variable)
        }
    }

    mutating func detachChangedNumbers(from old: Self) {
        for (key, id) in numberVariables ?? [:] where old.numberVariables?[key] == id {
            if let metric = Self.metrics[key], self[keyPath: metric.path] != old[keyPath: metric.path] {
                setNumberVariable(key, nil)
            }
        }
    }
}

extension LayerStroke: VariableNumberOwner {
    var limitValue: Double { get { miterLimit ?? 4 } set { miterLimit = newValue } }
    var topValue: Double { get { sides?.top ?? width } set { sides?.top = newValue } }
    var rightValue: Double { get { sides?.right ?? width } set { sides?.right = newValue } }
    var bottomValue: Double { get { sides?.bottom ?? width } set { sides?.bottom = newValue } }
    var leftValue: Double { get { sides?.left ?? width } set { sides?.left = newValue } }
    static let metrics: [String: VariableMetric<Self>] = [
        "Weight": .init(\.width, 0...1024), "Dash": .init(\.dash, 1...8192), "Gap": .init(\.gap, 1...8192),
        "Miter limit": .init(\.limitValue, 1...20), "Top": .init(\.topValue, 0...1024),
        "Right": .init(\.rightValue, 0...1024), "Bottom": .init(\.bottomValue, 0...1024), "Left": .init(\.leftValue, 0...1024)
    ]
}

extension LayerEffect: VariableNumberOwner {
    static let metrics: [String: VariableMetric<Self>] = [
        "Radius": .init(\.radius, 0...2000), "X": .init(\.x, -100...100), "Y": .init(\.y, -100...100),
        "Spread": .init(\.spread, -50...50), "Density": .init(\.densityValue, 0...100, scale: 100),
        "Opacity": .init(\.opacity, 0...100, scale: 100), "Opacity 2": .init(\.secondAlpha, 0...100, scale: 100),
        "Size X": .init(\.scale, 0.2...20), "Size Y": .init(\.verticalSize, 0.2...20),
        "Light angle °": .init(\.variableOptics.angle, -180...180), "Intensity %": .init(\.variableOptics.intensity, GlassOptics.strengthRange),
        "Refraction": .init(\.variableOptics.refraction, GlassOptics.strengthRange), "Depth px": .init(\.variableOptics.depth, GlassOptics.distanceRange),
        "Dispersion": .init(\.variableOptics.dispersion, GlassOptics.strengthRange), "Frost px": .init(\.variableOptics.frost, GlassOptics.distanceRange),
        "Splay": .init(\.variableOptics.splay, GlassOptics.strengthRange)
    ]
    var variableOptics: GlassOptics { get { resolvedGlass } set { optics = newValue } }
}

extension LayerPaint: VariableNumberOwner {
    var variableOpacity: Double { get { opacity ?? 1 } set { opacity = newValue } }
    static let metrics: [String: VariableMetric<Self>] = ["Opacity": .init(\.variableOpacity, 0...100, scale: 100)]
}

struct NestedNumberAccessory<Owner: VariableNumberOwner>: ViewModifier {
    @Environment(\.designVariables) private var context
    let owner: Owner
    let key: String
    let range: ClosedRange<Double>
    let apply: (Owner) -> Void
    func body(content: Content) -> some View {
        if context != nil, Owner.metrics[key] != nil {
            content.environment(\.inlineNumber, NumberVariableSlot(current: owner.numberVariables?[key], range: range) { variable in
                var copy = owner
                copy.setNumberVariable(key, variable)
                apply(copy)
            })
        } else { content }
    }
}
