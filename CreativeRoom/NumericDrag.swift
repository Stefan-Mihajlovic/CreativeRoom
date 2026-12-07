import SwiftUI

extension EnvironmentValues { @Entry var roomUndo:UndoManager? }

struct NumericDrag: NSViewRepresentable {
    @Environment(\.roomUndo) private var documentUndo
    var value: Double
    var range: ClosedRange<Double>? = nil
    var step = 1.0
    var apply: (Double) -> Void
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ v: Handle, context: Context) { v.documentUndo = documentUndo; v.value = value; v.range = range; v.step = step; v.apply = apply }
    // Wrap only at an exposed edge. Adjacent displays form one continuous drag surface.
    static func wrapTarget(at point: CGPoint, delta: Double, screens: [CGRect]) -> CGPoint? {
        let row = screens.filter { $0.minY <= point.y && point.y < $0.maxY }.sorted { $0.minX < $1.minX }
        var spans: [ClosedRange<CGFloat>] = []
        for screen in row {
            if let last = spans.last, screen.minX <= last.upperBound {
                spans[spans.count - 1] = last.lowerBound...max(last.upperBound, screen.maxX)
            } else {
                spans.append(screen.minX...screen.maxX)
            }
        }
        guard let span = spans.first(where: { $0.contains(point.x) }) else { return nil }
        if delta > 0 && point.x >= span.upperBound - 1 { return CGPoint(x: span.lowerBound + 2, y: point.y) }
        if delta < 0 && point.x <= span.lowerBound + 1 { return CGPoint(x: span.upperBound - 2, y: point.y) }
        return nil
    }

    final class Handle: NSView {
        var range: ClosedRange<Double>?
        var value = 0.0
        var step = 1.0
        var apply: (Double) -> Void = { _ in }
        private var lastPointer: CGPoint?
        private var accumulated = 0.0
        private var lastApplied = 0.0
        weak var documentUndo: UndoManager?
        private var group: UndoManager?
        override func resetCursorRects() { super.resetCursorRects(); addCursorRect(bounds,cursor:NSCursor.columnResize) }
        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(nil)
            beginDrag(at: NSEvent.mouseLocation)
        }

        func beginDrag(at point: CGPoint) {
            lastPointer = point
            accumulated = (value / step).rounded() * step
            lastApplied = value
        }

        override func mouseDragged(with event: NSEvent) {
            let screens = NSScreen.screens
            track(at: NSEvent.mouseLocation, modifiers: event.modifierFlags, screens: screens.map(\.frame)) { target in
                guard NSApp.isActive, let main = screens.first else { return false }
                let position = CGPoint(x: target.x, y: main.frame.maxY - target.y)
                guard CGWarpMouseCursorPosition(position) == .success else { return false }
                // Resume physical mouse motion immediately after a Quartz warp.
                CGAssociateMouseAndMouseCursorPosition(1)
                return true
            }
        }

        func track(at point: CGPoint, modifiers: NSEvent.ModifierFlags, screens: [CGRect], warp: (CGPoint) -> Bool) {
            guard let previous = lastPointer else { return }
            lastPointer = point
            let delta = point.x - previous.x
            guard delta != 0 else { return }
            // The warp changes the origin of the next movement, never the accumulated value.
            // Sample the live pointer so queued pre-warp events cannot replay the old position.
            if let target = NumericDrag.wrapTarget(at: point, delta: delta, screens: screens), warp(target) {
                lastPointer = target
            }
            let speed = modifiers.contains(.option) ? 0.1 : modifiers.contains(.shift) ? 5.0 : 0.5
            accumulated += delta * speed
            if let range {
                accumulated = min(range.upperBound, max(range.lowerBound, accumulated))
            }
            let rounded = (accumulated / step).rounded() * step
            let next = range.map { min($0.upperBound, max($0.lowerBound, rounded)) } ?? rounded
            NSCursor.columnResize.set()
            if next != lastApplied {
                if group == nil {
                    group = documentUndo ?? window?.undoManager
                    group?.beginUndoGrouping()
                }
                lastApplied = next
                apply(next)
            }
        }

        override func mouseUp(with event: NSEvent) {
            finish()
            window?.invalidateCursorRects(for: self)
        }
        override func viewWillMove(toWindow newWindow: NSWindow?) { if newWindow == nil { finish() }; super.viewWillMove(toWindow:newWindow) }
        private func finish() {
            lastPointer = nil
            group?.endUndoGrouping()
            group = nil
        }
    }
}
