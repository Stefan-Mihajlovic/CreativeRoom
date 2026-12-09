import SwiftUI
import UniformTypeIdentifiers
import Combine
import PDFKit

struct Editor: View {
    @ObservedObject private var tabs = DocumentTabs.shared
    @Binding var document: Design
    var title: String
    let room: LiveRoom?
    let commentOnly: Bool
    @State private var jumpLayer: UUID?
    @StateObject private var designChat = DesignChatState()
    @State private var documentChat = false
    @FocusState private var headerFocused: Bool
    @State private var restoreLast = false
    @State private var historyProvider: String?
    @State private var headerPrompt = ""
    @State private var animationPreview: SlideAnimationPreview?
    @State private var pendingPrompt: PendingDesignPrompt?
    @State private var designAssistantOpen = false
    @State private var quickCommandsOpen = false
    @State private var accessibilityOpen = false
    @State private var mockupStudioOpen = false
    @State private var followedCamera: RoomCamera?
    let chatDocumentID: UUID
    let viewport: DocumentViewportStore?
    init(document: Binding<Design>, title: String, documentSession: UUID = UUID(), chatDocumentID: UUID? = nil, viewport: DocumentViewportStore? = nil, room: LiveRoom? = nil, commentOnly: Bool = false) {
        self.commentOnly = commentOnly
        self.room = room
        _document = document
        self.title = title
        self.documentSession = documentSession
        self.chatDocumentID = chatDocumentID ?? documentSession
        self.viewport = viewport
        if let view = viewport?.current, let page = document.wrappedValue.boards.first(where: { $0.id == view.page }) {
            _activeID = State(initialValue: page.id)
            _selection = State(initialValue: view.selection.intersection(page.layers.map(\.id)))
            _cameraZoom = State(initialValue: CameraZoom(value: view.zoom))
        }
    }

    @State private var documentTool: DocumentTool?
    @State private var propertySource: Layer?
    @State private var searchingLayers = false
    @State private var layerQuery = ""
    @FocusState private var searchFocused: Bool
    @State private var devMode = false
    @State private var prototypeMode = false
    @State private var editingInteraction: UUID?
    @State private var previewFrame: UUID?
    @State private var device: PreviewDevice = .automatic
    @State private var systemBars = true
    @StateObject private var player = PrototypePlayer()
    @State private var activeID: UUID?
    @State private var selection: Set<UUID> = []
    @State private var characterSelection: CanvasTextSelection?
    @State private var smartMarked: Set<UUID> = []
    var documentSession = UUID()
    @StateObject private var vectorTools = VectorToolState()
    @State private var vectorOutline = false
    @State private var vectorOperation: VectorStudioOperation?
    @State private var pendingVectorTool: VectorTool?
    @State private var tool = Tool.select
    @State private var toolBeforeComment = Tool.select
    @State private var cameraZoom = CameraZoom()
    @State private var commentRequest: CommentRequest?
    @State private var fitRequest = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var panelLayout = PanelLayout()
    @State private var showLayers = true
    @State private var showInspector = true
    @State private var layerEditRequest: UUID?
    @State private var crop: ImageCropSession?
    @State private var shaderSelection: UUID?
    @State private var paintRows: PaintRows?
    @State private var focusRequest = UUID()
    @State private var fitSelection = false
    @State private var layerReveal: LayerReveal?
    @State private var collapsed: Set<UUID> = []
    @State private var renamingLayer: UUID?
    @State private var renamingPage: UUID?
    @State private var nameUnderPointer: UUID?
    @State private var layerHover = LayerHover()
    @State private var dragRoots: Set<UUID> = []
    private static let layerRowHeight: CGFloat = 31
    private static let layerRowPadding: CGFloat = 1
    @State private var dropMark: LayerDropSlot?
    @State private var selectionAnchor: UUID?
    @State private var notesWriter: NotesWriterRequest?
    @State private var exportingSlides = false
    @State private var slideSelectionAnchor: UUID?
    @AppStorage("CreativeRoom.showSpeakerNotes") private var showSpeakerNotes = true
    @State private var errorMessage: String?
    @State private var confirmDeleteBoard = false
    @State private var individualCornersOpen = false
    @State private var variableLibraryOpen = false
    @State private var libraryOpen = false
    @State private var versionsOpen = false
    @State private var stylesOpen = false
    @State private var replacingMixedFills = false
    @State private var pendingFill = LayerPaint("FFFFFF")
    @State private var propertyName = ""
    @State private var addPropertyTo: UUID?

    private var index: Int { document.boards.firstIndex { $0.id == activeID } ?? 0 }
    private var board: Artboard { document.boards[index] }
    @State private var sceneIndex = EditorSceneIndex()
    private var scene: PageScene { sceneIndex.scene(board) }
    private var screens: [Layer] {
        _ = sceneIndex.scene(board)
        return sceneIndex.screens
    }
    private var selected: [Layer] {
        sceneIndex.inspectedLayers(board, selected: selection).selected
    }
    private var editable: [Layer] {
        guard !commentOnly, !devMode else { return [] }
        return sceneIndex.inspectedLayers(board, selected: selection).editable
    }
    @AppStorage(StudioTheme.preference) private var theme = StudioTheme.device
    private var accent: Color { theme.accent ?? Color(nsColor: NSColor(hex: "7955E5")) }

    private var cameraUpdates: AnyPublisher<RoomCamera,Never> {
        room?.followUpdates.eraseToAnyPublisher() ?? Empty<RoomCamera,Never>().eraseToAnyPublisher()
    }

