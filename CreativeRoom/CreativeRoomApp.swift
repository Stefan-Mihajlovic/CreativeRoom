import Sparkle
import SwiftUI

@main
struct CreativeRoomApp: App {
    init() {
        NSWindow.allowsAutomaticWindowTabbing = false
        InputClickSelection.install()
        FontLibrary.restore()
        ApplicationUpdates.shared.controller.startUpdater()
    }

    var body: some Scene {
        Window("CreativeRoom",id:"projects") {
            ProjectsTab().modifier(StudioAppearance()).onOpenURL { url in
                Task { @MainActor in
                    if url.scheme?.lowercased() == "creativeroom" {
                        if url.host == "project" {
                            do { try ServerSync.shared.openLink(url) } catch { NSApp.presentError(error) }
                        } else { JoinRequest.shared.show(url.absoluteString) }
                        return
                    }
                    do { try await DocumentTabs.shared.open(url) }
                    catch { NSApp.presentError(error) }
                }
            }
        }.windowStyle(.hiddenTitleBar)
         .defaultSize(width:1220,height:780)
         .defaultLaunchBehavior(.presented)
         .commands {
             RoomCommands()
             CommandGroup(after: .appInfo) {
                 CheckForUpdatesButton(controller: ApplicationUpdates.shared.controller)
             }
         }
    }
}

/// Handle the click that starts editing before AppKit places the insertion point.
@MainActor
private enum InputClickSelection {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            focusInput(at: event) ? nil : event
        }
    }

    private static func focusInput(at click: NSEvent) -> Bool {
        guard click.clickCount == 1, click.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty,
              let window = click.window, !(window is NSSavePanel), let root = window.contentView else { return false }
        let point = click.locationInWindow
        var hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
        while let view = hit {
            if let editor = view as? NSTextView {
                guard !(editor is CanvasTextView), editor.isEditable, !editor.hasMarkedText() else { return false }
                if window.firstResponder === editor {
                    positionCaret(in: editor, at: point)
                    return false
                }
                window.makeKey()
                guard window.makeFirstResponder(editor) else { return false }
                editor.selectAll(nil)
                return true
            }
            if let field = view as? NSTextField {
                guard field.isEnabled, field.isEditable else { return false }
                if let editor = field.currentEditor() as? NSTextView, window.firstResponder === editor {
                    positionCaret(in: editor, at: point)
                    return false
                }
                window.makeKey()
                field.selectText(nil)
                return field.currentEditor() != nil
            }
            if view is NSControl { return false }
            hit = view.superview
        }
        return false
    }

    private static func positionCaret(in editor: NSTextView, at point: NSPoint) {
        guard editor.selectedRange().length > 0, !editor.hasMarkedText() else { return }
        // Clicking selected text can begin AppKit’s text-drag tracking. Collapse the
        // selection at the hit-tested glyph, then let the editor handle the gesture.
        let index = editor.characterIndexForInsertion(at: editor.convert(point, from: nil))
        editor.setSelectedRange(NSRange(location: index, length: 0))
    }
}

@MainActor
private final class ApplicationUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = ApplicationUpdates()
    private let cacheKey = "CreativeRoom.updateAvailableForInstalledBuild"
    private let installedBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    @Published private(set) var available = false
    lazy var controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)

    private override init() {
        super.init()
        if let installedBuild {
            available = UserDefaults.standard.string(forKey: cacheKey) == installedBuild
        }
    }

    private func setAvailable(_ value: Bool) {
        available = value
        if value {
            UserDefaults.standard.set(installedBuild, forKey: cacheKey)
        } else {
            UserDefaults.standard.removeObject(forKey: cacheKey)
        }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        setAvailable(true)
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        setAvailable(false)
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
                 forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        if choice == .skip { setAvailable(false) }
    }
}

struct AvailableUpdateButton: View {
    @ObservedObject private var updates = ApplicationUpdates.shared

    var body: some View {
        if updates.available {
            Button {
                updates.controller.checkForUpdates(nil)
            } label: {
                Text("New Update Available")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(Color(red: 0.40, green: 0.26, blue: 0.80), in: Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("View the available update")
        }
    }
}

struct SoftwareUpdateSettings: View {
    @ObservedObject private var updates = ApplicationUpdates.shared

    var body: some View {
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            LabeledContent("Installed version") { Text("\(version) (build \(build))") }
        }
        CheckForUpdatesButton(controller: updates.controller,
                              title: updates.available ? "View available update…" : "Check for Updates…")
    }
}

private struct CheckForUpdatesButton: View {
    let controller: SPUStandardUpdaterController
    var title = "Check for Updates…"
    @State private var canCheck = false

