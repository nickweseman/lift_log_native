import Foundation

public enum ServerAddress {
    /// Turns what was typed into `https://host[:port]`, or nil. Only https, because the sync code is sent
    /// there; `allowLocalHTTP` is for the test server in debug builds.
    public static func normalize(_ text: String, allowLocalHTTP: Bool = false) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text), let host = parts.host?.lowercased(),
              let scheme = parts.scheme?.lowercased(), parts.user == nil, parts.password == nil else { return nil }
        let isLocal = host == "127.0.0.1" || host == "localhost"
        guard scheme == "https" && (host.contains(".") || isLocal)
            || scheme == "http" && isLocal && allowLocalHTTP else { return nil }
        return "\(scheme)://\(host)" + (parts.port.map { ":\($0)" } ?? "")
    }
}
