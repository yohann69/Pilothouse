import Foundation
import Testing
@testable import PilothouseKit

@Suite("Arr resources live", .serialized, .enabled(if: Live.available))
struct ArrResourcesLiveTests {
    let c = Live.prowlarr

    @Test func readEverything() async throws {
        for r in [ArrResource.indexer, .indexerProxy, .application, .downloadClient, .notification] {
            _ = try await c.providers(r)
            let schema = try await c.schema(r)
            #expect(!schema.isEmpty, "\(r)")
            for p in schema.prefix(40) { _ = p.fields }
        }
        let defs = try await c.schema(.indexer)
        #expect(defs.count > 100)
        let def = try #require(defs.first { $0.privacy == "private" })
        #expect(def.fields.contains { $0.type == "password" })
        // base URL select gets the definition's URLs
        if let base = def.fields.first(where: { $0.name == "baseUrl" }) { #expect(!base.options.isEmpty) }
        _ = try await c.appProfiles()
        _ = try await c.indexerStats(from: .now.addingTimeInterval(-7 * 86400), to: .now)
        _ = try await c.hostConfig()
        _ = try await c.backups()
    }

    @Test func proxyAndTagRoundTrip() async throws {
        // Reuse the existing FlareSolverr host so Prowlarr's connectivity check passes.
        guard let existing = try await c.providers(.indexerProxy).first(where: { $0.implementation == "FlareSolverr" }),
              let host = existing.value("host") else { return }
        let tag = try await c.createTag("pilothouse-test")
        var proxy = try #require(try await c.schema(.indexerProxy).first { $0.implementation == "FlareSolverr" })
        proxy.name = "Pilothouse test proxy"
        proxy.setValue("host", host)
        proxy.tags = [tag.id]   // only applies to indexers with this tag: none
        var maybeCreated: ArrProvider?
        do {
            try await Live.tolerateServerSideOutage { maybeCreated = try await c.create(.indexerProxy, proxy, forceSave: true) }
        } catch { try? await c.deleteTag(id: tag.id); throw error }
        guard let created = maybeCreated else { try await c.deleteTag(id: tag.id); return }   // proxy down on the server
        let id = try #require(created.id)
        #expect(try await c.providers(.indexerProxy).contains { $0.id == id })
        var edited = created
        edited.name = "Pilothouse test proxy 2"
        let updated = try await c.update(.indexerProxy, edited, forceSave: true)
        #expect(updated.name == "Pilothouse test proxy 2")
        try await c.delete(.indexerProxy, id: id)
        #expect(try await !c.providers(.indexerProxy).contains { $0.id == id })
        try await c.deleteTag(id: tag.id)
    }

    @Test func editDisabledIndexerAndRestore() async throws {
        let list = try await c.providers(.indexer)
        guard var idx = list.first(where: { !$0.enable }) else { return }
        let original = idx.priority ?? 25
        idx.priority = original == 49 ? 48 : 49
        let saved = try await c.update(.indexer, idx, forceSave: true)
        #expect(saved.priority == idx.priority)
        try await c.bulkEdit(.indexer, ids: [idx.id!], priority: original)
        #expect(try await c.providers(.indexer).first { $0.id == idx.id }?.priority == original)
    }
}

extension ArrResourcesLiveTests {
    /// Adds a public indexer from the catalog (disabled), reads it back, and deletes it.
    @Test(.enabled(if: Live.available)) func addAndDeleteIndexerFromCatalog() async throws {
        let p = ProwlarrClient(config: Live.configs[.prowlarr]!)
        let schema = try await p.schema(.indexer)
        var yts = try #require(schema.first { $0.catalogName == "YTS" })
        yts.name = "pilothouse-test-yts"
        yts.enable = false
        if let first = yts.fields.first(where: { $0.name == "baseUrl" })?.options.first { yts.setValue("baseUrl", first.value) }
        if let profile = try await p.appProfiles().first { yts["appProfileId"] = JSONValue(profile.id) }
        let created = try await p.create(.indexer, yts, forceSave: true)
        let id = try #require(created.id)
        defer { Task { try? await p.delete(.indexer, id: id) } }
        #expect(try await p.providers(.indexer).contains { $0.id == id && $0.name == "pilothouse-test-yts" && !$0.enable })
        try await p.delete(.indexer, id: id)
        #expect(try await !p.providers(.indexer).contains { $0.id == id })
    }
}

extension ArrResourcesLiveTests {
    @Test func arrSettingsReadAndCustomFormatRoundTrip() async throws {
        for kind in [ServiceKind.radarr, .sonarr] {
            let c: ArrClient = kind == .radarr ? RadarrClient(config: Live.configs[.radarr]!) : SonarrClient(config: Live.configs[.sonarr]!)
            let profiles = try await c.qualityProfilesRaw()
            #expect(!profiles.isEmpty)
            let formats = try await c.customFormats()
            let exclusions = try await c.importExclusions()
            let naming = try await c.config("naming")
            let mm = try await c.config("mediamanagement")
            let host = try await c.config("host")
            #expect(naming["id"] != nil && mm["id"] != nil && host["port"] != nil)
            _ = try await c.namingExamples(naming)
            for r in [ArrResource.indexer, .downloadClient, .importList, .notification, .metadata] {
                _ = try await c.providers(r)
            }
            _ = try await c.blocklist(page: 1, pageSize: 5)
            _ = try await c.backups()
            print(kind, "profiles", profiles.count, "formats", formats.count, "exclusions", exclusions.count)

            // Custom format round trip with a spec from the schema.
            let schema = try await c.customFormatSchema()
            var spec = try #require(schema.first { $0["implementation"]?.stringValue == "ReleaseTitleSpecification" })
            spec["name"] = .string("pilothouse")
            if case .array(var fields)? = spec["fields"], !fields.isEmpty { fields[0]["value"] = .string("pilothouse-test-never-matches"); spec["fields"] = .array(fields) }
            let name = "pilothouse-test-\(Int.random(in: 1000...9999))"
            let created = try await c.saveCustomFormat(.object(["name": .string(name), "includeCustomFormatWhenRenaming": .bool(false), "specifications": .array([spec])]))
            let id = try #require(created["id"]?.intValue)
            var renamed = created; renamed["name"] = .string(name + "-r")
            try await c.saveCustomFormat(renamed)
            #expect(try await c.customFormats().contains { $0["name"]?.stringValue == name + "-r" })
            try await c.deleteCustomFormat(id: id)
            #expect(try await !c.customFormats().contains { $0["id"]?.intValue == id })
        }
    }
}
