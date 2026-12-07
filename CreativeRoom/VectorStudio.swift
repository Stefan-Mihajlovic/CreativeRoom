import SwiftUI

/// Vector tools extend the same bottom shelf used by every workspace.
struct VectorStudioActions {
    var canEdit: Bool
    var outline: Bool
    var choose: (VectorTool) -> Void
    var operation: (VectorStudioOperation) -> Void
    var combine: (PathOperation) -> Void
    var toggleOutline: () -> Void
}

/// A dedicated bottom tool strip: editing tools stay visible; related commands
/// have separate, small menus. Fixed row heights prevent dividers filling the canvas.
struct VectorStudioShelf: View {
    let tool: Tool
    let activate: (Tool) -> Void
    let actions: VectorStudioActions
    @ObservedObject var state: VectorToolState
    @State private var shape = Tool.rectangle
    private let shapes: [Tool] = [.rectangle, .ellipse, .line, .arrow, .polygon, .star]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                selectionTools; separator; drawingTools; separator
                editingTools; separator; operations; separator; navigationTools
            }.fixedSize()
            VStack(spacing: 4) {
                HStack(spacing: 6) { selectionTools; separator; drawingTools; separator; navigationTools }
                HStack(spacing: 6) { editingTools; separator; operations }
            }.fixedSize()
        }.buttonStyle(.plain)
            .onChange(of: tool, initial: true) { _, next in
                if shapes.contains(next) { shape = next }
            }
    }
    private var separator: some View { Divider().frame(width: 1, height: 24).padding(.horizontal, 2) }
    private var selectionTools: some View {
        HStack(spacing: 2) { toolButton(.select); toolButton(.direct) }
    }
    private var drawingTools: some View {
        HStack(spacing: 2) {
            toolButton(.pen); toolButton(.pencil)
            HStack(spacing: 0) {
                toolButton(shape)
                VectorShelfPopover(title: "Shape tools", symbol: "chevron.down", width: 23, glyphSize: 9) {
                    ForEach(shapes, id: \.self) { item in
                        VectorShelfMenuItem(title: item.rawValue.capitalized, symbol: item.symbol,
                                            shortcut: item.key.uppercased(), selected: shape == item) {
                            shape = item
                            activate(item)
                        }
                    }
                }
            }
            toolButton(.text)
        }
    }
    private var editingTools: some View {
        HStack(spacing: 2) {
            ForEach([VectorTool.builder, .width, .cut, .erase], id: \.self) { item in
                Button { actions.choose(item) } label: {
                    icon(item.icon, selected: state.layerID != nil && state.tool == item)
                }.disabled(!actions.canEdit && state.layerID == nil)
                    .help(item.rawValue).accessibilityLabel(item.rawValue)
            }
        }
    }
    private var operations: some View {
        HStack(spacing: 2) {
            VectorShelfPopover(title: "Pathfinder", symbol: "square.on.square") {
                ForEach(PathOperation.allCases, id: \.self) { value in
                    VectorShelfMenuItem(title: value.rawValue, symbol: "square.on.square") { actions.combine(value) }
                }
                VectorShelfMenuItem(title: "Divide", symbol: VectorStudioOperation.divide.icon) { actions.operation(.divide) }
            }
            VectorShelfPopover(title: "Path operations", symbol: "point.topleft.down.to.point.bottomright.curvepath") {
                ForEach([VectorStudioOperation.offset,.simplify,.smooth,.join,.close,.reverse,.compound,.release,.outline,.textOutline,.shear]) { value in
                    VectorShelfMenuItem(title: value.rawValue, symbol: value.icon) { actions.operation(value) }
                }
            }
            VectorShelfPopover(title: "Repeat and blend", symbol: "circle.dotted") {
                ForEach([VectorStudioOperation.linear,.radial,.grid,.blend]) { value in
                    VectorShelfMenuItem(title: value.rawValue, symbol: value.icon) { actions.operation(value) }
                }
            }
            operationButton(.typeOnPath)
            operationButton(.trace)
        }
    }
    private var navigationTools: some View {
        HStack(spacing: 2) {
            toolButton(.frame, title: "Artboard")
            toolButton(.hand)
            Button(action: actions.toggleOutline) { icon("square.dashed", selected: actions.outline) }
                .help("Outline view").accessibilityLabel("Outline view")
        }
    }
    private func toolButton(_ item: Tool, title: String? = nil) -> some View {
        let label = title ?? (item == .direct ? "Direct selection" : item.rawValue.capitalized)
        let selected = state.layerID == nil ? tool == item : (item == .direct && state.tool == .move)
        return Button { activate(item) } label: { icon(item.symbol, selected: selected) }
            .help(item.key.isEmpty ? label : "\(label) (\(item.key.uppercased()))")
            .accessibilityLabel(label)
    }
    private func operationButton(_ value: VectorStudioOperation) -> some View {
        Button { actions.operation(value) } label: { icon(value.icon) }
            .help(value.rawValue).accessibilityLabel(value.rawValue)
    }
    private func icon(_ symbol: String, selected: Bool = false) -> some View {
        VectorShelfIcon(symbol: symbol, selected: selected)
    }
}

