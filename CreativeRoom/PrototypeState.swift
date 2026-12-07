import SwiftUI

extension DesignVariable.Value {
    func replacing(with text: String) throws -> Self {
        switch self {
        case .string: return .string(text)
        case .boolean:
            guard ["true","false"].contains(text.lowercased()) else { throw AssistantError("Use true or false.") }
            return .boolean(text.lowercased() == "true")
        case .number,.timing:
            guard let n = Double(text), n.isFinite else { throw AssistantError("Enter a finite number.") }
            if case .timing = self { guard (1...10000).contains(n) else { throw AssistantError("Timing must be 1–10000 ms.") }; return .timing(n) }
            return .number(n)
        case .color,.fill:
            let hex = text.trimmingCharacters(in:CharacterSet(charactersIn:"# "))
            guard hex.count == 6, UInt32(hex,radix:16) != nil else { throw AssistantError("Enter a six-digit hex color.") }
            if case .color = self { return .color(hex) }; return .fill(LayerPaint(hex))
        case .easing:
            guard let value = PrototypeEasing(rawValue:text) else { throw AssistantError("Unknown easing curve.") }
            return .easing(value)
        }
    }
}
struct PrototypeStateFields: View {
    @Binding var rule: PrototypeInteraction
    let design: Design
    private func text(_ key: WritableKeyPath<PrototypeInteraction,String?>) -> Binding<String> { Binding(get:{ rule[keyPath:key] ?? "" },set:{ rule[keyPath:key] = $0 }) }
    var body: some View {
        if [.setVariable,.conditional].contains(rule.action) {
            Picker("Variable",selection:$rule.variableID) {
                Text("Choose variable…").tag(nil as UUID?)
                ForEach(design.variables ?? []) { Text($0.name).tag(Optional($0.id)) }
            }
            TextField(rule.action == .conditional ? "Equals" : "New value",text:text(\.stateValue))
            if rule.action == .conditional {
                FramePicker(title:"Otherwise navigate to",choices:FrameChoice.frames(in:design.boards),
                    selection:$rule.elseDestination,placeholder:"Stay here",emptyOption:"Stay here")
            }
        }
        if rule.action == .setMode {
            Picker("Collection",selection:$rule.collectionID) {
                Text("Choose collection…").tag(nil as UUID?)
                ForEach(design.variableCollections ?? []) { Text($0.name).tag(Optional($0.id)) }
            }
            Picker("Mode",selection:$rule.modeID) {
                Text("Choose mode…").tag(nil as UUID?)
                ForEach(design.variableCollections?.first(where:{ $0.id == rule.collectionID })?.modes ?? []) { Text($0.name).tag(Optional($0.id)) }
            }
        }
        if rule.action == .openLink { TextField("https://…",text:text(\.url)) }
        if rule.action == .changeTo {
            Picker("Instance",selection:$rule.instanceID) {
                Text("Choose instance…").tag(nil as UUID?)
                ForEach(design.boards.flatMap(\.layers).filter { $0.instanceOf != nil }) { Text($0.name).tag(Optional($0.id)) }
            }
        }
        Picker("Duration variable",selection:$rule.durationVariable) {
            Text("None").tag(nil as UUID?)
            ForEach((design.variables ?? []).filter { $0.value.typeKey == "timing" }) { Text($0.name).tag(Optional($0.id)) }
        }
        Picker("Easing variable",selection:$rule.easingVariable) {
            Text("None").tag(nil as UUID?)
            ForEach((design.variables ?? []).filter { $0.value.typeKey == "easing" }) { Text($0.name).tag(Optional($0.id)) }
        }
    }
}
