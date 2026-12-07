import SwiftUI
import QuartzCore
import CoreText

/// Both the canvas and layer list use the macOS field editor for selection, IME and undo.
final class NameField: NSTextField, NSTextFieldDelegate {
    private var finish: ((String?) -> Void)?

    init(name: String, finish: @escaping (String?) -> Void) {
        self.finish = finish
        super.init(frame: .zero)
        stringValue = name
        font = .systemFont(ofSize: 12)
        isBezeled = true
        bezelStyle = .roundedBezel
        usesSingleLineMode = true
        delegate = self
        setAccessibilityLabel("Rename \(name)")
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.finish != nil, self.window != nil else { return }
            self.selectText(nil)
        }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.cancelOperation(_:)) else { return false }
        complete(nil)
        return true
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        let name = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        complete(name.isEmpty ? nil : name)
    }
    private func complete(_ name: String?) {
        let action = finish
        finish = nil
        action?(name)
    }
}

struct InlineName: NSViewRepresentable {
    var name: String
    var finish: (String?) -> Void
    func makeNSView(context: Context) -> NameField { NameField(name: name, finish: finish) }
    func updateNSView(_ view: NameField, context: Context) {}
}

/// SwiftUI resolves the hovered name in the scrolled list. AppKit supplies the pressure stage.
struct SidebarPressure: NSViewRepresentable {
    var target: UUID?
    var rename: (UUID) -> Void
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ probe: Probe, context: Context) {
        probe.target = target
        probe.rename = rename
    }

    final class Probe: NSView {
        var target: UUID?
        var rename: (UUID) -> Void = { _ in }
        private var pending: UUID?
        private var down = CGPoint.zero
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .pressure, .leftMouseUp, .leftMouseDragged]) { [weak self] event in
                guard let self, !self.isHiddenOrHasHiddenAncestor, let window = self.window, event.window === window else { return event }
                let p = event.locationInWindow
                switch event.type {
                case .leftMouseDown:
                    self.pending = self.target
                    self.down = p
                    if self.pending != nil { NSPressureConfiguration(pressureBehavior: .primaryDeepClick).set() }
                case .leftMouseDragged:
                    if hypot(p.x-self.down.x, p.y-self.down.y) > 4 { self.pending = nil }
                case .leftMouseUp: self.pending = nil
                case .pressure:
                    if event.stage == 2, let id = self.pending, self.target == id {
                        self.pending = nil
                        self.rename(id)
                        return nil
                    }
                default: break
                }
                return event
            }
        }
    }
}

/// Use the AppKit click count so a first click can select before the double-click interval expires.
struct LayerRowPointer {
    var selectOnPress: Bool
    var select: (NSEvent.ModifierFlags) -> Void
    var rename: () -> Void
    struct Location {
        let inViewport: CGPoint
        let viewportSize: CGSize
        let row: Int?
        let layerID: UUID?
        let yInRow: CGFloat
    }
    var drag: (Location) -> Void
    var drop: (Location) -> Void

