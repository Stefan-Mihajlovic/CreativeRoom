import Foundation

struct ChatGPTModel: Decodable, Identifiable {
    let slug, display_name: String
    let visibility: String?
    var codexOptions: CodexModelOptions?
    var id: String { slug }
}

struct ChatGPTDesignClient {
    var session = URLSession.shared
    private func request(_ path: String, token: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/" + path)!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 180
        return request
    }
    private func check(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300: return
        case 401: throw AssistantError("Your ChatGPT session has expired. Sign in again from the account menu.")
        case 403: throw AssistantError("This account or workspace does not permit ChatGPT plan use here.")
        case 429: throw AssistantError("ChatGPT usage limit reached. Open Manage usage to review your limits.")
        default: throw AssistantError("ChatGPT could not complete the request (HTTP \(status)). Try again.")
        }
    }
    func models(token: String) async throws -> [ChatGPTModel] {
        let (data, response) = try await session.data(for: request("models", token: token))
        try check(response)
        struct Catalog: Decodable { var models: [ChatGPTModel] }
        let list = try JSONDecoder().decode(Catalog.self, from: data).models.filter { $0.visibility == "list" }
        guard !list.isEmpty else { throw AssistantError("No models are available for this ChatGPT plan.") }
        return list
    }

    func generate(token: String, model: String, context: String, history: [[String: String]], prompt: String, references: [DesignChatAttachment.Part] = [], instructions: String = AssistantEdits.instructions, onProgress: @escaping DesignWorkHandler = { _ in }) async throws -> AssistantEdits {
        var req = request("responses", token: token)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        var input: [[String: Any]] = history
        let text = "Current selection (JSON):\n" + context + "\n\nRequested change:\n" + prompt
        if references.isEmpty {
            input.append(["role": "user", "content": text])
        } else {
            var content = [["type": "input_text", "text": text]]
            for part in references {
                switch part {
                case .text(let value): content.append(["type": "input_text", "text": value])
                case .picture(let data, let mime):
                    content.append(["type": "input_image", "image_url": "data:" + mime + ";base64," + data.base64EncodedString()])
                }
            }
            input.append(["role": "user", "content": content])
        }
        var body: [String: Any] = ["model": model, "instructions": instructions,
                                   "input": input, "stream": true, "store": false, "reasoning": ["summary": "auto"]]
        while true {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (bytes, response) = try await session.bytes(for: req)
            if let status = (response as? HTTPURLResponse)?.statusCode, [400, 403].contains(status), body["reasoning"] != nil {
                var errorBody = Data()
                for try await byte in bytes {
                    errorBody.append(byte)
                    if errorBody.count >= 8192 { break }
                }
                let detail = String(decoding: errorBody, as: UTF8.self).lowercased()
                if detail.contains("reasoning") || detail.contains("summary") {
                    body.removeValue(forKey: "reasoning")
                    continue
                }
            }
            try check(response)
            var stream = DesignResponseStream()
            for try await line in bytes.lines {
                try Task.checkCancellation()
                let result = try stream.consume(line)
                if let progress = stream.progress { await onProgress(progress) }
                if let result { return result }
            }
            break
        }
        throw AssistantError("ChatGPT disconnected before finishing. Try again.")
    }
}

struct DesignResponseStream {
    private var output = ""
    private(set) var progress: DesignWorkUpdate?
    private var commentaryID: String?
    private var size = 0
    mutating func consume(_ line: String) throws -> AssistantEdits? {
        progress = nil
        guard line.hasPrefix("data:") else { return nil }
        let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if data == "[DONE]" { return nil }
        guard let event = try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else {
            throw AssistantError("Invalid ChatGPT response.")
        }
        switch event["type"] as? String {
        case "response.reasoning_summary_text.delta", "response.reasoning_summary_text.done":
            if let id = event["item_id"] as? String, let index = event["summary_index"] as? Int {
                let delta = event["delta"] as? String
                progress = .init(id: "\(id)/summary/\(index)", text: delta ?? event["text"] as? String ?? "", isDelta: delta != nil)
            }
        case "response.output_item.added":
            if let item = event["item"] as? [String: Any], item["type"] as? String == "message",
               item["phase"] as? String == "commentary" { commentaryID = item["id"] as? String }
        case "response.output_text.delta":
            if let id = event["item_id"] as? String, id == commentaryID {
                progress = .init(id: id, text: event["delta"] as? String ?? "", isDelta: true)
                return nil
            }
            let delta = event["delta"] as? String ?? ""
            size += delta.utf8.count
            guard size <= 1_000_000 else { throw AssistantError("This response is too large. Try a smaller change.") }
            output += delta
        case "response.completed":
            return try AssistantEdits.decodeModelResponse(output)
        case "response.failed", "response.incomplete", "error":
            let details = (event["response"] as? [String: Any])?["error"] as? [String: Any] ?? event["error"] as? [String: Any] ?? event
            let code = details["code"] as? String ?? ""
            if code.contains("usage_limit") || code.contains("usage_unavailable") {
                throw AssistantError("ChatGPT plan usage is unavailable. Open Manage usage to review your limits.")
            }
            throw AssistantError(details["message"] as? String ?? "ChatGPT did not finish this edit. Try a smaller change.")
        default: break
        }
        return nil
    }
}

extension AssistantEdits {
    static func decodeModelResponse(_ output: String) throws -> AssistantEdits {
        var json = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```"), json.hasSuffix("```"), let start = json.firstIndex(of: "\n") {
            json = String(json[json.index(after: start)...].dropLast(3))
        }
        guard var edits = try? JSONDecoder().decode(AssistantEdits.self, from: Data(json.utf8)) else {
            throw AssistantError("The assistant did not return an editable design. Try rephrasing your request.")
        }
        if json.utf8.count <= 150_000 { edits.sourceJSON = json }
        return edits
    }
}
