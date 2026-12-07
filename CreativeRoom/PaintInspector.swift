import UniformTypeIdentifiers
import SwiftUI

struct PaintChip: View {
    let paint: LayerPaint
    private var gradientStops: [Gradient.Stop] {
        paint.sorted.map { Gradient.Stop(color: Color(nsColor: $0.color), location: $0.position) }
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        let alpha = paint.opacity ?? 1
        switch paint.kind {
        case .solid:
            if let stop = paint.stops.first {
                shape.fill(Color(nsColor: stop.color).opacity(alpha))
                    .background(.quaternary, in: shape)
                    .overlay(shape.strokeBorder(.primary.opacity(0.18)))
            }
        case .linear:
            let rad = paint.angle * .pi / 180
            let dx = cos(rad) * 0.5, dy = sin(rad) * 0.5
            shape.fill(LinearGradient(stops: gradientStops,
                                      startPoint: UnitPoint(x: 0.5 - dx, y: 0.5 - dy),
                                      endPoint: UnitPoint(x: 0.5 + dx, y: 0.5 + dy)))
                .opacity(alpha)
                .background(.quaternary, in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.18)))
        case .radial:
            shape.fill(RadialGradient(stops: gradientStops,
                                      center: UnitPoint(x: paint.centerX, y: paint.centerY),
                                      startRadius: 0, endRadius: 12))
                .opacity(alpha)
                .background(.quaternary, in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.18)))
        case .angular:
            shape.fill(AngularGradient(stops: gradientStops,
                                       center: UnitPoint(x: paint.centerX, y: paint.centerY),
                                       angle: .degrees(paint.angle)))
                .opacity(alpha)
                .background(.quaternary, in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.18)))
        case .diamond, .pattern, .image:
            Canvas { context, size in
                context.withCGContext { cg in
                    cg.setAlpha(alpha)
                    paint.draw(in: CGRect(origin: .zero, size: size), context: cg)
                }
            }.background(.quaternary)
                .clipShape(shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.18)))
        }
    }
}

/// Use a continuous native track. SwiftUI's stepped initializer also draws
/// one tick per step on macOS, even when there are a hundred steps.
struct InspectorSlider: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let increment: Double

    init(value: Binding<Double>, in bounds: ClosedRange<Double>, step: Double) {
        _value = value
        self.bounds = bounds
        increment = step
    }

    var body: some View {
        Slider(value: Binding(get: { value }, set: { newValue in
            let steps = ((newValue - bounds.lowerBound) / increment).rounded()
            value = min(bounds.upperBound, max(bounds.lowerBound, bounds.lowerBound + steps * increment))
        }), in: bounds)
    }
}

struct PaintRowActions {
    var select: (Bool) -> Void
    var copy: () -> CopiedPaint?
    var paste: (CopiedPaint) -> Void
}

struct FillStackInspector: View {
    let layer: Layer
    @Binding var rows: PaintRows?
    var focusCanvas: () -> Void = {}
    let apply: ([LayerPaint]) -> Void
    @State private var drag: RowDrag?

    private struct RowDrag: Equatable {
        let source: Int
        let target: Int
    }

    private let spacing: CGFloat = 6
    private let rowHeight: CGFloat = 26

    private func target(from index: Int, offset: CGFloat, count: Int) -> Int {
        let steps = Int((offset / (rowHeight + spacing)).rounded())
        return min(count - 1, max(0, index - steps))
    }

    private func move(_ paints: [LayerPaint], from source: Int, to target: Int) {
        guard source != target, paints.indices.contains(source), paints.indices.contains(target) else { return }
        var copy = paints
        let item = copy.remove(at: source)
        copy.insert(item, at: target)
        apply(copy)
        rows = PaintRows(layer: layer.id, source: .fill, index: target)
    }

    private func selectedIndices(at index: Int) -> IndexSet {
        guard let rows, rows.belongs(to: layer.id, .fill), rows.indices.contains(index) else { return [index] }
        return rows.indices.intersection(IndexSet(integersIn: layer.fillStack.indices))
    }

    private func actions(at index: Int, paints: [LayerPaint]) -> PaintRowActions {
        PaintRowActions(select: { extend in
            rows = .selecting(index, layer: layer.id, source: .fill, extending: extend, previous: rows)
        }, copy: {
            CopiedPaint(paints: selectedIndices(at: index).map { paints[$0] }, source: .fill)
        }, paste: { item in
            let indices = selectedIndices(at: index)
            guard let first = indices.first, let copy = item.replacing(indices, in: paints) else { return }
            apply(copy)
            var next = PaintRows(layer: layer.id, source: .fill, index: first)
            next.indices = IndexSet(integersIn: first..<(first + item.paints.count))
            rows = next
        })
    }