/// Menus use the same SwiftUI button surface as tools, avoiding the native
/// borderless Menu label's intrinsic sizing and missing hover treatment.
private struct VectorShelfIcon: View {
    let symbol: String
    var selected = false
    var width: CGFloat = 36
    var glyphSize: CGFloat = 20
    var body: some View {
        Image(systemName: symbol).resizable().scaledToFit()
            .fontWeight(.medium)
            .frame(width: glyphSize, height: glyphSize)
            .frame(width: width, height: 36)
            .foregroundStyle(selected ? Color.white : .primary)
            .modifier(ShelfButtonBackground(selected: selected, cornerRadius: 6))
    }
}

private struct VectorShelfPopover<Content: View>: View {
    let title: String
    let symbol: String
    var width: CGFloat = 36
    var glyphSize: CGFloat = 20
    @ViewBuilder var content: () -> Content
    @State private var expanded = false
    var body: some View {
        Button { expanded.toggle() } label: {
            VectorShelfIcon(symbol: symbol, selected: expanded, width: width, glyphSize: glyphSize)
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
            .popover(isPresented: $expanded, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(7)
                    content()
                }.padding(7).frame(width: 230)
            }
    }
}

private struct VectorShelfMenuItem: View {
    @AppStorage(StudioTheme.preference) private var theme = StudioTheme.device
    let title: String
    let symbol: String
    var shortcut = ""
    var selected = false
    let action: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var hovered = false
    var body: some View {
        Button {
            dismiss()
            action()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 20)
                Text(title)
                Spacer(minLength: 4)
                Text(shortcut).font(.caption.monospaced()).foregroundStyle(.secondary)
                Image(systemName: "checkmark").opacity(selected ? 1 : 0).frame(width: 12)
            }.padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
                .background(hovered || selected ? (theme.optiFlowzAccent ?? .purple).opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }.buttonStyle(.plain).onHover { hovered = $0 }
    }
}

