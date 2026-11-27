import Foundation
import Testing
@testable import PilothouseKit

/// Read-only checks against a Maintainerr instance (PILOTHOUSE_MAINTAINERR_URL).
@Suite("Maintainerr live (read-only)", .enabled(if: ProcessInfo.processInfo.environment["PILOTHOUSE_MAINTAINERR_URL"] != nil))
struct MaintainerrLiveTests {
    let c = MaintainerrClient(config: ServiceConfig(kind: .maintainerr, url: ProcessInfo.processInfo.environment["PILOTHOUSE_MAINTAINERR_URL"] ?? ""))

    @Test func readsEverything() async throws {
        let st = try await c.status()
        #expect(!st.version.isEmpty)
        let cols = try await c.collections()
        for col in cols {
            let media = try await c.media(in: col)
            #expect(media.count == col.mediaCount || col.mediaCount == 0)
            if col.deleteAfterDays != nil { #expect(media.allSatisfy { $0.deleteDate != nil }) }
            print(col.title, media.count, media.compactMap(\.daysLeft).sorted().prefix(3))
        }
        let groups = try await c.ruleGroups()
        #expect(!groups.isEmpty)
        for g in groups { _ = try await c.exclusions(ruleGroupID: g.id) }
        #expect(try await ProviderRegistry.test(ServiceConfig(kind: .maintainerr, url: ProcessInfo.processInfo.environment["PILOTHOUSE_MAINTAINERR_URL"]!)).product == "Maintainerr")
    }
}