    var body: some View {
        let paints = layer.fillStack
        VStack(alignment: .leading, spacing: spacing) {
            HStack {
                Text(layer.kind == .pencil ? "Ink" : "Fill").font(.headline)
                Spacer()
                Button {
                    var overlay = LayerPaint("FFFFFF")
                    overlay.opacity = paints.isEmpty ? 1 : 0.5
                    apply(paints + [overlay])
                } label: { Image(systemName: "plus").frame(width: 24, height: 24) }
                .buttonStyle(.plain).accessibilityLabel("Add fill").disabled(paints.count >= 16)
            }
            ForEach(paints.indices.reversed(), id: \.self) { index in
                let rowActions = actions(at: index, paints: paints)
                let selected = rows?.belongs(to: layer.id, .fill) == true && rows?.indices.contains(index) == true
                HStack(spacing: 2) {
                    PaintInspector(label: index == 0 ? "Fill" : "Fill \(index+1)", paint: paints[index], showLabel: false, source: .fill, rowActions: rowActions, rowSelected: selected) { value in
                        var copy = paints; copy[index] = value; apply(copy)
                    }
                    Button {
                        var copy = paints
                        copy[index].hidden = copy[index].hidden == true ? nil : true
                        apply(copy)
                    } label: {
                        Image(systemName: paints[index].hidden == true ? "eye.slash" : "eye")
                            .frame(width: 22, height: 26).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel((paints[index].hidden == true ? "Show" : "Hide") + " fill " + String(index+1))
                        .help(paints[index].hidden == true ? "Show fill" : "Hide fill")
                    Button {
                        rows = nil
                        var copy = paints
                        copy.remove(at: index)
                        apply(copy)
                    } label: {
                        Image(systemName: "minus").frame(width: 27, height: rowHeight).contentShape(Rectangle())
                    }
                        .buttonStyle(.plain).accessibilityLabel("Remove fill \(index + 1)")
                }
                .background {
                    Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture {
                        rowActions.select(NSEvent.modifierFlags.contains(.shift))
                        focusCanvas()
                    }
                }
                .padding(.leading, FillDragHandle.gutter)
                .frame(height: rowHeight)
                .background {
                    FillDragHandle(canMove: paints.count > 1, select: { extend in
                        rowActions.select(extend)
                        focusCanvas()
                    }) { offset, finished in
                        let destination = target(from: index, offset: offset, count: paints.count)
                        if finished {
                            drag = nil
                            move(paints, from: index, to: destination)
                        } else {
                            drag = RowDrag(source: index, target: destination)
                        }
                    }
                }
                .background {
                    if selected { Rectangle().fill(Color.accentColor.opacity(0.19)).padding(.horizontal, -10) }
                }
                .opacity(drag?.source == index ? 0.55 : 1)
                .overlay(alignment: (drag?.target ?? index) > (drag?.source ?? index) ? .top : .bottom) {
                    if let drag, drag.target == index, drag.source != index {
                        Rectangle().fill(Color.accentColor).frame(height: 2).allowsHitTesting(false)
                    }
                }
                .contextMenu {
                    Button("Copy fill") { rowActions.copy()?.write() }
                    Button("Paste paint") {
                        if let item = CopiedPaint.read() { rowActions.paste(item) }
                    }.disabled(NSPasteboard.general.availableType(from: [CopiedPaint.type]) == nil)
                    Divider()
                    Button("Move forward") { move(paints, from: index, to: index+1) }.disabled(index == paints.count-1)
                    Button("Move backward") { move(paints, from: index, to: index-1) }.disabled(index == 0)
                }
                .padding(.leading, -FillDragHandle.gutter)
            }
        }.onChange(of: layer.id) { drag = nil }
    }
}

private struct FillDragHandle: NSViewRepresentable {
    static let gutter: CGFloat = 12
    let canMove: Bool
    let select: (Bool) -> Void
    let track: (CGFloat, Bool) -> Void

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {
        view.enabled = context.environment.isEnabled
        view.select = select
        view.canMove = canMove && view.enabled
        view.track = track
    }

    final class Handle: NSView {
        var select: ((Bool) -> Void)?
        var enabled = true
        private var dragging = false
        private var extend = false
        var track: ((CGFloat, Bool) -> Void)?
        var canMove = false {
            didSet {
                guard canMove != oldValue else { return }
                window?.invalidateCursorRects(for: self)
                syncTrackingArea()
                if !canMove { hovered = false }
            }
        }
        private var startY: CGFloat?
        private var area: NSTrackingArea?
        private var hovered = false {
            didSet { if hovered != oldValue { needsDisplay = true } }
        }

        // Track the entire row, including embedded AppKit fields. Only the
        // gutter takes clicks so editing the paint and its opacity works normally.
        private var grip: CGRect { CGRect(x: bounds.minX, y: bounds.minY, width: FillDragHandle.gutter, height: bounds.height) }

        override func hitTest(_ point: NSPoint) -> NSView? {
            enabled && grip.contains(convert(point, from: superview)) ? self : nil
        }
        private func syncTrackingArea() {
            if canMove {
                guard area == nil else { return }
                let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                          owner: self, userInfo: nil)
                addTrackingArea(next)
                area = next
            } else if let area {
                removeTrackingArea(area)
                self.area = nil
            }
        }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            syncTrackingArea()
            if canMove, let window { hovered = visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
        }
        override func mouseEntered(with event: NSEvent) { hovered = true }
        override func mouseExited(with event: NSEvent) { hovered = false }

        override func draw(_ dirtyRect: NSRect) {
            guard canMove && (hovered || dragging) else { return }
            NSColor.secondaryLabelColor.setFill()
            for dy in [-3, 0, 3] {
                let bar = CGRect(x: grip.midX - 3.5, y: grip.midY + CGFloat(dy) - 0.5, width: 7, height: 1)
                NSBezierPath(roundedRect: bar, xRadius: 0.5, yRadius: 0.5).fill()
            }
        }
        override func resetCursorRects() {
            super.resetCursorRects()
            if canMove { addCursorRect(grip, cursor: dragging ? .closedHand : .openHand) }
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(nil)
            startY = event.locationInWindow.y
            extend = event.modifierFlags.contains(.shift)
        }

        override func mouseDragged(with event: NSEvent) {
            guard canMove, let startY else { return }
            let offset = startY - event.locationInWindow.y
            if !dragging {
                guard abs(offset) >= 3 else { return }
                dragging = true
                NSCursor.closedHand.push()
            }
            track?(offset, false)
        }

        override func mouseUp(with event: NSEvent) {
            guard let startY else { return }
            let didDrag = dragging
            finish()
            if didDrag { track?(startY - event.locationInWindow.y, true) }
            else { select?(extend) }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { finish() }
            super.viewWillMove(toWindow: newWindow)
        }

        private func finish() {
            guard startY != nil else { return }
            startY = nil
            needsDisplay = true
            if dragging { dragging = false; NSCursor.pop() }
        }
    }
}

