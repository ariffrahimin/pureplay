import Foundation

/// Finds a public album-cover URL for an artist and album, for places that can only show
/// images by URL (Discord). Tries the iTunes Search API, then MusicBrainz and the Cover Art
/// Archive. Only a result whose album and artist names match is accepted, so it would rather
/// show no cover than a wrong one.
public actor CoverArtLookup {
    public static let shared = CoverArtLookup()

    private var cache: [String: URL?] = [:]
    private var running: [String: Task<URL??, Never>] = [:]

    public init() {}

    public func coverURL(artist: String, album: String) async -> URL? {
        let artist = artist.trimmingCharacters(in: .whitespaces)
        let album = album.trimmingCharacters(in: .whitespaces)
        guard !artist.isEmpty, !album.isEmpty else { return nil }
        let key = Self.normalize(artist) + "|" + Self.normalize(album)
        if let cached = cache[key] { return cached }
        if let task = running[key] { return await task.value ?? nil }

        let task = Task { await Self.search(artist: artist, album: album) }
        running[key] = task
        let result = await task.value
        running[key] = nil
        // Remember matches and misses, but not network failures, which may be temporary.
        if let result { cache[key] = result }
        return result ?? nil
    }

    /// nil when every search failed; .some(nil) when nothing matched.
    private static func search(artist: String, album: String) async -> URL?? {
        let fromITunes = await searchITunes(artist: artist, album: album)
        if case .some(.some) = fromITunes { return fromITunes }
        let fromMusicBrainz = await searchMusicBrainz(artist: artist, album: album)
        if case .some(.some) = fromMusicBrainz { return fromMusicBrainz }
        // A miss only counts as final when at least one service answered.
        return fromITunes == nil && fromMusicBrainz == nil ? nil : .some(nil)
    }

    /// True when a search result's names are the same album by the same artist.
    static func matches(artist: String, album: String, foundArtist: String, foundAlbum: String) -> Bool {
        let wantAlbum = normalize(stripEdition(album)), wantArtist = normalize(artist)
        let gotAlbum = normalize(stripEdition(foundAlbum)), gotArtist = normalize(foundArtist)
        guard !wantAlbum.isEmpty, !gotAlbum.isEmpty else { return false }
        let albumMatches = gotAlbum == wantAlbum
            || (min(gotAlbum.count, wantAlbum.count) >= 4 && (gotAlbum.hasPrefix(wantAlbum) || wantAlbum.hasPrefix(gotAlbum)))
        let artistMatches = gotArtist == wantArtist
            || (min(gotArtist.count, wantArtist.count) >= 3 && (gotArtist.contains(wantArtist) || wantArtist.contains(gotArtist)))
        return albumMatches && artistMatches
    }

    // MARK: iTunes Search

    private struct ITunesResponse: Decodable {
        struct Result: Decodable {
            let artistName: String?
            let collectionName: String?
            let artworkUrl100: String?
        }
        let results: [Result]
    }

    private static func searchITunes(artist: String, album: String) async -> URL?? {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: "\(artist) \(stripEdition(album))"),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "limit", value: "25"),
        ]
        guard let response: ITunesResponse = await fetchJSON(components.url) else { return nil }
        let match = response.results.first {
            matches(artist: artist, album: album, foundArtist: $0.artistName ?? "", foundAlbum: $0.collectionName ?? "")
        }
        guard let art = match?.artworkUrl100 else { return .some(nil) }
        return .some(URL(string: art.replacingOccurrences(of: "100x100bb", with: "512x512bb")))
    }

    // MARK: MusicBrainz + Cover Art Archive

    private struct MusicBrainzResponse: Decodable {
        struct Group: Decodable {
            struct Credit: Decodable { let name: String }
            let id: String
            let title: String
            let artistCredit: [Credit]?
            enum CodingKeys: String, CodingKey {
                case id, title
                case artistCredit = "artist-credit"
            }
        }
        let releaseGroups: [Group]
        enum CodingKeys: String, CodingKey { case releaseGroups = "release-groups" }
    }

    private static func searchMusicBrainz(artist: String, album: String) async -> URL?? {
        func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "") + "\""
        }
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release-group/")!
        components.queryItems = [
            URLQueryItem(name: "query", value: "releasegroup:\(quoted(stripEdition(album))) AND artist:\(quoted(artist))"),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let response: MusicBrainzResponse = await fetchJSON(components.url) else { return nil }
        let candidates = response.releaseGroups.filter { group in
            let credit = group.artistCredit?.map(\.name).joined(separator: " ") ?? ""
            return matches(artist: artist, album: album, foundArtist: credit, foundAlbum: group.title)
        }
        // Not every release group has a cover; use the first one that does.
        for group in candidates.prefix(3) {
            guard let cover = URL(string: "https://coverartarchive.org/release-group/\(group.id)/front-500") else { continue }
            var request = URLRequest(url: cover)
            request.httpMethod = "HEAD"
            request.timeoutInterval = 10
            if let (_, reply) = try? await URLSession.shared.data(for: request),
               (reply as? HTTPURLResponse)?.statusCode == 200 {
                return .some(cover)
            }
        }
        return .some(nil)
    }

    private static func fetchJSON<T: Decodable>(_ url: URL?) async -> T? {
        guard let url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        // MusicBrainz asks clients to identify themselves.
        request.setValue("PurePlay/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Lowercased letters and digits only, so punctuation and spacing don't matter.
    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .unicodeScalars.filter(CharacterSet.alphanumerics.contains)
            .map(String.init).joined()
    }

    /// Drops trailing "(Deluxe Edition)", "[Remastered 2011]" and the like.
    static func stripEdition(_ album: String) -> String {
        var text = album
        while let range = text.range(of: #"\s*[\(\[][^\)\]]*[\)\]]\s*$"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        if let range = text.range(of: #"\s+-\s+(single|ep)$"#, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }
        return text.isEmpty ? album : text
    }
}
