import Foundation
import Testing
@testable import PilothouseKit

@Suite("Lidarr + Bazarr (containers)", .serialized, .enabled(if: ContainerCI.enabled))
struct LidarrBazarrContainerTests {
    @Test(.enabled(if: ContainerCI.has(.lidarr))) func lidarr() async throws {
        let c = LidarrClient(config: ContainerCI.config(.lidarr))
        let st = try await c.systemStatus()
        #expect(st.appName == "Lidarr")
        _ = try await c.artists()
        let profiles = try await c.qualityProfiles()
        let meta = try await c.metadataProfiles()
        #expect(!profiles.isEmpty && !meta.isEmpty)
        _ = try await c.wantedMissing()
        // MusicBrainz lookup goes through Lidarr's metadata server (needs internet).
        let found = try await c.lookupArtist("Daft Punk")
        print("lookup:", found.prefix(3).map(\.artistName))
        #expect(found.contains { $0.artistName.localizedCaseInsensitiveContains("Daft Punk") })
        // Add (unmonitored search) and delete again, with a root folder that exists in the container.
        var root = try await c.rootFolders().first?.path
        if root == nil {
            let body: [String: JSONValue] = ["path": "/tmp/music", "name": "CI Music", "defaultQualityProfileId": JSONValue(profiles[0].id),
                                             "defaultMetadataProfileId": JSONValue(meta[0].id), "defaultMonitorOption": "none"]
            _ = try? await c.post("rootfolder", .object(body))
            root = try await c.rootFolders().first?.path
        }
        if let root, let artist = found.first {
            let added = try await c.addArtist(artist, rootFolder: root, qualityProfileID: profiles[0].id, metadataProfileID: meta[0].id,
                                              monitor: "none", search: false)
            let id = try #require(added.id)
            #expect(try await c.artists().contains { $0.id == id })
            try await c.deleteArtist(id: id, deleteFiles: true)
            #expect(try await !c.artists().contains { $0.id == id })
        }
    }

    @Test(.enabled(if: ContainerCI.has(.bazarr))) func bazarr() async throws {
        let c = BazarrClient(config: ContainerCI.config(.bazarr))
        let v = try await c.version()
        #expect(!v.isEmpty)
        _ = try await c.movies()
        _ = try await c.wanted(.movie)
        _ = try await c.wanted(.episode)
        _ = try await c.history(.movie)
        let profiles = try await c.languageProfiles()
        print("bazarr", v, "profiles:", profiles.map(\.name))
        #expect(try await ProviderRegistry.test(ContainerCI.config(.bazarr)).product == "Bazarr")
    }
}