struct PaintInspector: View {
    let label: String
    let paint: LayerPaint
    var solidOnly = false
    var showLabel = true
    var showOpacity = false
    var source: CopiedPaint.Source?
    var rowActions: PaintRowActions?
    var rowSelected = false
    let apply: (LayerPaint) -> Void
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showLabel { fieldCaption(label) }
            HStack(spacing:0) {
                HStack(spacing: 4) {
                    Button {
                        let extend = NSEvent.modifierFlags.contains(.shift)
                        rowActions?.select(extend)
                        if !extend || rowActions == nil { open.toggle() }
                    } label: {
                        PaintChip(paint:paint).frame(width:18,height:18)
                            .padding(.leading, 5).padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Edit " + label)
                    Group {
                    if paint.kind == .solid {
                        InlineHexField(label: label, value: paint.stops.first?.hex ?? "000000") { hex in
                            guard !paint.stops.isEmpty else { return }
                            var next = paint
                            next.colorVariable = nil
                            next.stops[0].hex = hex
                            apply(next)
                        }
                    } else {
                        Text(paint.kind.rawValue).font(.system(size: 12.5)).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    }.modifier(VariableAccessory(number: nil, paint: source == nil ? nil : paint, change: apply))
                }.frame(maxWidth:.infinity)
                    .popover(isPresented:$open,arrowEdge:.leading) {
                        PaintPanel(label:label,paint:paint,solidOnly:solidOnly) { value in
                            var next = value
                            next.detachChangedNumbers(from: paint)
                            if next != paint { next.colorVariable = nil }
                            apply(next)
                        }
                    }
                if !solidOnly || showOpacity {
                    Rectangle().fill(Color(nsColor:.separatorColor)).frame(width:1).padding(.vertical,1)
                    PaintPercentage(label:label,value:(paint.opacity ?? 1)*100) { percent in
                        var copy = paint; copy.opacity = percent/100; copy.colorVariable = nil
                        copy.detachChangedNumbers(from: paint)
                        apply(copy)
                    }.modifier(NestedNumberAccessory(owner: paint, key: "Opacity", range: 0...100, apply: apply))
                }
            }.frame(height:26).background(.primary.opacity(0.075),in:RoundedRectangle(cornerRadius:5))
             .overlay { if rowSelected { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 1).allowsHitTesting(false) } }
             .opacity(paint.hidden == true ? 0.62 : 1)

        }
    }
}

private struct InlineHexField: NSViewRepresentable {
    let label: String
    let value: String
    let apply: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = HexTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12.5)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.input = self
        let accessLabel = label + " hex"
        if field.accessibilityLabel() != accessLabel { field.setAccessibilityLabel(accessLabel) }
        if field.currentEditor() == nil && field.stringValue != value { field.stringValue = value }
    }

    final class HexTextField: NSTextField {
        override func mouseDown(with event: NSEvent) {
            // Once active, the shared field editor handles clicks within the text itself.
            selectText(nil)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var input: InlineHexField
        init(_ input: InlineHexField) { self.input = input }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let hex = normalizedPaintHex(field.stringValue) ?? input.value
            field.stringValue = hex
            if hex != input.value { input.apply(hex) }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                textView.string = input.value
                control.window?.makeFirstResponder(nil)
                return true
            }
            return false
        }
    }
}

private struct PaintPercentage: View {
    let label: String
    let value: Double
    let apply: (Double)->Void
    @State private var draft = ""
    @FocusState private var editing: Bool
    init(label: String, value: Double, apply: @escaping (Double) -> Void) {
        self.label = label
        self.value = value
        self.apply = apply
        _draft = State(initialValue: Self.format(value))
    }
    private static func format(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0)))
    }
    private func commit() {
        let raw = draft.replacingOccurrences(of:"%",with:"").trimmingCharacters(in:.whitespaces)
        if let n = try? Double(raw,format:.number), n.isFinite {
            let bounded = min(100,max(0,n.rounded()))
            if bounded != value { apply(bounded) }
            draft = bounded.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
        } else { draft = Self.format(value) }
    }
    var body: some View {
        HStack(spacing:6) {
            Text("100").hidden().accessibilityHidden(true).overlay {
                TextField("Opacity",text:$draft).textFieldStyle(.plain).multilineTextAlignment(.center)
                    .focused($editing).accessibilityLabel(label + " opacity").onSubmit { editing = false }
            }
            ZStack(alignment:.leading) {
                Text("%").foregroundStyle(.secondary).allowsHitTesting(false)
                NumericDrag(value:value,range:0...100,apply:apply)
            }.frame(width:17,height:26).pointerStyle(.columnResize).help("Drag to change opacity. Hold Option for finer control.")
        }.modifier(InlineNumberVariable()).font(.system(size:12.5).monospacedDigit()).padding(.leading,6)
        .onChange(of:value) { if !editing { draft = Self.format(value) } }
        .onChange(of:editing) { _, active in if !active { commit() } }
    }
}

struct PaintPanel: View {
    @Environment(\.beginImageCrop) private var beginImageCrop
    @Environment(\.dismiss) private var dismiss
    let label: String
    let paint: LayerPaint
    let solidOnly: Bool
    let apply: (LayerPaint) -> Void
    @State private var selected: UUID?
    // Simple color fields also use this panel. Keep identity stable while the parent stores just hex.
    private var index: Int { paint.stops.firstIndex { $0.id == selected } ?? 0 }
    private func change(_ update: (inout LayerPaint) -> Void) { var copy = paint; update(&copy); apply(copy) }
    private func value<T>(_ key: WritableKeyPath<LayerPaint,T>) -> Binding<T> {
        Binding(get: { paint[keyPath: key] }, set: { value in change { $0[keyPath: key] = value } })
    }
    private func setStop(_ update: (inout ColorStop) -> Void) {
        change { if $0.stops.indices.contains(index) { update(&$0.stops[index]) } }
    }

