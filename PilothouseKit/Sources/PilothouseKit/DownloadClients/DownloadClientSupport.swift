import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Builds the download-client provider for a connection, or nil when the kind isn't a
/// download client with a provider in this build.
public enum DownloadClientFactory {
    public static let kinds: [ServiceKind] = [.qbittorrent, .transmission, .deluge, .rtorrent, .sabnzbd, .nzbget]

    public static func make(_ config: ServiceConfig) -> (any DownloadClientProvider)? {
        switch config.kind {
        case .qbittorrent: QBittorrentDownloadProvider(config: config)
        case .transmission: TransmissionDownloadProvider(config: config)
        case .deluge: DelugeDownloadProvider(config: config)
        case .rtorrent: RTorrentDownloadProvider(config: config)
        case .sabnzbd: SABnzbdDownloadProvider(config: config)
        case .nzbget: NZBGetDownloadProvider(config: config)
        default: nil
        }
    }
}

enum DownloadClientSupport {
    /// `Authorization: Basic …` when a username or password is set.
    static func basicAuth(_ config: ServiceConfig) -> [String: String] {
        guard !config.username.isEmpty || !config.password.isEmpty else { return [:] }
        let token = Data("\(config.username):\(config.password)".utf8).base64EncodedString()
        return ["Authorization": "Basic \(token)"]
    }

    /// Splits a known RPC endpoint off the configured URLs, so both `http://host:9091` and
    /// `http://host:9091/transmission/rpc` work. Returns the config to give `HTTPClient` and the
    /// request path. `suffixes` are tried longest first; the first one that ends the primary URL's
    /// path is removed from both URLs.
    static func splitEndpoint(_ config: ServiceConfig, defaultPath: String, suffixes: [String]) -> (ServiceConfig, String) {
        guard let primary = ServiceConfig.normalize(config.url) else { return (config, defaultPath) }
        let path = primary.path()
        for suffix in suffixes.sorted(by: { $0.count > $1.count }) where path.lowercased().hasSuffix(suffix.lowercased()) {
            var c = config
            c.url = strip(config.url, suffix)
            c.fallbackURL = strip(config.fallbackURL, suffix)
            return (c, String(path.suffix(suffix.count)))
        }
        return (config, defaultPath)
    }

    private static func strip(_ raw: String, _ suffix: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.lowercased().hasSuffix(suffix.lowercased()) { s.removeLast(suffix.count) }
        return s
    }

    /// `Set-Cookie` value for `name`, if the response sets it.
    static func cookie(_ name: String, in response: HTTPURLResponse) -> String? {
        for (key, value) in response.allHeaderFields {
            guard String(describing: key).lowercased() == "set-cookie", let v = value as? String else { continue }
            // Several cookies may be folded into one header separated by ", ".
            for part in v.components(separatedBy: ",") {
                let pair = part.trimmingCharacters(in: .whitespaces).split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
                if pair.hasPrefix(name + "=") { return String(pair.dropFirst(name.count + 1)) }
            }
        }
        return nil
    }

    /// Multipart body with one file part plus plain fields.
    static func multipart(fields: [(String, String)], fileField: String, filename: String, contentType: String,
                          data: Data) -> RequestBody {
        let boundary = "pilothouse-\(UUID().uuidString)"
        var body = Data()
        func line(_ s: String) { body.append(Data((s + "\r\n").utf8)) }
        for (k, v) in fields {
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"\(k)\"")
            line("")
            line(v)
        }
        let safeName = filename.replacingOccurrences(of: "\"", with: "_")
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(safeName)\"")
        line("Content-Type: \(contentType)")
        line("")
        body.append(data)
        line("")
        line("--\(boundary)--")
        return .multipart(boundary: boundary, data: body)
    }

    static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s
    }

    static func date(_ t: Double?) -> Date? {
        guard let t, t > 0 else { return nil }
        return Date(timeIntervalSince1970: t)
    }

    /// High/low 32-bit halves used by NZBGet for 64-bit sizes.
    static func int64(lo: JSONValue?, hi: JSONValue?) -> Int64 {
        let l = UInt64(UInt32(truncatingIfNeeded: lo?.int64Value ?? 0))
        let h = UInt64(UInt32(truncatingIfNeeded: hi?.int64Value ?? 0))
        return Int64(bitPattern: h << 32 | l)
    }
}
