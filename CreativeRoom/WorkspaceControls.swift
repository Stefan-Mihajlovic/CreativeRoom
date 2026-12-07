import SwiftUI

struct ToolShelfSurface: View {
    var cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(reduceTransparency ? 1 : 0.92))
    }
}

struct ShelfButtonBackground: ViewModifier {
    var selected = false
    var cornerRadius: CGFloat = 5
    @State private var hovered = false
    @AppStorage(StudioTheme.preference) private var theme = StudioTheme.device
    private var selectionColor: Color { theme.optiFlowzAccent ?? Color(nsColor: NSColor(hex: "7955E5")) }

    func body(content: Content) -> some View {
        content
            .background(selected ? selectionColor : Color.white.opacity(hovered ? 0.14 : 0),
                        in: RoundedRectangle(cornerRadius: cornerRadius))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct ToolShelf: View {

    @AppStorage(StudioTheme.preference) private var theme = StudioTheme.device
    var vectorWorkspace = false
    let tool: Tool
    let activate: (Tool) -> Void
    var commentOnly = false
    var vectorActions: VectorStudioActions?
    var vectorState: VectorToolState?
    @State private var pointer = Tool.select
    @State private var region = Tool.frame
    @State private var shape = Tool.rectangle
    @State private var drawing = Tool.pen
    @State private var expanded: String?
    @State private var hovered: Tool?
    private let shapes: [Tool] = [.rectangle, .ellipse, .line, .arrow, .polygon, .star]

    var body: some View {
        Group {
            if vectorWorkspace && !commentOnly, let vectorActions, let vectorState {
                VectorStudioShelf(tool: tool, activate: activate, actions: vectorActions, state: vectorState)
            } else { HStack(spacing: 3) {
            if commentOnly { toolButton(.hand) } else if vectorWorkspace {
                group("Pointer tools", pointer, [.select, .direct, .scale, .hand])
                group("Region tools", region, [.frame, .section])
                toolButton(.pen)
                toolButton(.pencil)
                group("Shape tools", shape, shapes)
                toolButton(.text)
            } else {
            group("Pointer tools", pointer, [.select, .scale, .hand])
            group("Region tools", region, [.frame, .section])
            group("Shape tools", shape, shapes)
            group("Drawing tools", drawing, [.pen, .pencil])
            toolButton(.text)
            }
            toolButton(.comment)
            } }
        }
        .padding(6).background { ToolShelfSurface(cornerRadius: 12) }
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
        .shadow(color: .black.opacity(0.13), radius: 5, y: 2)
        .onChange(of: tool, initial: true) { _, next in
            if shapes.contains(next) { shape = next }
            else if [.select, .direct, .scale, .hand].contains(next) { pointer = next }
            else if [.frame, .section].contains(next) { region = next }
            else if [.pen, .pencil].contains(next) { drawing = next }
        }
    }

    private func toolButton(_ item: Tool) -> some View {
        let title = item.rawValue.capitalized
        return Button { activate(item) } label: {
            Image(systemName: item.symbol).font(.system(size: 17, weight: .medium))
                .frame(width: 36, height: 36)
                .foregroundStyle(tool == item ? .white : Color.primary)
                .modifier(ShelfButtonBackground(selected: tool == item, cornerRadius: 6))
        }.buttonStyle(.plain).accessibilityLabel(title)
            .help(item.key.isEmpty ? title : "\(title) (\(item.key.uppercased()))")
    }

    private func group(_ title: String, _ current: Tool, _ items: [Tool]) -> some View {
        HStack(spacing: 0) {
            toolButton(current)
            Button { expanded = title; hovered = nil } label: {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .frame(width: 23, height: 36)
                    .modifier(ShelfButtonBackground())
            }.buttonStyle(.plain).accessibilityLabel(title).help(title)
                .popover(isPresented: Binding(get: { expanded == title }, set: { if !$0 { expanded = nil } }), arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(7)
                        ForEach(items, id: \.self) { item in
                            Button {
                                expanded = nil
                                activate(item)
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: item.symbol).frame(width: 20)
                                    Text(item.rawValue.capitalized)
                                    Spacer()
                                    Text(item.key.uppercased()).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    Image(systemName: "checkmark").opacity(item == current ? 1 : 0).frame(width: 12)
                                }.padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
                                    .background(hovered == item || item == current ? (theme.optiFlowzAccent ?? .purple).opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            }.buttonStyle(.plain).onHover { if $0 { hovered = item } else if hovered == item { hovered = nil } }
                        }
                    }.padding(7).frame(width: 187)
                }
        }
    }
}