    @FocusState private var stopFocus: StopFieldKey?
    @State private var showStopColor = false
    @State private var geometryOpen = false
    private var gradient: Bool { paint.isGradient }
    @State private var imageError: String?
    private func chooseKind(_ kind: PaintKind) {
        if kind == .image {
            chooseImage()
            return
        }
        change { $0.kind = kind; $0.adjustments = nil; $0.imageData = nil; $0.originalImageData = nil; $0.stretchImage = nil; $0.imagePlacement = nil }
        selected = paint.stops.first?.id
    }
    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            guard let image = NSImage(data: data), image.isValid, image.size.width > 0, image.size.height > 0
            else { throw CocoaError(.fileReadCorruptFile) }
            change {
                $0.kind = .image
                $0.imageData = data
                $0.originalImageData = nil
                $0.stretchImage = nil
                $0.imagePlacement = nil
            }
        } catch { imageError = error.localizedDescription }
    }
    private func updateStop(_ id: UUID, _ edit: (inout ColorStop) -> Void) {
        change { p in if let i = p.stops.firstIndex(where: { $0.id == id }) { edit(&p.stops[i]) } }
    }
    private func removeStop(_ id: UUID) {
        guard paint.stops.count > 2 else { return }
        if paint.stops[index].id == id, let i = paint.sorted.firstIndex(where: { $0.id == id }) {
            selected = paint.sorted[i == 0 ? 1 : i - 1].id
        }
        change { $0.stops.removeAll { $0.id == id } }
    }
    private func add(at position: Double) {
        guard paint.stops.count < 12 else { return }
        let new = paint.interpolatedStop(at: (position * 100).rounded() / 100)
        change { $0.stops.append(new) }
        selected = new.id
    }
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let screenHeight = NSApp.keyWindow?.screen?.visibleFrame.height ?? NSScreen.main?.visibleFrame.height ?? 800
        ScrollView(.vertical) {
            controls
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: paint.kind == .image ? 298 : 264, height: min(contentHeight > 0 ? contentHeight : 240, screenHeight - 56))
        .alert("Couldn’t open image", isPresented: Binding(get: { imageError != nil }, set: { if !$0 { imageError = nil } })) {
            Button("OK") { imageError = nil }
        } message: { Text(imageError ?? "") }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 9) {
            if solidOnly { Text(label).font(.headline) }
            else {
                HStack(spacing: 4) {
                    typeButton(.solid, "Solid", "square.fill")
                    typeButton(.linear, "Gradient", "circle.lefthalf.filled")
                    typeButton(.pattern, "Texture", "square.grid.3x3")
                    typeButton(.image, "Image", "photo")
                }
                Divider()
            }
            if gradient {
                gradientControls
            } else if paint.kind == .pattern {
                HStack {
                    PaintChip(paint: paint).frame(width: 58, height: 32)
                    Picker("Texture", selection: value(\.tile)) {
                        ForEach(PatternTile.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden()
                }
                slider("Tile size", value: value(\.pitch), range: 2...80)
                Picker("Color", selection: Binding(get: { paint.stops[index].id }, set: { selected = $0 })) {
                    ForEach(Array(paint.sorted.enumerated()), id: \.element.id) { i, stop in
                        Text(i == 0 ? "Base" : i == paint.stops.count - 1 ? "Pattern" : "\(Int(stop.position*100))%").tag(stop.id)
                    }
                }.labelsHidden()
            }
            if paint.kind == .image, let source = paint.originalImageData ?? paint.imageData {
                if let image = paint.renderedImage {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 385).frame(maxWidth: .infinity)
                        .background(TransparencyGrid()).clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Image preview")
                }
                HStack {
                    if let beginImageCrop {
                        Button { dismiss(); beginImageCrop() } label: { Label("Crop", systemImage: "crop") }
                    }
                    Button("Replace image…", action: chooseImage)
                }
                Divider()
                ForEach(ImageAdjustments.controls, id: \.0) { title, key in
                    HStack {
                        Text(title).font(.caption).frame(width: 76, alignment: .leading)
                        let amount = (paint.adjustments ?? ImageAdjustments())[keyPath: key]
                        InspectorSlider(value: Binding(get: { amount }, set: { value in
                            change { fill in
                                var adjustments = fill.adjustments ?? ImageAdjustments()
                                adjustments[keyPath: key] = value
                                fill.adjustments = adjustments == ImageAdjustments() ? nil : adjustments
                            }
                        }), in: -1...1, step: 0.01).accessibilityLabel(title)
                        Text(amount.formatted(.percent.precision(.fractionLength(0)))).font(.caption.monospacedDigit())
                            .frame(width: 38, alignment: .trailing)
                    }
                }
                Button("Reset adjustments") { change { $0.adjustments = nil } }.disabled(paint.adjustments == nil)
                Divider()
                BackgroundRemovalControls(source: source, hasOriginal: paint.originalImageData != nil) { result in
                    change {
                        $0.originalImageData = result == nil ? nil : source
                        $0.imageData = result ?? source
                    }
                }.id(source)
            } else if !gradient, let stop = paint.stops.indices.contains(index) ? paint.stops[index] : nil {
                Spectrum(hex: stop.hex) { hex in setStop { $0.hex = hex } }
                if !solidOnly {
                    let alpha = paint.kind == .solid ? stop.alpha * (paint.opacity ?? 1) : stop.alpha
                    let title = "Color opacity"
                    HStack {
                        Text(title).font(.callout).foregroundStyle(.secondary)
                        InspectorSlider(value: Binding(get: { alpha }, set: setAlpha), in: 0...1, step: 0.01).accessibilityLabel(title)
                        percent(title, alpha, setAlpha)
                    }
                }
            }
            if !solidOnly {
                Divider()
                DisclosureGroup("Fill settings", isExpanded: $geometryOpen) {
                    VStack(spacing: 9) {
                        Picker("Blend", selection: Binding(get: { paint.blend ?? .normal }, set: { mode in change { $0.blend = mode } })) {
                            ForEach(PaintBlend.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        if paint.kind != .solid {
                            slider("Fill %", value: Binding(get: { (paint.opacity ?? 1)*100 }, set: { v in change { $0.opacity = v/100 } }), range: 0...100)
                        }
                    }.padding(.top, 8)
                }
            }
        }
    }
    private func typeButton(_ kind: PaintKind, _ name: String, _ icon: String) -> some View {
        let active = (gradient ? PaintKind.linear : paint.kind) == kind
        return Button {
            if !active { chooseKind(kind); showStopColor = false }
        } label: {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .frame(width: 29, height: 26)
                .background(active ? Color.primary.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(name).accessibilityLabel(name)
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var gradientControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Gradient type", selection: Binding(get: { paint.kind }, set: chooseKind)) {
                    ForEach([PaintKind.linear, .radial, .angular, .diamond], id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize().controlSize(.small)
                Spacer()
                iconButton("Reverse gradient", "arrow.left.arrow.right") {
                    change { p in for i in p.stops.indices { p.stops[i].position = 1 - p.stops[i].position } }
                }
            }
            StopRamp(stops: paint.sorted, selected: paint.stops[index].id, select: { selected = $0 },
                     move: { id, x in updateStop(id) { $0.position = (x * 100).rounded() / 100 } }, add: add)
            HStack {
                Text("Stops").font(.callout.weight(.semibold))
                Spacer()
                iconButton("Add stop", "plus") {
                    let sorted = paint.sorted
                    if let pair = zip(sorted, sorted.dropFirst()).max(by: { $0.1.position-$0.0.position < $1.1.position-$1.0.position }) {
                        add(at: (pair.0.position+pair.1.position)/2)
                    }
                }.disabled(paint.stops.count >= 12)
            }
            VStack(spacing: 1) {
                ForEach(paint.sorted) { stop in
                    let active = paint.stops[index].id == stop.id
                    HStack(spacing: 4) {
                        stopField(stop.id, .position, Self.percentage(stop.position)) { input in
                            if let x = Self.unit(input) { updateStop(stop.id) { $0.position = x } }
                        }.frame(width: 45)
                        HStack(spacing: 3) {
                            Button {
                                showStopColor = !active || !showStopColor
                                selected = stop.id
                            } label: {
                                StopSwatch(stop: stop).frame(width: 16, height: 16)
                                    .padding(3).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("Choose stop color").help("Choose stop color")
                            stopField(stop.id, .hex, stop.hex) { input in
                                if let hex = normalizedPaintHex(input) { updateStop(stop.id) { $0.hex = hex } }
                            }
                        }
                        stopField(stop.id, .opacity, Self.percentage(stop.alpha)) { input in
                            if let x = Self.unit(input) { updateStop(stop.id) { $0.alpha = x } }
                        }.frame(width: 45)
                        iconButton("Remove stop", "minus") { removeStop(stop.id) }.disabled(paint.stops.count <= 2)
                    }
                    .font(.system(size: 11).monospacedDigit()).padding(2)
                    .background {
                        RoundedRectangle(cornerRadius: 5).fill(active ? Color.accentColor.opacity(0.22) : .clear)
                            .contentShape(Rectangle()).onTapGesture { selected = stop.id; stopFocus = nil }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Stop at " + Self.percentage(stop.position))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            if showStopColor {
                let stop = paint.stops[index]
                Spectrum(hex: stop.hex) { hex in updateStop(stop.id) { $0.hex = hex } }.id(stop.id)
            }
        }
        .onChange(of: stopFocus) { _, field in
            if let field { selected = field.id }
        }
        .onChange(of: selected) { _, id in
            if stopFocus?.id != id { stopFocus = nil }
        }
    }

    private func stopField(_ id: UUID, _ part: StopFieldKey.Part, _ value: String, commit: @escaping (String) -> Void) -> some View {
        StopValueField(key: StopFieldKey(id: id, part: part), value: value, focus: $stopFocus, commit: commit)
    }

    private func iconButton(_ label: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 23, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
    private static func percentage(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
    private static func unit(_ s: String) -> Double? {
        guard let n = Double(s.trimmingCharacters(in: CharacterSet(charactersIn: "% ").union(.whitespacesAndNewlines))), n.isFinite else { return nil }
        return min(1, max(0, n.rounded() / 100))
    }
    private func setAlpha(_ value: Double) {
        change { p in
            p.stops[index].alpha = value
            if p.kind == .solid { p.opacity = 1 }
        }
    }
    private func percent(_ title: String, _ value: Double, _ apply: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 2) {
            StringField(label: "", value: String(Int((value*100).rounded()))) { input in
                if let n = Double(input), n.isFinite { apply(max(0, min(1, n.rounded()/100))) }
            }.accessibilityLabel(title).frame(width: 48)
            Text("%").foregroundStyle(.secondary)
        }
    }
    private func slider(_ name: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        let percentage = range.upperBound <= 3
        return HStack {
            Text(name).font(.caption).frame(width: 48, alignment: .leading)
            InspectorSlider(value: value, in: range, step: percentage ? 0.01 : 1).accessibilityLabel(name)
            Text(percentage ? value.wrappedValue.formatted(.percent.precision(.fractionLength(0))) : value.wrappedValue.formatted(.number.precision(.fractionLength(0))))
                .font(.caption.monospacedDigit()).frame(width: 31, alignment: .trailing)
        }
    }
}

private struct StopFieldKey: Hashable {
    enum Part: String { case position = "Stop position", hex = "Stop hex", opacity = "Stop opacity" }
    let id: UUID
    let part: Part
}

private struct StopValueField: View {
    let key: StopFieldKey
    let value: String
    let focus: FocusState<StopFieldKey?>.Binding
    let commit: (String) -> Void
    @State private var draft = ""

    private var editing: Bool { focus.wrappedValue == key }
    var body: some View {
        TextField(key.part.rawValue, text: $draft).labelsHidden().textFieldStyle(.plain)
            .focused(focus, equals: key)
            .onSubmit { focus.wrappedValue = nil }
            .padding(.horizontal, 6).frame(height: 25)
            .background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 4))
            .overlay { if editing { RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor).allowsHitTesting(false) } }
            .onAppear { draft = value }
            .onChange(of: value) { draft = value }
            .onChange(of: editing) { _, active in
                if !active && draft != value {
                    let input = draft; draft = value; commit(input)
                }
            }
    }
}

func normalizedPaintHex(_ input: String) -> String? {
    var code = input.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.newlines)).uppercased()
    if code.count == 3 { code = code.map { String(repeating: $0, count: 2) }.joined() }
    return code.count == 6 && code.allSatisfy(\.isHexDigit) ? code : nil
}

private struct TransparencyGrid: View {
    var body: some View {
        Canvas { context, size in
            let tile = 4
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.83)))
            for y in stride(from: 0, to: Int(ceil(size.height)), by: tile) {
                for x in stride(from: (y / tile % 2) * tile, to: Int(ceil(size.width)), by: 2 * tile) {
                    context.fill(Path(CGRect(x: x, y: y, width: tile, height: tile)), with: .color(Color(white: 0.61)))
                }
            }
        }.accessibilityHidden(true)
    }
}

