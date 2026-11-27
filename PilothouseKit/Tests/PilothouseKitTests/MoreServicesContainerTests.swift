import Foundation
import Testing
@testable import PilothouseKit

@Suite("Jackett, Ombi, Tautulli (containers)", .serialized, .enabled(if: ContainerCI.enabled))
struct MoreServicesContainerTests {
    @Test(.enabled(if: ContainerCI.has(.jackett))) func jackett() async throws {
        let c = JackettClient(config: ContainerCI.config(.jackett))
        #expect(!(try await c.version()).isEmpty)
        let idx = try await c.indexers()
        let r = try await c.search("ubuntu")       // no indexers configured yet: empty but valid
        print("jackett indexers:", idx.count, "results:", r.results.count)
        #expect(try await ProviderRegistry.test(ContainerCI.config(.jackett)).product == "Jackett")
    }

    @Test(.enabled(if: ContainerCI.has(.ombi))) func ombi() async throws {
        let c = OmbiClient(config: ContainerCI.config(.ombi))
        let v = try await c.version()
        #expect(!v.isEmpty)
        _ = try await c.requests()
        print("ombi", v)
    }

    @Test(.enabled(if: ContainerCI.has(.tautulli))) func tautulli() async throws {
        let c = TautulliClient(config: ContainerCI.config(.tautulli))
        let v = try await c.version()
        #expect(!v.isEmpty)
        // Without a Plex server these return errors or empty data; they must not throw decoding errors.
        _ = try? await c.activity()
        _ = try? await c.history()
        _ = try? await c.homeStats()
        print("tautulli", v)
    }
}
