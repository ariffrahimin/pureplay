import Foundation

public struct SoundCloudConfig: Sendable, Equatable {
    public var clientID: String
    public var clientSecret: String

    public init(clientID: String, clientSecret: String) {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isComplete: Bool { !clientID.isEmpty && !clientSecret.isEmpty }
}

public enum SoundCloudError: LocalizedError, Equatable {
    case notConfigured
    case invalidCredentials
    case badLink
    case notTrackOrSet
    case downloadsDisabled
    case downloadLimitReached
    case rateLimited
    case notFound
    case http(Int)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Add your SoundCloud client ID and secret in Settings first."
        case .invalidCredentials: return "SoundCloud didn't accept the client ID and secret in Settings."
        case .badLink: return "That isn't a SoundCloud track or set link."
        case .notTrackOrSet: return "That link is a SoundCloud page, but not a track or a set."
        case .downloadsDisabled: return "The uploader hasn't made this track downloadable, so there's no original file to save."
        case .downloadLimitReached: return "This track has reached the uploader's download limit, so SoundCloud won't hand out the original right now."
        case .rateLimited: return "SoundCloud is limiting requests right now. Try again in a few minutes."
        case .notFound: return "SoundCloud couldn't find that. It may be private or deleted."
        case .http(let status): return "SoundCloud answered with an error (HTTP \(status))."
        case .badResponse(let detail): return "Unexpected response from SoundCloud: \(detail)"
        }
    }
}

/// App-only access (OAuth 2.1 client credentials): enough to look up public tracks and fetch
/// originals the uploader made downloadable. No SoundCloud user signs in.
public actor SoundCloudAuth {
    static let tokenURL = URL(string: "https://secure.soundcloud.com/oauth/token")!
    private static let keychainService = (Bundle.main.bundleIdentifier ?? "app.pureplay.player") + ".soundcloud"
    private static let keychainAccount = "client_secret"

    private var config: SoundCloudConfig?
    private var accessToken: String?
    private var expiry = Date.distantPast
    private var tokenTask: Task<TokenResponse, Error>?

    public init() {}

    public func configure(_ config: SoundCloudConfig) {
        if config != self.config { accessToken = nil }
        self.config = config
    }

    public static func loadSecret() -> String? {
        Keychain.read(service: keychainService, account: keychainAccount)
    }

    public static func saveSecret(_ secret: String) {
        if secret.isEmpty {
            Keychain.delete(service: keychainService, account: keychainAccount)
        } else {
            Keychain.write(secret, service: keychainService, account: keychainAccount, label: "PurePlay – SoundCloud")
        }
    }

    /// A current app token, fetched again when it's about to expire (or when forced after a 401).
    public func accessToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let accessToken, Date() < expiry { return accessToken }
        if let tokenTask { return try await tokenTask.value.access_token }
        guard let config, config.isComplete else { throw SoundCloudError.notConfigured }

        let task = Task { try await Self.requestToken(config) }
        tokenTask = task
        defer { tokenTask = nil }
        let token = try await task.value
        accessToken = token.access_token
        expiry = Date().addingTimeInterval(TimeInterval(token.expires_in) - 60)
        return token.access_token
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let expires_in: Int
    }

    private static func requestToken(_ config: SoundCloudConfig) async throws -> TokenResponse {
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        let basic = Data("\(config.clientID):\(config.clientSecret)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Accept")
        request.httpBody = GoogleAuth.formEncode(["grant_type": "client_credentials"])

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200:
            guard let token = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
                throw SoundCloudError.badResponse("no access token")
            }
            return token
        case 400, 401: throw SoundCloudError.invalidCredentials
        case 429: throw SoundCloudError.rateLimited
        default: throw SoundCloudError.http(status)
        }
    }
}
