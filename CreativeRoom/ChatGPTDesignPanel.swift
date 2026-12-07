import SwiftUI

struct ChatGPTDesignPanel: View {
    @ObservedObject var chat: DesignChatState
    let documentID: UUID
    let pageID: UUID
    let selected: Layer?
    var documentScope = false
    @Binding var pendingPrompt: String?
    @Binding var historyProvider: String?
    @Binding var restoreLast: Bool
    let boards: [Artboard]
    let restoreScope: (UUID?, UUID?) -> Void
    let target: () throws -> AssistantTarget
    let apply: (AssistantEdits, AssistantTarget, UUID) throws -> Void
    let close: () -> Void
    @Environment(\.roomUndo) private var documentUndo
    @State private var undoReply: UUID?
    @State private var redoReply: UUID?
    @ObservedObject private var account = ChatGPTAccount.shared
    @AppStorage("creativeRoomDesignProvider") private var preferredProvider = "codex"
    private var provider: String { historyProvider ?? preferredProvider }
    @AppStorage("creativeRoomSeparateCodexAccount") private var privateCodex = false
    @AppStorage("creativeRoomShowPlanUsage") private var showUsage = true
    @AppStorage("creativeRoomShowGoogleUsage") private var showGoogleUsage = true
    @AppStorage("creativeRoomLastGoogleTokens") private var googleTokens = -1
    @AppStorage("designProviderConnectionRevision") private var connectionRevision = 0
    @State private var identity: CodexIdentity?
    @State private var googleCatalog: AntigravityDesignClient.Catalog?
    @State private var models: [ChatGPTModel] = []
    @State private var model = ""
    @State private var choosing = false
    @State private var clearTarget: String?
    @State private var configuring: String?
    @State private var checkedSession: String?
    @State private var checking = true
    @State private var error = ""
    @State private var archive: String?
    @State private var includeImages = true
    @State private var portInput = ""
    @State private var keyInput = ""
    @State private var windows: [CodexUsageWindow] = []
    @State private var usageRevision = 0
    @State private var refresh = 0
    @State private var activeWork: DesignChatWork?
    @State private var workThread: String?
    @State private var job: Task<Void, Never>?
    @State private var setupJob: Task<Void, Never>?
    @State private var focused = false
    @State private var focusRequest = 0
    @AppStorage(StudioTheme.preference) private var theme = StudioTheme.device
    private var chatAccent: Color { theme.optiFlowzAccent ?? Color(nsColor: NSColor(hex: "7955E5")) }
    private let claude = ClaudeDesignClient()
    private var external: ModelProvider? { ModelProvider(rawValue: provider) }
    private var providerName: String { DesignProviderOption.options.first { $0.id == provider }?.name ?? provider }
    private var sessionKey: String { "\(provider)-\(privateCodex)-\(refresh)-\(connectionRevision)-\(provider == "direct" ? account.loginRevision : 0)" }
    private var thread: String {
        [documentID.uuidString, documentScope ? "file" : pageID.uuidString, documentScope ? "document" : selected?.id.uuidString ?? "", provider, provider == "codex" ? identity?.email ?? "" : provider == "direct" ? account.registration?.id ?? "" : ""].joined(separator: "/")
    }
    private var messages: [DesignChatMessage] { chat.threads[archive ?? thread] ?? [] }
    private var draft: Binding<String> {
        let key = thread
        return Binding(get: { chat.drafts[key] ?? "" }, set: { chat.drafts[key] = $0 })
    }
    private var ready: Bool { !model.isEmpty && !choosing && !checking }
    private var attachments: [DesignChatAttachment] { chat.attachments[thread] ?? [] }
    private var canSend: Bool { ready && (documentScope || selected != nil) && chat.threads[thread] != nil && job == nil && !chat.sending && (!attachments.isEmpty || !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }

    var body: some View {
        VStack(spacing: 0) {
            StudioBanner(artwork: .designChat)
                .overlay(alignment: .topTrailing) { headerActions.padding(6) }
                .padding(9)
            Divider()
            if checking {
                Spacer(); ProgressView().controlSize(.small); Spacer()
            } else if archive != nil {
                transcript
                Text("Saved conversation").font(.caption).foregroundStyle(.secondary).padding(8)
            } else if ready {
                transcript
                if let warning = chat.storageErrors[thread] { Text(warning).font(.caption).foregroundStyle(.orange).padding(.horizontal, 12) }
                composer
            } else {
                ScrollView { setup.frame(maxWidth: .infinity, alignment: .leading).padding(18) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { refreshHistory() }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup, object: documentUndo)
            .merge(with: NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange, object: documentUndo),
                   NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange, object: documentUndo))) { _ in
                refreshHistory()
            }
        .onChange(of: restoreLast, initial: true) { restoreConversation() }
        .onChange(of: checking) { restoreConversation() }
        .onChange(of: thread, initial: true) { archive = nil; if (documentScope || selected != nil) { chat.load(thread) } }
        .onChange(of: pendingPrompt, initial: true) { if pendingPrompt != nil { archive = nil }; consumePrompt() }
        .onChange(of: ready, initial: true) { chat.panelReady = ready; consumePrompt() }
        .onChange(of: job == nil) { consumePrompt() }
        .alert(documentScope ? "Clear document chat?" : "Clear chat for this layer?", isPresented: Binding(get: { clearTarget != nil }, set: { if !$0 { clearTarget = nil } }), presenting: clearTarget) { key in
            Button("Cancel", role: .cancel) { clearTarget = nil }
            Button("Clear chat", role: .destructive) { chat.clear(key); clearTarget = nil }
        } message: { _ in Text("This removes the messages and attachment previews from this conversation. The design stays unchanged.") }
        .task(id: sessionKey) { await connect() }
        .task(id: "\(sessionKey)/\(identity?.email ?? "")/\(ready)/\(usageRevision)/\(showUsage)") {
            guard showUsage, ready, provider == "codex", let identity else { windows = []; return }
            let client = CodexDesignClient(privateAccount: privateCodex)
            repeat {
                let fresh = (try? await client.planWindows(for: identity)) ?? []
                guard !Task.isCancelled else { return }
                windows = fresh
                do { try await Task.sleep(for: .seconds(180)) } catch { return }
            } while !Task.isCancelled
        }
        .onChange(of: provider, initial: true) {
            job?.cancel()
            keyInput = ""
            portInput = external?.endpoint.port.map(String.init) ?? ""
            includeImages = UserDefaults.standard.object(forKey: "designImages-" + provider) as? Bool ?? true
        }
        .onChange(of: selected?.id) { job?.cancel() }
        .onChange(of: ready) { if ready && (documentScope || selected != nil) { focusRequest += 1 } }
        .onDisappear { job?.cancel(); setupJob?.cancel(); if account.authenticating { account.cancelLogin() } }
    }

