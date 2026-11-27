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
    public static let implemented: [ServiceKind] = [.plex, .jellyfin, .emby, .radarr, .sonarr, .seerr, .qbittorrent, .prowlarr,
                                                    .transmission, .deluge, .rtorrent, .sabnzbd, .nzbget, .maintainerr, .lidarr, .bazarr, .jackett, .ombi, .tautulli]

    /// "4.1.4 (a6d907d9ea)" → "4.1.4".
    static func firstWord(_ s: String) -> String { s.split(separator: " ").first.map(String.init) ?? s }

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
        case .transmission:
            let c = TransmissionClient(config: config)
            let s = try await c.session()
            _ = try await c.torrents(fields: ["id"])
            return ConnectionInfo(product: "Transmission", version: Self.firstWord(s["version"]?.stringValue ?? ""),
                                  detail: s["rpc-version-semver"]?.stringValue.map { "RPC \($0)" })
        case .deluge:
            let c = DelugeClient(config: config)
            try await c.login()
            let v = try await c.call("daemon.get_version").stringValue ?? ""
            let plugins = try await c.call("core.get_enabled_plugins").arrayValue?.compactMap(\.stringValue) ?? []
            return ConnectionInfo(product: "Deluge", version: v, detail: plugins.contains("Label") ? "Label plugin" : nil)
        case .rtorrent:
            let c = RTorrentClient(config: config)
            let r = try await c.multicall([("system.client_version", []), ("system.library_version", [])])
            return ConnectionInfo(product: "rTorrent", version: r.first?.stringValue ?? "",
                                  detail: r[safe: 1]?.stringValue.map { "libtorrent \($0)" })
        case .sabnzbd:
            let c = SABnzbdClient(config: config)
            let v = try await c.version()
            _ = try await c.queue(limit: 1)   // `version` doesn't check the API key
            return ConnectionInfo(product: "SABnzbd", version: v)
        case .nzbget:
            let c = NZBGetClient(config: config)
            let v = try await c.call("version").stringValue ?? ""
            _ = try await c.call("status")
            return ConnectionInfo(product: "NZBGet", version: v)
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
        case .lidarr:
            let s = try await LidarrClient(config: config).systemStatus()
            return ConnectionInfo(product: s.appName ?? "Lidarr", version: s.version, detail: nil)
        case .bazarr:
            let v = try await BazarrClient(config: config).version()
            guard !v.isEmpty else { throw APIError.decoding("Bazarr status") }
            return ConnectionInfo(product: "Bazarr", version: v, detail: nil)
        case .jackett:
            return ConnectionInfo(product: "Jackett", version: try await JackettClient(config: config).version(), detail: nil)
        case .ombi:
            return ConnectionInfo(product: "Ombi", version: try await OmbiClient(config: config).version(), detail: nil)
        case .tautulli:
            return ConnectionInfo(product: "Tautulli", version: try await TautulliClient(config: config).version(), detail: nil)
        case .maintainerr:
            let c = MaintainerrClient(config: config)
            let st = try await c.status()
            let cols = try await c.collections()
            return ConnectionInfo(product: "Maintainerr", version: st.version,
                                  detail: "\(cols.count) collection\(cols.count == 1 ? "" : "s")" + (st.updateAvailable ? " · update available" : ""))
        default:
            throw APIError.notConfigured("\(config.kind.displayName) support")
        }
    }
}
