import SwiftUI

enum StudioTheme: String, CaseIterable {
    static let preference = "creativeRoomAppearance"
    case device = "Device", light = "Light", dark = "Dark"
    case catppuccin = "Catppuccin", nord = "Nord", rosePine = "Rosé Pine", optiFlowz = "OptiFlowz"

    var scheme: ColorScheme? {
        switch self { case .device: nil; case .light: .light; default: .dark }
    }

    private var palette: (base: String, sidebar: String, accent: String)? {
        switch self {
        case .optiFlowz: ("000000", "000000", "438FFF")
        case .catppuccin: ("1E1E2E", "181825", "CBA6F7")
        case .nord: ("2E3440", "3B4252", "88C0D0")
        case .rosePine: ("191724", "26233A", "EBBCBA")
        default: nil
        }
    }

    private static let systemSidebarColor = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark ? NSColor(hex: "1F1E22") : NSColor(hex: "F4F4F6")
    }

    var background: Color { palette.map { Color(nsColor: NSColor(hex: $0.base)) } ?? Color(nsColor: .windowBackgroundColor) }
    var sidebarNSColor: NSColor { palette.map { NSColor(hex: $0.sidebar) } ?? Self.systemSidebarColor }
    var sidebar: Color { Color(nsColor: sidebarNSColor) }
    var accent: Color? { palette.map { Color(nsColor: NSColor(hex: $0.accent)) } }
    var optiFlowzAccent: Color? { self == .optiFlowz ? accent : nil }

    func canvasBackground(dark: Bool) -> String {
        palette?.base ?? (dark ? Artboard.defaultCanvasBackground : Artboard.lightCanvasBackground)
    }

    func canvasDots(darkInk: Bool) -> NSColor {
        // Keep custom light page backgrounds readable even in a dark theme.
        if darkInk { return NSColor.black.withAlphaComponent(0.22) }
        switch self {
        case .optiFlowz: return NSColor(hex: "638BC2").withAlphaComponent(0.24)
        case .catppuccin: return NSColor(hex: "BAC2DE").withAlphaComponent(0.28)
        case .nord: return NSColor(hex: "D8DEE9").withAlphaComponent(0.24)
        case .rosePine: return NSColor(hex: "908CAA").withAlphaComponent(0.32)
        default: return NSColor.white.withAlphaComponent(0.18)
        }
    }

    func canvasGlow(darkInk: Bool) -> NSColor {
        if darkInk { return self == .optiFlowz ? NSColor(hex: "165BAF") : NSColor(hex: "7955E5") }
        return NSColor(hex: palette?.accent ?? "BDA8FF")
    }
}

struct StudioAppearance: ViewModifier {
    @AppStorage(StudioTheme.preference) private var theme = StudioTheme.device

    func body(content: Content) -> some View {
        content.background(theme.background)
            .tint(theme.accent)
            .preferredColorScheme(theme.scheme)
    }
}
