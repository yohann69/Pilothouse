import Foundation
import Testing
@testable import PilothouseKit

/// Integration tests against fresh Docker containers (linuxserver.io images) started by
/// `Scripts/ci/bootstrap-services.sh`. Enabled only when `PILOTHOUSE_CI_CONTAINERS=1`;
/// each service's test also needs its `PILOTHOUSE_CI_<SERVICE>_URL`, so a subset of
/// containers can be started locally.
///
/// Environment (written by the bootstrap script):
/// - `PILOTHOUSE_CI_<SERVICE>_URL`
/// - `PILOTHOUSE_CI_<SERVICE>_API_KEY` (Servarr apps, Bazarr, SABnzbd)
/// - `PILOTHOUSE_CI_<SERVICE>_USERNAME` / `_PASSWORD` (qBittorrent, Transmission, NZBGet; Deluge password only)
enum ContainerCI {
    static let env = ProcessInfo.processInfo.environment

    static var enabled: Bool { env["PILOTHOUSE_CI_CONTAINERS"] == "1" }

    static func prefix(_ kind: ServiceKind) -> String { "PILOTHOUSE_CI_\(kind.rawValue.uppercased())" }

    static func has(_ kind: ServiceKind) -> Bool {
        enabled && !(env[prefix(kind) + "_URL"] ?? "").isEmpty
    }

    static func config(_ kind: ServiceKind) -> ServiceConfig {
        let p = prefix(kind)
        return ServiceConfig(
            kind: kind,
            name: "\(kind.displayName) (CI)",
            url: env[p + "_URL"] ?? "",
            apiKey: env[p + "_API_KEY"] ?? "",
            username: env[p + "_USERNAME"] ?? "",
            password: env[p + "_PASSWORD"] ?? "",
            timeout: 30
        )
    }

    /// Connects with `ProviderRegistry.test`, the same call the app uses for "Test connection".
    static func connect(_ kind: ServiceKind) async throws -> ConnectionInfo {
        let config = config(kind)
        #expect(config.isConfigured, "\(kind.displayName): missing URL or credentials in the environment")
        let info = try await ProviderRegistry.test(config)
        #expect(!info.version.isEmpty, "\(kind.displayName) reported an empty version")
        return info
    }
}

@Suite("Container integration", .serialized, .enabled(if: ContainerCI.enabled))
struct ContainerIntegrationTests {
    @Test(.enabled(if: ContainerCI.has(.radarr)))
    func radarr() async throws {
        let info = try await ContainerCI.connect(.radarr)
        #expect(info.product == "Radarr")
    }

    @Test(.enabled(if: ContainerCI.has(.sonarr)))
    func sonarr() async throws {
        let info = try await ContainerCI.connect(.sonarr)
        #expect(info.product == "Sonarr")
    }

    @Test(.enabled(if: ContainerCI.has(.prowlarr)))
    func prowlarr() async throws {
        let info = try await ContainerCI.connect(.prowlarr)
        #expect(info.product == "Prowlarr")
    }

    @Test(.enabled(if: ContainerCI.has(.qbittorrent)))
    func qbittorrent() async throws {
        func check() async throws {
            let info = try await ContainerCI.connect(.qbittorrent)
            #expect(info.product == "qBittorrent")
            #expect(info.version.hasPrefix("v") || info.version.first?.isNumber == true)
        }
        #if canImport(Darwin)
        try await check()
        #else
        // On Linux, swift-corelibs-foundation does not keep qBittorrent's session cookie
        // (QBT_SID_<port>, whose `expires` uses the `dd-MMM-yyyy` form), so every call after
        // login gets 403. Login itself works. Remove this wrapper once QBittorrentClient sends
        // the SID itself instead of relying on the session's cookie storage.
        await withKnownIssue("qBittorrent session cookie is not stored by swift-corelibs-foundation") {
            try await check()
        }
        #endif
    }

    // Transmission, Deluge, rTorrent, SABnzbd and NZBGet: see DownloadClientContainerTests.
    // Lidarr and Bazarr containers are already started by the nightly workflow; add their cases
    // here as their providers land (ROADMAP §15).
}

/// qBittorrent features that would change a personal setup (search plugins, feeds, torrent creation)
/// are exercised only against the throwaway container.
@Suite("qBittorrent extras (container)", .serialized, .enabled(if: ContainerCI.enabled && ContainerCI.has(.qbittorrent)))
struct QBittorrentExtrasContainerTests {
    @Test func searchPluginsLifecycle() async throws {
        let qb = QBittorrentClient(config: ContainerCI.config(.qbittorrent))
        try await qb.login()
        // Official plugin repository: install one, toggle it, uninstall it.
        let src = "https://raw.githubusercontent.com/qbittorrent/search-plugins/master/nova3/engines/eztv.py"
        try await qb.installSearchPlugins([src])
        var plugin: QBSearchPlugin?
        for _ in 0..<20 where plugin == nil {
            try await Task.sleep(for: .milliseconds(500))
            plugin = try await qb.searchPlugins().first { $0.name == "eztv" }
        }
        let p = try #require(plugin, "plugin installs (needs internet + python in the container)")
        try await qb.enableSearchPlugins([p.name], false)
        #expect(try await qb.searchPlugins().first { $0.name == "eztv" }?.enabled == false)
        try await qb.enableSearchPlugins([p.name], true)
        let id = try await qb.searchStart("ubuntu", plugins: [p.name])
        try await Task.sleep(for: .seconds(2))
        _ = try await qb.searchResults(id)
        try await qb.searchStop(id)
        try await qb.searchDelete(id)
        try await qb.uninstallSearchPlugins([p.name])
    }

    @Test func rssFeedAndCreator() async throws {
        let qb = QBittorrentClient(config: ContainerCI.config(.qbittorrent))
        try await qb.login()
        try await qb.rssAddFolder(path: "ci")
        try await qb.rssAddFeed(url: "https://distrowatch.com/news/torrents.xml", path: "ci\\Distro")
        let tree = try await qb.rssItems()
        let feed = try #require(tree.first { $0.path == "ci" }?.children?.first)
        #expect(feed.url?.contains("distrowatch") == true && !feed.isFolder)
        try await qb.rssRefresh(path: feed.path)
        try await qb.rssRemove(path: "ci")

        // Torrent creator over the container's config dir (always exists).
        guard let id = try? await qb.createTorrent({ var c = QBTorrentCreation(sourcePath: "/config/qBittorrent/qBittorrent.conf"); c.startSeeding = false; return c }()) else {
            print("torrent creator unavailable (qBittorrent < 5)"); return
        }
        var task: QBCreatorTask?
        for _ in 0..<20 {
            task = try await qb.creatorTasks(id).first
            if task?.status == "Finished" || task?.status == "Failed" { break }
            try await Task.sleep(for: .milliseconds(300))
        }
        #expect(task?.status == "Finished", "\(task?.errorMessage ?? "")")
        let file = try await qb.createdTorrentFile(id)
        #expect(file.starts(with: Array("d".utf8)))
        try await qb.deleteCreatorTask(id)
    }
}
