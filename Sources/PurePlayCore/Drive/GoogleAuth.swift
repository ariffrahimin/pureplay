import CryptoKit
import Foundation
import Network
import Security

public struct GoogleOAuthConfig: Sendable, Equatable {
    public var clientID: String
    public var clientSecret: String

    public init(clientID: String, clientSecret: String) {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isComplete: Bool { !clientID.isEmpty && !clientSecret.isEmpty }
}

public enum GoogleAuthError: LocalizedError, Equatable {
    case notConfigured
    case notSignedIn
    case cancelled
    case timedOut
    case denied(String)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Add your Google OAuth client ID and secret in Settings first."
        case .notSignedIn: return "You're signed out of Google Drive. Sign in again to continue."
        case .cancelled: return "Sign-in was cancelled."
        case .timedOut: return "Sign-in timed out waiting for the browser."
        case .denied(let reason): return "Google didn't grant access (\(reason))."
        case .badResponse(let detail): return "Unexpected response from Google: \(detail)"
        }
    }
}

/// OAuth 2.0 for installed apps: the browser signs in and redirects to a one-shot
/// server on 127.0.0.1, with PKCE. The refresh token is kept in the login keychain.
public actor GoogleAuth {
    public static let scope = "https://www.googleapis.com/auth/drive.readonly"
    /// "app.pureplay.player.google" for the app; a copy with another bundle id keeps its own.
    private static let keychainService = (Bundle.main.bundleIdentifier ?? "app.pureplay.player") + ".google"
    private static let keychainAccount = "refresh_token"

    private var config: GoogleOAuthConfig?
    private var refreshToken: String?
    private var accessToken: String?
    private var expiry = Date.distantPast
    private var refreshTask: Task<String, Error>?

    public init() {
        refreshToken = Keychain.read(service: Self.keychainService, account: Self.keychainAccount)
    }

    public func configure(_ config: GoogleOAuthConfig) {
        if config != self.config { accessToken = nil }
        self.config = config
    }

    public var isSignedIn: Bool { refreshToken != nil }

    /// Opens Google's consent page via `openURL` and waits for the redirect.
    public func signIn(openURL: @escaping @Sendable (URL) -> Void) async throws {
        guard let config, config.isComplete else { throw GoogleAuthError.notConfigured }

        let server = try LoopbackRedirectServer()
        let port = try await server.start()
        defer { server.stop() }

        let redirectURI = "http://127.0.0.1:\(port)"
        let verifier = Self.randomString(length: 64)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.randomString(length: 32)

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        let authURL = components.url!

        let params = try await server.waitForRedirect(timeout: 300) { openURL(authURL) }
        if let error = params["error"] { throw GoogleAuthError.denied(error) }
        guard params["state"] == state else { throw GoogleAuthError.badResponse("state mismatch") }
        guard let code = params["code"] else { throw GoogleAuthError.badResponse("no authorization code") }

        let token = try await tokenRequest([
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI,
        ], config: config)
        guard let newRefreshToken = token.refresh_token else {
            throw GoogleAuthError.badResponse("no refresh token was returned")
        }
        refreshToken = newRefreshToken
        Keychain.write(newRefreshToken, service: Self.keychainService, account: Self.keychainAccount)
        store(token)
    }

    public func signOut() async {
        let token = refreshToken
        refreshToken = nil
        accessToken = nil
        Keychain.delete(service: Self.keychainService, account: Self.keychainAccount)
        guard let token else { return }
        // Best effort: also revoke the grant on Google's side.
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncode(["token": token])
        _ = try? await URLSession.shared.data(for: request)
    }

    /// A current access token, refreshed when it's about to expire (or when forced after a 401).
    public func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let accessToken, Date() < expiry { return accessToken }
        if let refreshTask { return try await refreshTask.value }
        guard let refreshToken else { throw GoogleAuthError.notSignedIn }
        guard let config, config.isComplete else { throw GoogleAuthError.notConfigured }

        let task = Task { () throws -> String in
            do {
                let token = try await self.tokenRequest(
                    ["refresh_token": refreshToken, "grant_type": "refresh_token"], config: config
                )
                await self.store(token)
                return token.access_token
            } catch GoogleAuthError.denied {
                // The grant was revoked or expired; the user has to sign in again.
                await self.forgetRefreshToken()
                throw GoogleAuthError.notSignedIn
            }
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    // MARK: - Token endpoint

    private struct TokenResponse: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
    }

    private struct ErrorResponse: Decodable {
        let error: String
        let error_description: String?
    }

    private func tokenRequest(_ params: [String: String], config: GoogleOAuthConfig) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = params
        body["client_id"] = config.clientID
        body["client_secret"] = config.clientSecret
        request.httpBody = Self.formEncode(body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200, let token = try? JSONDecoder().decode(TokenResponse.self, from: data) {
            return token
        }
        if let error = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
            let detail = error.error_description.map { "\(error.error): \($0)" } ?? error.error
            if error.error == "invalid_grant" { throw GoogleAuthError.denied(detail) }
            throw GoogleAuthError.badResponse(detail)
        }
        throw GoogleAuthError.badResponse("HTTP \(status)")
    }

    private func store(_ token: TokenResponse) {
        accessToken = token.access_token
        expiry = Date().addingTimeInterval(TimeInterval(token.expires_in) - 60)
    }

    private func forgetRefreshToken() {
        refreshToken = nil
        accessToken = nil
        Keychain.delete(service: Self.keychainService, account: Self.keychainAccount)
    }

    // MARK: - Helpers

    private static func randomString(length: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in chars.randomElement(using: &generator)! })
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func formEncode(_ params: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let pairs = params.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }
}