private struct StopSwatch: View {
    let stop: ColorStop
    var body: some View {
        TransparencyGrid().overlay(Color(nsColor: stop.color))
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.17)))
    }
}

private struct StopPin: View {
    let stop: ColorStop
    let selected: Bool
    var body: some View {
        let backing = selected ? Color.accentColor : Color(nsColor: .darkGray)
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 4).fill(backing)
                .frame(width: 20, height: 19).overlay(StopSwatch(stop: stop).frame(width: 12, height: 12))
            Path { p in
                p.move(to: .zero); p.addLine(to: CGPoint(x: 9, y: 0)); p.addLine(to: CGPoint(x: 4.5, y: 5)); p.closeSubpath()
            }.fill(backing).frame(width: 9, height: 5)
        }.shadow(color: .black.opacity(0.2), radius: 0.7, y: 0.5)
    }
}

private struct StopRamp: View {
    let stops: [ColorStop]
    let selected: UUID
    var select: (UUID) -> Void
    var move: (UUID, Double) -> Void
    var add: (Double) -> Void
    @State private var dragging: UUID?
    @State private var started = false
    @State private var initialPosition = 0.0

    var body: some View {
        GeometryReader { geo in
            let inset = 11.0
            let width = max(1, geo.size.width - 2*inset)
            ZStack(alignment: .topLeading) {
                LinearGradient(stops: stops.map { .init(color: Color(nsColor: $0.color), location: $0.position) },
                               startPoint: .leading, endPoint: .trailing)
                    .background(TransparencyGrid()).clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.14)))
                    .frame(width: width, height: 24).offset(x: inset, y: 20)
                ForEach(stops) { stop in
                    StopPin(stop: stop, selected: stop.id == selected)
                        .position(x: inset + width * stop.position, y: 12)
                        .zIndex(stop.id == selected ? 1 : 0)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Stop at \(Int((stop.position*100).rounded())) percent")
                        .accessibilityAddTraits(stop.id == selected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { select(stop.id) }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                if !started {
                    started = true
                    let x = event.startLocation.x
                    let candidates = stops.filter { abs(inset+width*$0.position-x) <= 11 }
                    dragging = candidates.first { $0.id == selected && abs(inset+width*$0.position-x) < 1 }?.id ?? candidates.min {
                        abs(inset+width*$0.position-x) < abs(inset+width*$1.position-x)
                    }?.id
                    if let dragging, let stop = stops.first(where: { $0.id == dragging }) {
                        initialPosition = stop.position
                        select(dragging)
                    }
                }
                if let dragging, abs(event.translation.width) >= 1 {
                    move(dragging, max(0, min(1, initialPosition + event.translation.width / width)))
                }
            }.onEnded { event in
                if dragging == nil { add(max(0, min(1, (event.location.x-inset)/width))) }
                dragging = nil
                started = false
            })
        }.frame(height: 45).help("Click to add a color stop. Drag a stop to move it.")
    }
}

