import SwiftUI

struct ComponentProperty: Identifiable, Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case text = "Text", boolean = "Boolean", swap = "Instance swap", slot = "Slot" }
    var id = UUID()
    var name: String
    var kind: Kind
    var target: UUID
}
enum ComponentPropertyValue: Codable, Equatable { case text(String), boolean(Bool), component(UUID) }

struct ComponentPropertiesInspector: View {
    @Binding var design: Design
    let pageID: UUID
    let layer: Layer
    @State private var name = ""
    @State private var kind = ComponentProperty.Kind.text
    @State private var target: UUID?
    private var page: Artboard? { design.boards.first { $0.id == pageID } }
    private var master: Layer? { layer.component != nil ? layer : design.mainComponents.first { $0.component?.id == layer.instanceOf } }
    private func changeValue(_ property: ComponentProperty, _ value: ComponentPropertyValue?) {
        var next = design
        guard let p = next.boards.firstIndex(where:{ $0.id == pageID }), let i = next.boards[p].layers.firstIndex(where:{ $0.id == layer.id }) else { return }
        var values = next.boards[p].layers[i].componentValues ?? [:]; values[property.id] = value
        next.boards[p].layers[i].componentValues = values; next.syncInstances(); design = next
    }
    var body: some View {
        if let master, let definition = master.component {
            VStack(alignment:.leading,spacing:10) {
                Text("Component properties").font(.headline)
                ForEach(definition.exposed ?? []) { property in
                    if layer.component != nil {
                        HStack { Label(property.name,systemImage:property.kind == .text ? "textformat" : property.kind == .boolean ? "switch.2" : "square.stack"); Spacer()
                            Button { if let p = design.boards.firstIndex(where:{ $0.id == pageID }), let i = design.boards[p].layers.firstIndex(where:{ $0.id == layer.id }) { design.boards[p].layers[i].component?.exposed?.removeAll { $0.id == property.id } } } label: { Image(systemName:"minus.circle") }
                        }
                    } else {
                        let value = layer.componentValues?[property.id]
                        let source = design.boards.flatMap(\.layers).first { $0.id == property.target }
                        switch property.kind {
                        case .text:
                            TextField(property.name,text:Binding(get:{ if case .text(let text) = value { text } else { source?.text ?? "" } },set:{ changeValue(property,.text($0)) }))
                        case .boolean:
                            Toggle(property.name,isOn:Binding(get:{ if case .boolean(let flag) = value { flag } else { source?.visible ?? true } },set:{ changeValue(property,.boolean($0)) }))
                        case .swap:
                            Picker(property.name,selection:Binding(get:{ if case .component(let id) = value { Optional(id) } else { source?.instanceOf } },set:{ changeValue(property,$0.map { .component($0) }) })) {
                                Text("Default").tag(nil as UUID?)
                                ForEach(design.mainComponents.filter { $0.component?.id != definition.id && design.canUseComponent($0.component!.id,inside:layer.id,on:pageID) }) { Text($0.name).tag($0.component?.id) }
                            }
                        case .slot: Label(property.name + " · drop layers into the slot",systemImage:"square.dashed")
                        }
                    }
                }
                if layer.component != nil, let page {
                    DisclosureGroup("Expose a property") {
                        TextField("Property name",text:$name)
                        Picker("Type",selection:$kind) { ForEach(ComponentProperty.Kind.allCases,id:\.self) { Text($0.rawValue) } }
                        Picker("Layer",selection:$target) {
                            Text("Choose layer…").tag(nil as UUID?)
                            ForEach(page.scene.subtree([layer.id]).filter { item in
                                switch kind { case .text: item.layer.kind == .text; case .boolean: true; case .swap: item.layer.instanceOf != nil; case .slot: item.layer.kind == .frame && item.id != layer.id }
                            }) { Text($0.layer.name).tag(Optional($0.id)) }
                        }
                        Button("Expose property") {
                            guard let target, let p = design.boards.firstIndex(where:{ $0.id == pageID }), let i = design.boards[p].layers.firstIndex(where:{ $0.id == layer.id }) else { return }
                            var next = design
                            let property = ComponentProperty(name:name,kind:kind,target:target)
                            next.boards[p].layers[i].component?.exposed = (definition.exposed ?? [])+[property]
                            if kind == .slot, let child = next.boards[p].layers.firstIndex(where:{ $0.id == target }) { next.boards[p].layers[child].isComponentSlot = true }
                            next.syncInstances(); design = next; name = ""
                        }.disabled(target == nil || name.isEmpty)
                    }
                }
            }
        }
    }
}
