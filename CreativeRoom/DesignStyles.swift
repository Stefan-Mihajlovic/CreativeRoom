import SwiftUI

struct DesignStyle: Identifiable, Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case fill = "Fill", text = "Text", effects = "Effects", layout = "Layout" }
    var id = UUID()
    var name: String
    var kind: Kind
    var source: Layer
    func apply(to layer: inout Layer) {
        switch kind {
        case .fill: layer.setFills(source.fillStack)
        case .text:
            layer.fontName = source.fontName; layer.fontSize = source.fontSize; layer.bold = source.bold
            layer.typeSettings = source.typeSettings; layer.textRuns = nil; layer.fitEditedText()
        case .effects: layer.effects = source.effects
        case .layout: layer.stack = source.stack; layer.layoutGuides = source.layoutGuides
        }
        var bindings = layer.styleBindings ?? [:]; bindings[kind.rawValue] = id; layer.styleBindings = bindings
    }
}
extension Design {
    mutating func removeStyle(_ style: DesignStyle) {
        styles?.removeAll { $0.id == style.id }
        for p in boards.indices { for i in boards[p].layers.indices {
            boards[p].layers[i].styleBindings = boards[p].layers[i].styleBindings?.filter { $0.value != style.id }
        } }
    }
    mutating func updateStyle(_ style: DesignStyle) {
        var list = styles ?? []
        if let i = list.firstIndex(where: { $0.id == style.id }) { list[i] = style } else { list.append(style) }
        styles = list
        for p in boards.indices {
            for i in boards[p].layers.indices where boards[p].layers[i].styleBindings?[style.kind.rawValue] == style.id {
                style.apply(to:&boards[p].layers[i])
            }
            boards[p].reflow()
        }
        syncInstances()
    }
}

struct StyleLibraryPanel: View {
    @Binding var design: Design
    let selection: Set<UUID>
    let page: UUID
    @State private var name = ""
    @State private var kind = DesignStyle.Kind.fill
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    private var sample: Layer? { design.boards.first { $0.id == page }?.layers.first { selection.contains($0.id) } }
    private func apply(_ style: DesignStyle) {
        var next = design
        for p in next.boards.indices where next.boards[p].id == page {
            for i in next.boards[p].layers.indices where selection.contains(next.boards[p].layers[i].id) && !next.boards[p].layers[i].locked {
                style.apply(to:&next.boards[p].layers[i])
            }
            next.boards[p].reflow()
        }
        next.syncInstances(); design = next
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack { Label("Styles & libraries",systemImage:"square.grid.2x2").font(.title2.bold()); Spacer(); Button("Done") { dismiss() } }
            HStack {
                TextField("Style name",text:$name)
                Picker("Type",selection:$kind) { ForEach(DesignStyle.Kind.allCases,id:\.self) { Text($0.rawValue) } }.frame(width:160)
                Button("Create from selection") {
                    guard let sample else { return }
                    let style = DesignStyle(name:name,kind:kind,source:sample)
                    design.updateStyle(style); apply(style); name = ""
                }.disabled(sample == nil || name.trimmingCharacters(in:.whitespaces).isEmpty)
            }
            ScrollView {
                LazyVStack(spacing:10) {
                    ForEach(design.styles ?? []) { style in
                        HStack {
                            VStack(alignment:.leading) { Text(style.name).font(.headline); Text(style.kind.rawValue).foregroundStyle(.secondary) }
                            Spacer()
                            Button("Apply") { apply(style) }.disabled(sample == nil)
                            Button("Update from selection") { if let sample { var next = style; next.source = sample; design.updateStyle(next) } }.disabled(sample == nil)
                            Button { design.removeStyle(style) } label: { Image(systemName:"trash") }
                        }.padding(10).background(.quaternary,in:RoundedRectangle(cornerRadius:8))
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Export library…") {
                    let panel = NSSavePanel(); panel.nameFieldStringValue = "CreativeRoom.crlibrary"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { try JSONEncoder().encode(SharedDesignLibrary(styles:design.styles ?? [],variables:design.variables ?? [],collections:design.variableCollections ?? [])).write(to:url,options:.atomic) }
                    catch { self.error = error.localizedDescription }
                }
                Button("Import library…") {
                    let panel = NSOpenPanel(); panel.allowsMultipleSelection = false
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do {
                        let library = try JSONDecoder().decode(SharedDesignLibrary.self,from:Data(contentsOf:url))
                        var next = design
                        for style in library.styles { next.updateStyle(style) }
                        var collections = next.variableCollections ?? []
                        for collection in library.collections { collections.removeAll { $0.id == collection.id }; collections.append(collection) }
                        next.variableCollections = collections
                        var variables = next.variables ?? []
                        for variable in library.variables { variables.removeAll { $0.id == variable.id }; variables.append(variable) }
                        next.variables = variables
                        guard next.validVariableLibrary else { throw AssistantError("The library contains invalid collections, values or aliases.") }
                        try next.resolveVariableBindings()
                        design = next
                    } catch { self.error = error.localizedDescription }
                }
            }
        }.padding(22).frame(width:700,height:480)
    }
}
struct SharedDesignLibrary: Codable {
    var styles: [DesignStyle]
    var variables: [DesignVariable]
    var collections: [VariableCollection]
}