private struct Spectrum: View {
    let hex: String
    let apply: (String) -> Void
    @State private var hue = 0.0
    @State private var saturation = 1.0
    @State private var brightness = 1.0
    @State private var lastEmitted = ""
    private func read() {
        let c = NSColor(hex: hex).usingColorSpace(.sRGB)!
        if c.saturationComponent > 0.001 { hue = c.hueComponent }
        saturation = c.saturationComponent; brightness = c.brightnessComponent
    }
    private func send() {
        let c = NSColor(calibratedHue: hue, saturation: saturation, brightness: brightness, alpha: 1)
        lastEmitted = c.hex
        apply(c.hex)
    }
    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Color(hue: hue, saturation: 1, brightness: 1)
                    LinearGradient(colors: [.white,.white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.black.opacity(0),.black], startPoint: .top, endPoint: .bottom)
                    Circle().stroke(.white, lineWidth: 2).shadow(radius: 1)
                        .frame(width: 11,height: 11).position(x: saturation*geo.size.width, y: (1-brightness)*geo.size.height)
                }.clipShape(RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    saturation = min(1,max(0,drag.location.x/geo.size.width))
                    brightness = min(1,max(0,1-drag.location.y/geo.size.height)); send()
                })
            }.frame(height: 106)
            GeometryReader { geo in
                LinearGradient(colors: (0...12).map { Color(hue: Double($0)/12, saturation: 1, brightness: 1) },
                               startPoint: .leading, endPoint: .trailing)
                    .clipShape(Capsule()).overlay(alignment: .leading) {
                        Circle().stroke(.white,lineWidth: 2).frame(width: 12,height: 12).offset(x: hue*(geo.size.width-12))
                    }.gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                        hue = min(1,max(0,drag.location.x/geo.size.width)); send()
                    })
            }.frame(height: 12)
            HStack(alignment:.bottom) {
                StringField(label: "Hex", value: hex) { input in
                    if let code = normalizedPaintHex(input) { apply(code) }
                }
                ScreenSamplerButton { apply($0.hex) }
            }
        }.onAppear { read() }.onChange(of: hex) { if hex != lastEmitted { read() } }
    }
}

