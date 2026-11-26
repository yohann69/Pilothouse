import Foundation

/// Result of a successful connection test.
public struct ConnectionInfo: Sendable, Hashable {
    public var product: String
    public var version: String
    /// Extra context (signed-in user, server name…).
    public var detail: String?

    public init(product: String, version: String, detail: String? = nil) {
        self.product = product; self.version = version; self.detail = detail
    }

    public var summary: String {
        let v = version.hasPrefix("v") ? version : version.isEmpty ? "" : "v\(version)"
        return [product + (v.isEmpty ? "" : " " + v), detail].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Central list of implemented providers and their connection tests.
public enum ProviderRegistry {
    /// Products with a working provider in this build (in display order).
    public static let implemented: [ServiceKind] = [.plex, .jellyfin, .emby, .radarr, .sonarr, .seerr, .qbittorrent, .prowlarr]

    public static func isImplemented(_ kind: ServiceKind) -> Bool { implemented.contains(kind) }

    /// Verifies the connection and credentials, returning what was found.
    public static func test(_ config: ServiceConfig) async throws -> ConnectionInfo {
        switch config.kind {
        case .radarr, .sonarr, .prowlarr:
            let client: ArrClient = config.kind == .radarr ? RadarrClient(config: config)
                : config.kind == .sonarr ? SonarrClient(config: config) : ProwlarrClient(config: config)
            let s = try await client.systemStatus()
            return ConnectionInfo(product: s.appName ?? config.kind.displayName, version: s.version,
                                  detail: s.instanceName.flatMap { $0 == s.appName ? nil : $0 })
        case .seerr:
            let c = SeerrClient(config: config)
            let s = try await c.status()
            let me = try await c.me()
            return ConnectionInfo(product: "Seerr", version: s.version, detail: me.name)
        case .qbittorrent:
            let c = QBittorrentClient(config: config)
            if !config.username.isEmpty { try await c.login() }
            let v = try await c.version()
            _ = try await c.sync()
            return ConnectionInfo(product: "qBittorrent", version: v)
        case .plex:
            let p = PlexProvider(config: config)
            let info = try await p.serverInfo()
            // `/` answers some unauthenticated clients; the library proves the token works.
            let libs = try await p.libraries()
            let detail = [info.detail, "\(libs.count) \(libs.count == 1 ? "library" : "libraries")"].compactMap { $0 }.joined(separator: " · ")
            return ConnectionInfo(product: info.product, version: info.version, detail: detail)
        case .jellyfin, .emby:
            let p = JellyfinProvider(config: config)
            let info = try await p.serverInfo()
            let libs = try await p.libraries()
            let detail = [info.detail, "\(libs.count) \(libs.count == 1 ? "library" : "libraries")"].compactMap { $0 }.joined(separator: " · ")
            return ConnectionInfo(product: info.product, version: info.version, detail: detail)
        default:
            throw APIError.notConfigured("\(config.kind.displayName) support")
        }
    }
}
