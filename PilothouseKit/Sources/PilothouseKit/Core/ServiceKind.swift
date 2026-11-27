import Foundation

/// What role a service plays in the stack. The UI is organized by family, never by product,
/// so any product of a family gets the same screens.
public enum ServiceFamily: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case mediaServer, movies, shows, music, books, subtitles, requests, indexers,
         torrentClient, usenetClient, maintenance, statistics, host

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mediaServer: "Media Servers"
        case .movies: "Movies"
        case .shows: "Shows"
        case .music: "Music"
        case .books: "Books"
        case .subtitles: "Subtitles"
        case .requests: "Requests"
        case .indexers: "Indexers"
        case .torrentClient: "Torrent Clients"
        case .usenetClient: "Usenet Clients"
        case .maintenance: "Maintenance"
        case .statistics: "Statistics"
        case .host: "Hosts & Containers"
        }
    }

    /// Download clients of either protocol share one UI.
    public var isDownloadClient: Bool { self == .torrentClient || self == .usenetClient }
}

/// How a product authenticates.
public enum AuthStyle: Sendable, Hashable {
    /// `X-Api-Key` header (Servarr, Seerr, Maintainerr…).
    case apiKeyHeader(String)
    /// API key as a query parameter (SABnzbd `apikey`, Tautulli `apikey`).
    case apiKeyQuery(String)
    /// Username/password exchanged for a cookie session (qBittorrent).
    case formLogin
    /// Password only, exchanged for a cookie session (Deluge web UI).
    case passwordLogin
    /// HTTP Basic auth (Transmission, NZBGet, rTorrent behind ruTorrent).
    case basic
    /// Token from an interactive sign-in (Plex PIN, Jellyfin/Emby login or Quick Connect).
    case signIn
    /// No authentication.
    case none
}

