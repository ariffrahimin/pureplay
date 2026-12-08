import Foundation

public struct SoundCloudTrack: Decodable, Sendable, Identifiable, Hashable {
    public struct User: Decodable, Sendable, Hashable {
        public let username: String?
    }

    public let id: Int
    public let title: String?
    public let user: User?
    public let downloadable: Bool?
    public let artworkURL: URL?
    public let permalinkURL: URL?
    /// False when a free uploader's download limit for this track is used up.
    public let hasDownloadsLeft: Bool?

    enum CodingKeys: String, CodingKey {
        case id, title, user, downloadable
        case artworkURL = "artwork_url"
        case permalinkURL = "permalink_url"
        case hasDownloadsLeft = "has_downloads_left"
    }

    /// Long sets come back with some tracks as just an id; those are fetched in full.
    public var needsFullFetch: Bool { title == nil }

    public var artistName: String {
        let name = user?.username?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? "Unknown Artist" : name
    }

    public var displayTitle: String {
        let text = title?.trimmingCharacters(in: .whitespaces) ?? ""
        return text.isEmpty ? "Untitled" : text
    }

    /// The artwork at another size, e.g. "t500x500" (SoundCloud's default is "-large", 100×100).
    public func artwork(size: String) -> URL? {
        guard let artworkURL else { return nil }
        return URL(string: artworkURL.absoluteString.replacingOccurrences(of: "-large.", with: "-\(size)."))
    }
}

/// What a link resolves to.
public enum SoundCloudItem: Sendable {
    case track(SoundCloudTrack)
    case set(title: String, tracks: [SoundCloudTrack])

    public var tracks: [SoundCloudTrack] {
        switch self {
        case .track(let track): return [track]
        case .set(_, let tracks): return tracks
        }
    }

    private struct Envelope: Decodable {
        let kind: String
        let title: String?
        let tracks: [SoundCloudTrack]?
    }

    /// Decodes a `/resolve` response; anything but a track or a playlist throws `notTrackOrSet`.
    public static func decode(_ data: Data) throws -> SoundCloudItem {
        let envelope: Envelope
        do { envelope = try JSONDecoder().decode(Envelope.self, from: data) } catch {
            throw SoundCloudError.badResponse("unreadable JSON")
        }
        switch envelope.kind {
        case "track":
            return .track(try JSONDecoder().decode(SoundCloudTrack.self, from: data))
        case "playlist":
            return .set(title: envelope.title ?? "Untitled", tracks: envelope.tracks ?? [])
        default:
            throw SoundCloudError.notTrackOrSet
        }
    }
}

/// The few SoundCloud API calls needed to find a track's original file.
public struct SoundCloudClient: Sendable {
    static let base = URL(string: "https://api.soundcloud.com")!
    private let auth: SoundCloudAuth

    public init(auth: SoundCloudAuth) {
        self.auth = auth
    }

    /// A track, or a set with every track filled in, in the set's order.
    public func resolve(_ link: URL) async throws -> SoundCloudItem {
        var link = link
        if link.host() == SoundCloudLink.shortHost {
            link = try await expandShortLink(link)
        }
        var components = URLComponents(url: Self.base.appending(path: "resolve"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "url", value: link.absoluteString)]
        let data = try await getJSON(components.url!)
        let item = try SoundCloudItem.decode(data)

        guard case .set(let title, let tracks) = item else { return item }
        let missing = tracks.filter(\.needsFullFetch).map(\.id)
        guard !missing.isEmpty else { return item }
        let fetched = Dictionary(try await self.tracks(ids: missing).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return .set(title: title, tracks: tracks.map { fetched[$0.id] ?? $0 })
    }

    /// Full track objects, 50 ids per request.
    public func tracks(ids: [Int]) async throws -> [SoundCloudTrack] {
        var result: [SoundCloudTrack] = []
        for start in stride(from: 0, to: ids.count, by: 50) {
            let batch = ids[start..<min(start + 50, ids.count)]
            var components = URLComponents(url: Self.base.appending(path: "tracks"), resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "ids", value: batch.map(String.init).joined(separator: ","))]
            let data = try await getJSON(components.url!)
            if let list = try? JSONDecoder().decode([SoundCloudTrack].self, from: data) {
                result += list
            } else if let page = try? JSONDecoder().decode(Page.self, from: data) {
                result += page.collection
            } else {
                throw SoundCloudError.badResponse("unreadable track list")
            }
        }
        return result
    }

