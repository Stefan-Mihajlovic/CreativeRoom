import Foundation
import Security

enum ModelProvider: String, CaseIterable, Identifiable {
    case gemini, grok, kimi, lmStudio, ollama
    var id: Self { self }
    var name: String {
        switch self {
        case .gemini: "Google Gemini"
        case .grok: "Grok"
        case .kimi: "Kimi"
        case .lmStudio: "LM Studio"
        case .ollama: "Ollama"
        }
    }
    var local: Bool { self == .lmStudio || self == .ollama }
    var endpoint: URL {
        let address: String
        switch self {
        case .gemini: address = "https://generativelanguage.googleapis.com/v1beta/openai"
        case .grok: address = "https://api.x.ai/v1"
        case .kimi: address = "https://api.moonshot.ai/v1"
        case .lmStudio, .ollama:
            let custom = UserDefaults.standard.integer(forKey: "designPort-" + rawValue)
            let port = (1...65535).contains(custom) ? custom : self == .lmStudio ? 1234 : 11434
            address = "http://localhost:\(port)/v1"
        }
        return URL(string: address)!
    }
    func setPort(_ text: String) throws {
        guard let port = Int(text), (1...65535).contains(port) else { throw AssistantError("Enter a server port between 1 and 65535.") }
        UserDefaults.standard.set(port, forKey: "designPort-" + rawValue)
    }
    func forgetKey() throws {
        let result = SecItemDelete(keyItem as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw AssistantError("Could not remove the key from Keychain.") }
    }
    private var keyItem: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "studio.creativeroom.design-chat", kSecAttrAccount as String: rawValue]
    }
    func storeKey(_ key: String) throws {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return }
        let attrs = [kSecValueData as String: Data(value.utf8)]
        var status = SecItemUpdate(keyItem as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(keyItem.merging(attrs) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AssistantError("Could not save the key in Keychain.") }
    }
    private func request(_ path: String) throws -> URLRequest {
        var request = URLRequest(url: endpoint.appendingPathComponent(path))
        request.timeoutInterval = path == "models" ? 12 : 180
        var item = keyItem
        item[kSecReturnData as String] = true
        var value: CFTypeRef?
        if SecItemCopyMatching(item as CFDictionary, &value) == errSecSuccess,
           let data = value as? Data, let key = String(data: data, encoding: .utf8) {
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        } else if !local { throw AssistantError("Enter a " + name + " API key to connect.") }
        return request
    }
    private func response(_ request: URLRequest, session: URLSession) async throws -> Data {
        let (data, result) = try await session.data(for: request)
        guard let http = result as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            struct Failure: Decodable { struct Reason: Decodable { let message: String }; let error: Reason }
            let reason = (try? JSONDecoder().decode(Failure.self, from: data))?.error.message
            throw AssistantError(name + ": " + (reason ?? "Request failed (HTTP \((result as? HTTPURLResponse)?.statusCode ?? 0))."))
        }
        return data
    }
    func models(session: URLSession = .shared) async throws -> [ChatGPTModel] {
        struct Catalog: Decodable { struct Model: Decodable { let id: String }; let data: [Model] }
        let data = try await response(request("models"), session: session)
        let models = try JSONDecoder().decode(Catalog.self, from: data).data.map {
            ChatGPTModel(slug: $0.id, display_name: $0.id, visibility: nil)
        }
        guard !models.isEmpty else { throw AssistantError("No models available in " + name + ".") }
        return models
    }
    func generate(model: String, context: String, history: [[String: String]], prompt: String,
                  references: [DesignChatAttachment.Part], images: Bool, instructions: String = AssistantEdits.instructions, session: URLSession = .shared) async throws -> AssistantEdits {
        var request = try request("chat/completions")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var messages: [[String: Any]] = [["role": "system", "content": instructions]]
        messages.append(contentsOf: history)
        var content: [[String: Any]] = [["type": "text", "text": context + "\n\nRequest: " + prompt]]
        if images {
            for part in references {
                switch part {
                case .text(let value): content.append(["type": "text", "text": value])
                case .picture(let data, let mime):
                    content.append(["type": "image_url", "image_url": ["url": "data:" + mime + ";base64," + data.base64EncodedString()]])
                }
            }
            messages.append(["role": "user", "content": content])
        } else {
            let text = references.compactMap { part -> String? in
                if case let .text(value) = part { return value }
                return nil
            }
            messages.append(["role": "user", "content": ([context, prompt] + text).joined(separator: "\n\n")])
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "messages": messages])
        struct Completion: Decodable { struct Choice: Decodable { struct Message: Decodable { let content: String }; let message: Message }; let choices: [Choice] }
        let data = try await response(request, session: session)
        let text = try JSONDecoder().decode(Completion.self, from: data).choices.first?.message.content ?? ""
        return try AssistantEdits.decodeModelResponse(text)
    }
}
