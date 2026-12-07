import AppKit
import CryptoKit
import Network
import Security

struct AssistantError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init?(urlBase64: String) {
        let value = urlBase64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: value + String(repeating: "=", count: (4 - value.count % 4) % 4))
    }
}

// Each attempt owns its listener, PKCE verifier, state and nonce. Only the system browser sees the login.
@MainActor final class LoginCallback {
    private let listener: NWListener
    private var completion: CheckedContinuation<[String: String], Error>?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private(set) var redirect = ""
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func wait(state: String, open: @escaping (String) -> Bool) async throws -> [String: String] {
        defer { listener.cancel(); connections.values.forEach { $0.cancel() } }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                listener.stateUpdateHandler = { [weak self] status in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        switch status {
                        case .ready:
                            guard let port = self.listener.port else { self.finish(.failure(AssistantError("Could not start sign-in."))); return }
                            self.redirect = "http://127.0.0.1:\(port.rawValue)/auth/callback"
                            if !open(self.redirect) { self.finish(.failure(AssistantError("Could not open the browser."))) }
                        case .failed(let error): self.finish(.failure(error))
                        default: break
                        }
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    MainActor.assumeIsolated {
                        guard let self, self.connections.count < 12 else { connection.cancel(); return }
                        self.connections[ObjectIdentifier(connection)] = connection
                        connection.start(queue: .main)
                        self.receive(connection, data: Data(), state: state)
                    }
                }
                listener.start(queue: .main)
                DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
                    self?.finish(.failure(AssistantError("Sign-in timed out. Try again.")))
                }
            }
        } onCancel: { Task { @MainActor in self.finish(.failure(CancellationError())) } }
    }

    private func receive(_ connection: NWConnection, data: Data, state: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] chunk, _, ended, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                let bytes = data + (chunk ?? Data())
                @MainActor func close() { connection.cancel(); self.connections.removeValue(forKey: ObjectIdentifier(connection)) }
                guard bytes.count < 16384, error == nil else { close(); return }
                guard let end = bytes.range(of: Data("\r\n".utf8)) else {
                    if ended { close() } else { self.receive(connection, data: bytes, state: state) }
                    return
                }
                let line = String(decoding: bytes[..<end.lowerBound], as: UTF8.self).split(separator: " ")
                guard line.count == 3, line[0] == "GET", let url = URLComponents(string: String(line[1])),
                      url.host == nil, url.path == "/auth/callback" else { close(); return }
                var values = [String: String]()
                for item in url.queryItems ?? [] {
                    guard values[item.name] == nil else { close(); return }
                    values[item.name] = item.value
                }
                guard values["state"] == state else { close(); return }
                let body = "You can return to CreativeRoom and close this tab."
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in
                    MainActor.assumeIsolated {
                        close()
                        self.finish(.success(values))
                    }
                })
            }
        }
    }
    private func finish(_ result: Result<[String: String], Error>) {
        let pending = completion
        completion = nil
        pending?.resume(with: result)
    }
}

struct ChatGPTRegistration: Codable, Identifiable {
    var id: String
    var subject: String
    var email: String?
    var access: String?
    var refresh: String?
    var expiry: Date
    var label: String { email ?? "ChatGPT account" }
}

