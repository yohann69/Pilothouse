import PilothouseKit

/// Registers the media-server providers with `MediaServerFactory`. Called once, before the first store rebuild.
@MainActor
enum ProviderSetup {
    static func registerMediaServers() {
        MediaServerFactory.makers[.plex] = { PlexProvider(config: $0) }
        MediaServerFactory.makers[.jellyfin] = { JellyfinProvider(config: $0, flavor: .jellyfin) }
        MediaServerFactory.makers[.emby] = { JellyfinProvider(config: $0, flavor: .emby) }
    }
}
