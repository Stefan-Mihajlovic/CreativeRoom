import SwiftUI

struct VariableCollection: Identifiable, Equatable, Codable {
    struct Mode: Identifiable, Equatable, Codable { var id = UUID(); var name: String }
    var id = UUID()
    var name: String
    var modes = [Mode(name:"Default"), Mode(name:"Dark")]
}
extension DesignVariable.Value {
    var valid: Bool {
        switch self {
        case .number(let value): value.isFinite
        case .timing(let value): value.isFinite && (1...10000).contains(value)
        case .fill(let paint): paint.isValid
        case .color(let hex): hex.count == 6 && UInt32(hex,radix:16) != nil
        case .string,.boolean,.easing: true
        }
    }
    var typeKey: String {
        switch self { case .color,.fill: "fill"; case .number: "number"; case .string: "string"; case .boolean: "boolean"; case .timing: "timing"; case .easing: "easing" }
    }
}
extension Design {
    var validVariableLibrary: Bool {
        let list = variables ?? [], collections = variableCollections ?? []
        guard Set(list.map(\.id)).count == list.count, Set(collections.map(\.id)).count == collections.count,
              collections.allSatisfy({ !$0.modes.isEmpty && Set($0.modes.map(\.id)).count == $0.modes.count }) else { return false }
        for variable in list {
            guard variable.value.valid, (variable.modeValues ?? [:]).values.allSatisfy({ $0.valid && $0.typeKey == variable.value.typeKey }) else { return false }
            if let collectionID = variable.collectionID {
                guard let collection = collections.first(where:{ $0.id == collectionID }),
                      Set(variable.modeValues?.keys.map { $0 } ?? []).isSubset(of:Set(collection.modes.map(\.id))) else { return false }
            } else if variable.modeValues?.isEmpty == false { return false }
            guard (try? resolvedVariable(variable.id)) != nil else { return false }
        }
        return (variableModes ?? [:]).allSatisfy { key,value in collections.contains { $0.id == key && $0.modes.contains { $0.id == value } } }
    }

    func resolvedVariable(_ id: UUID, visiting: Set<UUID> = []) throws -> DesignVariable {
        guard !visiting.contains(id), var variable = variables?.first(where:{ $0.id == id }) else { throw AssistantError("Variable alias is missing or contains a cycle.") }
        let baseType = variable.value.typeKey
        if let collection = variable.collectionID.flatMap({ key in variableCollections?.first { $0.id == key } }),
           let mode = variableModes?[collection.id] ?? collection.modes.first?.id,
           let value = variable.modeValues?[mode] { variable.value = value }
        if let alias = variable.aliasID { variable.value = try resolvedVariable(alias,visiting:visiting.union([id])).value }
        guard variable.value.typeKey == baseType else { throw AssistantError("An alias and all modes must have the same variable type.") }
        return variable
    }
    mutating func updateVariable(_ variable: DesignVariable, remove: Bool = false) throws {
        var next = self
        if remove {
            // Aliases retain their effective value when their source is deleted.
            let dependents = (next.variables ?? []).filter { $0.aliasID == variable.id }
            for dependent in dependents {
                if let i = next.variables?.firstIndex(where:{ $0.id == dependent.id }) {
                    let value = try next.resolvedVariable(dependent.id).value
                    next.variables?[i].value = value
                    next.variables?[i].aliasID = nil
                }
            }
            try next.applyVariable(variable,remove:true,force:true)
        }
        else {
            var list = next.variables ?? []
            if let i = list.firstIndex(where:{ $0.id == variable.id }) { list[i] = variable } else { list.append(variable) }
            next.variables = list
        }
        guard next.validVariableLibrary else { throw AssistantError("Variables must have valid values, matching types, and aliases without cycles.") }
        try next.resolveVariableBindings()
        self = next
    }
    mutating func resolveVariableBindings() throws {
        var next = self
        let original = next.variables
        let resolved = try (original ?? []).map { try next.resolvedVariable($0.id) }
        for variable in resolved { try next.applyVariable(variable,force:true) }
        next.variables = original
        self = next
    }
    mutating func setVariableMode(_ mode: UUID, collection: UUID) throws {
        guard variableCollections?.contains(where:{ $0.id == collection && $0.modes.contains { $0.id == mode } }) == true else { throw AssistantError("Unknown variable mode.") }
        var next = self
        var modes = next.variableModes ?? [:]; modes[collection] = mode; next.variableModes = modes
        try next.resolveVariableBindings(); self = next
    }
}
struct CollectionControls: View {
    @Binding var design: Design
    @Binding var collection: UUID?
    @State private var error: String?
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Picker("Collection",selection:$collection) {
                    Text("Unsorted").tag(nil as UUID?)
                    ForEach(design.variableCollections ?? []) { Text($0.name).tag(Optional($0.id)) }
                }
                Button {
                    let next = VariableCollection(name:"Collection \((design.variableCollections?.count ?? 0)+1)")
                    design.variableCollections = (design.variableCollections ?? [])+[next]; collection = next.id
                } label: { Image(systemName:"plus") }.help("New collection")
                if let index = design.variableCollections?.firstIndex(where:{ $0.id == collection }), let item = design.variableCollections?[index] {
                    TextField("Collection name",text:Binding(get:{ item.name },set:{ design.variableCollections?[index].name = $0 })).help("Rename collection")
                }
            }
            if let index = design.variableCollections?.firstIndex(where:{ $0.id == collection }), let item = design.variableCollections?[index] {
                HStack {
                    Picker("Mode",selection:Binding(get:{ design.variableModes?[item.id] ?? item.modes[0].id },set:{ mode in
                        do { try design.setVariableMode(mode,collection:item.id) } catch { self.error = error.localizedDescription }
                    })) { ForEach(item.modes) { Text($0.name).tag($0.id) } }
                    if let modeIndex = item.modes.firstIndex(where:{ $0.id == (design.variableModes?[item.id] ?? item.modes[0].id) }) {
                        TextField("Mode name",text:Binding(get:{ item.modes[modeIndex].name },set:{ design.variableCollections?[index].modes[modeIndex].name = $0 })).help("Rename selected mode")
                    }
                    Button("Add mode",systemImage:"plus") { design.variableCollections?[index].modes.append(.init(name:"Mode \(item.modes.count+1)")) }
                }
            }
        }.alert("Variable mode",isPresented:Binding(get:{ error != nil },set:{ if !$0 { error = nil } })) { Button("OK") {} } message: { Text(error ?? "") }
    }
}
