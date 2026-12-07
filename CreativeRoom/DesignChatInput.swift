import SwiftUI

/// Let the focused editor decide whether Paste inserts text or stages an attachment.
final class DesignChatTextView: NSTextView {
    private let typingHistory = UndoManager()
    override var undoManager: UndoManager? { typingHistory }
    var attach: (NSPasteboard) -> Bool = { _ in false }
    var submit: () -> Void = {}

    override func paste(_ sender: Any?) {
        if !attach(.general) { super.paste(sender) }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), NSPasteboard.general.availableType(from: DesignChatAttachment.pasteTypes) != nil {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        if [36, 76].contains(event.keyCode), !hasMarkedText(), !event.modifierFlags.contains(.shift) {
            submit()
        } else { super.keyDown(with: event) }
    }
}

struct DesignChatInput: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: Int
    let attach: (NSPasteboard) -> Bool
    let submit: () -> Void
    let focusChanged: (Bool) -> Void
    static let placeholder = "Ask about this layer or describe an edit…"

    class Coordinator: NSObject, NSTextViewDelegate {
        var input: DesignChatInput
        var focusRequest: Int
        init(_ input: DesignChatInput) { self.input = input; focusRequest = input.focusRequest }
        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { input.text = view.string }
        }
        func textDidBeginEditing(_ notification: Notification) { input.focusChanged(true) }
        func textDidEndEditing(_ notification: Notification) { input.focusChanged(false) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = DesignChatTextView()
        view.font = .systemFont(ofSize: NSFont.systemFontSize)
        view.textColor = .labelColor
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityLabel(Self.placeholder)
        view.delegate = context.coordinator
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? DesignChatTextView else { return }
        context.coordinator.input = self
        view.attach = attach
        view.submit = submit
        if view.string != text {
            view.breakUndoCoalescing()
            view.string = text
            view.undoManager?.removeAllActions()
        }
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { [weak view] in
                guard let view else { return }
                view.window?.makeFirstResponder(view)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, let view = nsView.documentView as? NSTextView,
              let manager = view.layoutManager, let container = view.textContainer else { return nil }
        container.containerSize = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        return CGSize(width: width, height: min(116, max(36, ceil(manager.usedRect(for: container).height) + 2)))
    }
}
