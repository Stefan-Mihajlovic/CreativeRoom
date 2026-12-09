import CryptoKit
import Foundation

/// The official agent owns Google sign-in. CreativeRoom only exchanges ACP messages over stdio.
struct AntigravityDesignClient {
    typealias Object = [String: Any]
    struct Catalog {
        let models: [ChatGPTModel]
        let plan: String?
        let upgradeURL: URL?
    }
    var binaryOverride: URL?
    private var helper: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CreativeRoom/Helpers/antigravity/agy")
    }
    var executable: URL? {
        let fm = FileManager.default
        return [binaryOverride?.path, helper.path, fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy").path,
                "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
            .compactMap { $0 }.first(where: fm.isExecutableFile(atPath:)).map(URL.init(fileURLWithPath:))
    }

    func install() async throws {
        #if arch(arm64)
        let platform = "darwin_arm64"
        #else
        let platform = "darwin_amd64"
        #endif
        let manifestURL = URL(string: "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/" + platform + ".json")!
        struct Release: Decodable { let url: URL; let sha512: String }
        let (data, response) = try await URLSession.shared.data(from: manifestURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AssistantError("Google’s release information is unavailable.") }
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard release.url.scheme == "https", release.url.host == "storage.googleapis.com",
              release.url.path.hasPrefix("/antigravity-public/antigravity-cli/") else { throw AssistantError("Unexpected Antigravity download location.") }
        let (archive, download) = try await URLSession.shared.download(from: release.url)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: archive) }
        guard (download as? HTTPURLResponse)?.statusCode == 200,
              try SHA512.hash(data: Data(contentsOf: archive, options: .mappedIfSafe)).map({ String(format: "%02x", $0) }).joined() == release.sha512 else {
            throw AssistantError("The download did not match Google’s release.")
        }
        let folder = helper.deletingLastPathComponent()
        let staging = folder.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", staging.path, "antigravity"]
        try tar.run()
        tar.waitUntilExit()
        let file = staging.appendingPathComponent("antigravity")
        guard tar.terminationStatus == 0, try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw AssistantError("Could not unpack Antigravity CLI.")
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        try Task.checkCancellation()
        if !fm.fileExists(atPath: helper.path) { try fm.moveItem(at: file, to: helper) }
    }

    private func session<T>(login: Bool = false, seconds: UInt64, _ body: @escaping (DesignRPCConnection, Object) async throws -> T) async throws -> T {
        guard let executable else { throw AssistantError("Install Antigravity CLI to connect your Google account.") }
        let environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "PATH", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "SSL_CERT_FILE"].contains($0.key)
        }
        let rpc = try DesignRPCConnection(executable: executable, provider: "Antigravity", arguments: ["acp", "--sandbox", "--include-default-customizations=false"], environment: environment, jsonRPC2: true)
        defer { rpc.close() }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                _ = try await rpc.call("initialize", ["protocolVersion": 1, "clientCapabilities": Object()])
                if login { _ = try await rpc.call("authenticate", ["methodId": "oauth-personal"]) }
                let session = try await rpc.call("session/new", ["cwd": rpc.directory.path, "mcpServers": []])
                return try await body(rpc, session)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                throw AssistantError("Antigravity timed out. Check your connection and retry.")
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    func status(signIn: Bool = false) async throws -> Catalog {
        try await session(login: signIn, seconds: signIn ? 300 : 35) { _, session in
            let options = session["models"] as? Object
            var models = (options?["availableModels"] as? [Object] ?? []).compactMap { item -> ChatGPTModel? in
                guard let id = item["modelId"] as? String else { return nil }
                return ChatGPTModel(slug: id, display_name: item["name"] as? String ?? id, visibility: nil)
            }
            guard !models.isEmpty else { throw AssistantError("Google returned no models for this account.") }
            if let index = models.firstIndex(where: { $0.slug == options?["currentModelId"] as? String }) {
                let current = models.remove(at: index)
                models.insert(current, at: 0)
            }
            let meta = session["_meta"] as? Object
            let tier = (meta?["antigravity"] as? Object)?["tier"] as? Object
            let upgrade = (tier?["upgradeUri"] as? String).flatMap(URL.init(string:))
            return Catalog(models: models, plan: tier?["name"] as? String,
                           upgradeURL: upgrade?.scheme == "https" && upgrade?.host == "antigravity.google" ? upgrade : nil)
        }
    }

    func generate(model: String, context: String, history: [[String: String]], prompt: String, references: [DesignChatAttachment.Part], instructions: String = AssistantEdits.instructions) async throws -> (AssistantEdits, Int?) {
        try await session(seconds: 300) { rpc, session in
            guard let id = session["sessionId"] as? String else { throw AssistantError("Google could not open a design session.") }
            _ = try await rpc.call("session/set_model", ["sessionId": id, "modelId": model])
            let data = try JSONSerialization.data(withJSONObject: ["selection": context, "conversation": history, "request": prompt])
            var content = [["type": "text", "text": instructions + "\nRespond directly without using tools.\n" + String(decoding: data, as: UTF8.self)]]
            for reference in references {
                switch reference {
                case .text(let text): content.append(["type": "text", "text": text])
                case .picture(let bytes, let mime): content.append(["type": "image", "mimeType": mime, "data": bytes.base64EncodedString()])
                }
            }
            var text = ""
            let result = try await rpc.call("session/prompt", ["sessionId": id, "prompt": content]) { event in
                guard event["method"] as? String == "session/update", let params = event["params"] as? Object,
                      params["sessionId"] as? String == id, let update = params["update"] as? Object,
                      update["sessionUpdate"] as? String == "agent_message_chunk", let chunk = update["content"] as? Object,
                      chunk["type"] as? String == "text", let delta = chunk["text"] as? String else { return }
                guard text.utf8.count + delta.utf8.count <= 1_000_000 else { throw AssistantError("The design response was too large.") }
                text += delta
            }
            guard result["stopReason"] as? String == "end_turn" else { throw AssistantError("Antigravity did not finish the response.") }
            return (try AssistantEdits.decodeModelResponse(text), (result["usage"] as? Object)?["totalTokens"] as? Int)
        }
    }
}
