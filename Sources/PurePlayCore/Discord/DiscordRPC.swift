import Darwin
import Foundation

/// What PurePlay shows on a Discord profile while a track plays.
public struct DiscordActivity: Equatable, Sendable {
    /// First line under "Listening to …" (the track title).
    public var details: String
    /// Second line (the artist).
    public var state: String?
    /// Asset key from the Discord application, or an https image URL.
    public var largeImage: String?
    public var largeText: String?
    public var smallImage: String?
    public var smallText: String?
    public var start: Date?
    public var end: Date?

    public init(
        details: String, state: String? = nil,
        largeImage: String? = nil, largeText: String? = nil,
        smallImage: String? = nil, smallText: String? = nil,
        start: Date? = nil, end: Date? = nil
    ) {
        self.details = details
        self.state = state
        self.largeImage = largeImage
        self.largeText = largeText
        self.smallImage = smallImage
        self.smallText = smallText
        self.start = start
        self.end = end
    }

    /// True when the two differ only by timestamps within `tolerance` seconds,
    /// so a re-send would change nothing anyone could see.
    public func isClose(to other: DiscordActivity, tolerance: TimeInterval = 1.5) -> Bool {
        func near(_ a: Date?, _ b: Date?) -> Bool {
            switch (a, b) {
            case (nil, nil): true
            case let (a?, b?): abs(a.timeIntervalSince(b)) <= tolerance
            default: false
            }
        }
        var a = self, b = other
        guard near(a.start, b.start), near(a.end, b.end) else { return false }
        a.start = nil; a.end = nil; b.start = nil; b.end = nil
        return a == b
    }

    /// The JSON Discord expects: a "Listening" activity (type 2).
    func payload() -> [String: Any] {
        var activity: [String: Any] = ["type": 2, "details": Self.field(details)]
        if let state, !state.isEmpty { activity["state"] = Self.field(state) }
        var assets: [String: Any] = [:]
        if let largeImage { assets["large_image"] = largeImage }
        if let largeText, !largeText.isEmpty { assets["large_text"] = Self.field(largeText) }
        if let smallImage { assets["small_image"] = smallImage }
        if let smallText, !smallText.isEmpty { assets["small_text"] = Self.field(smallText) }
        if !assets.isEmpty { activity["assets"] = assets }
        var timestamps: [String: Any] = [:]
        if let start { timestamps["start"] = Int64(start.timeIntervalSince1970 * 1000) }
        if let end { timestamps["end"] = Int64(end.timeIntervalSince1970 * 1000) }
        if !timestamps.isEmpty { activity["timestamps"] = timestamps }
        return activity
    }

    /// Discord rejects text fields shorter than 2 or longer than 128 characters.
    static func field(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 128 { text = String(text.prefix(127)) + "…" }
        while text.count < 2 { text += "\u{200B}" }
        return text
    }
}

public enum DiscordRPCError: LocalizedError, Equatable {
    case notRunning
    case invalidApplicationID
    case rejected(String)
    case connectionLost

    public var errorDescription: String? {
        switch self {
        case .notRunning: "Discord isn’t running."
        case .invalidApplicationID: "Discord didn’t accept the Application ID."
        case .rejected(let message): "Discord said: \(message)"
        case .connectionLost: "Lost the connection to Discord."
        }
    }
}

/// Talks to the Discord desktop app over its local IPC socket (`$TMPDIR/discord-ipc-N`)
/// to set the user's Rich Presence. All socket work runs on a private serial queue.
public final class DiscordRPC: @unchecked Sendable {
    private enum Opcode: UInt32 {
        case handshake = 0, frame = 1, close = 2, ping = 3, pong = 4
    }

    private let queue = DispatchQueue(label: "app.pureplay.discord-rpc")
    // Only touched on `queue`.
    private var socket: Int32 = -1
    private var connectedClientID = ""
    private var username = ""

    public init() {}

    deinit {
        if socket >= 0 { Darwin.close(socket) }
    }

    /// Shows `activity`, or clears it when nil. Connects (or reconnects) as needed and
    /// returns the Discord user name it's connected as.
    @discardableResult
    public func setActivity(_ activity: DiscordActivity?, clientID: String) async throws -> String {
        try await run { [self] in
            do {
                return try send(activity, clientID: clientID)
            } catch DiscordRPCError.connectionLost {
                // Discord may have restarted since the last update: reconnect once.
                closeSocket()
                return try send(activity, clientID: clientID)
            }
        }
    }

