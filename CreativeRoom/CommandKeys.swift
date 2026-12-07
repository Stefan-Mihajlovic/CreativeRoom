import SwiftUI

extension CanvasCommand {
    var keys: (String, NSEvent.ModifierFlags) {
        switch self {
        case .mask: ("m", [.command,.control])
        case .rulers: ("r", [.shift])
        case .inverse: ("a", [.command,.shift])
        case .tidy: ("t", [.control,.option])
        case .sameType, .sameFill, .sameStroke, .sameEffects, .sameText, .sameFont, .sameInstance: ("", [])
        case .matching: ("a", [.option, .command])
        case .copy: ("c", .command)
        case .replace: ("r", [.shift, .command])
        case .pasteHere: ("", [])
        case .pasteOver: ("v", [.shift, .command])
        case .paste: ("v", .command)
        case .duplicate: ("d", .command)
        case .rename: ("r", .command)
        case .group: ("g", .command)
        case .frame: ("g", [.command, .option])
        case .ungroup: ("g", [.command, .shift])
        case .component: ("k", [.command, .option])
        case .forward: ("]", .command)
        case .backward: ("[", .command)
        case .front: ("]", [.command, .option])
        case .back: ("[", [.command, .option])
        case .panels: ("\\", .command)
        case .editText: ("\r", [])
        case .remove: ("\u{8}", [])
        case .fit: ("1", .shift)
        case .layout: ("a", .shift)
        }
    }
    var shortcut: KeyboardShortcut {
        let (key, flags) = keys
        var modifiers = EventModifiers()
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        return KeyboardShortcut(KeyEquivalent(key.first ?? "\0"), modifiers: modifiers)
    }
}