struct EffectsInspector: View {
    let effects: [LayerEffect]
    var selectEffect: (UUID?) -> Void = { _ in }
    let apply: ([LayerEffect]) -> Void
    @State private var editing: UUID?
    @State private var dropTarget: UUID?
    @State private var gallery = false
    private func move(_ id: UUID, to destination: Int) {
        guard let i = effects.firstIndex(where: { $0.id == id }), effects.indices.contains(destination), i != destination else { return }
        var list = effects
        list.insert(list.remove(at: i), at: destination)
        apply(list)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Effects").font(.headline)
                Spacer()
                Menu {
                    Button("Shader effects…") { gallery = true }
                    Divider()
                    ForEach(EffectKind.allCases.filter { $0 != .shader }, id: \.self) { kind in
                        Button(kind.rawValue) {
                            var item = LayerEffect(kind: kind)
                            if kind == .glass { item.optics = GlassOptics() }
                            if kind == .grain { item.noiseMode = .mono; item.noiseDensity = 0.5; item.scale = 1 }
                            apply(effects + [item])
                            editing = item.id
                        }.disabled(kind == .glass && effects.contains(where: { $0.kind == .glass }))
                    }
                } label: { Image(systemName: "plus") }.menuIndicator(.hidden).fixedSize().accessibilityLabel("Add effect")
                    .popover(isPresented:$gallery,arrowEdge:.leading) {
                        ShaderGallery { preset in
                            let item = LayerEffect(kind:.shader,shader:ShaderSettings(preset))
                            gallery = false
                            apply(effects + [item])
                            editing = item.id
                            selectEffect(item.id)
                        }
                    }
            }
            ForEach(effects.reversed()) { item in
                HStack {
                    Button { editing = item.id; selectEffect(item.kind == .shader ? item.id : nil) } label: { Label(item.shader?.preset.rawValue ?? item.kind.rawValue, systemImage: item.kind == .shader ? "sparkles" : "slider.horizontal.3") }
                        .buttonStyle(.plain).popover(isPresented: Binding(get: { editing == item.id }, set: { if !$0 { editing = nil } })) {
                            if item.kind == .shader, let shader = item.shader {
                                ShaderControls(settings:shader) { settings in
                                    var next = item; next.shader = settings
                                    apply(effects.map { $0.id == next.id ? next : $0 })
                                }
                            } else {
                                EffectControls(item: item) { value in
                                    var next = value
                                    next.detachChangedNumbers(from: item)
                                    apply(effects.map { $0.id == next.id ? next : $0 })
                                }
                            }
                        }
                    Spacer()
                    Button { var next = item; next.enabled.toggle(); apply(effects.map { $0.id == next.id ? next : $0 }) }
                        label: { Image(systemName: item.enabled ? "eye" : "eye.slash").frame(width: 24, height: 26).contentShape(Rectangle()) }.buttonStyle(.plain).help("Toggle effect")
                    Button { apply(effects.filter { $0.id != item.id }) } label: { Image(systemName: "minus").frame(width: 24, height: 26).contentShape(Rectangle()) }.buttonStyle(.plain).help("Remove effect")
                }.font(.callout)
                .padding(.leading, FillDragHandle.gutter)
                .frame(height: 26)
                .background {
                    FillDragHandle(canMove: effects.count > 1, select: { _ in }) { offset, finished in
                        guard let i = effects.firstIndex(where: { $0.id == item.id }) else { return }
                        let target = max(0, min(effects.count-1, i-Int((offset / 34).rounded())))
                        if finished { dropTarget = nil; move(item.id, to: target) }
                        else { dropTarget = target == i ? nil : effects[target].id }
                    }
                }
                .overlay(alignment: .bottom) {
                    if dropTarget == item.id { Rectangle().fill(Color.accentColor).frame(height: 2).allowsHitTesting(false) }
                }
                .contextMenu {
                    if let i = effects.firstIndex(where: { $0.id == item.id }) {
                        Button("Move up") { move(item.id, to: i+1) }.disabled(i+1 == effects.count)
                        Button("Move down") { move(item.id, to: i-1) }.disabled(i == 0)
                    }
                }.padding(.leading, -FillDragHandle.gutter)
            }
        }
    }
}

