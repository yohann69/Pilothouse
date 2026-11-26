import PilothouseKit

extension MediaServerFactory {
    /// Registers the Jellyfin and Emby providers (one MediaBrowser implementation, two flavors).
    static func registerJellyfin() {
        makers[.jellyfin] = { JellyfinProvider(config: $0, flavor: .jellyfin) }
        makers[.emby] = { JellyfinProvider(config: $0, flavor: .emby) }
    }
}