struct VectorStudioPanel: View {
    let operation: VectorStudioOperation
    let page: Artboard
    let selection: Set<UUID>
    let apply: (VectorStudioResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var options = VectorStudioOptions()
    @State private var result: VectorStudioResult?
    @State private var error: String?
    @State private var preview: NSImage?
    @State private var showOriginal = false
    @State private var generation = 0

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Image(systemName:operation.icon).foregroundStyle(.blue).font(.title2)
                Text(operation.rawValue).font(.title2.weight(.semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName:"xmark").frame(width:24,height:24) }.buttonStyle(.plain).help("Cancel")
            }.padding(20)
            Divider()
            HStack(alignment:.top,spacing:0) {
                VStack(alignment:.leading,spacing:16) {
                    Text(operation.hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    controls
                    if let error { Label(error,systemImage:"exclamationmark.circle").font(.callout).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
                    Spacer(minLength:0)
                    Text("Creates editable artwork. Undo restores the original artwork.").font(.caption).foregroundStyle(.secondary)
                }.padding(20).frame(width:260)
                Divider()
                VStack(spacing:10) {
                    ZStack {
                        Color(nsColor:.textBackgroundColor)
                        if let preview { Image(nsImage:preview).resizable().interpolation(.high).scaledToFit().padding(20) }
                        else { ContentUnavailableView("No preview",systemImage:"square.dashed",description:Text("Choose a compatible selection.")) }
                    }.clipShape(RoundedRectangle(cornerRadius:8))
                    Toggle("Show original",isOn:$showOriginal).toggleStyle(.checkbox).font(.callout)
                }.padding(20).frame(width:390)
            }.frame(height:360)
            Divider()
            HStack {
                if let result { Text("\(result.selection.count) objects in result").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { if let result { apply(result); dismiss() } }.buttonStyle(.borderedProminent).tint(.blue)
                    .keyboardShortcut(.defaultAction).disabled(result == nil)
            }.padding(16)
        }.onAppear {
            if operation == .simplify || operation == .trace { options.amount = 1 }
            if operation == .typeOnPath { options.amount = 0 }
            if operation == .radial { options.amount = 100 }
            if operation == .grid { options.count = 3; options.x = 24; options.y = 24 }
            refresh()
        }.onChange(of:options) { refresh() }.onChange(of:showOriginal) { refresh() }
            .onChange(of:page) { refresh() }.onChange(of:selection) { refresh() }
            .onDisappear { generation += 1 }
    }
    @ViewBuilder private var controls: some View {
        switch operation {
        case .trace:
            numeric("Contrast",value:$options.amount,range:0.1...3,suffix:"")
            Toggle("Dark artwork on light",isOn:$options.rotate)
        case .typeOnPath: numeric("Baseline offset",value:$options.amount,range:-1000...1000,suffix:"px")
        case .offset: numeric("Distance",value:$options.amount,range:-4096...4096,suffix:"px")
        case .simplify: numeric("Tolerance",value:$options.amount,range:0.05...100,suffix:"px")
        case .shear: numeric("Angle",value:$options.amount,range:-80...80,suffix:"°")
        case .linear:
            count("Count",value:$options.count,range:2...128)
            numeric("Horizontal step",value:$options.x,range:-10000...10000,suffix:"px")
            numeric("Vertical step",value:$options.y,range:-10000...10000,suffix:"px")
        case .radial:
            count("Count",value:$options.count,range:2...128)
            numeric("Radius",value:$options.amount,range:0...10000,suffix:"px")
            Toggle("Rotate copies",isOn:$options.rotate)
        case .grid:
            count("Columns",value:$options.count,range:1...32); count("Rows",value:$options.rows,range:1...32)
            numeric("Horizontal gap",value:$options.x,range:-1000...10000,suffix:"px")
            numeric("Vertical gap",value:$options.y,range:-1000...10000,suffix:"px")
        case .blend: count("Steps between paths",value:$options.count,range:1...128)
        default: EmptyView()
        }
    }
    private func numeric(_ title: String,value: Binding<Double>,range: ClosedRange<Double>,suffix: String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack { TextField(title,value:value,format:.number).textFieldStyle(.plain)
                    .onSubmit { value.wrappedValue = min(range.upperBound,max(range.lowerBound,value.wrappedValue)) }; Text(suffix).foregroundStyle(.secondary) }
                .padding(8).background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:5))
        }
    }
    private func count(_ title: String,value: Binding<Int>,range: ClosedRange<Int>) -> some View {
        Stepper("\(title): \(value.wrappedValue)",value:value,in:range).font(.callout)
    }
    private func refresh() {
        generation += 1
        result = nil
        let token = generation
        // Coalesce text-field changes without baking a live effect into the document.
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) {
            guard token == generation else { return }
            do {
                let next = try operation.apply(to:page,selection:selection,options:options)
                result = next; error = nil
                let source = showOriginal ? page : next.page
                let ids = showOriginal ? selection : next.selection
                let bounds = source.scene.ordered.filter { ids.contains($0.id) }.reduce(CGRect.null) { $0.union($1.visualRect) }
                if !bounds.isNull, bounds.width > 0, bounds.height > 0 {
                    let data = try BoardRenderer.selectionPreview(source,in:bounds.insetBy(dx:-12,dy:-12))
                    preview = NSImage(data:data)
                }
            } catch { self.error = error.localizedDescription; result = nil; preview = nil }
        }
    }
}
