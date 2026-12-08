import Foundation

/// Turns whatever the user pasted into a clean SoundCloud track or set link, or nil.
public enum SoundCloudLink {
    private static let hosts: Set<String> = ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"]
    public static let shortHost = "on.soundcloud.com"

    /// Share junk (`?si=…`, `utm_…`, fragments, trailing `/`) is dropped, the mobile and www
    /// hosts become `soundcloud.com`, and the scheme becomes https. `on.soundcloud.com` short
    /// links are kept as they are, for the client to expand.
    public static func normalize(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host?.lowercased()
        else { return nil }

        let parts = components.path.split(separator: "/").map(String.init)
        let isShort = host == shortHost
        guard isShort || hosts.contains(host) else { return nil }
        guard parts.count >= (isShort ? 1 : 2) else { return nil }

        var clean = URLComponents()
        clean.scheme = "https"
        clean.host = isShort ? shortHost : "soundcloud.com"
        clean.path = "/" + parts.joined(separator: "/")
        return clean.url
    }
}