@MainActor final class ChatGPTAccount: ObservableObject {
    static let shared = ChatGPTAccount()
    @Published private(set) var registration: ChatGPTRegistration?
    @Published private(set) var accounts: [ChatGPTRegistration] = []
    @Published private(set) var loginRevision = 0
    @Published private(set) var authenticating = false
    @Published var accountError: String?
    private var renewal: Task<String, Error>?
    private var loginTask: Task<Void, Never>?
    private let resource = "https://api.openai.com/v1"
    private let auth = "https://auth.openai.com/api/accounts/"
    private let key: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "studio.creativeroom.chatgpt", kSecAttrAccount as String: "accounts-v1"]

    private init() {
        var query = key
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
           let saved = try? JSONDecoder().decode([ChatGPTRegistration].self, from: data) {
            accounts = saved
            if let active = saved.first, active.access != nil { registration = active }
        }
    }

    private func save(_ item: ChatGPTRegistration) throws {
        let updated = [item] + accounts.filter { $0.id != item.id }
        let data = try JSONEncoder().encode(updated)
        let attributes = [kSecValueData as String: data] as [String: Any]
        var status = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = key.merging(attributes) { _, value in value }
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AssistantError("Could not save the ChatGPT session in Keychain (\(status)).") }
        accounts = updated
        registration = item.access == nil ? nil : item
    }

    func signIn(_ previous: ChatGPTRegistration? = nil) {
        guard !authenticating else { return }
        authenticating = true
        accountError = nil
        loginTask = Task {
            defer { authenticating = false; loginTask = nil }
            do { try await authorize(previous) }
            catch is CancellationError {}
            catch { accountError = error.localizedDescription }
        }
    }
    func cancelLogin() { loginTask?.cancel() }

    private func authorize(_ previous: ChatGPTRegistration?) async throws {
        let hostKey = "ChatGPTInstallationHost"
        let host = UserDefaults.standard.string(forKey: hostKey) ?? "urn:uuid:" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(host, forKey: hostKey)
        func random() throws -> String {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw AssistantError("Could not start secure sign-in.") }
            return Data(bytes).base64URL
        }
        let verifier = try random(), state = try random(), nonce = try random()
        let callback = try LoginCallback()
        var parameters = ["client_id": previous?.id ?? "dynamic_agent_client", "ext_agent_host_id": host,
            "response_type": "code", "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
            "resource": resource, "state": state, "nonce": nonce, "code_challenge_method": "S256",
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL]
        if previous == nil { parameters["agent_name_hint"] = "CreativeRoom" }
        else { parameters["login_hint"] = previous?.email }
        let result = try await callback.wait(state: state) { redirect in
            parameters["redirect_uri"] = redirect
            var url = URLComponents(string: self.auth + "authorize")!
            url.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
            return url.url.map(NSWorkspace.shared.open) == true
        }
        guard result["error"] == nil, let code = result["code"],
              let client = result["client_id"] ?? previous?.id, !client.isEmpty,
              client != "dynamic_agent_client", previous == nil || previous?.id == client else {
            throw AssistantError("Sign-in was not completed. Check that you allowed CreativeRoom to use your ChatGPT plan.")
        }
        let tokens = try await token(["grant_type": "authorization_code", "client_id": client, "code": code,
            "code_verifier": verifier, "redirect_uri": callback.redirect, "resource": resource])
        guard tokens.scope?.split(separator: " ").contains("chatgpt.tokens.use.direct") == true,
              let jwt = tokens.id_token, let refresh = tokens.refresh_token else { throw AssistantError("ChatGPT plan access was not granted.") }
        let identity = try await Self.identity(jwt, client: client, nonce: nonce)
        guard previous == nil || previous?.subject == identity.sub else { throw AssistantError("The selected account does not match this registration.") }
        try Task.checkCancellation()
        try save(ChatGPTRegistration(id: client, subject: identity.sub, email: identity.email, access: tokens.access_token,
                                     refresh: refresh, expiry: Date().addingTimeInterval(tokens.expires_in)))
        loginRevision += 1
        NSApp.activate(ignoringOtherApps: true)
    }

    private struct Claims: Decodable {
        var iss, sub, nonce: String
        struct Audience: Decodable {
            let values: [String]
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let single = try? container.decode(String.self) { values = [single] }
                else { values = try container.decode([String].self) }
            }
        }
        var aud: Audience
        var azp: String?
        var exp: Double
        var email: String?
    }
    private static func identity(_ token: String, client: String, nonce: String) async throws -> Claims {
        let invalid = AssistantError("Could not verify the identity returned by ChatGPT.")
        let parts = token.split(separator: ".").map(String.init)
        guard parts.count == 3, let head = Data(urlBase64: parts[0]), let payload = Data(urlBase64: parts[1]),
              let signature = Data(urlBase64: parts[2]), let header = try JSONSerialization.jsonObject(with: head) as? [String: Any],
              header["alg"] as? String == "RS256", let kid = header["kid"] as? String else { throw invalid }
        let (keys, response) = try await URLSession.shared.data(from: URL(string: "https://auth.openai.com/.well-known/jwks.json")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let jwks = try JSONSerialization.jsonObject(with: keys) as? [String: [[String: Any]]],
              let key = jwks["keys"]?.first(where: { $0["kid"] as? String == kid && $0["kty"] as? String == "RSA" }),
              let encoded = (key["x5c"] as? [String])?.first, let der = Data(base64Encoded: encoded),
              let cert = SecCertificateCreateWithData(nil, der as CFData), let publicKey = SecCertificateCopyKey(cert),
              SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0] + "." + parts[1]).utf8) as CFData, signature as CFData, nil)
        else { throw invalid }
        let claims = try JSONDecoder().decode(Claims.self, from: payload)
        guard claims.iss == "https://auth.openai.com", claims.aud.values.contains(client),
              (claims.azp == nil && claims.aud.values.count == 1 || claims.azp == client), claims.exp > Date().timeIntervalSince1970,
              claims.nonce == nonce, !claims.sub.isEmpty else { throw invalid }
        return claims
    }

    private struct Tokens: Decodable {
        var access_token: String
        var refresh_token, id_token, scope: String?
        var expires_in: Double
    }
    private func form(_ path: String, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: auth + path)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        request.httpBody = Data(fields.map { key, value in key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") }.joined(separator: "&").utf8)
        return request
    }
    private func token(_ fields: [String: String]) async throws -> Tokens {
        let (data, response) = try await URLSession.shared.data(for: form("oauth/token", fields))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AssistantError("ChatGPT could not renew or authorize this session. Sign in again.") }
        return try JSONDecoder().decode(Tokens.self, from: data)
    }
    func accessToken() async throws -> String {
        guard var saved = registration, let access = saved.access, let refresh = saved.refresh else { throw AssistantError("Sign in to use your ChatGPT plan.") }
        if saved.expiry.timeIntervalSinceNow > 60 { return access }
        if let renewal { return try await renewal.value }
        let job = Task<String, Error> {
            let next = try await token(["grant_type": "refresh_token", "client_id": saved.id, "refresh_token": refresh, "resource": resource])
            try Task.checkCancellation()
            guard registration?.id == saved.id, next.scope == nil || next.scope!.split(separator: " ").contains("chatgpt.tokens.use.direct") else {
                throw AssistantError("Please sign in again to use this plan.")
            }
            saved.access = next.access_token
            saved.refresh = next.refresh_token ?? refresh
            saved.expiry = Date().addingTimeInterval(next.expires_in)
            try save(saved)
            return next.access_token
        }
        renewal = job
        defer { renewal = nil }
        return try await job.value
    }
    func signOut() async {
        guard !authenticating, var saved = registration else { return }
        authenticating = true
        defer { authenticating = false }
        renewal?.cancel()
        if let refresh = saved.refresh {
            let request = form("oauth/revoke", ["client_id": saved.id, "token": refresh, "token_type_hint": "refresh_token"])
            let result = try? await URLSession.shared.data(for: request)
            if (result?.1 as? HTTPURLResponse)?.statusCode != 200 {
                accountError = "Remote sign-out was not confirmed. You can disconnect CreativeRoom in ChatGPT settings."
            }
        }
        saved.access = nil
        saved.refresh = nil
        do { try save(saved) } catch { accountError = error.localizedDescription }
    }
}
