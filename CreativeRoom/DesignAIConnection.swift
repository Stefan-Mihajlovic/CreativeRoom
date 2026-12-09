import Foundation

/// A request keeps the provider, account and model selected when it was started.
@MainActor
struct DesignAIConnection {
    let provider: String
    let privateCodex: Bool
    var identity: CodexIdentity?
    var googleCatalog: AntigravityDesignClient.Catalog?
    var models: [ChatGPTModel] = []

    static func connect(provider: String, privateCodex: Bool) async throws -> Self {
        var connection = Self(provider: provider, privateCodex: privateCodex)
        switch provider {
        case "antigravity":
            let catalog = try await AntigravityDesignClient().status()
            connection.googleCatalog = catalog
            connection.models = catalog.models
        case "claude":
            let client = ClaudeDesignClient()
            if client.executable != nil, client.key() != nil {
                connection.models = ["Sonnet", "Opus", "Haiku"].map { ChatGPTModel(slug: $0.lowercased(), display_name: $0, visibility: nil) }
            }
        case "direct":
            if ChatGPTAccount.shared.registration != nil {
                connection.models = try await ChatGPTDesignClient().models(token: ChatGPTAccount.shared.accessToken())
            }
        case "codex":
            let (identity, models) = try await CodexDesignClient(privateAccount: privateCodex).status()
            connection.identity = identity
            if identity != nil { connection.models = models }
        default:
            guard let external = ModelProvider(rawValue: provider) else { throw AssistantError("Choose a provider in Design chat.") }
            connection.models = try await external.models()
        }
        return connection
    }

    var preferredModel: String? {
        let saved = UserDefaults.standard.string(forKey: "designModel-" + provider)
        return models.first { $0.slug == saved }?.slug ?? models.first?.slug
    }

    func generate(model: String, context: String, history: [[String: String]], prompt: String,
                  references: [DesignChatAttachment.Part], images: Bool, instructions: String = AssistantEdits.instructions, onProgress: @escaping DesignWorkHandler = { _ in }) async throws -> AssistantEdits {
        if let external = ModelProvider(rawValue: provider) {
            return try await external.generate(model: model, context: context, history: history, prompt: prompt, references: references, images: images, instructions: instructions)
        }
        switch provider {
        case "antigravity":
            let (edits, tokens) = try await AntigravityDesignClient().generate(model: model, context: context, history: history, prompt: prompt, references: references, instructions: instructions)
            UserDefaults.standard.set(tokens ?? -1, forKey: "creativeRoomLastGoogleTokens")
            return edits
        case "claude":
            return try await ClaudeDesignClient().generate(model: model, context: context, history: history, prompt: prompt, references: references, instructions: instructions)
        case "direct":
            return try await ChatGPTDesignClient().generate(token: ChatGPTAccount.shared.accessToken(), model: model, context: context, history: history, prompt: prompt, references: references, instructions: instructions, onProgress: onProgress)
        default:
            guard let identity else { throw AssistantError("Reconnect your Codex account.") }
            let options = models.first { $0.slug == model }?.codexOptions
            let effort = options?.effort(UserDefaults.standard.string(forKey: CodexModelOptions.effortKey(model)))
            let tier = options?.tier(UserDefaults.standard.string(forKey: CodexModelOptions.tierKey(model)))
            return try await CodexDesignClient(privateAccount: privateCodex).generate(identity: identity, model: model, effort: effort, serviceTier: tier?.id, context: context, history: history, prompt: prompt, references: references, instructions: instructions, onProgress: onProgress)
        }
    }
}