@MainActor enum InspectorScrollGate {
    static var scrolling = false
}

/// Configures the SwiftUI inspector ScrollView's underlying NSScrollView with an opaque background
/// and suppresses transient hover transactions while scrolling.
struct InspectorScrollMonitor: NSViewRepresentable {
    var background: NSColor
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ probe: Probe, context: Context) {
        probe.background = background
        probe.configureScrollView()
    }
    static func dismantleNSView(_ probe: Probe, coordinator: ()) {
        probe.detach()
    }

    final class Probe: NSView {
        var background = NSColor.controlBackgroundColor
        private weak var observedScroll: NSScrollView?
        private var liveScrolling = false
        private var settleWork: DispatchWorkItem?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() } else { configureScrollView() }
        }

        func configureScrollView() {
            guard let scroll = enclosingScrollView else { return }
            scroll.wantsLayer = true
            scroll.drawsBackground = true
            scroll.backgroundColor = background
            guard observedScroll !== scroll else { return }
            detach()
            observedScroll = scroll
            let nc = NotificationCenter.default
            nc.addObserver(self, selector: #selector(beginLiveScroll), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            nc.addObserver(self, selector: #selector(endLiveScroll), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            scroll.contentView.postsBoundsChangedNotifications = true
            nc.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        }

        func detach() {
            settleWork?.cancel()
            settleWork = nil
            if let scroll = observedScroll {
                let nc = NotificationCenter.default
                nc.removeObserver(self, name: NSScrollView.willStartLiveScrollNotification, object: scroll)
                nc.removeObserver(self, name: NSScrollView.didEndLiveScrollNotification, object: scroll)
                nc.removeObserver(self, name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            }
            observedScroll = nil
            liveScrolling = false
            InspectorScrollGate.scrolling = false
        }

        @objc private func beginLiveScroll() {
            liveScrolling = true
            settleWork?.cancel()
            settleWork = nil
            InspectorScrollGate.scrolling = true
        }

        @objc private func endLiveScroll() {
            liveScrolling = false
            InspectorScrollGate.scrolling = false
        }

        @objc private func boundsChanged() {
            guard !liveScrolling else { return }
            InspectorScrollGate.scrolling = true
            settleWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.settleWork = nil
                if self?.liveScrolling != true { InspectorScrollGate.scrolling = false }
            }
            settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
        }
    }
}

struct PanelDivider: NSViewRepresentable {
    var width: CGFloat
    var trailingPanel: Bool
    var resize: (CGFloat) -> Void
    var onEnd: ((CGFloat) -> Void)? = nil

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ handle: Handle, context: Context) {
        handle.width = width
        handle.direction = trailingPanel ? -1 : 1
        handle.resize = resize
        handle.onEnd = onEnd
        let label = trailingPanel ? "Resize design inspector" : "Resize layers sidebar"
        if handle.accessibilityLabel() != label { handle.setAccessibilityLabel(label) }
    }
    final class Handle: NSView {
        var width = 0.0
        var direction = 1.0
        var resize: (CGFloat) -> Void = { _ in }
        var onEnd: ((CGFloat) -> Void)?
        private var initialWidth = 0.0
        private var initialX = 0.0
        private var lastWidth = 0.0
        private var dragging = false
        override func resetCursorRects() { super.resetCursorRects(); addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func mouseDown(with event: NSEvent) {
            initialWidth = width
            lastWidth = width
            initialX = event.locationInWindow.x
            dragging = true
        }
        override func mouseDragged(with event: NSEvent) {
            let next = initialWidth + direction * (event.locationInWindow.x - initialX)
            lastWidth = next
            resize(next)
        }
        override func mouseUp(with event: NSEvent) {
            if dragging {
                dragging = false
                onEnd?(lastWidth)
            }
        }
    }
}
