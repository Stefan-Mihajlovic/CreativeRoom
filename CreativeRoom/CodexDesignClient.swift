import AppKit

struct CodexIdentity: Equatable {
    let email: String
    let plan: String
    var label: String { plan.isEmpty ? "ChatGPT" : "ChatGPT " + plan.capitalized }
}

struct CodexModelOptions: Decodable {
    struct Tier: Decodable, Identifiable {
        let id, name, description: String
    }
    let efforts: [String]
    let defaultEffort: String?
    let tiers: [Tier]
    let defaultTier: String?

    init(entry: [String: Any]) {
        efforts = (entry["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String }
        defaultEffort = entry["defaultReasoningEffort"] as? String
        defaultTier = entry["defaultServiceTier"] as? String
        if let catalog = entry["serviceTiers"] as? [[String: Any]], !catalog.isEmpty {
            tiers = catalog.compactMap {
                guard let id = $0["id"] as? String, !id.isEmpty else { return nil }
                return Tier(id: id, name: $0["name"] as? String ?? id.capitalized, description: $0["description"] as? String ?? "")
            }
        } else {
            tiers = (entry["additionalSpeedTiers"] as? [String] ?? []).map {
                Tier(id: $0 == "fast" ? "priority" : $0, name: $0.capitalized, description: "")
            }
        }
    }

    func effort(_ saved: String?) -> String? {
        if let saved, efforts.contains(saved) { return saved }
        if let defaultEffort, efforts.contains(defaultEffort) { return defaultEffort }
        return efforts.first
    }

    func tier(_ saved: String?) -> Tier? {
        tiers.first { $0.id == (saved ?? defaultTier) }
    }

    static func effortKey(_ model: String) -> String { "designCodexEffort-" + model }
    static func tierKey(_ model: String) -> String { "designCodexTier-" + model }
}

// One stdio connection per operation. Closing the connection cancels its ephemeral turn or login.
final class DesignRPCConnection {
    typealias Object = [String: Any]
    let process = Process()
    let directory: URL
    private let input = Pipe()
    private var lines: AsyncThrowingStream<Data, Error>.Iterator
    private var sequence = 0
    private var earlyEvents = [Object]()

    private let providerName: String
    private let jsonRPC2: Bool

    convenience init(privateAccount: Bool, executable: URL?) throws {
        let fm = FileManager.default
        let paths = executable.map { [$0.path] } ?? ([
            "/Applications/Codex.app/Contents/Resources/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex"
        ] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/codex" })
        guard let path = paths.first(where: fm.isExecutableFile(atPath:)) else {
            throw AssistantError("Install the Codex CLI or desktop app, then click Retry.")
        }
        var environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "PATH", "LANG", "TMPDIR", "CODEX_HOME", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "SSL_CERT_FILE"].contains($0.key)
        }
        if privateAccount {
            let home = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("CreativeRoom/Codex")
            try fm.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            environment["CODEX_HOME"] = home.path
        }
        try self.init(executable: URL(fileURLWithPath: path), provider: "Codex", arguments: ["app-server", "--listen", "stdio://", "-c", "model_provider=\"openai\"",
            "-c", "web_search=\"disabled\"", "-c", "mcp_servers={}", "-c", "project_doc_max_bytes=0",
            "-c", "sandbox_mode=\"read-only\"", "-c", "approval_policy=\"never\"",
            "-c", "features.shell_tool=false", "-c", "features.apps=false", "-c", "features.plugins=false",
            "-c", "features.multi_agent=false", "-c", "features.hooks=false", "-c", "features.browser_use=false",
            "-c", "features.computer_use=false", "-c", "features.image_generation=false"], environment: environment)
    }

    init(executable: URL, provider: String, arguments: [String], environment: [String: String], jsonRPC2: Bool = false) throws {
        let fm = FileManager.default
        providerName = provider
        self.jsonRPC2 = jsonRPC2
        directory = fm.temporaryDirectory.appendingPathComponent("CreativeRoom-" + provider + "-" + UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let output = Pipe()
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        lines = stream.makeAsyncIterator()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { try? fm.removeItem(at: directory); throw error }
        DispatchQueue.global(qos: .userInitiated).async {
            var pending = Data()
            do {
                let reader = output.fileHandleForReading
                // availableData yields immediately when the child flushes a short JSON-RPC line.
                while true {
                    let chunk = reader.availableData
                    if chunk.isEmpty { break }
                    pending.append(chunk)
                    while let end = pending.firstIndex(of: 10) {
                        continuation.yield(Data(pending[..<end]))
                        pending.removeSubrange(...end)
                    }
                    guard pending.count <= 8_000_000 else { throw AssistantError(provider + " returned an oversized response.") }
                }
                continuation.finish()
            } catch { continuation.finish(throwing: error) }
        }
    }

    func close() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }
    deinit { try? FileManager.default.removeItem(at: directory) }

    private func write(_ object: Object) throws {
        var envelope = object
        if jsonRPC2 { envelope["jsonrpc"] = "2.0" }
        var data = try JSONSerialization.data(withJSONObject: envelope)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }
    private func read() async throws -> Object {
        try Task.checkCancellation()
        guard let data = try await lines.next(),
              let object = try JSONSerialization.jsonObject(with: data) as? Object else {
            throw AssistantError(providerName + " disconnected. Check the connection and try again.")
        }
        return object
    }
    private func rejectServerRequest(_ object: Object) throws -> Bool {
        guard let id = object["id"], object["method"] != nil else { return false }
        try write(["id": id, "error": ["code": -32601, "message": "This editor only accepts design edits."]])
        return true
    }
    func call(_ method: String, _ params: Object, onEvent: ((Object) throws -> Void)? = nil) async throws -> Object {
        sequence += 1
        let id = sequence
        try write(["id": id, "method": method, "params": params])
        while true {
            let result = try await read()
            if try rejectServerRequest(result) { continue }
            if result["id"] as? Int == id {
                if let error = result["error"] as? Object { throw AssistantError(error["message"] as? String ?? providerName + " rejected the request.") }
                return result["result"] as? Object ?? [:]
            }
            if result["method"] != nil {
                if let onEvent { try onEvent(result) }
                else if !jsonRPC2 { earlyEvents.append(result) }
            }
        }
    }
    func nextEvent() async throws -> Object {
        if !earlyEvents.isEmpty { return earlyEvents.removeFirst() }
        while true {
            let event = try await read()
            if try !rejectServerRequest(event) { return event }
        }
    }
    func initialize() async throws {
        _ = try await call("initialize", ["clientInfo": ["name": "creativeroom", "title": "CreativeRoom", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"]])
        try write(["method": "initialized"])
    }
    func identity() async throws -> CodexIdentity? {
        let response = try await call("account/read", ["refreshToken": false])
        guard let account = response["account"] as? Object, account["type"] as? String == "chatgpt" else { return nil }
        return CodexIdentity(email: account["email"] as? String ?? "", plan: account["planType"] as? String ?? "")
    }
}

struct CodexDesignClient {
    var privateAccount: Bool
    var executable: URL? = nil
    private func connected<T>(seconds: UInt64 = 40, _ body: @escaping (DesignRPCConnection) async throws -> T) async throws -> T {
        let connection = try DesignRPCConnection(privateAccount: privateAccount, executable: executable)
        defer { connection.close() }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await connection.initialize(); return try await body(connection) }
            group.addTask {
                try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                throw AssistantError("Codex timed out. Please try again.")
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw CancellationError() }
            return value
        }
    }
    func status() async throws -> (CodexIdentity?, [ChatGPTModel]) {
        try await connected { rpc in
            guard let identity = try await rpc.identity() else { return (nil, []) }
            var params: [String: Any] = ["limit": 100]
            var entries = [[String: Any]]()
            repeat {
                let page = try await rpc.call("model/list", params)
                entries += page["data"] as? [[String: Any]] ?? []
                params["cursor"] = page["nextCursor"] as? String
            } while params["cursor"] != nil
            let visible = entries.filter { $0["hidden"] as? Bool != true }
            let ordered = visible.filter { $0["isDefault"] as? Bool == true } + visible.filter { $0["isDefault"] as? Bool != true }
            let models = ordered.compactMap { entry -> ChatGPTModel? in
                guard let id = entry["model"] as? String else { return nil }
                return ChatGPTModel(slug: id, display_name: entry["displayName"] as? String ?? id, visibility: nil, codexOptions: CodexModelOptions(entry: entry))
            }
            guard !models.isEmpty else { throw AssistantError("No models are available in Codex. Check your workspace access.") }
            return (identity, models)
        }
    }

    func planWindows(for identity: CodexIdentity) async throws -> [CodexUsageWindow] {
        try await connected(seconds: 15) { rpc in
            guard try await rpc.identity() == identity else { return [] }
            let result = try await rpc.call("account/rateLimits/read", [:])
            return CodexUsageWindow.parse(result)
        }
    }

    func login() async throws {
        // A browser login only targets CreativeRoom's dedicated Codex profile.
        guard privateAccount else { throw AssistantError("Choose a separate Codex account to sign in.") }
        try await connected(seconds: 300) { rpc in
            let result = try await rpc.call("account/login/start", ["type": "chatgpt"])
            guard let id = result["loginId"] as? String, let rawURL = result["authUrl"] as? String,
                  let url = URL(string: rawURL), url.scheme == "https",
                  await MainActor.run(body: { NSWorkspace.shared.open(url) }) else { throw AssistantError("Could not open Codex sign-in.") }
            while true {
                let event = try await rpc.nextEvent()
                guard event["method"] as? String == "account/login/completed", let details = event["params"] as? [String: Any],
                      details["loginId"] as? String == id else { continue }
                guard details["success"] as? Bool == true else { throw AssistantError(details["error"] as? String ?? "Codex sign-in was cancelled.") }
                return
            }
        }
    }
    func generate(identity: CodexIdentity, model: String, effort: String? = nil, serviceTier: String? = nil, context: String, history: [[String: String]], prompt: String, references: [DesignChatAttachment.Part] = [], instructions: String = AssistantEdits.instructions, onProgress: @escaping DesignWorkHandler = { _ in }) async throws -> AssistantEdits {
        try await connected(seconds: 300) { rpc in
            guard try await rpc.identity() == identity else { throw AssistantError("Your Codex account changed. Reconnect before sending.") }
            let thread = try await rpc.call("thread/start", ["model": model, "ephemeral": true, "cwd": rpc.directory.path,
                "sandbox": "read-only", "approvalPolicy": "never", "modelProvider": "openai",
                "baseInstructions": instructions + "\nRespond directly without using any tools. For design reviews and edits, send a short commentary-phase update before drafting the result. Describe what you are checking or changing in the user's language. Give another update only when there is meaningful progress. The JSON-only format applies to the final answer."])
            guard let threadID = (thread["thread"] as? [String: Any])?["id"] as? String else { throw AssistantError("Could not start a Codex thread.") }
            let historyData = try JSONSerialization.data(withJSONObject: history)
            let text = "Previous edits (JSON):\n" + String(decoding: historyData, as: UTF8.self) + "\nCurrent selection (JSON):\n" + context + "\nRequested change:\n" + prompt
            var input = [["type": "text", "text": text]]
            for part in references {
                switch part {
                case .text(let content):
                    input.append(["type": "text", "text": content])
                case .picture(let data, let mime):
                    let url = rpc.directory.appendingPathComponent(UUID().uuidString)
                        .appendingPathExtension(mime == "image/jpeg" ? "jpg" : "png")
                    try data.write(to: url)
                    input.append(["type": "localImage", "path": url.path])
                }
            }
            var turn: [String: Any] = ["threadId": threadID, "input": input, "summary": "auto", "serviceTier": serviceTier as Any? ?? NSNull()]
            turn["effort"] = effort
            let start = try await rpc.call("turn/start", turn)
            guard let turnID = (start["turn"] as? [String: Any])?["id"] as? String else { throw AssistantError("Codex did not start the edit.") }
            var result = CodexEditResult(turnID: turnID, threadID: threadID)
            while true {
                let event = try await rpc.nextEvent()
                let edits = try result.consume(event)
                for update in result.progress { await onProgress(update) }
                if let edits { return edits }
            }
        }
    }
}

struct CodexEditResult {
    let turnID, threadID: String
    private var finalText = ""
    private(set) var progress: [DesignWorkUpdate] = []
    private var commentaryID: String?
    init(turnID: String, threadID: String) { self.turnID = turnID; self.threadID = threadID }
    mutating func consume(_ event: [String: Any]) throws -> AssistantEdits? {
        progress.removeAll(keepingCapacity: true)
        guard let params = event["params"] as? [String: Any], params["threadId"] as? String == threadID else { return nil }
        switch event["method"] as? String {
        case "item/reasoning/summaryTextDelta":
            if params["turnId"] as? String == turnID, let id = params["itemId"] as? String,
               let index = params["summaryIndex"] as? Int, let delta = params["delta"] as? String {
                progress = [.init(id: "\(id)/summary/\(index)", text: delta, isDelta: true)]
            }
        case "item/started":
            if params["turnId"] as? String == turnID, let item = params["item"] as? [String: Any],
               item["type"] as? String == "agentMessage", item["phase"] as? String == "commentary" {
                commentaryID = item["id"] as? String
            }
        case "item/agentMessage/delta":
            if params["turnId"] as? String == turnID, let id = params["itemId"] as? String,
               id == commentaryID, let delta = params["delta"] as? String {
                progress = [.init(id: id, text: delta, isDelta: true)]
            }
        case "item/completed":
            guard params["turnId"] as? String == turnID, let item = params["item"] as? [String: Any] else { return nil }
            if item["type"] as? String == "reasoning", let id = item["id"] as? String {
                progress = (item["summary"] as? [String] ?? []).prefix(64).enumerated().map {
                    .init(id: "\(id)/summary/\($0.offset)", text: $0.element)
                }
            }
            guard item["type"] as? String == "agentMessage", let text = item["text"] as? String else { return nil }
            if item["phase"] as? String == "commentary" {
                if let id = item["id"] as? String { progress = [.init(id: id, text: text)] }
                commentaryID = nil
                return nil
            }
            guard text.utf8.count <= 1_000_000 else { throw AssistantError("The design response was too large.") }
            finalText = text
        case "turn/completed":
            guard let turn = params["turn"] as? [String: Any], turn["id"] as? String == turnID else { return nil }
            guard turn["status"] as? String == "completed" else {
                throw AssistantError((turn["error"] as? [String: Any])?["message"] as? String ?? "Codex did not finish the edit.")
            }
            return try AssistantEdits.decodeModelResponse(finalText)
        default: break
        }
        return nil
    }
}

struct CodexUsageWindow: Equatable {
    let title: String
    let remaining: Int
    let resetsAt: Date?

    static func parse(_ response: [String: Any]) -> [Self] {
        typealias Object = [String: Any]
        let buckets = response["rateLimitsByLimitId"] as? [String: Object]
        guard let snapshot = buckets?["codex"] ?? response["rateLimits"] as? Object else { return [] }
        return ["primary","secondary"].compactMap { key in
            guard let window = snapshot[key] as? Object, let used = window["usedPercent"] as? Int,
                  (0...100).contains(used) else { return nil }
            let title: String
            switch window["windowDurationMins"] as? Int {
            case 10080: title = "Weekly"
            case 1440: title = "Daily"
            case let m? where m > 0 && m.isMultiple(of: 60): title = "\(m / 60)-hour"
            case let m? where m > 0: title = "\(m)-minute"
            default: title = key == "primary" ? "Primary window" : "Secondary window"
            }
            return Self(title: title, remaining: 100-used,
                        resetsAt: (window["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) })
        }
    }

    var detail: String {
        let reset = resetsAt.map { " · resets " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
        return "\(title): \(remaining)% remaining" + reset
    }
}