    private func followCamera(_ camera: RoomCamera) {
        guard document.boards.contains(where:{ $0.id == camera.page }) else { return }
        if board.id != camera.page { activeID = camera.page }
        followedCamera = camera
        cameraZoom.report(camera.zoom)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                DocumentStrip(id: documentSession)
                WindowHeaderDrag().frame(height:WorkspaceChrome.height).frame(minWidth:32,maxWidth:.infinity)
                if !commentOnly && !devMode { documentToolsMenu }
                if !commentOnly { iconButton("hexagon", "Design variables") { variableLibraryOpen = true } }
                if let room { LiveControls(room:room) }
                if !commentOnly {
                    iconButton("square.grid.2x2", "Styles and libraries") { stylesOpen = true }
                    iconButton("clock.arrow.circlepath", "Version history") { versionsOpen = true }
                    iconButton("accessibility", "Check accessibility") { accessibilityOpen = true }
                    iconButton("cube.transparent", "Mockup Studio") { mockupStudioOpen = true }.disabled(devMode)
                }
                iconButton("sidebar.left", "Toggle layers") { showLayers.toggle() }
                if !commentOnly { iconButton("photo.badge.plus", "Import media or documents", importImage).disabled(devMode) }
                presentButton(document.workspace == .slides ? "Present slides" : "Present prototype").disabled(screenID == nil)
                iconButton("sidebar.right", "Toggle inspector") { showInspector.toggle() }
                AvailableUpdateButton()
            }.padding(.leading,WorkspaceChrome.leading).padding(.trailing,12).frame(height:WorkspaceChrome.height)
            Divider()
            workspace
        }
        .ignoresSafeArea(.container, edges: .top)
        .background { DocumentTabHost(); EditorMenuBridge(id:documentSession, actions:actions) }
        .sheet(item: $notesWriter) { request in
            NotesWriter(request: request, source: { document }) { drafts, targets in
                guard !commentOnly, !devMode, let tab = tabs.current, tab.id == documentSession,
                      !tab.document.room.commentOnly, tab.document.room.phase != .joining else {
                    throw AssistantError("Return to the editable presentation to write notes.")
                }
                let next = try request.applying(drafts, targets: targets, to: tab.document.design)
                guard next != tab.document.design else { return }
                let reply = UUID()
                if !tab.document.applyAssistantChange(next, reply: reply) {
                    throw AssistantError("The presentation could not save the notes.")
                }
                if let thread = request.chatThread {
                    let message = drafts.count == 1 ? "Updated speaker notes for this slide." : "Updated speaker notes for \(drafts.count) slides."
                    designChat.append(.assistant, message, in: thread, id: reply)
                }
            }
        }
        .sheet(item: $documentTool) { tool in documentToolSheet(tool) }
        .sheet(item:$vectorOperation) { operation in
            VectorStudioPanel(operation:operation,page:board,selection:selection) { result in
                vectorTools.finish()
                if commitBoard(result.page) { selection = result.selection }
            }
        }
        .onChange(of:vectorTools.layerID) { _, id in
            if id != nil, let pending = pendingVectorTool { pendingVectorTool = nil; vectorTools.choose(pending) }
        }
        .sheet(isPresented:$accessibilityOpen) {
            AccessibilityReview(page:board, background:board.canvasBackground(dark:colorScheme == .dark,theme:theme)) { id in
                accessibilityOpen = false
                selection = [id]
                fit(true)
            }
        }
        .sheet(isPresented:$mockupStudioOpen) {
            let target = editable.count == 1 && editable.first?.mockup != nil ? editable.first : nil
            MockupStudio(page:board,selection:selection,recipe:target?.mockup) { recipe, data in
                let bounds = selected.isEmpty ? nil : selected.reduce(CGRect.null) { $0.union(scene.byID[$1.id]?.visualRect ?? $1.rect) }
                let (page,id) = recipe.placing(png:data,in:board,replacing:target?.id,beside:bounds)
                if commitBoard(page) { selection = [id]; fit(true) }
            }
        }
        .sheet(isPresented: $variableLibraryOpen) { VariableLibrary(design: $document) }
        .sheet(isPresented:$stylesOpen) { StyleLibraryPanel(design:$document,selection:selection,page:board.id) }
        .sheet(isPresented:$versionsOpen) { VersionHistoryPanel(design:$document,identity:chatDocumentID) }
        .sheet(isPresented:$quickCommandsOpen) { QuickCommandPicker(results:quickResults) }
        .onReceive(cameraUpdates, perform: followCamera)
        .onChange(of: room?.following) { if room?.following == nil { followedCamera = nil } }
        .onChange(of: board) { _, page in crop = nil; player.update(page, pages: document.boards) }
        .onChange(of: paintRows) { crop = nil; if paintRows != nil { shaderSelection = nil } }
        .onDisappear { player.close() }
        .onChange(of: tool) { paintRows = nil; shaderSelection = nil }
        .onChange(of: prototypeMode) { paintRows = nil; shaderSelection = nil }
        .frame(minWidth: 860, minHeight: 540)
        .alert("Add variant property",isPresented:Binding(get:{ addPropertyTo != nil },set:{ if !$0 { addPropertyTo = nil } })) {
            TextField("Property name",text:$propertyName)
            Button("Add") { if let family = addPropertyTo { addProperty(family) } }
            Button("Cancel",role:.cancel) {}
        }
        .alert("CreativeRoom", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") {}
        } message: { Text(errorMessage ?? "") }
        .confirmationDialog("Delete \(board.name)?", isPresented: $confirmDeleteBoard) {
            Button("Delete Page", role: .destructive) {
                guard document.boards.count > 1 else { return }
                var design = document
                let removed = Set(design.boards.remove(at: index).layers.map(\.id))
                for i in design.boards.indices { design.boards[i].clearPrototypeDestinations(removed) }
                design.syncInstances()
                document = design
                switchBoard(document.boards[0].id)
            }
        }
        .onChange(of: board.id) {
            if let pendingPrompt { headerPrompt = pendingPrompt.text; self.pendingPrompt = nil }
            selectionAnchor = nil; selection = []; collapsed = []; layerReveal = nil; renamingLayer = nil; layerHover.reset()
            if let jumpLayer {
                self.jumpLayer = nil
                revealMatch(jumpLayer)
            } else if room?.following == nil { fit(false) }
        }
        .onChange(of: selection) { _, ids in
            if designAssistantOpen && !ids.isEmpty {
                documentChat = false
            }
            if let queued = pendingPrompt, queued.selection != ids {
                headerPrompt = queued.text
                pendingPrompt = nil
            }
            if let span = characterSelection, ids != [span.layerID] { characterSelection = nil }
            smartMarked = []
            if ids.count <= 1 { selectionAnchor = ids.first }
            paintRows = nil
            shaderSelection = nil
            previewFrame = nil
            let scene = self.scene
            for id in ids { collapsed.subtract(scene.ancestors(of:id)) }
        }
    }

    private var workspace: some View {
        EditorSplitLayout(
            layout: panelLayout,
            showLayers: showLayers,
            showInspector: showInspector,
            assistantOpen: designAssistantOpen,
            reduceMotion: reduceMotion,
            left: Group {
                if commentOnly {
                    VStack(alignment:.leading) {
                        Text("Pages").font(.headline).padding(.vertical,8)
                        ForEach(document.boards) { page in
                            Button { switchBoard(page.id) } label: {
                                Label(page.name,systemImage:"doc").frame(maxWidth:.infinity,alignment:.leading)
                                    .padding(6).contentShape(Rectangle())
                                    .background(page.id == board.id ? accent.opacity(0.2) : .clear,in:RoundedRectangle(cornerRadius:5))
                            }.buttonStyle(.plain)
                        }
                        Spacer()
                    }.padding(12).background(theme.sidebar)
                } else { sidebar }
            },
            header: HStack {
                Image(systemName: "square.dashed").foregroundStyle(.secondary)
                Text(board.name).lineLimit(1)
                Spacer()
                if !commentOnly {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkle").foregroundStyle(accent)
                            .shadow(color: headerFocused ? accent.opacity(0.7) : .clear, radius: 3)
                            .scaleEffect(headerFocused && !reduceMotion ? 1.18 : 1)
                            .contentShape(Rectangle()).onTapGesture { headerFocused = true }
                        TextField(selection.isEmpty ? "Ask about this design…" : "Ask about the selection…", text: $headerPrompt)
                            .textFieldStyle(.plain).focused($headerFocused).onSubmit(submitDocumentPrompt)
                        Button(action: submitDocumentPrompt) { Image(systemName: "arrow.up.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Send prompt")
                            .opacity(canSubmitPrompt ? 1 : 0.36).disabled(!canSubmitPrompt)
                    }.padding(.horizontal, 8).frame(maxWidth: 360, minHeight: 26)
                        .background {
                            RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.06))
                                .contentShape(Rectangle()).onTapGesture { headerFocused = true }
                        }
                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(headerFocused ? accent.opacity(0.65) : .clear).allowsHitTesting(false) }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: headerFocused)
                    Button(action: openLastConversation) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .frame(width: 28, height: 26).contentShape(Rectangle())
                    }.buttonStyle(.borderless).help("Last conversation").accessibilityLabel("Last conversation")
                        .disabled(designChat.sending || pendingPrompt != nil)
                    Spacer(minLength: 0)
                }
                ZoomControl(camera:cameraZoom,hasSelection:!selection.isEmpty,fit:fit, stopFollowing:{ room?.follow(nil) })
            }.font(.callout).padding(.horizontal,16).frame(height: 40),
            canvas: DesignCanvas(board: board, vectorToolState: vectorTools, paintRows: $paintRows, shaderSelection:$shaderSelection, selection: $selection, marked:$smartMarked, tool: commentOnly ? .constant(tool == .hand ? .hand : .comment) : $tool, camera: cameraZoom, fitRequest: fitRequest, documentSession: documentSession, viewport: viewport, room:room, followedCamera: room?.following == nil ? nil : followedCamera, crop: $crop, finishCrop: finishCrop,
                                 commentRequest:commentRequest, didPlaceComment: {
                                     if tool == .comment { activateTool(toolBeforeComment) }
                                 }, commit: commitCanvasEdit, fitSelection: fitSelection, focusRequest: focusRequest, layerEditRequest: layerEditRequest,
                                 layerHover: layerHover, renameLayer: renameLayer,
                                 command: performCanvasCommand, changeTool: { activateTool($0) }, wrapInStack:{ wrap(true) }, dropMedia: { importMedia($0, at:$1) }, mediaActive: (tabs.active == documentSession) && !player.presenting, openDesignChat: commentOnly || devMode ? nil : openDesignChat, revealLayer: revealCanvasLayer, inspecting: devMode, connectPrototype: prototypeMode && !devMode && !commentOnly ? connectPrototype : nil, outlineView:document.workspace == .vector && vectorOutline, animationPreview: animationPreview, textSelectionChanged: { characterSelection = $0 }, onCanvasReady: { panelLayout.attach(canvas: $0) })
                .clipped()
                .accessibilityLabel("Design canvas"),
            shelf: Group {
                if crop != nil {
                    HStack(spacing: 12) {
                        Label("Crop", systemImage: "crop")
                        Button("Cancel") { finishCrop(false) }
                        Button("Done") { finishCrop(true) }.buttonStyle(.borderedProminent)
                    }.padding(8).background { ToolShelfSurface(cornerRadius: 9) }.padding(.bottom, 12)
                } else if !devMode {
                    VStack(spacing: 6) {
                        if vectorTools.layerID != nil && !commentOnly {
                            VectorToolShelf(state: vectorTools, studio: document.workspace == .vector)
                                .transition(reduceMotion ? .opacity : .offset(y: 7).combined(with: .opacity))
                        }
                        ToolShelf(vectorWorkspace: document.workspace == .vector, tool: commentOnly && tool != .hand ? .comment : tool,
                            activate: { next in
                                activateTool(next,exitPointEditing:document.workspace == .vector)
                            }, commentOnly: commentOnly, vectorActions: VectorStudioActions(
                                canEdit:selected.contains { $0.kind.supportsPointEditing },outline:vectorOutline,
                                choose:chooseVectorTool,operation:{ vectorOperation = $0 },combine:{ operation in
                                    var page = board
                                    do { let id = try operation.applyLive(to:&page,selection:selection); if commitBoard(page) { selection = [id] } }
                                    catch { errorMessage = error.localizedDescription }
                                },toggleOutline:{ vectorOutline.toggle() }), vectorState: vectorTools)
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 12)
                    .animation(.easeOut(duration: reduceMotion ? 0.1 : 0.18), value: vectorTools.layerID != nil)
                }
            },
            right: Group {
                if commentOnly {
                    ScrollView { CommentList(threads:board.comments ?? []) { commentRequest = CommentRequest(thread:$0) }.padding(14) }
                        .background(theme.sidebar)
                } else if designAssistantOpen {
                    assistantPanel.background(theme.sidebar)
                } else { inspector }
            }.environment(\.beginImageCrop, selection.count == 1 && paintRows?.indices.count == 1 ? {
                if let session = ImageCropSession(paintRows, selection: selection, page: board) {
                    crop = session
                    focusRequest = UUID()
                }
            } : nil)
        )
    }

    private var canSubmitPrompt: Bool {
        !headerPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingPrompt == nil &&
        (selection.isEmpty || (selection.count == 1 && editable.count == 1)) &&
        !designChat.sending && (!designAssistantOpen || designChat.panelReady) && !commentOnly && room?.phase != .joining
    }

    private func openLastConversation() {
        let parts = designChat.lastSavedKey(for: chatDocumentID)?.components(separatedBy: "/")
        historyProvider = parts.flatMap { $0.count >= 5 ? $0[3] : nil }
        restoreLast = true
        documentChat = true
        devMode = false
        showInspector = true
        designAssistantOpen = true
    }

    private func submitDocumentPrompt() {
        guard canSubmitPrompt else { return }
        restoreLast = false
        let prompt = headerPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingPrompt = PendingDesignPrompt(text: prompt, page: board.id, selection: selection)
        headerFocused = false
        headerPrompt = ""
        devMode = false
        documentChat = selection.isEmpty
        designAssistantOpen = true
        showInspector = true
    }

    private func openDesignChat() {
        historyProvider = nil
        restoreLast = false
        if let pendingPrompt { headerPrompt = pendingPrompt.text; self.pendingPrompt = nil }
        devMode = false
        documentChat = false
        designAssistantOpen = true
        showInspector = true
    }

    private var assistantPanel: some View {
        ChatGPTDesignPanel(chat: designChat, documentID: chatDocumentID, pageID: board.id, selected: selection.count == 1 ? editable.first : nil,
                           documentScope: $documentChat, pendingPrompt: $pendingPrompt, historyProvider: $historyProvider, restoreLast: $restoreLast, boards: document.boards, restoreScope: { page, layer in
            documentChat = layer == nil
            if let page, let layer {
                if page == board.id { revealMatch(layer) }
                else { jumpLayer = layer; switchBoard(page) }
            }
        }, target: {
            if documentChat && !commentOnly { return AssistantTarget(document: document, page: board) }
            guard !commentOnly, selection.count == 1, let id = selection.first else {
                throw AssistantError("Select an unlocked frame or layer.")
            }
            return try AssistantTarget(board: board, root: id, workspace: document.workspace ?? .design)
        }, apply: { edits, target, reply in
            guard !commentOnly, room?.commentOnly != true, room?.phase != .joining,
                  tabs.active == documentSession, let page = document.boards.first(where: { $0.id == target.pageID }) else {
                throw AssistantError("The original page is no longer available for editing.")
            }
            // Apply to the scope captured at Send, even if another layer is now selected.
            let updated = try edits.applied(to: page, target: target)
            if updated == page, !edits.operations.isEmpty {
                throw AssistantReferenceProblem(details: "The proposal made no change to the selected layers. Check the requested values.")
            }
            if updated != page, !commitBoard(updated, assistantReply: reply) {
                throw AssistantError(errorMessage ?? "This document could not accept the edit.")
            }
        }, openNotesWriter: document.workspace == .slides && !commentOnly && !devMode ? { request in
            notesWriter = request
        } : nil, close: {
            if let pendingPrompt { headerPrompt = pendingPrompt.text; self.pendingPrompt = nil }
            designAssistantOpen = false
            historyProvider = nil
            restoreLast = false
        })
    }

    private var sidebar: some View {
        VStack(alignment: .leading,spacing: 0) {
            HStack {
                Text("Pages").font(.headline)
                Spacer()
                iconButton("plus", "Add page") {
                    var new = Artboard(background: Artboard.defaultCanvasBackground)
                    new.name = "Page \(document.boards.count+1)"
                    document.boards.append(new)
                    switchBoard(new.id)
                }
            }.padding(.horizontal,17).padding(.top,14)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(document.boards) { item in
                        HStack(spacing: 6) {
                            Image(systemName: "doc")
                            if renamingPage == item.id {
                                InlineName(name: item.name) { value in
                                    if let value, let i = document.boards.firstIndex(where: { $0.id == item.id }) {
                                        document.boards[i].name = value
                                    }
                                    renamingPage = nil
                                }.frame(height: 23)
                            } else {
                                Text(item.name).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                        }.padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
                        .background(item.id == board.id ? accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .simultaneousGesture(TapGesture(count: 2).onEnded { renamingPage = item.id })
                        .onHover { inside in trackName(item.id, inside: inside) }
                        .onTapGesture { if item.id != board.id { switchBoard(item.id) } }
                        .accessibilityElement(children: renamingPage == item.id ? .contain : .combine)
                        .accessibilityAddTraits(renamingPage == item.id ? [] : .isButton)
                        .accessibilityAction { if item.id != board.id { switchBoard(item.id) } }
                        .contextMenu {
                            Button("Rename Page") { renamingPage = item.id }
                            Button("Delete Page…", role: .destructive) { switchBoard(item.id); confirmDeleteBoard = true }
                                .disabled(document.boards.count <= 1)
                        }
                    }
                }.padding(.horizontal,11).padding(.vertical,7)
            }.frame(maxHeight: min(CGFloat(document.boards.count)*32+15, 145))
            if document.workspace == .slides { slideNavigator }
            Divider()
            Button { libraryOpen.toggle() } label: {
                Label("Components",systemImage:"diamond").frame(maxWidth:.infinity,alignment:.leading)
            }.buttonStyle(.plain).padding(.horizontal,17).frame(height:34)
            .popover(isPresented:$libraryOpen) { componentLibrary }
            Divider()
            HStack(spacing: 5) {
                Text("Layers").font(.headline)
                Spacer()
                Text("\(board.layers.count)").foregroundStyle(.secondary)
                iconButton("magnifyingglass", "Search layers") {
                    searchingLayers.toggle()
                    if !searchingLayers { layerQuery = "" }
                }
            }.padding(.horizontal,17).frame(height: 44)
            if searchingLayers {
                HStack(spacing: 4) {
                    TextField("Search layers", text: $layerQuery)
                        .textFieldStyle(.plain).focused($searchFocused)
                        .onAppear { DispatchQueue.main.async { searchFocused = true } }
                        .onSubmit { if let first = layerMatches.first { revealMatch(first.id) } }
                        .onExitCommand { searchingLayers = false; layerQuery = "" }
                    iconButton("xmark", "Close layer search") { searchingLayers = false; layerQuery = "" }
                }.padding(.leading, 8).background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                    .padding(.horizontal, 12).padding(.bottom, 6)
            }
            if board.layers.isEmpty {
                Text("Press F to draw a frame, or add shapes directly to the page.").font(.callout).foregroundStyle(.secondary).padding(.horizontal,14)
            }
            if searchingLayers && !layerQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                layerSearchResults
            } else {
                let rows = treeRows
                let branches = sceneIndex.selectedBranches(selection)
                LayerTable(ids: sceneIndex.ids, branches: branches, renameID: renamingLayer, reveal: layerReveal,
                           state: LayerTableState(rows: sceneIndex.rowSnapshots, selection: selection, collapsed: collapsed,
                                                  drop: dropMark, dragging: dragRoots, theme: theme),
                           hover: layerHover, rowHeight: Self.layerRowHeight + 2 * Self.layerRowPadding,
                           actions: LayerTableActions(
                               select: { id, flags in selectRow(id, flags: flags) },
                               rename: { id in startSidebarRename(id) },
                               toggleFrame: { id in collapsed.formSymmetricDifference([id]) },
                               toggleLock: { id in edit(id) { $0.locked.toggle() } },
                               toggleVisibility: { id in edit(id) { $0.visible.toggle() } },
                               finishRename: { id, value in
                                   if let value { renameLayer(id, value) }
                                   renamingLayer = nil
                               },
                               drag: { id, locked, point, scrollTo in
                                   handleLayerDrag(id: id, locked: locked, point: point, scrollTo: scrollTo)
                               },
                               drop: { point in handleLayerDrop(point: point) },
                               menu: { index in
                                   guard rows.indices.contains(index) else { return nil }
                                   return NSHostingMenu(rootView: layerMenu(rows[index]))
                               }
                           ))
            }
            Spacer(minLength: 0)
        }.background(theme.sidebar)
        .background {
            SidebarPressure(target: showLayers && renamingLayer == nil && renamingPage == nil ? nameUnderPointer : nil) { id in
                if document.boards.contains(where: { $0.id == id }) { renamingPage = id }
                else { startSidebarRename(id) }
            }
        }
    }

    private var layerMatches: [PlacedLayer] {
        let query = layerQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return self.scene.ordered.reversed().filter { $0.layer.name.localizedCaseInsensitiveContains(query) }
    }

    private var layerSearchResults: some View {
        let matches = layerMatches
        let scene = self.scene
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if matches.isEmpty {
                    Text("No matching layers").font(.callout).foregroundStyle(.secondary).padding(8)
                }
                ForEach(matches) { item in
                    let parentsOfLayer = scene.ancestors(of: item.id)
                    Button { revealMatch(item.id) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: item.layer.icon).frame(width: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.layer.name).lineLimit(1)
                                let parents = parentsOfLayer.reversed().compactMap { scene.byID[$0]?.layer.name }
                                Text(([board.name] + parents).joined(separator: " › ")).font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                            }
                        }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                            .background {
                                SearchLayerHighlight(id: item.id, hover: layerHover, accent: accent, selected: selection.contains(item.id),
                                                     inBranch: !selection.isDisjoint(with: parentsOfLayer))
                            }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 10)
        }
    }

    private func revealMatch(_ id: UUID) {
        selection = [id]
        selectionAnchor = id
        collapsed.subtract(self.scene.ancestors(of: id))
        fit(true)
    }

    private func trackName(_ id: UUID, inside: Bool) {
        if inside { nameUnderPointer = id } else if nameUnderPointer == id { nameUnderPointer = nil }
    }

    private func startSidebarRename(_ id: UUID) {
        guard !devMode else { return }
        guard self.scene.byID[id]?.locked == false else { return }
        selection = [id]
        collapsed.subtract(self.scene.ancestors(of: id))
        showLayers = true
        renamingLayer = id
    }

    private func renameLayer(_ id: UUID, _ value: String) {
        guard self.scene.byID[id]?.locked == false else { return }
        edit(id) { $0.name = value }
    }

    @ViewBuilder private func layerMenu(_ row: PlacedLayer) -> some View {
        let id = row.id
        let targets: Set<UUID> = selection.contains(id) ? selection : [id]
        let single = targets.count == 1
        if single {
            Button("Rename") { startSidebarRename(id) }.keyboardShortcut(CanvasCommand.rename.shortcut).disabled(row.locked)
            if row.layer.kind == .text {
                Button("Edit Text") { selection = [id]; requestLayerEditing(id) }.keyboardShortcut(CanvasCommand.editText.shortcut).disabled(row.locked)
            }
        }
        ForEach([CanvasCommand.copy, .paste, .pasteOver, .replace, .duplicate, .group, .frame, .layout, .component, .forward, .backward, .front, .back], id: \.self) { action in
            Button(action.rawValue) { selection = targets; performCanvasCommand(action) }
                .keyboardShortcut(action.shortcut).disabled(action != .copy && row.locked)
        }
        if single && row.layer.kind == .frame {
            Button("Ungroup / Remove Frame") { selection = targets; ungroup() }.keyboardShortcut(CanvasCommand.ungroup.shortcut).disabled(row.locked)
        }
        Divider()
        Button(row.layer.locked ? "Unlock Layer" : "Lock Layer") { edit(id) { $0.locked.toggle() } }
        Button(row.layer.visible ? "Hide Layer" : "Show Layer") { edit(id) { $0.visible.toggle() } }
        Button("Delete", role: .destructive) { selection = targets; remove() }.keyboardShortcut(CanvasCommand.remove.shortcut).disabled(row.locked)
    }

    private var screenID: UUID? {
        if let previewFrame, screens.contains(where: { $0.id == previewFrame }) { return previewFrame }
        if let start = board.startingFrame, screens.contains(where: { $0.id == start }) { return start }
        if let id = selected.first?.id {
            let path = [id] + self.scene.ancestors(of: id)
            if let match = path.first(where: { candidate in screens.contains { $0.id == candidate } }) { return match }
        }
        return screens.first?.id
    }

    private func revealCanvasLayer(_ id: UUID) {
        collapsed.subtract(scene.ancestors(of: id))
        if !layerQuery.isEmpty { layerQuery = "" }
        layerReveal = LayerReveal(target: id)
    }

    private var documentToolsMenu: some View {
        Menu {
            Button("Find and replace…") { documentTool = .find }.keyboardShortcut("f", modifiers: [.command, .option])
            Button("Replace fonts…") { documentTool = .fonts }
            Button("Rename selected layers…") { documentTool = .rename }.disabled(editable.isEmpty)
            Divider()
            Button("Copy layer properties") { if let item = editable.first { CopiedProperties.copy(item) } }.disabled(editable.count != 1)
            Button("Paste selected properties…") { showPasteProperties() }.disabled(editable.isEmpty)
            if document.workspace == .slides {
                Divider()
                Button("Slide overview…") { documentTool = .slides }
                Button("Insert slide number") { insertSlideNumber() }.disabled(screenID == nil)
                Button("Number all slides") { insertSlideNumber(all: true) }
                Toggle("Show speaker notes when presenting", isOn: $showSpeakerNotes)
                Button("Present with speaker notes") { present(withNotes: true) }.disabled(screenID == nil)
            }
        } label: { Image(systemName: "wrench.and.screwdriver") }
            .menuStyle(.borderlessButton).fixedSize().help("Document tools").accessibilityLabel("Document tools")
    }
    private func showPasteProperties() {
        guard let source = CopiedProperties.read() else { errorMessage = "Copy layer properties from a source layer first."; return }
        propertySource = source; documentTool = .paste
    }
    private func jumpTo(_ page: UUID, _ layer: UUID) {
        if page == board.id { revealMatch(layer) }
        else { jumpLayer = layer; switchBoard(page) }
    }
    @ViewBuilder private func documentToolSheet(_ tool: DocumentTool) -> some View {
        switch tool {
        case .find, .fonts: DocumentTextSheet(design: $document, tool: tool, reveal: jumpTo)
        case .rename: BatchRenameSheet(layers: editable) { names in editSelection { if let name = names[$0.id] { $0.name = name } } }
        case .paste:
            if let propertySource { PastePropertiesSheet(source: propertySource, targets: editable) { keys in editSelection { CopiedProperties.apply(keys, from: propertySource, to: &$0) } } }
        case .slides:
            SlideOverview(design: $document, export: { ids, format in
                DispatchQueue.main.async { exportSlides(format, selection: ids) }
            }, reveal: jumpTo)
        }
    }

    private func insertSlideNumber(all: Bool = false) {
        let ancestors = selection.union(selection.flatMap { scene.ancestors(of: $0) })
        let target = board.slides.first { ancestors.contains($0.id) }?.id ?? screenID
        let ids = all ? Set(document.boards.flatMap { $0.slides.map(\.id) }) : Set([target].compactMap { $0 })
        var next = document
        let added = next.insertSlideNumbers(on: ids)
        document = next
        if !all, let id = added.first { selection = [id] }
    }

    private var slideNavigator: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Slides").font(.headline)
                if !commentOnly && !devMode { iconButton("rectangle.grid.2x2", "Slide overview") { documentTool = .slides } }
                Spacer()
                if exportingSlides { ProgressView().controlSize(.small).accessibilityLabel("Exporting slide deck") }
                Menu {
                    slideExportChoices
                } label: { Image(systemName: "square.and.arrow.up") }
                    .menuStyle(.borderlessButton).fixedSize().help("Export slide deck")
                    .accessibilityLabel("Export slide deck").disabled(exportingSlides || !document.boards.contains { $0.slides.contains(where: \.visible) })
                iconButton("plus", "Add slide") {
                    var page = board
                    let selectedSlide = selected.first.flatMap { layer in
                        ([layer.id] + scene.ancestors(of: layer.id)).first { id in page.slides.contains { $0.id == id } }
                    }
                    let id = page.addSlide(following: selectedSlide)
                    if commitBoard(page) { selection = [id]; tool = .select; fit(true) }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(board.slides) { slide in
                        Button { selectNavigatorSlide(slide.id) } label: {
                            Label(slide.name, systemImage: "rectangle.on.rectangle").lineLimit(1)
                                .padding(5).frame(maxWidth: .infinity, alignment: .leading)
                                .background(selection.contains(slide.id) ? accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 4))
                        }.buttonStyle(.plain).contextMenu {
                            Button("Move earlier") { moveSlide(slide.id, by: -1) }.disabled(slide.id == board.slides.first?.id)
                            Button("Move later") { moveSlide(slide.id, by: 1) }.disabled(slide.id == board.slides.last?.id)
                        }
                    }
                }
            }.frame(maxHeight: min(150, CGFloat(board.slides.count) * 30))
        }.padding(.horizontal, 15)
    }

    private func selectNavigatorSlide(_ id: UUID) {
        let ids = board.slides.map(\.id)
        if NSEvent.modifierFlags.contains(.shift), let anchor = slideSelectionAnchor,
           let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: id) {
            selection = Set(ids[min(a,b)...max(a,b)])
        } else if NSEvent.modifierFlags.contains(.command) {
            selection.formIntersection(ids)
            if !selection.insert(id).inserted { selection.remove(id) }
            slideSelectionAnchor = id
        } else {
            selection = [id]
            slideSelectionAnchor = id
        }
        if !selection.isEmpty { fit(true) }
    }

    private func moveSlide(_ id: UUID, by offset: Int) {
        let slides = board.slides
        guard let current = slides.firstIndex(where: { $0.id == id }), slides.indices.contains(current + offset),
              let i = board.layers.firstIndex(where: { $0.id == id }),
              let j = board.layers.firstIndex(where: { $0.id == slides[current + offset].id }) else { return }
        changeBoard { $0.layers.swapAt(i, j) }
    }

    private var slideExportChoices: some View {
        ForEach(SlideFormat.allCases, id: \.self) { format in
            Button(format.title) { exportSlides(format) }
        }
    }

    private func exportSlides(_ format: SlideFormat) {
        let slideIDs = selection.intersection(board.slides.map(\.id))
        exportSlides(format, selection: slideIDs.isEmpty ? nil : slideIDs)
    }
    private func exportSlides(_ format: SlideFormat, selection: Set<UUID>?) {
        guard !exportingSlides else { return }
        let converter = format == .ppt ? SlideExport.libreOffice() : nil
        if format == .ppt && converter == nil {
            errorMessage = "PowerPoint 97–2003 export requires LibreOffice. Install LibreOffice in Applications and export again."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format.rawValue) ?? .data]
        if let selection {
            let count = document.boards.flatMap(\.slides).filter { $0.visible && selection.contains($0.id) }.count
            panel.message = count == 1 ? "Exporting 1 selected slide" : "Exporting \(count) selected slides"
        }
        panel.nameFieldStringValue = title + "." + format.rawValue
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let snapshot = selection.map(document.exportingSlides) ?? document
        exportingSlides = true
        Task { @MainActor in
            defer { exportingSlides = false }
            do { try await SlideExport.write(snapshot, format: format, to: url, converter: converter) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func present() {
        let hasNotes = document.boards.contains { $0.slides.contains { $0.visible && $0.speakerNotes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false } }
        present(withNotes: showSpeakerNotes && hasNotes)
    }
    private func present(withNotes: Bool) {
        if document.workspace == .slides {
            let slides = board.slides.filter(\.visible)
            let ancestry = selection.union(selection.flatMap { self.scene.ancestors(of: $0) })
            guard let start = slides.first(where: { $0.id == board.startingFrame }) ?? slides.first(where: { ancestry.contains($0.id) }) ?? slides.first else { return }
            player.present(board, frame: start.id, device: .bare, bars: false, slideshow: true, pages: document.boards, design:document, presenter: withNotes)
            return
        }
        guard let id = screenID else { return }
        player.present(board, frame: id, device: device, bars: systemBars, pages: document.boards, design:document)
    }

    private func connectPrototype(_ id: UUID, destination: UUID?) {
        guard let layer = scene.byID[id]?.layer else { return }
        var rules = layer.interactions
        let index = rules.firstIndex { $0.trigger == .tap && $0.action == .navigate } ?? rules.endIndex
        if index == rules.endIndex { rules.append(PrototypeInteraction()) }
        if let destination { rules[index].destination = destination }
        edit(id) { $0.interactions = rules }
        editingInteraction = rules[index].id
    }

    @ViewBuilder private func slideMotionInspector(_ layer: Layer) -> some View {
        let ancestry = [layer.id] + scene.ancestors(of: layer.id)
        if let slide = board.slides.first(where: { ancestry.contains($0.id) }) {
            Divider()
            if slide.id == layer.id {
                HStack {
                    fieldCaption("Speaker notes")
                    Spacer()
                    iconButton("sparkles", "Write speaker notes with AI") { notesWriter = NotesWriterRequest(slide: slide.id) }
                        .disabled(editable.isEmpty)
                }
                TextField("Notes for the presenter", text: Binding(get: { slide.speakerNotes ?? "" }, set: { value in
                    edit(slide.id) { $0.speakerNotes = value.isEmpty ? nil : value }
                }), axis: .vertical).lineLimit(2...8).disabled(slide.locked)
                SlideTransitionInspector(transition: Binding(get: { slide.slideTransition ?? SlideTransition() }, set: { value in
                    edit(slide.id) { $0.slideTransition = value.kind == .none ? nil : value }
                })).disabled(slide.locked)
            } else {
                let next = (scene.subtree([slide.id]).flatMap { $0.layer.slideEffects ?? [] }.map(\.order).max() ?? 0) + 1
                let play: (SlideEffect) -> Void = { effect in
                    animationPreview = SlideAnimationPreview(layer: layer.id, slideSize: CGSize(width: slide.width, height: slide.height), effect: effect)
                }
                SlideEffectsInspector(layer: layer, nextOrder: next, preview: play) { effects in
                    if let changed = effects.first(where: { effect in
                        guard let old = layer.slideEffects?.first(where: { $0.id == effect.id }) else { return true }
                        return old.kind != effect.kind || old.edge != effect.edge
                    }), !reduceMotion { play(changed) }
                    edit(layer.id) { $0.slideEffects = effects.isEmpty ? nil : effects }
                }.disabled(editable.isEmpty)
            }
        }
    }

    @ViewBuilder private func interactionControls(_ layer: Layer) -> some View {
        Divider()
        InteractionInspector(design:document,layer: layer, boards: document.boards, apply: { rules in
            edit(layer.id) { $0.interactions = rules }
        }, editing: $editingInteraction).disabled(editable.isEmpty)
    }

    @ViewBuilder private var prototypeInspector: some View {
        if document.workspace == .slides {
            Text("Slide show").font(.headline)
            let slides = board.slides.filter(\.visible)
            if let first = slides.first {
                FramePicker(title:"Starting slide",choices:slides.map { FrameChoice(page:board,layer:$0) },
                    selection:Binding(get:{ slides.contains { $0.id == board.startingFrame } ? board.startingFrame : nil },set:{ id in changeBoard { $0.startingFrame = id } }),
                    placeholder:"Current slide",emptyOption:"Current slide")
                Button(action: present) { Label("Present slides", systemImage: "play.fill") }.buttonStyle(.borderedProminent).tint(accent)
                if let layer = selected.first, selected.count == 1 {
                    slideMotionInspector(layer)
                    interactionControls(layer)
                }
                else { slideMotionInspector(slides.first(where: { $0.id == board.startingFrame }) ?? first) }
            }
        } else if screens.isEmpty {
            Label("Create a frame to preview your design.", systemImage: "rectangle.dashed")
            Button("Draw a frame") { prototypeMode = false; activateTool(.frame) }
        } else {
            Text("Presentation").font(.headline)
            VStack(alignment: .leading, spacing: 5) {
                fieldCaption("Starting frame")
                FramePicker(title:"Starting frame",choices:screens.map { FrameChoice(page:board,layer:$0) },
                    selection:Binding(get:{ screenID },set:{ id in previewFrame = id; changeBoard { $0.startingFrame = id } }))
                fieldCaption("Device frame")
                Picker("Device frame", selection: $device) { ForEach(PreviewDevice.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden()
            }
            Toggle("Show system bars", isOn: $systemBars)
            if let frame = screens.first(where: { $0.id == screenID }) {
                InspectorDevicePreview(board: board, frame: frame, device: device, bars: systemBars).equatable()
            }
            Button(action: present) { Label("Present frame", systemImage: "play.fill") }.buttonStyle(.borderedProminent).tint(accent)
            if let layer = selected.first, selected.count == 1 {
                interactionControls(layer)
            }
        }
    }

    private var inspector: some View {
        VStack(alignment: .leading,spacing: 0) {
            HStack(spacing: 4) {
                ForEach([false, true], id: \.self) { proto in
                    Button { devMode = false; prototypeMode = proto } label: {
                        Text(proto ? "Prototype" : "Design").font(.callout.weight(.semibold)).padding(.horizontal, 9).frame(height: 25)
                            .background(!devMode && proto == prototypeMode ? Color.primary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    }.buttonStyle(.plain)
                }
                Spacer()
                Button { crop = nil; tool = .select; devMode = true; paintRows = nil; shaderSelection = nil } label: {
                    Image(systemName: "chevron.left.forwardslash.chevron.right").foregroundStyle(devMode ? accent : .secondary)
                }.buttonStyle(.plain).accessibilityLabel("Dev Mode").help("Dev Mode")
                presentButton(document.workspace == .slides ? "Present slides" : "Present frame").disabled(screenID == nil)
            }
                .padding(.horizontal,15).frame(height:40)
            Divider()
            ScrollView {
                VStack(alignment: .leading,spacing: 17) {
                    if devMode {
                        if selected.count == 1, let layer = selected.first {
                            DevHandoffInspector(layer:layer,board:board) { handoff in
                                guard !commentOnly, let i = document.boards[index].layers.firstIndex(where:{ $0.id == layer.id }) else { return }
                                document.boards[index].layers[i].handoff = handoff
                            }
                            Divider()
                        }
                        DevInspector(layer: selected.count == 1 ? selected.first : nil, board: board) { errorMessage = $0 } } else if tool == .comment { CommentList(threads:board.comments ?? []) { commentRequest = CommentRequest(thread:$0) } } else if prototypeMode { prototypeInspector } else {
                    if tool == .frame {
                        FramePresetBrowser(apply: addPreset)
                    } else if selected.count == 1, let l = selected.first {
                        if vectorTools.layerID == l.id {
                            vectorInspector(l)
                        } else {
                        HStack {
                            Label(l.typeName, systemImage: l.icon).font(.headline)
                            Spacer()
                            Button(action: openDesignChat) {
                                Image(systemName: "sparkle")
                                    .foregroundStyle(.white)
                                    .frame(width: 20, height: 20)
                                    .background(accent, in: RoundedRectangle(cornerRadius: 5))
                                    .frame(width: 24, height: 27).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help("Open design chat").accessibilityLabel("Open design chat")
                            .disabled(editable.isEmpty)
                            iconButton("plus.square.on.square", "Duplicate layers", duplicate)
                            iconButton("trash", "Delete layers", remove)
                        }
                        if document.workspace == .vector && l.kind.supportsPointEditing {
                            Button("Edit path points") { requestLayerEditing(l.id) }.disabled(editable.isEmpty)
                        }
                        if l.mockup != nil {
                            Button("Edit mockup…") { mockupStudioOpen = true }.disabled(editable.isEmpty)
                        }
                        StringField(label:"Name", value:l.name) { v in edit(l.id) { $0.name = v } }
                            .disabled(editable.isEmpty)
                        if document.workspace == .slides { slideMotionInspector(l) }
                        selectedInspector(l)
                            .environment(\.designVariables, variableContext(l))
                            .disabled(editable.isEmpty)
                        }
                        if l.locked { Button("Unlock Layer") { edit(l.id) { $0.locked = false } } }
                    } else if selected.isEmpty {
                        Text(document.workspace == .vector ? "Artwork" : "Page").font(.headline)
                        StringField(label:"Name",value:board.name) { v in changeBoard { $0.name = v } }
                        colorWell("Canvas", board.canvasBackground(dark: colorScheme == .dark, theme: theme)) { v in
                            changeBoard { $0.background = v; $0.customCanvasBackground = true }
                        }.contextMenu {
                            Button("Use default canvas background") {
                                changeBoard { $0.background = Artboard.defaultCanvasBackground; $0.customCanvasBackground = nil }
                            }
                        }
                        Divider()
                        if document.workspace == .vector {
                            Text("Artboards").font(.headline)
                            ForEach(board.slides) { artboard in
                                Button { selection = [artboard.id]; fit(true) } label: {
                                    HStack { Image(systemName:"rectangle.dashed"); Text(artboard.name).lineLimit(1); Spacer(); Text("\(Int(artboard.width)) × \(Int(artboard.height))").font(.caption).foregroundStyle(.secondary) }
                                }.buttonStyle(.plain).padding(.vertical,4)
                            }
                        }
                        Button(document.workspace == .vector ? "New artboard…" : "Browse frame sizes…") { activateTool(.frame) }
                        if document.boards.count > 1 { Button("Delete Page…") { confirmDeleteBoard = true } }
                    } else {
                        Text("\(selected.count) layers selected").font(.headline)
                        if selected.count > 1 {
                            Menu("Combine paths") {
                                ForEach(PathOperation.allCases, id: \.self) { operation in
                                    Button(operation.rawValue) {
                                        var page = board
                                        do {
                                            let id = try operation.applyLive(to: &page, selection: selection)
                                            if commitBoard(page) { selection = [id] }
                                        } catch { errorMessage = error.localizedDescription }
                                    }
                                }
                            }
                        }
                        multiInspector(selected)
                            .disabled(editable.count != selected.count)
                            .id(selection)
                    }
                    if document.workspace == .vector && !selected.isEmpty {
                        Divider()
                        Menu("Path operations") {
                            ForEach(VectorStudioOperation.allCases) { operation in
                                Button(operation.rawValue) { vectorOperation = operation }
                            }
                        }.disabled(editable.count != selected.count)
                    }
                    if !selected.isEmpty && tool == .scale {
                        ScaleSelectionInspector { factor,anchor in
                            let bounds = scene.roots(of:selection).compactMap { scene.byID[$0]?.visualRect }.reduce(CGRect.null) { $0.union($1) }
                            guard !bounds.isNull else { return }
                            let target = CGRect(x:bounds.minX+bounds.width*anchor.x*(1-factor),y:bounds.minY+bounds.height*anchor.y*(1-factor),width:bounds.width*factor,height:bounds.height*factor)
                            changeBoard { $0.resizeSelection(selection,from:bounds,to:target,scaleContents:true) }
                        }.disabled(editable.count != selected.count)
                    }
                    if !selected.isEmpty && vectorTools.layerID == nil {
                        Divider()
                        componentActions
                        Divider()
                        HStack {
                            iconButton("square.2.layers.3d.top.filled","Bring to front") { arrange(front:true) }
                            iconButton("square.2.layers.3d.bottom.filled","Send to back") { arrange(front:false) }
                            Spacer()
                            if selected.count > 1 {
                                iconButton("plus.square.on.square","Duplicate layers",duplicate)
                                iconButton("trash","Delete layers",remove)
                            }
                        }.disabled(editable.isEmpty)
                    }
                    if selected.count > 1 || selected.first?.kind == .frame {
                        SelectionColors(rows: sceneIndex.selectionColors(board, selected: selection), selection: selection, replace: { row, paint in
                            changeBoard { row.replace(with: paint, in: &$0) }
                        }, select: { selection = $0 })
                    }
                    Divider()
                    if document.workspace == .slides {
                        if selected.isEmpty && !devMode && !commentOnly {
                            Button { notesWriter = NotesWriterRequest() } label: {
                                Label("Notes Writer…", systemImage: "sparkles")
                            }.disabled(!document.boards.contains { !$0.slides.isEmpty })
                        }
                        Menu("Export Slide Deck…") { slideExportChoices }
                            .disabled(exportingSlides || !document.boards.contains { $0.slides.contains(where: \.visible) })
                    } else {
                        Menu(exportLabel) {
                            Button("PNG Image…") { export(.png) }
                            Button("SVG Vector…") { export(.svg) }
                            Button("Vector PDF…") { export(.pdf) }
                        }.disabled(board.layers.isEmpty)
                    }
                    }
                }.padding(15)
                 .background { InspectorScrollMonitor(background: theme.sidebarNSColor) }
            }
        }.background(theme.sidebar)
    }


    private func chooseVectorTool(_ next: VectorTool) {
        if vectorTools.layerID != nil { vectorTools.choose(next); return }
        guard let layer = selected.first(where:{ $0.kind.supportsPointEditing && !$0.locked }) else { return }
        vectorTools.preserveSelectionOnEntry = next == .builder
        pendingVectorTool = next
        requestLayerEditing(layer.id)
    }

    @ViewBuilder private func vectorInspector(_ l: Layer) -> some View {
        Label("Vector", systemImage: ShapeKind.pen.symbol).font(.headline)
        fieldCaption("Alignment")
        HStack(spacing: 3) {
            ForEach(AlignmentAction.allCases, id: \.self) { action in
                Button { vectorTools.align(action) } label: {
                    Image(systemName: action.icon).frame(maxWidth: .infinity, minHeight: 24).contentShape(Rectangle())
                }.help(action.rawValue)
            }
        }.disabled(vectorTools.count < 2)
        fieldCaption("Point position")
        HStack {
            ForEach([true, false], id: \.self) { x in
                let position = vectorTools.position.map { Double(x ? $0.x : $0.y) }
                StringField(label: x ? "X" : "Y", value: position?.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) ?? "") { text in
                    if let n = InspectorArithmetic.value(text), n.isFinite { vectorTools.move(x, n) }
                }
            }
        }.disabled(vectorTools.count == 0)
        fieldCaption("Mirroring")
        Picker("Mirroring", selection: Binding(get: { vectorTools.mode }, set: { if let m = $0 { vectorTools.mirror(m) } })) {
            Text("—").tag(nil as VectorMirroring?)
            ForEach(VectorMirroring.allCases, id: \.self) { m in Text(m.rawValue).tag(Optional(m)) }
        }.labelsHidden().disabled(vectorTools.count == 0)
        number("Corner radius", vectorTools.cornerRadius ?? 0, 0...8192) { vectorTools.roundCorners($0) }
            .disabled(vectorTools.count == 0)
        if l.supportsFillInspector {
            Divider()
            FillStackInspector(layer: l, rows: $paintRows, focusCanvas: { focusRequest = UUID() }) { paints in edit(l.id) { $0.setFills(paints) } }
        }
        Divider()
        StrokeInspector(layer: l, rows: $paintRows) { list in edit(l.id) { $0.setStrokes(list) } }
    }

    private var alignmentStrip: some View {
        HStack(spacing: 3) {
            ForEach(AlignmentAction.allCases, id: \.self) { action in
                Button { align(action) } label: {
                    Image(systemName: action.icon).frame(maxWidth: .infinity, minHeight: 24)
                        .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
                }.buttonStyle(.plain).help(action.rawValue).accessibilityLabel(action.rawValue)
            }
        }.disabled(!canAlign)
    }

    private func inspectorSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider().padding(.horizontal, -15)
            Text(title).font(.headline).padding(.top, 4)
            content()
        }
    }

    private func editSelection(_ mutation: (inout Layer) -> Void) {
        let ids = Set(editable.map(\.id))
        changeBoard { page in
            for i in page.layers.indices where ids.contains(page.layers[i].id) {
                mutation(&page.layers[i])
            }
        }
    }

    private func selectionField(_ layers: [Layer], _ label: String, _ property: NumberProperty) -> some View {
        sharedNumber(label, layers.compactMap(property.read), property.range, relative: { delta in
            editSelection { layer in
                guard let old = property.read(layer) else { return }
                let previous = layer
                let next = min(property.range.upperBound, max(property.range.lowerBound, old + delta))
                if property == .fontSize { layer.fontSize = next; layer.reconcileTextStyle(afterEditing: previous) }
                else { property.write(next, to: &layer); layer.reconcileTextStyle(afterEditing: previous) }
            }
        }) { number in
            editSelection { layer in
                if property == .fontSize {
                    let previous = layer
                    layer.fontSize = number
                    layer.reconcileTextStyle(afterEditing: previous)
                } else { let previous = layer; property.write(number, to: &layer); layer.reconcileTextStyle(afterEditing: previous) }
            }
        }
    }

    @ViewBuilder private func multiInspector(_ layers: [Layer]) -> some View {
        let siblings = Set(layers.map(\.parentID)).count == 1
        let freePosition = canAlign
        inspectorSection("Position") {
            fieldCaption("Alignment")
            alignmentStrip
            if siblings {
                fieldCaption("Coordinates")
                HStack {
                    selectionField(layers, "X", .x)
                    selectionField(layers, "Y", .y)
                }.disabled(!freePosition)
            }
            let common = layers.first.flatMap { first in layers.allSatisfy { $0.angle == first.angle } ? first.angle : nil } as Double?
            rotationField(common) { value in
                let graph = scene
                let area = graph.roots(of: selection).compactMap { graph.byID[$0]?.visualRect }.reduce(CGRect.null) { $0.union($1) }
                if !area.isNull { changeBoard { $0.rotate(selection, by: value-(common ?? 0), around: CGPoint(x: area.midX,y: area.midY), scene: graph) } }
            }
        }
        inspectorSection("Layout") {
            fieldCaption("Dimensions")
            HStack {
                selectionField(layers, "W", .width)
                selectionField(layers, "H", .height)
            }.disabled(layers.contains { $0.isGroup == true })
            if freePosition {
                ForEach(SelectionSpacing.controls(for: layers), id: \.axis) { control in
                    sharedNumber(control.axis == .horizontal ? "Horizontal spacing" : "Vertical spacing", control.gaps) { gap in
                        changeBoard { control.apply(gap, to: &$0) }
                    }
                }
            }
        }
        inspectorSection("Appearance") {
            HStack {
                selectionField(layers, "Opacity %", .opacity)
                if layers.allSatisfy({ $0.supportsCornerRadius }) {
                    cornerControl(layers, apply: editSelection)
                }
            }
            if individualCornersOpen && layers.allSatisfy({ $0.supportsCornerRadius }) { cornerGrid(layers, apply: editSelection) }
            if layers.allSatisfy({ $0.kind == .frame && $0.isGroup != true }) {
                Toggle("Clip content", sources: layers.map { layer in
                    Binding(get: { layer.clipsContent != false }, set: { value in editSelection { $0.clipsContent = value } })
                }, isOn: \.self)
            }
        }
        if layers.allSatisfy({ $0.kind == .text }) {
            inspectorSection("Typography") {
                selectionField(layers, "Size", .fontSize)
                selectionField(layers, "Letter spacing", .tracking)
                selectionField(layers, "Line height (px)", .lineHeight)
            }
        }
        if let first = layers.first, layers.allSatisfy(\.supportsFillInspector) {
            Divider().padding(.horizontal, -15)
            if layers.dropFirst().allSatisfy({ first.hasMatchingFills($0) }) {
                FillStackInspector(layer: first, rows: $paintRows, focusCanvas: { focusRequest = UUID() }) { list in editSelection { $0.setFills(list) } }
            } else {
                Text("Fill").font(.headline)
                Button("Replace mixed fills…") { replacingMixedFills = true }
                    .popover(isPresented: $replacingMixedFills, arrowEdge: .leading) {
                        VStack(alignment: .leading, spacing: 12) {
                            PaintPanel(label: "Fill", paint: pendingFill, solidOnly: false) { pendingFill = $0 }
                            Button("Apply to selection") {
                                editSelection { $0.setFills([pendingFill]) }
                                replacingMixedFills = false
                            }
                        }.padding(.bottom, 12)
                    }
            }
        }
        if let first = layers.first, layers.allSatisfy({ $0.isGroup != true && $0.kind == first.kind }) {
            Divider().padding(.horizontal, -15)
            let strokes = first.strokeStack
            if layers.dropFirst().allSatisfy({ first.hasMatchingStrokes($0) }) {
                StrokeInspector(layer: first, rows: $paintRows) { list in editSelection { $0.setStrokes(list) } }
            } else {
                Text("Stroke").font(.headline)
                Button("Use strokes from " + first.name) { editSelection { $0.setStrokes(strokes) } }
            }
        }
        if let first = layers.first {
            Divider().padding(.horizontal, -15)
            let effects = first.effects ?? []
            if layers.dropFirst().allSatisfy({ other in
                let otherEffects = other.effects ?? []
                return effects.count == otherEffects.count && zip(effects, otherEffects).allSatisfy { a, b in
                    var comparable = b
                    comparable.id = a.id
                    return comparable == a
                }
            }) {
                EffectsInspector(effects: effects) { effects in editSelection { $0.setInspectorEffects(effects) } }
            } else {
                Text("Effects").font(.headline)
                Button("Use effects from " + first.name) { editSelection { $0.effects = first.effects } }
            }
        }
    }

    private func sharedNumber(_ label: String, _ values: [Double], _ range: ClosedRange<Double> = -100000...100000,
                              relative: ((Double) -> Void)? = nil, _ apply: @escaping (Double) -> Void) -> some View {
        let first = values.first ?? 0
        let uniform = values.allSatisfy { abs($0 - first) < 0.00001 }
        return StringField(label: label, value: uniform ? first.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) : "",
                           placeholder: "Mixed", scrubValue: first, scrubRange: range) { input in
            if let relative, let delta = InspectorArithmetic.relativeDelta(input) { relative(delta); return }
            guard let n = InspectorArithmetic.value(input), n.isFinite else { return }
            apply(min(range.upperBound, max(range.lowerBound, n)))
        }
    }

    private func variableContext(_ layer: Layer) -> VariableContext {
        VariableContext(variables: (document.variables ?? []).map { (try? document.resolvedVariable($0.id)) ?? $0 }, manage: { variableLibraryOpen = true }, layer: layer) { field, variable in
            edit(layer.id) { item in
                var bindings = item.numberVariables ?? [:]
                bindings[field.rawValue] = variable?.id
                item.numberVariables = bindings.isEmpty ? nil : bindings
                if case let .number(value) = variable?.value { field.write(value, to: &item) }
            }
        }
    }

    @ViewBuilder private func selectedInspector(_ l: Layer) -> some View {
        let parent = l.parentID.flatMap { self.scene.byID[$0]?.layer }
        let span = characterSelection.flatMap { $0.applies(to: l) ? $0 : nil }
        let positioned = parent?.stack == nil || l.absolutePosition == true
        if l.component != nil || l.instanceOf != nil { ComponentPropertiesInspector(design:$document,pageID:board.id,layer:l) }
        if let operation = l.booleanOperation {
            Picker("Boolean operation",selection:Binding(get:{ operation },set:{ value in edit(l.id) { $0.booleanOperation = value } })) {
                ForEach(PathOperation.allCases,id:\.self) { Text($0.rawValue) }
            }
            Button("Release boolean") { selection = [l.id]; ungroup() }
        }
        if let mode = l.maskMode {
            Picker("Mask",selection:Binding(get:{ mode },set:{ value in edit(l.id) { $0.maskMode = value } })) { ForEach(MaskMode.allCases,id:\.self) { Text($0.rawValue) } }
            Button("Release mask") { selection = [l.id]; ungroup() }
        }
        if l.kind == .frame && l.isGroup != true {
            inspectorSection("Guides") { LayoutGuidesInspector(layer:l) { guides in edit(l.id) { $0.layoutGuides = guides.isEmpty ? nil : guides } } }
        }
        if let id = selected.first?.id, selected.count == 1 {
            let booleans = (document.variables ?? []).filter { $0.value.typeKey == "boolean" }
            if !booleans.isEmpty {
                Picker("Visibility variable",selection:Binding(get:{ selected.first?.visibilityVariable },set:{ value in
                    edit(id) { layer in
                        layer.visibilityVariable = value
                        if let value, case .boolean(let visible) = try? document.resolvedVariable(value).value { layer.visible = visible }
                    }
                })) { Text("None").tag(nil as UUID?); ForEach(booleans) { Text($0.name).tag(Optional($0.id)) } }
            }
        }
        inspectorSection("Position") {
            fieldCaption("Alignment")
            alignmentStrip
            fieldCaption("Coordinates")
            HStack {
                number("X", l.x) { v in edit(l.id) { $0.x = v } }
                number("Y", l.y) { v in edit(l.id) { $0.y = v } }
            }.disabled(!positioned)
            rotationField(l.angle) { v in edit(l.id) { $0.setAngle(v) } }
            if let parent, parent.isGroup != true, positioned {
                fieldCaption("Constraints")
                HStack {
                    constraintPicker(l, horizontal: true)
                    constraintPicker(l, horizontal: false)
                }
            }
        }
        inspectorSection(l.stack == nil ? "Layout" : "Auto layout") {
            if l.kind == .frame && l.isSection != true {
                LayoutFlowPicker(layer: l) { change in edit(l.id, change) }
            }
            HStack {
                fieldCaption("Resizing")
                Spacer()
                if l.kind == .frame && l.isGroup != true && l.isSection != true { frameSizeMenu(l) }
            }
            HStack(spacing: 6) {
                dimension(l, parent: parent, horizontal: true)
                dimension(l, parent: parent, horizontal: false)
            }.disabled(l.isGroup == true)
            if l.kind == .frame || parent?.stack != nil {
                LayoutInspector(layer: l, parent: parent, apply: { change in edit(l.id, change) })
            }
            if l.kind == .frame && l.isGroup != true {
                Toggle("Clip content",isOn:Binding(get:{ l.clipsContent != false }, set:{ v in edit(l.id) { $0.clipsContent = v } }))
            }
            if l.kind.supportsPointEditing {
                Button("Edit points") {
                    tool = .select
                    requestLayerEditing(l.id)
                }
                .help("Drag an anchor to move it. Drag a round handle to bend the curve. Option-drag an anchor to create handles.")
            }
            if l.kind == .star || l.kind == .polygon {
                number(l.kind == .star ? "Points" : "Sides", Double(l.sides ?? (l.kind == .star ? 5 : 3)), 3...32) { v in
                    edit(l.id) { $0.sides = Int(v.rounded()) }
                }
            }
        }
        inspectorSection("Appearance") {
            HStack {
                number("Opacity %",l.opacity*100,0...100) { v in edit(l.id) { $0.opacity = v/100 } }
                if l.supportsCornerRadius { cornerControl([l]) { edit(l.id, $0) } }
            }
            if l.supportsCornerRadius && individualCornersOpen { cornerGrid([l]) { edit(l.id, $0) } }
        }
        if l.kind == .text {
            Divider().padding(.horizontal, -15)
            if let span {
                Text("Selected text").font(.caption).foregroundStyle(.secondary)
                TypefaceInspector(layer: l.characterStyle(at: span.range.location), charactersOnly: true) { change in
                    edit(l.id) { $0.formatCharacters(span, change: change) }
                }
            } else {
                TypefaceInspector(layer: l) { change in edit(l.id, change) }
            }
            HStack {
                Button { formatBullets(.toggle, layer: l.id, selection: span) } label: {
                    Label("Bullets", systemImage: "list.bullet")
                }
                let hasBullets = l.listParagraphs(in: span?.range).contains { $0.1 != nil }
                iconButton("decrease.indent", "Decrease list indent") { formatBullets(.outdent, layer: l.id, selection: span) }
                    .disabled(!hasBullets)
                iconButton("increase.indent", "Increase list indent") { formatBullets(.indent, layer: l.id, selection: span) }
                    .disabled(!hasBullets)
            }
            TextVariableField(layer: l) { value, variable in
                edit(l.id) { $0.text = value; $0.textVariable = variable; $0.fitEditedText() }
            }
            Button("Edit Text…") { requestLayerEditing(l.id) }
        }
        if l.kind == .video {
            inspectorSection("Video") {
                if let movie = l.movie { Text(Duration.seconds(movie.duration).formatted(.time(pattern:.minuteSecond))).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Toggle("Play video",isOn:Binding(get:{ l.videoPlaying == true },set:{ v in edit(l.id) { $0.videoPlaying = v } }))
                Toggle("Loop",isOn:Binding(get:{ l.videoLoop != false },set:{ v in edit(l.id) { $0.videoLoop = v } }))
                Toggle("Mute audio",isOn:Binding(get:{ l.videoMuted != false },set:{ v in edit(l.id) { $0.videoMuted = v } }))
            }
        }
        if l.supportsFillInspector {
            Divider().padding(.horizontal, -15)
            if let span, let paint = l.characterStyle(at: span.range.location).paint {
                PaintInspector(label: "Text fill", paint: paint, solidOnly: true, showOpacity: true) { newPaint in
                    edit(l.id) { $0.formatCharacters(span) { $0.setFills([newPaint]) } }
                }
            } else {
                FillStackInspector(layer: l, rows: $paintRows, focusCanvas: { focusRequest = UUID() }) { paints in
                    edit(l.id) { $0.setFills(paints) }
                }
            }
        }
        if l.isGroup != true {
            Divider().padding(.horizontal, -15)
            StrokeInspector(layer: l, rows: $paintRows) { values in edit(l.id) { $0.setStrokes(values) } }
        }
        Divider().padding(.horizontal, -15)
        EffectsInspector(effects:l.effects ?? [],selectEffect:{ id in paintRows = nil; shaderSelection = id }) { list in edit(l.id) { $0.setInspectorEffects(list) } }
    }

    private func rotationField(_ angle: Double?, apply: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            fieldCaption("Rotation")
            HStack(spacing: 8) {
                StringField(label: "Rotation", value: angle.map { $0.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) + "°" } ?? "",
                            placeholder: "Mixed", scrubValue: angle ?? 0, inlineSymbol: "angle") { input in
                    let text = input.replacingOccurrences(of: "°", with: "").trimmingCharacters(in: .whitespaces)
                    if let v = InspectorArithmetic.value(text), v.isFinite { apply(Layer.normalizedAngle(v)) }
                }
                HStack(spacing: 0) {
                    ForEach(Artboard.TransformAction.allCases, id: \.self) { action in
                        if action != .rotateRight { Divider().frame(height: 20) }
                        Button {
                            changeBoard { $0.transformSelection(selection, action) }
                        } label: {
                            Image(systemName: action.symbol).frame(width: 29, height: 26).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(action.rawValue).accessibilityLabel(action.rawValue)
                    }
                }
                .fixedSize()
                .background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }

    private func cornerControl(_ layers: [Layer], apply: @escaping (@escaping (inout Layer) -> Void) -> Void) -> some View {
        let toggle = Button { individualCornersOpen.toggle() } label: {
            Image(systemName: "viewfinder").font(.caption).frame(width: 24, height: 26)
                .foregroundStyle(individualCornersOpen ? Color.accentColor : .secondary).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Individual corner radii").accessibilityLabel("Individual corner radii")
            .accessibilityValue(individualCornersOpen ? "Expanded" : "Collapsed")
        let values = layers.flatMap { $0.resolvedCorners.clockwise }
        return radiusField("Radius", values, .radius, accessory: AnyView(toggle)) { value in
            apply { $0.setAllCorners(value); $0.numberVariables?[NumberProperty.radius.rawValue] = nil }
        }
    }

    private func cornerGrid(_ layers: [Layer], apply: @escaping (@escaping (inout Layer) -> Void) -> Void) -> some View {
        func field(_ label: String, _ key: WritableKeyPath<CornerRadii, Double>, _ property: NumberProperty) -> some View {
            radiusField(label, layers.map { $0.resolvedCorners[keyPath: key] }, property) { value in
                apply { $0.setCorner(key, value); $0.numberVariables?[property.rawValue] = nil }
            }
        }
        return VStack(spacing: 6) {
            HStack { field("Top left", \.topLeft, .topLeftRadius); field("Top right", \.topRight, .topRightRadius) }
            HStack { field("Bottom left", \.bottomLeft, .bottomLeftRadius); field("Bottom right", \.bottomRight, .bottomRightRadius) }
        }
    }

    private func radiusField(_ label: String, _ values: [Double], _ property: NumberProperty, accessory: AnyView? = nil,
                             apply: @escaping (Double) -> Void) -> some View {
        let first = values.first ?? 0
        let text = values.allSatisfy { $0 == first } ? first.formatted(.number.grouping(.never)) : ""
        return StringField(label: label, value: text, placeholder: "Mixed", scrubValue: first, scrubRange: 0...8192, accessory: accessory) { input in
            if let n = InspectorArithmetic.value(input), n.isFinite { apply(max(0, min(8192, n))) }
        }.modifier(VariableAccessory(number: property))
    }

    private func dimension(_ layer: Layer, parent: Layer?, horizontal: Bool) -> some View {
        let axis = horizontal ? "Width" : "Height"
        let mode = (horizontal ? layer.widthMode : layer.heightMode) ?? .fixed
        let menu = Menu {
            ForEach(Sizing.allCases, id: \.self) { option in
                if option == .fixed || (option == .hug && layer.stack != nil) || (option == .fill && parent?.stack != nil) {
                    Button {
                        edit(layer.id) {
                            if horizontal { $0.widthMode = option } else { $0.heightMode = option }
                        }
                    } label: {
                        let name = option == .hug ? "Hug contents" : option == .fill ? "Fill container" : "Fixed"
                        if option == mode { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            }
        } label: {
            HStack(spacing: 2) {
                if mode != .fixed { Text(mode.rawValue.capitalized).font(.caption2) }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
            }.padding(.horizontal, 3).frame(minWidth: 19, minHeight: 26).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(axis + " sizing · " + mode.rawValue.capitalized)
        .accessibilityLabel(axis + " sizing").accessibilityValue(mode.rawValue.capitalized)
        let accessory = layer.stack != nil || parent?.stack != nil ? AnyView(menu) : nil
        return number(horizontal ? "W" : "H", horizontal ? layer.width : layer.height, 1...32768, accessory: accessory) { value in
            edit(layer.id) {
                if horizontal { $0.width = value; $0.widthMode = .fixed }
                else { $0.height = value; $0.heightMode = .fixed }
                $0.resizeTextBox(widthChanged: horizontal, heightChanged: !horizontal)
            }
        }
    }

    private func frameSizeMenu(_ l: Layer) -> some View {
        Menu {
            ForEach(FramePreset.categories, id: \.name) { category in
                Menu(category.name) {
                    ForEach(category.presets) { preset in
                        Button("\(preset.name) · \(preset.dimensions)") {
                            edit(l.id) { frame in
                                frame.width = Double(preset.width)
                                frame.height = Double(preset.height)
                                frame.widthMode = .fixed
                                frame.heightMode = .fixed
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Swap width and height") {
                edit(l.id) { frame in
                    let width = frame.width
                    frame.width = frame.height
                    frame.height = width
                    frame.widthMode = .fixed
                    frame.heightMode = .fixed
                }
            }
        } label: {
            Image(systemName: "rectangle.2.swap").frame(width: 20)
        }.menuStyle(.borderlessButton).fixedSize().help("Frame size").accessibilityLabel("Frame size")
    }

    private func constraintPicker(_ layer: Layer, horizontal: Bool) -> some View {
        Picker(horizontal ? "Horizontal constraint" : "Vertical constraint", selection: Binding(get: {
            (horizontal ? layer.horizontalConstraint : layer.verticalConstraint) ?? .start
        }, set: { value in edit(layer.id) {
            if horizontal { $0.horizontalConstraint = value } else { $0.verticalConstraint = value }
        } })) {
            ForEach(ResizeConstraint.allCases, id: \.self) { mode in
                Text(mode.label(horizontal: horizontal)).tag(mode)
            }
        }.labelsHidden().help(horizontal ? "Horizontal constraint" : "Vertical constraint")
    }

    private var exportLabel: String {
        if selected.count == 1 { return "Export " + selected[0].name + "…" }
        return selected.isEmpty ? "Export Page…" : "Export Selection…"
    }

    private var treeRows: [PlacedLayer] {
        sceneIndex.tree(board, collapsed: collapsed)
    }

    private func quickResults(_ query: String) -> [QuickCommand] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        func matches(_ text: String) -> Bool { term.isEmpty || text.localizedCaseInsensitiveContains(term) }
        var rows: [QuickCommand] = []
        func add(_ title: String, _ icon: String, when enabled: Bool = true, _ run: @escaping () -> Void) {
            if enabled && matches(title) { rows.append(QuickCommand(id:"action:" + title,title:title,icon:icon,run:run)) }
        }
        if !commentOnly && !devMode {
            for tool in [DocumentTool.find, .fonts] { add(tool.rawValue, "magnifyingglass") { documentTool = tool } }
            add("Rename selected layers", "pencil", when: !editable.isEmpty) { documentTool = .rename }
            add("Copy layer properties", "doc.on.doc", when: editable.count == 1) { if let item = editable.first { CopiedProperties.copy(item) } }
            add("Paste selected properties", "list.clipboard", when: !editable.isEmpty) { showPasteProperties() }
            if document.workspace == .slides {
                add("Slide overview", "rectangle.grid.2x2") { documentTool = .slides }
                add("Insert slide number", "number") { insertSlideNumber() }
                add("Present with speaker notes", "play") { present(withNotes: true) }
            }
        }
        add("Check accessibility", "accessibility", when:!commentOnly) { accessibilityOpen = true }
        add("Mockup Studio", "cube.transparent", when:!commentOnly && !devMode) { mockupStudioOpen = true }
        add("Zoom to fit","arrow.up.left.and.arrow.down.right") { fit(false) }
        add("Zoom to selection","scope",when:!selection.isEmpty) { fit(true) }
        add("Add comment","bubble.left") { activateTool(.comment) }
        add("Show / hide panels","sidebar.left") { performCanvasCommand(.panels) }
        if !editable.isEmpty {
            for command in [CanvasCommand.group,.frame,.layout,.duplicate,.component,.front,.back] {
                add(command.rawValue,"square.on.square") { performCanvasCommand(command) }
            }
            if editable.count == 1, let layer = editable.first {
                add("Rename layer","pencil") { startSidebarRename(layer.id) }
                if let flow = layer.stack, flow.axis != .grid {
                    add(flow.wrap == true ? "Disable wrap" : "Enable wrap","arrow.turn.down.left") {
                        edit(layer.id) { $0.stack?.wrap = flow.wrap != true }
                    }
                }
                if layer.supportsFillInspector {
                    add("Radial gradient fill","circle.dotted") {
                        var paints = layer.fillStack
                        if paints.isEmpty { paints = [LayerPaint(layer.fill)] }
                        let target = paintRows.flatMap { $0.belongs(to:layer.id,.fill) ? $0.anchor : nil } ?? paints.count-1
                        guard paints.indices.contains(target) else { return }
                        paints[target].kind = .radial
                        edit(layer.id) { $0.setFills(paints) }
                        paintRows = PaintRows(layer:layer.id, source:.fill,index:target)
                        focusRequest = UUID()
                    }
                }
            }
        }
        if !term.isEmpty {
            for page in document.boards {
                for layer in page.layers.reversed() where matches(layer.name) {
                    rows.append(QuickCommand(id:page.id.uuidString + layer.id.uuidString,title:layer.name,icon:layer.icon,detail:page.name) {
                        if page.id == board.id { revealMatch(layer.id) }
                        else { jumpLayer = layer.id; switchBoard(page.id) }
                    })
                }
            }
        }
        return rows
    }

    private var actions: EditorActions {
        let text = editable.filter { $0.kind == .text }
        return EditorActions(quickCommands: { quickCommandsOpen = true }, run: performCanvasCommand, importImage: importImage, exportPNG: { export(.png) },
            fitSelection: { fit(true) }, align: align, distribute: distribute, textAlign: { alignment in
                let ids = Set(text.map(\.id))
                changeBoard { art in
                    for i in art.layers.indices where ids.contains(art.layers[i].id) {
                        var style = art.layers[i].typography
                        style.alignment = alignment
                        art.layers[i].typeSettings = style
                    }
                }
            }, hasSelection: !editable.isEmpty, single: selection.count == 1 && editable.count == 1,
            frame: editable.count == 1 && selected.count == 1 && editable[0].kind == .frame,
            text: !text.isEmpty && text.count == selected.count, canAlign: canAlign,
            exportDeck: document.workspace == .slides && !exportingSlides ? exportSlides : nil,
            canDistribute: canAlign && editable.count >= 3)
    }
    private func performCanvasCommand(_ action: CanvasCommand) {
        guard (!commentOnly && !devMode) || [.panels,.fit,.copy].contains(action) else { return }
        switch action {
        case .mask:
            var page = board
            if let id = page.wrap(selection), let i = page.layers.firstIndex(where:{ $0.id == id }) {
                page.layers[i].maskMode = .alpha; page.layers[i].name = "Mask group"; page.layers[i].frameFill = false
                if commitBoard(page) { selection = [id] }
            }
        case .rulers:
            UserDefaults.standard.set(!UserDefaults.standard.bool(forKey:"canvasRulers"),forKey:"canvasRulers")
            focusRequest = UUID()
        case .inverse: selection = scene.invertedSelection(selection)
        case .sameType, .sameFill, .sameStroke, .sameEffects, .sameText, .sameFont, .sameInstance:
            let match: SelectionMatch = [.sameType: .type, .sameFill: .fill, .sameStroke: .stroke, .sameEffects: .effects, .sameText: .text, .sameFont: .font, .sameInstance: .instance][action]!
            selection = scene.selectingSame(match, as: selection)
        case .tidy:
            guard canAlign else { return }
            let controls = SelectionSpacing.controls(for: editable)
            changeBoard { art in
                for control in controls { control.apply(max(0, control.gaps.reduce(0,+) / Double(max(1, control.gaps.count))), to: &art) }
            }
        case .matching:
            let graph = self.scene
            selection.formUnion(selection.flatMap { graph.matchingLayers(for: $0) })
        case .duplicate: duplicate()
        case .remove: remove()
        case .group: wrap(false, group: true)
        case .frame: wrap(false)
        case .ungroup: ungroup()
        case .component: createComponent()
        case .layout: wrap(true)
        case .forward, .backward:
            let ids = Set(editable.map(\.id))
            changeBoard { $0.moveOneLevel(ids, forward: action == .forward) }
        case .front: arrange(front: true)
        case .back: arrange(front: false)
        case .fit: fit(false)
        case .panels:
            let show = !showLayers && !showInspector
            showLayers = show
            showInspector = show
        case .rename: if let id = selection.first { startSidebarRename(id) }
        case .editText: if let id = selection.first { requestLayerEditing(id) }
        case .copy: DrawingView.copyLayers(selection, from: scene, page: board.id, session: documentSession)
        case .replace:
            do {
                guard let clipboard = try DrawingView.layerClipboard(session: documentSession) else { return }
                var page = board
                let ids = page.replaceSelection(selection, with: clipboard.layers, importing: clipboard.foreign)
                if !ids.isEmpty, commitBoard(page) { selection = ids }
            } catch { if let window = NSApp.keyWindow { NSAlert(error: error).beginSheetModal(for: window) } }
        case .paste, .pasteOver:
            guard let canvas = panelLayout.canvas else { return }
            canvas.selection = selection
            canvas.pasteLayers(action == .paste ? .normal : .overSelection)
        case .pasteHere: break
        }
    }

    private func layerDropDestination(_ point: LayerRowPointer.Location) -> LayerDropSlot? {
        guard CGRect(origin: .zero, size: point.viewportSize).contains(point.inViewport) else { return nil }
        guard let id = point.layerID else { return .page }
        guard !dragRoots.contains(id), let target = board.layers.first(where: { $0.id == id }) else { return nil }
        return LayerDropSlot.row(target, y: point.yInRow - Self.layerRowPadding, height: Self.layerRowHeight)
    }

    private func handleLayerDrag(id: UUID, locked: Bool, point: LayerRowPointer.Location, scrollTo: @escaping (Int) -> Void) {
        guard !locked else { return }
        if dragRoots.isEmpty {
            dragRoots = selection.contains(id) ? selection : [id]
        }
        let next = layerDropDestination(point)
        if dropMark != next { dropMark = next }
        let cursor = point.inViewport
        if let edge = point.row, point.layerID != nil, CGRect(origin: .zero, size: point.viewportSize).contains(cursor),
           cursor.y < 18 || cursor.y > point.viewportSize.height - 18 {
            let up = cursor.y < 18
            scrollTo(edge + (up ? -1 : 1))
        }
    }

    private func handleLayerDrop(point: LayerRowPointer.Location) {
        defer { dragRoots = []; dropMark = nil }
        guard !dragRoots.isEmpty else { return }
        guard let slot = layerDropDestination(point) else { return }
        var page = board
        guard page.moveLayers(dragRoots, to: slot) else { return }
        updateBoard(page)
        selection = dragRoots
        if case .inside(let id) = slot { collapsed.remove(id) }
        focusRequest = UUID()
    }

    private func selectRow(_ id: UUID, flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        if flags.contains(.shift), let anchor = selectionAnchor {
            let ids = treeRows.map(\.id)
            if let a = ids.firstIndex(of:anchor), let b = ids.firstIndex(of:id) {
                selection = Set(ids[min(a,b)...max(a,b)])
            } else {
                selection = [id]
                selectionAnchor = id
            }
        } else if flags.contains(.command) {
            selection.formSymmetricDifference([id])
            selectionAnchor = id
        } else {
            selection = [id]
            selectionAnchor = id
        }
        focusRequest = UUID()
    }

    private func finishCrop(_ save: Bool) {
        guard let session = crop else { return }
        crop = nil
        if save { updateBoard(session.applying(to: board)) }
        focusRequest = UUID()
    }

    private func fit(_ selected: Bool) { room?.follow(nil); fitSelection = selected; fitRequest = UUID() }

    private func addPreset(_ preset: FramePreset) {
        let bounds = self.scene.bounds()
        tool = .select
        let layer = Layer(kind:.frame,name:preset.name,x:bounds.isNull ? 0 : bounds.maxX+96,
                          y:bounds.isNull ? 0 : bounds.minY,width:Double(preset.width),height:Double(preset.height),fill:"FFFFFF")
        changeBoard { $0.layers.append(layer) }
        selection = [layer.id]
        focusRequest = UUID()
        fit(true)
    }

    private func activateTool(_ next: Tool, exitPointEditing: Bool = false) {
        guard !devMode else { return }
        guard !commentOnly || [.hand,.comment].contains(next) else { return }
        if exitPointEditing { vectorTools.finish() }
        if !exitPointEditing && vectorTools.layerID != nil && (next == .pen || next == .select) {
            vectorTools.choose(next == .pen ? .insert : .move)
            return
        }
        if next == .comment && tool != .comment { toolBeforeComment = tool }
        tool = next
        if next == .comment { showInspector = true; prototypeMode = false }
        if next == .frame { showInspector = true }
        focusRequest = UUID()
    }

    private func wrap(_ stack: Bool, group: Bool = false) {
        var page = board
        if stack, editable.count == 1, editable[0].kind == .frame {
            edit(editable[0].id) { $0.isGroup = nil; $0.stack = $0.stack ?? StackLayout() }
        } else if let id = page.wrap(Set(editable.map(\.id)), stack:stack, group:group) {
            updateBoard(page)
            selection = [id]
        }
        focusRequest = UUID()
    }

    private func ungroup() {
        guard editable.count == 1, editable[0].kind == .frame else { return }
        var page = board
        let children = page.ungroup(editable[0].id)
        updateBoard(page)
        selection = children
        focusRequest = UUID()
    }

    private func presentButton(_ label: String) -> some View {
        Button(action: present) {
            Path { path in
                path.move(to: CGPoint(x: 2, y: 2))
                path.addQuadCurve(to: CGPoint(x: 3.6, y: 1.3), control: CGPoint(x: 2, y: 0.4))
                path.addLine(to: CGPoint(x: 11.8, y: 6.1))
                path.addQuadCurve(to: CGPoint(x: 11.8, y: 7.9), control: CGPoint(x: 13.2, y: 7))
                path.addLine(to: CGPoint(x: 3.6, y: 12.7))
                path.addQuadCurve(to: CGPoint(x: 2, y: 12), control: CGPoint(x: 2, y: 13.6))
                path.closeSubpath()
            }
            .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            .frame(width: 14, height: 14)
            .frame(width: 24, height: 27).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
    private func iconButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action:action) { Image(systemName:symbol).frame(width:24,height:27).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
    private func colorWell(_ name: String,_ hex: String, _ apply: @escaping (String)->Void) -> some View {
        PaintInspector(label: name, paint: LayerPaint(hex), solidOnly: true) { apply($0.stops[0].hex) }
    }
    private func number(_ label: String,_ value: Double,_ range: ClosedRange<Double> = -100000...100000,
                        accessory: AnyView? = nil, _ apply: @escaping (Double)->Void) -> some View {
        let fields: [String: NumberProperty] = ["X": .x, "Y": .y, "W": .width, "H": .height, "Radius": .radius, "Opacity %": .opacity, "Points": .sides, "Sides": .sides]
        return StringField(label:label,value:value.formatted(.number.grouping(.never).precision(.fractionLength(0...2))),scrubValue:value, scrubRange:range, accessory: accessory) { input in
            if let n = InspectorArithmetic.value(input), n.isFinite { apply(min(range.upperBound,max(range.lowerBound,n))) }
        }.modifier(VariableAccessory(number: fields[label]))
    }
    private func changeBoard(_ mutation: (inout Artboard)->Void) {
        var copy = board
        mutation(&copy)
        updateBoard(copy)
    }
    private func commitCanvasEdit(_ updated: Artboard) {
        updateBoard(updated)
        // Reflow, component rules and a concurrent edit can change the accepted geometry.
        // Display that exact board before the gesture releases its preview.
        if let canvas = panelLayout.canvas, canvas.board.id == updated.id,
           let accepted = document.boards.first(where: { $0.id == updated.id }), canvas.board != accepted {
            canvas.updateDocumentBoard(accepted)
        }
    }
    private func updateBoard(_ updated: Artboard) { _ = commitBoard(updated) }
    private func commitBoard(_ updated: Artboard, assistantReply: UUID? = nil) -> Bool {
        guard !devMode, let target = document.boards.firstIndex(where:{ $0.id == updated.id }) else { return false }
        let previous = document.boards[target]
        guard previous != updated else { return false }
        if commentOnly {
            var next = document
            next.boards[target].comments = updated.comments
            document = next
            return true
        }
        var copy = updated
        if document.variables?.isEmpty == false {
            let prior = Dictionary(uniqueKeysWithValues: previous.layers.map { ($0.id, $0) })
            for i in copy.layers.indices {
                guard let old = prior[copy.layers[i].id] else { continue }
                if old.textVariable != nil, old.textVariable == copy.layers[i].textVariable, old.text != copy.layers[i].text {
                    copy.layers[i].textVariable = nil
                }
                guard let bindings = copy.layers[i].numberVariables else { continue }
                for (key, id) in bindings where old.numberVariables?[key] == id {
                    if let field = NumberProperty(rawValue: key), field.read(old) != field.read(copy.layers[i]) {
                        copy.layers[i].numberVariables?.removeValue(forKey: key)
                    }
                }
            }
        }
        let oldGraph = previous.scene
        let graph = copy.scene
        for instance in previous.layers where instance.instanceOf != nil && graph.byID[instance.id]?.layer.instanceOf != nil {
            let old = oldGraph.subtree([instance.id]).dropFirst()
            let new = graph.subtree([instance.id]).dropFirst()
            if old.map(\.id) != new.map(\.id) || old.map(\.layer.parentID) != new.map(\.layer.parentID) {
                errorMessage = "Detach this instance before changing its layer structure."
                return false
            }
        }
        for item in graph.ordered where item.layer.instanceOf != nil || item.layer.component != nil {
            if graph.ancestors(of:item.id).contains(where:{ graph.byID[$0]?.layer.component != nil || graph.byID[$0]?.layer.instanceOf != nil }) {
                errorMessage = "Place the component or instance outside the main component."
                return false
            }
        }
        if var threads = copy.comments {
            for i in threads.indices {
                if let id = threads[i].anchor, graph.byID[id] == nil {
                    threads[i].point = threads[i].location(in:oldGraph); threads[i].anchor = nil
                }
            }
            copy.comments = threads
        }
        copy.applyConstraints(from: previous)
        copy.noteOverrides(from:previous)
        copy.reflow()
        var next = document
        next.boards[target] = copy
        if copy.layers.count < previous.layers.count {
            let deleted = Set(previous.layers.map(\.id)).subtracting(copy.layers.map(\.id))
            for i in next.boards.indices { next.boards[i].clearPrototypeDestinations(deleted) }
        }
        next.syncInstances()
        if let assistantReply {
            guard next != document else { return false }
            guard let tab = tabs.current, tab.id == documentSession else { return false }
            return tab.document.applyAssistantChange(next, reply: assistantReply)
        }
        document = next
        return true
    }
    private func formatBullets(_ action: Layer.BulletEdit, layer id: UUID, selection: CanvasTextSelection?) {
        changeBoard { page in
            if let i = page.layers.firstIndex(where: { $0.id == id }) {
                page.layers[i].formatBullets(action, selection: selection)
            }
        }
    }

    private func edit(_ id: UUID,_ mutation: (inout Layer)->Void) {
        changeBoard { art in
            if let i = art.layers.firstIndex(where: { $0.id == id }) {
                let previous = art.layers[i]
                mutation(&art.layers[i])
                art.layers[i].reconcileTextStyle(afterEditing: previous)
            }
        }
    }
    private func switchBoard(_ id: UUID) { activeID = id; selection = []; tool = .select; focusRequest = UUID(); fit(false) }
    private func requestLayerEditing(_ id: UUID) {
        guard !devMode else { return }
        layerEditRequest = nil
        DispatchQueue.main.async { layerEditRequest = id }
    }
    private func duplicate() {
        var page = board
        let result: Set<UUID>
        if !smartMarked.isEmpty, let smart = SmartSelection(selection,scene:scene) { result = smart.editing(smartMarked,duplicate:true,in:&page) }
        else {
            let graph = page.scene
            result = graph.roots(of:Set(editable.map(\.id))).reduce(into:Set<UUID>()) { result,id in
                result.formUnion(page.insertCopies(graph.branchCopies([id]),in:graph.byID[id]?.layer.parentID,offset:12))
            }
        }
        updateBoard(page)
        selection = result
        focusRequest = UUID()
    }
    private func remove() {
        if !smartMarked.isEmpty, let smart = SmartSelection(selection,scene:scene) {
            var page = board
            let remaining = smart.editing(smartMarked,duplicate:false,in:&page)
            updateBoard(page); selection = remaining; smartMarked = []; return
        }
        let ids = Set(editable.map(\.id))
        changeBoard { $0.removeBranches(ids) }
        selection.subtract(ids)
    }
    private func arrange(front: Bool) {
        let ids = self.scene.roots(of: Set(editable.map(\.id)))
        let layers = board.layers.filter { ids.contains($0.id) }
        changeBoard { art in
            art.layers.removeAll { ids.contains($0.id) }
            art.layers.insert(contentsOf:layers, at:front ? art.layers.count : 0)
        }
    }
    private var canAlign: Bool {
        guard !editable.isEmpty, editable.count == selected.count, Set(editable.map(\.parentID)).count == 1 else { return false }
        if let parent = editable[0].parentID, self.scene.byID[parent]?.layer.stack != nil,
           editable.contains(where: { $0.absolutePosition != true }) { return false }
        return editable.count > 1 || editable[0].parentID != nil
    }

    private func distribute(horizontal: Bool) {
        guard canAlign, editable.count >= 3 else { return }
        let sorted = editable.sorted { horizontal ? $0.x < $1.x : $0.y < $1.y }
        guard let first = sorted.first, let last = sorted.last else { return }
        let end = horizontal ? last.rect.maxX : last.rect.maxY
        let start = horizontal ? first.x : first.y
        let total = sorted.reduce(0.0) { $0 + (horizontal ? $1.width : $1.height) }
        let gap = (end-start-total) / Double(sorted.count-1)
        var next = start
        changeBoard { art in
            for layer in sorted {
                if layer.id != first.id && layer.id != last.id, let i = art.layers.firstIndex(where: { $0.id == layer.id }) {
                    if horizontal { art.layers[i].x = next } else { art.layers[i].y = next }
                }
                next += (horizontal ? layer.width : layer.height) + gap
            }
        }
    }
    private func align(_ action: AlignmentAction) {
        guard canAlign else { return }
        let items = editable
        let ids = Set(items.map(\.id))
        let r: CGRect
        if items.count == 1, let parent = items[0].parentID, let frame = self.scene.byID[parent] {
            r = CGRect(origin: .zero, size: frame.rect.size)
        } else { r = items.reduce(CGRect.null) { $0.union($1.rect) } }
        guard !r.isNull else { return }
        changeBoard { art in
            for i in art.layers.indices where ids.contains(art.layers[i].id) {
                let layer = art.layers[i]
                switch action {
                case .left: art.layers[i].x = r.minX
                case .horizontal: art.layers[i].x = r.midX-layer.width/2
                case .right: art.layers[i].x = r.maxX-layer.width
                case .top: art.layers[i].y = r.minY
                case .vertical: art.layers[i].y = r.midY-layer.height/2
                case .bottom: art.layers[i].y = r.maxY-layer.height
                }
            }
        }
    }
    private func importImage() {
        guard !commentOnly else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image,.movie] + CanvasDocumentImport.contentTypes
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { importMedia(panel.urls, at:nil) }
    }
    private func importMedia(_ urls: [URL], at point: CGPoint?) {
        guard !commentOnly, !devMode else { return }
        let pageID = board.id, graph = self.scene
        let current = selection.count == 1 ? selection.first.flatMap { graph.byID[$0] } : nil
        let parent = point.map { graph.frame(at:$0) } ?? (current?.layer.kind == .frame ? current?.id : current?.layer.parentID)
        let frame = parent.flatMap { graph.byID[$0]?.rect }
        let area = frame ?? graph.bounds()
        let anchor = point ?? (area.isNull ? .zero : CGPoint(x:area.midX,y:area.midY))
        Task { @MainActor in
            var documentLayers = [Layer]()
            let bounds = graph.bounds()
            var origin = point ?? (bounds.isNull ? .zero : CGPoint(x: bounds.maxX + 96, y: bounds.minY))
            var placed = [Layer](), errors = [String]()
            for url in urls {
                do {
                    if CanvasDocumentImport.supports(url) {
                        let layers = try await CanvasDocumentImport.layers(from: url, at: origin)
                        documentLayers.append(contentsOf: layers)
                        if let last = layers.last(where: { $0.parentID == nil }) { origin.y = last.rect.maxY + 96 }
                        continue
                    }
                    var layer = try await MediaImport.layer(url)
                    let ratio = frame.map { min(1,$0.width/layer.width,$0.height/layer.height) } ?? 1
                    layer.width *= ratio; layer.height *= ratio
                    let offset = CGFloat(placed.count)*20
                    layer.x = anchor.x-layer.width/2+offset; layer.y = anchor.y-layer.height/2+offset
                    placed.append(layer)
                } catch { errors.append(url.lastPathComponent + ": " + error.localizedDescription) }
            }
            if !placed.isEmpty || !documentLayers.isEmpty, var page = document.boards.first(where:{ $0.id == pageID }) {
                let destination = page.layers.contains(where:{ $0.id == parent }) ? parent : nil
                for layer in placed { page.place(layer,in:destination) }
                page.layers.append(contentsOf: documentLayers)
                if commitBoard(page), pageID == board.id {
                    selection = Set((placed + documentLayers.filter { $0.parentID == nil }).map(\.id))
                    tool = .select
                    focusRequest = UUID()
                    if point == nil && !documentLayers.isEmpty { fit(true) }
                }
            }
            if !errors.isEmpty { errorMessage = errors.joined(separator:"\n") }
        }
    }
    private func export(_ type: UTType) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        let board: Artboard
        do { board = try self.board.exportArea(selection:selection) }
        catch { errorMessage = "Select a visible layer or draw on the page before exporting."; return }
        panel.nameFieldStringValue = board.name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data: Data
            if type == .png { data = try BoardRenderer.png(board) }
            else if type == .svg { data = try SVGExport.data(for:board) }
            else {
                let view = PrintView(frame:board.rect)
                view.board = board
                data = view.dataWithPDF(inside:board.rect)
            }
            try data.write(to:url,options:.atomic)
        } catch { errorMessage = error.localizedDescription }
    }
}

final class PrintView: NSView {
    var board = Artboard()
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { BoardRenderer.draw(board, forPDF: true) }
}
enum AlignmentAction: String, CaseIterable {
    case left = "Align left", horizontal = "Align horizontal centers", right = "Align right"
    case top = "Align top", vertical = "Align vertical centers", bottom = "Align bottom"
    var icon: String {
        switch self {
        case .left: "align.horizontal.left"
        case .horizontal: "align.horizontal.center"
        case .right: "align.horizontal.right"
        case .top: "align.vertical.top"
        case .vertical: "align.vertical.center"
        case .bottom: "align.vertical.bottom"
        }
    }
}
struct InspectorFieldSurface: ViewModifier {
    var accessory: AnyView?
    var focused = false
    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content
            if let accessory {
                Rectangle().fill(.primary.opacity(0.16)).frame(width: 1, height: 22).accessibilityHidden(true)
                accessory
            }
        }.background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(focused ? Color.accentColor : .clear).allowsHitTesting(false) }
    }
}

struct StringField: View {
    var label: String
    var value: String
    var placeholder: String? = nil
    var scrubValue: Double? = nil
    var scrubRange: ClosedRange<Double>? = nil
    var scrubStep = 1.0
    var scrubSuffix = ""
    var inlineSymbol: String? = nil
    var accessory: AnyView? = nil
    var apply: (String)->Void
    @State private var draft = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let compact = ["X", "Y", "W", "H"].contains(label)
            if !compact && inlineSymbol == nil && !label.isEmpty { fieldCaption(["Radius": "Corner radius", "Opacity %": "Opacity (%)"][label] ?? label) }
            HStack(spacing: 6) {
                if let scrubValue {
                    ZStack {
                        if compact { Text(label).font(.caption.weight(.medium)) }
                        else { Image(systemName: inlineSymbol ?? ["Opacity %":"circle.lefthalf.filled","Radius":"rectangle.roundedtop","Size":"textformat.size","Line height":"arrow.up.and.down.text.horizontal","Width":"lineweight"][label] ?? "arrow.left.and.right").font(.caption) }
                        NumericDrag(value: scrubValue, range: scrubRange, step: scrubStep) { number in
                            apply(number.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) + scrubSuffix)
                        }
                    }.foregroundStyle(.secondary).frame(width:19,height:26).pointerStyle(.columnResize).help("Drag to change " + label + ". Option for fine steps, Shift for large steps.")
                }
                TextField(label,text:$draft,prompt: placeholder.map { Text($0) }).labelsHidden().textFieldStyle(.plain).focused($focused)
                    .onSubmit { focused = false }
            }.modifier(InlineNumberVariable()).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .modifier(InspectorFieldSurface(accessory: accessory, focused: focused))
        }
        .onAppear { draft = value }
        .onChange(of:value) { draft = value }
        .onChange(of:focused) { _,active in
            if !active && draft != value {
                let input = draft
                draft = value
                apply(input)
            }
        }
    }
}
private extension Editor {
    var componentLibrary: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Local components").font(.headline)
            if document.mainComponents.isEmpty {
                Text("Select layers and choose Create Component to add your first component.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:10) {
                        ForEach(document.mainComponents) { layer in
                            if let definition = layer.component {
                                Button { libraryOpen = false; insert(definition.id) } label: {
                                    HStack {
                                        Image(systemName:"diamond.fill").foregroundStyle(.purple)
                                        VStack(alignment:.leading) {
                                            Text(definition.name)
                                            Text(summary(definition)).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName:"plus")
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).help("Insert instance")
                            }
                        }
                    }
                }
            }
        }.padding(16).frame(width:260).frame(maxHeight:330)
    }

    @ViewBuilder var componentActions: some View {
        if let layer = selected.first, selected.count == 1, let def = layer.component {
            Text("Component").font(.headline)
            StringField(label:"Family",value:def.name) { value in
                let value = value.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !value.isEmpty else { return }
                var design = document
                for p in design.boards.indices {
                    for i in design.boards[p].layers.indices where design.boards[p].layers[i].component?.family == def.family {
                        design.boards[p].layers[i].component?.name = value
                    }
                }
                design.syncInstances()
                document = design
            }
            ForEach(def.properties.keys.sorted(),id:\.self) { key in
                StringField(label:key,value:def.properties[key] ?? "") { value in
                    guard !value.isEmpty else { return }
                    var props = def.properties
                    props[key] = value
                    guard !document.mainComponents.contains(where:{
                        $0.id != layer.id && $0.component?.family == def.family && $0.component?.properties == props
                    }) else { errorMessage = "A variant already uses these values."; return }
                    edit(layer.id) { item in
                        item.component?.properties = props
                        if item.parentID.flatMap({ self.scene.byID[$0]?.layer.componentSet }) == def.family {
                            item.name = props.sorted { $0.key < $1.key }.map(\.value).joined(separator:", ")
                        }
                    }
                }
            }
            Button("Add property…") { propertyName = ""; addPropertyTo = def.family }
            HStack {
                Button("Add variant") {
                    var page = board
                    if let id = page.addVariant(to:layer.id) { updateBoard(page); selection = [id]; fit(false) }
                }
                Button("Insert instance") { insert(def.id) }
            }
        } else if let layer = selected.first, selected.count == 1, let root = board.instanceRoot(of:layer.id),
                  let key = self.scene.byID[root]?.layer.instanceOf,
                  let source = document.mainComponents.first(where:{ $0.component?.id == key }), let def = source.component {
            Text(def.name).font(.headline)
            let variants = document.mainComponents.compactMap(\.component).filter { $0.family == def.family }
            Picker("Variant",selection:Binding(get:{ key },set:{ variant in
                var design = document
                if let i = design.boards[index].layers.firstIndex(where:{ $0.id == root }) {
                    design.boards[index].layers[i].instanceOf = variant
                    design.syncInstances()
                    document = design
                    selection = [root]
                }
            })) {
                ForEach(variants) { Text(summary($0)).tag($0.id) }
            }
            Button("Go to main component") {
                if let page = document.boards.first(where:{ $0.layers.contains(where:{ $0.id == source.id }) }) {
                    switchBoard(page.id)
                    DispatchQueue.main.async { selection = [source.id]; fit(true) }
                }
            }
            Button("Reset overrides") {
                var design = document
                let ids = Set(self.scene.subtree([root]).map(\.id))
                for i in design.boards[index].layers.indices where ids.contains(design.boards[index].layers[i].id) {
                    design.boards[index].layers[i].overrides = nil
                    design.boards[index].layers[i].componentValues = nil
                }
                design.syncInstances()
                document = design
            }
            Button("Detach instance") { changeBoard { $0.detach(root) } }
        } else if selected.count > 1 && selected.allSatisfy({ $0.component != nil }) {
            Button("Combine as variants") { combineVariants() }
        } else if selected.count == 1, let family = selected.first?.componentSet {
            Text("Variants").font(.headline)
            ForEach(document.mainComponents.filter { $0.component?.family == family }) { layer in
                if let def = layer.component { Button(summary(def)) { selection = [layer.id] } }
            }
        } else {
            Button("Create Component",action:createComponent).disabled(editable.isEmpty)
        }
    }

    func summary(_ definition: ComponentDefinition) -> String {
        definition.properties.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator:" · ")
    }
    func createComponent() {
        var page = board
        guard let id = page.defineComponent(Set(editable.map(\.id))) else {
            errorMessage = "Choose editable sibling layers outside an existing component or instance."
            return
        }
        updateBoard(page)
        selection = [id]
    }
    func insert(_ definition: UUID) {
        var design = document
        guard let id = design.insertInstance(of:definition,on:board.id) else { return }
        document = design
        selection = [id]
        fit(true)
    }
    func addProperty(_ family: UUID) {
        let key = propertyName.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var design = document
        for p in design.boards.indices {
            for i in design.boards[p].layers.indices where design.boards[p].layers[i].component?.family == family {
                if design.boards[p].layers[i].component?.properties[key] == nil {
                    design.boards[p].layers[i].component?.properties[key] = "Default"
                }
            }
        }
        document = design
    }
    func combineVariants() {
        var page = board
        let members = editable
        guard members.count > 1, members.allSatisfy({ $0.component != nil }),
              members.allSatisfy({ member in !page.layers.contains(where:{ $0.componentSet == member.component?.family && $0.componentSet != nil }) }),
              let family = members.first?.component, let id = page.wrap(Set(members.map(\.id))),
              let set = page.layers.firstIndex(where:{ $0.id == id }) else {
            errorMessage = "Select main components with the same parent that are outside existing variant sets."
            return
        }
        page.layers[set].componentSet = family.family
        page.layers[set].name = family.name + " variants"
        page.layers[set].clipsContent = false
        page.layers[set].widthMode = .hug
        page.layers[set].heightMode = .hug
        page.layers[set].stack = StackLayout(axis:.horizontal,gap:24,padding:16)
        for (n,member) in members.enumerated() {
            if let i = page.layers.firstIndex(where:{ $0.id == member.id }) {
                page.layers[i].component?.family = family.family
                page.layers[i].component?.name = family.name
                page.layers[i].component?.properties = ["State":n == 0 ? "Default" : "Variant \(n+1)"]
            }
        }
        updateBoard(page)
        selection = [id]
    }
}

func fieldCaption(_ title: String) -> some View {
    Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
}

@Observable final class CameraZoom {
    struct Request {
        let id = UUID()
        let scale: Double
    }
    private(set) var percent: Int
    private(set) var request: Request?
    init(value: Double = 1) { percent = Int((value * 100).rounded()) }
    func report(_ scale: Double) {
        let next = Int((scale * 100).rounded())
        if next != percent { percent = next }
    }
    func choose(_ scale: Double) {
        request = Request(scale: scale)
        report(scale)
    }
}
private struct ZoomControl: View {
    let camera: CameraZoom
    let hasSelection: Bool
    let fit: (Bool) -> Void
    let stopFollowing: () -> Void
    var body: some View {
        Menu {
            Button("Zoom to Fit") { fit(false) }
            Button("Zoom to Selection") { fit(true) }.disabled(!hasSelection)
            ForEach([25,50,75,100,150,200,400], id: \.self) { n in
                Button("\(n)%") { stopFollowing(); camera.choose(Double(n)/100) }
            }
        } label: { Text("\(camera.percent)%").monospacedDigit() }
        .menuStyle(.borderlessButton).fixedSize()
    }
}

@Observable private final class PanelLayout {
    var layersWidth: Double
    var inspectorWidth: Double
    @ObservationIgnored weak var canvas: DrawingView?
    @ObservationIgnored private var lastInsets = NSEdgeInsetsZero

    init() {
        let defaults = UserDefaults.standard
        layersWidth = defaults.object(forKey: "layersPanelWidth") as? Double ?? 238.0
        inspectorWidth = defaults.object(forKey: "designPanelWidth") as? Double ?? 270.0
    }
    func attach(canvas: DrawingView) {
        self.canvas = canvas
        canvas.canvasInsets = lastInsets
    }
    func updateInsets(left: CGFloat, right: CGFloat) {
        let next = NSEdgeInsets(top: 0, left: left, bottom: 0, right: right)
        lastInsets = next
        canvas?.canvasInsets = next
    }
    func persistLayers() { UserDefaults.standard.set(layersWidth, forKey: "layersPanelWidth") }
    func persistInspector() { UserDefaults.standard.set(inspectorWidth, forKey: "designPanelWidth") }
}

/// Full-bleed Figma-style workspace layout: the Metal canvas never resizes or reallocates
/// its MSAA/stencil textures when sidepanels open, close, or drag-resize.
private struct EditorSplitLayout<Left: View, Header: View, Canvas: View, Shelf: View, Right: View>: View {
    let layout: PanelLayout
    let showLayers: Bool
    let showInspector: Bool
    let assistantOpen: Bool
    let reduceMotion: Bool
    let left: Left
    let header: Header
    let canvas: Canvas
    let shelf: Shelf
    let right: Right

    var body: some View {
        GeometryReader { geometry in
            let limit = min(480, max(250, (geometry.size.width - 280) / 2))
            let leftWidth = min(limit, max(196, layout.layersWidth))
            let rightWidth = min(limit, max(assistantOpen ? 320 : 238, layout.inspectorWidth))
            let leftInset = showLayers ? leftWidth : 0
            let rightInset = showInspector ? rightWidth : 0
            let _ = layout.updateInsets(left: leftInset, right: rightInset)

            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    header
                        .padding(.leading, leftInset)
                        .padding(.trailing, rightInset)
                    Divider()
                        .padding(.leading, leftInset)
                        .padding(.trailing, rightInset)
                    ZStack(alignment: .bottom) {
                        canvas
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        shelf
                            .padding(.leading, leftInset)
                            .padding(.trailing, rightInset)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)

                left
                    .frame(width: leftWidth, height: geometry.size.height)
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1).allowsHitTesting(false)
                    }
                    .overlay(alignment: .trailing) {
                        PanelDivider(width: leftWidth, trailingPanel: false, resize: {
                            layout.layersWidth = min(limit, max(196, $0))
                        }, onEnd: { _ in
                            layout.persistLayers()
                        }).frame(width: 9).frame(maxHeight: .infinity)
                    }
                    .offset(x: showLayers ? 0 : -leftWidth)
                    .allowsHitTesting(showLayers)
                    .accessibilityHidden(!showLayers)

                right
                    .frame(width: rightWidth, height: geometry.size.height)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1).allowsHitTesting(false)
                    }
                    .offset(x: showInspector ? geometry.size.width - rightWidth : geometry.size.width)
                    .allowsHitTesting(showInspector)
                    .accessibilityHidden(!showInspector)

                if showInspector {
                    // Center the resize target on the boundary, leaving the inspector gutter for fill handles.
                    PanelDivider(width: rightWidth, trailingPanel: true, resize: {
                        layout.inspectorWidth = min(limit, max(238, $0))
                    }, onEnd: { _ in
                        layout.persistInspector()
                    })
                        .frame(width: 9, height: geometry.size.height)
                        .offset(x: geometry.size.width - rightWidth - 3)
                }
            }
            .clipped()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: showLayers)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: showInspector)
        }
    }
}

private struct SearchLayerHighlight: View {
    let id: UUID
    let hover: LayerHover
    let accent: Color
    let selected, inBranch: Bool
    @State private var highlighted = false

    var body: some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(selected ? accent.opacity(0.24) : inBranch ? accent.opacity(highlighted ? 0.19 : 0.13)
                  : Color.primary.opacity(highlighted ? 0.09 : 0))
            .onReceive(hover.$canvasID.map { $0 == id }.removeDuplicates()) { highlighted = $0 }
    }
}
