import SwiftUI

struct StrokeInspector: View {
    let layer: Layer
    @Binding var rows: PaintRows?
    let apply: ([LayerStroke]) -> Void
    @State private var expanded: UUID?
    var body: some View {
        let list = layer.strokeStack
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("Stroke").font(.headline)
                Spacer()
                button("plus","Add stroke") {
                    var value = LayerStroke()
                    if !layer.hasClosedOutline { value.position = .center }
                    if layer.kind == .arrow { value.end = .arrow }
                    apply(list + [value]); expanded = value.id
                }.disabled(list.count >= 16)
            }
            ForEach(Array(list.indices.reversed()), id: \.self) { index in
                let row = list[index]
                let selected = rows?.belongs(to: layer.id, .stroke) == true && rows?.indices.contains(index) == true
                let actions = rowActions(at: index, in: list)
                VStack(alignment:.leading,spacing:6) {
                    HStack(spacing:3) {
                        PaintInspector(label:"Stroke paint",paint:row.paint,showLabel:false,source:.stroke,rowActions:actions,rowSelected:selected) { paint in update(row) { $0.paint = paint } }
                        button("slider.horizontal.3","Stroke settings") { expanded = expanded == row.id ? nil : row.id }
                        button(row.visible ? "eye" : "eye.slash","Toggle stroke visibility") { update(row) { $0.visible.toggle() } }
                        button("minus","Remove stroke") { rows = nil; apply(list.filter { $0.id != row.id }) }
                    }.contextMenu {
                        Button("Copy stroke paint") { actions.copy()?.write() }
                        Button("Paste paint") {
                            if let item = CopiedPaint.read() { actions.paste(item) }
                        }.disabled(NSPasteboard.general.availableType(from: [CopiedPaint.type]) == nil)
                        Divider()
                        Button("Move forward") { reorder(row,1) }.disabled(row.id == list.last?.id)
                        Button("Move backward") { reorder(row,-1) }.disabled(row.id == list.first?.id)
                    }
                    if expanded == row.id {
                        StrokeSettings(layer:layer,row:row,update:{ f in update(row,f) })
                    }
                }
            }
        }.onChange(of:layer.id) { expanded = nil }
    }
    private func rowActions(at index: Int, in list: [LayerStroke]) -> PaintRowActions {
        func indices() -> IndexSet {
            if let rows, rows.belongs(to: layer.id, .stroke), rows.indices.contains(index) {
                return rows.indices.intersection(IndexSet(integersIn: list.indices))
            }
            return [index]
        }
        return PaintRowActions(select: { extend in
            rows = .selecting(index, layer: layer.id, source: .stroke, extending: extend, previous: rows)
        }, copy: {
            CopiedPaint(paints: indices().map { list[$0].paint }, source: .stroke)
        }, paste: { item in
            let selected = indices()
            guard let first = selected.first, let copy = item.replacing(selected, in: list) else { return }
            apply(copy)
            rows = PaintRows(layer: layer.id, source: .stroke, index: first)
        })
    }

    private func update(_ row: LayerStroke,_ f: (inout LayerStroke)->Void) {
        var list = layer.strokeStack
        guard let i = list.firstIndex(where: { $0.id == row.id }) else { return }
        f(&list[i]); list[i].detachChangedNumbers(from: row); apply(list)
    }
    private func reorder(_ row: LayerStroke,_ dir: Int) {
        var list = layer.strokeStack
        guard let i = list.firstIndex(where: { $0.id == row.id }), list.indices.contains(i+dir) else { return }
        list.swapAt(i,i+dir); apply(list)
        rows = PaintRows(layer: layer.id, source: .stroke, index: i+dir)
    }
    private func button(_ icon: String,_ name: String,_ action: @escaping ()->Void) -> some View {
        Button(action:action) { Image(systemName:icon).frame(width:22,height:25).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(name).help(name)
    }
}

private struct StrokeSettings: View {
    let layer: Layer
    let row: LayerStroke
    let update: (@escaping (inout LayerStroke)->Void)->Void
    private func picker<T: RawRepresentable & CaseIterable & Hashable>(_ name: String,_ key: WritableKeyPath<LayerStroke,T>) -> some View where T.RawValue == String {
        VStack(alignment:.leading,spacing:3) {
            fieldCaption(name)
            Picker(name,selection:Binding(get:{row[keyPath:key]},set:{ v in update { $0[keyPath:key] = v } })) {
                ForEach(Array(T.allCases),id:\.self) { v in Text(v.rawValue.capitalized).tag(v) }
            }.labelsHidden().frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    private func number(_ name:String,_ value:Double,_ range:ClosedRange<Double>,_ write:@escaping (Double)->Void) -> some View {
        StringField(label:name,value:value.formatted(.number.grouping(.never).precision(.fractionLength(0...2))),scrubValue:value, scrubRange:range) { s in
            if let n = try? Double(s,format:.number), n.isFinite { write(min(range.upperBound,max(range.lowerBound,n.rounded()))) }
        }.modifier(NestedNumberAccessory(owner: row, key: name, range: range) { next in update { $0 = next } })
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                if layer.hasClosedOutline { picker("Position",\.position) }
                if row.sides == nil { number("Weight",row.width,0...1024) { v in update { $0.width = v } } }
            }
            if layer.supportsSideStrokes {
                Toggle("Individual sides",isOn:Binding(get:{row.sides != nil},set:{ on in update { $0.sides = on ? StrokeSides($0.width) : nil } })).font(.caption)
                if let s = row.sides {
                    HStack { side("Top",s,\.top); side("Right",s,\.right) }
                    HStack { side("Bottom",s,\.bottom); side("Left",s,\.left) }
                }
            }
            HStack { picker("Style",\.pattern); picker("Join",\.join) }
            if row.pattern != .solid {
                HStack {
                    if row.pattern == .dashed { number("Dash",row.dash,1...8192) { v in update { $0.dash = v } } }
                    number("Gap",row.gap,1...8192) { v in update { $0.gap = v } }
                }
            }
            if row.join == .miter { number("Miter limit",row.miterLimit ?? 4,1...20) { v in update { $0.miterLimit = v } } }
            if !layer.hasClosedOutline && row.pattern == .solid {
                VStack(alignment:.leading,spacing:3) {
                    fieldCaption("Width profile")
                    Picker("Width profile",selection:Binding(get:{row.profile ?? .uniform},set:{ v in update { $0.profile = v } })) {
                        ForEach(WidthProfile.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden()
                }
            }
            if row.pattern == .dashed || (!layer.hasClosedOutline && (row.profile ?? .uniform) == .uniform) { picker("Cap",\.cap) }
            if !layer.hasClosedOutline { HStack { picker("Start point",\.start); picker("End point",\.end) } }
        }
    }
    private func side(_ label:String,_ side:StrokeSides,_ key:WritableKeyPath<StrokeSides,Double>) -> some View {
        number(label,side[keyPath:key],0...1024) { v in update { $0.sides?[keyPath:key] = v } }
    }
}