private struct EffectControls: View {
    let item: LayerEffect
    let apply: (LayerEffect) -> Void
    private func metric(_ title: String, _ key: WritableKeyPath<LayerEffect,Double>, _ range: ClosedRange<Double>) -> some View {
        let isPercent = key == \.opacity || key == \.densityValue || key == \.secondAlpha
        let size = key == \.scale || key == \.verticalSize
        let step = size ? 0.1 : 1.0
        let factor = isPercent ? 100.0 : 1.0
        let bounds = (range.lowerBound * factor)...(range.upperBound * factor)
        let shown = item[keyPath: key] * factor
        func set(_ value: Double) {
            var next = item
            if key == \.scale && next.scaleY == nil { next.scaleY = next.scale }
            if key == \.opacity && next.noiseMode == .duo && next.secondOpacity == nil { next.secondOpacity = next.opacity }
            next[keyPath: key] = min(bounds.upperBound, max(bounds.lowerBound, (value / step).rounded() * step)) / factor
            apply(next)
        }
        return HStack {
            Text(isPercent ? title + " %" : title).frame(width: 54, alignment: .leading)
            InspectorSlider(value: Binding(get: { shown }, set: set), in: bounds, step: step)
            StringField(label: "", value: shown.formatted(.number.grouping(.never).precision(.fractionLength(0...(size ? 1 : 0))))) { raw in
                if let value = try? Double(raw, format: .number), value.isFinite { set(value) }
            }.frame(width: 70).modifier(NestedNumberAccessory(owner: item, key: title, range: bounds, apply: apply))
        }
    }
    private func glassMetric(_ title: String, _ key: WritableKeyPath<GlassOptics, Double>, _ range: ClosedRange<Double> = GlassOptics.strengthRange) -> some View {
        let value = item.resolvedGlass[keyPath: key]
        func set(_ v: Double) {
            guard v.isFinite else { return }
            var next = item, optics = item.resolvedGlass
            optics[keyPath: key] = min(range.upperBound,max(range.lowerBound,v.rounded()))
            next.optics = optics; apply(next)
        }
        return HStack {
            Text(title).frame(width: 78, alignment: .leading)
            if range == GlassOptics.distanceRange {
                // Reserve track space for fine adjustments near zero.
                Slider(value: Binding(get: { sqrt(value / range.upperBound) },
                                      set: { set($0 * $0 * range.upperBound) }), in: 0...1)
                    .accessibilityLabel(title)
                    .accessibilityValue(String(Int(value.rounded())))
            } else {
                InspectorSlider(value: Binding(get: { value }, set: set), in: range, step: 1)
                    .accessibilityLabel(title)
            }
            StringField(label: "", value: String(Int(value.rounded()))) {
                if let v = try? Double($0, format: .number) { set(v) }
            }.frame(width: 70).modifier(NestedNumberAccessory(owner: item, key: title, range: range, apply: apply))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.kind.rawValue).font(.headline)
            if item.kind != .grain && item.kind != .glass { metric("Radius", \.radius, item.kind.radiusRange) }
            if item.kind == .inner || item.kind == .drop {
                metric("X", \.x, -100...100)
                metric("Y", \.y, -100...100)
                metric("Spread", \.spread, -50...50)
                PaintInspector(label: "Color", paint: LayerPaint(item.hex), solidOnly: true) { paint in
                    var next = item; next.hex = paint.stops[0].hex; apply(next)
                }
            }
            if item.kind == .grain {
                Picker("Colors", selection: Binding(get: { item.noiseMode }, set: { mode in
                    var next = item; next.noiseMode = mode; apply(next)
                })) {
                    if item.noiseMode == nil { Text("Grayscale").tag(nil as NoiseMode?) }
                    ForEach(NoiseMode.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }
                metric("Density", \.densityValue, 0...1)
                if item.noiseMode == .mono || item.noiseMode == .duo {
                    PaintInspector(label: item.noiseMode == .duo ? "Color 1" : "Color", paint: LayerPaint(item.hex), solidOnly: true) { paint in
                        var next = item; next.hex = paint.stops[0].hex; apply(next)
                    }
                }
            }
            if [.inner,.drop,.grain].contains(item.kind) { metric("Opacity", \.opacity, 0...1) }
            if item.kind == .glass {
                glassMetric("Light angle °", \.angle, -180...180)
                glassMetric("Intensity %", \.intensity)
                Divider()
                glassMetric("Refraction", \.refraction)
                glassMetric("Depth px", \.depth, GlassOptics.distanceRange)
                glassMetric("Dispersion", \.dispersion)
                glassMetric("Frost px", \.frost, GlassOptics.distanceRange)
                glassMetric("Splay", \.splay)
                if let opacity = item.tintOpacity {
                    HStack {
                        Text("Fill group opacity")
                        InspectorSlider(value: Binding(get: { opacity }, set: { value in
                            var next = item; next.tintOpacity = value; apply(next)
                        }), in: 0...1, step: 0.01)
                        Text(opacity.formatted(.percent)).monospacedDigit()
                    }
                }

            }
            if item.kind == .grain && item.noiseMode == .duo {
                PaintInspector(label: "Color 2", paint: LayerPaint(item.secondHex ?? "FFFFFF"), solidOnly: true) { paint in
                    var next = item; next.secondHex = paint.stops[0].hex; apply(next)
                }
                metric("Opacity 2", \.secondAlpha, 0...1)
            }
            if item.kind == .grain || item.kind == .texture {
                metric("Size X", \.scale, 0.2...20)
                metric("Size Y", \.verticalSize, 0.2...20)
            }
            if item.kind == .texture {
                Toggle("Clip to shape", isOn: Binding(get: { item.clipToShape ?? false }, set: { value in
                    var next = item; next.clipToShape = value; apply(next)
                }))
            }
        }.padding(16).frame(width: item.kind == .glass ? 310 : 270)
    }
}

extension LayerEffect {
    var densityValue: Double { get { noiseDensity ?? 1 } set { noiseDensity = newValue } }
    var verticalSize: Double { get { scaleY ?? scale } set { scaleY = newValue } }
    var secondAlpha: Double { get { secondOpacity ?? opacity } set { secondOpacity = newValue } }
}

struct ScreenSamplerButton: View {
    let choose: (NSColor) -> Void
    var body: some View {
        Button { NSColorSampler().show { if let color = $0 { choose(color) } } } label: {
            Image(systemName:"eyedropper").font(.system(size:13, weight:.medium))
                .frame(width:30, height:26).background(.quaternary, in:RoundedRectangle(cornerRadius:5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help("Sample color from screen").accessibilityLabel("Sample color from screen")
    }
}
