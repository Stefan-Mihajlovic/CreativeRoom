import SwiftUI

struct DesignProviderOption: Identifiable {
    let id, name, connection, icon: String
    static let options = [
        Self(id: "codex", name: "Codex", connection: "Use your ChatGPT account in Codex", icon: "terminal"),
        Self(id: "antigravity", name: "Google Antigravity", connection: "Use your Google account and Antigravity plan", icon: "sparkles"),
        Self(id: "claude", name: "Claude Code", connection: "Connect with an Anthropic API key", icon: "asterisk"),
        Self(id: "direct", name: "Direct ChatGPT", connection: "Use a supported ChatGPT plan", icon: "bubble.left")
    ] + ModelProvider.allCases.map {
        Self(id: $0.rawValue, name: $0.name, connection: $0.local ? "Connect to the server on this Mac" : "Connect with an API key",
             icon: $0.local ? "desktopcomputer" : "key")
    }
}

/// Recreated when the selection changes, so pending credentials always belong to this provider.
struct DesignProviderSettings: View {
    let provider: String
    var connected: () -> Void = {}
    @AppStorage("creativeRoomShowPlanUsage") private var showCodexUsage = true
    @AppStorage("creativeRoomShowGoogleUsage") private var showGoogleUsage = true
    @AppStorage("creativeRoomLastGoogleTokens") private var lastTokens = -1
    @AppStorage("creativeRoomSeparateCodexAccount") private var privateCodex = false
    @AppStorage private var includeImages: Bool
    @ObservedObject private var account = ChatGPTAccount.shared
    @State private var key = ""
    @State private var port: String
    @State private var message = ""
    @State private var checkedGoogle = false
    @State private var plan: String?
    @State private var task: Task<Void, Never>?
    @State private var installed = AntigravityDesignClient().executable != nil
    private let google = AntigravityDesignClient()
    private let claude = ClaudeDesignClient()

    init(provider: String, connected: @escaping () -> Void = {}) {
        self.provider = provider
        self.connected = connected
        _includeImages = AppStorage(wrappedValue: true, "designImages-" + provider)
        _port = State(initialValue: ModelProvider(rawValue: provider)?.endpoint.port.map(String.init) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch provider {
            case "codex":
                Toggle("Show Codex plan usage", isOn: $showCodexUsage)
                Button("Sign in with Codex…") { run {
                    try await CodexDesignClient(privateAccount: true).login()
                    privateCodex = true
                    connected()
                } }
                if privateCodex { Button("Use local Codex account") { privateCodex = false; connected() } }
            case "antigravity":
                if installed {
                    if let plan { LabeledContent("Connected plan", value: plan) }
                    HStack {
                        if checkedGoogle && plan == nil { Button("Sign in with Google…") { checkGoogle(signIn: true) } }
                        Button("Refresh") { checkGoogle() }
                    }
                    if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity") {
                        Button("Open Antigravity") { NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
                            .help("View remaining model quota in Antigravity → Settings → Models")
                    }
                    Toggle("Show last request’s token usage", isOn: $showGoogleUsage)
                    if showGoogleUsage, lastTokens >= 0 {
                        Text("Last request in CreativeRoom · \(lastTokens.formatted()) tokens").font(.callout).foregroundStyle(.secondary)
                    }
                } else {
                    Button("Install Antigravity CLI") { run {
                        try await google.install()
                        installed = true
                        message = "Antigravity CLI installed."
                    } }
                }
            case "direct":
                if let registration = account.registration { Text(registration.label) }
                Button(account.registration == nil ? "Continue with ChatGPT" : "Add ChatGPT account…") { account.signIn() }
                    .disabled(account.authenticating)
                if account.authenticating { Button("Cancel sign-in") { account.cancelLogin() } }
                if let error = account.accountError { Text(error).foregroundStyle(.orange) }
                Link("Manage ChatGPT usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
            case "claude":
                if claude.executable == nil {
                    Button("Install Claude Code") { run { try await claude.install(); message = "Claude Code installed." } }
                } else {
                    SecureField("Anthropic API key", text: $key)
                    Button("Save API key") { run { try claude.save(key: key); key = ""; message = "API key saved."; connected() } }
                        .disabled(key.isEmpty)
                }
            default:
                if let external = ModelProvider(rawValue: provider) {
                    if external.local { TextField("Server port", text: $port) }
                    SecureField(external.local ? "Server token (optional)" : external.name + " API key", text: $key)
                    Toggle("Include images", isOn: $includeImages)
                    Button(external.local ? "Save connection" : "Save API key") { run {
                        if external.local { try external.setPort(port) }
                        try external.storeKey(key)
                        key = ""
                        message = "Connection settings saved."
                        connected()
                    } }.disabled(!external.local && key.isEmpty)
                }
            }
        }
        .disabled(task != nil)
        .textFieldStyle(.roundedBorder)
        .task(id: installed) {
            guard provider == "antigravity", installed else { return }
            defer { if !Task.isCancelled { checkedGoogle = true } }
            do {
                let status = try await google.status()
                try Task.checkCancellation()
                if task == nil { plan = status.plan ?? "Google account" }
            } catch { /* The sign-in and refresh actions remain available. */ }
        }
        .onDisappear { task?.cancel() }
        if task != nil { HStack { ProgressView().controlSize(.small); Button("Cancel") { task?.cancel() } } }
        if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
    }

    @MainActor private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        message = ""
        task = Task {
            defer { task = nil }
            do { try await action() }
            catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    @MainActor private func checkGoogle(signIn: Bool = false) {
        run {
            let status: AntigravityDesignClient.Catalog
            do { status = try await google.status(signIn: signIn) }
            catch {
                if !Task.isCancelled { plan = nil }
                throw error
            }
            try Task.checkCancellation()
            plan = status.plan ?? "Google account"
            message = "\(status.models.count) models available."
            connected()
        }
    }
}