    final class Handle: NSView {
        var actions: LayerRowPointer?
        var contextMenu: (() -> NSMenu)?
        override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() ?? super.menu(for: event) }
        override func accessibilityPerformShowMenu() -> Bool {
            guard let menu = contextMenu?() else { return false }
            return menu.popUp(positioning: nil, at: NSPoint(x: bounds.minX, y: bounds.maxY), in: self)
        }
        override func accessibilityPerformPress() -> Bool {
            guard let actions else { return false }
            actions.select([])
            return true
        }
        override func pressureChange(with event: NSEvent) {
            if event.stage == 2, !dragging {
                pressActions?.rename()
                pressActions = nil
            } else { super.pressureChange(with: event) }
        }
        private var pressActions: LayerRowPointer?
        private weak var pressScroll: NSScrollView?
        private var start = CGPoint.zero
        private var selectedOnPress = false
        private var dragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            pressScroll = enclosingScrollView
            pressActions = actions
            start = event.locationInWindow
            dragging = false
            // Keep a multi-selection intact until we know whether this is a drag.
            selectedOnPress = actions?.selectOnPress == true && event.clickCount == 1 &&
                event.modifierFlags.intersection([.command, .shift, .control]).isEmpty
            if selectedOnPress { actions?.select(event.modifierFlags) }
        }

        private func listPoint(_ event: NSEvent) -> Location? {
            guard let scroll = pressScroll, let table = scroll.documentView as? NSTableView,
                  let source = table.dataSource as? LayerTableDataSource else { return nil }
            let clip = scroll.contentView
            let point = clip.convert(event.locationInWindow, from: nil)
            let viewport = CGPoint(x: point.x - clip.bounds.minX,
                                   y: clip.isFlipped ? point.y - clip.bounds.minY : clip.bounds.maxY - point.y)
            let tablePoint = table.convert(event.locationInWindow, from: nil)
            let index = table.row(at: tablePoint)
            let y = index >= 0 ? tablePoint.y - table.rect(ofRow: index).minY : 0
            return Location(inViewport: viewport, viewportSize: clip.bounds.size, row: index >= 0 ? index : nil, layerID: source.layerID(at: index), yInRow: y)
        }

        override func mouseDragged(with event: NSEvent) {
            let p = event.locationInWindow
            guard dragging || hypot(p.x - start.x, p.y - start.y) >= 4, let point = listPoint(event) else { return }
            dragging = true
            pressActions?.drag(point)
        }

        override func mouseUp(with event: NSEvent) {
            defer { pressActions = nil; pressScroll = nil }
            if dragging {
                if let point = listPoint(event) { pressActions?.drop(point) }
            } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
                if event.clickCount == 2 { pressActions?.rename() }
                else if !selectedOnPress { pressActions?.select(event.modifierFlags) }
            }
        }
    }
}

@MainActor private protocol LayerTableDataSource: NSTableViewDataSource {
    func layerID(at index: Int) -> UUID?
}

/// Fixed-height AppKit rows can scroll and recycle their hosting views without relaying
/// scroll offsets through the editor or measuring the full SwiftUI list.
struct LayerReveal: Equatable {
    let target: UUID
    let event = UUID()
}

struct LayerTableState: Equatable {
    let rows: [LayerRowSnapshot]
    let selection, collapsed: Set<UUID>
    let drop: LayerDropSlot?
    let dragging: Set<UUID>
    let theme: StudioTheme
}

// Pointer motion is transient. Deliver it to the two native views without
// invalidating the document editor or its property inspector on every row.
@MainActor final class LayerHover {
    weak var canvas: DrawingView?
    weak var table: LayerOutlineTable?
    private(set) var sidebarID: UUID?
    @Published private(set) var canvasID: UUID?
    var current: UUID? { sidebarID ?? canvasID }

    func setSidebar(_ id: UUID?) {
        guard sidebarID != id else { return }
        let old = current
        sidebarID = id
        canvas?.sidebarHover = id
        table?.updateHighlights(from: old, to: current)
    }
    func setCanvas(_ id: UUID?) {
        guard canvasID != id else { return }
        let old = current
        canvasID = id
        table?.updateHighlights(from: old, to: current)
    }
    func reset() {
        setCanvas(nil)
        setSidebar(nil)
    }
}

final class LayerOutlineTable: NSTableView {
    weak var hover: LayerHover?
    private var tracking: NSTrackingArea?
    private var liveScrolling = false
    private var pendingScrollHover: DispatchWorkItem?

    @objc func beginScroll(_ notification: Notification) {
        liveScrolling = true
        pendingScrollHover?.cancel()
        pendingScrollHover = nil
        hover?.setSidebar(nil)
    }

    @objc func endScroll(_ notification: Notification) {
        liveScrolling = false
        updatePointer()
    }