    var body: some View {
        Button(title) { controller.checkForUpdates(nil) }
            .disabled(!canCheck)
            .onReceive(controller.updater.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }
    }
}

struct EditorActions {
    var quickCommands: () -> Void
    var run: (CanvasCommand) -> Void
    var importImage: () -> Void
    var exportPNG: () -> Void
    var fitSelection: () -> Void
    var align: (AlignmentAction) -> Void
    var distribute: (Bool) -> Void
    var textAlign: (TextAlignmentChoice) -> Void
    var hasSelection: Bool
    var single: Bool
    var frame: Bool
    var text: Bool
    var canAlign: Bool
    var exportDeck: ((SlideFormat) -> Void)? = nil
    var availability:[Bool] { [hasSelection,single,frame,text,canAlign,canDistribute,exportDeck != nil] }
    var canDistribute: Bool
}
struct RoomCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var tabs = DocumentTabs.shared
    private var actions:EditorActions? { tabs.currentActions }
    static func historyManager(redo: Bool, responder: NSResponder?, document: UndoManager?) -> UndoManager? {
        guard let text = responder as? NSTextView, text.isEditable, let typing = text.undoManager else { return document }
        if text is DesignChatTextView, !(redo ? typing.canRedo : typing.canUndo) { return document }
        return typing
    }
    private func historyManager(redo: Bool) -> UndoManager? {
        Self.historyManager(redo: redo, responder: NSApp.keyWindow?.firstResponder, document: tabs.current?.document.undoManager)
    }
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { openWindow(id: "projects"); tabs.showSettings() }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button("New Design") { tabs.new() }.keyboardShortcut("n")
            Button("New Slide Deck") { tabs.new(DesignWorkspace.slides.newDocument()) }
            Button("New Vector Artwork") { tabs.new(DesignWorkspace.vector.newDocument()) }
            Button("Open…") {
                let panel = NSOpenPanel(); panel.allowedContentTypes = Design.readableContentTypes + CanvasDocumentImport.contentTypes
                if panel.runModal() == .OK, let url = panel.url {
                    Task { @MainActor in
                        do { try await tabs.open(url) } catch { NSApp.presentError(error) }
                    }
                }
            }.keyboardShortcut("o")
            Divider()
            Button("Join Live Document…") { JoinRequest.shared.show() }
            Button("New Design Tab") { tabs.new() }.keyboardShortcut("t")
            Button("Next Design Tab") { DocumentTabs.shared.cycle(1) }.keyboardShortcut(.tab, modifiers: .control).disabled(actions == nil)
            Button("Previous Design Tab") { DocumentTabs.shared.cycle(-1) }.keyboardShortcut(.tab, modifiers: [.control,.shift]).disabled(actions == nil)
            Button("Projects") { if DocumentTabs.shared.items.isEmpty { openWindow(id:"projects") } else { DocumentTabs.shared.showHome() } }.keyboardShortcut("1",modifiers:[.command,.option])
            Button("New from Phase Study") {
                do {
                    guard let url = Bundle.main.url(forResource: "Phase Study", withExtension: "creativeroom") else { throw CocoaError(.fileNoSuchFile) }
                    let sample = try Design.decode(Data(contentsOf: url))
                    tabs.new(sample)
                } catch { NSApp.presentError(error) }
            }
        }
        CommandGroup(replacing:.saveItem) {
            Button("Save") {
                _ = tabs.workspaceWindow?.makeFirstResponder(nil)
                if let doc = tabs.current?.document {
                    if let sync = doc.serverSync { sync.flush(doc); sync.refresh() }
                    else if doc.room.serverSession == nil { doc.save(nil) }
                }
            }.keyboardShortcut("s").disabled(tabs.current == nil || (tabs.current?.document.room.serverSession != nil && tabs.current?.document.serverSync == nil))
            Button(tabs.current?.document.room.serverSession == nil && tabs.current?.document.serverSync == nil ? "Save As…" : "Save Local Copy…") {
                _ = tabs.workspaceWindow?.makeFirstResponder(nil)
                if let doc = tabs.current?.document {
                    if doc.room.serverSession != nil || doc.serverSync != nil { doc.saveTo(nil) } else { doc.saveAs(nil) }
                }
            }.keyboardShortcut("s",modifiers:[.command,.shift]).disabled(tabs.current == nil)
            Button("Close Design Tab") { if let id = tabs.active { tabs.close(id) } }
                .keyboardShortcut("w").disabled(tabs.current == nil)
        }
        CommandGroup(replacing:.undoRedo) {
            Button("Undo") { historyManager(redo: false)?.undo() }.keyboardShortcut("z")
                .disabled(historyManager(redo: false) == nil)
            Button("Redo") { historyManager(redo: true)?.redo() }.keyboardShortcut("z",modifiers:[.command,.shift])
                .disabled(historyManager(redo: true) == nil)
        }
        CommandGroup(after: .pasteboard) {
            Button("Paste over selection") { actions?.run(.pasteOver) }.keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(actions == nil || NSApp.keyWindow?.firstResponder is NSTextView)
            Button("Paste to replace") { actions?.run(.replace) }.keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(actions?.hasSelection != true)
        }
        CommandGroup(after: .importExport) {
            if let exportDeck = actions?.exportDeck {
                Menu("Export Slide Deck") {
                    ForEach(SlideFormat.allCases, id: \.self) { format in
                        Button(format.title) { exportDeck(format) }
                    }
                }
            }
            Button("Import Media or Documents…") { actions?.importImage() }.keyboardShortcut("i", modifiers: [.command, .shift]).disabled(actions == nil)
            Button("Export as PNG…") { actions?.exportPNG() }.keyboardShortcut("e", modifiers: [.command, .shift]).disabled(actions == nil)
        }
        CommandGroup(after: .sidebar) {
            Button("Show / Hide Rulers") { actions?.run(.rulers) }.keyboardShortcut("r",modifiers:.shift).disabled(actions == nil)
            Button("Quick Commands…") { actions?.quickCommands() }.keyboardShortcut("k").disabled(actions == nil)
            Button("Show / Hide Panels") { actions?.run(.panels) }.keyboardShortcut("\\").disabled(actions == nil)
            Button("Zoom to Fit") { actions?.run(.fit) }.disabled(actions == nil)
            Button("Zoom to Selection") { actions?.fitSelection() }.disabled(actions?.hasSelection != true)
        }
        CommandMenu("Object") {
            Button("Use as Mask") { actions?.run(.mask) }.keyboardShortcut("m",modifiers:[.command,.control]).disabled(actions?.canAlign != true)
            Button("Select Inverse") { actions?.run(.inverse) }.keyboardShortcut("a", modifiers: [.command,.shift]).disabled(actions == nil)
            Menu("Select All Same") {
                ForEach([CanvasCommand.sameType,.sameFill,.sameStroke,.sameEffects,.sameText,.sameFont,.sameInstance], id: \.self) { action in
                    Button(action.rawValue) { actions?.run(action) }
                }
            }.disabled(actions?.hasSelection != true)
            Button("Tidy Up") { actions?.run(.tidy) }.disabled(actions?.canAlign != true)
            Button("Select Matching Layers") { actions?.run(.matching) }.keyboardShortcut("a", modifiers: [.option, .command]).disabled(actions?.hasSelection != true)
            Button("Rename Layer") { actions?.run(.rename) }.keyboardShortcut("r").disabled(actions?.single != true)
            Button("Duplicate") { actions?.run(.duplicate) }.keyboardShortcut("d").disabled(actions?.hasSelection != true)
            Button("Delete Layers") { actions?.run(.remove) }.disabled(actions?.hasSelection != true)
            Divider()
            Button("Group Selection") { actions?.run(.group) }.keyboardShortcut("g").disabled(actions?.hasSelection != true)
            Button("Ungroup / Remove Frame") { actions?.run(.ungroup) }.keyboardShortcut("g", modifiers: [.command,.shift]).disabled(actions?.frame != true)
            Button("Frame Selection") { actions?.run(.frame) }.keyboardShortcut("g", modifiers: [.command,.option]).disabled(actions?.hasSelection != true)
            Button("Add Auto Layout") { actions?.run(.layout) }.disabled(actions?.hasSelection != true)
            Button("Create Component") { actions?.run(.component) }.keyboardShortcut("k", modifiers: [.command,.option]).disabled(actions?.hasSelection != true)
        }
        CommandMenu("Text") {
            Button("Bold") { NSApp.sendAction(Selector(("toggleBoldface:")),to:nil,from:nil) }.keyboardShortcut("b")
            Button("Italic") { NSApp.sendAction(Selector(("toggleItalics:")),to:nil,from:nil) }.keyboardShortcut("i")
            Button("Underline") { NSApp.sendAction(#selector(NSTextView.underline(_:)),to:nil,from:nil) }.keyboardShortcut("u")
            Button("Fonts…") { NSFontManager.shared.orderFrontFontPanel(nil) }.keyboardShortcut("t",modifiers:[.command,.option])
            Divider()
            Button("Edit Text") { actions?.run(.editText) }.disabled(actions?.single != true || actions?.text != true)
            Divider()
            ForEach(TextAlignmentChoice.allCases, id: \.self) { item in
                Button(item == .justified ? "Justify" : "Align " + item.rawValue.capitalized) {
                    actions?.textAlign(item)
                }.disabled(actions?.text != true)
            }
        }
        CommandMenu("Arrange") {
            Button("Bring Forward") { actions?.run(.forward) }.keyboardShortcut("]").disabled(actions?.hasSelection != true)
            Button("Send Backward") { actions?.run(.backward) }.keyboardShortcut("[").disabled(actions?.hasSelection != true)
            Button("Bring to Front") { actions?.run(.front) }.keyboardShortcut("]", modifiers: [.command,.option]).disabled(actions?.hasSelection != true)
            Button("Send to Back") { actions?.run(.back) }.keyboardShortcut("[", modifiers: [.command,.option]).disabled(actions?.hasSelection != true)
            Divider()
            ForEach(AlignmentAction.allCases, id: \.self) { action in
                Button(action.rawValue) { actions?.align(action) }.disabled(actions?.canAlign != true)
            }
            Divider()
            Button("Distribute Horizontal Spacing") { actions?.distribute(true) }.disabled(actions?.canDistribute != true)
            Button("Distribute Vertical Spacing") { actions?.distribute(false) }.disabled(actions?.canDistribute != true)
        }
    }
}
