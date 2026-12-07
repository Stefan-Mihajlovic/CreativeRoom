import SwiftUI

enum VectorTool: String, CaseIterable {
    case move = "Move", lasso = "Lasso", paint = "Paint", bend = "Bend", cut = "Cut", erase = "Erase", insert = "Add point", width = "Variable width", builder = "Shape builder"

    var icon: String {
        switch self {
        case .move: "cursorarrow"
        case .lasso: "lasso"
        case .paint: "drop"
        case .bend: "point.topleft.down.to.point.bottomright.curvepath"
        case .cut: "scissors"
        case .erase: "eraser"
        case .insert: "plus"
        case .width: "arrow.up.and.down"
        case .builder: "square.on.circle"
        }
    }
    var shortcut: String {
        switch self {
        case .move: "V"
        case .lasso: "Q"
        case .paint: "⇧B"
        case .bend: "B"
        case .cut: "X"
        case .erase: "⇧E"
        case .insert: "P"
        case .width, .builder: ""
        }
    }
}

final class VectorToolState: ObservableObject {
    var preserveSelectionOnEntry = false
    @Published var canChangeWidth = false
    @Published var tool = VectorTool.move
    @Published var layerID: UUID?
    @Published var position: CGPoint?
    @Published var mode: VectorMirroring?
    @Published var cornerRadius: CGFloat?
    @Published var count = 0
    var align: (AlignmentAction) -> Void = { _ in }
    var move: (Bool, CGFloat) -> Void = { _, _ in }
    var mirror: (VectorMirroring) -> Void = { _ in }
    var roundCorners: (CGFloat) -> Void = { _ in }
    var choose: (VectorTool) -> Void = { _ in }
    var selectAll: () -> Void = {}
    var deleteSelected: () -> Void = {}
    var finish: () -> Void = {}
    @Published var paint = LayerPaint("7554F8")
    @Published var diameter = 24.0
}

struct VectorToolShelf: View {
    @ObservedObject var state: VectorToolState
    var studio = false
    @State private var showPaint = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls(labels: true)
            controls(labels: false)
        }
        .padding(6)
        .background { ToolShelfSurface(cornerRadius: 11) }
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.14)))
        .shadow(color: .black.opacity(0.13), radius: 5, y: 2)
    }

    private var moreToolSelected: Bool { [.width, .builder, .insert].contains(state.tool) }

    private func controls(labels: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(studio ? [VectorTool.lasso, .paint, .bend, .insert] : [VectorTool.move, .lasso, .paint, .bend, .cut, .erase], id: \.self) { tool in
                Button { state.choose(tool) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: tool.icon)
                        if labels { Text(tool.rawValue) }
                    }
                    .padding(.horizontal, 8).frame(minWidth: 30, minHeight: 30)
                    .foregroundStyle(state.tool == tool ? Color.white : .primary)
                    .modifier(ShelfButtonBackground(selected: state.tool == tool))
                }
                .help(tool.rawValue + " (" + tool.shortcut + ")").accessibilityLabel(tool.rawValue)
            }
            if state.tool == .paint {
                Button { showPaint.toggle() } label: {
                    PaintChip(paint: state.paint).frame(width: 20, height: 20)
                        .frame(width: 30, height: 30)
                        .modifier(ShelfButtonBackground())
                }.accessibilityLabel("Region paint").popover(isPresented: $showPaint) {
                    PaintPanel(label: "Region paint", paint: state.paint, solidOnly: false) { state.paint = $0 }
                }
            } else if state.tool == .erase {
                Menu { ForEach([4, 8, 16, 24, 48, 96], id: \.self) { d in
                    Button("\(d) px") { state.diameter = Double(d) }
                } } label: {
                    HStack(spacing: 4) {
                        Text("\(Int(state.diameter)) px")
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .padding(.horizontal, 6).frame(height: 30)
                    .modifier(ShelfButtonBackground())
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().help("Eraser diameter")
            }
            Divider().frame(height: 19)
            Menu {
                Button("Variable width") { state.choose(.width) }.disabled(!state.canChangeWidth)
                Button("Shape builder") { state.choose(.builder) }
                Divider()
                Button("Add point (P)") { state.choose(.insert) }
                Button("Select all points", action: state.selectAll)
                Button("Delete selected points", action: state.deleteSelected).disabled(state.count == 0)
                Divider()
                Menu("Handle mirroring") {
                    ForEach(VectorMirroring.allCases, id: \.self) { mode in Button(mode.rawValue) { state.mirror(mode) } }
                }.disabled(state.count == 0)
                Button("Align points horizontally") { state.align(.vertical) }.disabled(state.count < 2)
                Button("Align points vertically") { state.align(.horizontal) }.disabled(state.count < 2)
            } label: {
                HStack(spacing: 4) {
                    if labels {
                        Text(moreToolSelected ? state.tool.rawValue : "More")
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    } else {
                        Image(systemName: "ellipsis")
                    }
                }
                .padding(.horizontal, 8).frame(minWidth: 30, minHeight: 30)
                .foregroundStyle(moreToolSelected ? Color.white : .primary)
                .modifier(ShelfButtonBackground(selected: moreToolSelected))
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel("More vector tools")
            Button(action: state.finish) {
                Image(systemName: "xmark").frame(width: 28, height: 30)
                    .modifier(ShelfButtonBackground())
            }.help("Finish editing (Esc)").accessibilityLabel("Finish editing")
        }
        .font(.system(size: 13, weight: .medium))
        .buttonStyle(.plain)
        .fixedSize()
    }
}