    @objc func scrollBoundsChanged(_ notification: Notification) {
        guard !liveScrolling else { return }
        if hover?.sidebarID != nil { hover?.setSidebar(nil) }
        pendingScrollHover?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingScrollHover = nil
            self?.updatePointer()
        }
        pendingScrollHover = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { updatePointer() }
    override func mouseExited(with event: NSEvent) {
        pendingScrollHover?.cancel()
        pendingScrollHover = nil
        hover?.setSidebar(nil)
    }
    override func mouseMoved(with event: NSEvent) { updatePointer() }

    @objc func updatePointer() {
        guard !liveScrolling, pendingScrollHover == nil, let window, window.isKeyWindow, let source = dataSource as? LayerTableDataSource else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        hover?.setSidebar(visibleRect.contains(point) ? source.layerID(at: row(at: point)) : nil)
    }

    func updateHighlights(from old: UUID?, to new: UUID?) {
        guard old != new else { return }
        let range = rows(in: visibleRect)
        for i in range.location..<NSMaxRange(range) {
            guard let cell = view(atColumn: 0, row: i, makeIfNecessary: false) as? LayerCell,
                  let id = cell.layerID, id == old || id == new else { continue }
            cell.highlighted = id == new
        }
    }
}

struct LayerTableActions {
    let select: (UUID, NSEvent.ModifierFlags) -> Void
    let rename: (UUID) -> Void
    let toggleFrame: (UUID) -> Void
    let toggleLock: (UUID) -> Void
    let toggleVisibility: (UUID) -> Void
    let finishRename: (UUID, String?) -> Void
    let drag: (UUID, Bool, LayerRowPointer.Location, @escaping (Int) -> Void) -> Void
    let drop: (LayerRowPointer.Location) -> Void
    let menu: (Int) -> NSMenu?
}

/// Single-view custom-drawn reusable row with cached Retina CGImage icons and CTLine text.
/// Eliminates 7 AppKit child NSViews and 9 closure allocations per recycled row during scroll.
final class LayerCell: NSView {
    private enum IconTint: Hashable {
        case primary, secondary, dimmed
        func color(dark: Bool) -> NSColor {
            switch self {
            case .primary: return NSColor.labelColor
            case .secondary: return NSColor.secondaryLabelColor
            case .dimmed: return NSColor.labelColor.withAlphaComponent(0.48)
            }
        }
    }
    private struct IconKey: Hashable {
        let name: String
        let tint: IconTint
        let dark: Bool
        let scale: Int
    }
    private struct TextKey: Hashable {
        let text: String
        let isFrame: Bool
        let highlighted: Bool
        let dark: Bool
        let width: Int
    }

    private static var iconCache: [IconKey: CGImage] = [:]
    private static var textCache: [TextKey: CTLine] = [:]
    private static let regularFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    private static let frameFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    private static let highlightText = NSColor(hex: "AD94FF")

