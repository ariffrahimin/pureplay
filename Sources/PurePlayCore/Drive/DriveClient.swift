import Foundation

public struct DriveFile: Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let mimeType: String?
    public let size: String?
    public let modifiedTime: String?
    public let md5Checksum: String?

    /// Changes whenever the file's contents do.
    public var revision: String { md5Checksum ?? modifiedTime ?? "" }
    public var byteSize: Int64? { size.flatMap(Int64.init) }
    public var fileExtension: String { (name as NSString).pathExtension.lowercased() }
}

public struct DriveAccount: Sendable {
    public let name: String
    public let email: String
}

public enum DriveError: LocalizedError {
    case http(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .http(let status, let message): return "Google Drive error \(status): \(message)"
        case .invalidResponse: return "Google Drive sent an unexpected response."
        }
    }
}

/// The small slice of the Drive v3 REST API that PurePlay needs (read-only).
public final class DriveClient: Sendable {
    public let auth: GoogleAuth
    private let session: URLSession
    private static let base = "https://www.googleapis.com/drive/v3"

    public init(auth: GoogleAuth) {
        self.auth = auth
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    public func account() async throws -> DriveAccount {
        struct About: Decodable {
            struct User: Decodable { let displayName: String?; let emailAddress: String? }
            let user: User
        }
        var components = URLComponents(string: "\(Self.base)/about")!
        components.queryItems = [URLQueryItem(name: "fields", value: "user(displayName,emailAddress)")]
        let data = try await get(components.url!)
        let about = try JSONDecoder().decode(About.self, from: data)
        return DriveAccount(name: about.user.displayName ?? "", email: about.user.emailAddress ?? "")
    }

    /// Every non-trashed audio file the account can see, in any folder.
    public func listAudioFiles() async throws -> [DriveFile] {
        struct Page: Decodable { let files: [DriveFile]; let nextPageToken: String? }
        var files: [DriveFile] = []
        var pageToken: String?
        repeat {
            var components = URLComponents(string: "\(Self.base)/files")!
            var items = [
                URLQueryItem(name: "q", value: "trashed = false and mimeType contains 'audio/'"),
                URLQueryItem(name: "fields", value: "nextPageToken, files(id, name, mimeType, size, modifiedTime, md5Checksum)"),
                URLQueryItem(name: "pageSize", value: "1000"),
                URLQueryItem(name: "spaces", value: "drive"),
            ]
            if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            components.queryItems = items
            let page = try JSONDecoder().decode(Page.self, from: try await get(components.url!))
            files += page.files
            pageToken = page.nextPageToken
        } while pageToken != nil
        return files.filter { TrackLoader.supportedExtensions.contains($0.fileExtension) }
    }

    /// A byte range of a file's contents (fewer bytes past the end).
    public func read(fileID: String, offset: UInt64, length: Int) async throws -> Data {
        var request = URLRequest(url: mediaURL(fileID))
        request.setValue("bytes=\(offset)-\(offset + UInt64(length) - 1)", forHTTPHeaderField: "Range")
        let (data, response) = try await authorized(request)
        switch response.statusCode {
        case 206: return data
        case 200: // Range ignored: we got the whole file.
            let start = Int(min(UInt64(data.count), offset))
            return data.subdata(in: start..<min(data.count, start + length))
        case 416: return Data()
        default: throw Self.error(response.statusCode, data)
        }
    }

    /// Downloads a whole file to `destination`, which only appears once the download is complete.
    public func download(
        fileID: String, to destination: URL, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        for attempt in 0..<2 {
            let token = try await auth.validAccessToken(forceRefresh: attempt > 0)
            var request = URLRequest(url: mediaURL(fileID))
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let status = try await DownloadOperation(
                request: request, destination: destination, progress: progress
            ).run()
            if status == 401, attempt == 0 { continue }
            guard (200..<300).contains(status) else {
                throw DriveError.http(status, HTTPURLResponse.localizedString(forStatusCode: status))
            }
            return
        }
    }

    // MARK: - Requests

    private func mediaURL(_ fileID: String) -> URL {
        var components = URLComponents(string: "\(Self.base)/files/\(fileID)")!
        components.queryItems = [URLQueryItem(name: "alt", value: "media")]
        return components.url!
    }

    private func get(_ url: URL) async throws -> Data {
        let (data, response) = try await authorized(URLRequest(url: url))
        guard (200..<300).contains(response.statusCode) else { throw Self.error(response.statusCode, data) }
        return data
    }

    /// Sends with a bearer token; on 401, refreshes the token once and retries.
    private func authorized(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        for attempt in 0..<2 {
            let token = try await auth.validAccessToken(forceRefresh: attempt > 0)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw DriveError.invalidResponse }
            if http.statusCode == 401, attempt == 0 { continue }
            return (data, http)
        }
        throw DriveError.http(401, "Unauthorized")
    }

    private static func error(_ status: Int, _ data: Data) -> DriveError {
        struct Body: Decodable { struct Inner: Decodable { let message: String }; let error: Inner }
        let message = (try? JSONDecoder().decode(Body.self, from: data))?.error.message
            ?? HTTPURLResponse.localizedString(forStatusCode: status)
        return .http(status, message)
    }
}

/// Lets the FLAC parser read a Drive file's header with range requests.
public struct DriveByteReader: ByteReader {
    let client: DriveClient
    let fileID: String

    public init(client: DriveClient, fileID: String) {
        self.client = client
        self.fileID = fileID
    }

    public func read(offset: UInt64, length: Int) async throws -> Data {
        try await client.read(fileID: fileID, offset: offset, length: length)
    }
}

/// One file download with progress, moved into place only when complete.
private final class DownloadOperation: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let request: URLRequest
    private let destination: URL
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int, Error>?
    private var status = 0
    private var moveError: Error?

    init(request: URLRequest, destination: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.request = request
        self.destination = destination
        self.progress = progress
    }

    func run() async throws -> Int {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        let task = session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int, Error>) in
                lock.lock()
                continuation = cont
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { return }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        if let error {
            cont?.resume(throwing: error)
        } else if let moveError {
            cont?.resume(throwing: moveError)
        } else {
            cont?.resume(returning: status)
        }
    }
}
