import SwiftUI

struct LayoutFlowPicker: View {
    let layer: Layer
    let apply: (@escaping (inout Layer) -> Void) -> Void
    private var canWrap: Bool { layer.stack?.axis == .vertical || layer.stack?.axis == .horizontal }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            fieldCaption("Flow")
            HStack(spacing: 6) {
                HStack(spacing: 1) {
                    direction(nil, "Freeform", "square.on.square")
                    direction(.vertical, "Vertical", "arrow.down")
                    direction(.horizontal, "Horizontal", "arrow.right")
                    direction(.grid, "Grid", "square.grid.2x2")
                }.padding(2).background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 6))
                Button {
                    apply { $0.stack?.wrap = layer.stack?.wrap != true }
                } label: {
                    Image(systemName: "arrow.turn.down.left").frame(width: 28, height: 26)
                        .background(canWrap && layer.stack?.wrap == true ? Color.accentColor.opacity(0.2) : .clear,
                                    in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!canWrap).help("Wrap").accessibilityLabel("Wrap")
                    .accessibilityValue(canWrap && layer.stack?.wrap == true ? "On" : "Off")
            }
        }
    }

    private func direction(_ axis: StackLayout.Axis?, _ name: String, _ icon: String) -> some View {
        let selected = layer.stack?.axis == axis
        return Button {
            guard !selected else { return }
            apply { item in
                if let axis {
                    var flow = item.stack ?? StackLayout()
                    flow.axis = axis
                    item.stack = flow
                    if item.isGroup == true { item.isGroup = nil; item.widthMode = .hug; item.heightMode = .hug }
                } else { item.stack = nil; item.widthMode = nil; item.heightMode = nil }
            }
        } label: {
            Image(systemName: icon).frame(maxWidth: .infinity, minHeight: 24)
                .foregroundStyle(selected ? Color.primary : .secondary)
                .background(selected ? Color.primary.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct LayoutInspector: View {
    let layer: Layer
    let parent: Layer?
    let apply: (@escaping (inout Layer) -> Void) -> Void

    @State private var colTrack = 1
    @State private var rowTrack = 1
    @State private var paddingOpen = false

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if let flow = layer.stack {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        fieldCaption("Alignment")
                        alignmentGrid(flow)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        fieldCaption(flow.axis == .grid ? "Column gap" : "Gap")
                        let accessory = flow.axis == .grid ? nil : AnyView(gapMenu)
                        if flow.axis != .grid && flow.spaceBetween == true {
                            Text("Auto").font(.callout).frame(maxWidth: .infinity, minHeight: 26)
                                .modifier(InspectorFieldSurface(accessory: accessory))
                        } else {
                            metric(flow.axis == .grid ? "Column gap" : "Gap", flow.gap,
                                   symbol: flow.axis == .vertical ? "arrow.up.and.down" : "arrow.left.and.right",
                                   accessory: accessory) { v in apply { $0.stack?.gap = v } }
                        }
                        if flow.axis == .grid || flow.wrap == true {
                            metric(flow.axis == .grid ? "Row gap" : "Line gap", flow.crossGap ?? flow.gap) { v in apply { $0.stack?.crossGap = v } }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if flow.axis == .grid {
                    HStack {
                        metric("Columns",Double(flow.columns ?? 2),max:64,min:1) { v in apply { $0.stack?.columns = Int(v) } }
                        metric("Min rows",Double(flow.rows ?? 1),max:128,min:1) { v in apply { $0.stack?.rows = Int(v) } }
                    }
                    DisclosureGroup("Track sizing") {
                        track(flow,column:true)
                        track(flow,column:false)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    fieldCaption("Padding")
                    HStack(spacing: 6) {
                        pairedPadding(flow, horizontal: true)
                        pairedPadding(flow, horizontal: false)
                        Button { paddingOpen.toggle() } label: {
                            Image(systemName: "viewfinder").frame(width: 22, height: 26)
                        }.buttonStyle(.plain).help("Individual padding").accessibilityLabel("Individual padding")
                            .popover(isPresented: $paddingOpen) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Padding").font(.headline)
                                    metric("All padding",flow.padding) { v in apply {
                                        $0.stack?.padding = v
                                        $0.stack?.left = nil; $0.stack?.right = nil; $0.stack?.top = nil; $0.stack?.bottom = nil
                                    } }
                                    HStack {
                                        metric("Left",flow.left ?? flow.padding) { v in apply { $0.stack?.left = v } }
                                        metric("Right",flow.right ?? flow.padding) { v in apply { $0.stack?.right = v } }
                                    }
                                    HStack {
                                        metric("Top",flow.top ?? flow.padding) { v in apply { $0.stack?.top = v } }
                                        metric("Bottom",flow.bottom ?? flow.padding) { v in apply { $0.stack?.bottom = v } }
                                    }
                                }.padding(12).frame(width: 230)
                            }
                    }
                }
            }
            if layer.stack != nil || parent?.stack != nil {
                DisclosureGroup("Size limits") {
                    HStack {
                        limit("Min W",layer.minWidth) { v in apply { $0.minWidth = v } }
                        limit("Max W",layer.maxWidth) { v in apply { $0.maxWidth = v } }
                    }
                    HStack {
                        limit("Min H",layer.minHeight) { v in apply { $0.minHeight = v } }
                        limit("Max H",layer.maxHeight) { v in apply { $0.maxHeight = v } }
                    }
                }
            }
            if parent?.stack != nil {
                Toggle("Ignore auto layout",isOn:Binding(get:{ layer.absolutePosition == true },set:{ v in apply { $0.absolutePosition = v } }))
            }
            if parent?.stack?.axis == .grid {
                DisclosureGroup("Cell position") {
                    limit("Column",layer.gridColumn.map(Double.init)) { v in apply { $0.gridColumn = v.map { min(64,Int($0)) } } }
                    limit("Row",layer.gridRow.map(Double.init)) { v in apply { $0.gridRow = v.map { min(128,Int($0)) } } }
                }
                HStack {
                    metric("Col span",Double(layer.columnSpan ?? 1),max:64,min:1) { v in apply { $0.columnSpan = Int(v) } }
                    metric("Row span",Double(layer.rowSpan ?? 1),max:64,min:1) { v in apply { $0.rowSpan = Int(v) } }
                }
            }
        }
    }

    private func limit(_ name:String,_ value:Double?,set:@escaping(Double?)->Void) -> some View {
        let fields: [String: NumberProperty] = ["Min W": .minWidth, "Max W": .maxWidth, "Min H": .minHeight, "Max H": .maxHeight, "Column": .gridColumn, "Row": .gridRow]
        return StringField(label:name,value:value.map { $0.formatted(.number.grouping(.never)) } ?? "") { text in
            if text.isEmpty { set(nil) }
            else if let n = try? Double(text,format:.number), n.isFinite { set(max(1,min(32768,n))) }
        }.modifier(VariableAccessory(number: fields[name]))
    }
    private func track(_ flow:StackLayout,column:Bool) -> some View {
        let n = column ? min(colTrack,flow.columns ?? 2) : rowTrack
        let spec = (column ? flow.columnTracks : flow.rowTracks)?[n-1] ?? GridTrack()
        func save(_ value:GridTrack) {
            apply { layer in
                if column { var tracks = layer.stack?.columnTracks ?? [:]; tracks[n-1] = value; layer.stack?.columnTracks = tracks }
                else { var tracks = layer.stack?.rowTracks ?? [:]; tracks[n-1] = value; layer.stack?.rowTracks = tracks }
            }
        }
        return VStack {
            Stepper("\(column ? "Column" : "Row") \(n)",value:column ? $colTrack : $rowTrack,in:1...max(1,column ? (flow.columns ?? 2) : 128))
            Picker("Sizing",selection:Binding(get:{ spec.mode },set:{ mode in var v = spec; v.mode = mode; save(v) })) {
                Text("Fixed").tag(Sizing.fixed); Text("Hug").tag(Sizing.hug); Text("Fill").tag(Sizing.fill)
            }
            if spec.mode == .fixed { metric("Size",spec.size,min:1) { size in var v = spec; v.size = size; save(v) } }
        }
    }
    private func pairedPadding(_ flow: StackLayout, horizontal: Bool) -> some View {
        let first = (horizontal ? flow.left : flow.top) ?? flow.padding
        let second = (horizontal ? flow.right : flow.bottom) ?? flow.padding
        let name = horizontal ? "Horizontal padding" : "Vertical padding"
        return StringField(label: name, value: first == second ? first.formatted(.number.grouping(.never)) : "",
                           placeholder: "Mixed", scrubValue: first, scrubRange: 0...8192,
                           inlineSymbol: horizontal ? "rectangle.lefthalf.inset.filled" : "rectangle.tophalf.inset.filled") { text in
            guard let n = try? Double(text, format: .number), n.isFinite else { return }
            let v = min(8192, max(0, n.rounded()))
            apply {
                if horizontal { $0.stack?.left = v; $0.stack?.right = v }
                else { $0.stack?.top = v; $0.stack?.bottom = v }
            }
        }.help(name)
    }

    private func alignmentGrid(_ flow: StackLayout) -> some View {
        let auto = flow.axis != .grid && flow.spaceBetween == true
        let xs: [LayoutAlign] = auto && flow.axis == .horizontal ? [.center] : LayoutAlign.allCases
        let ys: [LayoutAlign] = auto && flow.axis == .vertical ? [.center] : LayoutAlign.allCases
        return VStack(spacing: 0) {
            ForEach(ys, id: \.self) { y in
                HStack(spacing: 0) {
                    ForEach(xs, id: \.self) { x in
                        let selected = (xs.count == 1 || (flow.horizontalAlign ?? .start) == x)
                            && (ys.count == 1 || (flow.verticalAlign ?? .start) == y)
                        let name = [ys.count == 1 ? nil : (y == .start ? "Top" : y == .center ? "Middle" : "Bottom"),
                                    xs.count == 1 ? nil : (x == .start ? "left" : x == .center ? "center" : "right")]
                            .compactMap { $0 }.joined(separator: " ")
                        Button {
                            apply {
                                if xs.count > 1 { $0.stack?.horizontalAlign = x }
                                if ys.count > 1 { $0.stack?.verticalAlign = y }
                            }
                        } label: {
                            ZStack {
                                if selected {
                                    Image(systemName: "line.3.horizontal").font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Color.accentColor)
                                } else { Circle().fill(.secondary.opacity(0.6)).frame(width: 3, height: 3) }
                            }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }.padding(2).frame(height: 56).background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 5))
    }

    private var gapMenu: some View {
        Menu {
            Button("Fixed gap") { apply { $0.stack?.spaceBetween = false } }
            Button("Auto · Space between") { apply { $0.stack?.spaceBetween = true } }
        } label: {
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).frame(width: 19, height: 26).contentShape(Rectangle())
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Gap mode").accessibilityLabel("Gap mode")
    }

    private func metric(_ label:String,_ value:Double,max upper:Double = 8192,min lower:Double = 0,
                        symbol: String? = nil, accessory: AnyView? = nil, set:@escaping(Double)->Void) -> some View {
        let fields: [String: NumberProperty] = ["Gap": .gap, "Column gap": .gap, "Line gap": .crossGap, "Row gap": .crossGap,
                                                "Columns": .columns, "Min rows": .rows, "Col span": .columnSpan, "Row span": .rowSpan,
                                                "All padding": .padding, "Left": .left, "Right": .right, "Top": .top, "Bottom": .bottom]
        return StringField(label:label,value:value.formatted(.number.grouping(.never).precision(.fractionLength(0...2))),scrubValue:value, scrubRange:lower...upper, inlineSymbol: symbol, accessory: accessory) { input in
            if let number = try? Double(input,format:.number), number.isFinite { set(max(lower,min(upper,number.rounded()))) }
        }.modifier(VariableAccessory(number: fields[label]))
    }
}