    /// Where the uploader's original file can be fetched (a signed CDN URL, fetched with no
    /// Authorization header).
    public func originalFileURL(trackID: Int) async throws -> URL {
        let url = Self.base.appending(path: "tracks/\(trackID)/download")
        // A 401 here means "not downloadable", not a stale token: don't spend a token refresh on it.
        let (data, response) = try await authorized(url, retryStatus: nil)
        switch response.statusCode {
        case 300..<400:
            guard let location = response.value(forHTTPHeaderField: "Location"),
                  let target = URL(string: location, relativeTo: url)?.absoluteURL
            else { throw SoundCloudError.badResponse("redirect without a location") }
            return target
        case 200:
            struct Redirect: Decodable { let redirectUri: String }
            guard let redirect = try? JSONDecoder().decode(Redirect.self, from: data),
                  let target = URL(string: redirect.redirectUri)
            else { throw SoundCloudError.badResponse("no download location") }
            return target
        case 401, 403: throw SoundCloudError.downloadsDisabled
        default: throw Self.error(response.statusCode)
        }
    }

    // MARK: - Requests

    private struct Page: Decodable { let collection: [SoundCloudTrack] }

    /// `on.soundcloud.com/…` share links redirect to the real page.
    private func expandShortLink(_ link: URL) async throws -> URL {
        var request = URLRequest(url: link)
        request.httpMethod = "HEAD"
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let final = response.url, let clean = SoundCloudLink.normalize(final.absoluteString),
              clean.host() != SoundCloudLink.shortHost
        else { throw SoundCloudError.badLink }
        return clean
    }

    /// GET with auth; redirects within the API (e.g. `/resolve` → `/tracks/123`) are followed
    /// with the token re-attached.
    private func getJSON(_ url: URL) async throws -> Data {
        var url = url
        for _ in 0..<5 {
            let (data, response) = try await authorized(url, retryStatus: 401)
            switch response.statusCode {
            case 200..<300:
                return data
            case 300..<400:
                guard let location = response.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: url)?.absoluteURL,
                      next.host() == Self.base.host()
                else { throw SoundCloudError.badResponse("unexpected redirect") }
                url = next
            default:
                throw Self.error(response.statusCode)
            }
        }
        throw SoundCloudError.badResponse("too many redirects")
    }

    /// One request with `Authorization: OAuth <token>`, not following redirects. A response
    /// with `retryStatus` (normally 401) gets one retry with a fresh token.
    private func authorized(_ url: URL, retryStatus: Int?) async throws -> (Data, HTTPURLResponse) {
        for attempt in 0..<2 {
            let token = try await auth.accessToken(forceRefresh: attempt > 0)
            var request = URLRequest(url: url)
            request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request, delegate: NoRedirects())
            guard let http = response as? HTTPURLResponse else { throw SoundCloudError.badResponse("not HTTP") }
            if http.statusCode == retryStatus, attempt == 0 { continue }
            return (data, http)
        }
        throw SoundCloudError.badResponse("unreachable")
    }

    private static func error(_ status: Int) -> SoundCloudError {
        switch status {
        case 404: return .notFound
        case 429: return .rateLimited
        case 401, 403: return .notFound
        default: return .http(status)
        }
    }
}

/// Stops URLSession following redirects, so the caller sees the 3xx and its Location.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
