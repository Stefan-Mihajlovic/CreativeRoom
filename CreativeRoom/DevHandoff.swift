import SwiftUI

struct DevHandoff: Codable, Equatable {
    var ready = false
    var annotation = ""
    var codeURL = ""
    var measurements: [UUID] = []
}
struct DevHandoffInspector: View {
    let layer: Layer
    let board: Artboard
    let apply: (DevHandoff) -> Void
    private var value: DevHandoff { layer.handoff ?? DevHandoff() }
    private func binding<T>(_ key: WritableKeyPath<DevHandoff,T>) -> Binding<T> {
        Binding(get:{ value[keyPath:key] },set:{ next in var copy = value; copy[keyPath:key] = next; apply(copy) })
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Toggle("Ready for development",isOn:binding(\.ready))
            TextField("Implementation notes",text:binding(\.annotation),axis:.vertical).lineLimit(3...8)
            TextField("Code URL / repository link",text:binding(\.codeURL))
            if let url = URL(string:value.codeURL), ["https","http"].contains(url.scheme?.lowercased() ?? "") { Link("Open linked code",destination:url) }
            Menu("Add permanent measurement") {
                ForEach(board.layers.filter { $0.id != layer.id && $0.visible }) { other in
                    Button(other.name) { var copy = value; if !copy.measurements.contains(other.id) { copy.measurements.append(other.id) }; apply(copy) }
                }
            }
            ForEach(value.measurements,id:\.self) { id in
                if let target = board.scene.byID[id], let source = board.scene.byID[layer.id] {
                    HStack {
                        Text(target.layer.name + ": " + SelectionMeasurement.guides(from:source.visualRect,to:target.visualRect).map { Double($0.gap).formatted(.number.precision(.fractionLength(0...1))) }.joined(separator:" × "))
                        Spacer()
                        Button { var copy = value; copy.measurements.removeAll { $0 == id }; apply(copy) } label: { Image(systemName:"minus.circle") }
                    }.font(.caption)
                }
            }
        }
    }
}