/// Every product Pilothouse knows about.
public enum ServiceKind: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    // Media servers
    case plex, jellyfin, emby
    // Managers
    case radarr, sonarr, lidarr, readarr
    // Subtitles
    case bazarr
    // Requests
    case seerr, ombi
    // Indexers
    case prowlarr, jackett
    // Download clients
    case qbittorrent, transmission, deluge, rtorrent, sabnzbd, nzbget
    // Maintenance & statistics
    case maintainerr, tautulli, jellystat
    // Hosts
    case portainer

    public var id: String { rawValue }

    public var family: ServiceFamily {
        switch self {
        case .plex, .jellyfin, .emby: .mediaServer
        case .radarr: .movies
        case .sonarr: .shows
        case .lidarr: .music
        case .readarr: .books
        case .bazarr: .subtitles
        case .seerr, .ombi: .requests
        case .prowlarr, .jackett: .indexers
        case .qbittorrent, .transmission, .deluge, .rtorrent: .torrentClient
        case .sabnzbd, .nzbget: .usenetClient
        case .maintainerr: .maintenance
        case .tautulli, .jellystat: .statistics
        case .portainer: .host
        }
    }

    public var displayName: String {
        switch self {
        case .plex: "Plex"
        case .jellyfin: "Jellyfin"
        case .emby: "Emby"
        case .radarr: "Radarr"
        case .sonarr: "Sonarr"
        case .lidarr: "Lidarr"
        case .readarr: "Readarr"
        case .bazarr: "Bazarr"
        case .seerr: "Seerr"
        case .ombi: "Ombi"
        case .prowlarr: "Prowlarr"
        case .jackett: "Jackett"
        case .qbittorrent: "qBittorrent"
        case .transmission: "Transmission"
        case .deluge: "Deluge"
        case .rtorrent: "rTorrent"
        case .sabnzbd: "SABnzbd"
        case .nzbget: "NZBGet"
        case .maintainerr: "Maintainerr"
        case .tautulli: "Tautulli"
        case .jellystat: "Jellystat"
        case .portainer: "Portainer"
        }
    }

    /// Short description shown when adding a connection.
    public var summary: String {
        switch self {
        case .plex: "Media server — library and playback"
        case .jellyfin: "Open-source media server — library and playback"
        case .emby: "Media server — library and playback"
        case .radarr: "Movie collection manager"
        case .sonarr: "TV show collection manager"
        case .lidarr: "Music collection manager"
        case .readarr: "Book collection manager (retired upstream)"
        case .bazarr: "Subtitle manager for Radarr and Sonarr"
        case .seerr: "Requests and discovery (Seerr, Jellyseerr, Overseerr)"
        case .ombi: "Requests and discovery"
        case .prowlarr: "Indexer manager"
        case .jackett: "Indexer proxy"
        case .qbittorrent: "Torrent client"
        case .transmission: "Torrent client"
        case .deluge: "Torrent client"
        case .rtorrent: "Torrent client (XML-RPC)"
        case .sabnzbd: "Usenet client"
        case .nzbget: "Usenet client"
        case .maintainerr: "Rule-based library cleanup"
        case .tautulli: "Plex statistics"
        case .jellystat: "Jellyfin statistics"
        case .portainer: "Container management"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .plex: 32400
        case .jellyfin: 8096
        case .emby: 8096
        case .radarr: 7878
        case .sonarr: 8989
        case .lidarr: 8686
        case .readarr: 8787
        case .bazarr: 6767
        case .seerr: 5055
        case .ombi: 5000
        case .prowlarr: 9696
        case .jackett: 9117
        case .qbittorrent: 8080
        case .transmission: 9091
        case .deluge: 8112
        case .rtorrent: 8080
        case .sabnzbd: 8080
        case .nzbget: 6789
        case .maintainerr: 6246
        case .tautulli: 8181
        case .jellystat: 3000
        case .portainer: 9000
        }
    }

    /// Ports probed by network discovery (default first).
    public var discoveryPorts: [Int] {
        switch self {
        case .plex: [32400]
        case .jellyfin: [8096, 8920]
        case .emby: [8096, 8920]
        case .radarr: [7878, 7879]
        case .sonarr: [8989, 8990]
        case .lidarr: [8686]
        case .readarr: [8787]
        case .bazarr: [6767]
        case .seerr: [5055, 5056]
        case .ombi: [5000, 3579]
        case .prowlarr: [9696, 9697]
        case .jackett: [9117]
        case .qbittorrent: [8080, 8081, 8090, 8085, 9080, 8888]
        case .transmission: [9091]
        case .deluge: [8112]
        case .rtorrent: [8080, 80]
        case .sabnzbd: [8080, 8085, 8090, 9090]
        case .nzbget: [6789]
        case .maintainerr: [6246]
        case .tautulli: [8181]
        case .jellystat: [3000]
        case .portainer: [9000, 9443]
        }
    }

    public var authStyle: AuthStyle {
        switch self {
        case .plex, .jellyfin, .emby: .signIn
        case .radarr, .sonarr, .lidarr, .readarr, .prowlarr, .seerr, .maintainerr: .apiKeyHeader("X-Api-Key")
        case .bazarr: .apiKeyHeader("X-API-KEY")
        case .ombi: .apiKeyHeader("ApiKey")
        case .jackett, .sabnzbd, .tautulli: .apiKeyQuery("apikey")
        case .jellystat: .apiKeyHeader("x-api-token")
        case .portainer: .apiKeyHeader("X-API-Key")
        case .qbittorrent: .formLogin
        case .deluge: .passwordLogin
        case .transmission, .nzbget, .rtorrent: .basic
        }
    }

    public var usesAPIKey: Bool {
        switch authStyle { case .apiKeyHeader, .apiKeyQuery: true; default: false }
    }
    public var usesLogin: Bool {
        switch authStyle { case .formLogin, .basic, .passwordLogin: true; default: false }
    }
    /// Whether the login has a username field (Deluge's web UI only asks for a password).
    public var usesUsername: Bool {
        switch authStyle { case .formLogin, .basic: true; default: false }
    }
    public var usesSignIn: Bool { authStyle == .signIn }

    /// Whether the saved credentials are enough to try connecting.
    public func credentialsSatisfied(_ c: ServiceConfig) -> Bool {
        switch authStyle {
        // Maintainerr has no API key unless one was set up: the key is optional.
        case .apiKeyHeader, .apiKeyQuery: !c.apiKey.isEmpty || self == .maintainerr
        case .signIn: !c.token.isEmpty
        // Many setups bypass auth on the LAN; let the connection test decide.
        case .formLogin, .basic, .none: true
        case .passwordLogin: !c.password.isEmpty
        }
    }

    /// Support tier from the roadmap (1 = fully supported).
    public var tier: Int {
        switch self {
        case .plex, .jellyfin, .radarr, .sonarr, .lidarr, .bazarr, .seerr, .prowlarr, .qbittorrent, .sabnzbd, .maintainerr, .tautulli: 1
        case .emby, .readarr, .jackett, .transmission, .deluge, .nzbget, .jellystat, .portainer: 2
        case .ombi, .rtorrent: 3
        }
    }

    public static func kinds(in family: ServiceFamily) -> [ServiceKind] {
        allCases.filter { $0.family == family }
    }
}