    private var headerActions: some View {
        HStack(spacing: 1) {
            Menu {
                if ready && (documentScope || selected != nil) {
                    Button(role: .destructive) { clearTarget = thread } label: { Label("Clear chat…", systemImage: "trash") }
                        .disabled(messages.isEmpty && chat.storageErrors[thread] == nil)
                    Divider()
                }
                Button("Choose provider…") { choosing = true; configuring = nil; error = "" }
                if provider == "codex" {
                    if let identity { Text(identity.label + " · " + identity.email) }
                    Button("Sign in with another Codex account…") { choosing = true; configuring = "codex"; loginCodex() }
                    if privateCodex { Button("Use local Codex account") { privateCodex = false; choosing = false } }
                } else if provider == "direct", let registration = account.registration {
                    Text(registration.label)
                    Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                    ForEach(account.accounts.filter { $0.id != registration.id }) { item in
                        Button("Use " + item.label) { account.signIn(item) }
                    }
                    Button("Add account…") { account.signIn() }
                    Button("Sign out") { Task { await account.signOut(); refresh += 1 } }
                } else if provider == "antigravity" {
                    Button("Google connection settings…") { choosing = true; configuring = provider }
                } else if let external {
                    Button("Connection settings…") {
                        portInput = external.endpoint.port.map(String.init) ?? ""
                        choosing = true; configuring = external.rawValue
                    }
                    Button("Forget saved key") { runSetup { try external.forgetKey() } }
                } else if provider == "claude" {
                    Button("Change API key…") { choosing = true; configuring = "claude"; error = "" }
                    Button("Forget saved key") { do { try claude.forgetKey(); refresh += 1 } catch { self.error = error.localizedDescription } }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().disabled(job != nil || setupJob != nil || account.authenticating).accessibilityLabel("Chat options")
            Button(action: close) { Image(systemName: "xmark").frame(width: 22,height: 24).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("Close chat")
        }
        .foregroundStyle(theme == .optiFlowz ? Color.white : Color(nsColor: NSColor(hex: "493272")))
        .environment(\.colorScheme, theme == .optiFlowz ? .dark : .light)
        .padding(.horizontal, 3)
        .background((theme == .optiFlowz ? Color.black : .white).opacity(0.72), in: Capsule())
    }

    private func refreshHistory() {
        undoReply = documentUndo?.undoActionUserInfoValue(forKey: RoomDocument.assistantReplyKey) as? UUID
        redoReply = documentUndo?.redoActionUserInfoValue(forKey: RoomDocument.assistantReplyKey) as? UUID
    }

    private func historyButton(reply: UUID, redo: Bool) -> some View {
        Button {
            guard let manager = documentUndo, manager.groupingLevel == 0 else { return }
            let current = redo ? manager.redoActionUserInfoValue(forKey: RoomDocument.assistantReplyKey)
                              : manager.undoActionUserInfoValue(forKey: RoomDocument.assistantReplyKey)
            guard current as? UUID == reply else { return }
            if redo { manager.redo() } else { manager.undo() }
        } label: {
            Label(redo ? "Redo changes" : "Undo changes", systemImage: redo ? "arrow.uturn.forward" : "arrow.uturn.backward")
        }.controlSize(.small).padding(.top, 3)
    }

    private var transcript: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if messages.isEmpty {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(documentScope ? "Ask about this design" : selected == nil ? "Select a layer to start" : "What would you like to change?")
                                .font(.title3.weight(.semibold))
                            Text(documentScope ? "Review the file or create frames on the current page." : selected == nil ? "Choose a frame or layer on the canvas." : "Describe an edit or ask about this selection. The layers stay editable.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(messages) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            Group {
                                if item.role == .assistant { assistantSignature }
                                else { Text(item.role == .user ? "You" : "Request status").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                            }.padding(.trailing, 18)
                            if let work = item.work { DesignWorkDisclosure(work: work) }
                            if !item.previews.isEmpty {
                                DesignChatAttachmentStrip(previews: item.previews)
                            }
                            Text(item.role == .assistant ? DesignChatMarkdown.render(item.text) : AttributedString(item.text)).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            if item.role == .assistant {
                                if item.id == undoReply { historyButton(reply: item.id, redo: false) }
                                else if item.id == redoReply { historyButton(reply: item.id, redo: true) }
                            }
                        }
                        .frame(maxWidth: item.role == .user ? nil : .infinity, alignment: .leading)
                        .padding(item.role == .user ? 10 : 0)
                        .background(item.role == .user ? chatAccent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                        .modifier(MessageCopyAction(text: item.text, inset: item.role == .user ? 10 : 0))
                        .padding(.leading, item.role == .user ? 24 : 0)
                        .frame(maxWidth: .infinity, alignment: item.role == .user ? .trailing : .leading)
                    }
                    if workThread == (archive ?? thread), let activeWork {
                        VStack(alignment: .leading, spacing: 5) {
                            assistantSignature
                            DesignWorkDisclosure(work: activeWork)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            .onScrollGeometryChange(for: TranscriptPosition.self) { geometry in
                TranscriptPosition(contentHeight: geometry.contentSize.height, visibleBottom: geometry.visibleRect.maxY)
            } action: { previous, current in
                // Follow streamed lines only while the reader was already at the end.
                if workThread == (archive ?? thread), current.contentHeight > previous.contentHeight,
                   previous.contentHeight - previous.visibleBottom < 24 {
                    reader.scrollTo("bottom", anchor: .bottom)
                }
            }
            .onChange(of: messages.last?.id, initial: true) { reader.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private var assistantSignature: some View {
        HStack(spacing: 5) {
            if provider == "claude" || provider == "codex" {
                Image(provider == "claude" ? "ClaudeMark" : "CodexMark").resizable().scaledToFit()
                    .frame(width: 16, height: 16).accessibilityHidden(true)
            }
            Text(providerName).font(.caption.weight(.semibold)).foregroundStyle(chatAccent)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(documentScope ? "Design file" : selected?.name ?? "No selection", systemImage: documentScope ? "doc" : selected?.icon ?? "scope")
                .font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(.secondary)
            if !attachments.isEmpty {
                DesignChatAttachmentStrip(previews: attachments.map(\.preview)) { id in
                    chat.attachments[thread]?.removeAll { $0.id == id }
                }
            }
            DesignChatInput(text: draft, focusRequest: focusRequest, attach: pasteAttachments,
                            submit: { if canSend { send() } }, focusChanged: { focused = $0 })
                .overlay(alignment: .topLeading) {
                    if draft.wrappedValue.isEmpty {
                        Text(DesignChatInput.placeholder).foregroundStyle(.tertiary).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            HStack(spacing: 5) {
                Button(action: chooseFiles) { Image(systemName: "paperclip").frame(width: 22, height: 24) }
                    .buttonStyle(.plain).help("Attach images or documents").accessibilityLabel("Attach images or documents")
                if provider == "codex", let selected = models.first(where: { $0.slug == model }), let options = selected.codexOptions {
                    CodexModelPicker(model: selected, options: options, models: models, selectModel: selectModel)
                        .id(selected.slug)
                        .disabled(job != nil)
                } else if provider == "antigravity", let googleCatalog {
                    AntigravityModelPicker(catalog: googleCatalog, selected: model, selectModel: selectModel)
                        .disabled(job != nil)
                } else {
                    Menu {
                        Text(providerName)
                        ForEach(models) { option in
                            ModelMenuChoice(title: option.display_name, selected: model == option.slug) {
                                selectModel(option.slug)
                            }
                        }
                    } label: {
                        Text(models.first { $0.slug == model }?.display_name ?? providerName).font(.caption.weight(.medium)).lineLimit(1)
                    }.menuStyle(.borderlessButton).fixedSize().disabled(job != nil)
                }
                if showUsage, provider == "codex", let remaining = windows.map(\.remaining).min() {
                    let details = (["Codex plan usage"] + windows.map(\.detail)).joined(separator: "\n")
                    ZStack {
                        Circle().stroke(.secondary.opacity(0.3), lineWidth: 2)
                        Circle().trim(from: 0, to: CGFloat(remaining)/100)
                            .stroke(remaining <= 10 ? Color.orange : chatAccent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }.frame(width: 12, height: 12).padding(4).contentShape(Rectangle())
                    .help(details).accessibilityElement(children: .ignore).accessibilityLabel(details)
                }
                if provider == "antigravity", showGoogleUsage, googleTokens >= 0 {
                    Image(systemName: "chart.bar").foregroundStyle(.secondary)
                        .help("Last Google request in CreativeRoom · " + googleTokens.formatted() + " tokens")
                        .accessibilityLabel("Last Google request: " + googleTokens.formatted() + " tokens")
                }
                Spacer()
                Button { if job != nil { job?.cancel() } else { send() } } label: {
                    Image(systemName: job != nil ? "stop.fill" : "arrow.up").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white).frame(width: 28, height: 28)
                        .background(canSend || job != nil ? chatAccent : Color.secondary.opacity(0.45), in: Circle())
                }.buttonStyle(.plain).disabled(!canSend && job == nil).accessibilityLabel(job == nil ? "Send message" : "Stop response")
            }
        }
        .padding(12).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(focused ? chatAccent.opacity(0.7) : .secondary.opacity(0.35), lineWidth: 1).allowsHitTesting(false) }
        .padding(12)
    }

    private func selectModel(_ slug: String) {
        model = slug
        UserDefaults.standard.set(slug, forKey: "designModel-" + provider)
    }

    private func stage(_ files: [DesignChatAttachment]) throws {
        let updated = attachments + files
        try DesignChatAttachment.validate(updated)
        chat.attachments[thread] = updated
    }

    private func pasteAttachments(_ board: NSPasteboard) -> Bool {
        do {
            guard let files = try DesignChatAttachment.paste(from: board) else { return false }
            try stage(files)
        } catch { chat.append(.notice, error.localizedDescription, in: thread) }
        return true
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = DesignChatAttachment.allowedTypes
        guard panel.runModal() == .OK else { return }
        do { try stage(DesignChatAttachment.readFiles(panel.urls)); focusRequest += 1 }
        catch { chat.append(.notice, error.localizedDescription, in: thread) }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(configuring == nil ? "Choose a provider" : providerName).font(.title3.weight(.semibold))
            if configuring == nil {
                Text("Connect the account you want to use for design chat.").font(.callout).foregroundStyle(.secondary)
                ForEach(DesignProviderOption.options) { item in
                    providerCard(item.name, item.connection, item.icon, item.id)
                }
            } else if provider == "antigravity" {
                DesignProviderSettings(provider: provider) { choosing = false; refresh += 1 }
            } else if let external {
                Text(external.endpoint.absoluteString).font(.caption).foregroundStyle(.secondary)
                if external.local { TextField("Server port", text: $portInput) }
                SecureField(external.local ? "Server token (optional)" : "API key", text: $keyInput)
                Toggle("Include images", isOn: Binding(get: { includeImages }, set: {
                    UserDefaults.standard.set($0, forKey: "designImages-" + provider)
                    includeImages = $0
                }))
                Button("Connect") { runSetup {
                    if external.local { try external.setPort(portInput) }
                    try external.storeKey(keyInput)
                    keyInput = ""
                } }.disabled(setupJob != nil)
            } else if provider == "claude" {
                if claude.executable == nil {
                    Text("Download Claude Code from Anthropic to use it on this Mac.").foregroundStyle(.secondary)
                    Button("Download Claude Code") { runSetup { try await claude.install() } }.disabled(setupJob != nil)
                } else {
                    Text("Claude Code is installed. Requests use your Anthropic API billing.").foregroundStyle(.secondary)
                    SecureField("Anthropic API key", text: $keyInput)
                    Button("Connect") { runSetup { try claude.save(key: keyInput); keyInput = "" } }.disabled(keyInput.isEmpty || setupJob != nil)
                    Link("Get an API key", destination: URL(string:"https://platform.claude.com/settings/keys")!)
                }
            } else if provider == "codex" {
                Button("Sign in with Codex…", action: loginCodex).disabled(setupJob != nil)
                Button("Check local Codex account") { privateCodex = false; refresh += 1 }
            } else {
                Button("Continue with ChatGPT") { account.signIn(account.accounts.first) }.disabled(account.authenticating)
                if let reason = account.accountError { Text(reason).font(.caption).foregroundStyle(.orange) }
            }
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            if setupJob != nil || account.authenticating {
                HStack { ProgressView().controlSize(.small); Button("Cancel") { setupJob?.cancel(); account.cancelLogin() } }
            } else if configuring != nil {
                Button("Other providers") { configuring = nil; keyInput = ""; choosing = true; error = "" }.buttonStyle(.link)
            }
        }
    }

    private func providerCard(_ title: String, _ subtitle: String, _ symbol: String, _ value: String) -> some View {
        Button {
            keyInput = ""; configuring = value; choosing = false; historyProvider = nil; preferredProvider = value; refresh += 1
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(chatAccent).frame(width: 25)
                VStack(alignment: .leading, spacing: 3) { Text(title).fontWeight(.semibold); Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(11).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    @MainActor private func runSetup(_ action: @escaping @MainActor () async throws -> Void) {
        error = ""
        setupJob = Task {
            defer { setupJob = nil }
            do { try await action(); try Task.checkCancellation(); choosing = false; refresh += 1 }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    private func loginCodex() { runSetup { try await CodexDesignClient(privateAccount: true).login(); privateCodex = true } }

    @MainActor private func connect() async {
        checking = true; models = []; googleCatalog = nil; model = ""; identity = nil; error = ""
        let requestedSession = sessionKey
        defer { if !Task.isCancelled { checkedSession = requestedSession; checking = false } }
        do {
            let available: [ChatGPTModel]
            switch provider {
            case "antigravity":
                let catalog = try await AntigravityDesignClient().status()
                try Task.checkCancellation()
                googleCatalog = catalog
                available = catalog.models
            case "claude":
                guard claude.executable != nil, claude.key() != nil else { return }
                available = ["Sonnet", "Opus", "Haiku"].map { ChatGPTModel(slug: $0.lowercased(), display_name: $0, visibility: nil) }
            case "direct":
                guard account.registration != nil else { return }
                available = try await ChatGPTDesignClient().models(token: account.accessToken())
            case let value where ModelProvider(rawValue: value) != nil:
                guard let external else { return }
                available = try await external.models()
            default:
                let result = try await CodexDesignClient(privateAccount: privateCodex).status()
                try Task.checkCancellation()
                guard let user = result.0 else { return }
                identity = user; available = result.1
            }
            try Task.checkCancellation()
            models = available
            let preferred = UserDefaults.standard.string(forKey: "designModel-" + provider)
            model = available.first { $0.slug == preferred }?.slug ?? available.first?.slug ?? ""
            choosing = false; configuring = nil
        } catch {
            if !Task.isCancelled {
                if external != nil || provider == "antigravity" { configuring = provider }
                if configuring != nil { self.error = error.localizedDescription }
            }
        }
    }

    @MainActor private func restoreConversation() {
        guard restoreLast, !checking, checkedSession == sessionKey else { return }
        restoreLast = false
        let accountKey = provider == "codex" ? identity?.email ?? "" : provider == "direct" ? account.registration?.id ?? "" : ""
        guard let key = chat.latest(document: documentID, boards: boards, provider: provider, account: accountKey) else {
            archive = nil
            return
        }
        let parts = key.components(separatedBy: "/")
        chat.load(key)
        guard parts.count >= 5 else { return }
        if parts[1] == "file" && ready { restoreScope(nil, nil) }
        else if ready, let page = UUID(uuidString: parts[1]), let layer = UUID(uuidString: parts[2]),
                boards.first(where: { $0.id == page })?.scene.byID[layer]?.locked == false {
            restoreScope(page, layer)
        } else { archive = key }
    }

    @MainActor private func consumePrompt() {
        guard documentScope, ready, job == nil, let pendingPrompt else { return }
        chat.load(thread)
        guard chat.threads[thread] != nil else { return }
        draft.wrappedValue = pendingPrompt
        self.pendingPrompt = nil
        send()
    }

    @MainActor private func send() {
        guard canSend else { return }
        let key = thread, files = attachments
        let chosenModel = model
        let options = models.first { $0.slug == chosenModel }?.codexOptions
        let effort = options?.effort(UserDefaults.standard.string(forKey: CodexModelOptions.effortKey(chosenModel)))
        let tier = options?.tier(UserDefaults.standard.string(forKey: CodexModelOptions.tierKey(chosenModel)))
        let typed = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let instruction = typed.isEmpty ? "Use the attached references for this design." : typed
        let history = messages.filter { $0.role != .notice }.suffix(10).map { ["role": $0.role == .user ? "user" : "assistant", "content": $0.text] }
        chat.append(.user, instruction, in: key, previews: files.map(\.preview)); draft.wrappedValue = ""
        chat.attachments[key] = nil
        var initialWork = DesignChatWork()
        initialWork.step("Preparing design context")
        activeWork = initialWork
        workThread = key
        chat.sending = true
        job = Task { @MainActor in
            defer { chat.sending = false; job = nil; activeWork = nil; workThread = nil; usageRevision += 1 }
            do {
                let snapshot = try target(), context = try snapshot.context()
                let sendImages = UserDefaults.standard.object(forKey: "designImages-" + provider) as? Bool ?? true
                let preview = external != nil && !sendImages ? [] : try snapshot.visualContext()
                let preparation = Task.detached(priority: .userInitiated) {
                    try DesignChatAttachment.parts(files)
                }
                let attachments = try await withTaskCancellationHandler {
                    try await preparation.value
                } onCancel: {
                    preparation.cancel()
                }
                let references = preview + attachments
                try Task.checkCancellation()
                @MainActor func generate(_ instruction: String) async throws -> AssistantEdits {
                    let onProgress: DesignWorkHandler = { update in
                        guard !Task.isCancelled else { return }
                        activeWork?.record(update)
                    }
                    if let external {
                        return try await external.generate(model: model, context: context, history: history, prompt: instruction, references: references, images: sendImages)
                    }
                    switch provider {
                    case "antigravity":
                        let (edits, tokens) = try await AntigravityDesignClient().generate(model: model, context: context, history: history, prompt: instruction, references: references)
                        googleTokens = tokens ?? -1
                        return edits
                    case "claude": return try await claude.generate(model: model, context: context, history: history, prompt: instruction, references: references)
                    case "direct": return try await ChatGPTDesignClient().generate(token: account.accessToken(), model: model, context: context, history: history, prompt: instruction, references: references, onProgress: onProgress)
                    default:
                        guard let identity else { throw AssistantError("Reconnect your Codex account.") }
                        return try await CodexDesignClient(privateAccount: privateCodex).generate(identity: identity, model: chosenModel, effort: effort, serviceTier: tier?.id, context: context, history: history, prompt: instruction, references: references, onProgress: onProgress)
                    }
                }
                activeWork?.step("Requesting a response from " + providerName)
                var prompt = instruction
                for attempt in 0...1 {
                    let edits = try await generate(prompt)
                    try Task.checkCancellation()
                    guard thread == key else { throw AssistantError("The selection or account changed.") }
                    do {
                        let reply = UUID()
                        try apply(edits, snapshot, reply)
                        if !edits.operations.isEmpty { activeWork?.step("Applied design changes") }
                        activeWork?.finished = Date()
                        chat.append(.assistant, edits.summary, in: key, id: reply, work: activeWork)
                        break
                    } catch let problem as AssistantLayoutProblem where attempt == 0 {
                        activeWork?.step("Requesting a layout correction")
                        prompt = instruction + "\nYour proposed edits (below) were not applied. Return the complete corrected proposal against the original selection. Layout check: " + problem.details + "\n" + (edits.sourceJSON ?? edits.summary)
                    }
                }
            } catch {
                activeWork?.finished = Date()
                chat.append(.notice, Task.isCancelled ? "Request stopped." : error.localizedDescription, in: key, work: activeWork)
                if (chat.drafts[key] ?? "").isEmpty { chat.drafts[key] = typed }
                if (chat.attachments[key] ?? []).isEmpty { chat.attachments[key] = files }
            }
        }
    }
}

private struct TranscriptPosition: Equatable {
    let contentHeight: CGFloat
    let visibleBottom: CGFloat
}

private struct DesignWorkDisclosure: View {
    let work: DesignChatWork
    @State private var expanded: Bool

    init(work: DesignChatWork) {
        self.work = work
        _expanded = State(initialValue: work.finished == nil)
    }

    private func label(at date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(work.started)))
        let elapsed = seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
        if work.finished != nil { return "Worked for " + elapsed }
        return "Thinking…  " + elapsed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    if let end = work.finished {
                        Text(label(at: end))
                    } else {
                        TimelineView(.periodic(from: work.started, by: 1)) { tick in
                            Text(label(at: tick.date)).monospacedDigit()
                        }
                    }
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold)).accessibilityHidden(true)
                }
                .padding(.vertical, 3).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(work.entries) { entry in
                        Text(DesignChatMarkdown.render(entry.text, streaming: work.finished == nil)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 1) }
            }
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

private struct DesignChatAttachmentStrip: View {
    let previews: [DesignChatAttachment.Preview]
    var remove: ((UUID) -> Void)?
    @State private var expanded: DesignChatAttachment.Preview?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row.fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal, showsIndicators: true) { row }
        }
        .popover(item: $expanded) { preview in
            if let image = preview.image {
                VStack(alignment: .leading, spacing: 8) {
                    Image(decorative: image, scale: 1)
                        .resizable().scaledToFit()
                        .frame(width: 360, height: min(360, 360 * CGFloat(image.height) / CGFloat(image.width)))
                    Text(preview.name).font(.caption).lineLimit(2)
                }.padding(12)
            }
        }
    }

    private var row: some View {
        HStack(spacing: 6) {
            ForEach(previews) { preview in
                if let image = preview.image {
                    Button { expanded = preview } label: {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                            .frame(width: 88, height: 76)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.3)) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(preview.name).accessibilityLabel("Preview " + preview.name)
                    .overlay(alignment: .topTrailing) { removeButton(preview) }
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: preview.kind == .image ? "photo" : "doc")
                        Text(preview.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 125)
                        removeButton(preview)
                    }.font(.caption).padding(5).background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                }
            }
        }
    }

    @ViewBuilder private func removeButton(_ preview: DesignChatAttachment.Preview) -> some View {
        if let remove {
            Button { remove(preview.id) } label: {
                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.75)).frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Remove " + preview.name)
        }
    }
}

private struct MessageCopyAction: ViewModifier {
    let text: String
    let inset: CGFloat
    @State private var hovering = false
    @State private var copied = false

    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .overlay(alignment: .topTrailing) {
                if hovering {
                    Button(action: copy) {
                        Image(systemName: copied ? "checkmark" : "square.on.square")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .frame(width: 18, height: 16).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .padding(.top, inset).padding(.trailing, inset)
                    .help(copied ? "Copied" : "Copy message").accessibilityLabel("Copy message")
                }
            }
            .onHover { hovering = $0; if !$0 { copied = false } }
            .accessibilityAction(named: "Copy message", copy)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(text, forType: .string)
    }
}

enum DesignChatMarkdown {
    static func render(_ text: String, streaming: Bool = false) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var source = text
        // A summary heading can arrive as "**Heading", then "*" and "*" in separate events.
        if streaming, source.hasPrefix("**"), !source.dropFirst(2).contains("**") {
            if source == "**" { return AttributedString() }
            source += source.hasSuffix("*") ? "*" : "**"
        }
        return (try? AttributedString(markdown: source, options: options)) ?? AttributedString(text)
    }
}
