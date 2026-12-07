import SwiftUI

struct CanvasGuide: Codable, Equatable, Identifiable {
    var id = UUID()
    var horizontal: Bool
    var position: Double
}
struct LayoutGuide: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable { case columns = "Columns", rows = "Rows", grid = "Grid" }
    var id = UUID()
    var kind = Kind.columns
    var count = 12
    var margin = 24.0
    var gutter = 16.0
    var size = 8.0
    var visible = true
    var hex = "F15A79"
    var valid: Bool { (1...128).contains(count) && [margin,gutter,size].allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 100000 } && size >= 1 }
    func rects(in bounds: CGRect) -> [CGRect] {
        guard visible, valid, bounds.width.isFinite, bounds.height.isFinite else { return [] }
        if kind == .grid {
            let step = max(1,size)
            let nx = min(1000,Int(bounds.width/step)), ny = min(1000,Int(bounds.height/step))
            return (0...nx).map { CGRect(x:bounds.minX+Double($0)*step,y:bounds.minY,width:0.5,height:bounds.height) } +
                (0...ny).map { CGRect(x:bounds.minX,y:bounds.minY+Double($0)*step,width:bounds.width,height:0.5) }
        }
        let count = max(1,min(128,count)), horizontal = kind == .columns
        let length = horizontal ? bounds.width : bounds.height
        let width = max(0,(length-2*margin-Double(count-1)*gutter)/Double(count))
        return (0..<count).map { i in
            let start = margin+Double(i)*(width+gutter)
            return horizontal ? CGRect(x:bounds.minX+start,y:bounds.minY,width:width,height:bounds.height) : CGRect(x:bounds.minX,y:bounds.minY+start,width:bounds.width,height:width)
        }
    }
}
struct LayoutGuidesInspector: View {
    let layer: Layer
    let apply: ([LayoutGuide]) -> Void
    private func update(_ index: Int, _ change: (inout LayoutGuide)->Void) {
        var guides = layer.layoutGuides ?? []; change(&guides[index]); apply(guides)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack { Text("Layout guides").font(.headline); Spacer(); Button { apply((layer.layoutGuides ?? [])+[LayoutGuide()]) } label: { Image(systemName:"plus") } }
            ForEach(Array((layer.layoutGuides ?? []).enumerated()),id:\.element.id) { i, guide in
                VStack(spacing:8) {
                    HStack {
                        Picker("Type",selection:Binding(get:{ guide.kind },set:{ value in update(i) { $0.kind = value } })) { ForEach(LayoutGuide.Kind.allCases,id:\.self) { Text($0.rawValue) } }.labelsHidden()
                        Button { update(i) { $0.visible.toggle() } } label: { Image(systemName:guide.visible ? "eye" : "eye.slash") }
                        Button { var list = layer.layoutGuides ?? []; list.remove(at:i); apply(list) } label: { Image(systemName:"minus") }
                    }
                    if guide.kind == .grid {
                        LabeledContent("Grid size") { TextField("Size",value:Binding(get:{ guide.size },set:{ value in update(i) { $0.size = max(1,value) } }),format:.number).frame(width:90) }
                    } else {
                        Stepper("Count: \(guide.count)",value:Binding(get:{ guide.count },set:{ value in update(i) { $0.count = value } }),in:1...128)
                        HStack {
                            VStack(alignment:.leading,spacing:4) {
                            Text("Margin").font(.caption).foregroundStyle(.secondary)
                            TextField("Margin",value:Binding(get:{ guide.margin },set:{ value in update(i) { $0.margin = max(0,value) } }),format:.number)
                            }
                            VStack(alignment:.leading,spacing:4) {
                            Text("Gutter").font(.caption).foregroundStyle(.secondary)
                            TextField("Gutter",value:Binding(get:{ guide.gutter },set:{ value in update(i) { $0.gutter = max(0,value) } }),format:.number)
                            }
                        }
                    }
                }
            }
        }
    }
}
