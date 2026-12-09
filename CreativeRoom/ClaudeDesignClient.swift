import Foundation
import CryptoKit
import Security

/// Runs Anthropic's unmodified CLI locally. The model only receives the supplied selection.
struct ClaudeDesignClient {
    private let fm = FileManager.default
    var helper: URL {
        fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CreativeRoom/Helpers/claude")
    }
    var executable: URL? {
        [helper.path, fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude").path,
         "/opt/homebrew/bin/claude", "/usr/local/bin/claude"].first(where: fm.isExecutableFile(atPath:)).map(URL.init(fileURLWithPath:))
    }
    static let keyItem: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "studio.creativeroom.design-chat", kSecAttrAccount as String: "anthropic"]
    func key() -> String? {
        var query = Self.keyItem; query[kSecReturnData as String] = true
        var value: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess, let data = value as? Data {
            return String(data: data, encoding: .utf8)
        }
        return ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
    }
    func save(key: String) throws {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw AssistantError("Enter an Anthropic API key.") }
        let attrs = [kSecValueData as String: Data(value.utf8)]
        var result = SecItemUpdate(Self.keyItem as CFDictionary, attrs as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(Self.keyItem.merging(attrs) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw AssistantError("The key couldn’t be saved in macOS Keychain.") }
    }
    func forgetKey() throws {
        let status = SecItemDelete(Self.keyItem as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AssistantError("The key couldn’t be removed from Keychain.") }
    }
    func install() async throws {
        let base = URL(string: "https://downloads.claude.ai/claude-code-releases")!
        func checked(_ response: URLResponse) throws {
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw AssistantError("Claude Code couldn’t be downloaded. Check your connection and retry.")
            }
        }
        let (release, response) = try await URLSession.shared.data(from: base.appendingPathComponent("stable"))
        try checked(response)
        let version = String(decoding: release, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else { throw AssistantError("Invalid Claude Code release.") }
        #if arch(arm64)
        let platform = "darwin-arm64"
        #else
        let platform = "darwin-x64"
        #endif
        let root = base.appendingPathComponent(version)
        let (manifest, mr) = try await URLSession.shared.data(from: root.appendingPathComponent("manifest.json"))
        try checked(mr)
        struct Manifest: Decodable { struct Entry: Decodable { let checksum: String; let size: Int }; let platforms: [String: Entry] }
        guard let entry = try JSONDecoder().decode(Manifest.self, from: manifest).platforms[platform] else { throw AssistantError("No Claude Code release for this Mac.") }
        let (file, br) = try await URLSession.shared.download(from: root.appendingPathComponent(platform + "/claude"))
        defer { try? fm.removeItem(at: file) }
        try checked(br)
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count == entry.size, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == entry.checksum else { throw AssistantError("The download did not match Anthropic’s release. Try again.") }
        try Task.checkCancellation()
        let folder = helper.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: file, to: staging)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
        if fm.fileExists(atPath: helper.path) { _ = try fm.replaceItemAt(helper, withItemAt: staging) }
        else { try fm.moveItem(at: staging, to: helper) }
    }

    func generate(model: String, context: String, history: [[String: String]], prompt: String, references: [DesignChatAttachment.Part] = [], instructions: String = AssistantEdits.instructions) async throws -> AssistantEdits {
        guard let executable, let key = key() else { throw AssistantError("Connect Claude Code first.") }
        return try await run(executable: executable, key: key, model: model, context: context, history: history, prompt: prompt, references: references, instructions: instructions)
    }

    func run(executable: URL, key: String, model: String, context: String, history: [[String: String]], prompt: String, references: [DesignChatAttachment.Part] = [], instructions: String = AssistantEdits.instructions) async throws -> AssistantEdits {
        let input = try JSONSerialization.data(withJSONObject: ["selection":context, "conversation":history, "request":prompt])
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let inputURL = folder.appendingPathComponent("input"), outputURL = folder.appendingPathComponent("result")
        if references.isEmpty {
            try input.write(to: inputURL)
        } else {
            var content: [[String: Any]] = [["type": "text", "text": String(decoding: input, as: UTF8.self)]]
            for part in references {
                switch part {
                case .text(let value): content.append(["type": "text", "text": value])
                case .picture(let data, let mime):
                    content.append(["type": "image", "source": ["type": "base64", "media_type": mime, "data": data.base64EncodedString()]])
                }
            }
            let envelope: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
            var line = try JSONSerialization.data(withJSONObject: envelope)
            line.append(10)
            try line.write(to: inputURL)
        }
        try Data().write(to: outputURL)
        let stdin = try FileHandle(forReadingFrom: inputURL), stdout = try FileHandle(forWritingTo: outputURL)
        defer { try? stdin.close(); try? stdout.close() }
        let process = Process()
        process.currentDirectoryURL = folder; process.executableURL = executable
        process.environment = ["HOME":fm.homeDirectoryForCurrentUser.path,"PATH":"/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin","ANTHROPIC_API_KEY":key]
        process.arguments = ["--bare","-p","--no-session-persistence","--tools","","--strict-mcp-config","--model",model,"--system-prompt",instructions]
        process.arguments! += references.isEmpty ? ["--output-format", "json"] :
            ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = FileHandle.nullDevice
        try Task.checkCancellation(); try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now + .seconds(240)
        while process.isRunning {
            guard ContinuousClock.now < deadline else { throw AssistantError("Claude Code timed out. Try a smaller change.") }
            try await Task.sleep(for: .milliseconds(80))
        }
        let bytes = try Data(contentsOf: outputURL, options: .mappedIfSafe)
        if !references.isEmpty, let last = bytes.split(separator: 10).last(where: { line in
            (try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])?["type"] as? String == "result"
        }) {
            return try Self.decode(Data(last), status: process.terminationStatus)
        }
        return try Self.decode(bytes, status: process.terminationStatus)
    }

    static func decode(_ data: Data, status: Int32) throws -> AssistantEdits {
        struct Result: Decodable { let result: String?; let is_error: Bool? }
        guard data.count < 2_000_000, let result = try? JSONDecoder().decode(Result.self, from: data) else {
            throw AssistantError("Claude Code didn’t return a result. Check your connection and CLI version.")
        }
        guard status == 0, result.is_error != true, let text = result.result else {
            throw AssistantError(String((result.result ?? "Claude Code could not finish the request.").prefix(450)))
        }
        return try AssistantEdits.decodeModelResponse(text)
    }
}