    /// Closes the connection; Discord then removes the activity by itself.
    public func disconnect() async {
        _ = try? await run { [self] in closeSocket() }
    }

    // MARK: - Private (on `queue`)

    private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    private func send(_ activity: DiscordActivity?, clientID: String) throws -> String {
        if socket < 0 || connectedClientID != clientID {
            closeSocket()
            try connect(clientID: clientID)
        }
        let nonce = UUID().uuidString
        var args: [String: Any] = ["pid": Int(getpid())]
        if let activity { args["activity"] = activity.payload() }
        try write(.frame, ["cmd": "SET_ACTIVITY", "args": args, "nonce": nonce])

        // Read until Discord answers this request.
        while true {
            let message = try read()
            guard (message["nonce"] as? String) == nonce else { continue }
            if (message["evt"] as? String) == "ERROR" {
                let data = message["data"] as? [String: Any]
                throw DiscordRPCError.rejected(data?["message"] as? String ?? "unknown error")
            }
            return username
        }
    }

    private func connect(clientID: String) throws {
        let fd = try openSocket()
        socket = fd
        do {
            try write(.handshake, ["v": 1, "client_id": clientID])
            let ready = try read()
            guard (ready["evt"] as? String) == "READY" else { throw DiscordRPCError.invalidApplicationID }
            let user = (ready["data"] as? [String: Any])?["user"] as? [String: Any]
            username = (user?["global_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? user?["username"] as? String ?? ""
            connectedClientID = clientID
        } catch {
            closeSocket()
            throw error
        }
    }

    /// Discord listens on the first free one of discord-ipc-0…9 in the temp directory.
    private func openSocket() throws -> Int32 {
        let env = ProcessInfo.processInfo.environment
        let dirs = [env["XDG_RUNTIME_DIR"], env["TMPDIR"], NSTemporaryDirectory(), "/tmp"].compactMap { $0 }
        for dir in dirs {
            for index in 0..<10 {
                let path = (dir as NSString).appendingPathComponent("discord-ipc-\(index)")
                guard FileManager.default.fileExists(atPath: path) else { continue }
                if let fd = Self.connectUnixSocket(path) { return fd }
            }
        }
        throw DiscordRPCError.notRunning
    }

    private static func connectUnixSocket(_ path: String) -> Int32? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else {
            Darwin.close(fd)
            return nil
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(fd)
            return nil
        }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    private func closeSocket() {
        if socket >= 0 { Darwin.close(socket) }
        socket = -1
        connectedClientID = ""
        username = ""
    }

    // MARK: Framing: [opcode: UInt32 LE][length: UInt32 LE][JSON]

    private func write(_ opcode: Opcode, _ object: [String: Any]) throws {
        let body = try JSONSerialization.data(withJSONObject: object)
        var frame = Data(capacity: 8 + body.count)
        withUnsafeBytes(of: opcode.rawValue.littleEndian) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(body.count).littleEndian) { frame.append(contentsOf: $0) }
        frame.append(body)
        try frame.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let n = Darwin.send(socket, buffer.baseAddress! + sent, buffer.count - sent, 0)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw DiscordRPCError.connectionLost }
                sent += n
            }
        }
    }

    /// Reads the next message, answering pings on the way.
    private func read() throws -> [String: Any] {
        while true {
            let header = try readExactly(8)
            let opcode = header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self)) }
            let length = header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
            guard length < 1 << 20 else { throw DiscordRPCError.connectionLost }
            let body = try readExactly(Int(length))
            let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            switch Opcode(rawValue: opcode) {
            case .frame:
                return object
            case .ping:
                try write(.pong, object)
            case .close:
                let code = object["code"] as? Int ?? 0
                let message = object["message"] as? String ?? ""
                closeSocket()
                if code == 4000 || message.localizedCaseInsensitiveContains("client id") {
                    throw DiscordRPCError.invalidApplicationID
                }
                throw message.isEmpty ? DiscordRPCError.connectionLost : DiscordRPCError.rejected(message)
            default:
                continue
            }
        }
    }

    private func readExactly(_ count: Int) throws -> Data {
        var data = Data(count: count)
        var received = 0
        try data.withUnsafeMutableBytes { buffer in
            while received < count {
                let n = recv(socket, buffer.baseAddress! + received, count - received, 0)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw DiscordRPCError.connectionLost }
                received += n
            }
        }
        return data
    }
}
