import Foundation
import Testing
@testable import PilothouseKit

@Suite("qBittorrent extras live", .serialized, .enabled(if: Live.available))
struct QBittorrentExtrasLiveTests {
    let qb = QBittorrentClient(config: Live.configs[.qbittorrent]!)

    @Test func readRSSPluginsPiecesCreator() async throws {
        let tree = try await qb.rssItems()
        let rules = try await qb.rssRules()
        let plugins = try await qb.searchPlugins()
        print("rss feeds:", tree.flatMap(\.allFeeds).count, "rules:", rules.count, "plugins:", plugins.map(\.name))
        let items = try await qb.sync().torrents
        if let t = items.first {
            let pieces = try await qb.pieceStates(t.hash)
            #expect(!pieces.isEmpty)
            #expect(pieces.allSatisfy { $0 <= 2 })
        }
        _ = try? await qb.creatorTasks()
    }

    @Test func rssFolderAndRuleRoundTrip() async throws {
        let folder = "pilothouse-test-\(Int.random(in: 1000...9999))"
        try await qb.rssAddFolder(path: folder)
        #expect(try await qb.rssItems().contains { $0.path == folder && $0.isFolder })
        try await qb.rssRemove(path: folder)
        #expect(try await !qb.rssItems().contains { $0.path == folder })

        var rule = QBRSSRule(name: folder)
        rule.mustContain = "pilothouse"
        rule.enabled = false
        rule.category = ""
        try await qb.rssSetRule(rule)
        let saved = try #require(try await qb.rssRules().first { $0.name == folder })
        #expect(saved.mustContain == "pilothouse" && !saved.enabled)
        try await qb.rssRenameRule(folder, to: folder + "-r")
        #expect(try await qb.rssRules().contains { $0.name == folder + "-r" })
        try await qb.rssRemoveRule(folder + "-r")
        #expect(try await !qb.rssRules().contains { $0.name.hasPrefix(folder) })
    }

    @Test func searchWhenPluginsInstalled() async throws {
        let enabled = try await qb.searchPlugins().filter(\.enabled)
        guard !enabled.isEmpty else { print("no search plugins enabled; skipping"); return }
        let id = try await qb.searchStart("ubuntu")
        try await Task.sleep(for: .seconds(4))
        let page = try await qb.searchResults(id)
        print("search results:", page.total, "running:", page.running)
        try await qb.searchStop(id)
        try await qb.searchDelete(id)
    }
}
