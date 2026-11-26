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
/// - `PILOTHOUSE_CI_<SERVICE>_USERNAME` / `_PASSWORD` (qBittorrent, Transmission, Deluge, NZBGet)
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

    // Lidarr, Bazarr, Transmission, Deluge, SABnzbd and NZBGet containers are already started
    // by the nightly workflow; add their cases here as their providers land (ROADMAP §15).
}