// MARK: - Loopback redirect server

/// Listens on 127.0.0.1 for the single browser redirect that carries the authorization code.
final class LoopbackRedirectServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.pureplay.oauth-redirect")
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    /// Starts listening and returns the port the system picked.
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            let once = OnceFlag()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if once.claim() { cont.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.claim() { cont.resume(throwing: error) }
                case .cancelled:
                    if once.claim() { cont.resume(throwing: GoogleAuthError.cancelled) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }

    /// Calls `onReady` (to open the browser), then waits for the redirect's query parameters.
    func waitForRedirect(timeout: TimeInterval, onReady: @escaping () -> Void) async throws -> [String: String] {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled { self?.finish(.failure(GoogleAuthError.timedOut)) }
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String: String], Error>) in
                lock.lock()
                if let result {
                    lock.unlock()
                    cont.resume(with: result)
                    return
                }
                continuation = cont
                lock.unlock()
                onReady()
            }
        } onCancel: {
            self.finish(.failure(GoogleAuthError.cancelled))
        }
    }

    private func finish(_ outcome: Result<[String: String], Error>) {
        lock.lock()
        if let cont = continuation {
            continuation = nil
            result = outcome
            lock.unlock()
            cont.resume(with: outcome)
        } else {
            if result == nil { result = outcome }
            lock.unlock()
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { connection.cancel(); return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let requestLine = request.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let parts = requestLine.split(separator: " ")
            guard parts.count >= 2,
                  let components = URLComponents(string: "http://127.0.0.1" + parts[1]),
                  let items = components.queryItems,
                  items.contains(where: { $0.name == "code" || $0.name == "error" })
            else {
                // Favicon and other stray requests.
                self.respond(connection, status: "404 Not Found", body: "Not found")
                return
            }
            var params: [String: String] = [:]
            for item in items { params[item.name] = item.value ?? "" }
            let succeeded = params["code"] != nil
            self.respond(connection, status: "200 OK", body: Self.page(
                title: succeeded ? "PurePlay is connected" : "Sign-in didn't complete",
                message: succeeded
                    ? "You can close this tab and go back to PurePlay."
                    : "Google reported: \(params["error"] ?? "unknown error"). Go back to PurePlay to try again."
            ))
            self.finish(.success(params))
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bodyData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func page(title: String, message: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title>
        <style>body{font:16px -apple-system,sans-serif;display:grid;place-items:center;height:90vh;
        color:#222;background:#f5f5f7}div{text-align:center}h1{font-size:22px}</style></head>
        <body><div><h1>\(title)</h1><p>\(message)</p></div></body></html>
        """
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

// MARK: - Keychain

enum Keychain {
    private static func query(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func read(service: String, account: String) -> String? {
        var query = query(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func write(_ value: String, service: String, account: String, label: String = "PurePlay – Google Drive") -> Bool {
        delete(service: service, account: account)
        var attributes = query(service: service, account: account)
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        attributes[kSecAttrLabel as String] = label
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func delete(service: String, account: String) {
        SecItemDelete(query(service: service, account: account) as CFDictionary)
    }
}