    private static func cachedIcon(_ name: String, tint: IconTint, dark: Bool, scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        let s = max(1, Int(scale.rounded()))
        let key = IconKey(name: name, tint: tint, dark: dark, scale: s)
        if let hit = iconCache[key] { return hit }
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let pxW = 16 * s, pxH = 16 * s
        guard let ctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: CGFloat(s), y: CGFloat(s))
        appearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .regular)
            let configured = base.withSymbolConfiguration(config) ?? base
            let size = configured.size
            let fit = min(14 / max(1, size.width), 14 / max(1, size.height), 1)
            let drawW = size.width * fit, drawH = size.height * fit
            let rect = CGRect(x: (16 - drawW) / 2, y: (16 - drawH) / 2, width: drawW, height: drawH)
            configured.draw(in: rect)
            ctx.setBlendMode(.sourceIn)
            ctx.setFillColor(tint.color(dark: dark).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        guard let image = ctx.makeImage() else { return nil }
        iconCache[key] = image
        return image
    }

    private static func cachedLine(_ text: String, isFrame: Bool, highlighted: Bool, dark: Bool, maxWidth: CGFloat, appearance: NSAppearance) -> CTLine {
        let bucket = max(16, Int(maxWidth.rounded()))
        let key = TextKey(text: text, isFrame: isFrame, highlighted: highlighted, dark: dark, width: bucket)
        if let hit = textCache[key] { return hit }
        if textCache.count > 512 { textCache.removeAll(keepingCapacity: true) }
        var color: NSColor = .labelColor
        appearance.performAsCurrentDrawingAppearance {
            color = highlighted ? Self.highlightText : .labelColor
        }
        let font = isFrame ? frameFont : regularFont
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let full = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        let width = CTLineGetTypographicBounds(full, nil, nil, nil)
        let finalLine: CTLine
        if width > Double(bucket) {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
            finalLine = CTLineCreateTruncatedLine(full, Double(bucket), .end, ellipsis) ?? full
        } else {
            finalLine = full
        }
        textCache[key] = finalLine
        return finalLine
    }

    private struct DisplayKey: Equatable {
        let snapshot: LayerRowSnapshot
        let selected: Bool
        let collapsed: Bool
        let inBranch: Bool
        let joinsAbove: Bool
        let joinsBelow: Bool
        let renaming: Bool
        let drop: LayerDropSlot?
        let theme: StudioTheme
    }

    private let pointer = LayerRowPointer.Handle()
    private var field: NameField?
    private var snapshot: LayerRowSnapshot?
    private var rowIndex = 0
    private var actions: LayerTableActions?
    private var scrollTo: ((Int) -> Void)?
    private var displayKey: DisplayKey?
    private var selectedLayer = false
    private var inBranch = false
    private var joinsAbove = false
    private var joinsBelow = false
    private var isCollapsed = false
    private var isRenaming = false
    private var theme = StudioTheme.device
    private var accent = NSColor(hex: "7955E5")
    private var sidebarColor = StudioTheme.device.sidebarNSColor
    private var drop: LayerDropSlot?
    private var lastDepth = -1
    private var lastBounds = NSRect.zero
    private var pressedControl: ControlHit?
    private enum ControlHit { case disclosure, lock, eye }

    var layerID: UUID? { snapshot?.id }
    var highlighted = false {
        didSet { if oldValue != highlighted { needsDisplay = true } }
    }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        pointer.pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
        pointer.setAccessibilityElement(true)
        pointer.setAccessibilityRole(.button)
        pointer.actions = LayerRowPointer(
            selectOnPress: true,
            select: { [weak self] flags in
                guard let self, let id = self.snapshot?.id else { return }
                self.actions?.select(id, flags)
            },
            rename: { [weak self] in
                guard let self, let id = self.snapshot?.id else { return }
                self.actions?.rename(id)
            },
            drag: { [weak self] point in
                guard let self, let snap = self.snapshot, let scrollTo = self.scrollTo else { return }
                self.actions?.drag(snap.id, snap.effectiveLocked, point, scrollTo)
            },
            drop: { [weak self] point in
                self?.actions?.drop(point)
            }
        )
        pointer.contextMenu = { [weak self] in
            guard let self else { return NSMenu() }
            return self.actions?.menu(self.rowIndex) ?? NSMenu()
        }
        addSubview(pointer)
    }
    required init?(coder: NSCoder) { nil }

    override func menu(for event: NSEvent) -> NSMenu? { actions?.menu(rowIndex) }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var disclosureRect: CGRect {
        let indent = min(CGFloat(snapshot?.depth ?? 0) * 17, max(40, min(bounds.width, 480) - 138))
        return CGRect(x: 12 + indent, y: (bounds.height - 26) / 2, width: 24, height: 26)
    }
    private var eyeRect: CGRect {
        CGRect(x: bounds.width - 36, y: (bounds.height - 26) / 2, width: 24, height: 26)
    }
    private var lockRect: CGRect {
        eyeRect.offsetBy(dx: -25, dy: 0)
    }
    private var textAreaRect: CGRect {
        let leading = disclosureRect.minX + 25
        return CGRect(x: leading, y: 1, width: max(0, lockRect.minX - leading - 1), height: bounds.height - 2)
    }
    private var nameFieldRect: NSRect {
        CGRect(x: pointer.frame.minX, y: (bounds.height - 24) / 2, width: pointer.frame.width, height: 24)
    }

    private func hitControl(at point: CGPoint) -> ControlHit? {
        if snapshot?.isFrame == true && disclosureRect.contains(point) { return .disclosure }
        if lockRect.contains(point) { return .lock }
        if eyeRect.contains(point) { return .eye }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pressedControl = hitControl(at: p)
        if pressedControl == nil { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedControl = nil }
        guard let control = pressedControl, let id = snapshot?.id else {
            super.mouseUp(with: event)
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        guard hitControl(at: p) == control else { return }
        switch control {
        case .disclosure: actions?.toggleFrame(id)
        case .lock: actions?.toggleLock(id)
        case .eye: actions?.toggleVisibility(id)
        }
    }

    func configure(snapshot snap: LayerRowSnapshot, rowIndex: Int, inBranch: Bool, joinsAbove: Bool, joinsBelow: Bool,
                   state: LayerTableState, rename: UUID?, hover: UUID?, actions: LayerTableActions,
                   scrollTo: @escaping (Int) -> Void) {
        let sameLayer = self.snapshot?.id == snap.id
        self.snapshot = snap
        self.rowIndex = rowIndex
        self.actions = actions
        self.scrollTo = scrollTo

        let isSelected = state.selection.contains(snap.id)
        let collapsed = snap.isFrame && state.collapsed.contains(snap.id)
        let renaming = rename == snap.id
        let rowDrop = state.drop?.rowID == snap.id ? state.drop : nil
        let nextKey = DisplayKey(
            snapshot: snap, selected: isSelected, collapsed: collapsed,
            inBranch: inBranch, joinsAbove: joinsAbove, joinsBelow: joinsBelow,
            renaming: renaming, drop: rowDrop, theme: state.theme
        )

        let id = snap.id
        pointer.actions?.selectOnPress = !isSelected

        let isHighlighted = snap.id == hover
        if displayKey == nextKey && highlighted == isHighlighted { return }
        let previousKey = displayKey
        displayKey = nextKey

        self.selectedLayer = isSelected
        self.inBranch = inBranch
        self.joinsAbove = joinsAbove
        self.joinsBelow = joinsBelow
        self.isCollapsed = collapsed
        self.isRenaming = renaming
        self.highlighted = isHighlighted
        if theme != state.theme {
            theme = state.theme
            accent = state.theme.accent.map(NSColor.init) ?? NSColor(hex: "7955E5")
            sidebarColor = state.theme.sidebarNSColor
        }
        drop = rowDrop
        if !sameLayer || !renaming { field?.removeFromSuperview(); field = nil }
        if renaming, field == nil {
            let editor = NameField(name: snap.name) { value in actions.finishRename(id, value) }
            field = editor
            editor.frame = nameFieldRect
            addSubview(editor)
        }
        if pointer.isHidden != renaming { pointer.isHidden = renaming }
        if previousKey?.snapshot.name != snap.name { pointer.setAccessibilityLabel(snap.name) }
        if lastDepth != snap.depth || previousKey?.renaming != renaming || lastBounds != bounds {
            lastDepth = snap.depth
            needsLayout = true
        }
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        lastBounds = bounds
        pointer.frame = textAreaRect
        field?.frame = nameFieldRect
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        sidebarColor.setFill()
        cg.fill(dirtyRect)
        guard let snap = snapshot else { return }

        let rect = bounds.insetBy(dx: 10, dy: 0)
        if selectedLayer || inBranch || highlighted {
            let color = selectedLayer ? accent.withAlphaComponent(0.24) : inBranch ?
                accent.withAlphaComponent(highlighted ? 0.19 : 0.13) : NSColor.labelColor.withAlphaComponent(0.09)
            cg.saveGState()
            cg.clip(to: rect)
            var shape = rect
            if joinsAbove { shape.origin.y -= 5; shape.size.height += 5 }
            if joinsBelow { shape.size.height += 5 }
            cg.setFillColor(color.cgColor)
            cg.addPath(CGPath(roundedRect: shape, cornerWidth: 5, cornerHeight: 5, transform: nil))
            cg.fillPath()
            cg.restoreGState()
        }

        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let backingScale = window?.backingScaleFactor ?? 2
        let rowAlpha: CGFloat = snap.effectiveVisible ? 1 : 0.6
        if rowAlpha < 1 { cg.saveGState(); cg.setAlpha(rowAlpha) }

        func drawIcon(_ name: String, tint: IconTint, in target: CGRect) {
            guard let img = Self.cachedIcon(name, tint: tint, dark: dark, scale: backingScale, appearance: effectiveAppearance) else { return }
            let box = CGRect(x: floor(target.midX - 8), y: floor(target.midY - 8), width: 16, height: 16)
            cg.saveGState()
            cg.translateBy(x: box.minX, y: box.maxY)
            cg.scaleBy(x: 1, y: -1)
            cg.draw(img, in: CGRect(origin: .zero, size: box.size))
            cg.restoreGState()
        }

        let disc = disclosureRect
        if snap.isFrame {
            drawIcon(isCollapsed ? "chevron.right" : "chevron.down", tint: .primary, in: disc)
        }

        let lockR = lockRect
        let eyeR = eyeRect
        drawIcon(snap.locked ? "lock.fill" : "lock.open", tint: snap.locked ? .primary : .dimmed, in: lockR)
        drawIcon(snap.layerVisible ? "eye" : "eye.slash", tint: .primary, in: eyeR)

        if !isRenaming {
            let leading = disc.minX + 25
            drawIcon(snap.icon, tint: .secondary, in: CGRect(x: leading, y: bounds.midY - 7, width: 14, height: 14))
            let nameX = leading + 18
            let maxW = lockR.minX - nameX
            if maxW > 6 {
                let line = Self.cachedLine(snap.name, isFrame: snap.isFrame, highlighted: selectedLayer || highlighted,
                                           dark: dark, maxWidth: maxW, appearance: effectiveAppearance)
                cg.saveGState()
                cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                cg.textPosition = CGPoint(x: nameX, y: floor(bounds.midY + 4.5))
                CTLineDraw(line, cg)
                cg.restoreGState()
            }
        }

        if rowAlpha < 1 { cg.restoreGState() }

        if let drop, drop.rowID == snap.id {
            if drop == .inside(snap.id) {
                cg.setStrokeColor(accent.cgColor)
                cg.setLineWidth(2)
                cg.addPath(CGPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerWidth: 5, cornerHeight: 5, transform: nil))
                cg.strokePath()
            } else {
                cg.setFillColor(accent.cgColor)
                let left = disc.minX
                cg.fill(CGRect(x: left, y: drop == .above(snap.id) ? 0 : rect.maxY - 2,
                               width: max(0, rect.maxX - left), height: 2))
            }
        }
    }
}

struct LayerTable: NSViewRepresentable {
    let ids: [UUID]
    let branches: [UUID: UUID]
    let renameID: UUID?
    let reveal: LayerReveal?
    let state: LayerTableState
    let hover: LayerHover
    let rowHeight: CGFloat
    let actions: LayerTableActions

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let bg = state.theme.sidebarNSColor
        let table = LayerOutlineTable()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Layer"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.rowHeight = rowHeight
        table.usesAutomaticRowHeights = false
        table.selectionHighlightStyle = .none
        table.backgroundColor = bg
        table.focusRingType = .none
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.setAccessibilityLabel("Layers")
        table.hover = hover
        hover.table = table

        let scroll = NSScrollView()
        scroll.wantsLayer = true
        scroll.drawsBackground = true
        scroll.backgroundColor = bg
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        NotificationCenter.default.addObserver(table, selector: #selector(table.beginScroll(_:)), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        NotificationCenter.default.addObserver(table, selector: #selector(table.endScroll(_:)), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(table, selector: #selector(table.scrollBoundsChanged(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let table = scroll.documentView as? LayerOutlineTable else { return }
        NotificationCenter.default.removeObserver(table, name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.removeObserver(table, name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        NotificationCenter.default.removeObserver(table, name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        if table.hover?.table === table { table.hover?.setSidebar(nil); table.hover?.table = nil }
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? LayerOutlineTable else { return }
        let coordinator = context.coordinator
        let old = coordinator.list
        coordinator.list = self
        coordinator.table = table
        if old.state.theme != state.theme {
            let bg = state.theme.sidebarNSColor
            scroll.backgroundColor = bg
            table.backgroundColor = bg
        }
        if old.ids != ids {
            table.reloadData()
            table.updatePointer()
        } else if state != old.state || renameID != old.renameID {
            let visible = table.rows(in: table.visibleRect)
            for i in visible.location..<NSMaxRange(visible) {
                let view = table.view(atColumn: 0, row: i, makeIfNecessary: false)
                if let footer = view as? NSTextField { footer.stringValue = state.drop == .page ? "Move to page" : "" }
                if let cell = view as? LayerCell {
                    coordinator.configure(cell, at: i)
                }
            }
        }
        if let renameID, renameID != old.renameID, let i = ids.firstIndex(of: renameID) { table.scrollRowToVisible(i) }
        if let reveal, coordinator.revealed != reveal.event, let i = ids.firstIndex(of: reveal.target) {
            table.scrollRowToVisible(i)
            coordinator.revealed = reveal.event
        }
    }

    @MainActor final class Coordinator: NSObject, LayerTableDataSource, NSTableViewDelegate {
        var revealed: UUID?
        var list: LayerTable
        weak var table: NSTableView?
        lazy var scrollTo: (Int) -> Void = { [weak self] neighbor in
            guard let table = self?.table, neighbor >= 0, neighbor < table.numberOfRows - 1 else { return }
            table.scrollRowToVisible(neighbor)
        }
        init(_ list: LayerTable) { self.list = list }
        func layerID(at index: Int) -> UUID? { list.ids.indices.contains(index) ? list.ids[index] : nil }
        func numberOfRows(in tableView: NSTableView) -> Int { list.ids.count + 1 }
        func selectionShouldChange(in tableView: NSTableView) -> Bool { false }

        func configure(_ cell: LayerCell, at index: Int) {
            let rows = list.state.rows
            guard rows.indices.contains(index) else { return }
            let snap = rows[index]
            let branch = list.branches[snap.id]
            let joinsAbove = index > 0 && branch != nil && list.branches[rows[index - 1].id] == branch
            let joinsBelow = index + 1 < rows.count && branch != nil && list.branches[rows[index + 1].id] == branch
            cell.configure(snapshot: snap, rowIndex: index, inBranch: branch != nil,
                           joinsAbove: joinsAbove, joinsBelow: joinsBelow,
                           state: list.state, rename: list.renameID, hover: list.hover.current,
                           actions: list.actions, scrollTo: scrollTo)
        }

        func tableView(_ table: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
            self.table = table
            if index == list.ids.count {
                let identifier = NSUserInterfaceItemIdentifier("Layer drop footer")
                let footer = table.makeView(withIdentifier: identifier, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
                footer.identifier = identifier
                footer.stringValue = list.state.drop == .page ? "Move to page" : ""
                return footer
            }
            let identifier = NSUserInterfaceItemIdentifier("Layer cell")
            let cell = table.makeView(withIdentifier: identifier, owner: self) as? LayerCell ?? LayerCell(frame: .zero)
            cell.identifier = identifier
            configure(cell, at: index)
            return cell
        }
    }
}
